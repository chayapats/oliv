//! The speech model's files: which ones, where they are kept, and fetching
//! them from Hugging Face on request.
//!
//! The model is VISAI OpenSpeech (offline, research preview) by VISAI AI in
//! PyThaiNLP's int8 ONNX export, both licensed CC BY-SA 4.0 (see
//! `rust/crates/oliv-openspeech/MODEL.md`). OLIV does not change or
//! redistribute the files: each user's computer downloads them from the
//! publishers' own repositories, at revisions pinned here, and every file is
//! checked against the SHA-256 written below before it is used.

use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// One file of a Hugging Face model repository at a pinned revision.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ModelFile {
    pub repo: &'static str,
    pub revision: &'static str,
    pub name: &'static str,
    pub bytes: u64,
    /// Lower-case hex SHA-256 of the whole file.
    pub sha256: &'static str,
}

/// The int8 graphs and their spec. Must stay the revision the Mac app uses
/// (`rust/crates/oliv-sidecar/src/openspeech.rs`, `macos/OLIV/ModelState.swift`).
pub const INT8_REPO: &str = "pythainlp/pythaiasr-visai-openspeech-offline-flash-preview-onnx";
pub const INT8_REVISION: &str = "8eec9daaaf1073b9f5a30e51387fd4735d56579e";
/// The tokenizer, which the int8 repository does not carry: VISAI's own.
pub const TOKENIZER_REPO: &str = "VISAI-AI/visai-openspeech-offline-flash-preview";
pub const TOKENIZER_REVISION: &str = "60b38667eb8ba881d532c18037aa3228a5f82e85";

const fn int8(name: &'static str, bytes: u64, sha256: &'static str) -> ModelFile {
    ModelFile {
        repo: INT8_REPO,
        revision: INT8_REVISION,
        name,
        bytes,
        sha256,
    }
}

const fn visai(name: &'static str, bytes: u64, sha256: &'static str) -> ModelFile {
    ModelFile {
        repo: TOKENIZER_REPO,
        revision: TOKENIZER_REVISION,
        name,
        bytes,
        sha256,
    }
}

/// Everything the OpenSpeech int8 engine reads, plus each repository's model
/// card (its licence and attribution, kept beside the files). Small files
/// first, so a wrong address or revision fails before the long downloads.
pub const OPENSPEECH_INT8: [ModelFile; 8] = [
    int8(
        "README.md",
        183,
        "c14c3b5fbdc58700dbd2489e589c0ae34b43037374b0fb26dae0a0598002dc1d",
    ),
    visai(
        "README.md",
        11_787,
        "c340beae12636840f94f10e1b2ba377562e240ea0ea671853230ae89eaa0309b",
    ),
    int8(
        "spec.json",
        213_429,
        "dbffe1b3eb828259fae4aa581bc51bb5b897a01f63eadbfc13a003c4f6c802f2",
    ),
    visai(
        "tokenizer.model",
        437_113,
        "09932f3fff6cd869cc91de5bfb4f76599bff373e22bc1d26fe334a21dba3775f",
    ),
    int8(
        "cross_kv3.int8.onnx",
        7_161_940,
        "e0d01be8685166ccb301af43f91a4bb73cc3bf6421cb89c6f24bf5ac299094f6",
    ),
    int8(
        "dec_lean_argmax.int8.onnx",
        134_576_482,
        "7c01d98a8861da979a20f09dc0d32d118b63b24026c05e88a58818d5ab35e812",
    ),
    int8(
        "dec_prefill_argmax.int8.onnx",
        134_651_240,
        "bf78cd0d1fd1a7097b08193a1419c82a306a5c456712dd2575b0c3f8406f2ba3",
    ),
    int8(
        "encoder5.int8.onnx",
        267_619_134,
        "fd6ac5d43b2e8606436f64c3878f02b5f0aa7e7084e99e1feb4de4a8e137a325",
    ),
];

/// Where the files are fetched from.
pub const HUGGING_FACE: &str = "https://huggingface.co";
/// Sent with every download. No account, token or machine detail goes along.
const USER_AGENT: &str = concat!("oliv-desktop/", env!("CARGO_PKG_VERSION"));

/// Bytes asked for in one request. A request has one deadline
/// ([`REQUEST_DEADLINE`]), so a stalled connection ends within it, and a
/// download that stops for any reason continues from the bytes already kept.
const CHUNK: u64 = 8 * 1024 * 1024;
/// 8 MiB in five minutes is about 28 kB/s: slower than that is treated as stalled.
const REQUEST_DEADLINE: Duration = Duration::from_secs(300);
/// Failed requests in a row, with no byte gained between them, before giving up.
const ATTEMPTS: u32 = 5;

/// How far a download has got, over all files (files already there count).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Progress {
    pub file: &'static str,
    pub done: u64,
    pub total: u64,
}

impl Progress {
    pub fn percent(&self) -> u8 {
        if self.total == 0 {
            return 100;
        }
        (self.done.min(self.total) * 100 / self.total) as u8
    }
}

/// What is wrong with a file of the store.
#[derive(Clone, Debug, PartialEq)]
pub enum Problem {
    Missing,
    /// On disk with another length.
    Size(u64),
    /// On disk with the right length and other contents.
    Checksum,
    Unreadable(String),
}

impl std::fmt::Display for Problem {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Problem::Missing => f.write_str("not downloaded"),
            Problem::Size(found) => write!(f, "wrong size ({found} bytes)"),
            Problem::Checksum => f.write_str("checksum mismatch"),
            Problem::Unreadable(why) => write!(f, "unreadable ({why})"),
        }
    }
}

/// The folder the model files live in.
#[derive(Clone, Debug)]
pub struct Store {
    root: PathBuf,
    files: &'static [ModelFile],
    chunk: u64,
    pause: Duration,
}

fn env_path(name: &str) -> Option<PathBuf> {
    std::env::var_os(name)
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
}

/// `OLIV_MODELS_DIR`, else `%LOCALAPPDATA%\oliv\models` on Windows and
/// `${XDG_DATA_HOME:-~/.local/share}/oliv/models` elsewhere.
pub fn default_root() -> Result<PathBuf, String> {
    let absolute = |name: &str, dir: PathBuf| {
        if dir.is_absolute() {
            Ok(dir)
        } else {
            Err(format!("{name} must be an absolute directory"))
        }
    };
    if let Some(dir) = env_path("OLIV_MODELS_DIR") {
        return absolute("OLIV_MODELS_DIR", dir);
    }
    #[cfg(windows)]
    let base = absolute(
        "LOCALAPPDATA",
        env_path("LOCALAPPDATA").ok_or("LOCALAPPDATA must be an absolute directory")?,
    )?;
    #[cfg(not(windows))]
    let base = match env_path("XDG_DATA_HOME") {
        Some(dir) => absolute("XDG_DATA_HOME", dir)?,
        None => env_path("HOME")
            .ok_or("HOME is not set")?
            .join(".local/share"),
    };
    Ok(base.join("oliv").join("models"))
}

/// `HF_ENDPOINT` (a mirror, as Hugging Face's own tools read it), else
/// [`HUGGING_FACE`]. A mirror cannot change what is accepted: every file is
/// still checked against its pinned SHA-256.
pub fn endpoint() -> Result<String, String> {
    match std::env::var("HF_ENDPOINT") {
        Ok(url) if !url.trim().is_empty() => {
            let url = url.trim().trim_end_matches('/');
            if url.starts_with("https://") || url.starts_with("http://") {
                Ok(url.to_string())
            } else {
                Err("HF_ENDPOINT must be an http(s) URL".into())
            }
        }
        _ => Ok(HUGGING_FACE.to_string()),
    }
}

pub fn sha256_hex(digest: &[u8]) -> String {
    digest.iter().map(|b| format!("{b:02x}")).collect()
}

/// SHA-256 of a file, as lower-case hex. `read` hears each block's length.
pub fn sha256_file(path: &Path, read: &mut dyn FnMut(u64)) -> std::io::Result<String> {
    let mut file = fs::File::open(path)?;
    let mut hash = ring::digest::Context::new(&ring::digest::SHA256);
    let mut block = vec![0u8; 1 << 20];
    loop {
        let n = file.read(&mut block)?;
        if n == 0 {
            return Ok(sha256_hex(hash.finish().as_ref()));
        }
        hash.update(&block[..n]);
        read(n as u64);
    }
}

/// One request's failure: worth another try, or not.
enum Fault {
    Again(String),
    Stop(String),
}

/// Held while this process downloads; a second downloader is refused.
pub struct DownloadLock(#[allow(dead_code)] fs::File);

impl Store {
    /// The OpenSpeech int8 files under [`default_root`].
    pub fn open() -> Result<Store, String> {
        Ok(Store::at(default_root()?, &OPENSPEECH_INT8))
    }

    pub fn at(root: PathBuf, files: &'static [ModelFile]) -> Store {
        Store {
            root,
            files,
            chunk: CHUNK,
            pause: Duration::from_secs(2),
        }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn files(&self) -> &'static [ModelFile] {
        self.files
    }

    fn dir(&self, repo: &str, revision: &str) -> PathBuf {
        self.root.join(repo.replace('/', "--")).join(revision)
    }

    pub fn path(&self, file: &ModelFile) -> PathBuf {
        self.dir(file.repo, file.revision).join(file.name)
    }

    /// The folder with `spec.json` and the graphs.
    pub fn model_dir(&self) -> PathBuf {
        self.dir(INT8_REPO, INT8_REVISION)
    }

    pub fn tokenizer(&self) -> PathBuf {
        self.dir(TOKENIZER_REPO, TOKENIZER_REVISION)
            .join("tokenizer.model")
    }

    /// There with the pinned length. A file only gets its final name after
    /// its checksum passed, so this is the everyday readiness test;
    /// [`Store::verify`] reads every byte again.
    pub fn present(&self, file: &ModelFile) -> bool {
        fs::metadata(self.path(file)).is_ok_and(|m| m.is_file() && m.len() == file.bytes)
    }

    pub fn missing(&self) -> Vec<&'static ModelFile> {
        self.files.iter().filter(|f| !self.present(f)).collect()
    }

    pub fn ready(&self) -> bool {
        self.missing().is_empty()
    }

    pub fn total_bytes(&self) -> u64 {
        self.files.iter().map(|f| f.bytes).sum()
    }

    /// Bytes still to fetch, counting what an interrupted download kept.
    pub fn bytes_to_fetch(&self) -> u64 {
        self.missing()
            .iter()
            .map(|f| {
                f.bytes
                    .saturating_sub(file_len(&part_path(&self.path(f))).min(f.bytes))
            })
            .sum()
    }

    /// Read every file again and compare it with its pinned SHA-256.
    /// `read` hears the bytes hashed so far, over all files.
    pub fn verify(&self, read: &mut dyn FnMut(u64)) -> Vec<(&'static ModelFile, Problem)> {
        let mut done = 0;
        let mut problems = Vec::new();
        for file in self.files {
            let path = self.path(file);
            let problem = match fs::metadata(&path) {
                Err(_) => Some(Problem::Missing),
                Ok(m) if m.len() != file.bytes => Some(Problem::Size(m.len())),
                Ok(_) => match sha256_file(&path, &mut |n| {
                    done += n;
                    read(done);
                }) {
                    Ok(found) if found == file.sha256 => None,
                    Ok(_) => Some(Problem::Checksum),
                    Err(e) => Some(Problem::Unreadable(e.to_string())),
                },
            };
            if let Some(problem) = problem {
                problems.push((file, problem));
            }
        }
        problems
    }

    fn lock(&self) -> Result<DownloadLock, String> {
        fs::create_dir_all(&self.root).map_err(|e| format!("{}: {e}", self.root.display()))?;
        let path = self.root.join("download.lock");
        let file = OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(&path)
            .map_err(|e| format!("{}: {e}", path.display()))?;
        match file.try_lock() {
            Ok(()) => Ok(DownloadLock(file)),
            Err(fs::TryLockError::WouldBlock) => {
                Err("another oliv process is downloading the model".into())
            }
            Err(fs::TryLockError::Error(e)) => Err(format!("{}: {e}", path.display())),
        }
    }

    fn progress_path(&self) -> PathBuf {
        self.root.join("download.progress")
    }

    /// The percent another process's download has reached, when one is
    /// running (0 until it has written its first figure).
    pub fn downloading(&self) -> Option<u8> {
        if !self.root.is_dir() || self.lock().is_ok() {
            return None;
        }
        let text = fs::read_to_string(self.progress_path()).unwrap_or_default();
        let mut numbers = text.split_whitespace().map(str::parse::<u64>);
        Some(match (numbers.next(), numbers.next()) {
            (Some(Ok(done)), Some(Ok(total))) => Progress {
                file: "",
                done,
                total,
            }
            .percent(),
            _ => 0,
        })
    }

    /// Fetch every missing file from `endpoint`, continuing any earlier
    /// attempt, and check each against its SHA-256 before it gets its name.
    /// Files already there are left alone. Safe to run again after any
    /// failure; only one download runs at a time.
    pub fn download(
        &self,
        endpoint: &str,
        progress: &mut dyn FnMut(Progress),
    ) -> Result<(), String> {
        let _lock = self.lock()?;
        let agent: ureq::Agent = ureq::Agent::config_builder()
            .user_agent(USER_AGENT)
            // Hugging Face answers with a redirect to its storage host.
            .max_redirects(8)
            .http_status_as_error(false)
            .timeout_connect(Some(Duration::from_secs(30)))
            .timeout_recv_response(Some(Duration::from_secs(60)))
            .timeout_global(Some(REQUEST_DEADLINE))
            .build()
            .into();
        let total = self.total_bytes();
        let mut done: u64 = self
            .files
            .iter()
            .filter(|f| self.present(f))
            .map(|f| f.bytes)
            .sum();
        let mut noted = Instant::now() - Duration::from_secs(1);
        let result = (|| {
            for file in self.files {
                if self.present(file) {
                    continue;
                }
                let before = done;
                self.fetch(&agent, endpoint, file, &mut |have| {
                    done = before + have;
                    progress(Progress {
                        file: file.name,
                        done,
                        total,
                    });
                    // For a daemon asked to dictate meanwhile (`downloading`).
                    if noted.elapsed() >= Duration::from_millis(500) {
                        noted = Instant::now();
                        let _ = fs::write(self.progress_path(), format!("{done} {total}"));
                    }
                })?;
                done = before + file.bytes;
            }
            Ok(())
        })();
        let _ = fs::remove_file(self.progress_path());
        result
    }

    fn fetch(
        &self,
        agent: &ureq::Agent,
        endpoint: &str,
        file: &ModelFile,
        have_now: &mut dyn FnMut(u64),
    ) -> Result<(), String> {
        let dest = self.path(file);
        let part = part_path(&dest);
        let label = format!("{}/{}", file.repo, file.name);
        if let Some(dir) = dest.parent() {
            fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
        }
        let url = format!(
            "{endpoint}/{}/resolve/{}/{}",
            file.repo, file.revision, file.name
        );
        let mut failures = 0;
        loop {
            let mut have = file_len(&part);
            if have > file.bytes {
                // Not a prefix of this file: start over.
                fs::remove_file(&part).map_err(|e| format!("{}: {e}", part.display()))?;
                have = 0;
            }
            have_now(have);
            if have == file.bytes {
                break;
            }
            match self.request(agent, &url, &part, have, file.bytes, have_now) {
                Ok(()) => {}
                Err(Fault::Stop(why)) => return Err(format!("{label}: {why}")),
                Err(Fault::Again(why)) => {
                    if file_len(&part) > have {
                        failures = 0;
                    }
                    failures += 1;
                    if failures >= ATTEMPTS {
                        return Err(format!(
                            "{label}: {why} (what was downloaded is kept; run the download again to continue)"
                        ));
                    }
                    std::thread::sleep(self.pause * failures);
                }
            }
        }
        let found = sha256_file(&part, &mut |_| {}).map_err(|e| format!("{label}: {e}"))?;
        if found != file.sha256 {
            let _ = fs::remove_file(&part);
            return Err(format!(
                "{label}: the downloaded file does not match its pinned SHA-256 and was deleted"
            ));
        }
        fs::rename(&part, &dest).map_err(|e| format!("{}: {e}", dest.display()))
    }

    /// One ranged request, appended to `part`.
    fn request(
        &self,
        agent: &ureq::Agent,
        url: &str,
        part: &Path,
        have: u64,
        total: u64,
        have_now: &mut dyn FnMut(u64),
    ) -> Result<(), Fault> {
        let last = (have + self.chunk).min(total) - 1;
        let mut response = agent
            .get(url)
            .header("Range", &format!("bytes={have}-{last}"))
            .call()
            .map_err(|e| {
                Fault::Again(match e {
                    ureq::Error::Timeout(_) => "the connection timed out".to_string(),
                    _ => "network or TLS error".to_string(),
                })
            })?;
        let status = response.status().as_u16();
        let (mut have, want) = match status {
            206 => {
                let range = response
                    .headers()
                    .get("Content-Range")
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or_default();
                if !range.starts_with(&format!("bytes {have}-")) {
                    return Err(Fault::Again("unexpected byte range".into()));
                }
                if range
                    .rsplit('/')
                    .next()
                    .and_then(|n| n.parse::<u64>().ok())
                    .is_some_and(|n| n != total)
                {
                    return Err(Fault::Stop(
                        "the file at the pinned revision has another size".into(),
                    ));
                }
                (have, last + 1 - have)
            }
            // The whole file, whatever was asked: keep it from the start.
            200 => (0, total),
            401 | 403 => {
                return Err(Fault::Stop(format!(
                    "HTTP {status}: access to the model repository was refused"
                )));
            }
            404 => {
                return Err(Fault::Stop(
                    "HTTP 404: not found at the pinned revision".into(),
                ));
            }
            416 => {
                let _ = fs::remove_file(part);
                return Err(Fault::Again("HTTP 416: range refused".into()));
            }
            408 | 429 | 500..=599 => {
                return Err(Fault::Again(format!(
                    "HTTP {status}: the server is busy or unavailable"
                )));
            }
            _ => return Err(Fault::Stop(format!("HTTP {status}: unexpected reply"))),
        };
        let disk = |e: std::io::Error| Fault::Stop(format!("{}: {e}", part.display()));
        let mut out = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(have == 0)
            .append(have > 0)
            .open(part)
            .map_err(disk)?;
        let mut body = response.body_mut().as_reader().take(want);
        let mut block = vec![0u8; 64 * 1024];
        loop {
            let n = match body.read(&mut block) {
                Ok(0) => break,
                Ok(n) => n,
                // What arrived before the break is kept; the next request
                // continues after it.
                Err(_) => {
                    let _ = out.flush();
                    return Err(Fault::Again("the connection was interrupted".into()));
                }
            };
            out.write_all(&block[..n]).map_err(disk)?;
            have += n as u64;
            have_now(have);
        }
        out.sync_all().map_err(disk)
    }
}

fn file_len(path: &Path) -> u64 {
    fs::metadata(path).map_or(0, |m| m.len())
}

/// `<name>.part` beside the file: what a download has received so far.
fn part_path(dest: &Path) -> PathBuf {
    let mut name = dest.file_name().unwrap_or_default().to_os_string();
    name.push(".part");
    dest.with_file_name(name)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader};
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex};

    static NEXT: AtomicUsize = AtomicUsize::new(0);

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "oliv-models-test-{}-{}-{name}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = fs::remove_dir_all(&dir);
        dir
    }

    fn body(len: usize, seed: u8) -> Vec<u8> {
        (0..len)
            .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
            .collect()
    }

    fn digest(bytes: &[u8]) -> &'static str {
        let hex = sha256_hex(ring::digest::digest(&ring::digest::SHA256, bytes).as_ref());
        Box::leak(hex.into_boxed_str())
    }

    fn listed(files: &[(&'static str, &[u8])]) -> &'static [ModelFile] {
        Box::leak(
            files
                .iter()
                .map(|(name, bytes)| ModelFile {
                    repo: "owner/model",
                    revision: "rev1",
                    name,
                    bytes: bytes.len() as u64,
                    sha256: digest(bytes),
                })
                .collect::<Vec<_>>()
                .into_boxed_slice(),
        )
    }

    #[derive(Clone, Copy, PartialEq)]
    enum Mode {
        Ranges,
        /// Answer every request with the whole file.
        Whole,
        /// Promise the range, send half of it, close: the first N requests.
        Cut(usize),
        /// Redirect `/owner/...` to `/storage/...`, as Hugging Face does.
        Redirect,
        Status(u16),
    }

    /// A loopback file server; returns its address and the request lines seen.
    fn serve(files: Vec<(&'static str, Vec<u8>)>, mode: Mode) -> (String, Arc<Mutex<Vec<String>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let seen = Arc::new(Mutex::new(Vec::new()));
        let log = Arc::clone(&seen);
        std::thread::spawn(move || {
            let mut served = 0;
            for stream in listener.incoming() {
                let Ok(stream) = stream else { continue };
                let mut reader = BufReader::new(stream);
                let (mut first, mut range) = (String::new(), None);
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                    if first.is_empty() {
                        first = line.trim().to_string();
                    }
                    if let Some(v) = line.to_ascii_lowercase().strip_prefix("range: bytes=") {
                        let (a, b) = v.trim().split_once('-').unwrap();
                        range = Some((a.parse::<usize>().unwrap(), b.parse::<usize>().unwrap()));
                    }
                }
                log.lock()
                    .unwrap()
                    .push(format!("{first} {}", range.map_or(0, |r| r.0)));
                let path = first.split(' ').nth(1).unwrap_or_default().to_string();
                let mut stream = reader.into_inner();
                let name = path.rsplit('/').next().unwrap_or_default();
                let found = files.iter().find(|(n, _)| *n == name);
                served += 1;
                let reply = |head: String, bytes: &[u8]| {
                    let mut out = head.into_bytes();
                    out.extend_from_slice(bytes);
                    out
                };
                let out = match (mode, found, range) {
                    (Mode::Status(code), _, _) => reply(
                        format!(
                            "HTTP/1.1 {code} X\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        ),
                        &[],
                    ),
                    (_, None, _) => reply(
                        "HTTP/1.1 404 X\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".into(),
                        &[],
                    ),
                    (Mode::Redirect, Some(_), _) if path.starts_with("/owner/") => reply(
                        format!(
                            "HTTP/1.1 302 X\r\nLocation: /storage/{name}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        ),
                        &[],
                    ),
                    (Mode::Whole, Some((_, data)), _) | (_, Some((_, data)), None) => reply(
                        format!(
                            "HTTP/1.1 200 X\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                            data.len()
                        ),
                        data,
                    ),
                    (_, Some((_, data)), Some((a, b))) => {
                        let b = b.min(data.len() - 1);
                        let head = format!(
                            "HTTP/1.1 206 X\r\nContent-Range: bytes {a}-{b}/{}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                            data.len(),
                            b + 1 - a
                        );
                        let cut = matches!(mode, Mode::Cut(n) if served <= n);
                        let end = if cut { a + (b + 1 - a) / 2 } else { b + 1 };
                        reply(head, &data[a..end])
                    }
                };
                let _ = stream.write_all(&out);
            }
        });
        (url, seen)
    }

    fn store(root: &Path, files: &'static [ModelFile]) -> Store {
        Store {
            root: root.to_path_buf(),
            files,
            chunk: 1000,
            pause: Duration::from_millis(1),
        }
    }

    #[test]
    fn the_pinned_list_is_what_the_engine_and_the_mac_app_use() {
        for graph in oliv_openspeech::GRAPHS {
            assert!(
                OPENSPEECH_INT8
                    .iter()
                    .any(|f| f.repo == INT8_REPO && f.name == graph),
                "{graph}"
            );
        }
        let store = Store::at(PathBuf::from("/m"), &OPENSPEECH_INT8);
        assert!(store.model_dir().ends_with(format!(
            "pythainlp--pythaiasr-visai-openspeech-offline-flash-preview-onnx/{INT8_REVISION}"
        )));
        assert!(store.tokenizer().ends_with(format!(
            "VISAI-AI--visai-openspeech-offline-flash-preview/{TOKENIZER_REVISION}/tokenizer.model"
        )));
        assert_eq!(store.total_bytes(), 544_671_308);
        for file in OPENSPEECH_INT8 {
            assert_eq!(file.sha256.len(), 64, "{}", file.name);
        }
        // The Mac app's Rust worker and Swift model list pin the same revisions.
        let sidecar = include_str!("../../../rust/crates/oliv-sidecar/src/openspeech.rs");
        let swift = include_str!("../../../macos/OLIV/ModelState.swift");
        for pinned in [INT8_REPO, INT8_REVISION, TOKENIZER_REPO, TOKENIZER_REVISION] {
            assert!(sidecar.contains(pinned), "sidecar lacks {pinned}");
            assert!(swift.contains(pinned), "Mac app lacks {pinned}");
        }
    }

    #[test]
    fn a_download_arrives_in_ranges_is_checked_and_reports_progress() {
        let (small, large) = (body(700, 1), body(4321, 2));
        let files = listed(&[("spec.json", &small), ("graph.onnx", &large)]);
        let (url, seen) = serve(
            vec![("spec.json", small.clone()), ("graph.onnx", large.clone())],
            Mode::Ranges,
        );
        let root = scratch("ranges");
        let store = store(&root, files);
        assert_eq!(store.missing().len(), 2);
        assert_eq!(store.bytes_to_fetch(), 5021);
        let mut reports = Vec::new();
        store.download(&url, &mut |p| reports.push(p)).unwrap();
        assert!(store.ready());
        assert_eq!(fs::read(store.path(&files[1])).unwrap(), large);
        assert_eq!(
            store.path(&files[0]),
            root.join("owner--model/rev1/spec.json")
        );
        assert!(store.verify(&mut |_| {}).is_empty());
        // 700 bytes in one request, 4321 in five; the address is the pinned one.
        let seen = seen.lock().unwrap();
        assert_eq!(seen.len(), 6, "{seen:?}");
        assert!(seen[0].starts_with("GET /owner/model/resolve/rev1/spec.json "));
        assert!(seen[5].ends_with(" 4000"), "{seen:?}");
        let last = reports.last().unwrap();
        assert_eq!((last.done, last.total, last.percent()), (5021, 5021, 100));
        assert!(reports.windows(2).all(|w| w[0].done <= w[1].done));
        // Nothing is left behind, and a second run asks the server nothing.
        assert!(!root.join("download.progress").exists());
        assert!(!part_path(&store.path(&files[1])).exists());
        drop(seen);
        store.download("http://127.0.0.1:9", &mut |_| {}).unwrap();
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn an_interrupted_download_continues_from_what_it_kept() {
        let data = body(3500, 3);
        let files = listed(&[("graph.onnx", &data)]);
        let (url, seen) = serve(vec![("graph.onnx", data.clone())], Mode::Ranges);
        let root = scratch("resume");
        let store = store(&root, files);
        let dest = store.path(&files[0]);
        fs::create_dir_all(dest.parent().unwrap()).unwrap();
        fs::write(part_path(&dest), &data[..2200]).unwrap();
        assert_eq!(store.bytes_to_fetch(), 1300);
        let mut first = None;
        store
            .download(&url, &mut |p| {
                first.get_or_insert(p.done);
            })
            .unwrap();
        assert_eq!(first, Some(2200));
        assert_eq!(fs::read(&dest).unwrap(), data);
        let seen = seen.lock().unwrap();
        assert_eq!(seen.len(), 2, "{seen:?}");
        assert!(seen[0].ends_with(" 2200"), "{seen:?}");
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_connection_cut_mid_range_is_tried_again_without_losing_bytes() {
        let data = body(2500, 4);
        let files = listed(&[("graph.onnx", &data)]);
        let (url, seen) = serve(vec![("graph.onnx", data.clone())], Mode::Cut(2));
        let root = scratch("cut");
        let store = store(&root, files);
        store.download(&url, &mut |_| {}).unwrap();
        assert_eq!(fs::read(store.path(&files[0])).unwrap(), data);
        // Two half answers (500 bytes each), then the rest in ranges.
        let seen = seen.lock().unwrap();
        assert!(
            seen[1].ends_with(" 500") && seen[2].ends_with(" 1000"),
            "{seen:?}"
        );
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_server_without_ranges_and_a_redirect_both_work() {
        let data = body(2600, 5);
        let files = listed(&[("graph.onnx", &data)]);
        for mode in [Mode::Whole, Mode::Redirect] {
            let (url, seen) = serve(vec![("graph.onnx", data.clone())], mode);
            let root = scratch("whole");
            let store = store(&root, files);
            let dest = store.path(&files[0]);
            // A stale partial file must not end up in front of a whole-file answer.
            fs::create_dir_all(dest.parent().unwrap()).unwrap();
            fs::write(part_path(&dest), &data[..100]).unwrap();
            store.download(&url, &mut |_| {}).unwrap();
            assert_eq!(fs::read(&dest).unwrap(), data);
            if mode == Mode::Redirect {
                assert!(seen.lock().unwrap()[1].starts_with("GET /storage/graph.onnx "));
            }
            fs::remove_dir_all(root).unwrap();
        }
    }

    #[test]
    fn a_file_that_fails_its_checksum_is_deleted_and_never_named() {
        let data = body(1500, 6);
        let files = listed(&[("graph.onnx", &data)]);
        let mut wrong = data.clone();
        wrong[777] ^= 1;
        let (url, _) = serve(vec![("graph.onnx", wrong)], Mode::Ranges);
        let root = scratch("checksum");
        let store = store(&root, files);
        let error = store.download(&url, &mut |_| {}).unwrap_err();
        assert!(error.contains("SHA-256"), "{error}");
        let dest = store.path(&files[0]);
        assert!(!dest.exists() && !part_path(&dest).exists());
        assert!(!store.ready());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn refusals_stop_at_once_and_busy_servers_after_a_few_tries() {
        let data = body(1500, 7);
        let files = listed(&[("graph.onnx", &data)]);
        for (code, tries, text) in [
            (404, 1, "pinned revision"),
            (403, 1, "refused"),
            (503, 5, "run the download again"),
        ] {
            let (url, seen) = serve(vec![("graph.onnx", data.clone())], Mode::Status(code));
            let root = scratch("status");
            let error = store(&root, files).download(&url, &mut |_| {}).unwrap_err();
            assert!(error.contains(text), "{error}");
            assert!(error.starts_with("owner/model/graph.onnx: "), "{error}");
            assert_eq!(seen.lock().unwrap().len(), tries);
            fs::remove_dir_all(root).unwrap();
        }
    }

    #[test]
    fn verify_names_what_is_wrong_with_each_file() {
        let (a, b, c) = (body(300, 8), body(400, 9), body(500, 10));
        let files = listed(&[("a", &a), ("b", &b), ("c", &c)]);
        let root = scratch("verify");
        let store = store(&root, files);
        fs::create_dir_all(store.path(&files[0]).parent().unwrap()).unwrap();
        fs::write(store.path(&files[0]), &a[..299]).unwrap();
        let mut flipped = b.clone();
        flipped[0] ^= 0xff;
        fs::write(store.path(&files[1]), flipped).unwrap();
        let problems: Vec<_> = store
            .verify(&mut |_| {})
            .into_iter()
            .map(|(f, p)| (f.name, p))
            .collect();
        assert_eq!(
            problems,
            [
                ("a", Problem::Size(299)),
                ("b", Problem::Checksum),
                ("c", Problem::Missing)
            ]
        );
        // The everyday test goes by length: only the full check sees `b`.
        assert_eq!(store.missing().len(), 2);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn only_one_download_runs_and_others_can_see_how_far_it_is() {
        let data = body(100, 11);
        let files = listed(&[("a", &data)]);
        let root = scratch("lock");
        let store = store(&root, files);
        assert_eq!(store.downloading(), None);
        let held = store.lock().unwrap();
        assert_eq!(store.downloading(), Some(0));
        fs::write(store.progress_path(), "250 1000").unwrap();
        assert_eq!(store.downloading(), Some(25));
        let error = store
            .download("http://127.0.0.1:9", &mut |_| {})
            .unwrap_err();
        assert!(error.contains("another oliv process"), "{error}");
        drop(held);
        assert_eq!(store.downloading(), None);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn the_endpoint_is_hugging_face_unless_a_mirror_is_named() {
        // One test owns HF_ENDPOINT: tests in this binary run in parallel.
        unsafe { std::env::remove_var("HF_ENDPOINT") };
        assert_eq!(endpoint().unwrap(), "https://huggingface.co");
        unsafe { std::env::set_var("HF_ENDPOINT", "https://mirror.example/") };
        assert_eq!(endpoint().unwrap(), "https://mirror.example");
        unsafe { std::env::set_var("HF_ENDPOINT", "ftp://mirror.example") };
        assert!(endpoint().is_err());
        unsafe { std::env::remove_var("HF_ENDPOINT") };
    }
}
