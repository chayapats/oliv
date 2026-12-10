//! An optional language model for the cleanup step: a llama.cpp server
//! (`llama-server`) that the user runs on this computer. OLIV's own server
//! asks its Gemma the same way, one user turn to `/v1/chat/completions`.
//!
//! Only a loopback address is accepted and no proxy is ever used, so in local
//! mode the text of a dictation stays on this computer whatever the config
//! says. When the model is slow, missing or wrong, the pipeline falls back to
//! the text its rules made.

use std::net::SocketAddr;
use std::time::Duration;

pub use oliv_pipeline::llm::Llm;
use oliv_pipeline::llm::{Generation, LlmError, Request};
use serde_json::Value;

/// The longest answer read, and the longest text accepted from it.
const MOST_REPLY_BYTES: u64 = 256 * 1024;
const MOST_TEXT_BYTES: usize = 16 * 1024;

/// A llama.cpp server on this computer.
pub struct LlamaServer {
    base: String,
    agent: ureq::Agent,
}

impl LlamaServer {
    /// `url` like `http://127.0.0.1:8080`; `timeout` bounds one whole answer.
    pub fn new(url: &str, timeout: Duration) -> Result<Self, String> {
        Ok(LlamaServer {
            base: loopback(url)?,
            agent: agent(timeout),
        })
    }

    /// Whether the server answers its health check within two seconds (it
    /// says no while it is still loading the model).
    pub fn healthy(&self) -> bool {
        agent(Duration::from_secs(2))
            .get(format!("{}/health", self.base))
            .call()
            .is_ok()
    }
}

fn agent(timeout: Duration) -> ureq::Agent {
    ureq::Agent::config_builder()
        .timeout_global(Some(timeout))
        .max_redirects(0)
        // Never through a proxy from the environment: the text stays here.
        .proxy(None)
        .build()
        .into()
}

/// `http://<loopback address>:<port>`, from what the config says: plain HTTP
/// to `127.0.0.1`, `[::1]` or `localhost` (read as `127.0.0.1`, so no name is
/// ever looked up), with a port and nothing after it.
pub fn loopback(url: &str) -> Result<String, String> {
    let wrong = || {
        format!(
            "the cleanup model's address must be a llama.cpp server on this computer, \
             like http://127.0.0.1:8080, not {url:?}"
        )
    };
    let rest = url.trim().strip_prefix("http://").ok_or_else(wrong)?;
    let authority = rest.strip_suffix('/').unwrap_or(rest);
    let authority = match authority.strip_prefix("localhost:") {
        Some(port) => format!("127.0.0.1:{port}"),
        None => authority.to_string(),
    };
    match authority.parse::<SocketAddr>() {
        Ok(address) if address.ip().is_loopback() && address.port() != 0 => {
            Ok(format!("http://{address}"))
        }
        _ => Err(wrong()),
    }
}

impl Llm for LlamaServer {
    fn generate(&self, request: &Request) -> Result<String, LlmError> {
        self.generate_checked(request).map(|answer| answer.text)
    }

    fn generate_checked(&self, request: &Request) -> Result<Generation, LlmError> {
        let problem = |e: ureq::Error| {
            LlmError(match e {
                ureq::Error::Timeout(_) => "the cleanup model took too long".to_string(),
                ureq::Error::StatusCode(code) => format!("the cleanup model answered HTTP {code}"),
                other => format!("the cleanup model is not reachable: {other}"),
            })
        };
        let body = serde_json::to_vec(&request.body()).map_err(|e| LlmError(e.to_string()))?;
        let mut response = self
            .agent
            .post(format!("{}/v1/chat/completions", self.base))
            .header("Content-Type", "application/json")
            .send(&body[..])
            .map_err(problem)?;
        let bytes = response
            .body_mut()
            .with_config()
            .limit(MOST_REPLY_BYTES)
            .read_to_vec()
            .map_err(problem)?;
        let unexpected = || LlmError("the cleanup model gave an unexpected answer".into());
        let reply: Value = serde_json::from_slice(&bytes).map_err(|_| unexpected())?;
        let choice = &reply["choices"][0];
        let text = match &choice["message"]["content"] {
            Value::String(text) if text.len() <= MOST_TEXT_BYTES => text.clone(),
            Value::Null if choice.is_object() => String::new(),
            _ => return Err(unexpected()),
        };
        Ok(Generation {
            text,
            // Cut off at the token limit: the end of the sentence may be missing.
            finished: choice["finish_reason"] != "length",
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use oliv_pipeline::llm::Prompt;
    use std::io::{Read, Write};
    use std::net::TcpListener;

    /// A server for one request: answers with `status` and `body`, hands
    /// back what it was sent.
    fn serve_once(
        status: &'static str,
        body: &'static str,
    ) -> (String, std::thread::JoinHandle<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let handle = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut seen = Vec::new();
            let mut chunk = [0u8; 4096];
            loop {
                let n = stream.read(&mut chunk).unwrap();
                seen.extend_from_slice(&chunk[..n]);
                let text = String::from_utf8_lossy(&seen);
                if let Some(head_end) = text.find("\r\n\r\n") {
                    let length = text[..head_end]
                        .lines()
                        .find_map(|line| {
                            let (name, value) = line.split_once(':')?;
                            name.eq_ignore_ascii_case("content-length")
                                .then(|| value.trim().parse::<usize>().unwrap())
                        })
                        .unwrap_or(0);
                    if seen.len() >= head_end + 4 + length || n == 0 {
                        break;
                    }
                }
            }
            write!(
                stream,
                "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            )
            .unwrap();
            String::from_utf8(seen).unwrap()
        });
        (url, handle)
    }

    fn ask(url: &str) -> Result<Generation, LlmError> {
        let request = Request {
            prompt: Prompt::default(),
            text: "เปิด คูเบอร์เนติส",
            hints: &[],
        };
        LlamaServer::new(url, Duration::from_secs(5))
            .unwrap()
            .generate_checked(&request)
    }

    #[test]
    fn only_this_computer_is_accepted() {
        for (given, kept) in [
            ("http://127.0.0.1:8080", "http://127.0.0.1:8080"),
            ("http://127.0.0.1:8080/", "http://127.0.0.1:8080"),
            (" http://localhost:9090 ", "http://127.0.0.1:9090"),
            ("http://[::1]:8080", "http://[::1]:8080"),
            ("http://127.9.9.9:1", "http://127.9.9.9:1"),
        ] {
            assert_eq!(loopback(given).as_deref(), Ok(kept), "{given}");
        }
        for refused in [
            "",
            "127.0.0.1:8080",
            "https://127.0.0.1:8080",
            "http://127.0.0.1",
            "http://127.0.0.1:0",
            "http://127.0.0.1:8080/v1",
            "http://127.0.0.1:8080?x=1",
            "http://192.168.1.5:8080",
            "http://10.0.0.1:8080",
            "http://example.com:8080",
            "http://localhost.example.com:8080",
            "http://user@127.0.0.1:8080",
            "http://127.0.0.1:8080@example.com",
            "http://0.0.0.0:8080",
            "http://[::]:8080",
        ] {
            let error = loopback(refused).unwrap_err();
            assert!(error.contains("on this computer"), "{refused}: {error}");
            assert!(
                LlamaServer::new(refused, Duration::from_secs(1)).is_err(),
                "{refused}"
            );
        }
    }

    #[test]
    fn one_user_turn_goes_out_and_the_answer_comes_back() {
        let (url, server) = serve_once(
            "200 OK",
            r#"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"เปิด Kubernetes"}}]}"#,
        );
        let answer = ask(&url).unwrap();
        assert_eq!(answer.text, "เปิด Kubernetes");
        assert!(answer.finished);
        let sent = server.join().unwrap();
        assert!(
            sent.starts_with("POST /v1/chat/completions HTTP/1.1\r\n"),
            "{sent}"
        );
        let body: Value = serde_json::from_str(sent.split_once("\r\n\r\n").unwrap().1).unwrap();
        assert_eq!(body["messages"].as_array().unwrap().len(), 1);
        assert_eq!(body["messages"][0]["role"], "user");
        let content = body["messages"][0]["content"].as_str().unwrap();
        assert!(content.ends_with("IN:  เปิด คูเบอร์เนติส\nOUT: "), "{content}");
        assert_eq!(body["temperature"], 0);
        assert_eq!(body["chat_template_kwargs"]["enable_thinking"], false);
        assert!(body["max_tokens"].as_u64().unwrap() >= 200);
    }

    #[test]
    fn an_answer_cut_at_the_token_limit_is_marked_unfinished() {
        let (url, server) = serve_once(
            "200 OK",
            r#"{"choices":[{"finish_reason":"length","message":{"content":"เปิด Kube"}}]}"#,
        );
        let answer = ask(&url).unwrap();
        assert_eq!((answer.text.as_str(), answer.finished), ("เปิด Kube", false));
        server.join().unwrap();
    }

    #[test]
    fn failures_are_errors_the_pipeline_can_fall_back_from() {
        let (url, server) = serve_once("503 Service Unavailable", r#"{"error":"loading"}"#);
        assert_eq!(
            ask(&url).unwrap_err().0,
            "the cleanup model answered HTTP 503"
        );
        server.join().unwrap();

        for body in [
            r#"{"choices":[]}"#,
            r#"{"choices":[{"message":{"content":7}}]}"#,
            "not json",
        ] {
            let (url, server) = serve_once("200 OK", body);
            assert_eq!(
                ask(&url).unwrap_err().0,
                "the cleanup model gave an unexpected answer",
                "{body}"
            );
            server.join().unwrap();
        }

        // Nothing listens here any more.
        let free = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", free.local_addr().unwrap());
        drop(free);
        let error = ask(&url).unwrap_err().0;
        assert!(
            error.starts_with("the cleanup model is not reachable"),
            "{error}"
        );
        assert!(
            !LlamaServer::new(&url, Duration::from_secs(1))
                .unwrap()
                .healthy()
        );
    }

    #[test]
    fn the_pipeline_asks_the_server_and_keeps_the_rules_text_without_it() {
        use crate::dictate::{Settings, clean};
        let settings = Settings {
            cleanup: true,
            remove_fillers: true,
            thai_format: true,
            ..Default::default()
        };
        // Thai-script English that the gate sends to the cleanup model.
        let raw = "รีสตาร์ทเซิร์ฟเวอร์แล้วเช็คล็อกในกราฟาน่า";
        let rules = clean(raw, Some(5.0), &settings, None);
        assert_eq!(rules.guardrail_flag, "rules");

        let (url, server) = serve_once(
            "200 OK",
            r#"{"choices":[{"finish_reason":"stop","message":{"content":"restart server แล้วเช็ค log ใน Grafana"}}]}"#,
        );
        let model = LlamaServer::new(&url, Duration::from_secs(5)).unwrap();
        let with = clean(raw, Some(5.0), &settings, Some(&model));
        let sent = server.join().unwrap();
        assert!(sent.contains("IN:  "), "{sent}");
        assert!(with.llm_ran && with.cleanup_error.is_none());
        assert_eq!(with.final_text, "restart server แล้วเช็ค log ใน Grafana");
        assert_eq!(with.guardrail_flag, "ok");

        // The server is gone: the rules' text, and the reason on record.
        let gone = clean(raw, Some(5.0), &settings, Some(&model));
        assert_eq!(gone.final_text, rules.final_text);
        assert_eq!(gone.guardrail_flag, "llmError->dict");
        let error = gone.cleanup_error.unwrap();
        assert!(error.contains("not reachable"), "{error}");
    }

    #[test]
    fn a_slow_model_times_out() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = std::thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            std::thread::sleep(Duration::from_millis(1500));
            drop(stream);
        });
        let request = Request {
            prompt: Prompt::default(),
            text: "ทดสอบ",
            hints: &[],
        };
        let error = LlamaServer::new(&url, Duration::from_millis(300))
            .unwrap()
            .generate_checked(&request)
            .unwrap_err();
        assert_eq!(error.0, "the cleanup model took too long");
        server.join().unwrap();
    }
}
