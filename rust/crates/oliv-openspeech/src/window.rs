//! Long recordings are cut into windows of at most 30 s at quiet points, as
//! the OpenSpeech server cuts them (`audio.windows`, energy cut): each window
//! ends at the middle of the longest quiet run between 20 s and 30 s, and a
//! last piece shorter than 4 s joins the window before it.

const RATE: usize = 16_000;
const HOP: usize = RATE / 100;

/// Loudness of each 10 ms frame in dB (`_frame_db`).
fn frame_db(x: &[f32]) -> Vec<f32> {
    x.as_chunks::<HOP>()
        .0
        .iter()
        .map(|frame| {
            let energy = frame
                .iter()
                .map(|v| f64::from(*v) * f64::from(*v))
                .sum::<f64>()
                / HOP as f64;
            (10.0 * (energy + 1e-10).log10()) as f32
        })
        .collect()
}

/// numpy's `percentile(x, q)` (linear interpolation) of a non-empty slice,
/// in float32 as numpy returns it for float32 input.
fn percentile(x: &[f32], q: f64) -> f32 {
    let mut sorted: Vec<f64> = x.iter().map(|v| f64::from(*v)).collect();
    sorted.sort_by(f64::total_cmp);
    let rank = q / 100.0 * (sorted.len() - 1) as f64;
    let lo = rank.floor() as usize;
    let hi = (lo + 1).min(sorted.len() - 1);
    let frac = rank - lo as f64;
    // numpy's lerp: a + (b - a) * t, or b - (b - a) * (1 - t) past the middle
    let (a, b) = (sorted[lo], sorted[hi]);
    (if frac >= 0.5 {
        b - (b - a) * (1.0 - frac)
    } else {
        a + (b - a) * frac
    }) as f32
}

/// Index of the quietest 100 ms: numpy's `argmin(convolve(x, ones(10)/10, "same"))`.
fn quietest(x: &[f32]) -> usize {
    const K: usize = 10;
    let smooth: Vec<f64> = if x.len() >= K {
        // "same" keeps len(x) values, centred: offset (K - 1) / 2 into the full convolution
        let start = (K - 1) / 2;
        (start..start + x.len())
            .map(|n| {
                let lo = n.saturating_sub(K - 1);
                let hi = n.min(x.len() - 1);
                (lo..=hi)
                    .map(|i| f64::from(x[i]) * (1.0 / K as f64))
                    .sum::<f64>()
            })
            .collect()
    } else {
        x.iter().map(|v| f64::from(*v)).collect()
    };
    let mut best = 0;
    for (i, v) in smooth.iter().enumerate() {
        if *v < smooth[best] {
            best = i;
        }
    }
    best
}

/// `_cut_offset`: the middle of the longest run of frames at or under the
/// region's 20th percentile, when that run is at least `min_run_ms` long;
/// else the quietest 100 ms.
fn cut_offset(seg: &[f32], min_run_ms: usize) -> usize {
    let threshold = if seg.is_empty() {
        -100.0
    } else {
        percentile(seg, 20.0)
    };
    let (mut best_len, mut best_mid, mut run) = (0usize, None, 0usize);
    for (i, v) in seg.iter().enumerate() {
        run = if *v <= threshold { run + 1 } else { 0 };
        if run > best_len {
            best_len = run;
            best_mid = Some(i - run / 2);
        }
    }
    match best_mid {
        Some(mid) if best_len * 10 >= min_run_ms => mid,
        _ => quietest(seg),
    }
}

/// [start, end) sample ranges covering `len` samples of `x`, each at most
/// 30 s (`audio.windows(x, 30, 20)`).
pub fn windows(x: &[f32]) -> Vec<(usize, usize)> {
    const MAX_S: f64 = 30.0;
    const MIN_S: f64 = 20.0;
    let w = (MAX_S * RATE as f64) as usize;
    let lo = 1.max((MIN_S.min(MAX_S * 0.67) * 100.0) as usize);
    let hi = (MAX_S * 100.0) as usize;
    let tail = 4 * RATE;
    let mut out = Vec::new();
    let mut start = 0usize;
    let mut pending: Option<(usize, usize)> = None;
    while x.len() - start > w {
        let buf = &x[start..];
        let region = &buf[..((hi + 1) * HOP).min(buf.len())];
        let db = frame_db(region);
        let seg = &db[lo.min(db.len())..hi.min(db.len())];
        let cut = ((lo + cut_offset(seg, 200)) * HOP).clamp(RATE, w);
        if let Some(p) = pending.take() {
            out.push(p);
        }
        pending = Some((start, start + cut));
        start += cut;
    }
    let rest = x.len() - start;
    let Some((a, b)) = pending else {
        if rest > 0 {
            out.push((start, x.len()));
        }
        return out;
    };
    if rest > 0 && rest < tail {
        if x.len() - a <= w {
            out.push((a, x.len()));
            return out;
        }
        // re-cut the two at the quietest 100 ms within 5 s of their middle
        let db = frame_db(&x[a..]);
        let (mid, half) = (db.len() / 2, 500);
        let lo = 1.max(mid.saturating_sub(half));
        let seg = &db[lo..(mid + half).min(db.len())];
        let cut = (lo + quietest(seg)) * HOP;
        out.push((a, a + cut));
        out.push((a + cut, x.len()));
        return out;
    }
    out.push((a, b));
    if rest > 0 {
        out.push((start, x.len()));
    }
    out
}

/// Where a window whose decode ran away is cut in two to be decoded again:
/// the middle of the longest quiet run of its middle third, picked the way
/// [`windows`] picks a cut, so the two halves meet in a pause.
pub fn split(x: &[f32]) -> usize {
    let db = frame_db(x);
    let (lo, hi) = (db.len() / 3, 2 * db.len() / 3);
    if hi <= lo {
        return x.len() / 2;
    }
    (lo + cut_offset(&db[lo..hi], 200)) * HOP
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_window_is_split_in_the_pause_of_its_middle_third() {
        // 27 s of tone with a pause at 11-11.5 s, and a longer one at 2-4 s
        // outside the middle third: the halves meet in the middle pause
        let mut x: Vec<f32> = (0..27 * RATE)
            .map(|i| (i as f32 * 0.05).sin() * 0.3)
            .collect();
        x[2 * RATE..4 * RATE].fill(0.0);
        x[11 * RATE..11 * RATE + RATE / 2].fill(0.0);
        let cut = split(&x);
        assert!(cut > 11 * RATE && cut < 11 * RATE + RATE / 2, "{cut}");
        assert_eq!(split(&[0.1; 100]), 50);
    }

    #[test]
    fn short_audio_is_one_window() {
        assert_eq!(windows(&vec![0.1; 5 * RATE]), vec![(0, 5 * RATE)]);
        assert_eq!(windows(&vec![0.1; 30 * RATE]), vec![(0, 30 * RATE)]);
        assert!(windows(&[]).is_empty());
    }

    #[test]
    fn long_audio_is_cut_in_its_pause() {
        // 40 s of tone with a 1 s pause at 24-25 s: cut in the pause
        let mut x: Vec<f32> = (0..40 * RATE)
            .map(|i| (i as f32 * 0.05).sin() * 0.3)
            .collect();
        x[24 * RATE..25 * RATE].fill(0.0);
        let w = windows(&x);
        assert_eq!(w.len(), 2);
        assert!(w[0].1 > 24 * RATE && w[0].1 < 25 * RATE, "{w:?}");
        assert_eq!(w[1], (w[0].1, 40 * RATE));
    }

    #[test]
    fn a_short_tail_joins_the_window_before() {
        let x: Vec<f32> = (0..32 * RATE)
            .map(|i| (i as f32 * 0.05).sin() * 0.3)
            .collect();
        // the first cut falls in 20-30 s; the tail past it is longer than 4 s
        // unless the cut is late, and 32 s never fits one window
        let w = windows(&x);
        assert_eq!(w.first().unwrap().0, 0);
        assert_eq!(w.last().unwrap().1, x.len());
        assert!(w.iter().all(|(a, b)| b - a <= 30 * RATE));
    }

    #[test]
    fn percentile_matches_numpy() {
        // numpy.percentile([1, 2, 3, 4, 10], 20) == 1.8
        assert_eq!(percentile(&[4.0, 1.0, 10.0, 3.0, 2.0], 20.0), 1.8f32);
    }
}
