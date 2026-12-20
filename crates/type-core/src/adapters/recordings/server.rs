//! Server transcription for a trusted relay (`TranscriptionMode::Server`).
//!
//! The relay worker keeps its own checkout of the library. After a sync it
//! calls [`ServerTranscriber::run`]: pending recordings of a folder whose
//! synced `transcription_mode` is `server` go to AssemblyAI with the
//! server's key, and the transcript is written into the original note. The
//! next sync publishes it; phones and desktops merge it through Git.
//!
//! Jobs live in a durable journal outside the notes root, keyed by note UUID
//! and the SHA-256 of the audio:
//! - a submitted transcript id survives a restart, so the audio is polled,
//!   never uploaded twice;
//! - a received transcript is kept, so a later pass re-applies it without
//!   paying again (a merge that kept an older `pending` copy of the note);
//! - replacing the audio starts a new job; a deleted note is never recreated.
//!
//! Intermediate statuses are not written to the note: devices see `pending`
//! until the transcript (or a refusal, as `failed`) arrives, which keeps the
//! relay from publishing a revision per poll.

use super::assembly::{AssemblyError, AssemblySession};
use super::{
    awaited_cloud_result, collect_recording_notes, save_transcription_json, RecordingNoteInfo,
    CLOUD_RESULT_GRACE_MS, MISSING_AUDIO_ERROR,
};
use crate::ports::profiles::TranscriptionMode;
use crate::{
    now_ms, parse_note_front_matter, write_note_with_front_matter, RECORDING_STATUS_COMPLETED,
    RECORDING_STATUS_FAILED, RECORDING_STATUS_PENDING, RECORDING_STATUS_PROCESSING,
    RECORDING_STATUS_QUEUED,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
};

const FIRST_RETRY_MS: i64 = 30_000;
const MAX_RETRY_MS: i64 = 60 * 60 * 1000;
/// Journal entries of notes no longer seen (deleted, or transcribed elsewhere).
const FORGET_AFTER_MS: i64 = 30 * 24 * 60 * 60 * 1000;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
enum JobState {
    /// Found after a sync; nothing sent yet.
    Waiting,
    /// AssemblyAI accepted the upload; poll this id.
    Submitted { transcript_id: String },
    /// The result, kept to (re)apply without another request.
    Transcribed { transcript_id: String, text: String },
    /// Refused (key, audio, provider error). The note says `failed`.
    Failed { error: String },
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct Job {
    audio_hash: String,
    state: JobState,
    #[serde(default)]
    attempts: u32,
    #[serde(default)]
    retry_at_ms: i64,
    #[serde(default)]
    seen_ms: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    last_error: Option<String>,
}

impl Job {
    fn new(audio_hash: String) -> Self {
        Self {
            audio_hash,
            state: JobState::Waiting,
            attempts: 0,
            retry_at_ms: 0,
            seen_ms: 0,
            last_error: None,
        }
    }
}

#[derive(Default, Serialize, Deserialize)]
struct Journal {
    #[serde(default)]
    jobs: BTreeMap<String, Job>,
}

/// What one pass did. `changed()` means notes were written and need a sync.
#[derive(Debug, Default, Serialize)]
pub struct ServerPassReport {
    /// The folder's `transcription_mode` is `server`.
    pub enabled: bool,
    /// Note paths that received a transcript.
    pub completed: Vec<String>,
    /// Note paths marked `failed` (refused by the provider).
    pub failed: Vec<String>,
    /// Audio of waiting recordings that this checkout has not downloaded.
    pub missing_audio: Vec<String>,
    /// Jobs left for a later pass (network trouble, rate limits, timeouts).
    pub waiting: usize,
    /// Earliest time a waiting job may be retried.
    pub next_retry_ms: Option<i64>,
}

impl ServerPassReport {
    pub fn changed(&self) -> bool {
        !self.completed.is_empty() || !self.failed.is_empty()
    }
}

pub struct ServerTranscriber {
    root: PathBuf,
    journal_path: PathBuf,
    api_key: String,
    session: AssemblySession,
}

enum Outcome {
    Completed,
    Failed,
    Later,
    Skipped,
}

impl ServerTranscriber {
    /// `journal_path` must be outside the notes root: it holds transcripts
    /// and provider ids and is never synced.
    pub fn new(root: PathBuf, journal_path: PathBuf, api_key: &str) -> Result<Self, String> {
        let api_key = api_key.trim();
        if api_key.is_empty() {
            return Err("AssemblyAI API key is required.".into());
        }
        if journal_path.starts_with(&root) {
            return Err("Keep the transcription journal outside the notes folder.".into());
        }
        Ok(Self {
            root,
            journal_path,
            api_key: api_key.into(),
            session: AssemblySession::new()?,
        })
    }

    #[cfg(test)]
    pub(crate) fn with_session(root: PathBuf, journal_path: PathBuf, session: AssemblySession) -> Self {
        Self {
            root,
            journal_path,
            api_key: "synthetic-key".into(),
            session,
        }
    }

    pub fn run(&self) -> Result<ServerPassReport, String> {
        let mut report = ServerPassReport::default();
        let mode = crate::load_profile_settings(&self.root).effective_transcription_mode();
        if mode != TranscriptionMode::Server {
            return Ok(report);
        }
        report.enabled = true;
        let now = now_ms().unwrap_or(0);
        let mut journal = self.load()?;
        for info in collect_recording_notes(&self.root)? {
            if !waiting_for_server(&info, now) {
                continue;
            }
            let Some(id) = note_id(&info.note_path) else {
                continue;
            };
            if !info.audio_path.is_file() {
                report.missing_audio.push(info.audio_rel.clone());
                continue;
            }
            let bytes = fs::read(&info.audio_path).map_err(|e| e.to_string())?;
            let hash = sha256(&bytes);
            let job = journal
                .jobs
                .entry(id.clone())
                .or_insert_with(|| Job::new(hash.clone()));
            if job.audio_hash != hash {
                // The audio was replaced: an older transcript no longer applies.
                *job = Job::new(hash.clone());
            }
            if matches!(job.state, JobState::Failed { .. }) {
                // The note is waiting again: someone asked for a retry.
                *job = Job::new(hash.clone());
            }
            job.seen_ms = now;
            if job.retry_at_ms > now {
                report.waiting += 1;
                report.next_retry_ms = Some(
                    report
                        .next_retry_ms
                        .map_or(job.retry_at_ms, |at| at.min(job.retry_at_ms)),
                );
                continue;
            }
            self.save(&journal)?;
            match self.process(&mut journal, &id, &info, bytes)? {
                Outcome::Completed => report.completed.push(info.note_rel.clone()),
                Outcome::Failed => report.failed.push(info.note_rel.clone()),
                Outcome::Later => {
                    report.waiting += 1;
                    let at = journal.jobs[&id].retry_at_ms;
                    report.next_retry_ms =
                        Some(report.next_retry_ms.map_or(at, |next| next.min(at)));
                }
                Outcome::Skipped => {}
            }
        }
        journal
            .jobs
            .retain(|_, job| now.saturating_sub(job.seen_ms) < FORGET_AFTER_MS);
        self.save(&journal)?;
        Ok(report)
    }

    fn process(
        &self,
        journal: &mut Journal,
        id: &str,
        info: &RecordingNoteInfo,
        bytes: Vec<u8>,
    ) -> Result<Outcome, String> {
        let mut audio = Some(bytes);
        // Waiting → Submitted → Transcribed, persisting each step.
        for _ in 0..4 {
            let job = journal.jobs.get_mut(id).ok_or("Missing journal entry")?;
            let hash = job.audio_hash.clone();
            match job.state.clone() {
                JobState::Transcribed {
                    transcript_id,
                    text,
                } => {
                    let applied = self.apply(info, id, &hash, &transcript_id, &text)?;
                    return Ok(if applied {
                        Outcome::Completed
                    } else {
                        Outcome::Skipped
                    });
                }
                JobState::Failed { .. } => return Ok(Outcome::Skipped),
                JobState::Submitted { transcript_id } => {
                    match self.session.wait_for(&transcript_id, &self.api_key) {
                        Ok(result) => {
                            if let Err(error) =
                                save_transcription_json(&info.audio_path, "assemblyai", &result.json)
                            {
                                eprintln!("[relay] transcript JSON for {}: {error}", info.note_rel);
                            }
                            job.state = JobState::Transcribed {
                                transcript_id: result.id,
                                text: result.text,
                            };
                            job.last_error = None;
                        }
                        Err(AssemblyError::UnknownTranscript(error)) => {
                            eprintln!("[relay] cannot poll {}: {error}; uploading again", info.note_rel);
                            job.state = JobState::Waiting;
                        }
                        Err(AssemblyError::Transient(error)) => {
                            later(job, error);
                            self.save(journal)?;
                            return Ok(Outcome::Later);
                        }
                        Err(AssemblyError::Fatal(error)) => {
                            return self.fail(journal, id, info, error);
                        }
                    }
                }
                JobState::Waiting => {
                    let bytes = match audio.take() {
                        Some(bytes) => bytes,
                        None => fs::read(&info.audio_path).map_err(|e| e.to_string())?,
                    };
                    if sha256(&bytes) != hash {
                        return Ok(Outcome::Skipped);
                    }
                    match self.session.submit(bytes, &self.api_key) {
                        Ok(transcript_id) => job.state = JobState::Submitted { transcript_id },
                        Err(AssemblyError::Transient(error)) => {
                            later(job, error);
                            self.save(journal)?;
                            return Ok(Outcome::Later);
                        }
                        Err(error) => return self.fail(journal, id, info, error.into_message()),
                    }
                }
            }
            self.save(journal)?;
        }
        Err("Transcription job did not settle".into())
    }

    fn fail(
        &self,
        journal: &mut Journal,
        id: &str,
        info: &RecordingNoteInfo,
        error: String,
    ) -> Result<Outcome, String> {
        if let Some(job) = journal.jobs.get_mut(id) {
            job.state = JobState::Failed {
                error: error.clone(),
            };
            job.last_error = Some(error.clone());
        }
        self.save(journal)?;
        let written = crate::application::workspace::with_workspace_write(&self.root, || {
            let Some((mut meta, body)) = current_note(info, id)? else {
                return Ok(false);
            };
            meta.transcription_status = Some(RECORDING_STATUS_FAILED.into());
            meta.transcription_error = Some(format!("Relay: {error}"));
            meta.transcription_updated_ms = now_ms().or(meta.transcription_updated_ms);
            write_note_with_front_matter(&info.note_path, &meta, &body)?;
            Ok(true)
        })?;
        Ok(if written {
            Outcome::Failed
        } else {
            Outcome::Skipped
        })
    }

    /// Write the transcript into the note it belongs to. Text a person
    /// already typed stays first; the transcript follows it. Unknown
    /// frontmatter is preserved by the parser's passthrough lines.
    fn apply(
        &self,
        info: &RecordingNoteInfo,
        id: &str,
        hash: &str,
        transcript_id: &str,
        text: &str,
    ) -> Result<bool, String> {
        crate::application::workspace::with_workspace_write(&self.root, || {
            let Some((mut meta, body)) = current_note(info, id)? else {
                return Ok(false);
            };
            match fs::read(&info.audio_path) {
                Ok(bytes) if sha256(&bytes) == hash => {}
                _ => return Ok(false),
            }
            let now = now_ms();
            meta.updated_ms = now.or(meta.updated_ms);
            meta.transcription_updated_ms = now.or(meta.transcription_updated_ms);
            meta.transcription_id = Some(transcript_id.into());
            if crate::is_encrypted_note_body(&body) {
                // A device encrypts note bodies at rest; the relay cannot add
                // text to ciphertext. Leave the body and say why.
                meta.transcription_status = Some(RECORDING_STATUS_FAILED.into());
                meta.transcription_error = Some(
                    "Relay: this note body is encrypted on a device, so the server cannot add its transcript."
                        .into(),
                );
                write_note_with_front_matter(&info.note_path, &meta, &body)?;
                return Ok(true);
            }
            meta.transcription_status = Some(RECORDING_STATUS_COMPLETED.into());
            meta.transcription_error = None;
            let transcript = text.trim();
            let next = match (body.trim().is_empty(), transcript.is_empty()) {
                (_, true) => body,
                (true, false) => format!("{transcript}\n"),
                (false, false) => format!("{}\n\n{transcript}\n", body.trim_end()),
            };
            write_note_with_front_matter(&info.note_path, &meta, &next)?;
            Ok(true)
        })
    }

    fn load(&self) -> Result<Journal, String> {
        match fs::read(&self.journal_path) {
            Ok(bytes) => serde_json::from_slice(&bytes)
                .map_err(|_| "Invalid server transcription journal".into()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Journal::default()),
            Err(e) => Err(e.to_string()),
        }
    }

    fn save(&self, journal: &Journal) -> Result<(), String> {
        type_sync_peer::atomic_write(
            &self.journal_path,
            &serde_json::to_vec_pretty(journal).map_err(|e| e.to_string())?,
        )
    }
}

fn later(job: &mut Job, error: String) {
    job.attempts = job.attempts.saturating_add(1);
    let delay = FIRST_RETRY_MS
        .saturating_mul(1_i64 << job.attempts.saturating_sub(1).min(10))
        .min(MAX_RETRY_MS);
    job.retry_at_ms = now_ms().unwrap_or(0).saturating_add(delay);
    eprintln!("[relay] transcription will retry: {error}");
    job.last_error = Some(error);
}

/// Waiting for a transcript, and not a phone's own cloud job (mode switches).
fn waiting_for_server(info: &RecordingNoteInfo, now: i64) -> bool {
    let waiting = match info.status.as_str() {
        RECORDING_STATUS_PENDING | RECORDING_STATUS_QUEUED | RECORDING_STATUS_PROCESSING => true,
        RECORDING_STATUS_FAILED => info.error.as_deref() == Some(MISSING_AUDIO_ERROR),
        _ => false,
    };
    let phone_job = awaited_cloud_result(info).is_some()
        && info
            .updated_ms
            .is_some_and(|at| now.saturating_sub(at) < CLOUD_RESULT_GRACE_MS);
    waiting && !phone_job
}

fn note_id(path: &Path) -> Option<String> {
    let raw = fs::read_to_string(path).ok()?;
    parse_note_front_matter(&raw).0.id
}

/// The note as it is now, if it is still this recording and still waiting.
fn current_note(
    info: &RecordingNoteInfo,
    id: &str,
) -> Result<Option<(crate::NoteFrontMatter, String)>, String> {
    let raw = match fs::read_to_string(&info.note_path) {
        Ok(raw) => raw,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e.to_string()),
    };
    let (meta, body) = parse_note_front_matter(&raw);
    let same_audio = meta
        .recording_audio_path
        .as_deref()
        .is_some_and(|path| path.trim().trim_start_matches("./") == info.audio_rel);
    if meta.id.as_deref() != Some(id)
        || !same_audio
        || meta.transcription_status.as_deref() == Some(RECORDING_STATUS_COMPLETED)
    {
        return Ok(None);
    }
    Ok(Some((meta, body)))
}

fn sha256(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}

#[cfg(test)]
mod tests;
