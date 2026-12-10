//! Windows' Filter Keys shortcut is holding Right Shift for 8 seconds, the
//! same key a long dictation is held on. Windows then asks "Do you want to
//! turn on Filter Keys?": the prompt takes the focus and the key's further
//! events, so the release never reaches the hook and the text would be pasted
//! into the prompt. Windows decides when the key goes down (turning the
//! shortcut off after that does not stop the prompt; measured in a Windows 11
//! VM), so it has to be off before the dictation starts.
//!
//! Only with the user's yes, `[windows] pause_filter_keys_shortcut = true`, the
//! daemon turns that shortcut off when it starts. Only the shortcut: Filter
//! Keys itself is untouched. Only for this sign-in: nothing is saved to the
//! user's profile, so Windows puts the saved setting back at the next sign-in,
//! and the uninstaller puts it back at once.

use std::ffi::c_void;

use windows_sys::Win32::UI::Accessibility::FILTERKEYS;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    FKF_HOTKEYACTIVE, SPI_GETFILTERKEYS, SPI_SETFILTERKEYS, SystemParametersInfoW,
};

fn read() -> Result<FILTERKEYS, String> {
    let mut keys = FILTERKEYS {
        cbSize: size_of::<FILTERKEYS>() as u32,
        ..FILTERKEYS::default()
    };
    let ok = unsafe {
        SystemParametersInfoW(
            SPI_GETFILTERKEYS,
            keys.cbSize,
            (&raw mut keys).cast::<c_void>(),
            0,
        )
    };
    if ok == 0 {
        return Err(format!(
            "reading the Filter Keys settings: {}",
            std::io::Error::last_os_error()
        ));
    }
    Ok(keys)
}

/// Whether holding Right Shift for 8 seconds brings up the Filter Keys prompt.
pub fn shortcut_on() -> Result<bool, String> {
    Ok(read()?.dwFlags & FKF_HOTKEYACTIVE != 0)
}

/// Turn the shortcut off for this sign-in. Ok(false): it was off already.
pub fn pause_shortcut() -> Result<bool, String> {
    let mut keys = read()?;
    if keys.dwFlags & FKF_HOTKEYACTIVE == 0 {
        return Ok(false);
    }
    keys.dwFlags &= !FKF_HOTKEYACTIVE;
    // No SPIF_UPDATEINIFILE: the user's saved setting is left as it is.
    let ok = unsafe {
        SystemParametersInfoW(
            SPI_SETFILTERKEYS,
            keys.cbSize,
            (&raw mut keys).cast::<c_void>(),
            0,
        )
    };
    if ok == 0 {
        return Err(format!(
            "turning the Filter Keys shortcut off: {}",
            std::io::Error::last_os_error()
        ));
    }
    Ok(true)
}

/// At daemon start: what `[windows] pause_filter_keys_shortcut` asks for,
/// and a line for the log.
pub fn apply(pause: bool) -> String {
    if !pause {
        return match shortcut_on() {
            Ok(true) => "Filter Keys shortcut is on: a dictation held past 8 s ends at Windows' prompt ([windows] pause_filter_keys_shortcut in docs/WINDOWS.md)".into(),
            Ok(false) => "Filter Keys shortcut is off".into(),
            Err(e) => e,
        };
    }
    match pause_shortcut() {
        Ok(true) => "Filter Keys shortcut turned off until sign-out ([windows] pause_filter_keys_shortcut = true); Filter Keys itself and the saved setting are unchanged".into(),
        Ok(false) => "Filter Keys shortcut is off already".into(),
        Err(e) => e,
    }
}
