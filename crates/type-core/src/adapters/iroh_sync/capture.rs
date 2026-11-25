//! Upload one sealed page. Only a matched receipt authorizes client-side removal.
use super::*;
use sha2::{Digest, Sha256};
use std::io::Write;
use tempfile::NamedTempFile;

pub(super) const HANDSHAKE: &[u8; 5] = b"capt1";
const MAX_HEADER: usize = 4 * 1024 * 1024;
const TRANSFER_TIMEOUT: Duration = Duration::from_secs(600);

#[derive(Serialize, Deserialize)]
struct Header {
    id: String,
    created_ms: i64,
    body: String,
    audio_bytes: u64,
}

pub fn send_capture(
    id: String,
    created_ms: i64,
    body: String,
    audio: Option<PathBuf>,
) -> Result<(), String> {
    let (runtime, dialer) = {
        let guard = CLIENT.lock().map_err(|e| e.to_string())?;
        let client = guard
            .as_ref()
            .ok_or("Pair with a desktop before sending.")?;
        (client.runtime.clone(), client.dialer.clone())
    };
    runtime.block_on(async {
        tokio::time::timeout(
            TRANSFER_TIMEOUT,
            upload(&dialer, id, created_ms, body, audio),
        )
        .await
        .map_err(|_| "Desktop capture upload timed out.".to_string())?
    })
}

fn message(error: impl std::fmt::Display) -> String {
    error.to_string()
}

pub(super) async fn upload(
    dialer: &IrohDialer,
    id: String,
    created_ms: i64,
    body: String,
    audio: Option<PathBuf>,
) -> Result<(), String> {
    let mut file = match audio {
        Some(path) => Some(tokio::fs::File::open(path).await.map_err(message)?),
        None => None,
    };
    let audio_bytes = match &file {
        Some(f) => {
            let n = f.metadata().await.map_err(message)?.len();
            if n == 0 {
                return Err("The recording is empty.".into());
            }
            n
        }
        None => 0,
    };
    let header = serde_json::to_vec(&Header {
        id: id.clone(),
        created_ms,
        body,
        audio_bytes,
    })
    .map_err(message)?;
    if header.len() > MAX_HEADER || audio_bytes > MAX_AUDIO_BYTES {
        return Err("Capture exceeds transfer limit.".into());
    }
    let (mut send, mut recv) = open_desktop_stream(dialer, HANDSHAKE).await?;
    send.write_u32(header.len() as u32).await.map_err(message)?;
    send.write_all(&header).await.map_err(message)?;
    if let Some(file) = &mut file {
        tokio::io::copy(file, &mut send).await.map_err(message)?;
    }
    send.finish().map_err(message)?;
    let response = recv.read_to_end(2048).await.map_err(message)?;
    let receipt: Result<String, String> = serde_json::from_slice(&response).map_err(message)?;
    if receipt? != id {
        return Err("Desktop returned a different capture ID.".into());
    }
    Ok(())
}

pub(super) async fn receive(
    mut send: SendStream,
    mut recv: RecvStream,
    server: TypeSyncProtocol,
    peer: String,
) -> Result<(), String> {
    let result = tokio::time::timeout(TRANSFER_TIMEOUT, receive_inner(&mut recv, server, peer))
        .await
        .unwrap_or_else(|_| Err("Capture timed out.".into()));
    send.write_all(&serde_json::to_vec(&result).map_err(message)?)
        .await
        .map_err(message)?;
    send.finish().map_err(message)
}

async fn receive_inner(
    recv: &mut RecvStream,
    server: TypeSyncProtocol,
    peer: String,
) -> Result<String, String> {
    if !server.auth.is_authorized(&peer) {
        return Err("Pair this phone with the desktop.".into());
    }
    crate::ensure_security_unlocked_for_app(&server.app)?;
    let len = recv.read_u32().await.map_err(message)? as usize;
    if len > MAX_HEADER {
        return Err("Capture header too large.".into());
    }
    let mut bytes = vec![0; len];
    recv.read_exact(&mut bytes).await.map_err(message)?;
    let header: Header = serde_json::from_slice(&bytes).map_err(message)?;
    let id = Uuid::parse_str(&header.id).map_err(message)?.to_string();
    if header.id != id
        || header.audio_bytes > MAX_AUDIO_BYTES
        || (header.body.trim().is_empty() && header.audio_bytes == 0)
    {
        return Err("Invalid capture.".into());
    }
    let mut digest = Sha256::new();
    digest.update(&bytes);
    let audio = if header.audio_bytes > 0 {
        let folder = owned_folder(&server.repo_root, crate::RECORDINGS_STORAGE_FOLDER)?;
        let tmp = NamedTempFile::new_in(folder).map_err(message)?;
        let mut file = tokio::fs::File::from_std(tmp.reopen().map_err(message)?);
        let mut remaining = header.audio_bytes;
        let mut buffer = vec![0; 64 * 1024];
        while remaining > 0 {
            let count = remaining.min(buffer.len() as u64) as usize;
            recv.read_exact(&mut buffer[..count])
                .await
                .map_err(message)?;
            file.write_all(&buffer[..count]).await.map_err(message)?;
            digest.update(&buffer[..count]);
            remaining -= count as u64;
        }
        file.sync_all().await.map_err(message)?;
        Some(tmp)
    } else {
        None
    };
    recv.read_to_end(0).await.map_err(message)?;
    let fingerprint = format!("{:x}", digest.finalize());
    tokio::task::spawn_blocking(move || {
        let root = &server.repo_root;
        crate::application::workspace::with_workspace_write(root, || {
            if crate::application::workspace::workspace_state(root)?.git_active() {
                return Err(crate::application::workspace::WORKSPACE_BUSY.into());
            }
            persist(&server.app, root, header, audio, fingerprint)
        })?;
        #[cfg(desktop)]
        crate::notify_local_sync_push_received(root);
        Ok::<(), String>(())
    })
    .await
    .map_err(message)??;
    Ok(id)
}

fn owned_folder(root: &Path, relative: &str) -> Result<PathBuf, String> {
    let root = root.canonicalize().map_err(message)?;
    let mut folder = root;
    for component in Path::new(relative).components() {
        folder.push(component);
        match fs::create_dir(&folder) {
            Ok(_) => (),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => (),
            Err(e) => return Err(message(e)),
        }
        if !fs::symlink_metadata(&folder).map_err(message)?.is_dir() {
            return Err("Capture folder is unavailable.".into());
        }
    }
    Ok(folder)
}

fn publish(tmp: NamedTempFile, path: &Path) -> Result<(), String> {
    tmp.as_file().sync_all().map_err(message)?;
    tmp.persist_noclobber(path).map_err(message)?;
    fs::File::open(path.parent().unwrap())
        .and_then(|dir| dir.sync_all())
        .map_err(message)
}

fn publish_bytes(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let mut tmp = NamedTempFile::new_in(path.parent().unwrap()).map_err(message)?;
    tmp.write_all(bytes).map_err(message)?;
    publish(tmp, path)
}

fn persist(
    app: &AppEnv,
    root: &Path,
    h: Header,
    audio: Option<NamedTempFile>,
    fingerprint: String,
) -> Result<(), String> {
    crate::ensure_security_unlocked_for_app(app)?;
    let root_hash = Sha256::digest(
        root.canonicalize()
            .map_err(message)?
            .as_os_str()
            .as_encoded_bytes(),
    );
    let receipts = owned_folder(
        &app_data_dir(app)?,
        &format!("capture-receipts/{root_hash:x}"),
    )?;
    let receipt = receipts.join(&h.id);
    if receipt.exists() {
        return if fs::read_to_string(receipt).map_err(message)? == fingerprint {
            Ok(())
        } else {
            Err("Capture ID already used.".into())
        };
    }
    let audio_rel = audio
        .as_ref()
        .map(|_| format!("{}/{}.m4a", crate::RECORDINGS_STORAGE_FOLDER, h.id));
    let filename = format!("{}.md", h.id);
    let note = owned_folder(root, crate::STREAM_FOLDER)?.join(&filename);
    if let (Some(tmp), Some(rel)) = (audio, &audio_rel) {
        let path = root.join(rel);
        if path.exists() {
            if !fs::symlink_metadata(&path).map_err(message)?.is_file()
                || crate::hash_file(&path)? != crate::hash_file(tmp.path())?
            {
                return Err("Recording ID collision.".into());
            }
        } else {
            publish(tmp, &path)?;
        }
    }
    if note.exists() {
        if !fs::symlink_metadata(&note).map_err(message)?.is_file() {
            return Err("Note ID collision.".into());
        }
        let (meta, body) =
            crate::parse_note_front_matter(&fs::read_to_string(&note).map_err(message)?);
        if meta.id.as_ref() != Some(&h.id)
            || meta.created_ms != Some(h.created_ms)
            || meta.recording_audio_path != audio_rel
            || crate::decrypt_note_body_for_read(&body)?.replace("\r\n", "\n")
                != h.body.replace("\r\n", "\n")
        {
            return Err("Note ID collision.".into());
        }
    } else {
        let meta = crate::NoteFrontMatter {
            id: Some(h.id),
            created_ms: Some(h.created_ms),
            updated_ms: Some(h.created_ms),
            note_type: audio_rel.as_ref().map(|_| "audio_recording".into()),
            recording_audio_path: audio_rel,
            ..Default::default()
        };
        let body = crate::encrypt_note_body_for_write(&h.body)?;
        publish_bytes(
            &note,
            crate::render_note_with_front_matter(&meta, &body).as_bytes(),
        )?;
    }
    crate::commit_capture(root, &Path::new(crate::STREAM_FOLDER).join(filename))?;
    publish_bytes(&receipt, fingerprint.as_bytes())
}
