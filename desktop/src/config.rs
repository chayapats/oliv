//! `~/.config/oliv/config.toml`: whether speech becomes text on this computer
//! or on an OLIV server, where that server is and its token, and what each
//! dictation asks for. The file can hold the token, so it must be mode 600.
//! The daemon reads it again for every dictation, so edits apply at once.

#[cfg(unix)]
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use toml::{Table, Value};
use url::{Host, Url};

pub const DEFAULT_TIMEOUT: Duration = Duration::from_secs(120);

/// The token of `config.example.toml`: a `[server]` still holding it was
/// never filled in.
pub const PLACEHOLDER_TOKEN: &str = "PUT-YOUR-INDIVIDUAL-KEY-HERE";

/// Where speech becomes text.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Engine {
    /// On this computer: VISAI OpenSpeech int8 on the CPU.
    Local,
    /// On the OLIV server of `[server]`.
    Server,
}

impl Engine {
    pub fn as_str(self) -> &'static str {
        match self {
            Engine::Local => "local",
            Engine::Server => "server",
        }
    }
}

/// `[server]`: an OLIV server (oliv-api) and this device's key for it.
#[derive(Clone, PartialEq)]
pub struct Server {
    /// Base URL of oliv-api; public endpoints require HTTPS.
    pub url: String,
    pub token: String,
    pub request_timeout: Duration,
}

impl std::fmt::Debug for Server {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Server")
            .field("token", &"[redacted]")
            .finish_non_exhaustive()
    }
}

/// `[local]`: the on-device engine.
#[derive(Clone, Debug, PartialEq)]
pub struct Local {
    /// Threads per model run; 0 picks from this computer's cores.
    pub threads: usize,
    /// The model leaves memory after this long without a dictation and loads
    /// again at the next key press; zero keeps it loaded.
    pub unload_after: Duration,
    /// A language model for the cleanup step, when the user runs one.
    pub cleanup: Option<CleanupModel>,
}

/// `[local] cleanup_url`: a llama.cpp server on this computer.
#[derive(Clone, Debug, PartialEq)]
pub struct CleanupModel {
    /// `http://<loopback address>:<port>`, already checked.
    pub url: String,
    /// The longest one answer may take before the rules' text is used.
    pub timeout: Duration,
}

pub const DEFAULT_UNLOAD_MINUTES: u64 = 15;
pub const DEFAULT_CLEANUP_SECONDS: u64 = 15;

impl Default for Local {
    fn default() -> Self {
        Local {
            threads: 0,
            unload_after: Duration::from_secs(DEFAULT_UNLOAD_MINUTES * 60),
            cleanup: None,
        }
    }
}

/// `[windows]`: read only by the Windows client, accepted everywhere so one
/// file can move between computers.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Windows {
    /// Holding Right Shift for 8 seconds is also Windows' Filter Keys
    /// shortcut, whose prompt cuts a long dictation off. true (the user's yes):
    /// the daemon turns that shortcut off for the sign-in it runs in.
    pub pause_filter_keys_shortcut: bool,
}

#[derive(Clone, PartialEq)]
pub struct Config {
    pub engine: Engine,
    /// None when the file has no `[server]`.
    pub server: Option<Server>,
    pub local: Local,
    pub cleanup: bool,
    pub remove_fillers: bool,
    pub thai_format: bool,
    pub vocabulary: Vec<String>,
    /// `{spoken: written}` in file order (oliv-api applies them in order).
    pub replacements: Vec<(String, String)>,
    pub windows: Windows,
}

impl std::fmt::Debug for Config {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Config")
            .field("engine", &self.engine)
            .field("token", &"[redacted]")
            .finish_non_exhaustive()
    }
}

impl Config {
    /// The server to send audio to; an error when the file names none.
    pub fn server(&self) -> Result<&Server, String> {
        self.server
            .as_ref()
            .ok_or_else(|| "[server] is not set in config.toml".to_string())
    }
}

pub fn path() -> Result<PathBuf, String> {
    #[cfg(windows)]
    let base = crate::store::env_dir("APPDATA")?;
    #[cfg(unix)]
    let base = match std::env::var_os("XDG_CONFIG_HOME") {
        Some(d) if !d.is_empty() => PathBuf::from(d),
        _ => crate::store::home()?.join(".config"),
    };
    Ok(base.join("oliv/config.toml"))
}

fn table<'a>(t: &'a Table, name: &str) -> Result<Option<&'a Table>, String> {
    match t.get(name) {
        None => Ok(None),
        Some(Value::Table(s)) => Ok(Some(s)),
        Some(_) => Err(format!("[{name}] must be a table")),
    }
}

/// Reject keys we do not know, so a typo is an error instead of silently ignored.
fn known(t: &Table, section: &str, keys: &[&str]) -> Result<(), String> {
    match t.keys().find(|k| !keys.contains(&k.as_str())) {
        Some(k) if section.is_empty() => Err(format!("unknown section [{k}]")),
        Some(k) => Err(format!("unknown key {section}.{k}")),
        None => Ok(()),
    }
}

fn string(s: &Table, section: &str, key: &str) -> Result<String, String> {
    match s.get(key) {
        Some(Value::String(v)) => Ok(v.clone()),
        Some(_) => Err(format!("{section}.{key} must be a string")),
        None => Err(format!("{section}.{key} is missing")),
    }
}

fn flag(s: Option<&Table>, key: &str) -> Result<bool, String> {
    match s.and_then(|s| s.get(key)) {
        None => Ok(true),
        Some(Value::Boolean(b)) => Ok(*b),
        Some(_) => Err(format!("dictate.{key} must be true or false")),
    }
}

/// Public credentials must travel over verified TLS. Plain HTTP remains an
/// explicit development option for loopback, RFC1918 LANs and CGNAT IPs.
fn server_url(raw: &str) -> Result<String, String> {
    let bad =
        || "server.url must be an http(s) URL without credentials, query or fragment".to_string();
    // URL parsers repair these forms; refusing them avoids surprising endpoints.
    if raw.chars().any(|c| c.is_whitespace() || c.is_control()) || raw.contains('\\') {
        return Err(bad());
    }
    let authority = raw
        .split_once("://")
        .ok_or_else(bad)?
        .1
        .split('/')
        .next()
        .unwrap_or("");
    if authority.is_empty() || authority.contains('@') {
        return Err(bad());
    }
    let url = Url::parse(raw).map_err(|_| bad())?;
    if !matches!(url.scheme(), "http" | "https")
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
        || url.port() == Some(0)
    {
        return Err(bad());
    }
    let host = url.host().ok_or_else(bad)?;
    if let Host::Domain(name) = host {
        // URL parsing handles IDNA; validate the resulting DNS labels as well.
        if name.len() > 253
            || name
                .strip_suffix('.')
                .unwrap_or(name)
                .split('.')
                .any(|label| {
                    label.is_empty()
                        || label.len() > 63
                        || label.starts_with('-')
                        || label.ends_with('-')
                        || !label
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
                })
        {
            return Err("server.url has an invalid hostname".into());
        }
    }
    if url.scheme() == "http" {
        let private = match host {
            Host::Ipv4(ip) => {
                let [a, b, _, _] = ip.octets();
                ip.is_loopback() || ip.is_private() || (a == 100 && (64..=127).contains(&b))
            }
            Host::Ipv6(ip) => ip.is_loopback(),
            Host::Domain(name) => name == "localhost",
        };
        if !private {
            return Err("server.url requires https outside loopback/private IPv4 networks".into());
        }
    }
    Ok(url.as_str().trim_end_matches('/').to_string())
}

fn server(server: &Table) -> Result<Server, String> {
    known(server, "server", &["url", "token", "timeout_seconds"])?;
    let url = server_url(&string(server, "server", "url")?)?;
    let request_timeout = match server.get("timeout_seconds") {
        None => DEFAULT_TIMEOUT,
        Some(Value::Integer(n)) if (10..=180).contains(n) => Duration::from_secs(*n as u64),
        Some(_) => return Err("server.timeout_seconds must be whole seconds, 10 to 180".into()),
    };
    let token = string(server, "server", "token")?;
    if token.is_empty() || !token.bytes().all(|b| b.is_ascii_graphic()) {
        return Err("server.token must be printable ASCII without spaces".into());
    }
    Ok(Server {
        url,
        token,
        request_timeout,
    })
}

fn local(local: Option<&Table>) -> Result<Local, String> {
    let mut out = Local::default();
    let Some(local) = local else {
        return Ok(out);
    };
    known(
        local,
        "local",
        &[
            "threads",
            "unload_after_minutes",
            "cleanup_url",
            "cleanup_timeout_seconds",
        ],
    )?;
    match local.get("threads") {
        None => {}
        Some(Value::Integer(n)) if (0..=64).contains(n) => out.threads = *n as usize,
        Some(_) => return Err("local.threads must be a whole number, 0 (automatic) to 64".into()),
    }
    match local.get("unload_after_minutes") {
        None => {}
        Some(Value::Integer(n)) if (0..=1440).contains(n) => {
            out.unload_after = Duration::from_secs(*n as u64 * 60);
        }
        Some(_) => {
            return Err(
                "local.unload_after_minutes must be whole minutes, 0 (never) to 1440".into(),
            );
        }
    }
    let timeout = match local.get("cleanup_timeout_seconds") {
        None => DEFAULT_CLEANUP_SECONDS,
        Some(Value::Integer(n)) if (1..=120).contains(n) => *n as u64,
        Some(_) => {
            return Err("local.cleanup_timeout_seconds must be whole seconds, 1 to 120".into());
        }
    };
    match local.get("cleanup_url") {
        None => {}
        // An empty address is the same as none.
        Some(Value::String(url)) if url.trim().is_empty() => {}
        Some(Value::String(url)) => {
            out.cleanup = Some(CleanupModel {
                url: oliv_local::cleanup::loopback(url)
                    .map_err(|e| format!("local.cleanup_url: {e}"))?,
                timeout: Duration::from_secs(timeout),
            });
        }
        Some(_) => {
            return Err("local.cleanup_url must be text like \"http://127.0.0.1:8080\"".into());
        }
    }
    Ok(out)
}

/// `[engine] mode`, or without one: the server when `[server]` is filled in,
/// else this computer. A file that only ever held the example's placeholder
/// key has no server to talk to.
fn engine(engine: Option<&Table>, server: Option<&Server>) -> Result<Engine, String> {
    if let Some(engine) = engine {
        known(engine, "engine", &["mode"])?;
    }
    match engine.and_then(|e| e.get("mode")) {
        None => Ok(match server {
            Some(s) if s.token != PLACEHOLDER_TOKEN => Engine::Server,
            _ => Engine::Local,
        }),
        Some(Value::String(mode)) if mode == "local" => Ok(Engine::Local),
        Some(Value::String(mode)) if mode == "server" => match server {
            Some(_) => Ok(Engine::Server),
            None => Err("engine.mode is \"server\" but [server] is missing".into()),
        },
        Some(_) => Err("engine.mode must be \"local\" or \"server\"".into()),
    }
}

fn windows(windows: Option<&Table>) -> Result<Windows, String> {
    let Some(windows) = windows else {
        return Ok(Windows::default());
    };
    known(windows, "windows", &["pause_filter_keys_shortcut"])?;
    match windows.get("pause_filter_keys_shortcut") {
        None => Ok(Windows::default()),
        Some(Value::Boolean(pause)) => Ok(Windows {
            pause_filter_keys_shortcut: *pause,
        }),
        Some(_) => Err("windows.pause_filter_keys_shortcut must be true or false".into()),
    }
}

/// Parse the text of `config.toml`.
pub fn parse(text: &str) -> Result<Config, String> {
    let t: Table = text.parse().map_err(|_: toml::de::Error| {
        "invalid TOML in config (check syntax; values hidden)".to_string()
    })?;
    known(
        &t,
        "",
        &[
            "engine",
            "local",
            "server",
            "dictate",
            "replacements",
            "windows",
        ],
    )?;
    let server = table(&t, "server")?.map(server).transpose()?;
    let engine = engine(table(&t, "engine")?, server.as_ref())?;
    let local = local(table(&t, "local")?)?;
    let dictate = table(&t, "dictate")?;
    if let Some(d) = dictate {
        known(
            d,
            "dictate",
            &["cleanup", "remove_fillers", "thai_format", "vocabulary"],
        )?;
    }
    let vocabulary = match dictate.and_then(|d| d.get("vocabulary")) {
        None => Vec::new(),
        Some(Value::Array(a)) => a
            .iter()
            .map(|v| v.as_str().map(str::to_string))
            .collect::<Option<_>>()
            .ok_or("dictate.vocabulary must be a list of strings")?,
        Some(_) => return Err("dictate.vocabulary must be a list of strings".into()),
    };
    let replacements = match table(&t, "replacements")? {
        None => Vec::new(),
        Some(r) => r
            .iter()
            .map(|(k, v)| v.as_str().map(|v| (k.clone(), v.to_string())))
            .collect::<Option<_>>()
            .ok_or("[replacements] values must be strings")?,
    };
    Ok(Config {
        engine,
        server,
        local,
        cleanup: flag(dictate, "cleanup")?,
        remove_fillers: flag(dictate, "remove_fillers")?,
        thai_format: flag(dictate, "thai_format")?,
        vocabulary,
        replacements,
        windows: windows(table(&t, "windows")?)?,
    })
}

/// Read and parse `path`; it can hold the token, so group/other bits are
/// refused. No file at all is a client that was never pointed at a server:
/// every default, on this computer.
pub fn load_from(path: &Path) -> Result<Config, String> {
    if matches!(std::fs::metadata(path), Err(e) if e.kind() == std::io::ErrorKind::NotFound) {
        return parse("");
    }
    #[cfg(unix)]
    {
        let meta = std::fs::metadata(path).map_err(|e| format!("{}: {e}", path.display()))?;
        if meta.permissions().mode() & 0o077 != 0 {
            return Err(format!(
                "{} must be mode 600 (it holds the token)",
                path.display()
            ));
        }
    }
    let text = std::fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))?;
    parse(&text).map_err(|e| format!("{}: {e}", path.display()))
}

pub fn load() -> Result<Config, String> {
    load_from(&path()?)
}

#[cfg(test)]
mod tests {
    use super::*;

    const MIN: &str = "[server]\nurl = \"http://100.64.10.20:8083/\"\ntoken = \"abc\"\n";

    #[test]
    fn minimal_turns_every_pass_on() {
        let c = parse(MIN).unwrap();
        let server = c.server().unwrap();
        assert_eq!(server.url, "http://100.64.10.20:8083");
        assert_eq!(server.token, "abc");
        assert_eq!(server.request_timeout, Duration::from_secs(120));
        // A filled-in server and nothing said about the engine: the server.
        assert_eq!(c.engine, Engine::Server);
        assert!(c.cleanup && c.remove_fillers && c.thai_format);
        assert!(c.vocabulary.is_empty() && c.replacements.is_empty());
    }

    #[test]
    fn no_server_means_this_computer() {
        // Nothing at all, options only, and the example's untouched placeholder.
        for text in [
            "".to_string(),
            "[dictate]\nthai_format = false\n".to_string(),
            format!(
                "[server]\nurl = \"https://oliv.example.com\"\ntoken = \"{PLACEHOLDER_TOKEN}\"\n"
            ),
        ] {
            let c = parse(&text).unwrap();
            assert_eq!(c.engine, Engine::Local, "{text}");
            assert_eq!(c.local, Local::default());
        }
        let c = parse("").unwrap();
        assert!(c.server.is_none());
        assert!(c.server().unwrap_err().contains("[server]"));
        assert!(c.cleanup && c.remove_fillers && c.thai_format);
        assert_eq!(c.local.threads, 0);
        assert_eq!(c.local.unload_after, Duration::from_secs(15 * 60));
    }

    #[test]
    fn the_engine_can_be_chosen_either_way() {
        // A server stays configured while dictation runs on this computer.
        let c = parse(&format!("{MIN}[engine]\nmode = \"local\"\n")).unwrap();
        assert_eq!(c.engine, Engine::Local);
        assert_eq!(c.server().unwrap().token, "abc");
        let c = parse(&format!("[engine]\nmode = \"server\"\n{MIN}")).unwrap();
        assert_eq!(c.engine, Engine::Server);
        // Asked for by name, even the placeholder is sent (and refused by the server).
        let c = parse(&format!(
            "[engine]\nmode = \"server\"\n[server]\nurl = \"https://oliv.example.com\"\ntoken = \"{PLACEHOLDER_TOKEN}\"\n"
        ))
        .unwrap();
        assert_eq!(c.engine, Engine::Server);
        assert_eq!(Engine::Local.as_str(), "local");
        assert_eq!(Engine::Server.as_str(), "server");
    }

    #[test]
    fn local_engine_settings() {
        let c = parse("[local]\nthreads = 6\nunload_after_minutes = 0\n").unwrap();
        assert_eq!(c.engine, Engine::Local);
        assert_eq!(c.local.threads, 6);
        assert!(c.local.unload_after.is_zero());
        let c = parse("[local]\nunload_after_minutes = 90\n").unwrap();
        assert_eq!(c.local.unload_after, Duration::from_secs(5400));
        for bad in [
            "threads = -1",
            "threads = 65",
            "threads = \"4\"",
            "unload_after_minutes = 1441",
            "unload_after_minutes = 1.5",
            "thread = 4",
        ] {
            assert!(parse(&format!("[local]\n{bad}\n")).is_err(), "{bad}");
        }
    }

    #[test]
    fn the_cleanup_model_must_be_on_this_computer() {
        let c = parse("[local]\ncleanup_url = \"http://localhost:8080/\"\n").unwrap();
        assert_eq!(
            c.local.cleanup,
            Some(CleanupModel {
                url: "http://127.0.0.1:8080".into(),
                timeout: Duration::from_secs(DEFAULT_CLEANUP_SECONDS),
            })
        );
        let c = parse(
            "[local]\ncleanup_url = \"http://127.0.0.1:9000\"\ncleanup_timeout_seconds = 40\n",
        )
        .unwrap();
        assert_eq!(c.local.cleanup.unwrap().timeout, Duration::from_secs(40));
        // Not set, or left empty: the rules alone.
        for none in [
            "",
            "cleanup_url = \"\"",
            "cleanup_url = \"  \"",
            "cleanup_timeout_seconds = 5",
        ] {
            let c = parse(&format!("[local]\n{none}\n")).unwrap();
            assert_eq!(c.local.cleanup, None, "{none}");
        }
        for bad in [
            "cleanup_url = \"https://127.0.0.1:8080\"",
            "cleanup_url = \"http://192.168.1.10:8080\"",
            "cleanup_url = \"http://example.com:8080\"",
            "cleanup_url = \"http://127.0.0.1:8080/v1/chat/completions\"",
            "cleanup_url = 8080",
            "cleanup_timeout_seconds = 0",
            "cleanup_timeout_seconds = 121",
            "cleanup_timeout_seconds = \"15\"",
        ] {
            assert!(parse(&format!("[local]\n{bad}\n")).is_err(), "{bad}");
        }
        let error = parse("[local]\ncleanup_url = \"http://10.0.0.2:8080\"\n").unwrap_err();
        assert!(
            error.starts_with("local.cleanup_url:") && error.contains("on this computer"),
            "{error}"
        );
    }

    #[test]
    fn full() {
        let c = parse(&format!(
            "{MIN}[dictate]\nthai_format = false\nvocabulary = [\"Grafana\", \"คูเบอร์\"]\n\
             [replacements]\n\"ซี\" = \"C\"\n\"เอ\" = \"A\"\n\"บี\" = \"B\"\n"
        ))
        .unwrap();
        assert!(c.cleanup && c.remove_fillers && !c.thai_format);
        assert_eq!(c.vocabulary, ["Grafana", "คูเบอร์"]);
        // File order, not sorted.
        let keys: Vec<_> = c.replacements.iter().map(|(k, _)| k.as_str()).collect();
        assert_eq!(keys, ["ซี", "เอ", "บี"]);
        assert_eq!(c.replacements[0].1, "C");
    }

    #[test]
    fn example_config_parses() {
        // As installed: on this computer, no server, nothing secret in it.
        let text = include_str!("../config.example.toml");
        let c = parse(text).unwrap();
        assert_eq!(c.engine, Engine::Local);
        assert!(c.server.is_none());
        assert_eq!(c.local, Local::default());
        assert!(c.cleanup && c.remove_fillers && c.thai_format);
        // Its commented-out server lines are a valid server once uncommented.
        let with_server: String = text
            .lines()
            .map(|line| match line.strip_prefix("# ") {
                Some(rest)
                    if ["[server]", "url = ", "token = ", "timeout_seconds = "]
                        .iter()
                        .any(|key| rest.starts_with(key)) =>
                {
                    rest
                }
                _ => line,
            })
            .collect::<Vec<_>>()
            .join("\n");
        let c = parse(&with_server).unwrap();
        let server = c.server().unwrap();
        assert_eq!(server.url, "https://oliv.example.com");
        assert_eq!(server.token, PLACEHOLDER_TOKEN);
        assert_eq!(server.request_timeout, DEFAULT_TIMEOUT);
        // The example says "local" by name, so the placeholder changes nothing.
        assert_eq!(c.engine, Engine::Local);
    }

    #[test]
    fn public_https_and_private_http_urls() {
        for url in [
            "https://api.example.com",
            "https://API.example.com:8443/prefix/",
            "https://ตัวอย่าง.com",
            "https://127.0.0.1:8443",
            "http://localhost:8083",
            "http://127.0.0.1:8083",
            "http://127.12.34.56",
            "http://[::1]:8083",
            "http://10.0.0.1:8083",
            "http://172.16.0.1",
            "http://172.31.255.254",
            "http://192.168.1.2",
            "http://100.64.0.1",
            "http://100.127.255.254",
            "http://100.64.10.20:8083",
        ] {
            assert!(server_url(url).is_ok(), "{url}");
        }
        assert_eq!(
            server_url("https://API.example.com:8443/prefix/").unwrap(),
            "https://api.example.com:8443/prefix"
        );
    }

    #[test]
    fn rejects_public_plaintext_and_ambiguous_or_credential_urls() {
        for url in [
            "http://api.example.com",
            "http://8.8.8.8",
            "http://100.63.255.255",
            "http://100.128.0.1",
            "http://172.15.0.1",
            "http://172.32.0.1",
            "http://169.254.169.254",
            "http://0.0.0.0",
            "http://[2001:db8::1]",
            "http://localhost.example.com",
            "https://user:secret@api.example.com",
            "https://@api.example.com",
            "https://api.example.com?token=secret",
            "https://api.example.com/#secret",
            "https://api.example.com?",
            "https://api.example.com#",
            "https:///api.example.com",
            "https://api.example.com:0",
            "https://api.example.com:65536",
            "https://api..example.com",
            "https://api.example.com..",
            "https://bad_host.example.com",
            "https://-bad.example.com",
            "https://bad-.example.com",
            "https://api.example.com\\other",
            " https://api.example.com",
            "https://api.example.com\n",
            "https://",
            "ftp://api.example.com",
            "api.example.com",
        ] {
            assert!(server_url(url).is_err(), "accepted {url:?}");
        }
    }

    #[test]
    fn timeout_is_bounded_whole_seconds() {
        for seconds in [10, 120, 180] {
            let c = parse(&format!("{MIN}timeout_seconds = {seconds}\n")).unwrap();
            assert_eq!(
                c.server().unwrap().request_timeout,
                Duration::from_secs(seconds)
            );
        }
        for bad in ["9", "181", "-1", "0", "10.5", "true", "\"120\""] {
            assert!(parse(&format!("{MIN}timeout_seconds = {bad}\n")).is_err());
        }
    }

    #[test]
    fn errors() {
        for (bad, why) in [
            ("[server]\n", "empty server"),
            ("[server]\nurl = \"http://x\"\n", "no token"),
            (
                "[engine]\nmode = \"server\"\n",
                "server mode without a server",
            ),
            ("[engine]\nmode = \"cloud\"\n", "unknown mode"),
            ("[engine]\nmode = 1\n", "mode type"),
            ("[engine]\nmod = \"local\"\n", "typo key in engine"),
            (
                "[engine]\nmode = \"local\"\n[server]\nurl = \"http://x\"\n",
                "broken server beside local",
            ),
            (
                "[server]\nurl = \"http://x\"\ntoken = \"a\"\n",
                "public http",
            ),
            (
                "[server]\nurl = \"http://x\"\ntoken = \"a b\"\n",
                "space in token",
            ),
            (&format!("{MIN}[dictate]\ncleanup = 1\n"), "flag type"),
            (&format!("{MIN}[dictate]\nvocab = []\n"), "typo key"),
            (&format!("{MIN}[dictat]\n"), "typo section"),
            (&format!("{MIN}[replacements]\na = 1\n"), "replacement type"),
            (&format!("{MIN}[dictate]\nvocabulary = [1]\n"), "vocab type"),
        ] {
            assert!(parse(bad).is_err(), "{why}");
        }
    }

    #[cfg(unix)]
    #[test]
    fn refuses_readable_file() {
        let dir = std::env::temp_dir().join(format!("oliv-cfg-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("config.toml");
        std::fs::write(&p, MIN).unwrap();
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(load_from(&p).unwrap_err().contains("mode 600"));
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o600)).unwrap();
        assert_eq!(load_from(&p).unwrap().server().unwrap().token, "abc");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn no_file_is_the_default_config() {
        let missing = std::env::temp_dir().join(format!(
            "oliv-cfg-missing-{}/config.toml",
            std::process::id()
        ));
        let c = load_from(&missing).unwrap();
        assert_eq!(c.engine, Engine::Local);
        assert!(c.server.is_none());
    }

    #[test]
    fn the_filter_keys_shortcut_is_left_alone_unless_the_user_said_yes() {
        assert!(!parse("").unwrap().windows.pause_filter_keys_shortcut);
        assert!(
            !parse("[windows]\n")
                .unwrap()
                .windows
                .pause_filter_keys_shortcut
        );
        let yes = parse("[windows]\npause_filter_keys_shortcut = true\n").unwrap();
        assert!(yes.windows.pause_filter_keys_shortcut);
        let no = parse("[windows]\npause_filter_keys_shortcut = false\n").unwrap();
        assert!(!no.windows.pause_filter_keys_shortcut);
        for bad in [
            "[windows]\npause_filter_keys_shortcut = \"yes\"\n",
            "[windows]\npause_filter_keys = true\n",
        ] {
            assert!(parse(bad).is_err(), "{bad}");
        }
    }
}
