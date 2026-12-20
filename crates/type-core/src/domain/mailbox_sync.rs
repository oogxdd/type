use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum MailboxAction {
    Status,
    Configure { secret_code: String },
    UseP2p,
    UseRelay,
    Pairing,
    Sync,
    BackgroundSync,
    DeliverRecordings {
        expected_root: String,
        recordings: Vec<RecordingDelivery>,
        budget_ms: u64,
    },
    /// Download these published recordings only (`_system/_recordings/...`).
    FetchAudio { audio_paths: Vec<String> },
    Disconnect,
}

#[derive(Deserialize)]
pub struct RecordingDelivery {
    pub id: String,
    pub note_path: String,
    pub audio_path: String,
}
#[derive(Serialize)]
pub struct MailboxStatus {
    pub configured: bool,
    pub enabled: bool,
    pub applied_changes: bool,
    pub endpoint: Option<String>,
    pub revision: u64,
    pub last_sync_ms: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pairing_secret: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub delivered_recordings: Vec<String>,
    /// The relay holds the vault key (trusted mode, server transcription).
    pub trusted: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub fetched_audio: Vec<String>,
}
