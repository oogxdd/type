use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum MailboxAction {
    Status,
    Configure {
        secret_code: String,
    },
    UseP2p,
    UseRelay,
    Pairing,
    Sync,
    BackgroundSync,
    CancelRecordingDelivery {
        id: String,
    },
    DeliverRecordings {
        #[serde(default)]
        attempt_id: Option<String>,
        expected_root: String,
        recordings: Vec<RecordingDelivery>,
        budget_ms: u64,
        #[serde(default)]
        prepare_upload: bool,
        #[serde(default)]
        retry_upload: bool,
        #[serde(default)]
        receive_audio: bool,
    },
    Disconnect,
}

#[derive(Deserialize)]
pub struct RecordingDelivery {
    pub id: String,
    pub note_path: String,
    pub audio_path: String,
}
#[derive(Serialize)]
pub struct PreparedUpload {
    pub filename: String,
    pub url: String,
    pub token: String,
    pub manifest: String,
    pub revision: u64,
    pub recordings: Vec<String>,
}

#[derive(Serialize)]
pub struct MailboxStatus {
    pub configured: bool,
    pub enabled: bool,
    pub applied_changes: bool,
    pub needs_full_sync: bool,
    pub endpoint: Option<String>,
    pub revision: u64,
    pub last_sync_ms: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pairing_secret: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub delivered_recordings: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub prepared_upload: Option<PreparedUpload>,
}
