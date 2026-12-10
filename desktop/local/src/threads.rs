//! How many threads one graph run gets. The model's matrix work scales with
//! real cores, not with the second hardware thread of a core, and past eight
//! the short decoder steps gain nothing.

const MOST: usize = 8;

/// `OLIV_OPENSPEECH_THREADS` (evaluation), else `asked` when it is not zero,
/// else a choice from this computer's cores.
pub fn choose(asked: usize) -> usize {
    if let Some(n) = std::env::var("OLIV_OPENSPEECH_THREADS")
        .ok()
        .and_then(|v| v.parse::<usize>().ok())
        .filter(|n| *n > 0)
    {
        return n;
    }
    if asked > 0 {
        return asked;
    }
    automatic(cores(), logical())
}

fn logical() -> usize {
    std::thread::available_parallelism().map_or(4, |n| n.get())
}

/// Physical cores as (fast, all), when the system says: on a processor with
/// two kinds of core, `fast` counts the performance cores.
fn automatic(cores: Option<(usize, usize)>, logical: usize) -> usize {
    let n = match cores {
        // A few fast cores beside many slow ones (2 + 8 in a thin laptop):
        // the slow ones still add more than they hold back.
        Some((fast, all)) if fast < 4 => all,
        Some((fast, _)) => fast,
        None => logical,
    };
    n.clamp(1, MOST)
}

/// `RelationProcessorCore`, and where a core record keeps its efficiency
/// class: after the 8-byte record header and the one-byte flags.
const CORE: u32 = 0;
const CLASS_AT: usize = 9;

#[cfg(windows)]
const _: () = {
    use std::mem::offset_of;
    use windows_sys::Win32::System::SystemInformation::{
        PROCESSOR_RELATIONSHIP, RelationProcessorCore, SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX,
    };
    assert!(RelationProcessorCore as u32 == CORE);
    assert!(
        offset_of!(SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX, Anonymous)
            + offset_of!(PROCESSOR_RELATIONSHIP, EfficiencyClass)
            == CLASS_AT
    );
};

#[cfg(windows)]
fn cores() -> Option<(usize, usize)> {
    use windows_sys::Win32::System::SystemInformation::{
        GetLogicalProcessorInformationEx, RelationProcessorCore,
    };
    let mut bytes: u32 = 0;
    // SAFETY: a null buffer with length 0 only reports the size needed.
    unsafe {
        GetLogicalProcessorInformationEx(RelationProcessorCore, std::ptr::null_mut(), &mut bytes)
    };
    if bytes == 0 {
        return None;
    }
    // u64 storage keeps the records aligned as the API lays them out.
    let mut buffer = vec![0u64; (bytes as usize).div_ceil(8)];
    // SAFETY: the buffer is at least `bytes` long and writable.
    let ok = unsafe {
        GetLogicalProcessorInformationEx(
            RelationProcessorCore,
            buffer.as_mut_ptr().cast(),
            &mut bytes,
        )
    };
    if ok == 0 {
        return None;
    }
    let records: Vec<u8> = buffer
        .iter()
        .flat_map(|word| word.to_ne_bytes())
        .take(bytes as usize)
        .collect();
    count(&core_classes(&records))
}

/// The efficiency class of every core in what Windows wrote for
/// `GetLogicalProcessorInformationEx`. Each record says how long it is, and a
/// core's record is shorter than the declared structure (whose union also
/// holds the longer group record), so the walk goes by each record's own size.
#[cfg_attr(not(any(windows, test)), allow(dead_code))]
fn core_classes(mut records: &[u8]) -> Vec<u8> {
    let word = |at: usize, from: &[u8]| {
        u32::from_ne_bytes([from[at], from[at + 1], from[at + 2], from[at + 3]])
    };
    let mut classes = Vec::new();
    while records.len() > CLASS_AT {
        let size = word(4, records) as usize;
        if size <= CLASS_AT || size > records.len() {
            break;
        }
        if word(0, records) == CORE {
            classes.push(records[CLASS_AT]);
        }
        records = &records[size..];
    }
    classes
}

#[cfg(target_os = "linux")]
fn cores() -> Option<(usize, usize)> {
    // One (package, core) pair per physical core. Linux does not say here
    // which cores are the fast ones, so all count as fast.
    let mut seen = std::collections::BTreeSet::new();
    for entry in std::fs::read_dir("/sys/devices/system/cpu").ok()?.flatten() {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        if !name
            .strip_prefix("cpu")
            .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
        {
            continue;
        }
        let read = |file: &str| {
            std::fs::read_to_string(entry.path().join("topology").join(file))
                .ok()
                .and_then(|t| t.trim().parse::<i64>().ok())
        };
        if let (Some(package), Some(core)) = (read("physical_package_id"), read("core_id")) {
            seen.insert((package, core));
        }
    }
    (!seen.is_empty()).then_some((seen.len(), seen.len()))
}

#[cfg(not(any(windows, target_os = "linux")))]
fn cores() -> Option<(usize, usize)> {
    None
}

/// (cores of the highest efficiency class, all cores).
#[cfg_attr(not(any(windows, test)), allow(dead_code))]
fn count(classes: &[u8]) -> Option<(usize, usize)> {
    let fastest = *classes.iter().max()?;
    Some((
        classes.iter().filter(|c| **c == fastest).count(),
        classes.len(),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn real_cores_up_to_eight() {
        // 4 cores / 8 threads, 6 / 12, 16 / 32: one thread per real core.
        assert_eq!(automatic(Some((4, 4)), 8), 4);
        assert_eq!(automatic(Some((6, 6)), 12), 6);
        assert_eq!(automatic(Some((16, 16)), 32), 8);
        // Unknown topology: what the system offers, capped.
        assert_eq!(automatic(None, 4), 4);
        assert_eq!(automatic(None, 24), 8);
        assert_eq!(automatic(None, 0), 1);
    }

    #[test]
    fn two_kinds_of_core() {
        // 6 fast + 8 slow: the fast ones. 2 fast + 8 slow: all ten, capped.
        assert_eq!(
            automatic(count(&[1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0]), 20),
            6
        );
        assert_eq!(automatic(count(&[1, 1, 0, 0, 0, 0, 0, 0, 0, 0]), 12), 8);
        assert_eq!(count(&[0, 0, 0, 0]), Some((4, 4)));
        assert_eq!(count(&[]), None);
    }

    fn record(relationship: u32, class: u8, size: usize) -> Vec<u8> {
        let mut bytes = vec![0u8; size];
        bytes[..4].copy_from_slice(&relationship.to_ne_bytes());
        bytes[4..8].copy_from_slice(&(size as u32).to_ne_bytes());
        bytes[CLASS_AT] = class;
        bytes
    }

    #[test]
    fn every_core_record_is_counted() {
        // What a PC with 2 cores and 4 threads reports: two records of 48
        // bytes. Reading them as the full 80-byte structure lost the last one.
        let two = [record(CORE, 0, 48), record(CORE, 0, 48)].concat();
        assert_eq!(core_classes(&two), [0, 0]);
        assert_eq!(automatic(count(&core_classes(&two)), 4), 2);
        // Other kinds of record and longer core records are stepped over by size.
        let mixed = [record(CORE, 1, 48), record(3, 7, 80), record(CORE, 0, 64)].concat();
        assert_eq!(core_classes(&mixed), [1, 0]);
        // A record cut short, or one that claims no length, ends the walk.
        assert_eq!(core_classes(&two[..60]), [0]);
        assert_eq!(core_classes(&two[..CLASS_AT]), [0u8; 0]);
        let mut endless = two.clone();
        endless[4..8].copy_from_slice(&0u32.to_ne_bytes());
        assert_eq!(core_classes(&endless), [0u8; 0]);
        assert_eq!(core_classes(&[]), [0u8; 0]);
    }

    #[test]
    fn this_computer_gets_at_least_one_thread() {
        let n = automatic(cores(), logical());
        assert!((1..=MOST).contains(&n), "{n}");
        if let Some((fast, all)) = cores() {
            assert!(fast >= 1 && fast <= all);
            // A core carries at most two hardware threads on the processors
            // Windows runs on, so no core may go missing from the count.
            #[cfg(windows)]
            assert!(all * 2 >= logical(), "{all} cores, {} logical", logical());
        }
        assert!(choose(3) >= 1);
    }
}
