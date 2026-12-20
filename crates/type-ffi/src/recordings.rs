//! Recording save + transcription queue, mirroring the desktop
//! `commands/recordings.rs` surface. Native capture and local Whisper stay in
//! their shells — a React Native host records via its own audio module and
//! calls `save_audio_recording`, then either queues AssemblyAI, queues its own
//! [`TranscriptionProvider`], or leaves recordings `pending` for a desktop to
//! transcribe after git sync (`transcription_mode: "desktop"`).

use std::sync::Arc;

use type_core::{
    application::recordings::RecordingsUseCases, queue_recordings_for_provider_transcription,
    ReadRecordingAudioArgs, RecordingsAdapter, SaveRecordingArgs,
};

use crate::{from_json, run_blocking, to_json, unlocked_env, CoreError};

fn recordings_use_cases() -> Result<RecordingsUseCases<RecordingsAdapter>, String> {
    Ok(RecordingsUseCases::new(RecordingsAdapter::new(
        unlocked_env()?,
    )))
}

#[uniffi::export(async_runtime = "tokio")]
pub async fn save_audio_recording_from_file(
    source_path: String,
    args_json: String,
) -> Result<String, CoreError> {
    run_blocking(move || {
        let source = crate::media_source(&source_path)?;
        let mut value: serde_json::Value = from_json(&args_json)?;
        let quick = value
            .as_object_mut()
            .and_then(|options| options.remove("quick_capture"));
        if let Some(quick) = quick {
            #[derive(serde::Deserialize)]
            struct QuickCapture {
                id: String,
                created_ms: i64,
                expected_root: String,
            }
            let capture: QuickCapture = serde_json::from_value(quick).map_err(|e| e.to_string())?;
            let env = unlocked_env()?;
            let root = type_core::ensured_notes_root(&env)?;
            if root != std::path::Path::new(&capture.expected_root) {
                return Err("The recording belongs to a different notes root.".into());
            }
            return to_json(&RecordingsAdapter::new(env).save_quick_capture(
                &root,
                &source,
                &capture.id,
                capture.created_ms,
            )?);
        }
        value
            .as_object_mut()
            .ok_or("Expected media options object.")?
            .insert(
                "audio_base64".into(),
                serde_json::Value::String(String::new()),
            );
        let args = serde_json::from_value(value).map_err(|error| error.to_string())?;
        let env = unlocked_env()?;
        let root = type_core::notes_root(&env)?;
        type_core::application::workspace::with_workspace_write(&root, || {
            to_json(&RecordingsAdapter::new(env).save_from_file(&source, args)?)
        })
    })
    .await
}

#[uniffi::export(async_runtime = "tokio")]
pub async fn get_recording_playback_path(path: String) -> Result<String, CoreError> {
    run_blocking(move || RecordingsAdapter::new(unlocked_env()?).resolve_audio_absolute_path(&path))
        .await
}

/// A transcription backend implemented by the host (Swift/Kotlin/JS) — e.g.
/// native on-device speech recognition. Methods are called from the queue's
/// Rust worker thread, one job at a time.
///
/// `transcribe` is `async` because host recognizers are inherently
/// event-driven (a JS `Promise`, iOS `SFSpeechRecognizer` callbacks). The
/// core's transcription port is synchronous and its worker is a plain thread,
/// so [`ForeignTranscriptionProvider`] blocks on this future — the worker
/// already runs one job at a time, so blocking it is the intended behavior.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait TranscriptionProvider: Send + Sync {
    /// Stable identifier used in error messages, e.g. "apple-speech".
    fn id(&self) -> String;
    /// Transcribe the audio file at `audio_path` (absolute) and return the
    /// transcript text.
    async fn transcribe(&self, audio_path: String) -> Result<String, CoreError>;
}

/// Bridges the FFI trait onto the core port so queued jobs can call back into
/// the host implementation.
struct ForeignTranscriptionProvider(Arc<dyn TranscriptionProvider>);

impl type_core::ports::recordings::TranscriptionProvider for ForeignTranscriptionProvider {
    fn id(&self) -> String {
        self.0.id()
    }

    fn transcribe(&self, audio_path: &std::path::Path) -> Result<String, String> {
        let provider = Arc::clone(&self.0);
        let audio_path = audio_path.to_string_lossy().into_owned();
        // The core worker thread is synchronous and not inside a Tokio
        // runtime, so spin up a current-thread runtime to drive the host's
        // async recognizer to completion. The queue processes one job at a
        // time, so parking this thread here is fine.
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|error| format!("failed to start transcription runtime: {error}"))?;
        runtime
            .block_on(provider.transcribe(audio_path))
            .map_err(|error| error.to_string())
    }
}

/// `args_json`: `SaveRecordingArgs` (`audio_base64`, optional `mime_type` /
/// `folder_path` / `file_name_format`). Returns JSON `RecordingWriteResult`.
/// The new note starts with `transcription_status: pending`.
#[uniffi::export(async_runtime = "tokio")]
pub async fn save_audio_recording(args_json: String) -> Result<String, CoreError> {
    run_blocking(move || {
        let args: SaveRecordingArgs = from_json(&args_json)?;
        to_json(&recordings_use_cases()?.save(args)?)
    })
    .await
}

/// `queue_recording_transcriptions` arguments. Older callers send only the key.
#[derive(serde::Deserialize)]
struct MobileQueueArgs {
    /// Falls back to the device app config.
    assembly_api_key: Option<String>,
    /// Phone behavior: keep the submitted transcript id and leave recordings
    /// to resume after network trouble (see `TranscriptionMethod::AssemblyAi`).
    #[serde(default)]
    resumable: bool,
    /// Queue just this recording, whatever its status (Stop, or a retry).
    note_path: Option<String>,
}

/// Queue waiting recordings for AssemblyAI: every pending one (plus stale
/// in-flight ones), or only `note_path`. `args_json`: `{ assembly_api_key?,
/// resumable?, note_path? }`. Returns JSON `RecordingTranscriptionQueueResult`
/// (with `queued_paths`).
#[uniffi::export(async_runtime = "tokio")]
pub async fn queue_recording_transcriptions(args_json: String) -> Result<String, CoreError> {
    run_blocking(move || {
        let args: MobileQueueArgs = from_json(&args_json)?;
        let adapter = RecordingsAdapter::new(unlocked_env()?);
        let key = args.assembly_api_key.as_deref();
        match args.note_path.as_deref() {
            Some(note) => to_json(&adapter.queue_one_cloud(note, key, args.resumable)?),
            None => to_json(&adapter.queue_cloud_with(key, args.resumable)?),
        }
    })
    .await
}

/// Queue every pending/failed recording against a host-supplied
/// [`TranscriptionProvider`]. Returns JSON `RecordingTranscriptionQueueResult`;
/// jobs then run on the shared background worker.
#[uniffi::export(async_runtime = "tokio")]
pub async fn queue_provider_transcriptions(
    provider: Arc<dyn TranscriptionProvider>,
) -> Result<String, CoreError> {
    run_blocking(move || {
        let root = type_core::ensured_notes_root(&unlocked_env()?)?;
        let bridged: Arc<dyn type_core::ports::recordings::TranscriptionProvider> =
            Arc::new(ForeignTranscriptionProvider(provider));
        to_json(&queue_recordings_for_provider_transcription(
            &root, bridged,
        )?)
    })
    .await
}

/// Queue snapshot + all recording notes as JSON (`RecordingsListResult`).
#[uniffi::export(async_runtime = "tokio")]
pub async fn list_recordings() -> Result<String, CoreError> {
    run_blocking(|| to_json(&recordings_use_cases()?.list()?)).await
}

/// Audio bytes for a recording as JSON (`RecordingAudioPayload`), path must be
/// inside the `Recordings/` storage folder.
#[uniffi::export(async_runtime = "tokio")]
pub async fn read_recording_audio(path: String) -> Result<String, CoreError> {
    run_blocking(move || {
        let args = ReadRecordingAudioArgs { path };
        to_json(&recordings_use_cases()?.read_audio(args)?)
    })
    .await
}

/// Apply the mobile seven-day audio cache policy. Safe and idempotent.
#[uniffi::export(async_runtime = "tokio")]
pub async fn prune_mobile_audio_cache() -> Result<String, CoreError> {
    run_blocking(|| to_json(&type_core::prune_mobile_audio_cache(&unlocked_env()?)?)).await
}
