//! Where a long recording is cut into parts.
#[path = "common/spoken.rs"]
mod spoken;
use oliv_pipeline::audio::RATE;
use oliv_pipeline::parts::{LONGEST, first_end, parts};

fn lengths(samples: &[f32]) -> Vec<usize> {
    parts(samples).map(<[f32]>::len).collect()
}

#[test]
fn what_can_be_heard_at_once_is_not_cut() {
    for length in [0, 1, LONGEST] {
        assert_eq!(lengths(&vec![0.1; length]), [length]);
    }
}

#[test]
fn a_longer_one_is_cut_where_the_speaker_pauses() {
    let voice = spoken::spoken(3.0, 0.3);
    let pause = vec![0.0; 23 * RATE];
    let mut said = [voice.clone(), pause.clone(), voice.clone()].concat();
    let first = first_end(&said);
    assert!((3 * RATE..26 * RATE).contains(&first), "{first}");
    assert_eq!(lengths(&said), [first, said.len() - first]);
    // Known while the recording goes on.
    let so_far = &said[..LONGEST + 1];
    assert_eq!(first_end(so_far), first);
    said.extend([pause, voice].concat());
    assert_eq!(first_end(&said), first);
    let all = lengths(&said);
    assert_eq!(all.iter().sum::<usize>(), said.len());
    assert!(all.iter().all(|part| *part <= LONGEST), "{all:?}");
}
