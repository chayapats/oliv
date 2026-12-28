//! A recording that is longer than the polisher can hear at once is worked on
//! in parts, each cut off where the speaker pauses. The first ones can be done
//! while somebody is still speaking: what is said after `LONGEST` changes
//! nothing about where a part ends.
use crate::audio::{MAYBE, RATE, loudness, recognisable};
use crate::voice::{PIECE, chances};

/// As much as the polisher can hear.
pub const LONGEST: usize = 28 * RATE;
/// A pause before this is no reason to end a part: with less to go by, both
/// models hear worse.
const SHORTEST: usize = 12 * RATE;
/// Pieces without speech that make a pause, about a tenth of a second.
const PAUSE: usize = 3;

/// Where the first part of a recording ends: at its end when it is short
/// enough, else in the longest pause.
pub fn first_end(samples: &[f32]) -> usize {
    if samples.len() <= LONGEST {
        return samples.len();
    }
    let gain = recognisable(&samples[..LONGEST]);
    let raised: Vec<f32> = samples[..LONGEST].iter().map(|x| x * gain).collect();
    let (mut quiet, mut longest) = (0, (0, 0));
    for (before, chance) in chances(&raised).enumerate() {
        quiet = if chance < MAYBE { quiet + 1 } else { 0 };
        let now = (before + 1) * PIECE;
        // Of two that are as long the later one.
        if now > SHORTEST && quiet >= longest.0.max(PAUSE) {
            longest = (quiet, (now - quiet * PIECE / 2).max(SHORTEST));
        }
    }
    if longest.0 > 0 {
        return longest.1;
    }
    // Nobody pauses. Then where it is quietest for a fifth of a second.
    let (from, short) = (LONGEST / PIECE * 2 / 3, 6);
    let levels: Vec<f32> = raised.chunks(PIECE).skip(from).map(loudness).collect();
    let quietest = levels
        .windows(short)
        .map(|w| w.iter().sum::<f32>())
        .enumerate()
        .min_by(|a, b| a.1.total_cmp(&b.1));
    (from + quietest.map_or(0, |(at, _)| at) + short / 2) * PIECE
}

/// The parts of a recording, one after the other.
pub fn parts(mut samples: &[f32]) -> impl Iterator<Item = &[f32]> {
    let mut any = false;
    std::iter::from_fn(move || {
        if samples.is_empty() && any {
            return None;
        }
        any = true;
        let (part, rest) = samples.split_at(first_end(samples));
        samples = rest;
        Some(part)
    })
}
