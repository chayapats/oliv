//! Pure microphone gates; no device or inference dependencies.
use crate::voice;

pub const RATE: usize = 16_000;
pub const MAX_SAMPLES: usize = RATE * 600;

/// How loud a voice is given to the models: −26 dBFS, about a laptop's own
/// microphone at arm's length. They hear a quieter one badly.
const VOICE: f32 = 0.05;
/// And its loudest tenth of a second stays below −14 dBFS, for the one who
/// speaks up after others were heard softly.
const LOUDEST: f32 = 0.2;
/// 40 dB. A voice that needs more is somebody in the next room.
const MOST_GAIN: f32 = 100.0;
/// How likely a piece of 32 ms has to be speech. `MAYBE` keeps whispers and
/// voices next to a fan, and lets one noise in five through.
const SURE: f32 = 0.5;
pub(crate) const MAYBE: f32 = 0.2;
/// That many pieces have to be: a short "ค่ะ" has five.
const LEAST_SPEECH: usize = 3;
/// Hz. Below every voice: what a car or an air conditioner does there can be
/// louder than the voice, and hide it.
const RUMBLE: f64 = 80.0;

pub(crate) fn loudness(samples: &[f32]) -> f32 {
    let square: f64 = samples.iter().map(|x| f64::from(x * x)).sum();
    (square / samples.len().max(1) as f64).sqrt() as f32
}

/// The value `share` of the way up, 0 when there is none.
fn percentile(mut values: Vec<f32>, share: f64) -> f32 {
    values.sort_by(f32::total_cmp);
    let at = (values.len().saturating_sub(1) as f64 * share).round() as usize;
    values.get(at).copied().unwrap_or(0.0)
}

/// Somebody speaking in a recording.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Voice {
    /// How many times louder the recording has to be for the models, 1 for one
    /// that is loud enough.
    pub gain: f32,
    /// `false`: it may be a noise, see `hallucination::only_sounds`.
    pub sure: bool,
}

/// `None` when nobody speaks in the recording. How loud it is says nothing
/// about that: the models write words for a fan or a keyboard that is loud
/// enough, and lose a voice that is not.
pub fn voice(samples: &[f32]) -> Option<Voice> {
    if samples.len() < 2400 {
        return None;
    }
    // A hum of the mains without its lowest tone is a little like a voice, so
    // the second look asks for more.
    speaking(samples, LEAST_SPEECH).or_else(|| speaking(&without_rumble(samples), 2 * LEAST_SPEECH))
}

/// How many times louder a voice has to be, from how loud its pieces are.
fn loud_enough(mut pieces: Vec<f32>) -> f32 {
    pieces.sort_by(f32::total_cmp);
    let loudest = pieces[pieces.len().saturating_sub(LEAST_SPEECH)];
    (VOICE / percentile(pieces, 0.9)).min(LOUDEST / loudest)
}

/// Second-order Butterworth high-pass.
fn without_rumble(samples: &[f32]) -> Vec<f32> {
    let turn = (std::f64::consts::PI * RUMBLE / RATE as f64).tan();
    let width = std::f64::consts::SQRT_2 * turn;
    let scale = 1.0 / (1.0 + width + turn * turn);
    let back = [
        2.0 * (turn * turn - 1.0) * scale,
        (1.0 - width + turn * turn) * scale,
    ];
    let mut past = [0f64; 2];
    samples
        .iter()
        .map(|x| {
            let x = f64::from(*x) * scale;
            let y = x + past[0];
            past = [past[1] - 2.0 * x - back[0] * y, x - back[1] * y];
            y as f32
        })
        .collect()
}

/// How many times louder a recording has to be for its speech to be recognised
/// as such, from the loud parts whatever they are, and without any of it going
/// past full scale.
pub(crate) fn recognisable(samples: &[f32]) -> f32 {
    let loud = percentile(
        samples
            .as_chunks::<480>()
            .0
            .iter()
            .map(|frame| loudness(frame))
            .collect(),
        0.95,
    );
    let peak = samples.iter().fold(0f32, |most, x| most.max(x.abs()));
    (VOICE / loud).min(0.98 / peak).clamp(1.0, MOST_GAIN)
}

/// `least` pieces have to be `MAYBE` when there are not enough `SURE` ones.
fn speaking(samples: &[f32], least: usize) -> Option<Voice> {
    let first = recognisable(samples);
    let raised: Vec<f32> = samples.iter().map(|x| x * first).collect();
    let (mut sure, mut maybe) = (Vec::new(), Vec::new());
    for (chance, piece) in voice::chances(&raised).zip(raised.chunks(voice::PIECE)) {
        if chance > MAYBE {
            maybe.push(loudness(piece));
        }
        if chance > SURE {
            sure.push(loudness(piece));
        }
    }
    let is_sure = sure.len() >= LEAST_SPEECH;
    if !is_sure && maybe.len() < least {
        return None;
    }
    let speech = if is_sure { sure } else { maybe };
    // Then as loud as it should be, from the speech alone: not a click of the
    // key, nor the silence around a single word.
    let gain = (first * loud_enough(speech)).max(1.0);
    (gain <= MOST_GAIN).then_some(Voice {
        gain,
        sure: is_sure,
    })
}

pub fn raise(samples: &mut [f32], gain: f32) {
    for sample in samples {
        *sample = (*sample * gain).clamp(-1.0, 1.0);
    }
}

pub fn implausible_length(text: &str, duration: Option<f64>) -> bool {
    let Some(duration) = duration.filter(|d| d.is_finite() && *d > 0.0) else {
        return false;
    };
    text.chars().filter(|c| !crate::pyu::is_space(*c)).count()
        > 48usize.max((duration * 28.0) as usize + 16)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn soft_voices_nearby_do_not_make_the_speaker_too_loud() {
        // Twenty seconds of a television, then the one who holds the key.
        for (pieces, most) in [(300, 1.0), (40, 4.0)] {
            let mut heard = vec![0.0016; 625];
            heard.extend(vec![VOICE; pieces]);
            assert!(loud_enough(heard) <= most * 1.001);
        }
        assert!(loud_enough(vec![0.0016; 625]) > 30.0);
    }
}
