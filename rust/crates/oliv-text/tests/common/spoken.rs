//! A made-up voice for tests: a throat (pulses) and a mouth (three
//! resonances), two syllables a second. Tones and noise are no voice to the
//! microphone gate.
use std::f64::consts::TAU;

pub fn spoken(seconds: f64, loud: f32) -> Vec<f32> {
    let rate = 16_000.0;
    let mut before = [[0f64; 2]; 3];
    let mut phase = 0.0;
    let voice: Vec<f64> = (0..(seconds * rate) as usize)
        .map(|i| {
            let time = i as f64 / rate;
            phase += (120.0 + 15.0 * (TAU * 1.3 * time).sin()) / rate;
            let pulse = if phase >= 1.0 { 1.0 } else { 0.0 };
            phase -= pulse;
            let mouth: f64 = [(700.0, 110.0), (1220.0, 120.0), (2600.0, 160.0)]
                .iter()
                .zip(&mut before)
                .map(|((pitch, width), past)| {
                    let hold = (-std::f64::consts::PI * width / rate).exp();
                    let now = pulse + 2.0 * hold * (TAU * pitch / rate).cos() * past[0]
                        - hold * hold * past[1];
                    *past = [now, past[0]];
                    now
                })
                .sum();
            mouth * (TAU * 2.0 * time).sin().max(0.0)
        })
        .collect();
    let peak = voice.iter().fold(0f64, |most, x| most.max(x.abs()));
    voice.iter().map(|x| (x / peak) as f32 * loud).collect()
}
