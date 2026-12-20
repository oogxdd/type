//! File-backed publication for the iOS background transfer service.
use crate::{err, valid_id, Head, MailboxProtocol, Result, Store, MAX_OBJECT};
use http_body_util::{BodyExt, Empty};
use hyper::{
    body::{Bytes, Incoming},
    server::conn::http1,
    service::service_fn,
    Request, Response, StatusCode,
};
use hyper_util::rt::{TokioIo, TokioTimer};
use serde::{Deserialize, Serialize};
use std::{
    fs::File,
    io::{Read, Seek, SeekFrom},
    time::Duration,
};
use tokio::{io::AsyncWriteExt, net::TcpListener};

pub const BACKGROUND_UPLOAD_PATH: &str = "/v1/background-publication";
pub const MAX_BUNDLE: u64 = 384 * 1024 * 1024;
pub const MAX_BUNDLE_HEADER: usize = 256 * 1024;

#[derive(Serialize, Deserialize)]
pub struct BundleObject {
    pub id: String,
    pub size: usize,
}

#[derive(Serialize, Deserialize)]
pub struct Publication {
    pub expected: Head,
    pub vault: String,
    pub manifest: String,
    pub objects: Vec<BundleObject>,
}

impl Publication {
    fn read(file: &mut File, length: u64) -> Result<Self> {
        let footer_offset = length.checked_sub(4).ok_or("Missing bundle footer")?;
        file.seek(SeekFrom::Start(footer_offset)).map_err(err)?;
        let mut footer = [0; 4];
        file.read_exact(&mut footer).map_err(err)?;
        let header_size = u32::from_be_bytes(footer) as usize;
        let payload_size = footer_offset
            .checked_sub(header_size as u64)
            .ok_or("Short bundle")?;
        if header_size > MAX_BUNDLE_HEADER {
            return Err("Bundle header too large".into());
        }
        file.seek(SeekFrom::Start(payload_size)).map_err(err)?;
        let mut header = vec![0; header_size];
        file.read_exact(&mut header).map_err(err)?;
        let publication: Self = serde_json::from_slice(&header).map_err(err)?;
        let mut sizes = 0_u64;
        for object in &publication.objects {
            if !(44..=MAX_OBJECT).contains(&object.size) || !valid_id(&object.id) {
                return Err("Invalid bundle object".into());
            }
            sizes += object.size as u64;
        }
        if sizes != payload_size
            || !valid_id(&publication.vault)
            || !publication
                .objects
                .iter()
                .any(|object| object.id == publication.manifest && object.size <= 8 * 1024 * 1024)
        {
            return Err("Invalid bundle metadata".into());
        }
        file.rewind().map_err(err)?;
        Ok(publication)
    }

    fn publish(self, file: &mut File, store: &mut Store) -> Result<Option<Head>> {
        let current = store.head()?;
        if current.object.as_deref() == Some(&self.manifest)
            && current.vault.as_deref() == Some(&self.vault)
            && self.expected.revision.checked_add(1) == Some(current.revision)
        {
            return Ok(Some(current));
        }
        if current != self.expected {
            return Ok(None);
        }
        for object in self.objects {
            let mut ciphertext = vec![0; object.size];
            file.read_exact(&mut ciphertext).map_err(err)?;
            store.put(&object.id, &ciphertext)?;
        }
        if store.publish(&self.expected, &self.manifest, &self.vault)? {
            return store.head().map(Some);
        }
        Ok(None)
    }
}

pub async fn serve(listener: TcpListener, protocol: MailboxProtocol) -> Result<()> {
    loop {
        let (stream, _) = listener.accept().await.map_err(err)?;
        let Ok(slot) = protocol.slots.clone().try_acquire_owned() else {
            continue;
        };
        let protocol = protocol.clone();
        tokio::spawn(async move {
            let _slot = slot;
            let service = service_fn(|request| async {
                let response = match tokio::time::timeout(
                    Duration::from_secs(3600),
                    publish(request, &protocol),
                )
                .await
                {
                    Ok(response) => response,
                    Err(_) => empty(StatusCode::REQUEST_TIMEOUT),
                };
                Ok::<_, std::convert::Infallible>(response)
            });
            let _ = http1::Builder::new()
                .keep_alive(false)
                .timer(TokioTimer::new())
                .header_read_timeout(Duration::from_secs(10))
                .serve_connection(TokioIo::new(stream), service)
                .await;
        });
    }
}

fn empty(status: StatusCode) -> Response<Empty<Bytes>> {
    let mut response = Response::new(Empty::new());
    *response.status_mut() = status;
    response
}

async fn publish(request: Request<Incoming>, protocol: &MailboxProtocol) -> Response<Empty<Bytes>> {
    use StatusCode as S;
    if request.method() != hyper::Method::POST || request.uri().path() != BACKGROUND_UPLOAD_PATH {
        return empty(S::NOT_FOUND);
    }
    let Some(token) = request
        .headers()
        .get(hyper::header::AUTHORIZATION)
        .and_then(|header| header.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
    else {
        return empty(S::UNAUTHORIZED);
    };
    if !protocol
        .store
        .lock()
        .is_ok_and(|store| store.authorize(token).is_ok())
    {
        return empty(S::UNAUTHORIZED);
    }
    let Ok(upload_slot) = protocol.background_uploads.clone().try_acquire_owned() else {
        return empty(S::SERVICE_UNAVAILABLE);
    };
    let Ok(file) = tempfile::tempfile() else {
        return empty(S::INTERNAL_SERVER_ERROR);
    };
    let mut file = tokio::fs::File::from_std(file);
    let mut body = request.into_body();
    let mut length = 0_u64;
    while let Some(frame) = body.frame().await {
        let Ok(frame) = frame else {
            return empty(S::BAD_REQUEST);
        };
        if let Some(data) = frame.data_ref() {
            length += data.len() as u64;
            if length > MAX_BUNDLE {
                return empty(S::PAYLOAD_TOO_LARGE);
            }
            if file.write_all(data).await.is_err() {
                return empty(S::INSUFFICIENT_STORAGE);
            }
        }
    }
    if file.flush().await.is_err() {
        return empty(S::INSUFFICIENT_STORAGE);
    }
    let mut file = file.into_std().await;
    let Ok(permit) = protocol.transfers.clone().acquire_owned().await else {
        return empty(S::SERVICE_UNAVAILABLE);
    };
    let store = protocol.store.clone();
    tokio::task::spawn_blocking(move || {
        let (_permit, _upload_slot) = (permit, upload_slot);
        let Ok(publication) = Publication::read(&mut file, length) else {
            return empty(S::BAD_REQUEST);
        };
        let Ok(mut store) = store.lock() else {
            return empty(S::INTERNAL_SERVER_ERROR);
        };
        match publication.publish(&mut file, &mut store) {
            Ok(Some(head)) => {
                let mut response = empty(S::NO_CONTENT);
                if let Some(object) = head.object.and_then(|object| object.parse().ok()) {
                    response.headers_mut().insert("type-relay-manifest", object);
                }
                if let Ok(revision) = head.revision.to_string().parse() {
                    response
                        .headers_mut()
                        .insert("type-relay-revision", revision);
                }
                response
            }
            Ok(None) => empty(S::CONFLICT),
            Err(_) => empty(S::UNPROCESSABLE_ENTITY),
        }
    })
    .await
    .unwrap_or_else(|_| empty(S::INTERNAL_SERVER_ERROR))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn stores_then_publishes_and_recognizes_an_identical_retry() {
        let directory = tempfile::tempdir().unwrap();
        let token = crate::random_secret();
        let mut store = Store::load(directory.path(), &token, 100_000).unwrap();
        let vault = crate::digest(b"vault fixture");
        let ciphertext = crate::seal(&[1; 32], &vault, "manifest", b"synthetic").unwrap();
        let manifest = crate::digest(&ciphertext);
        let batch = Publication {
            expected: Head::default(),
            vault,
            manifest: manifest.clone(),
            objects: vec![BundleObject {
                id: manifest.clone(),
                size: ciphertext.len(),
            }],
        };
        let header = serde_json::to_vec(&batch).unwrap();
        let mut file = tempfile::tempfile().unwrap();
        file.write_all(&ciphertext).unwrap();
        file.write_all(&header).unwrap();
        file.write_all(&(header.len() as u32).to_be_bytes())
            .unwrap();
        let length = file.stream_position().unwrap();

        for _ in 0..2 {
            let batch = Publication::read(&mut file, length).unwrap();
            let head = batch.publish(&mut file, &mut store).unwrap().unwrap();
            assert_eq!(head.revision, 1);
            assert_eq!(head.object.as_deref(), Some(manifest.as_str()));
        }
    }
}
