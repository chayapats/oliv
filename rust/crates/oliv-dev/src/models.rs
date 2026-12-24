//! The models the shipped workers read, as the Mac app lays them out.
use std::io::Read;
use std::path::PathBuf;

/// The one speech engine of the shipped workers.
pub const ENGINE: &str = "oliv-typhoon-bi-v2";
pub const SPEECH: &str = "OLIV_WHISPER_MODEL_DIRECTORY";
pub const CLEANUP: &str = "OLIV_CLEANUP_MODEL_DIRECTORY";
pub const HEARING: &str = "OLIV_HEARING_FILE";

/// Where the model named by `variable` is: what the variable says, else the
/// app's own download.
pub fn path(variable: &str) -> Option<PathBuf> {
    if let Some(path) = std::env::var_os(variable) {
        return Some(path.into());
    }
    let part = match variable {
        SPEECH => "speech",
        CLEANUP => "polisher",
        _ => "hearing/audio.safetensors",
    };
    let models = PathBuf::from(std::env::var_os("HOME")?)
        .join("Library/Application Support/OLIV/models/oliv-x1")
        .join(part);
    models.exists().then_some(models)
}

/// The SHA-256 of every file of a model, names included: which weights a result
/// was made with. None when the model is not there.
pub fn fingerprint(variable: &str) -> Option<String> {
    let path = path(variable)?;
    let mut files: Vec<PathBuf> = if path.is_dir() {
        std::fs::read_dir(&path)
            .ok()?
            .filter_map(|entry| Some(entry.ok()?.path()))
            .filter(|file| file.is_file())
            .collect()
    } else {
        vec![path]
    };
    // An exFAT disk keeps a "._" companion beside every file.
    files.retain(|file| {
        file.file_name()
            .is_some_and(|name| !name.to_string_lossy().starts_with('.'))
    });
    files.sort();
    let mut digest = ring::digest::Context::new(&ring::digest::SHA256);
    let mut buffer = vec![0; 1 << 20];
    for file in &files {
        digest.update(file.file_name()?.as_encoded_bytes());
        digest.update(&[0]);
        digest.update(&std::fs::metadata(file).ok()?.len().to_le_bytes());
        let mut input = std::fs::File::open(file).ok()?;
        loop {
            let count = input.read(&mut buffer).ok()?;
            if count == 0 {
                break;
            }
            digest.update(&buffer[..count]);
        }
    }
    (!files.is_empty()).then(|| {
        let digest = digest.finish();
        digest.as_ref().iter().map(|b| format!("{b:02x}")).collect()
    })
}
