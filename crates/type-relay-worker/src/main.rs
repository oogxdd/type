//! Server transcription for a trusted Type relay.
//!
//! Runs next to `type-sync-peer` (a peer initialized with `init --trusted`)
//! as the same service user. It reads the peer's `peer.json`, keeps its own
//! checkout of the library under the state directory, and on every new
//! revision: syncs notes (not the audio archive), downloads only the audio of
//! recordings waiting for the server, transcribes them with AssemblyAI and
//! publishes the updated notes. Folders whose synced `transcription_mode`
//! is not `server` are never sent anywhere.
use iroh::{endpoint::presets, Endpoint};
use std::{
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    time::{Duration, Instant},
};
use type_core::{
    adapters::{mailbox_sync::MailboxAdapter, recordings::server::ServerTranscriber},
    domain::mailbox_sync::MailboxAction,
    ports::mailbox_sync::MailboxGateway,
    AppEnv,
};
use type_sync_peer::{Client, PeerConfig};

const USAGE: &str = "Usage: type-relay-worker <peer-data-directory> <worker-state-directory>";
/// A full exchange even without a new revision, to retry earlier failures.
const SAFETY_SYNC: Duration = Duration::from_secs(600);

fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}

fn run() -> Result<(), String> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let [peer_dir, state_dir] = &args[..] else {
        return Err(USAGE.into());
    };
    let peer = PeerConfig::load(Path::new(peer_dir))?;
    if peer.trusted.is_none() {
        return Err("This peer is end-to-end encrypted. Server transcription needs a peer initialized with init --trusted.".into());
    }
    let api_key = assemblyai_key()?;
    let interval = Duration::from_secs(
        std::env::var("TYPE_RELAY_WORKER_INTERVAL_SECS")
            .ok()
            .and_then(|value| value.parse().ok())
            .unwrap_or(15)
            .max(5),
    );
    let state = PathBuf::from(state_dir);
    let root = state.join("notes");
    for dir in [&state, &root, &state.join("app")] {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    restrict(&state)?;
    let adapter = MailboxAdapter::for_root(AppEnv::new(state.join("app")), root.clone());
    let transcriber =
        ServerTranscriber::new(root, state.join("transcriptions.json"), &api_key)?;

    let runtime = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
    let stop = Arc::new(AtomicBool::new(false));
    runtime.spawn(watch_signals(stop.clone()));
    let endpoint = runtime
        .block_on(Endpoint::builder(presets::N0).bind())
        .map_err(|e| e.to_string())?;
    eprintln!("Type relay worker: syncing as a trusted device every {interval:?}");

    let mut client: Option<Client> = None;
    let mut last_full = None::<Instant>;
    let mut retry_at: Option<i64> = None;
    while !stop.load(Ordering::Relaxed) {
        let remote = runtime.block_on(async {
            if client.is_none() {
                client = Client::connect(&endpoint, peer.endpoint_id()?, &peer.access_token)
                    .await
                    .ok();
            }
            match &client {
                Some(c) => c.status().await.map(|s| s.head.revision),
                None => Err("Sync peer is unavailable".to_string()),
            }
        });
        match remote {
            Ok(0) => {} // No device has published the library yet.
            Ok(revision) => {
                let local = adapter.execute(MailboxAction::Status).ok();
                let due = local.as_ref().is_none_or(|s| !s.configured || s.revision != revision)
                    || last_full.is_none_or(|at| at.elapsed() >= SAFETY_SYNC)
                    || retry_at.is_some_and(|at| type_core::now_ms().unwrap_or(0) >= at);
                if due {
                    match cycle(&adapter, &transcriber, &peer) {
                        Ok(next) => {
                            last_full = Some(Instant::now());
                            retry_at = next;
                        }
                        Err(error) => eprintln!("[relay] cycle failed: {error}"),
                    }
                }
            }
            Err(error) => {
                client = None;
                eprintln!("[relay] {error}");
            }
        }
        let wake = Instant::now() + interval;
        while Instant::now() < wake && !stop.load(Ordering::Relaxed) {
            std::thread::sleep(Duration::from_millis(250));
        }
    }
    drop(client);
    runtime.block_on(endpoint.close());
    Ok(())
}

/// One round: pull, transcribe, publish. Returns when a waiting job is due.
fn cycle(
    adapter: &MailboxAdapter,
    transcriber: &ServerTranscriber,
    peer: &PeerConfig,
) -> Result<Option<i64>, String> {
    if !adapter.execute(MailboxAction::Status)?.configured {
        adapter.execute(MailboxAction::Configure {
            secret_code: peer.setup_code()?,
        })?;
    }
    adapter.execute(MailboxAction::BackgroundSync)?;
    let mut report = transcriber.run()?;
    if !report.missing_audio.is_empty() {
        let fetched = adapter
            .execute(MailboxAction::FetchAudio {
                audio_paths: report.missing_audio.clone(),
            })?
            .fetched_audio;
        if !fetched.is_empty() {
            let more = transcriber.run()?;
            report.completed.extend(more.completed);
            report.failed.extend(more.failed);
            report.waiting = more.waiting;
            report.next_retry_ms = more.next_retry_ms;
        }
    }
    if report.changed() {
        adapter.execute(MailboxAction::BackgroundSync)?;
    }
    if report.enabled && (report.changed() || report.waiting > 0) {
        // Counts only: note names and text stay out of the service log.
        eprintln!(
            "[relay] transcribed {}, failed {}, waiting {}",
            report.completed.len(),
            report.failed.len(),
            report.waiting
        );
    }
    Ok(report.next_retry_ms)
}

/// systemd `LoadCredential=assemblyai:…` first, then `ASSEMBLYAI_API_KEY`.
/// The key never goes into the notes folder or the synced settings.
fn assemblyai_key() -> Result<String, String> {
    if let Some(dir) = std::env::var_os("CREDENTIALS_DIRECTORY") {
        if let Ok(key) = std::fs::read_to_string(Path::new(&dir).join("assemblyai")) {
            if !key.trim().is_empty() {
                return Ok(key.trim().into());
            }
        }
    }
    std::env::var("ASSEMBLYAI_API_KEY")
        .ok()
        .filter(|key| !key.trim().is_empty())
        .map(|key| key.trim().into())
        .ok_or_else(|| {
            "Set the AssemblyAI key with LoadCredential=assemblyai:<file> or ASSEMBLYAI_API_KEY"
                .into()
        })
}

fn restrict(path: &Path) -> Result<(), String> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o700))
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}

/// Finish the current round before exiting, so Git and the journal are
/// never interrupted mid-write by a service stop.
async fn watch_signals(stop: Arc<AtomicBool>) {
    #[cfg(unix)]
    {
        let Ok(mut terminate) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        else {
            return;
        };
        tokio::select! { _ = tokio::signal::ctrl_c() => {}, _ = terminate.recv() => {} }
    }
    #[cfg(not(unix))]
    let _ = tokio::signal::ctrl_c().await;
    eprintln!("Type relay worker: stopping after the current round");
    stop.store(true, Ordering::Relaxed);
}
