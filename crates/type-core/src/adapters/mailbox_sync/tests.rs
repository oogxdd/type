use super::*;
use iroh::protocol::Router;
use type_sync_peer::{MailboxProtocol, Store, ALPN};

struct Temp(PathBuf);
impl Temp {
    fn new() -> Self {
        let p = std::env::temp_dir().join(format!("type-mailbox-client-{}", random_secret()));
        fs::create_dir_all(&p).unwrap();
        Self(p)
    }
}
impl Drop for Temp {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
async fn endpoint() -> Endpoint {
    Endpoint::builder(presets::Minimal)
        .clear_ip_transports()
        .bind_addr((std::net::Ipv4Addr::LOCALHOST, 0))
        .unwrap()
        .bind()
        .await
        .unwrap()
}
fn config(pairing: &Pairing) -> Config {
    Config {
        pairing: pairing.clone(),
        pin: Head::default(),
        last_sync_ms: None,
        imported_packs: BTreeSet::new(),
        verified_audio: BTreeMap::new(),
    }
}
fn write(root: &Path, path: &str, bytes: &[u8]) {
    let dest = root.join(path);
    fs::create_dir_all(dest.parent().unwrap()).unwrap();
    fs::write(dest, bytes).unwrap();
}

#[tokio::test]
async fn offline_devices_exchange_plain_local_notes_encrypted_history_and_audio() {
    let peer = Temp::new();
    let phone = Temp::new();
    let desktop = Temp::new();
    let state = Temp::new();
    let token = random_secret();
    let server = endpoint().await;
    let pairing = Pairing {
        endpoint: server.id().to_string(),
        token: token.clone(),
        vault: digest(b"test vault"),
        key: random_secret(),
    };
    let router = Router::builder(server)
        .accept(
            ALPN,
            MailboxProtocol::new(Store::load(&peer.0, &token, 10_000_000).unwrap()),
        )
        .spawn();
    let local = endpoint().await;
    let client = Client::connect_addr(&local, router.endpoint().addr(), &token)
        .await
        .unwrap();
    let mut a = config(&pairing);
    let mut b = config(&pairing);
    write(
        &phone.0,
        "_system/stream/private-filename.md",
        b"top secret note contents\n",
    );
    write(
        &phone.0,
        "_system/_recordings/private-recording.m4a",
        b"secret audio bytes",
    );
    write(
        &phone.0,
        ".type/device.json",
        b"device credentials must never sync",
    );
    sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, false)
        .await
        .unwrap();
    let first_pin = a.pin.clone();
    // A new process must not republish a take after a lost acknowledgement.
    a = serde_json::from_slice(&fs::read(state.0.join("a.json")).unwrap()).unwrap();
    assert!(
        !sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, false)
            .await
            .unwrap()
    );
    assert_eq!(a.pin, first_pin);
    // Phone has finished and disconnects before the other device connects.
    drop(client);
    let client = Client::connect_addr(&local, router.endpoint().addr(), &token)
        .await
        .unwrap();
    assert!(
        sync_folder(&desktop.0, &state.0.join("b.json"), &mut b, &client, true)
            .await
            .unwrap()
    );
    assert_eq!(
        fs::read(desktop.0.join("_system/stream/private-filename.md")).unwrap(),
        b"top secret note contents\n"
    );
    assert_eq!(
        fs::read(desktop.0.join("_system/_recordings/private-recording.m4a")).unwrap(),
        b"secret audio bytes"
    );
    assert!(!desktop.0.join(".type/device.json").exists());
    assert_eq!(a.pin, b.pin, "no-op sync must not publish another revision");
    let repo = git2::Repository::open(&desktop.0).unwrap();
    assert!(repo
        .index()
        .unwrap()
        .get_path(Path::new("_system/_recordings/private-recording.m4a"), 0)
        .is_none());
    // Concurrent text edits preserve both contents using existing Git merge rules.
    write(
        &phone.0,
        "_system/stream/private-filename.md",
        b"phone edit\n",
    );
    write(
        &desktop.0,
        "_system/stream/private-filename.md",
        b"desktop edit\n",
    );
    sync_folder(&desktop.0, &state.0.join("b.json"), &mut b, &client, true)
        .await
        .unwrap();
    sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, false)
        .await
        .unwrap();
    assert_eq!(
        fs::read(phone.0.join("_system/stream/private-filename.md")).unwrap(),
        b"phone edit\n"
    );
    assert_eq!(
        fs::read(phone.0.join("_system/stream/private-filename.conflict.md")).unwrap(),
        b"desktop edit\n"
    );
    sync_folder(&desktop.0, &state.0.join("b.json"), &mut b, &client, true)
        .await
        .unwrap();
    assert_eq!(
        head_commit(&git2::Repository::open(&phone.0).unwrap()),
        head_commit(&repo)
    );
    // A real deletion is carried by Git; missing audio remains archived.
    fs::remove_file(phone.0.join("_system/stream/private-filename.md")).unwrap();
    fs::remove_file(phone.0.join("_system/_recordings/private-recording.m4a")).unwrap();
    sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, false)
        .await
        .unwrap();
    sync_folder(&desktop.0, &state.0.join("b.json"), &mut b, &client, true)
        .await
        .unwrap();
    assert!(!desktop
        .0
        .join("_system/stream/private-filename.md")
        .exists());
    assert!(desktop
        .0
        .join("_system/_recordings/private-recording.m4a")
        .exists());
    let audio_path = phone.0.join("_system/_recordings/private-recording.m4a");
    assert!(
        !audio_path.exists(),
        "background upload must skip archive downloads"
    );
    sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, true)
        .await
        .unwrap();
    assert_eq!(fs::read(&audio_path).unwrap(), b"secret audio bytes");
    fs::write(&audio_path, b"different recording").unwrap();
    let published = client.head().await.unwrap();
    assert!(
        sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, false)
            .await
            .unwrap_err()
            .contains("different contents")
    );
    assert_eq!(client.head().await.unwrap(), published);
    // A newly paired device reconstructs the complete incremental pack chain.
    let newcomer = Temp::new();
    let mut fresh = config(&pairing);
    sync_folder(
        &newcomer.0,
        &state.0.join("fresh.json"),
        &mut fresh,
        &client,
        true,
    )
    .await
    .unwrap();
    assert!(!newcomer
        .0
        .join("_system/stream/private-filename.md")
        .exists());
    assert_eq!(
        fs::read(
            newcomer
                .0
                .join("_system/stream/private-filename.conflict.md")
        )
        .unwrap(),
        b"desktop edit\n"
    );
    assert_eq!(
        fs::read(newcomer.0.join("_system/_recordings/private-recording.m4a")).unwrap(),
        b"secret audio bytes"
    );
    // Rebuilt Git storage must not be skipped just because app-data remembers
    // successful pack imports from the previous repository.
    fs::remove_dir_all(newcomer.0.join(".git")).unwrap();
    fs::remove_dir_all(newcomer.0.join("_system/stream")).unwrap();
    sync_folder(
        &newcomer.0,
        &state.0.join("fresh.json"),
        &mut fresh,
        &client,
        true,
    )
    .await
    .unwrap();
    assert!(newcomer
        .0
        .join("_system/stream/private-filename.conflict.md")
        .exists());
    // Peer disk, including Git history, contains neither plaintext nor filenames.
    for entry in fs::read_dir(peer.0.join("objects")).unwrap() {
        let entry = entry.unwrap();
        let bytes = fs::read(entry.path()).unwrap();
        for secret in [
            b"top secret note contents".as_slice(),
            b"secret audio bytes",
            b"private-filename",
            pairing.key.as_bytes(),
        ] {
            assert!(!bytes.windows(secret.len()).any(|w| w == secret));
        }
    }
    let current = client.head().await.unwrap();
    assert!(load_manifest(&client, &pairing, &first_pin, &current)
        .await
        .err()
        .unwrap()
        .contains("rollback"));
    let mut wrong = pairing.clone();
    wrong.key = random_secret();
    assert!(load_manifest(&client, &wrong, &current, &Head::default())
        .await
        .is_err());
    drop(client);
    local.close().await;
    router.shutdown().await.unwrap();
}

#[test]
fn audio_paths_cannot_escape_root_or_follow_symlinks() {
    let root = Temp::new();
    for path in [
        "../secret",
        "_system/_recordings/../../secret",
        "/_system/_recordings/audio",
        "_system/_recordings/.hidden",
        "_system/_recordings/evil\\path",
    ] {
        assert!(audio_path(&root.0, path).is_err());
    }
    #[cfg(unix)]
    {
        fs::create_dir_all(root.0.join("_system")).unwrap();
        std::os::unix::fs::symlink(std::env::temp_dir(), root.0.join("_system/_recordings"))
            .unwrap();
        assert!(audio_path(&root.0, "_system/_recordings/outside").is_err());
    }
}

#[test]
fn setup_generates_client_key_and_status_never_exports_it() {
    let endpoint = iroh::SecretKey::from_bytes(&[3; 32]).public().to_string();
    let code = format!(
        "{SERVER_PREFIX}{}",
        URL_SAFE_NO_PAD.encode(
            serde_json::to_vec(&ServerInvite {
                endpoint,
                token: random_secret()
            })
            .unwrap()
        )
    );
    let (pairing, create) = parse_pairing(&code).unwrap();
    assert!(create);
    let encoded = serde_json::to_string(&status(Some(&config(&pairing)))).unwrap();
    assert!(!encoded.contains(&pairing.key));
    assert!(!encoded.contains(&pairing.token));
    assert!(!encoded.contains("pairing_secret"));
    assert_ne!(parse_pairing(&code).unwrap().0.key, pairing.key);
}

#[tokio::test]
async fn concurrent_first_uploads_retry_without_losing_either_devices_notes() {
    let peer = Temp::new();
    let first = Temp::new();
    let second = Temp::new();
    let state = Temp::new();
    let token = random_secret();
    let server = endpoint().await;
    let pairing = Pairing {
        endpoint: server.id().to_string(),
        token: token.clone(),
        vault: digest(b"concurrent vault"),
        key: random_secret(),
    };
    let router = Router::builder(server)
        .accept(
            ALPN,
            MailboxProtocol::new(Store::load(&peer.0, &token, 10_000_000).unwrap()),
        )
        .spawn();
    let local = endpoint().await;
    let a_client = Client::connect_addr(&local, router.endpoint().addr(), &token)
        .await
        .unwrap();
    let b_client = Client::connect_addr(&local, router.endpoint().addr(), &token)
        .await
        .unwrap();
    let mut a = config(&pairing);
    let mut b = config(&pairing);
    write(&first.0, "_system/stream/a.md", b"first device\n");
    write(&second.0, "_system/stream/b.md", b"second device\n");
    let a_path = state.0.join("a.json");
    let b_path = state.0.join("b.json");
    let (a_result, b_result) = tokio::join!(
        sync_folder(&first.0, &a_path, &mut a, &a_client, true),
        sync_folder(&second.0, &b_path, &mut b, &b_client, true),
    );
    a_result.unwrap();
    b_result.unwrap();
    sync_folder(&first.0, &a_path, &mut a, &a_client, true)
        .await
        .unwrap();
    sync_folder(&second.0, &b_path, &mut b, &b_client, true)
        .await
        .unwrap();
    for root in [&first.0, &second.0] {
        assert_eq!(
            fs::read(root.join("_system/stream/a.md")).unwrap(),
            b"first device\n"
        );
        assert_eq!(
            fs::read(root.join("_system/stream/b.md")).unwrap(),
            b"second device\n"
        );
    }
    // Simulate losing the local acknowledgement after a successful publication.
    let head = a.pin.clone();
    a.pin = Head::default();
    a.imported_packs.clear();
    sync_folder(&first.0, &a_path, &mut a, &a_client, true)
        .await
        .unwrap();
    assert_eq!(a.pin, head);
    drop(a_client);
    drop(b_client);
    local.close().await;
    router.shutdown().await.unwrap();
}

#[test]
fn switching_routes_survives_restart_and_keeps_the_vault() {
    use MailboxAction::*;
    let dir = Temp::new();
    let app = AppEnv {
        app_data_dir: dir.0.clone(),
        documents_dir: None,
    };
    let root = crate::ensured_notes_root(&app).unwrap();
    let adapter = MailboxAdapter::new(app.clone());
    assert!(!adapter.execute(Status).unwrap().configured);
    assert!(adapter.execute(UseRelay).is_err());
    let path = config_path(&app, &root).unwrap();
    let mut vault = config(&super::Pairing {
        endpoint: "test".into(),
        token: random_secret(),
        vault: digest(b"vault"),
        key: random_secret(),
    });
    vault.pin.revision = 42;
    save_config(&path, &vault).unwrap();
    let original = fs::read(&path).unwrap();
    assert!(enabled(&app, &root));
    assert!(!adapter.execute(UseP2p).unwrap().enabled);
    let reopened = MailboxAdapter::new(app.clone());
    let paused = reopened.execute(Status).unwrap();
    assert!(paused.configured && !paused.enabled);
    assert!(!enabled(&app, &root));
    for action in [Sync, BackgroundSync] {
        assert!(reopened
            .execute(action)
            .err()
            .unwrap()
            .contains("Switch to Relay"));
    }
    assert!(reopened.execute(Pairing).unwrap().pairing_secret.is_some());
    assert_eq!(reopened.execute(UseRelay).unwrap().revision, 42);
    assert!(enabled(&app, &root));
    assert_eq!(fs::read(path).unwrap(), original);
}

#[tokio::test]
async fn background_bundle_publishes_only_the_quick_take_and_preserves_local_edits() {
    let peer = Temp::new();
    let phone = Temp::new();
    let desktop = Temp::new();
    let state = Temp::new();
    let token = random_secret();
    let server = endpoint().await;
    let pairing = Pairing {
        endpoint: server.id().to_string(),
        token: token.clone(),
        vault: digest(b"quick recording fixture"),
        key: random_secret(),
    };
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0))
        .await
        .unwrap();
    let address = listener.local_addr().unwrap();
    let protocol = MailboxProtocol::new(Store::load(&peer.0, &token, 10_000_000).unwrap())
        .with_upload_url("https://relay.example/v1/background-publication".into());
    let http = tokio::spawn(type_sync_peer::background::serve(
        listener,
        protocol.clone(),
    ));
    let router = Router::builder(server).accept(ALPN, protocol).spawn();
    let local = endpoint().await;
    let client = Client::connect_addr(&local, router.endpoint().addr(), &token)
        .await
        .unwrap();
    let mut phone_config = config(&pairing);
    let mut desktop_config = config(&pairing);
    let phone_config_path = state.0.join("phone.json");
    let desktop_config_path = state.0.join("desktop.json");

    write(&phone.0, "_system/stream/baseline.md", b"baseline");
    sync_folder(
        &phone.0,
        &phone_config_path,
        &mut phone_config,
        &client,
        false,
    )
    .await
    .unwrap();
    let first_head = client.head().await.unwrap();
    write(
        &phone.0,
        "_system/stream/unrelated.md",
        b"another pending edit",
    );
    write(&phone.0, "_system/_recordings/oversized.m4a", b"");
    fs::OpenOptions::new()
        .write(true)
        .open(phone.0.join("_system/_recordings/oversized.m4a"))
        .unwrap()
        .set_len(MAX_OBJECT as u64 + 1)
        .unwrap();
    let id = uuid::Uuid::now_v7().to_string();
    let note_path = format!("_system/stream/{id}.md");
    let audio_path = format!("_system/_recordings/audio-{id}.m4a");
    let note = format!("---\nid: {id}\nrecording_audio_path: {audio_path}\n---\n\n");
    write(&phone.0, &note_path, note.as_bytes());
    write(&phone.0, &audio_path, b"synthetic audio");
    let result = exchange_folder(
        &phone.0,
        &phone_config_path,
        &mut phone_config,
        &client,
        false,
        &[RecordingDelivery {
            id: id.clone(),
            note_path: note_path.clone(),
            audio_path: audio_path.clone(),
        }],
        Some(&state.0),
    )
    .await
    .unwrap();
    assert!(result.delivered.is_empty());
    assert_eq!(client.head().await.unwrap(), first_head);
    let prepared = result.prepared.unwrap();
    assert_eq!(prepared.recordings, vec![id]);
    let bundle = fs::read(state.0.join(&prepared.filename)).unwrap();
    assert!(!bundle
        .windows(audio_path.len())
        .any(|bytes| bytes == audio_path.as_bytes()));
    assert!(!bundle
        .windows(b"synthetic audio".len())
        .any(|bytes| bytes == b"synthetic audio"));
    let url = format!("http://{address}/v1/background-publication");
    let http_client = reqwest::Client::new();
    let denied = http_client
        .post(&url)
        .body(bundle.clone())
        .send()
        .await
        .unwrap();
    assert_eq!(denied.status(), 401);
    for _ in 0..2 {
        let response = http_client
            .post(&url)
            .bearer_auth(&token)
            .body(bundle.clone())
            .send()
            .await
            .unwrap();
        assert_eq!(response.status(), 204);
        assert_eq!(
            response.headers().get("type-relay-manifest").unwrap(),
            prepared.manifest.as_str()
        );
    }
    assert_eq!(
        client.head().await.unwrap().revision,
        first_head.revision + 1
    );
    assert_eq!(phone_config.pin, first_head);

    sync_folder(
        &desktop.0,
        &desktop_config_path,
        &mut desktop_config,
        &client,
        true,
    )
    .await
    .unwrap();
    assert_eq!(
        fs::read_to_string(desktop.0.join(&note_path)).unwrap(),
        note
    );
    assert_eq!(
        fs::read(desktop.0.join(&audio_path)).unwrap(),
        b"synthetic audio"
    );
    assert!(!desktop.0.join("_system/stream/unrelated.md").exists());

    fs::remove_file(phone.0.join("_system/_recordings/oversized.m4a")).unwrap();
    sync_folder(
        &phone.0,
        &phone_config_path,
        &mut phone_config,
        &client,
        false,
    )
    .await
    .unwrap();
    sync_folder(
        &desktop.0,
        &desktop_config_path,
        &mut desktop_config,
        &client,
        true,
    )
    .await
    .unwrap();
    assert_eq!(
        fs::read(desktop.0.join("_system/stream/unrelated.md")).unwrap(),
        b"another pending edit"
    );
    assert_eq!(
        fs::read_to_string(desktop.0.join(&note_path)).unwrap(),
        note
    );
    let stale = http_client
        .post(&url)
        .bearer_auth(&token)
        .body(bundle)
        .send()
        .await
        .unwrap();
    assert_eq!(stale.status(), 409);
    http.abort();
    router.shutdown().await.unwrap();
}
