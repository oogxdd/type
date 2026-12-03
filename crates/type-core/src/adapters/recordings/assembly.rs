//! AssemblyAI cloud transcription, including full provider JSON for desktop retries.
//!
//! A job is two steps: `submit` (upload + transcript request, which returns
//! the transcript id) and `wait_for` (poll that id). Phones keep the id in the
//! recording note between the two, so a job interrupted by suspension is
//! polled again later instead of uploaded again.

use std::thread;
use std::time::Duration;

use reqwest::blocking::Client;
use serde::Deserialize;

const ASSEMBLY_UPLOAD_URL: &str = "https://api.assemblyai.com/v2/upload";
const ASSEMBLY_TRANSCRIPT_URL: &str = "https://api.assemblyai.com/v2/transcript";
const ASSEMBLY_POLL_INTERVAL: Duration = Duration::from_secs(2);
const ASSEMBLY_MAX_POLL_ATTEMPTS: usize = 180;

#[derive(Deserialize)]
struct AssemblyUploadResponse {
    upload_url: String,
}

#[derive(Deserialize)]
struct AssemblyTranscriptResponse {
    id: String,
    status: String,
    text: Option<String>,
    error: Option<String>,
}

pub(crate) struct AssemblyTranscript {
    pub text: String,
    pub id: String,
    pub json: String,
}

/// Why a cloud step did not produce a transcript.
#[derive(Debug)]
pub(crate) enum AssemblyError {
    /// The key or the audio was refused, or AssemblyAI reported an error.
    Fatal(String),
    /// Network trouble, a server error, rate limiting or no result in time:
    /// the same step may succeed later (a phone is often suspended mid-request).
    Transient(String),
    /// Polling a transcript id was refused (unknown id, another account's key).
    UnknownTranscript(String),
}

impl AssemblyError {
    pub(crate) fn into_message(self) -> String {
        match self {
            Self::Fatal(message) | Self::Transient(message) | Self::UnknownTranscript(message) => {
                message
            }
        }
    }
}

/// The endpoints and pacing of AssemblyAI calls (tests point it at a mock).
pub(crate) struct AssemblySession {
    client: Client,
    upload_url: String,
    transcript_url: String,
    poll_interval: Duration,
    max_poll_attempts: usize,
}

impl AssemblySession {
    pub(crate) fn new() -> Result<Self, String> {
        let client = Client::builder()
            .timeout(Duration::from_secs(120))
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self {
            client,
            upload_url: ASSEMBLY_UPLOAD_URL.into(),
            transcript_url: ASSEMBLY_TRANSCRIPT_URL.into(),
            poll_interval: ASSEMBLY_POLL_INTERVAL,
            max_poll_attempts: ASSEMBLY_MAX_POLL_ATTEMPTS,
        })
    }

    #[cfg(test)]
    pub(crate) fn mock(base: &str, max_poll_attempts: usize) -> Self {
        Self {
            client: Client::builder().no_proxy().build().unwrap(),
            upload_url: format!("{base}/upload"),
            transcript_url: format!("{base}/transcript"),
            poll_interval: Duration::ZERO,
            max_poll_attempts,
        }
    }

    /// Upload the audio and request its transcript; returns the transcript id.
    pub(crate) fn submit(
        &self,
        audio_bytes: Vec<u8>,
        api_key: &str,
    ) -> Result<String, AssemblyError> {
        let upload_response = self
            .client
            .post(&self.upload_url)
            .header("authorization", api_key)
            .header("content-type", "application/octet-stream")
            .body(audio_bytes)
            .send()
            .map_err(|error| transient("AssemblyAI upload request failed", error))?;
        if !upload_response.status().is_success() {
            let status = upload_response.status();
            let body = upload_response.text().unwrap_or_default();
            return Err(http_error(status, body, "AssemblyAI upload"));
        }
        let upload_payload = upload_response
            .json::<AssemblyUploadResponse>()
            .map_err(|error| transient("AssemblyAI upload response parse failed", error))?;

        // 3.7 code-switches natively. The option enables it for Universal-2,
        // and explicit disfluencies preserve the previous clean-text default.
        let transcript_create_response = self
            .client
            .post(&self.transcript_url)
            .header("authorization", api_key)
            .json(&serde_json::json!({
                "audio_url": upload_payload.upload_url,
                "speech_models": ["assemblyai-stt-3-7", "universal-2"],
                "language_detection": true,
                "language_detection_options": { "code_switching": true },
                "disfluencies": false
            }))
            .send()
            .map_err(|error| transient("AssemblyAI transcript request failed", error))?;
        if !transcript_create_response.status().is_success() {
            let status = transcript_create_response.status();
            let body = transcript_create_response.text().unwrap_or_default();
            return Err(http_error(status, body, "AssemblyAI transcript request"));
        }
        let transcript_create_payload = transcript_create_response
            .json::<AssemblyTranscriptResponse>()
            .map_err(|error| transient("AssemblyAI transcript response parse failed", error))?;
        Ok(transcript_create_payload.id)
    }

    /// Poll a submitted transcript until it completes, fails or the polls run out.
    pub(crate) fn wait_for(
        &self,
        transcript_id: &str,
        api_key: &str,
    ) -> Result<AssemblyTranscript, AssemblyError> {
        for _ in 0..self.max_poll_attempts {
            thread::sleep(self.poll_interval);
            let poll_response = self
                .client
                .get(format!("{}/{}", self.transcript_url, transcript_id))
                .header("authorization", api_key)
                .send()
                .map_err(|error| transient("AssemblyAI polling request failed", error))?;
            if !poll_response.status().is_success() {
                let status = poll_response.status();
                let body = poll_response.text().unwrap_or_default();
                return Err(match http_error(status, body, "AssemblyAI polling") {
                    AssemblyError::Fatal(message) => AssemblyError::UnknownTranscript(message),
                    other => other,
                });
            }
            let json = poll_response
                .text()
                .map_err(|error| transient("AssemblyAI polling response failed", error))?;
            let poll_payload = serde_json::from_str::<AssemblyTranscriptResponse>(&json)
                .map_err(|error| transient("AssemblyAI polling response parse failed", error))?;
            match poll_payload.status.as_str() {
                "completed" => {
                    let transcript_text = poll_payload.text.unwrap_or_default();
                    return Ok(AssemblyTranscript {
                        text: transcript_text,
                        id: transcript_id.to_string(),
                        json,
                    });
                }
                "error" => {
                    return Err(AssemblyError::Fatal(poll_payload.error.unwrap_or_else(
                        || "AssemblyAI reported a transcription error.".to_string(),
                    )));
                }
                _ => {}
            }
        }
        Err(AssemblyError::Transient(
            "AssemblyAI transcription timed out.".to_string(),
        ))
    }
}

fn transient(context: &str, error: impl std::fmt::Display) -> AssemblyError {
    AssemblyError::Transient(format!("{context}: {error}"))
}

/// Server trouble and rate limiting may pass; other refusals will not.
fn http_error(status: reqwest::StatusCode, body: String, context: &str) -> AssemblyError {
    let message = crate::response_error(status, body, context);
    if status.is_server_error()
        || status == reqwest::StatusCode::TOO_MANY_REQUESTS
        || status == reqwest::StatusCode::REQUEST_TIMEOUT
    {
        AssemblyError::Transient(message)
    } else {
        AssemblyError::Fatal(message)
    }
}

pub fn transcribe_audio_bytes_with_assembly(
    audio_bytes: Vec<u8>,
    api_key: &str,
) -> Result<(String, String), String> {
    let session = AssemblySession::new()?;
    let id = session
        .submit(audio_bytes, api_key)
        .map_err(AssemblyError::into_message)?;
    let result = session
        .wait_for(&id, api_key)
        .map_err(AssemblyError::into_message)?;
    Ok((result.text, result.id))
}

/// A loopback HTTP server that answers scripted requests in order, for the
/// cloud tests here and in the queue tests. Never reaches the real API.
#[cfg(test)]
pub(crate) mod mock {
    use std::{
        io::{Read, Write},
        net::TcpListener,
        thread,
        time::{Duration, Instant},
    };

    /// One expected request: its request-line prefix and the reply.
    pub(crate) struct Step {
        pub request: &'static str,
        pub status: u16,
        pub body: String,
    }

    pub(crate) fn step(request: &'static str, status: u16, body: impl Into<String>) -> Step {
        Step {
            request,
            status,
            body: body.into(),
        }
    }

    /// Serve `steps` in order. The handle returns each request's header and
    /// body; it panics if a request is missing or differs.
    pub(crate) fn serve(steps: Vec<Step>) -> (String, thread::JoinHandle<Vec<(String, Vec<u8>)>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let handle = thread::spawn(move || {
            let mut seen = Vec::new();
            for (index, step) in steps.into_iter().enumerate() {
                let deadline = Instant::now() + Duration::from_secs(5);
                let mut socket = loop {
                    match listener.accept() {
                        Ok((socket, _)) => break socket,
                        Err(error)
                            if error.kind() == std::io::ErrorKind::WouldBlock
                                && Instant::now() < deadline =>
                        {
                            thread::sleep(Duration::from_millis(5))
                        }
                        Err(error) => panic!("mock request {index} did not arrive: {error}"),
                    }
                };
                socket.set_nonblocking(false).unwrap();
                socket
                    .set_read_timeout(Some(Duration::from_secs(3)))
                    .unwrap();
                let mut raw = Vec::new();
                let (header, body_start, length) = loop {
                    let mut buf = [0; 4096];
                    let read = socket.read(&mut buf).unwrap();
                    assert!(read > 0);
                    raw.extend_from_slice(&buf[..read]);
                    if let Some(end) = raw.windows(4).position(|part| part == b"\r\n\r\n") {
                        let header = String::from_utf8(raw[..end].to_vec()).unwrap();
                        let length = header
                            .lines()
                            .find_map(|line| {
                                line.to_lowercase()
                                    .strip_prefix("content-length:")
                                    .map(|value| value.trim().parse::<usize>().unwrap())
                            })
                            .unwrap_or(0);
                        break (header, end + 4, length);
                    }
                };
                while raw.len() < body_start + length {
                    let mut buf = [0; 4096];
                    let read = socket.read(&mut buf).unwrap();
                    assert!(read > 0);
                    raw.extend_from_slice(&buf[..read]);
                }
                assert!(
                    header.starts_with(step.request),
                    "request {index}: expected {}, got {}",
                    step.request,
                    header.lines().next().unwrap_or_default()
                );
                write!(
                    socket,
                    "HTTP/1.1 {} Mock\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    step.status,
                    step.body.len(),
                    step.body
                )
                .unwrap();
                seen.push((header, raw[body_start..].to_vec()));
            }
            seen
        });
        (base, handle)
    }
}

#[cfg(test)]
mod tests {
    use super::mock::{serve, step};
    use super::*;

    #[test]
    fn cloud_protocol_keeps_full_response_and_requests_language_detection() {
        let completed = serde_json::json!({
            "id": "fixture-id", "status": "completed", "text": "Привет, fixture!",
            "language_code": "ru", "speech_model_used": "assemblyai-stt-3-7",
            "words": [{"text":"Привет,", "start":0, "end":500, "confidence":0.97}],
            "confidence":0.96, "provider_extra": {"keep": true}
        })
        .to_string();
        let (base, server) = serve(vec![
            step(
                "POST /upload ",
                200,
                r#"{"upload_url":"https://fixture.invalid/audio"}"#,
            ),
            step(
                "POST /transcript ",
                200,
                r#"{"id":"fixture-id","status":"queued"}"#,
            ),
            step(
                "GET /transcript/fixture-id ",
                200,
                r#"{"id":"fixture-id","status":"processing"}"#,
            ),
            step("GET /transcript/fixture-id ", 200, completed.clone()),
        ]);
        let session = AssemblySession::mock(&base, 2);
        let id = session
            .submit(b"synthetic wav".to_vec(), "synthetic-test-key")
            .unwrap();
        assert_eq!(id, "fixture-id");
        let result = session.wait_for(&id, "synthetic-test-key").unwrap();
        let requests = server.join().unwrap();
        for (header, _) in &requests {
            assert!(header
                .to_lowercase()
                .contains("authorization: synthetic-test-key"));
        }
        assert_eq!(requests[0].1, b"synthetic wav");
        let request: serde_json::Value = serde_json::from_slice(&requests[1].1).unwrap();
        assert_eq!(
            request["speech_models"],
            serde_json::json!(["assemblyai-stt-3-7", "universal-2"])
        );
        assert_eq!(request["language_detection"], true);
        assert_eq!(
            request["language_detection_options"]["code_switching"],
            true
        );
        assert_eq!(request["disfluencies"], false);
        assert_eq!(request["audio_url"], "https://fixture.invalid/audio");
        assert_eq!(result.text, "Привет, fixture!");
        assert_eq!(result.id, "fixture-id");
        assert_eq!(result.json, completed);
    }

    #[test]
    fn failures_are_classified_for_resuming_later() {
        // Server trouble and rate limits may pass; a refused key does not.
        let (base, server) = serve(vec![
            step("POST /upload ", 503, "busy"),
            step("POST /upload ", 429, "slow down"),
            step("POST /upload ", 401, r#"{"error":"Invalid API key"}"#),
            step("GET /transcript/gone ", 404, "not found"),
            step(
                "GET /transcript/bad ",
                200,
                r#"{"id":"bad","status":"error","error":"Audio is unreadable"}"#,
            ),
            step(
                "GET /transcript/slow ",
                200,
                r#"{"id":"slow","status":"processing"}"#,
            ),
        ]);
        let session = AssemblySession::mock(&base, 1);
        let key = "synthetic-test-key";
        assert!(matches!(
            session.submit(b"a".to_vec(), key),
            Err(AssemblyError::Transient(_))
        ));
        assert!(matches!(
            session.submit(b"a".to_vec(), key),
            Err(AssemblyError::Transient(_))
        ));
        assert!(matches!(
            session.submit(b"a".to_vec(), key),
            Err(AssemblyError::Fatal(_))
        ));
        assert!(matches!(
            session.wait_for("gone", key),
            Err(AssemblyError::UnknownTranscript(_))
        ));
        assert!(
            matches!(session.wait_for("bad", key), Err(AssemblyError::Fatal(message)) if message == "Audio is unreadable")
        );
        // Still processing when the polls run out: try again later.
        assert!(matches!(
            session.wait_for("slow", key),
            Err(AssemblyError::Transient(_))
        ));
        server.join().unwrap();
        // Nothing listening (the discard port): network trouble.
        let closed = AssemblySession::mock("http://127.0.0.1:9", 1);
        assert!(matches!(
            closed.wait_for("any", key),
            Err(AssemblyError::Transient(_))
        ));
    }
}
