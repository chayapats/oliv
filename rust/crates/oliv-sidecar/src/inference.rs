//! Lazy, private stdio connection to the model helper.
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Read, Write};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant};

const MAX_REPLY: u64 = 2 * 1024 * 1024;
const TIMED_OUT: &str = "Inference request timed out";
const STOPPED: &str = "Inference process stopped";
const REFUSED: &str = "Inference failed; check models and runtime";
/// The reply code for a helper that is there but does not run, for example
/// because a library it needs is missing. `Inference::start_failure` says why.
pub const CANNOT_START: &str = "helperCannotStart";
/// How long the helper may take to be up: macOS checks a new program first.
const START: Duration = Duration::from_secs(60);
/// A helper still silent this long after an answer nobody waits for is stuck.
const STUCK: Duration = Duration::from_secs(60);
/// The helper's stdin. Shared so a live-preview cancel can be written while a
/// request (the preview itself) holds the session lock.
type Input = Arc<Mutex<ChildStdin>>;
struct Session {
    child: Child,
    /// The first line the helper writes to stderr.
    complaint: mpsc::Receiver<String>,
    input: Input,
    replies: mpsc::Receiver<Result<Value, String>>,
    next_id: u64,
    cleanup_policy: Option<u64>,
    /// The newest request whose answer came too late to wait for, and since
    /// when the helper has been silent, until that answer arrives and is
    /// thrown away.
    abandoned: Option<(u64, Instant)>,
}
impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
fn write_line(input: &Input, body: &Value) -> Result<(), String> {
    let bytes = serde_json::to_vec(body).map_err(|_| "Could not encode inference request")?;
    let mut input = input.lock().map_err(|_| "Inference input unavailable")?;
    input
        .write_all(&bytes)
        .and_then(|_| input.write_all(b"\n"))
        .and_then(|_| input.flush())
        .map_err(|_| STOPPED.to_string())
}
impl Session {
    /// Start the helper and see that it runs, before it gets any work: later,
    /// a model that does not load would look the same as a missing library.
    fn begin(command: &mut Command) -> Result<Self, String> {
        let mut session = Self::start(command)?;
        match session.request(json!({"cmd":"ping"}), START, &Value::Null) {
            // It runs if it answers, whatever the answer is.
            Err(error) if error != REFUSED => Err(session.why_not(error)),
            _ => Ok(session),
        }
    }
    /// What macOS or the helper itself said, or how it ended. No request was
    /// sent yet, so this holds nothing of the user's.
    fn why_not(mut self, error: String) -> String {
        if error != STOPPED {
            return error;
        }
        let said = self.complaint.recv_timeout(Duration::from_secs(1));
        if let Some(line) = said.ok().filter(|line| !line.is_empty()) {
            return line;
        }
        let gone = Instant::now() + Duration::from_secs(1);
        while Instant::now() < gone {
            if let Ok(Some(status)) = self.child.try_wait() {
                return status.to_string();
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        error
    }
    fn start(command: &mut Command) -> Result<Self, String> {
        let mut child = command
            .env_remove("GROQ_API_KEY")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| e.to_string())?;
        let mut errors = BufReader::new(child.stderr.take().unwrap());
        let (complain, complaint) = mpsc::sync_channel(1);
        std::thread::spawn(move || {
            let mut line = Vec::new();
            let _ = (&mut errors).take(400).read_until(b'\n', &mut line);
            let _ = complain.send(String::from_utf8_lossy(&line).trim().to_string());
            let _ = std::io::copy(&mut errors, &mut std::io::sink());
        });
        let input = Arc::new(Mutex::new(child.stdin.take().unwrap()));
        let mut reader = BufReader::new(child.stdout.take().unwrap());
        let (sender, replies) = mpsc::sync_channel(8);
        std::thread::spawn(move || {
            loop {
                let mut line = Vec::new();
                // Take implements BufRead and bounds a malicious or corrupt reply.
                let read = (&mut reader)
                    .take(MAX_REPLY + 1)
                    .read_until(b'\n', &mut line);
                let result = match read {
                    Ok(0) => Err(STOPPED.to_string()),
                    Ok(_) if line.len() as u64 > MAX_REPLY => {
                        Err("Inference reply too large".to_string())
                    }
                    Ok(_) => serde_json::from_slice(&line)
                        .map_err(|_| "Invalid inference reply".to_string()),
                    Err(_) => Err("Could not read inference reply".to_string()),
                };
                let failed = result.is_err();
                if sender.send(result).is_err() || failed {
                    break;
                }
            }
        });
        Ok(Self {
            child,
            complaint,
            input,
            replies,
            next_id: 0,
            cleanup_policy: None,
            abandoned: None,
        })
    }
    fn request(
        &mut self,
        mut body: Value,
        timeout: Duration,
        outer_id: &Value,
    ) -> Result<Value, String> {
        self.next_id += 1;
        body["id"] = json!(self.next_id);
        write_line(&self.input, &body)?;
        let mut until = Instant::now() + timeout;
        loop {
            let mut reply = self
                .replies
                .recv_timeout(until.saturating_duration_since(Instant::now()))
                .map_err(|_| TIMED_OUT)??;
            // An answer nobody waits for any more. It does not make this one
            // worth waiting for longer.
            if reply["id"].as_u64().is_some_and(|id| id < self.next_id) {
                self.note_late(&reply);
                continue;
            }
            if reply["id"] != self.next_id {
                return Err("Inference reply did not match request".into());
            }
            if reply["event"] == "progress" {
                reply["id"] = outer_id.clone();
                crate::emit(&reply).map_err(|_| "Could not report model progress")?;
                until = Instant::now() + timeout;
                continue;
            }
            if reply["ok"] != true && body["cmd"] != "download" {
                return Err(REFUSED.into());
            }
            return Ok(reply);
        }
    }

    fn note_late(&mut self, reply: &Value) {
        if let Some((newest, since)) = &mut self.abandoned {
            if reply["id"] == *newest && reply["event"] != "progress" {
                self.abandoned = None;
            } else {
                *since = Instant::now();
            }
        }
    }

    /// Whether the helper can take another request. It may still be writing an
    /// answer nobody waits for, but not have died or be stuck in one.
    fn usable(&mut self) -> bool {
        while self.abandoned.is_some() {
            match self.replies.try_recv() {
                Ok(Ok(reply)) => self.note_late(&reply),
                Ok(Err(_)) | Err(mpsc::TryRecvError::Disconnected) => return false,
                Err(mpsc::TryRecvError::Empty) => break,
            }
        }
        self.abandoned
            .is_none_or(|(_, since)| since.elapsed() < STUCK)
    }
}

pub struct Inference {
    session: Mutex<Option<Session>>,
    /// The live helper's stdin, reachable without the session lock.
    input: Mutex<Option<Input>>,
    /// Live previews up to this sequence number are cancelled. Monotonic.
    cancelled_through: AtomicU64,
    cleanup_idle_seconds: AtomicU64,
    /// Why the helper did not start, the last time it was tried.
    start_failure: Mutex<String>,
}
impl Default for Inference {
    fn default() -> Self {
        Self {
            session: Mutex::new(None),
            input: Mutex::new(None),
            cancelled_through: AtomicU64::new(0),
            cleanup_idle_seconds: AtomicU64::new(u64::MAX),
            start_failure: Mutex::default(),
        }
    }
}
impl Inference {
    pub fn start_failure(&self) -> String {
        self.start_failure
            .lock()
            .map(|reason| reason.clone())
            .unwrap_or_default()
    }

    fn begin(&self, command: &mut Command) -> Result<Session, String> {
        Session::begin(command).map_err(|reason| {
            if let Ok(mut failure) = self.start_failure.lock() {
                *failure = reason;
            }
            CANNOT_START.to_string()
        })
    }

    pub fn set_cleanup_idle_seconds(&self, seconds: u64) {
        self.cleanup_idle_seconds.store(seconds, Ordering::SeqCst);
    }

    fn sync_cleanup_policy(&self, session: &mut Session, id: &Value) -> Result<(), String> {
        let seconds = self.cleanup_idle_seconds.load(Ordering::SeqCst);
        if seconds != u64::MAX && session.cleanup_policy != Some(seconds) {
            session.request(
                json!({"cmd":"memory_policy","cleanup_idle_seconds":seconds}),
                Duration::from_secs(120),
                id,
            )?;
            session.cleanup_policy = Some(seconds);
        }
        Ok(())
    }

    /// Update an existing helper, retaining a lazy spawn when no model is in use.
    pub fn apply_cleanup_policy(&self, id: &Value) -> Result<(), String> {
        let mut session = self
            .session
            .lock()
            .map_err(|_| "Inference state unavailable")?;
        let result = session
            .as_mut()
            .map(|s| self.sync_cleanup_policy(s, id))
            .unwrap_or(Ok(()));
        if result.is_err() {
            if let Ok(mut input) = self.input.lock() {
                *input = None;
            }
            *session = None;
        }
        result
    }
    pub fn request(
        &self,
        body: Value,
        timeout: Duration,
        outer_id: &Value,
    ) -> Result<Value, String> {
        self.send(body, timeout, outer_id, false)
    }

    /// `request` for an answer that is not worth more than `patience`. The
    /// helper then keeps its models, and the late answer is thrown away: a new
    /// helper would have to load them again, the slower the busier the Mac is.
    pub fn request_within(
        &self,
        body: Value,
        patience: Duration,
        outer_id: &Value,
    ) -> Result<Value, String> {
        self.send(body, patience, outer_id, true)
    }

    fn send(
        &self,
        body: Value,
        timeout: Duration,
        outer_id: &Value,
        keep_when_late: bool,
    ) -> Result<Value, String> {
        let mut session = self
            .session
            .lock()
            .map_err(|_| "Inference state unavailable")?;
        if session.as_mut().is_some_and(|s| !s.usable()) {
            *session = None;
        }
        if session.is_none() {
            let executable = std::env::var_os("OLIV_INFERENCE_EXECUTABLE")
                .ok_or("Inference runtime not configured")?;
            let spawned = self.begin(&mut Command::new(executable))?;
            if let Ok(mut input) = self.input.lock() {
                *input = Some(spawned.input.clone());
            }
            *session = Some(spawned);
        }
        let active = session.as_mut().unwrap();
        let sent = Instant::now();
        let result = self
            .sync_cleanup_policy(active, outer_id)
            .and_then(|()| active.request(body, timeout, outer_id));
        if keep_when_late && result.as_ref().is_err_and(|e| e == TIMED_OUT) {
            let since = active.abandoned.map_or(sent, |(_, since)| since);
            active.abandoned = Some((active.next_id, since));
            return result;
        }
        // On an unknown process state, discard it. Next explicit call respawns;
        // never resend this inference request.
        if result.is_err() {
            if let Ok(mut input) = self.input.lock() {
                *input = None;
            }
            *session = None;
        }
        result
    }

    /// Stop every live preview up to `through`, including one the helper is
    /// decoding right now. Out of band: called from the stdin reader while the
    /// request loop may be waiting on that preview. The helper sends no reply.
    pub fn cancel_previews(&self, through: u64) {
        self.cancelled_through.fetch_max(through, Ordering::SeqCst);
        let input = self.input.lock().ok().and_then(|input| input.clone());
        if let Some(input) = input {
            // A dead helper is noticed (and replaced) by the next request.
            let _ = write_line(&input, &json!({"cmd":"cancel_preview","through":through}));
        }
    }

    /// Whether preview `seq` was cancelled before it reached the helper.
    pub fn preview_cancelled(&self, seq: u64) -> bool {
        seq <= self.cancelled_through.load(Ordering::SeqCst)
    }

    /// Stop the helper now (worker exit), even mid-request.
    pub fn shutdown(&self) {
        if let Ok(mut input) = self.input.lock() {
            *input = None;
        }
        // A request still holding the lock is abandoned with the process.
        if let Ok(mut session) = self.session.try_lock() {
            *session = None;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn memory_policy_is_lazy_and_retained_without_spawning_a_helper() {
        let inference = Inference::default();
        assert_eq!(
            inference.cleanup_idle_seconds.load(Ordering::SeqCst),
            u64::MAX
        );
        inference.set_cleanup_idle_seconds(0);
        inference.apply_cleanup_policy(&Value::Null).unwrap();
        assert!(inference.session.lock().unwrap().is_none());
        assert_eq!(inference.cleanup_idle_seconds.load(Ordering::SeqCst), 0);
        inference.set_cleanup_idle_seconds(30);
        inference.apply_cleanup_policy(&Value::Null).unwrap();
        assert_eq!(inference.cleanup_idle_seconds.load(Ordering::SeqCst), 30);
    }

    /// A helper of a few lines of shell: it answers every request with its
    /// number, "slow" ones after `seconds`, and dies on "die".
    fn helper(seconds: &str) -> Inference {
        let script = format!(
            r#"while read -r line; do
                id=$(echo "$line" | sed 's/.*"id":\([0-9]*\).*/\1/')
                case "$line" in *slow*) sleep {seconds};; *die*) exit 1;; esac
                echo "{{\"id\":$id,\"ok\":true,\"pid\":$$}}"
            done"#
        );
        let session = Session::start(Command::new("/bin/sh").args(["-c", &script])).unwrap();
        let inference = Inference::default();
        *inference.session.lock().unwrap() = Some(session);
        inference
    }

    #[test]
    fn a_late_answer_is_thrown_away_and_the_helper_stays() {
        let inference = helper("0.6");
        let ask = |cmd: &str, ms: u64| {
            inference.request_within(json!({"cmd":cmd}), Duration::from_millis(ms), &Value::Null)
        };
        let first = ask("quick", 5000).unwrap()["pid"].clone();
        assert_eq!(ask("slow", 100).unwrap_err(), TIMED_OUT);
        // The next answer is its own, not the late one, from the same helper.
        let next = ask("quick", 5000).unwrap();
        assert_eq!((&next["id"], &next["pid"]), (&json!(3), &first));
        assert!(
            inference
                .session
                .lock()
                .unwrap()
                .as_ref()
                .unwrap()
                .abandoned
                .is_none()
        );
    }

    #[test]
    fn two_late_answers_are_thrown_away() {
        let inference = helper("0.4");
        let ask = |cmd: &str, ms: u64| {
            inference.request_within(json!({"cmd":cmd}), Duration::from_millis(ms), &Value::Null)
        };
        let abandoned = || {
            let session = inference.session.lock().unwrap();
            session
                .as_ref()
                .unwrap()
                .abandoned
                .map(|(newest, _)| newest)
        };
        let first = ask("quick", 5000).unwrap()["pid"].clone();
        assert_eq!(ask("slow", 50).unwrap_err(), TIMED_OUT);
        // The first late answer comes while this one is waited for: no reason
        // to wait longer, and the second is still to come.
        let start = Instant::now();
        assert_eq!(ask("slow", 600).unwrap_err(), TIMED_OUT);
        assert!(start.elapsed() < Duration::from_millis(900));
        assert_eq!(abandoned(), Some(3));
        let next = ask("quick", 5000).unwrap();
        assert_eq!((&next["id"], &next["pid"]), (&json!(4), &first));
        assert_eq!(abandoned(), None);
    }

    #[test]
    fn a_dead_or_stuck_helper_is_not_asked_again() {
        let inference = helper("30");
        let late = inference.request_within(
            json!({"cmd":"slow"}),
            Duration::from_millis(50),
            &Value::Null,
        );
        assert_eq!(late.unwrap_err(), TIMED_OUT);
        {
            let mut session = inference.session.lock().unwrap();
            let session = session.as_mut().unwrap();
            assert!(session.usable());
            let (newest, _) = session.abandoned.unwrap();
            session.abandoned = Some((newest, Instant::now().checked_sub(STUCK).unwrap()));
            assert!(!session.usable());
        }
        let inference = helper("0");
        let died =
            inference.request_within(json!({"cmd":"die"}), Duration::from_secs(5), &Value::Null);
        assert_ne!(died.unwrap_err(), TIMED_OUT);
        assert!(inference.session.lock().unwrap().is_none());
    }

    #[test]
    fn a_helper_that_cannot_start_says_why() {
        let inference = Inference::default();
        let try_script = |script: &str| {
            let result = inference.begin(Command::new("/bin/sh").args(["-c", script]));
            (result.err(), inference.start_failure())
        };
        let cannot = Some(CANNOT_START.to_string());
        // What macOS prints when a library is missing; more may follow.
        let dyld =
            "echo 'dyld[7]: Library not loaded: @rpath/a.dylib' >&2; echo more >&2; exit 134";
        assert_eq!(
            try_script(dyld),
            (
                cannot.clone(),
                "dyld[7]: Library not loaded: @rpath/a.dylib".into()
            )
        );
        assert_eq!(
            try_script("exit 3"),
            (cannot.clone(), "exit status: 3".into())
        );
        assert_eq!(
            try_script("kill -9 $$"),
            (cannot.clone(), "signal: 9 (SIGKILL)".into())
        );
        let missing = inference.begin(&mut Command::new("/nonexistent/helper"));
        assert_eq!(missing.err(), cannot);
        assert!(inference.start_failure().starts_with("No such file"));
        // One that answers runs, also when it does not know the question.
        let no = r#"read -r line; echo '{"id":1,"ok":false}'; cat > /dev/null"#;
        assert_eq!(try_script(no).0, None);
        // One that says something else is not our helper.
        let other = "read -r line; echo hello; cat > /dev/null";
        assert_eq!(
            try_script(other),
            (cannot.clone(), "Invalid inference reply".into())
        );
        // One that runs may write to stderr as much as it likes.
        let chatty = r#"read -r line; head -c 300000 /dev/zero | tr '\0' x >&2; echo '{"id":1,"ok":true}'; cat > /dev/null"#;
        assert!(
            inference
                .begin(Command::new("/bin/sh").args(["-c", chatty]))
                .is_ok()
        );
    }

    #[test]
    fn cancelling_previews_is_monotonic_and_needs_no_helper() {
        let inference = Inference::default();
        assert!(!inference.preview_cancelled(1));
        inference.cancel_previews(5);
        assert!(inference.preview_cancelled(5));
        assert!(inference.preview_cancelled(3));
        assert!(!inference.preview_cancelled(6));
        // A late cancel for an older preview never un-cancels a newer one.
        inference.cancel_previews(2);
        assert!(inference.preview_cancelled(5));
    }
}
