//! Audio recording: save, transcription queue (local Whisper, AssemblyAI, or a
//! shell-registered provider), listing.

use crate::AppEnv;
use serde::{Deserialize, Serialize};
use std::{
    collections::{HashSet, VecDeque},
    fs,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, OnceLock},
    thread,
};
use uuid::Uuid;

use crate::ports::recordings::{RecordingsGateway, TranscriptionProvider};
use crate::{
    allocate_note_file_name, collect_markdown_note_files, decode_audio_base64, generate_note_id,
    is_storage_folder_path, note_parent_folder_path, notes_root, now_ms, parse_note_front_matter,
    resolve_path, sanitize_relative, strip_root, uuid_tail_without_timestamp_prefix,
    write_note_with_front_matter, NoteFileNameFormat, NoteFrontMatter, BASE64,
    RECORDINGS_STORAGE_FOLDER, RECORDING_STATUS_COMPLETED, RECORDING_STATUS_FAILED,
    RECORDING_STATUS_PENDING, RECORDING_STATUS_PROCESSING, STREAM_FOLDER,
};
use base64::Engine as _;

// Transcription backends — the worker below dispatches to whichever the job
// selects (local Whisper on desktop, AssemblyAI on iOS).
mod assembly;
mod transcripts;
mod whisper;
pub use assembly::transcribe_audio_bytes_with_assembly;
pub use transcripts::{save_transcription_json, transcript_json_paths, TranscriptJsonPaths};
pub use whisper::{
    check_whisper_availability, reformat_transcript_with_word_gaps, save_word_level_json,
    transcribe_audio_local_whisper,
};

// ── Constants ──────────────────────────────────────────────────────────────────

const AUDIO_FILE_NAME_PREFIX: &str = "audio";
const MISSING_AUDIO_ERROR: &str = "Audio file is missing.";
pub const RECORDING_FRONTMATTER_TYPE: &str = "audio_recording";

pub const DEFAULT_WHISPER_MODEL: &str = "large-v3";

/// The `AppConfig.transcription_provider` value that selects the cloud
/// backend; anything else (including the "whisper" default) means local
/// Whisper, so an unrecognized value degrades to the key-less backend.
pub const TRANSCRIPTION_PROVIDER_ASSEMBLYAI: &str = "assemblyai";

// ── Types ──────────────────────────────────────────────────────────────────────

/// Arguments for saving a new audio recording to disk.
#[derive(Deserialize)]
pub struct SaveRecordingArgs {
    pub audio_base64: String,
    pub mime_type: Option<String>,
    pub folder_path: Option<String>,
    #[serde(default)]
    pub file_name_format: NoteFileNameFormat,
}

/// Paths returned after successfully writing a recording note and audio file.
#[derive(Serialize)]
pub struct RecordingWriteResult {
    pub folder_path: String,
    pub note_path: String,
    pub audio_path: String,
}

/// Arguments for queuing transcription via AssemblyAI.
#[derive(Deserialize)]
pub struct QueueRecordingsArgs {
    pub assembly_api_key: Option<String>,
}

/// Arguments for queuing transcription via local Whisper.
#[derive(Deserialize)]
pub struct QueueLocalTranscriptionsArgs {
    pub model: Option<String>,
}

/// Arguments for re-triggering a single note's transcription.
#[derive(Deserialize)]
pub struct RetriggerTranscriptionArgs {
    pub note_path: String,
    pub model: Option<String>,
    /// Backend to retry with: "assemblyai" or "whisper". Absent falls back to
    /// the app config's `transcription_provider`, so a retry uses the same
    /// backend the queue would have used.
    pub provider: Option<String>,
    /// Overrides the stored AssemblyAI key, same as the cloud queue args.
    pub assembly_api_key: Option<String>,
    /// Save the provider's JSON either way; replace the note body only when true.
    #[serde(default = "default_replace_note_body")]
    pub replace_note_body: bool,
}

fn default_replace_note_body() -> bool {
    true
}

#[derive(Deserialize)]
pub struct CheckWhisperStatusArgs {
    pub model: Option<String>,
    /// When true, provision the managed env (and download the model) instead of
    /// only probing readiness. Driven by the explicit "Set up" button.
    #[serde(default)]
    pub setup: bool,
}

/// Summary returned after scanning and queuing recording notes for transcription.
#[derive(Serialize)]
pub struct RecordingTranscriptionQueueResult {
    pub scanned: usize,
    pub queued: usize,
    pub skipped: usize,
    pub in_flight: usize,
    /// The recordings this call queued, so a shell can follow them.
    pub queued_paths: Vec<String>,
}

/// Live progress for whichever transcription job is currently running (local
/// Whisper only — cloud/provider backends have no incremental signal).
/// Raw seconds rather than a pre-computed fraction, so the frontend can
/// render either "12s / 48s" or a percentage and divide defensively.
#[derive(Clone, Serialize)]
pub struct TranscriptionProgress {
    pub processed_seconds: f64,
    pub total_seconds: f64,
}

/// Current state of the transcription worker queue.
#[derive(Serialize)]
pub struct RecordingQueueSnapshot {
    pub running: bool,
    pub current_recording: Option<String>,
    pub pending: Vec<String>,
    pub in_flight: usize,
    pub progress: Option<TranscriptionProgress>,
}

/// Single recording entry for the frontend recordings list.
#[derive(Serialize)]
pub struct RecordingListItem {
    pub note_path: String,
    pub folder_path: String,
    pub audio_path: Option<String>,
    pub archived_on_desktop: bool,
    pub status: String,
    pub error: Option<String>,
    pub updated_ms: Option<i64>,
    pub is_queued: bool,
    pub is_processing: bool,
}

/// Combined queue snapshot and recordings list for the frontend.
#[derive(Serialize)]
pub struct RecordingsListResult {
    pub queue: RecordingQueueSnapshot,
    pub recordings: Vec<RecordingListItem>,
}

/// Arguments for reading a recording's raw audio bytes.
#[derive(Deserialize)]
pub struct ReadRecordingAudioArgs {
    pub path: String,
}

/// Base64-encoded audio data with MIME type, returned to the frontend.
#[derive(Serialize)]
pub struct RecordingAudioPayload {
    pub mime_type: String,
    pub audio_base64: String,
}

/// Platform native recorder availability and state.
#[derive(Serialize)]
pub struct NativeRecorderCapabilities {
    pub supported: bool,
    pub recording: bool,
    pub started_ms: Option<i64>,
}

/// Local Whisper availability check result.
#[derive(Serialize)]
pub struct WhisperStatusResult {
    pub available: bool,
    pub python_found: bool,
    pub error: Option<String>,
}

/// Determines which transcription backend to use for a queued job.
#[derive(Clone)]
pub enum TranscriptionMethod {
    AssemblyAi {
        api_key: String,
        /// Phones: the transcript id is kept in the note as soon as the job is
        /// submitted, and network trouble leaves the recording to resume on the
        /// next queue call (`pending` before submission, `processing` with its
        /// id after) instead of failing it. The OS may suspend a phone app in
        /// the middle of any request. Desktops leave it off.
        resumable: bool,
    },
    /// Local faster-whisper running in the app-managed Python environment.
    /// Carries an `AppEnv` so the worker can provision the env lazily.
    LocalWhisper {
        model: String,
        app: AppEnv,
    },
    /// A shell-registered [`TranscriptionProvider`] — e.g. native on-device
    /// speech recognition plugged in through the mobile FFI.
    Provider {
        provider: Arc<dyn TranscriptionProvider>,
    },
}

/// A single pending transcription job in the queue.
#[derive(Clone)]
pub struct QueuedTranscriptionJob {
    pub note_rel: String,
    pub note_path: PathBuf,
    pub audio_path: PathBuf,
    pub method: TranscriptionMethod,
    pub replace_note_body: bool,
    /// An AssemblyAI transcript submitted earlier and not fetched yet: the
    /// job polls it instead of uploading the audio again.
    pub resume_id: Option<String>,
}

/// Core recordings gateway. It owns native-recorder state, note/audio
/// filesystem writes, and background transcription queue mutation.
pub struct RecordingsAdapter {
    app: AppEnv,
}

impl RecordingsAdapter {
    /// Retry a Lock Screen capture after the caller lost the response or the
    /// process stopped between writing the audio and committing the note.
    pub fn save_quick_capture(
        &self,
        root: &Path,
        source: &Path,
        capture_id: &str,
        created_ms: i64,
    ) -> Result<RecordingWriteResult, String> {
        crate::ensure_security_unlocked_for_app(&self.app)?;
        let id = Uuid::parse_str(capture_id)
            .map_err(|error| error.to_string())?
            .to_string();
        let folder = root.join(STREAM_FOLDER);
        let storage = recording_storage_root(root);
        let note = folder.join(format!("{id}.md"));
        let audio = storage.join(format!("{AUDIO_FILE_NAME_PREFIX}-{id}.m4a"));
        let audio_relative = strip_root(root, &audio);
        let bytes = fs::read(source).map_err(|error| error.to_string())?;
        validate_audio_payload(&bytes, "m4a")?;
        crate::application::workspace::with_workspace_write(root, || {
            fs::create_dir_all(&folder).map_err(|error| error.to_string())?;
            fs::create_dir_all(&storage).map_err(|error| error.to_string())?;
            let canonical_root = root.canonicalize().map_err(|error| error.to_string())?;
            for parent in [&folder, &storage] {
                if parent.canonicalize().map_err(|error| error.to_string())?
                    != canonical_root.join(parent.strip_prefix(root).map_err(|error| error.to_string())?)
                {
                    return Err("Quick recording storage cannot use symlinks.".into());
                }
            }
            let existing = match fs::read_to_string(&note) {
                Ok(raw) => {
                    let (front, _) = parse_note_front_matter(&raw);
                    if front.id.as_deref() != Some(&id)
                        || front.recording_audio_path.as_deref() != Some(&audio_relative)
                    {
                        return Err("Quick recording note path is already in use.".into());
                    }
                    true
                }
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => false,
                Err(error) => return Err(error.to_string()),
            };
            match fs::read(&audio) {
                Ok(old) if old == bytes => {}
                Ok(_) => return Err("Quick recording audio path is already in use.".into()),
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                    persist_quick_capture(&audio, &bytes)?;
                }
                Err(error) => return Err(error.to_string()),
            }
            if !existing {
                let front = NoteFrontMatter {
                    id: Some(id),
                    created_ms: Some(created_ms),
                    updated_ms: Some(created_ms),
                    note_type: Some(RECORDING_FRONTMATTER_TYPE.to_string()),
                    recording_audio_path: Some(audio_relative.clone()),
                    transcription_status: Some(RECORDING_STATUS_PENDING.to_string()),
                    transcription_updated_ms: Some(created_ms),
                    ..Default::default()
                };
                let body = crate::encrypt_note_body_for_write(&recording_initial_body())?;
                let text = crate::render_note_with_front_matter(&front, &body);
                persist_quick_capture(&note, text.as_bytes())?;
            }
            Ok(RecordingWriteResult {
                folder_path: STREAM_FOLDER.to_string(),
                note_path: strip_root(root, &note),
                audio_path: audio_relative,
            })
        })
    }

    pub fn new(app: AppEnv) -> Self {
        Self { app }
    }

    /// Build the AssemblyAI method, taking the key from the caller's override
    /// or falling back to the stored app config.
    fn assembly_method(
        &self,
        key_override: Option<&str>,
        resumable: bool,
    ) -> Result<TranscriptionMethod, String> {
        let app_data = crate::app_data_dir(&self.app)?;
        let app_config = crate::load_app_config(&app_data);
        let api_key = key_override
            .filter(|value| !value.trim().is_empty())
            .unwrap_or(app_config.assemblyai_api_key.as_str())
            .trim();
        if api_key.is_empty() {
            return Err("AssemblyAI API key is required.".to_string());
        }
        Ok(TranscriptionMethod::AssemblyAi {
            api_key: api_key.to_string(),
            resumable,
        })
    }

    /// Build the local Whisper method, taking the model from the caller's
    /// override or falling back to the stored app config.
    fn whisper_method(&self, model_override: Option<&str>) -> Result<TranscriptionMethod, String> {
        let app_data = crate::app_data_dir(&self.app)?;
        let app_config = crate::load_app_config(&app_data);
        let model = model_override
            .filter(|value| !value.trim().is_empty())
            .unwrap_or(app_config.whisper_model.as_str())
            .trim();
        if model.is_empty() {
            return Err("Whisper model is required.".to_string());
        }
        Ok(TranscriptionMethod::LocalWhisper {
            model: model.to_string(),
            app: self.app.clone(),
        })
    }

    /// Resolve the backend for a retry: explicit `provider` wins, otherwise
    /// the app config's desktop default, otherwise local Whisper.
    fn configured_method(
        &self,
        provider: Option<&str>,
        model_override: Option<&str>,
        key_override: Option<&str>,
    ) -> Result<TranscriptionMethod, String> {
        let requested = match provider.map(str::trim).filter(|value| !value.is_empty()) {
            Some(value) => value.to_string(),
            None => {
                let app_data = crate::app_data_dir(&self.app)?;
                crate::load_app_config(&app_data).transcription_provider
            }
        };
        if requested.eq_ignore_ascii_case(TRANSCRIPTION_PROVIDER_ASSEMBLYAI) {
            self.assembly_method(key_override, false)
        } else {
            self.whisper_method(model_override)
        }
    }

    /// Queue pending recordings for a shell-registered transcription provider.
    /// Not part of [`RecordingsGateway`] — only shells that register a provider
    /// (the mobile FFI) call this.
    pub fn queue_with_provider(
        &self,
        provider: Arc<dyn TranscriptionProvider>,
    ) -> Result<RecordingTranscriptionQueueResult, String> {
        let root = crate::ensured_notes_root(&self.app)?;
        queue_recordings_for_provider_transcription(&root, provider)
    }

    /// The cloud queue for every waiting recording; `resumable` is the phone
    /// behavior (see [`TranscriptionMethod::AssemblyAi`]). Not part of
    /// [`RecordingsGateway`] — the mobile FFI calls it.
    pub fn queue_cloud_with(
        &self,
        key_override: Option<&str>,
        resumable: bool,
    ) -> Result<RecordingTranscriptionQueueResult, String> {
        let method = self.assembly_method(key_override, resumable)?;
        let root = crate::ensured_notes_root(&self.app)?;
        queue_recordings_with_method(&root, &method)
    }

    /// Queue one recording for AssemblyAI now, whatever its status: a phone's
    /// Stop or an explicit retry. A submitted job is polled, not uploaded again.
    pub fn queue_one_cloud(
        &self,
        note_path: &str,
        key_override: Option<&str>,
        resumable: bool,
    ) -> Result<RecordingTranscriptionQueueResult, String> {
        crate::ensure_security_unlocked_for_app(&self.app)?;
        let method = self.assembly_method(key_override, resumable)?;
        let root = crate::ensured_notes_root(&self.app)?;
        let note_rel = note_path.trim();
        if note_rel.is_empty() {
            return Err("Note path is required.".to_string());
        }
        let queued = retrigger_with_options(&root, note_rel, method, true)?;
        Ok(RecordingTranscriptionQueueResult {
            scanned: 1,
            queued: usize::from(queued.is_some()),
            skipped: usize::from(queued.is_none()),
            in_flight: recording_queue_snapshot().in_flight,
            queued_paths: queued.into_iter().collect(),
        })
    }
}

fn persist_quick_capture(path: &Path, bytes: &[u8]) -> Result<(), String> {
    use std::io::Write;

    let mut file = tempfile::NamedTempFile::new_in(path.parent().ok_or("Missing capture folder")?)
        .map_err(|error| error.to_string())?;
    file.write_all(bytes).map_err(|error| error.to_string())?;
    file.as_file()
        .sync_all()
        .map_err(|error| error.to_string())?;
    file.persist_noclobber(path)
        .map_err(|error| error.to_string())?;
    #[cfg(unix)]
    fs::File::open(path.parent().unwrap())
        .and_then(|directory| directory.sync_all())
        .map_err(|error| error.to_string())?;
    Ok(())
}


impl RecordingsGateway for RecordingsAdapter {
    type NativeCapabilities = NativeRecorderCapabilities;
    type AudioPayload = RecordingAudioPayload;
    type SaveArgs = SaveRecordingArgs;
    type WriteResult = RecordingWriteResult;
    type CloudQueueArgs = QueueRecordingsArgs;
    type LocalQueueArgs = QueueLocalTranscriptionsArgs;
    type QueueResult = RecordingTranscriptionQueueResult;
    type RetriggerArgs = RetriggerTranscriptionArgs;
    type WhisperArgs = CheckWhisperStatusArgs;
    type WhisperStatus = WhisperStatusResult;
    type ListResult = RecordingsListResult;
    type ReadArgs = ReadRecordingAudioArgs;

    // Native capture is a shell concern: the Tauri iOS shell wraps this adapter
    // and overrides the three native_* methods with AVAudioRecorder; React
    // Native records through its own audio module and only calls save().
    fn native_capabilities(&self) -> Result<Self::NativeCapabilities, String> {
        Ok(NativeRecorderCapabilities {
            supported: false,
            recording: false,
            started_ms: None,
        })
    }

    fn start_native(&self) -> Result<(), String> {
        Err("Native iOS audio recorder is unavailable on this platform.".to_string())
    }

    fn stop_native(&self) -> Result<Self::AudioPayload, String> {
        Err("Native iOS audio recorder is unavailable on this platform.".to_string())
    }

    fn save(&self, args: Self::SaveArgs) -> Result<Self::WriteResult, String> {
        let bytes = decode_audio_base64(&args.audio_base64)?;
        self.save_bytes(args, bytes)
    }

    fn queue_cloud(&self, args: Self::CloudQueueArgs) -> Result<Self::QueueResult, String> {
        self.queue_cloud_with(args.assembly_api_key.as_deref(), false)
    }

    fn queue_local(&self, args: Self::LocalQueueArgs) -> Result<Self::QueueResult, String> {
        let method = self.whisper_method(args.model.as_deref())?;
        let root = crate::ensured_notes_root(&self.app)?;
        queue_recordings_with_method(&root, &method)
    }

    fn retrigger(&self, args: Self::RetriggerArgs) -> Result<(), String> {
        crate::ensure_security_unlocked_for_app(&self.app)?;
        let root = crate::ensured_notes_root(&self.app)?;
        let note_rel = args.note_path.trim();
        if note_rel.is_empty() {
            return Err("Note path is required.".to_string());
        }
        let method = self.configured_method(
            args.provider.as_deref(),
            args.model.as_deref(),
            args.assembly_api_key.as_deref(),
        )?;
        retrigger_with_options(&root, note_rel, method, args.replace_note_body).map(|_| ())
    }

    fn whisper_status(&self, args: Self::WhisperArgs) -> Self::WhisperStatus {
        check_whisper_availability(&self.app, args.model.as_deref(), args.setup)
    }

    fn list(&self) -> Result<Self::ListResult, String> {
        let root = crate::ensured_notes_root(&self.app)?;
        let queue = recording_queue_snapshot();
        let pending_set = queue
            .pending
            .iter()
            .map(String::as_str)
            .collect::<HashSet<_>>();

        let mut recordings = collect_recording_notes(&root)?
            .into_iter()
            .map(|recording| {
                let folder_path = note_parent_folder_path(&recording.note_rel);
                let audio_exists = recording.audio_path.is_file();
                let archived_on_desktop =
                    !audio_exists && crate::is_audio_evicted_locally(&root, &recording.audio_rel);
                let mut error = recording.error.clone();
                if !audio_exists && !archived_on_desktop {
                    error = Some(MISSING_AUDIO_ERROR.to_string());
                }
                RecordingListItem {
                    note_path: recording.note_rel.clone(),
                    folder_path,
                    audio_path: if audio_exists {
                        Some(recording.audio_rel.clone())
                    } else {
                        None
                    },
                    archived_on_desktop,
                    status: recording.status.clone(),
                    error,
                    updated_ms: recording.updated_ms,
                    is_queued: pending_set.contains(recording.note_rel.as_str()),
                    is_processing: queue.current_recording.as_deref()
                        == Some(recording.note_rel.as_str()),
                }
            })
            .collect::<Vec<_>>();

        recordings.sort_by(|a, b| b.updated_ms.unwrap_or(0).cmp(&a.updated_ms.unwrap_or(0)));
        Ok(RecordingsListResult { queue, recordings })
    }

    fn read_audio(&self, args: Self::ReadArgs) -> Result<Self::AudioPayload, String> {
        let root = crate::ensured_notes_root(&self.app)?;
        if crate::is_audio_evicted_locally(&root, args.path.trim()) {
            return Err(
                "Audio is archived on your computer and is no longer cached on this phone."
                    .to_string(),
            );
        }
        let audio_path = resolve_recording_audio_absolute_path(&root, &args.path)?;
        let bytes = fs::read(&audio_path).map_err(|error| error.to_string())?;
        Ok(RecordingAudioPayload {
            mime_type: audio_mime_from_path(&audio_path).to_string(),
            audio_base64: BASE64.encode(bytes),
        })
    }
}

impl RecordingsAdapter {
    pub fn save_from_file(
        &self,
        source: &Path,
        args: SaveRecordingArgs,
    ) -> Result<RecordingWriteResult, String> {
        self.save_bytes(args, fs::read(source).map_err(|error| error.to_string())?)
    }
    fn save_bytes(
        &self,
        args: SaveRecordingArgs,
        audio_bytes: Vec<u8>,
    ) -> Result<RecordingWriteResult, String> {
        let root = crate::ensured_notes_root(&self.app)?;
        if audio_bytes.is_empty() {
            return Err("Audio payload is empty.".to_string());
        }

        let (target_folder_rel, target_folder_path) =
            resolve_recording_target_folder(&self.app, args.folder_path.as_deref())?;
        let extension = audio_extension_from_mime(args.mime_type.as_deref());
        validate_audio_payload(&audio_bytes, extension)?;
        let audio_path = recording_audio_file_path(&root, extension)?;
        fs::write(&audio_path, audio_bytes).map_err(|error| error.to_string())?;

        let now = now_ms().unwrap_or(0);
        write_recording_note(
            &root,
            &audio_path,
            target_folder_rel,
            &target_folder_path,
            now,
            args.file_name_format,
        )
    }

    /// Resolve + validate a root-relative recording audio path into an
    /// absolute path, for shells that serve the file directly (e.g. the
    /// desktop app's Tauri asset protocol) instead of reading it into an
    /// IPC payload. Not part of [`RecordingsGateway`] — desktop-only.
    pub fn resolve_audio_absolute_path(&self, path: &str) -> Result<String, String> {
        let root = crate::ensured_notes_root(&self.app)?;
        if crate::is_audio_evicted_locally(&root, path.trim()) {
            return Err(
                "Audio is archived on your computer and is no longer cached on this phone.".into(),
            );
        }
        let audio_path = resolve_recording_audio_absolute_path(&root, path)?;
        if !audio_path.is_file() {
            return Err(MISSING_AUDIO_ERROR.into());
        }
        Ok(audio_path.to_string_lossy().into_owned())
    }

    /// Start a bulk import of existing audio files (e.g. Voice Memos already
    /// on disk) as recording notes, one per file, in a background worker
    /// thread. Progress is polled via [`Self::audio_import_status`]. Not part
    /// of [`RecordingsGateway`] — desktop-only (needs a native file picker).
    pub fn import_audio_files(&self, args: ImportAudioFilesArgs) -> Result<(), String> {
        let root = crate::ensured_notes_root(&self.app)?;
        let (target_folder_rel, target_folder_path) =
            resolve_recording_target_folder(&self.app, args.target_folder.as_deref())?;
        begin_audio_import(target_folder_rel)?;
        thread::spawn(move || run_audio_import(root, target_folder_path, args));
        Ok(())
    }

    pub fn audio_import_status(&self) -> AudioImportState {
        audio_import_snapshot()
    }
}

/// Parsed info for a recording note found during scanning.
#[derive(Clone)]
pub struct RecordingNoteInfo {
    pub note_rel: String,
    pub note_path: PathBuf,
    pub audio_rel: String,
    pub audio_path: PathBuf,
    pub status: String,
    pub error: Option<String>,
    /// The AssemblyAI transcript id: of the result, or of a submitted job
    /// that a phone has not fetched yet (while the status is in flight).
    pub transcription_id: Option<String>,
    pub created_ms: Option<i64>,
    pub updated_ms: Option<i64>,
}

/// In-memory state for the background transcription worker.
#[derive(Default)]
pub struct TranscriptionQueueState {
    pub running: bool,
    pub current_recording: Option<String>,
    pub pending: VecDeque<QueuedTranscriptionJob>,
    pub known_recordings: HashSet<String>,
    pub current_progress: Option<TranscriptionProgress>,
}

// ── Static ─────────────────────────────────────────────────────────────────────

static TRANSCRIPTION_QUEUE: OnceLock<Mutex<TranscriptionQueueState>> = OnceLock::new();

// ── Queue state ────────────────────────────────────────────────────────────────

/// Access the global transcription queue mutex.
pub fn transcription_queue_state() -> &'static Mutex<TranscriptionQueueState> {
    TRANSCRIPTION_QUEUE.get_or_init(|| Mutex::new(TranscriptionQueueState::default()))
}

/// Collect note paths that are currently queued or being transcribed.
pub fn active_transcription_note_paths() -> HashSet<String> {
    let queue = transcription_queue_state();
    let state = queue.lock().expect("transcription queue poisoned");
    let mut active = HashSet::with_capacity(state.pending.len() + 1);
    if let Some(current) = &state.current_recording {
        active.insert(current.clone());
    }
    active.extend(state.pending.iter().map(|job| job.note_rel.clone()));
    active
}

/// Snapshot the current queue state for the frontend.
pub fn recording_queue_snapshot() -> RecordingQueueSnapshot {
    let queue = transcription_queue_state();
    let state = queue.lock().expect("transcription queue poisoned");
    let pending = state
        .pending
        .iter()
        .map(|job| job.note_rel.clone())
        .collect::<Vec<_>>();
    RecordingQueueSnapshot {
        running: state.running,
        current_recording: state.current_recording.clone(),
        in_flight: pending.len() + usize::from(state.running),
        pending,
        progress: state.current_progress.clone(),
    }
}

/// Record the current job's live progress (called from the local Whisper
/// backend as it streams segments). Only one job is ever in flight — no
/// per-job-id keying needed.
fn set_transcription_progress(processed_seconds: f64, total_seconds: f64) {
    let queue = transcription_queue_state();
    if let Ok(mut state) = queue.lock() {
        state.current_progress = Some(TranscriptionProgress {
            processed_seconds,
            total_seconds,
        });
    }
}

/// Clear progress — called at job start (so a previous job's percentage
/// never leaks into the next one's initial render) and at job end (so a
/// finished/failed job doesn't leave a stale percentage on screen).
fn clear_transcription_progress() {
    let queue = transcription_queue_state();
    if let Ok(mut state) = queue.lock() {
        state.current_progress = None;
    }
}

// ── Audio helpers ──────────────────────────────────────────────────────────────

/// Map a MIME type to a file extension (defaults to "webm").
pub fn audio_extension_from_mime(mime_type: Option<&str>) -> &'static str {
    let Some(raw) = mime_type else {
        return "webm";
    };
    let normalized = raw.to_lowercase();
    if normalized.contains("mp4") || normalized.contains("aac") {
        return "m4a";
    }
    if normalized.contains("mpeg") || normalized.contains("mp3") {
        return "mp3";
    }
    if normalized.contains("wav") {
        return "wav";
    }
    if normalized.contains("ogg") {
        return "ogg";
    }
    if normalized.contains("flac") {
        return "flac";
    }
    "webm"
}

/// Reject an interrupted MP4/M4A recording before it is persisted and synced.
/// Apple recorders finalize the container by writing a top-level `moov` atom;
/// without it the media bytes cannot be decoded or repaired by Whisper.
fn validate_audio_payload(bytes: &[u8], extension: &str) -> Result<(), String> {
    if !matches!(extension, "m4a" | "mp4") {
        return Ok(());
    }

    let mut offset = 0usize;
    let mut has_ftyp = false;
    let mut has_moov = false;

    while bytes.len().saturating_sub(offset) >= 8 {
        let size32 = u32::from_be_bytes(
            bytes[offset..offset + 4]
                .try_into()
                .expect("slice has four bytes"),
        ) as usize;
        let atom_type = &bytes[offset + 4..offset + 8];
        let (header_len, atom_len) = if size32 == 1 {
            if bytes.len().saturating_sub(offset) < 16 {
                break;
            }
            let extended = u64::from_be_bytes(
                bytes[offset + 8..offset + 16]
                    .try_into()
                    .expect("slice has eight bytes"),
            );
            let Ok(atom_len) = usize::try_from(extended) else {
                break;
            };
            (16usize, atom_len)
        } else if size32 == 0 {
            (8usize, bytes.len() - offset)
        } else {
            (8usize, size32)
        };

        if atom_len < header_len || atom_len > bytes.len() - offset {
            break;
        }
        has_ftyp |= atom_type == b"ftyp";
        has_moov |= atom_type == b"moov";
        if has_ftyp && has_moov {
            return Ok(());
        }
        offset += atom_len;
    }

    Err("Audio recording is incomplete or invalid (missing M4A metadata).".to_string())
}

/// Infer MIME type from an audio file's extension.
pub fn audio_mime_from_path(path: &Path) -> &'static str {
    let ext = path
        .extension()
        .and_then(|value| value.to_str())
        .unwrap_or("")
        .to_lowercase();
    match ext.as_str() {
        "m4a" => "audio/mp4",
        "mp3" => "audio/mpeg",
        "wav" => "audio/wav",
        "ogg" => "audio/ogg",
        "webm" => "audio/webm",
        "aac" => "audio/aac",
        "mp4" => "audio/mp4",
        "flac" => "audio/flac",
        _ => "application/octet-stream",
    }
}

/// Build the note body for a recording (transcript text or empty).
fn recording_note_body(status: &str, transcript: Option<&str>) -> String {
    if status != RECORDING_STATUS_COMPLETED {
        return String::new();
    }
    let value = transcript.unwrap_or_default().trim();
    if value.is_empty() {
        String::new()
    } else {
        format!("{}\n", value)
    }
}

fn recording_storage_root(root: &Path) -> PathBuf {
    root.join(RECORDINGS_STORAGE_FOLDER)
}

/// Verify that an audio path resolves inside the recordings storage folder.
pub fn is_recording_audio_path_allowed(root: &Path, audio_path: &Path) -> bool {
    audio_path.starts_with(recording_storage_root(root))
}

/// Resolve a root-relative recording audio path to an absolute path, checking
/// it lands inside the allowed recordings storage folders and actually exists.
/// Shared by the base64 IPC read and the asset-protocol path resolver so both
/// shells enforce the exact same boundary.
pub fn resolve_recording_audio_absolute_path(
    root: &Path,
    path_rel: &str,
) -> Result<PathBuf, String> {
    let rel = sanitize_relative(path_rel)?;
    let audio_path = root.join(rel);
    if !is_recording_audio_path_allowed(root, &audio_path) {
        return Err("Only files inside recordings storage are allowed.".to_string());
    }
    if !audio_path.exists() || !audio_path.is_file() {
        return Err("Audio file not found.".to_string());
    }
    Ok(audio_path)
}

// ── Note scanning ──────────────────────────────────────────────────────────────

pub(crate) fn recording_info_from_note_meta(
    root: &Path,
    note_path: &Path,
    note_rel: &str,
    meta: &NoteFrontMatter,
) -> Option<RecordingNoteInfo> {
    if meta.note_type.as_deref() != Some(RECORDING_FRONTMATTER_TYPE) {
        return None;
    }
    let audio_rel = meta.recording_audio_path.as_ref()?.trim();
    if audio_rel.is_empty() {
        return None;
    }
    let audio_rel_path = sanitize_relative(audio_rel).ok()?;
    let audio_path = root.join(&audio_rel_path);
    if !is_recording_audio_path_allowed(root, &audio_path) {
        return None;
    }
    let status = meta
        .transcription_status
        .as_deref()
        .unwrap_or(RECORDING_STATUS_PENDING)
        .to_string();
    Some(RecordingNoteInfo {
        note_rel: note_rel.to_string(),
        note_path: note_path.to_path_buf(),
        audio_rel: audio_rel_path.to_string_lossy().replace('\\', "/"),
        audio_path,
        status,
        error: meta.transcription_error.clone(),
        transcription_id: meta.transcription_id.clone(),
        created_ms: meta.created_ms,
        updated_ms: meta.transcription_updated_ms.or(meta.updated_ms),
    })
}

/// Scan all markdown notes and extract recording metadata.
pub fn collect_recording_notes(root: &Path) -> Result<Vec<RecordingNoteInfo>, String> {
    let mut note_files = Vec::new();
    collect_markdown_note_files(root, root, &mut note_files)?;
    let mut recordings = Vec::new();
    for note_path in note_files {
        let raw = match fs::read_to_string(&note_path) {
            Ok(value) => value,
            Err(_) => continue,
        };
        let (meta, _) = parse_note_front_matter(&raw);
        let note_rel = strip_root(root, &note_path);
        if let Some(info) = recording_info_from_note_meta(root, &note_path, &note_rel, &meta) {
            recordings.push(info);
        }
    }
    Ok(recordings)
}

/// Update a recording note's transcription status and body on disk.
pub fn update_recording_note_status(
    note_path: &Path,
    status: &str,
    error: Option<String>,
    transcript_id: Option<String>,
    transcript_text: Option<&str>,
) -> Result<(), String> {
    // A completed job states its id (or none); other updates keep it.
    let id = (status == RECORDING_STATUS_COMPLETED || transcript_id.is_some()).then_some(transcript_id);
    write_recording_status(note_path, status, error, id, transcript_text)
}

/// `transcript_id`: `None` keeps the note's id, `Some(None)` forgets it.
fn write_recording_status(
    note_path: &Path,
    status: &str,
    error: Option<String>,
    transcript_id: Option<Option<String>>,
    transcript_text: Option<&str>,
) -> Result<(), String> {
    crate::application::workspace::with_workspace_write(
        note_path.parent().ok_or("Missing note folder.")?,
        || {
            update_recording_note_status_unlocked(
                note_path,
                status,
                error,
                transcript_id,
                transcript_text,
            )
        },
    )
}

fn update_recording_note_status_unlocked(
    note_path: &Path,
    status: &str,
    error: Option<String>,
    transcript_id: Option<Option<String>>,
    transcript_text: Option<&str>,
) -> Result<(), String> {
    let raw = fs::read_to_string(note_path).map_err(|issue| issue.to_string())?;
    let (mut meta, body) = parse_note_front_matter(&raw);
    if meta.id.is_none() {
        meta.id = Some(generate_note_id());
    }
    let now = now_ms();
    if meta.created_ms.is_none() {
        meta.created_ms = now;
    }
    meta.updated_ms = now.or(meta.updated_ms);
    meta.note_type = Some(RECORDING_FRONTMATTER_TYPE.to_string());
    meta.transcription_status = Some(status.to_string());
    meta.transcription_error = error.clone();
    meta.transcription_updated_ms = now.or(meta.transcription_updated_ms);
    if let Some(transcript_id) = transcript_id {
        meta.transcription_id = transcript_id;
    }
    // Queued/processing/error updates must preserve an existing transcript or
    // user edits. A successful job explicitly supplies replacement text.
    let next_body = transcript_text
        .map(|text| recording_note_body(status, Some(text)))
        .unwrap_or(body);
    write_note_with_front_matter(note_path, &meta, &next_body)
}

// ── Worker ─────────────────────────────────────────────────────────────────────

fn process_transcription_job(job: QueuedTranscriptionJob) {
    clear_transcription_progress();
    if let Err(error) = write_recording_status(
        &job.note_path,
        RECORDING_STATUS_PROCESSING,
        None,
        cloud_id_while_queued(&job.resume_id),
        None,
    ) {
        eprintln!(
            "[recordings] failed to mark processing for {}: {}",
            job.note_rel, error
        );
    }

    let result = match &job.method {
        TranscriptionMethod::LocalWhisper { model, app } => {
            // Provision the managed Python env on first use; subsequent jobs are
            // instant. Any setup failure surfaces as the note's transcription error.
            match crate::ensure_whisper_env(app) {
                Ok(python) => transcribe_audio_local_whisper(
                    &job.audio_path,
                    model,
                    &python,
                    |processed, total| set_transcription_progress(processed, total),
                )
                .map(|(text, json)| CompletedTranscription {
                    text,
                    id: None,
                    json: Some(("whisper", json)),
                }),
                Err(error) => Err(format!("Failed to set up local transcription: {error}")),
            }
        }
        TranscriptionMethod::AssemblyAi { api_key, resumable } => {
            let outcome = assembly::AssemblySession::new()
                .map_err(CloudStop::Failed)
                .and_then(|session| run_assembly_job(&session, &job, api_key, *resumable));
            match outcome {
                Ok(result) => Ok(CompletedTranscription {
                    text: result.text,
                    id: Some(result.id),
                    json: Some(("assemblyai", result.json)),
                }),
                Err(CloudStop::Later) => {
                    clear_transcription_progress();
                    return;
                }
                Err(CloudStop::Failed(error)) => Err(error),
            }
        }
        TranscriptionMethod::Provider { provider } => provider
            .transcribe(&job.audio_path)
            .map(|text| CompletedTranscription {
                text,
                id: None,
                json: None,
            })
            .map_err(|error| format!("{} transcription failed: {}", provider.id(), error)),
    };

    match result.and_then(|result| complete_transcription(&job, result)) {
        Ok(()) => {}
        Err(error) => {
            if let Err(issue) = update_recording_note_status(
                &job.note_path,
                RECORDING_STATUS_FAILED,
                Some(error.clone()),
                None,
                None,
            ) {
                eprintln!(
                    "[recordings] failed to mark transcription error for {}: {}",
                    job.note_rel, issue
                );
            }
            eprintln!(
                "[recordings] transcription failed for {}: {}",
                job.note_rel, error
            );
        }
    }
    clear_transcription_progress();
}

struct CompletedTranscription {
    text: String,
    id: Option<String>,
    json: Option<(&'static str, String)>,
}

// ── Cloud jobs that outlive the app ────────────────────────────────────────────
//
// While a recording is in flight (`queued`/`processing`), a `transcription_id`
// means exactly one thing: a phone submitted it to AssemblyAI and has not
// fetched the result yet. Every other job forgets an old id when it is queued.

/// How long other devices leave a phone's submitted job alone before they
/// treat it as abandoned and transcribe the recording themselves.
pub const CLOUD_RESULT_GRACE_MS: i64 = 30 * 60 * 1000;

/// How a cloud job ended without a transcript.
enum CloudStop {
    /// Left to resume on a later queue call; the note already says so.
    Later,
    Failed(String),
}

fn is_in_flight(status: &str) -> bool {
    status == crate::RECORDING_STATUS_QUEUED || status == RECORDING_STATUS_PROCESSING
}

/// The submitted AssemblyAI transcript this recording still waits for.
fn awaited_cloud_result(recording: &RecordingNoteInfo) -> Option<String> {
    recording
        .transcription_id
        .clone()
        .filter(|_| is_in_flight(&recording.status))
}

/// The transcript a new job for `recording` resumes: only AssemblyAI can.
fn resume_id_for(recording: &RecordingNoteInfo, method: &TranscriptionMethod) -> Option<String> {
    matches!(method, TranscriptionMethod::AssemblyAi { .. })
        .then(|| awaited_cloud_result(recording))
        .flatten()
}

/// Keep the id of a job being resumed; forget any other.
fn cloud_id_while_queued(resume_id: &Option<String>) -> Option<Option<String>> {
    if resume_id.is_some() {
        None
    } else {
        Some(None)
    }
}

/// A phone is still waiting for this recording's cloud result: other
/// devices (and non-phone queues) leave it alone until the grace ends.
fn left_to_its_phone(recording: &RecordingNoteInfo, method: &TranscriptionMethod, now: i64) -> bool {
    !matches!(
        method,
        TranscriptionMethod::AssemblyAi {
            resumable: true,
            ..
        }
    ) && awaited_cloud_result(recording).is_some()
        && recording
            .updated_ms
            .is_some_and(|at| now.saturating_sub(at) < CLOUD_RESULT_GRACE_MS)
}

/// Upload and submit (or resume a submitted transcript), then wait for it.
fn run_assembly_job(
    session: &assembly::AssemblySession,
    job: &QueuedTranscriptionJob,
    api_key: &str,
    resumable: bool,
) -> Result<assembly::AssemblyTranscript, CloudStop> {
    if let Some(id) = &job.resume_id {
        match session.wait_for(id, api_key) {
            Err(assembly::AssemblyError::UnknownTranscript(error)) => {
                eprintln!(
                    "[recordings] cannot poll {} ({error}); uploading again",
                    job.note_rel
                );
                write_recording_status(
                    &job.note_path,
                    RECORDING_STATUS_PROCESSING,
                    None,
                    Some(None),
                    None,
                )
                .map_err(CloudStop::Failed)?;
            }
            result => return finish_cloud_step(job, true, resumable, result),
        }
    }
    let audio_bytes = fs::read(&job.audio_path).map_err(|error| CloudStop::Failed(error.to_string()))?;
    let id = match session.submit(audio_bytes, api_key) {
        Ok(id) => id,
        Err(error) => return finish_cloud_step(job, false, resumable, Err(error)),
    };
    if resumable {
        // From now on an interrupted wait polls instead of uploading again.
        if let Err(error) = write_recording_status(
            &job.note_path,
            RECORDING_STATUS_PROCESSING,
            None,
            Some(Some(id.clone())),
            None,
        ) {
            eprintln!(
                "[recordings] failed to keep the transcript id for {}: {}",
                job.note_rel, error
            );
        }
    }
    finish_cloud_step(job, true, resumable, session.wait_for(&id, api_key))
}

/// Network trouble on a phone leaves the recording to resume: a submitted
/// job keeps `processing` and its id (only the result is missing), anything
/// earlier waits as `pending`. The error is kept for the status line.
fn finish_cloud_step(
    job: &QueuedTranscriptionJob,
    submitted: bool,
    resumable: bool,
    result: Result<assembly::AssemblyTranscript, assembly::AssemblyError>,
) -> Result<assembly::AssemblyTranscript, CloudStop> {
    match result {
        Ok(transcript) => Ok(transcript),
        Err(assembly::AssemblyError::Transient(error)) if resumable => {
            let status = if submitted {
                RECORDING_STATUS_PROCESSING
            } else {
                RECORDING_STATUS_PENDING
            };
            write_recording_status(&job.note_path, status, Some(error.clone()), None, None)
                .map_err(CloudStop::Failed)?;
            eprintln!(
                "[recordings] {} will resume later: {}",
                job.note_rel, error
            );
            Err(CloudStop::Later)
        }
        Err(error) => Err(CloudStop::Failed(error.into_message())),
    }
}

fn complete_transcription(
    job: &QueuedTranscriptionJob,
    result: CompletedTranscription,
) -> Result<(), String> {
    let mut text = result.text;
    if let Some((provider, json)) = result.json {
        save_transcription_json(&job.audio_path, provider, &json)?;
        if provider == "whisper" {
            text = reformat_transcript_with_word_gaps(&json).unwrap_or(text);
        }
    }
    update_recording_note_status(
        &job.note_path,
        RECORDING_STATUS_COMPLETED,
        None,
        result.id,
        job.replace_note_body.then_some(text.as_str()),
    )
}

/// Start a background worker thread if jobs are queued and none is running.
pub fn spawn_transcription_worker_if_needed() {
    let should_spawn = {
        let queue = transcription_queue_state();
        let mut state = queue.lock().expect("transcription queue poisoned");
        if state.running || state.pending.is_empty() {
            false
        } else {
            state.running = true;
            true
        }
    };
    if !should_spawn {
        return;
    }
    thread::spawn(move || loop {
        let maybe_job = {
            let queue = transcription_queue_state();
            let mut state = queue.lock().expect("transcription queue poisoned");
            match state.pending.pop_front() {
                Some(job) => {
                    state.current_recording = Some(job.note_rel.clone());
                    Some(job)
                }
                None => {
                    state.running = false;
                    state.current_recording = None;
                    None
                }
            }
        };
        let Some(job) = maybe_job else {
            break;
        };
        process_transcription_job(job.clone());
        let queue = transcription_queue_state();
        let mut state = queue.lock().expect("transcription queue poisoned");
        state.known_recordings.remove(&job.note_rel);
        if state.current_recording.as_deref() == Some(job.note_rel.as_str()) {
            state.current_recording = None;
        }
    });
}

// ── Queue helpers ──────────────────────────────────────────────────────────────

/// Queue all pending recordings for local whisper transcription (desktop only).
pub fn queue_recordings_for_local_transcription(
    app: &AppEnv,
    root: &Path,
    model: &str,
) -> Result<RecordingTranscriptionQueueResult, String> {
    queue_recordings_with_method(
        root,
        &TranscriptionMethod::LocalWhisper {
            model: model.to_string(),
            app: app.clone(),
        },
    )
}

/// Queue all pending recordings for a shell-supplied [`TranscriptionProvider`]
/// (e.g. a native on-device recognizer registered through the mobile FFI).
pub fn queue_recordings_for_provider_transcription(
    root: &Path,
    provider: Arc<dyn TranscriptionProvider>,
) -> Result<RecordingTranscriptionQueueResult, String> {
    queue_recordings_with_method(root, &TranscriptionMethod::Provider { provider })
}

/// Scan the recording notes under `root` and enqueue every transcribable one
/// with a clone of `method`; the shared sequential worker picks them up.
fn queue_recordings_with_method(
    root: &Path,
    method: &TranscriptionMethod,
) -> Result<RecordingTranscriptionQueueResult, String> {
    let recordings = collect_recording_notes(root)?;
    let active_recordings = active_transcription_note_paths();
    let now = now_ms().unwrap_or(0);
    let mut scanned = 0usize;
    let mut skipped = 0usize;
    let mut candidates = Vec::new();

    for recording in recordings {
        scanned += 1;
        // Notes and audio can arrive in separate sync phases. A scan must not
        // persist a failure (or erase a completed transcript) while audio is
        // still transferring. The read-only list reports unavailable files.
        if !recording.audio_path.is_file() {
            skipped += 1;
            continue;
        }

        let is_active = active_recordings.contains(&recording.note_rel);
        if !should_auto_queue_recording(&recording.status, is_active, recording.error.as_deref())
            || left_to_its_phone(&recording, method, now)
        {
            skipped += 1;
            continue;
        }

        let resume_id = resume_id_for(&recording, method);
        write_recording_status(
            &recording.note_path,
            crate::RECORDING_STATUS_QUEUED,
            None,
            cloud_id_while_queued(&resume_id),
            None,
        )?;
        candidates.push(QueuedTranscriptionJob {
            note_rel: recording.note_rel,
            note_path: recording.note_path,
            audio_path: recording.audio_path,
            method: method.clone(),
            replace_note_body: true,
            resume_id,
        });
    }

    let queued_paths = {
        let queue = transcription_queue_state();
        let mut state = queue.lock().expect("transcription queue poisoned");
        let mut added = Vec::new();
        for job in candidates {
            if state.known_recordings.contains(&job.note_rel) {
                continue;
            }
            state.known_recordings.insert(job.note_rel.clone());
            added.push(job.note_rel.clone());
            state.pending.push_back(job);
        }
        added
    };

    spawn_transcription_worker_if_needed();
    let in_flight = recording_queue_snapshot().in_flight;

    Ok(RecordingTranscriptionQueueResult {
        scanned,
        queued: queued_paths.len(),
        skipped,
        in_flight,
        queued_paths,
    })
}

/// Decide whether a recording discovered by a bulk/automatic scan should be
/// queued. Legacy missing-audio failures recover once the file arrives. Other
/// failed recordings remain terminal until the user explicitly asks
/// for a retry through `retrigger_single_transcription`; otherwise the desktop
/// auto-queue timer would retry a permanently malformed audio file forever.
fn should_auto_queue_recording(status: &str, is_active: bool, error: Option<&str>) -> bool {
    if is_active || status == RECORDING_STATUS_COMPLETED {
        return false;
    }
    if status == RECORDING_STATUS_FAILED {
        return error == Some(MISSING_AUDIO_ERROR);
    }
    true
}

/// Reset a single recording's status and re-queue it with `method`.
pub fn retrigger_single_transcription(
    root: &Path,
    note_rel: &str,
    method: TranscriptionMethod,
) -> Result<(), String> {
    retrigger_with_options(root, note_rel, method, true).map(|_| ())
}

/// Returns the queued note path, or `None` when it was already queued.
fn retrigger_with_options(
    root: &Path,
    note_rel: &str,
    method: TranscriptionMethod,
    replace_note_body: bool,
) -> Result<Option<String>, String> {
    let note_rel = sanitize_relative(note_rel)?
        .to_string_lossy()
        .replace('\\', "/");
    let note_path = root.join(&note_rel);
    if !note_path.exists() {
        return Err(format!("Note not found: {}", note_rel));
    }
    let raw = fs::read_to_string(&note_path).map_err(|e| e.to_string())?;
    let (meta, _) = parse_note_front_matter(&raw);
    let info = recording_info_from_note_meta(root, &note_path, &note_rel, &meta)
        .ok_or_else(|| format!("Not a recording note: {}", note_rel))?;

    if !info.audio_path.is_file() {
        return Err(MISSING_AUDIO_ERROR.to_string());
    }

    // Reserve under the same lock as enqueueing so repeated retries cannot
    // duplicate a pending/running job or clear its processing status.
    // Add to queue
    {
        let queue = transcription_queue_state();
        let mut state = queue.lock().expect("transcription queue poisoned");
        if state.known_recordings.contains(&note_rel) {
            return Ok(None);
        }
        let resume_id = resume_id_for(&info, &method);
        write_recording_status(
            &note_path,
            crate::RECORDING_STATUS_QUEUED,
            None,
            cloud_id_while_queued(&resume_id),
            None,
        )?;
        state.known_recordings.insert(note_rel.to_string());
        state.pending.push_back(QueuedTranscriptionJob {
            note_rel: note_rel.to_string(),
            note_path,
            audio_path: info.audio_path,
            method,
            replace_note_body,
            resume_id,
        });
    }

    spawn_transcription_worker_if_needed();
    Ok(Some(note_rel))
}

#[cfg(test)]
mod tests {
    use super::{should_auto_queue_recording, validate_audio_payload};
    use crate::{
        RECORDING_STATUS_COMPLETED, RECORDING_STATUS_FAILED, RECORDING_STATUS_PENDING,
        RECORDING_STATUS_PROCESSING, RECORDING_STATUS_QUEUED,
    };

    #[test]
    fn manual_retry_defaults_to_replacing_text_and_can_preserve_it() {
        let old: super::RetriggerTranscriptionArgs =
            serde_json::from_str(r#"{"note_path":"note.md"}"#).unwrap();
        assert!(old.replace_note_body);
        let keep: super::RetriggerTranscriptionArgs = serde_json::from_str(
            r#"{"note_path":"note.md","provider":"assemblyai","replace_note_body":false}"#,
        )
        .unwrap();
        assert!(!keep.replace_note_body);
    }

    #[test]
    fn provider_results_coexist_and_optional_replacement_preserves_edits() {
        use super::*;
        let root = std::env::temp_dir().join(format!("type-provider-results-{}", Uuid::now_v7()));
        fs::create_dir_all(&root).unwrap();
        crate::ensure_security_unlocked_for_app(&AppEnv::new(root.join("app"))).unwrap();
        let note_path = root.join("recording.md");
        let audio_path = root.join("recording.wav");
        fs::write(&audio_path, b"synthetic audio").unwrap();
        fs::write(&note_path, "---\nid: fixture\ntype: audio_recording\ncustom: retained\nrecording_audio_path: recording.wav\ntranscription_status: completed\ntranscription_id: legacy-assembly\n---\n\nOriginal local transcript.\n").unwrap();
        let mut job = QueuedTranscriptionJob {
            note_rel: "recording.md".into(),
            note_path: note_path.clone(),
            audio_path: audio_path.clone(),
            method: TranscriptionMethod::AssemblyAi {
                api_key: "synthetic".into(),
                resumable: false,
            },
            replace_note_body: true,
            resume_id: None,
        };
        let whisper = r#"{"text":"Local transcript.","segments":[]}"#;
        complete_transcription(
            &job,
            CompletedTranscription {
                text: "Local transcript.".into(),
                id: None,
                json: Some(("whisper", whisper.into())),
            },
        )
        .unwrap();
        let paths = transcript_json_paths(&audio_path);
        assert_eq!(fs::read_to_string(&paths.whisper).unwrap(), whisper);
        assert_eq!(fs::read_to_string(&paths.legacy_whisper).unwrap(), whisper);
        let body = parse_note_front_matter(&fs::read_to_string(&note_path).unwrap()).1;
        assert!(
            parse_note_front_matter(&fs::read_to_string(&note_path).unwrap())
                .0
                .transcription_id
                .is_none()
        );
        for status in [
            RECORDING_STATUS_QUEUED,
            RECORDING_STATUS_PROCESSING,
            RECORDING_STATUS_FAILED,
        ] {
            update_recording_note_status(
                &note_path,
                status,
                Some("synthetic failure".into()),
                None,
                None,
            )
            .unwrap();
            assert_eq!(
                parse_note_front_matter(&fs::read_to_string(&note_path).unwrap()).1,
                body
            );
        }
        // Edits made while waiting remain intact when replacement is disabled.
        let (meta, _) = parse_note_front_matter(&fs::read_to_string(&note_path).unwrap());
        write_note_with_front_matter(&note_path, &meta, "Edited 🦀 transcript.\n").unwrap();
        job.replace_note_body = false;
        let assembly = r#"{"id":"assembly-fixture","text":"Cloud transcript.","words":[{"text":"Cloud","start":0,"end":500,"confidence":0.99}]}"#;
        complete_transcription(
            &job,
            CompletedTranscription {
                text: "Cloud transcript.".into(),
                id: Some("assembly-fixture".into()),
                json: Some(("assemblyai", assembly.into())),
            },
        )
        .unwrap();
        let raw = fs::read_to_string(&note_path).unwrap();
        let (meta, body) = parse_note_front_matter(&raw);
        assert_eq!(body, "Edited 🦀 transcript.\n");
        assert_eq!(
            meta.transcription_status.as_deref(),
            Some(RECORDING_STATUS_COMPLETED)
        );
        assert!(raw.contains("custom: retained"));
        assert_eq!(fs::read_to_string(&paths.assemblyai).unwrap(), assembly);
        assert_eq!(fs::read_to_string(&paths.whisper).unwrap(), whisper);
        assert_eq!(fs::read_to_string(&paths.legacy_whisper).unwrap(), whisper);
        job.replace_note_body = true;
        complete_transcription(
            &job,
            CompletedTranscription {
                text: "New cloud text.".into(),
                id: Some("assembly-new".into()),
                json: Some((
                    "assemblyai",
                    r#"{"id":"assembly-new","text":"New cloud text."}"#.into(),
                )),
            },
        )
        .unwrap();
        assert_eq!(
            parse_note_front_matter(&fs::read_to_string(&note_path).unwrap())
                .1
                .trim(),
            "New cloud text."
        );
        assert_eq!(fs::read_to_string(&paths.whisper).unwrap(), whisper);
        // Artifact write failures must fail the job without replacing the note.
        fs::remove_file(&paths.assemblyai).unwrap();
        fs::create_dir(&paths.assemblyai).unwrap();
        let before = fs::read(&note_path).unwrap();
        assert!(complete_transcription(
            &job,
            CompletedTranscription {
                text: "Should not be written.".into(),
                id: None,
                json: Some(("assemblyai", assembly.into()))
            }
        )
        .is_err());
        assert_eq!(fs::read(&note_path).unwrap(), before);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn automatic_scan_leaves_completed_and_failed_recordings_terminal() {
        assert!(!should_auto_queue_recording(
            RECORDING_STATUS_COMPLETED,
            false,
            None
        ));
        assert!(!should_auto_queue_recording(
            RECORDING_STATUS_FAILED,
            false,
            None
        ));
        assert!(should_auto_queue_recording(
            RECORDING_STATUS_PENDING,
            false,
            None
        ));
    }

    #[test]
    fn automatic_scan_only_recovers_stale_in_flight_statuses() {
        assert!(!should_auto_queue_recording(
            RECORDING_STATUS_QUEUED,
            true,
            None
        ));
        assert!(!should_auto_queue_recording(
            RECORDING_STATUS_PROCESSING,
            true,
            None
        ));
        assert!(should_auto_queue_recording(
            RECORDING_STATUS_QUEUED,
            false,
            None
        ));
        assert!(should_auto_queue_recording(
            RECORDING_STATUS_PROCESSING,
            false,
            None
        ));
    }

    #[test]
    fn automatic_scan_recovers_only_missing_audio_failures() {
        assert!(should_auto_queue_recording(
            RECORDING_STATUS_FAILED,
            false,
            Some(super::MISSING_AUDIO_ERROR)
        ));
        assert!(!should_auto_queue_recording(
            RECORDING_STATUS_FAILED,
            false,
            Some("Invalid audio")
        ));
        assert!(!should_auto_queue_recording(
            RECORDING_STATUS_FAILED,
            true,
            Some(super::MISSING_AUDIO_ERROR)
        ));
        assert!(!should_auto_queue_recording(
            RECORDING_STATUS_COMPLETED,
            false,
            Some(super::MISSING_AUDIO_ERROR)
        ));
        assert!(!should_auto_queue_recording(
            RECORDING_STATUS_PENDING,
            true,
            None
        ));
    }

    #[test]
    fn scan_before_audio_arrives_preserves_notes_and_recovers_after_transfer() {
        use super::*;
        let root = std::env::temp_dir().join(format!("type-recording-sync-{}", Uuid::now_v7()));
        fs::create_dir_all(root.join("_system/stream")).unwrap();
        fs::create_dir_all(root.join("_system/_recordings")).unwrap();
        // No worker should start until the audio has arrived.
        let method = TranscriptionMethod::AssemblyAi {
            api_key: String::new(),
            resumable: false,
        };
        for status in [
            RECORDING_STATUS_PENDING,
            RECORDING_STATUS_COMPLETED,
            RECORDING_STATUS_FAILED,
        ] {
            let path = root.join("_system/stream").join(format!("{status}.md"));
            // Use plaintext fixtures so this test does not depend on the global
            // security runtime other tests may configure.
            fs::write(&path, format!(
                "---\ntype: audio_recording\nrecording_audio_path: _system/_recordings/synced.m4a\ntranscription_status: {status}\n{}---\nKeep this transcript.\n",
                if status == RECORDING_STATUS_FAILED {
                    "transcription_error: Audio file is missing.\n"
                } else { "" }
            )).unwrap();
        }
        let before = collect_recording_notes(&root).unwrap();
        assert_eq!(before.len(), 3);
        let originals: Vec<_> = before
            .iter()
            .map(|item| fs::read(&item.note_path).unwrap())
            .collect();
        let result = queue_recordings_with_method(&root, &method).unwrap();
        assert_eq!(result.queued, 0);
        assert_eq!(result.skipped, 3);
        for (item, original) in before.iter().zip(originals) {
            assert_eq!(fs::read(&item.note_path).unwrap(), original);
        }
        fs::write(root.join("_system/_recordings/synced.m4a"), b"synced audio").unwrap();
        let after = collect_recording_notes(&root).unwrap();
        let eligible: Vec<_> = after
            .iter()
            .filter(|item| {
                item.audio_path.is_file()
                    && should_auto_queue_recording(&item.status, false, item.error.as_deref())
            })
            .collect();
        assert_eq!(
            eligible.len(),
            2,
            "pending and legacy missing-audio failure recover"
        );
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn m4a_payload_must_contain_a_complete_top_level_moov_atom() {
        let valid = [
            0, 0, 0, 12, b'f', b't', b'y', b'p', b'M', b'4', b'A', b' ', 0, 0, 0, 8, b'm', b'o',
            b'o', b'v',
        ];
        let interrupted = [
            0, 0, 0, 12, b'f', b't', b'y', b'p', b'M', b'4', b'A', b' ', 0, 0, 0, 0, 0, 0, 0, 0,
        ];

        assert!(validate_audio_payload(&valid, "m4a").is_ok());
        assert!(validate_audio_payload(&interrupted, "m4a").is_err());
        assert!(validate_audio_payload(&interrupted, "webm").is_ok());
    }

    #[test]
    fn quick_capture_reuses_a_partial_import_and_preserves_a_saved_note_on_retry() {
        use super::*;
        let directory = tempfile::tempdir().unwrap();
        let root = directory.path();
        let app = AppEnv::new(root.join("app"));
        crate::ensure_security_unlocked_for_app(&app).unwrap();
        let adapter = RecordingsAdapter::new(app);
        let source = root.join("quick.m4a");
        fs::write(&source, b"\0\0\0\x0cftypM4A \0\0\0\x08moov").unwrap();
        let capture = Uuid::now_v7().to_string();
        let storage = recording_storage_root(root);
        fs::create_dir_all(&storage).unwrap();
        let audio_path = storage.join(format!("audio-{capture}.m4a"));
        fs::copy(&source, &audio_path).unwrap();

        let saved = adapter
            .save_quick_capture(root, &source, &capture, 42)
            .unwrap();
        assert_eq!(root.join(&saved.audio_path), audio_path);
        let note = root.join(&saved.note_path);
        let original = fs::read_to_string(&note).unwrap();
        let edited = format!("{original}An edit after capture.\n");
        fs::write(&note, &edited).unwrap();
        let retry = adapter
            .save_quick_capture(root, &source, &capture, 42)
            .unwrap();
        assert_eq!(retry.note_path, saved.note_path);
        assert_eq!(retry.audio_path, saved.audio_path);
        assert_eq!(fs::read_to_string(note).unwrap(), edited);
        assert_eq!(fs::read_dir(storage).unwrap().count(), 1);
        assert_eq!(fs::read_dir(root.join(STREAM_FOLDER)).unwrap().count(), 1);
    }

    // ── Phone cloud jobs (synthetic notes, loopback mock server only) ─────────

    use super::assembly::{
        mock::{serve, step},
        AssemblySession,
    };

    const KEY: &str = "synthetic-test-key";

    /// A temporary root with one recording note (and its audio).
    fn phone_fixture(tag: &str, front: &str) -> (std::path::PathBuf, std::path::PathBuf) {
        use super::*;
        let root = std::env::temp_dir().join(format!("type-phone-{tag}-{}", Uuid::now_v7()));
        fs::create_dir_all(root.join("_system/stream")).unwrap();
        fs::create_dir_all(root.join("_system/_recordings")).unwrap();
        crate::ensure_security_unlocked_for_app(&AppEnv::new(root.join("app"))).unwrap();
        fs::write(root.join("_system/_recordings/take.m4a"), b"synthetic audio").unwrap();
        let note = root.join("_system/stream/take.md");
        fs::write(&note, format!(
            "---\nid: fixture\ntype: audio_recording\ncustom: retained\nrecording_audio_path: _system/_recordings/take.m4a\n{front}---\n"
        )).unwrap();
        (root, note)
    }

    fn info(root: &std::path::Path) -> super::RecordingNoteInfo {
        super::collect_recording_notes(root).unwrap().remove(0)
    }

    fn phone_job(
        recording: &super::RecordingNoteInfo,
        method: &super::TranscriptionMethod,
    ) -> super::QueuedTranscriptionJob {
        super::QueuedTranscriptionJob {
            note_rel: recording.note_rel.clone(),
            note_path: recording.note_path.clone(),
            audio_path: recording.audio_path.clone(),
            method: method.clone(),
            replace_note_body: true,
            resume_id: super::resume_id_for(recording, method),
        }
    }

    fn phone() -> super::TranscriptionMethod {
        super::TranscriptionMethod::AssemblyAi {
            api_key: KEY.into(),
            resumable: true,
        }
    }

    #[test]
    fn phone_job_keeps_its_transcript_id_and_resumes_by_polling() {
        use super::*;
        let (root, note) = phone_fixture("resume", "transcription_status: pending\n");
        // Submitted, then the poll fails as it does after a suspension.
        let (base, server) = serve(vec![
            step("POST /upload ", 200, r#"{"upload_url":"https://fixture.invalid/a"}"#),
            step("POST /transcript ", 200, r#"{"id":"phone-id","status":"queued"}"#),
            step("GET /transcript/phone-id ", 503, "unavailable"),
        ]);
        let job = phone_job(&info(&root), &phone());
        assert!(job.resume_id.is_none());
        let stop = run_assembly_job(&AssemblySession::mock(&base, 3), &job, KEY, true);
        assert!(matches!(stop, Err(CloudStop::Later)));
        server.join().unwrap();
        let waiting = info(&root);
        assert_eq!(waiting.status, RECORDING_STATUS_PROCESSING);
        assert_eq!(waiting.transcription_id.as_deref(), Some("phone-id"));
        assert!(waiting.error.is_some());
        assert!(fs::read_to_string(&note).unwrap().contains("custom: retained"));

        // A scan after relaunch resumes it (not active in this process).
        assert!(should_auto_queue_recording(&waiting.status, false, None));
        let resumed = phone_job(&waiting, &phone());
        assert_eq!(resumed.resume_id.as_deref(), Some("phone-id"));
        let (base, server) = serve(vec![step(
            "GET /transcript/phone-id ",
            200,
            r#"{"id":"phone-id","status":"completed","text":"Привет, phone!"}"#,
        )]);
        let result = run_assembly_job(&AssemblySession::mock(&base, 3), &resumed, KEY, true)
            .ok()
            .unwrap();
        assert_eq!(server.join().unwrap().len(), 1, "no second upload");
        complete_transcription(
            &resumed,
            CompletedTranscription {
                text: result.text,
                id: Some(result.id),
                json: Some(("assemblyai", result.json)),
            },
        )
        .unwrap();
        let raw = fs::read_to_string(&note).unwrap();
        let (meta, body) = parse_note_front_matter(&raw);
        assert_eq!(body.trim(), "Привет, phone!");
        assert_eq!(meta.transcription_status.as_deref(), Some(RECORDING_STATUS_COMPLETED));
        assert_eq!(meta.transcription_id.as_deref(), Some("phone-id"));
        assert!(meta.transcription_error.is_none());
        assert!(raw.contains("custom: retained"));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn phone_upload_trouble_waits_as_pending_and_desktop_jobs_still_fail() {
        use super::*;
        let (root, _) = phone_fixture("offline", "transcription_status: queued\n");
        let (base, server) = serve(vec![
            step("POST /upload ", 503, "unavailable"),
            step("POST /upload ", 503, "unavailable"),
            step("POST /upload ", 401, "Invalid API key"),
        ]);
        let session = AssemblySession::mock(&base, 1);
        let job = phone_job(&info(&root), &phone());
        assert!(matches!(run_assembly_job(&session, &job, KEY, true), Err(CloudStop::Later)));
        let waiting = info(&root);
        assert_eq!(waiting.status, RECORDING_STATUS_PENDING);
        assert!(waiting.error.is_some() && waiting.transcription_id.is_none());
        assert!(should_auto_queue_recording(&waiting.status, false, waiting.error.as_deref()));
        // The desktop's queue keeps failing such jobs, as before.
        assert!(matches!(run_assembly_job(&session, &job, KEY, false), Err(CloudStop::Failed(_))));
        // A refused key fails a phone job too.
        assert!(matches!(run_assembly_job(&session, &job, KEY, true), Err(CloudStop::Failed(_))));
        server.join().unwrap();
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn unknown_transcript_is_uploaded_again() {
        use super::*;
        let (root, _) = phone_fixture(
            "foreign",
            "transcription_status: processing\ntranscription_id: foreign-id\n",
        );
        let job = phone_job(&info(&root), &phone());
        assert_eq!(job.resume_id.as_deref(), Some("foreign-id"));
        let (base, server) = serve(vec![
            step("GET /transcript/foreign-id ", 404, "not found"),
            step("POST /upload ", 200, r#"{"upload_url":"https://fixture.invalid/a"}"#),
            step("POST /transcript ", 200, r#"{"id":"new-id","status":"queued"}"#),
            step("GET /transcript/new-id ", 200, r#"{"id":"new-id","status":"completed","text":"ok"}"#),
        ]);
        let result = run_assembly_job(&AssemblySession::mock(&base, 2), &job, KEY, true)
            .ok()
            .unwrap();
        server.join().unwrap();
        assert_eq!(result.id, "new-id");
        assert_eq!(info(&root).transcription_id.as_deref(), Some("new-id"));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn other_devices_leave_a_phone_job_alone_until_the_grace_ends() {
        use super::*;
        let now = 10 * CLOUD_RESULT_GRACE_MS;
        let mut recording = RecordingNoteInfo {
            note_rel: "note.md".into(),
            note_path: "note.md".into(),
            audio_rel: "a.m4a".into(),
            audio_path: "a.m4a".into(),
            status: RECORDING_STATUS_PROCESSING.into(),
            error: None,
            transcription_id: Some("phone-id".into()),
            created_ms: None,
            updated_ms: Some(now - 60_000),
        };
        let desktop_cloud = TranscriptionMethod::AssemblyAi {
            api_key: KEY.into(),
            resumable: false,
        };
        let provider = TranscriptionMethod::Provider {
            provider: Arc::new(Fixed("unused")),
        };
        assert!(left_to_its_phone(&recording, &provider, now));
        assert!(left_to_its_phone(&recording, &desktop_cloud, now));
        assert!(!left_to_its_phone(&recording, &phone(), now), "the phone resumes it");
        recording.updated_ms = Some(now - CLOUD_RESULT_GRACE_MS);
        assert!(!left_to_its_phone(&recording, &provider, now), "abandoned: recover");
        recording.updated_ms = Some(now - 60_000);
        recording.status = RECORDING_STATUS_COMPLETED.into();
        assert!(!left_to_its_phone(&recording, &provider, now));
        recording.status = RECORDING_STATUS_QUEUED.into();
        recording.transcription_id = None;
        assert!(!left_to_its_phone(&recording, &provider, now), "no id: as before");
        assert!(resume_id_for(&recording, &phone()).is_none());
    }

    struct Fixed(&'static str);
    impl super::TranscriptionProvider for Fixed {
        fn id(&self) -> String {
            "fixed".into()
        }
        fn transcribe(&self, _: &std::path::Path) -> Result<String, String> {
            Ok(self.0.into())
        }
    }

    #[test]
    fn a_stale_phone_job_is_recovered_by_another_queue_and_forgets_its_id() {
        use super::*;
        let fresh = now_ms().unwrap();
        let (root, note) = phone_fixture(
            "stale",
            &format!("transcription_status: processing\ntranscription_id: phone-id\ntranscription_updated_ms: {fresh}\n"),
        );
        let provider = TranscriptionMethod::Provider {
            provider: Arc::new(Fixed("Recovered transcript.")),
        };
        let before = fs::read(&note).unwrap();
        let skipped = queue_recordings_with_method(&root, &provider).unwrap();
        assert_eq!((skipped.queued, skipped.skipped), (0, 1));
        assert_eq!(fs::read(&note).unwrap(), before, "a waiting phone job is untouched");

        let stale = fresh - CLOUD_RESULT_GRACE_MS - 1;
        let raw = String::from_utf8(before).unwrap();
        fs::write(&note, raw.replace(&fresh.to_string(), &stale.to_string())).unwrap();
        let queued = queue_recordings_with_method(&root, &provider).unwrap();
        assert_eq!(queued.queued_paths, vec!["_system/stream/take.md".to_string()]);
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        // A read can land mid-write (the file is rewritten in place).
        let completed = || {
            collect_recording_notes(&root)
                .unwrap()
                .first()
                .is_some_and(|recording| recording.status == RECORDING_STATUS_COMPLETED)
        };
        while !completed() {
            assert!(std::time::Instant::now() < deadline, "worker did not finish");
            thread::sleep(std::time::Duration::from_millis(10));
        }
        let (meta, body) = parse_note_front_matter(&fs::read_to_string(&note).unwrap());
        assert_eq!(body.trim(), "Recovered transcript.");
        assert!(meta.transcription_id.is_none());
        fs::remove_dir_all(root).unwrap();
    }
}

// ── File allocation ────────────────────────────────────────────────────────────

/// Default body for a newly created recording note (empty).
pub fn recording_initial_body() -> String {
    String::new()
}

/// Write the note for an audio file already placed at `audio_path`, using
/// `timestamp_ms` for both the frontmatter created/updated timestamps and the
/// filename's date prefix. Shared by the live-recording `save()` path
/// (timestamp = now) and bulk audio import (timestamp = the source file's
/// real creation time), so only the timestamp source differs between them.
fn write_recording_note(
    root: &Path,
    audio_path: &Path,
    target_folder_rel: String,
    target_folder_path: &Path,
    timestamp_ms: i64,
    file_name_format: NoteFileNameFormat,
) -> Result<RecordingWriteResult, String> {
    crate::application::workspace::with_workspace_write(root, || {
        write_recording_note_unlocked(
            root,
            audio_path,
            target_folder_rel,
            target_folder_path,
            timestamp_ms,
            file_name_format,
        )
    })
}

fn write_recording_note_unlocked(
    root: &Path,
    audio_path: &Path,
    target_folder_rel: String,
    target_folder_path: &Path,
    timestamp_ms: i64,
    file_name_format: NoteFileNameFormat,
) -> Result<RecordingWriteResult, String> {
    let note_id = generate_note_id();
    let note_file_name =
        recording_note_file_name(target_folder_path, timestamp_ms, &note_id, file_name_format)?;
    let note_path = target_folder_path.join(&note_file_name);
    let mut meta = NoteFrontMatter::default();
    meta.id = Some(note_id);
    meta.created_ms = Some(timestamp_ms);
    meta.updated_ms = Some(timestamp_ms);
    meta.note_type = Some(RECORDING_FRONTMATTER_TYPE.to_string());
    meta.recording_audio_path = Some(strip_root(root, audio_path));
    meta.transcription_status = Some(RECORDING_STATUS_PENDING.to_string());
    meta.transcription_error = None;
    meta.transcription_updated_ms = Some(timestamp_ms);
    meta.transcription_id = None;

    write_note_with_front_matter(&note_path, &meta, &recording_initial_body())?;
    if !crate::is_stream_folder_path(root, target_folder_path) {
        crate::update_order_append(target_folder_path, &[note_file_name], false)?;
    }

    Ok(RecordingWriteResult {
        folder_path: target_folder_rel,
        note_path: strip_root(root, &note_path),
        audio_path: strip_root(root, audio_path),
    })
}

/// Generate a unique filename for a recording note.
pub fn recording_note_file_name(
    folder: &Path,
    timestamp_ms: i64,
    note_id: &str,
    file_name_format: NoteFileNameFormat,
) -> Result<String, String> {
    let fallback = format!("recording-{}", uuid_tail_without_timestamp_prefix(note_id));
    allocate_note_file_name(
        folder,
        timestamp_ms,
        note_id,
        "",
        &fallback,
        file_name_format,
    )
}

/// Allocate a unique audio file path inside the Recordings storage folder.
pub fn recording_audio_file_path(root: &Path, extension: &str) -> Result<PathBuf, String> {
    let storage = recording_storage_root(root);
    fs::create_dir_all(&storage).map_err(|error| error.to_string())?;
    for _ in 0..=512usize {
        let candidate = storage.join(format!(
            "{}-{}.{}",
            AUDIO_FILE_NAME_PREFIX,
            Uuid::now_v7(),
            extension
        ));
        if !candidate.exists() {
            return Ok(candidate);
        }
    }
    Err("Failed to allocate recording audio filename.".to_string())
}

/// Resolve the target folder for a new recording, falling back to the stream.
pub fn resolve_recording_target_folder(
    app: &AppEnv,
    requested: Option<&str>,
) -> Result<(String, PathBuf), String> {
    let root = notes_root(app)?;
    let candidate = requested.unwrap_or("").trim();
    if !candidate.is_empty() {
        let path = resolve_path(app, candidate)?;
        if path.exists() && path.is_dir() && !is_storage_folder_path(&root, &path) {
            return Ok((strip_root(&root, &path), path));
        }
    }
    let fallback = root.join(STREAM_FOLDER);
    Ok((STREAM_FOLDER.to_string(), fallback))
}

// ── Bulk audio import ────────────────────────────────────────────────────────
//
// Importing existing audio files (e.g. Voice Memos already exported to disk)
// mirrors the Apple Notes importer's worker-thread + pollable-snapshot
// pattern (adapters/import.rs): one note per source file, each preserving
// the source file's real creation date instead of "now". Unlike the
// live-recording save() path, the source bytes are already on disk, so this
// copies the file directly rather than round-tripping it through base64.

const MAX_AUDIO_IMPORT_ERRORS: usize = 25;

/// Arguments for a bulk audio-file import run.
#[derive(Deserialize)]
pub struct ImportAudioFilesArgs {
    /// Absolute paths chosen by the OS file picker.
    pub source_paths: Vec<String>,
    pub target_folder: Option<String>,
    #[serde(default)]
    pub file_name_format: NoteFileNameFormat,
}

/// Live, pollable progress for the current/last bulk audio import.
#[derive(Clone, Default, Serialize)]
pub struct AudioImportState {
    pub running: bool,
    pub done: bool,
    pub total: u32,
    pub processed: u32,
    pub imported: u32,
    pub failed: u32,
    /// Name of the file currently being copied.
    pub current: String,
    /// Resolved destination folder (for the UI summary).
    pub target_folder: String,
    /// Fatal error that aborted the whole run, if any.
    pub error: Option<String>,
    /// Sample of per-file failures (capped at `MAX_AUDIO_IMPORT_ERRORS`).
    pub errors: Vec<String>,
}

fn audio_import_state() -> &'static Mutex<AudioImportState> {
    static STATE: OnceLock<Mutex<AudioImportState>> = OnceLock::new();
    STATE.get_or_init(|| Mutex::new(AudioImportState::default()))
}

/// Snapshot the current progress for the polling UI.
pub fn audio_import_snapshot() -> AudioImportState {
    audio_import_state()
        .lock()
        .map(|state| state.clone())
        .unwrap_or_default()
}

/// Claim the single audio-import slot, resetting progress. Errors if one is
/// already running.
fn begin_audio_import(target_folder: String) -> Result<(), String> {
    let mut state = audio_import_state()
        .lock()
        .map_err(|_| "Audio import state is unavailable.".to_string())?;
    if state.running {
        return Err("An audio import is already running.".to_string());
    }
    *state = AudioImportState {
        running: true,
        target_folder,
        ..Default::default()
    };
    Ok(())
}

fn with_audio_import_state(update: impl FnOnce(&mut AudioImportState)) {
    if let Ok(mut state) = audio_import_state().lock() {
        update(&mut state);
    }
}

/// Run the import to completion, then mark the shared state finished.
/// Spawned on a detached worker thread — only plain paths cross the boundary,
/// the worker never touches `AppHandle` (mirrors `run_apple_notes_import`).
fn run_audio_import(root: PathBuf, target_folder_path: PathBuf, args: ImportAudioFilesArgs) {
    let result = audio_import_inner(&root, &target_folder_path, &args);
    with_audio_import_state(|state| {
        state.running = false;
        state.done = true;
        if let Err(err) = result {
            state.error = Some(err);
        }
    });
}

fn audio_import_inner(
    root: &Path,
    target_folder_path: &Path,
    args: &ImportAudioFilesArgs,
) -> Result<(), String> {
    with_audio_import_state(|state| state.total = args.source_paths.len() as u32);

    for source_rel in &args.source_paths {
        let source = PathBuf::from(source_rel);
        with_audio_import_state(|state| state.current = audio_import_title(&source));
        let outcome =
            import_one_audio_file(root, target_folder_path, &source, args.file_name_format);
        with_audio_import_state(|state| {
            state.processed += 1;
            match outcome {
                Ok(()) => state.imported += 1,
                Err(ref err) => {
                    state.failed += 1;
                    if state.errors.len() < MAX_AUDIO_IMPORT_ERRORS {
                        state
                            .errors
                            .push(format!("{}: {}", audio_import_title(&source), err));
                    }
                }
            }
        });
    }
    Ok(())
}

fn audio_import_title(path: &Path) -> String {
    path.file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("audio file")
        .to_string()
}

fn import_one_audio_file(
    root: &Path,
    target_folder_path: &Path,
    source: &Path,
    file_name_format: NoteFileNameFormat,
) -> Result<(), String> {
    let metadata = fs::metadata(source).map_err(|error| format!("Cannot read file: {error}"))?;
    if !metadata.is_file() || metadata.len() == 0 {
        return Err("File is empty or not a regular file.".to_string());
    }
    let timestamp_ms = metadata
        .created()
        .or_else(|_| metadata.modified())
        .ok()
        .and_then(crate::time_to_ms)
        .unwrap_or_else(|| now_ms().unwrap_or(0));

    // Real files already have a real extension — unlike save()'s in-browser
    // blob, which only carries a MIME type.
    let extension = source
        .extension()
        .and_then(|ext| ext.to_str())
        .map(str::to_lowercase)
        .filter(|ext| !ext.is_empty())
        .unwrap_or_else(|| "webm".to_string());
    let audio_path = recording_audio_file_path(root, &extension)?;
    fs::copy(source, &audio_path).map_err(|error| format!("Failed to copy audio file: {error}"))?;

    write_recording_note(
        root,
        &audio_path,
        strip_root(root, target_folder_path),
        target_folder_path,
        timestamp_ms,
        file_name_format,
    )?;
    Ok(())
}
