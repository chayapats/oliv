//! The most memory this process has held at once, as the system counts it:
//! the peak working set on Windows, the resident high-water mark on Linux.
//! `oliv transcribe --json` reports it, so the cost of a dictation can be
//! measured on the computer in question.

/// Bytes, or `None` where the system does not say.
pub fn peak_bytes() -> Option<u64> {
    peak()
}

#[cfg(windows)]
fn peak() -> Option<u64> {
    use windows_sys::Win32::System::ProcessStatus::{
        K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS,
    };
    use windows_sys::Win32::System::Threading::GetCurrentProcess;
    let size = std::mem::size_of::<PROCESS_MEMORY_COUNTERS>() as u32;
    // SAFETY: the counters are plain numbers, so all zeroes is a valid value.
    let mut counters: PROCESS_MEMORY_COUNTERS = unsafe { std::mem::zeroed() };
    counters.cb = size;
    // SAFETY: the pseudo handle of this process needs no closing, and the
    // structure is writable and as long as `size` says.
    let ok = unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut counters, size) };
    (ok != 0).then_some(counters.PeakWorkingSetSize as u64)
}

#[cfg(target_os = "linux")]
fn peak() -> Option<u64> {
    high_water(&std::fs::read_to_string("/proc/self/status").ok()?)
}

#[cfg(not(any(windows, target_os = "linux")))]
fn peak() -> Option<u64> {
    None
}

/// `VmHWM:    123456 kB` in `/proc/<pid>/status`.
#[cfg_attr(not(any(target_os = "linux", test)), allow(dead_code))]
fn high_water(status: &str) -> Option<u64> {
    let rest = status
        .lines()
        .find_map(|line| line.strip_prefix("VmHWM:"))?;
    let kilobytes: u64 = rest.trim().strip_suffix("kB")?.trim().parse().ok()?;
    kilobytes.checked_mul(1024)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_high_water_mark_is_read_from_the_status_text() {
        let status = "Name:\toliv\nVmPeak:\t 2000000 kB\nVmHWM:\t  614400 kB\nVmRSS:\t  100 kB\n";
        assert_eq!(high_water(status), Some(614_400 * 1024));
        assert_eq!(high_water("Name:\toliv\nVmRSS:\t 100 kB\n"), None);
        assert_eq!(high_water("VmHWM:\t many kB\n"), None);
        assert_eq!(high_water("VmHWM:\t 12\n"), None);
    }

    #[test]
    fn this_process_has_a_peak_where_the_system_reports_one() {
        let reported = cfg!(any(windows, target_os = "linux"));
        assert_eq!(peak_bytes().is_some(), reported);
        if let Some(bytes) = peak_bytes() {
            // A test binary holds at least a megabyte and less than a terabyte.
            assert!((1 << 20..1 << 40).contains(&bytes), "{bytes}");
        }
    }
}
