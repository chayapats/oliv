//! Is somebody speaking? Silero VAD 6.3 (MIT, `voice/LICENSE`), its 16 kHz
//! model, computed here without a runtime of its own.
//!
//! `voice/silero-vad-16k.f16` holds its weights as little-endian 16-bit
//! floats, in the order `Weights::read` takes them; the first layer (a Fourier
//! transform) is computed instead. Made from `silero_vad_16k.safetensors`,
//! SHA-256 64cf7fecff23d5f1c4053940a94290b21959efae78b32b6e535f69758591797d.
use std::sync::LazyLock;

/// Samples per answer: 32 ms.
pub const PIECE: usize = 512;
const CONTEXT: usize = 64;
const WINDOW: usize = 256;
const HOP: usize = 128;
const BINS: usize = WINDOW / 2 + 1;
const STATE: usize = 128;

static WEIGHTS: LazyLock<Weights> =
    LazyLock::new(|| Weights::read(include_bytes!("../voice/silero-vad-16k.f16")));

struct Layer {
    /// `[to][time][from]`, so what one output needs lies side by side.
    weights: Vec<f32>,
    bias: Vec<f32>,
    from: usize,
    stride: usize,
}

struct Weights {
    /// Cosine and sine rows of the windowed Fourier transform.
    fourier: Vec<f32>,
    layers: [Layer; 4],
    /// `[4 gates × 128][128]` for the input and for the last answer.
    input: Vec<f32>,
    recurrent: Vec<f32>,
    bias: Vec<f32>,
    last: Vec<f32>,
    last_bias: f32,
}

fn half(bits: u16) -> f32 {
    let sign = if bits >> 15 == 1 { -1.0 } else { 1.0 };
    let (exponent, fraction) = (i32::from(bits >> 10 & 31), f32::from(bits & 1023));
    sign * if exponent == 0 {
        fraction * 2f32.powi(-24)
    } else {
        (1.0 + fraction / 1024.0) * 2f32.powi(exponent - 15)
    }
}

fn dot(a: &[f32], b: &[f32]) -> f32 {
    let (a, a_rest) = a.as_chunks::<16>();
    let (b, b_rest) = b.as_chunks::<16>();
    let mut sums = [0f32; 16];
    for (a, b) in a.iter().zip(b) {
        for i in 0..16 {
            sums[i] += a[i] * b[i];
        }
    }
    let rest: f32 = a_rest.iter().zip(b_rest).map(|(a, b)| a * b).sum();
    sums.iter().sum::<f32>() + rest
}

impl Weights {
    fn read(bytes: &[u8]) -> Self {
        let mut values = bytes
            .as_chunks::<2>()
            .0
            .iter()
            .map(|b| half(u16::from_le_bytes(*b)));
        let mut take = |n: usize| values.by_ref().take(n).collect::<Vec<f32>>();
        let layers =
            [(BINS, 128, 1), (128, 64, 2), (64, 64, 2), (64, 128, 1)].map(|(from, to, stride)| {
                Layer {
                    weights: take(to * 3 * from),
                    bias: take(to),
                    from,
                    stride,
                }
            });
        let (input, recurrent) = (take(4 * STATE * STATE), take(4 * STATE * STATE));
        let (bias, last) = (take(4 * STATE), take(STATE));
        let last_bias = take(1)[0];
        let turn = std::f64::consts::TAU / WINDOW as f64;
        let mut fourier = Vec::with_capacity(2 * BINS * WINDOW);
        for wave in [f64::cos, f64::sin] {
            for bin in 0..BINS {
                fourier.extend((0..WINDOW).map(|n| {
                    let window = 0.5 - 0.5 * (turn * n as f64).cos();
                    (window * wave(turn * ((bin * n) % WINDOW) as f64)) as f32
                }));
            }
        }
        Self {
            fourier,
            layers,
            input,
            recurrent,
            bias,
            last,
            last_bias,
        }
    }
}

impl Layer {
    /// Three moments wide, with nothing before the first and after the last.
    fn run(&self, input: &[f32]) -> Vec<f32> {
        let mut padded = vec![0.0; self.from];
        padded.extend_from_slice(input);
        padded.resize(padded.len() + self.from, 0.0);
        let times = input.len() / self.from;
        let mut output = Vec::with_capacity(times.div_ceil(self.stride) * self.bias.len());
        for time in (0..times).step_by(self.stride) {
            let seen = &padded[time * self.from..(time + 3) * self.from];
            let rows = self.weights.chunks_exact(3 * self.from);
            output.extend(
                rows.zip(&self.bias)
                    .map(|(row, bias)| (dot(row, seen) + bias).max(0.0)),
            );
        }
        output
    }
}

fn sigmoid(x: f32) -> f32 {
    1.0 / (1.0 + (-x).exp())
}

/// How likely each 32 ms of 16 kHz audio is speech, one answer after the other:
/// ask for no more than are needed.
pub fn chances(samples: &[f32]) -> impl Iterator<Item = f32> {
    let model = &*WEIGHTS;
    let mut context = [0f32; CONTEXT];
    let (mut answer, mut memory) = ([0f32; STATE], [0f32; STATE]);
    samples.chunks(PIECE).map(move |piece| {
        // What came just before, the piece, and its end mirrored.
        let mut heard = Vec::with_capacity(CONTEXT + PIECE + CONTEXT);
        heard.extend_from_slice(&context);
        heard.extend_from_slice(piece);
        heard.resize(CONTEXT + PIECE, 0.0);
        context.copy_from_slice(&heard[PIECE..]);
        heard.extend(
            (1..=CONTEXT)
                .map(|i| heard[CONTEXT + PIECE - 1 - i])
                .collect::<Vec<_>>(),
        );

        let (cosine, sine) = model.fourier.split_at(BINS * WINDOW);
        let mut seen = Vec::with_capacity(4 * BINS);
        for start in (0..=heard.len() - WINDOW).step_by(HOP) {
            let part = &heard[start..start + WINDOW];
            let rows = cosine
                .as_chunks::<WINDOW>()
                .0
                .iter()
                .zip(sine.as_chunks::<WINDOW>().0);
            seen.extend(rows.map(|(c, s)| dot(c, part).hypot(dot(s, part))));
        }
        for layer in &model.layers {
            seen = layer.run(&seen);
        }

        let gates: Vec<f32> = (0..4 * STATE)
            .map(|i| {
                let row = i * STATE..(i + 1) * STATE;
                dot(&model.input[row.clone()], &seen)
                    + dot(&model.recurrent[row], &answer)
                    + model.bias[i]
            })
            .collect();
        for i in 0..STATE {
            memory[i] = memory[i] * sigmoid(gates[STATE + i])
                + sigmoid(gates[i]) * gates[2 * STATE + i].tanh();
            answer[i] = sigmoid(gates[3 * STATE + i]) * memory[i].tanh();
        }
        let sure: f32 = answer
            .iter()
            .zip(&model.last)
            .map(|(a, w)| a.max(0.0) * w)
            .sum();
        sigmoid(sure + model.last_bias)
    })
}
