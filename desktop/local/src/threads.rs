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

#[cfg(windows)]
fn cores() -> Option<(usize, usize)> {
    use windows_sys::Win32::System::SystemInformation::{
        GetLogicalProcessorInformationEx, RelationProcessorCore,
        SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX,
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
    let mut classes = Vec::new();
    let mut offset = 0usize;
    let header = std::mem::size_of::<SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX>();
    while offset + header <= bytes as usize {
        // SAFETY: `offset` is inside the filled part of the buffer and every
        // record starts with this structure; records are 8-byte aligned.
        let record = unsafe {
            &*buffer
                .as_ptr()
                .cast::<u8>()
                .add(offset)
                .cast::<SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX>()
        };
        if record.Size == 0 {
            break;
        }
        if record.Relationship == RelationProcessorCore {
            // SAFETY: a core record's union holds a PROCESSOR_RELATIONSHIP.
            classes.push(unsafe { record.Anonymous.Processor.EfficiencyClass });
        }
        offset += record.Size as usize;
    }
    count(&classes)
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

    #[test]
    fn this_computer_gets_at_least_one_thread() {
        let n = automatic(cores(), logical());
        assert!((1..=MOST).contains(&n), "{n}");
        if let Some((fast, all)) = cores() {
            assert!(fast >= 1 && fast <= all);
        }
        assert!(choose(3) >= 1);
    }
}
