//! Framework-free core of the Type notes app.
//!
//! Everything in this crate is plain Rust, with no UI framework. Shells (the
//! GPUI desktop, the UniFFI mobile bindings) construct an [`AppEnv`] from
//! their platform APIs and hand it to the services here.
//!
//! Layers:
//!   domain/       framework-free DTOs and state
//!   ports/        contracts + application-facing gateway traits
//!   application/  use-case services (depend only on ports)
//!   adapters/     real implementations (filesystem, git2, crypto, HTTP, …),
//!                 private to the crate
//!
//! The re-export list below is this crate's interface outside `domain`,
//! `ports` and `application`. It lists only what shells, examples and tests
//! use today; see docs/architecture/12-modular-core.md. Do not widen it without
//! the maintainer's approval.

pub mod domain;
pub mod ports;
pub mod application;
mod adapters;

// Internal convenience: adapters and shared imports reachable as `crate::…`.
pub(crate) use adapters::*;
pub(crate) use base64::{engine::general_purpose::STANDARD as BASE64, Engine as _};
pub(crate) use domain::notes::*;
pub(crate) use std::{
    collections::{HashMap, HashSet},
    fs,
    path::PathBuf,
};

// ---------------------------------------------------------------------------
// Interface
// ---------------------------------------------------------------------------

pub use domain::notes::{
    CreateNoteArgs, FolderNode, NoteFileNameFormat, NoteMeta, NotePreviewEntry,
    SetNoteMarkersArgs, SetNoteTimestampArgs, SetOrderArgs,
};

// Notes, folders, attachments.
pub use adapters::{
    ensured_notes_root, normalize_image_extension, notes_root, resolve_note_attachment,
    resolve_path, save_note_attachment, valid_property_key, FilesystemNotesRepository, FrontMatterNoteDocumentCodec,
    SystemNoteClock, UuidNoteIdGenerator, ARCHIVE_FOLDER, ATTACHMENTS_STORAGE_FOLDER,
    FLAG_VALUE, STREAM_FOLDER,
};
pub use adapters::tag_registry::FilesystemTagRegistry;
pub use ports::profiles::TranscriptionMode;

// Profiles, settings, app config.
pub use adapters::{
    load_app_config, load_day_cutoffs, load_pinned_folders, remap_pinned_folders,
    save_app_config, save_day_cutoffs, save_pinned_folders, CreateProfileArgs,
    DeleteProfileArgs, NotesProfileEntryWithSettings, NotesProfilesSnapshot, ProfilesAdapter,
    SetActiveProfileArgs, SetProfileNotesRootArgs, UpdateAppConfigArgs, UpdateProfileArgs,
    UpdateProfileSettingsArgs,
};

// Security and encryption.
pub use adapters::{
    decrypt_note_body_for_read, encrypt_note_body_for_write,
    ensure_security_runtime_initialized_for_setup, ensure_security_unlocked_for_app,
    get_security_state_impl, is_encrypted_note_body, EnableSecurityArgs, RuntimeNoteBodyCrypto,
    SecurityAdapter, SecurityState, SecurityUnlockResult, SetSecurityPreferencesArgs, UnlockSecurityArgs,
};

// Git sync.
pub use adapters::{
    commit_all_changes, ensure_git_repo, git_remote_url, git_transfer_progress_snapshot,
    switch_or_prepare_branch, ConnectGitArgs, GitCommitHistoryEntry, GitSyncStatus,
    GitTransferProgress, GitCommitArgs, GitHistoryArgs, GitPushArgs, GitSyncAdapter, GitSyncArgs,
    GitSyncCycleArgs,
};

// Local (LAN) and iroh sync.
pub use adapters::{
    archive_mobile_audio_with_iroh, iroh_client_status, local_sync_auto_start_enabled,
    local_sync_server_status, prune_mobile_audio_cache, send_capture,
    set_mobile_audio_git_exclusion, shutdown_local_sync_server, start_iroh_sync_client,
    subscribe_local_sync_events, sync_diagnostics, IrohClientStatus, LocalSyncAdapter,
    LocalSyncEvent, LocalSyncServerStatus,
    LocalSyncSubscription, StartIrohClientArgs,
};

// Encrypted relay (mailbox) sync.
pub use adapters::mailbox_sync::{
    configured as mailbox_configured, enabled as mailbox_enabled, MailboxAdapter,
};

// Recordings, transcription, handwriting, import.
pub use adapters::{
    queue_recordings_for_provider_transcription, recording_queue_snapshot, transcript_json_paths,
    AppleImportArgs, AppleImportMode, CheckWhisperStatusArgs, HandwritingAdapter,
    HandwritingOcrListResult, ImportAdapter, ImportAudioFilesArgs, QueueHandwritingOcrArgs,
    QueueLocalTranscriptionsArgs, QueueRecordingsArgs, RecordingAudioPayload,
    RecordingTranscriptionQueueResult, TranscriptionMethod, ReadRecordingAudioArgs, RecordingListItem,
    RecordingWriteResult, RecordingsAdapter, RecordingsListResult, RetriggerTranscriptionArgs,
    SaveHandwritingAttachmentArgs, SaveRecordingArgs, RECORDINGS_STORAGE_FOLDER,
};

// ---------------------------------------------------------------------------
// AppEnv — the only thing a shell must provide
// ---------------------------------------------------------------------------

/// Per-app filesystem context supplied by the shell (Tauri, UniFFI, tests).
///
/// This replaces the Tauri app handle that used to thread through the
/// adapters: the core only ever needed the handle to resolve these
/// directories.
#[derive(Clone, Debug)]
pub struct AppEnv {
    /// App-data directory: profiles registry, security config, SSH keys,
    /// the managed whisper env, and the default location for notes roots.
    pub app_data_dir: PathBuf,
    /// Platform "Documents" directory, when the shell knows one (used by the
    /// profile export). `None` on platforms without a meaningful documents dir.
    pub documents_dir: Option<PathBuf>,
}

impl AppEnv {
    pub fn new(app_data_dir: impl Into<PathBuf>) -> Self {
        Self {
            app_data_dir: app_data_dir.into(),
            documents_dir: None,
        }
    }

    pub fn with_documents_dir(mut self, documents_dir: impl Into<PathBuf>) -> Self {
        self.documents_dir = Some(documents_dir.into());
        self
    }
}

/// Resolve the app-data directory, creating it if absent.
pub fn app_data_dir(app: &AppEnv) -> Result<PathBuf, String> {
    let path = app.app_data_dir.clone();
    if !path.exists() {
        fs::create_dir_all(&path).map_err(|err| err.to_string())?;
    }
    Ok(path)
}

// ---------------------------------------------------------------------------
// Shared constants — used across recordings, handwriting, and shells
// ---------------------------------------------------------------------------

pub(crate) const RECORDING_STATUS_PENDING: &str = "pending";
pub(crate) const RECORDING_STATUS_QUEUED: &str = "queued";
pub(crate) const RECORDING_STATUS_PROCESSING: &str = "processing";
pub(crate) const RECORDING_STATUS_COMPLETED: &str = "completed";
pub(crate) const RECORDING_STATUS_FAILED: &str = "failed";

// ---------------------------------------------------------------------------
// Shared utility functions
// ---------------------------------------------------------------------------

/// Current UTC time as milliseconds since UNIX epoch.
pub fn now_ms() -> Option<i64> {
    let duration = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .ok()?;
    i64::try_from(duration.as_millis()).ok()
}

/// Convert a `SystemTime` to milliseconds since UNIX epoch.
pub(crate) fn time_to_ms(time: std::time::SystemTime) -> Option<i64> {
    let duration = time.duration_since(std::time::UNIX_EPOCH).ok()?;
    i64::try_from(duration.as_millis()).ok()
}

/// Extract the parent folder portion of a relative note path.
pub fn note_parent_folder_path(note_rel: &str) -> String {
    note_rel
        .rsplit_once('/')
        .map(|(parent, _)| parent.to_string())
        .unwrap_or_default()
}

/// Decode a base64 data-URI payload, stripping any `data:...;base64,` prefix.
pub(crate) fn decode_base64_payload(payload: &str, kind: &str) -> Result<Vec<u8>, String> {
    let trimmed = payload.trim();
    if trimmed.is_empty() {
        return Err(format!("{} payload is empty.", kind));
    }
    let body = trimmed
        .split_once(',')
        .map(|(_, value)| value)
        .unwrap_or(trimmed);
    BASE64
        .decode(body)
        .map_err(|error| format!("Invalid base64 {} payload: {}", kind.to_lowercase(), error))
}

/// Decode base64-encoded audio bytes.
pub fn decode_audio_base64(payload: &str) -> Result<Vec<u8>, String> {
    decode_base64_payload(payload, "Audio")
}

/// Decode base64-encoded image bytes.
pub(crate) fn decode_image_base64(payload: &str) -> Result<Vec<u8>, String> {
    decode_base64_payload(payload, "Image")
}

/// Format an HTTP error response with status code and body.
pub(crate) fn response_error(status: reqwest::StatusCode, body: String, context: &str) -> String {
    let compact = body.replace('\n', " ");
    if compact.trim().is_empty() {
        format!("{} failed (HTTP {}).", context, status)
    } else {
        format!("{} failed (HTTP {}): {}", context, status, compact)
    }
}
