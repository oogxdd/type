use super::{Client, Head, Pairing, Result};
use std::{
    collections::HashMap,
    io::Write,
    path::Path,
    sync::{LazyLock, Mutex},
};
use tokio::sync::watch;
use type_sync_peer::{
    background::{
        BundleObject, Publication, BACKGROUND_UPLOAD_PATH, MAX_BUNDLE, MAX_BUNDLE_HEADER,
    },
    decode_secret, digest, err, seal,
};

static ATTEMPTS: LazyLock<Mutex<HashMap<String, watch::Sender<bool>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

pub(super) struct Attempt {
    id: String,
    cancelled: watch::Receiver<bool>,
}

impl Attempt {
    pub(super) fn start(id: String) -> Result<Self> {
        uuid::Uuid::parse_str(&id).map_err(err)?;
        let (sender, cancelled) = watch::channel(false);
        let mut attempts = ATTEMPTS.lock().map_err(err)?;
        if attempts.contains_key(&id) {
            return Err("Relay delivery already started".into());
        }
        attempts.insert(id.clone(), sender);
        Ok(Self { id, cancelled })
    }

    pub(super) fn cancel(id: &str) -> Result<()> {
        if let Some(sender) = ATTEMPTS.lock().map_err(err)?.get(id) {
            sender.send_replace(true);
        }
        Ok(())
    }

    pub(super) async fn cancelled(&mut self) {
        let _ = self.cancelled.wait_for(|cancelled| *cancelled).await;
    }
}

impl Drop for Attempt {
    fn drop(&mut self) {
        if let Ok(mut attempts) = ATTEMPTS.lock() {
            attempts.remove(&self.id);
        }
    }
}

pub(super) struct Upload {
    url: reqwest::Url,
    file: tempfile::NamedTempFile,
    objects: Vec<BundleObject>,
    length: u64,
}

impl Upload {
    pub(super) fn new(folder: &Path, url: &str) -> Result<Self> {
        let url = reqwest::Url::parse(url).map_err(|_| "Invalid Relay upload URL")?;
        if url.scheme() != "https"
            || url.host().is_none()
            || !url.username().is_empty()
            || url.password().is_some()
            || url.query().is_some()
            || url.fragment().is_some()
            || url.path() != BACKGROUND_UPLOAD_PATH
        {
            return Err("Invalid Relay upload URL".into());
        }
        std::fs::create_dir_all(folder).map_err(err)?;
        let file = tempfile::Builder::new()
            .prefix("relay-")
            .suffix(".bundle")
            .tempfile_in(folder)
            .map_err(err)?;
        Ok(Self {
            url,
            file,
            objects: Vec::new(),
            length: 0,
        })
    }

    fn push(&mut self, bytes: &[u8]) -> Result<String> {
        let id = digest(bytes);
        if self.objects.iter().any(|object| object.id == id) {
            return Ok(id);
        }
        self.length += bytes.len() as u64;
        if self.length > MAX_BUNDLE - MAX_BUNDLE_HEADER as u64 - 4 {
            return Err("This revision exceeds the Relay background upload limit".into());
        }
        self.file.write_all(bytes).map_err(err)?;
        self.objects.push(BundleObject {
            id: id.clone(),
            size: bytes.len(),
        });
        Ok(id)
    }

    pub(super) fn finish(
        mut self,
        expected: Head,
        pairing: &Pairing,
        manifest: String,
        recordings: Vec<String>,
    ) -> Result<crate::domain::mailbox_sync::PreparedUpload> {
        let revision = expected
            .revision
            .checked_add(1)
            .ok_or("Relay revision overflow")?;
        let header = serde_json::to_vec(&Publication {
            expected,
            manifest: manifest.clone(),
            vault: pairing.vault.clone(),
            objects: self.objects,
        })
        .map_err(err)?;
        if header.len() > MAX_BUNDLE_HEADER {
            return Err("This revision exceeds the Relay background upload header limit".into());
        }
        self.file.write_all(&header).map_err(err)?;
        self.file
            .write_all(&(header.len() as u32).to_be_bytes())
            .map_err(err)?;
        self.file.as_file().sync_all().map_err(err)?;
        let (_, path) = self.file.keep().map_err(err)?;
        Ok(crate::domain::mailbox_sync::PreparedUpload {
            filename: path
                .file_name()
                .ok_or("Missing Relay upload file name")?
                .to_string_lossy()
                .into(),
            url: self.url.into(),
            token: pairing.token.clone(),
            manifest,
            revision,
            recordings,
        })
    }
}

pub(super) async fn put(
    client: &Client,
    pairing: &Pairing,
    kind: &str,
    bytes: &[u8],
    staging: Option<&mut Upload>,
) -> Result<String> {
    let ciphertext = seal(&decode_secret(&pairing.key)?, &pairing.vault, kind, bytes)?;
    match staging {
        Some(staging) => staging.push(&ciphertext),
        None => client.put(&ciphertext).await,
    }
}
