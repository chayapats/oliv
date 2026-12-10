//! Microsoft ONNX Runtime (MIT), the library the model runs on. OLIV uses
//! Microsoft's own release build at one pinned version, installed beside the
//! `oliv` executable and always loaded by its full path: Windows ships an
//! older `onnxruntime.dll` of its own in System32, which must never be the
//! one that gets loaded.

use std::path::{Path, PathBuf};

/// The release the engine is built and measured against.
pub const VERSION: &str = "1.32.0";

/// The library's file name in an installation.
pub const LIBRARY: &str = if cfg!(windows) {
    "onnxruntime.dll"
} else if cfg!(target_os = "macos") {
    "libonnxruntime.dylib"
} else {
    "libonnxruntime.so"
};

/// Microsoft's release archive for this platform and the SHA-256 of the
/// library inside it (`lib/onnxruntime.dll`, `lib/libonnxruntime.so.1.32.0`),
/// from <https://github.com/microsoft/onnxruntime/releases/tag/v1.32.0>.
/// None where OLIV names no build (the library is then not checked).
pub const PINNED: Option<(&str, &str)> = if cfg!(all(windows, target_arch = "x86_64")) {
    Some((
        "onnxruntime-win-x64-1.32.0.zip",
        "348c3d29d6995eee37e3451825eaddb7ea7400be3afda6ca2286b12bc775f042",
    ))
} else if cfg!(all(windows, target_arch = "aarch64")) {
    Some((
        "onnxruntime-win-arm64-1.32.0.zip",
        "d9db6113549a3bd1eae55dbcb96bd95ee1f35c2823f39a42972664abab6517d2",
    ))
} else if cfg!(all(target_os = "linux", target_arch = "x86_64")) {
    Some((
        "onnxruntime-linux-x64-1.32.0.tgz",
        "4213d6d8c42ac4754865849cb139d31fc39127db6a326babf90bbc81a6eb52fc",
    ))
} else if cfg!(all(target_os = "linux", target_arch = "aarch64")) {
    Some((
        "onnxruntime-linux-aarch64-1.32.0.tgz",
        "fd1db07c49cb1ad11370ef4393a405eef959fa9622fb5b2880f85d025757e719",
    ))
} else {
    None
};

/// Where the library is looked for: `OLIV_ONNXRUNTIME_DYLIB` (evaluation and
/// tests), else beside the executable, else `../lib/oliv/` from it on Unix.
/// Always an absolute path, whether or not the file is there.
pub fn library_path() -> Result<PathBuf, String> {
    if let Some(path) = std::env::var_os("OLIV_ONNXRUNTIME_DYLIB").filter(|v| !v.is_empty()) {
        let path = PathBuf::from(path);
        return if path.is_absolute() {
            Ok(path)
        } else {
            Err("OLIV_ONNXRUNTIME_DYLIB must be an absolute path".into())
        };
    }
    let exe =
        std::env::current_exe().map_err(|e| format!("cannot locate the oliv executable: {e}"))?;
    let dir = exe
        .parent()
        .ok_or("cannot locate the oliv executable's folder")?;
    let beside = dir.join(LIBRARY);
    #[cfg(unix)]
    if !beside.is_file() {
        let shared = dir.join("../lib/oliv").join(LIBRARY);
        if shared.is_file() {
            return Ok(shared);
        }
    }
    Ok(beside)
}

/// What is known about the library file without loading it.
#[derive(Clone, Debug, PartialEq)]
pub enum State {
    Missing,
    /// The pinned build.
    Pinned,
    /// Another file than the pinned build (its SHA-256).
    Different(String),
    /// There, on a platform with no pinned build to compare with.
    Unchecked,
    Unreadable(String),
}

pub fn state(path: &Path) -> State {
    if !path.is_file() {
        return State::Missing;
    }
    let Some((_, pinned)) = PINNED else {
        return State::Unchecked;
    };
    match crate::models::sha256_file(path, &mut |_| {}) {
        Ok(found) if found == pinned => State::Pinned,
        Ok(found) => State::Different(found),
        Err(e) => State::Unreadable(e.to_string()),
    }
}

/// What to tell someone whose library file is there and still did not load.
/// On Windows the usual cause is the Visual C++ runtime the official build
/// links to, which a new Windows installation may lack.
pub fn load_hint() -> &'static str {
    if cfg!(all(windows, target_arch = "aarch64")) {
        "onnxruntime.dll needs the Microsoft Visual C++ runtime: install https://aka.ms/vs/17/release/vc_redist.arm64.exe"
    } else if cfg!(windows) {
        "onnxruntime.dll needs the Microsoft Visual C++ runtime: install https://aka.ms/vs/17/release/vc_redist.x64.exe"
    } else {
        "check that the file is Microsoft's ONNX Runtime build for this computer"
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_library_is_looked_for_by_an_absolute_path() {
        // One test owns the variable: tests in this binary run in parallel.
        unsafe { std::env::remove_var("OLIV_ONNXRUNTIME_DYLIB") };
        let path = library_path().unwrap();
        assert!(path.is_absolute());
        assert_eq!(path.file_name().unwrap(), LIBRARY);
        unsafe { std::env::set_var("OLIV_ONNXRUNTIME_DYLIB", "relative/onnxruntime.dll") };
        assert!(library_path().is_err());
        let named = std::env::temp_dir().join("somewhere").join(LIBRARY);
        unsafe { std::env::set_var("OLIV_ONNXRUNTIME_DYLIB", &named) };
        assert_eq!(library_path().unwrap(), named);
        unsafe { std::env::remove_var("OLIV_ONNXRUNTIME_DYLIB") };
    }

    #[test]
    fn a_file_is_compared_with_the_pinned_build() {
        let dir = std::env::temp_dir().join(format!("oliv-runtime-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join(LIBRARY);
        assert_eq!(state(&path), State::Missing);
        std::fs::write(&path, b"not the library").unwrap();
        match PINNED {
            Some(_) => assert!(matches!(state(&path), State::Different(h) if h.len() == 64)),
            None => assert_eq!(state(&path), State::Unchecked),
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn pinned_builds_are_named_for_the_pinned_version() {
        if let Some((archive, sha256)) = PINNED {
            assert!(archive.contains(VERSION));
            assert_eq!(sha256.len(), 64);
        }
    }
}
