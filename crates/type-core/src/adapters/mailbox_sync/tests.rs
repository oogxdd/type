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
        trusted: false,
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
        trusted: false,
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
        trusted: false,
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

/// Trusted relay, phone, the relay's own checkout and a desktop that was off.
#[tokio::test(flavor = "multi_thread")]
async fn trusted_relay_transcribes_while_the_desktop_is_off_and_both_clients_receive_it() {
    use crate::adapters::recordings::{
        server::ServerTranscriber,
        test_support::{
            mock::{serve, step},
            AssemblySession,
        },
    };
    let peer = Temp::new();
    let phone = Temp::new();
    let worker = Temp::new();
    let desktop = Temp::new();
    let state = Temp::new();
    let token = random_secret();
    let vault = digest(b"server generated vault");
    let server = endpoint().await;
    let pairing = Pairing {
        endpoint: server.id().to_string(),
        token: token.clone(),
        vault: vault.clone(),
        key: random_secret(),
        trusted: true,
    };
    let router = Router::builder(server)
        .accept(
            ALPN,
            MailboxProtocol::new(
                Store::load(&peer.0, &token, 10_000_000)
                    .unwrap()
                    .with_trusted_vault(Some(vault.clone())),
            ),
        )
        .spawn();
    let local = endpoint().await;
    let client = Client::connect_addr(&local, router.endpoint().addr(), &token)
        .await
        .unwrap();

    // A device whose pairing says end-to-end cannot use a trusted relay.
    let mut e2ee = config(&Pairing { trusted: false, ..pairing.clone() });
    let refused = sync_folder(&phone.0, &state.0.join("e2ee.json"), &mut e2ee, &client, false)
        .await
        .unwrap_err();
    assert!(refused.contains("trusted mode"), "{refused}");

    let (mut a, mut w, mut d) = (config(&pairing), config(&pairing), config(&pairing));
    let recording = |root: &Path, name: &str, body: &str| {
        write(root, ".type/settings.json", br#"{"transcription_mode":"server"}"#);
        write(root, &format!("_system/_recordings/{name}.m4a"), format!("audio {name}").as_bytes());
        write(
            root,
            &format!("_system/stream/{name}.md"),
            format!("---\nid: {name}-uuid\ntype: audio_recording\nrecording_audio_path: _system/_recordings/{name}.m4a\ntranscription_status: pending\n---\n\n{body}").as_bytes(),
        );
    };
    recording(&phone.0, "first", "");
    sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, false)
        .await
        .unwrap();

    // The relay's checkout: notes without the audio archive.
    let worker_root = worker.0.join("notes");
    fs::create_dir_all(&worker_root).unwrap();
    sync_folder(&worker_root, &state.0.join("w.json"), &mut w, &client, false)
        .await
        .unwrap();
    let journal = worker.0.join("transcriptions.json");
    let run = |steps| {
        // The worker runs this on a plain thread; reqwest blocking needs one.
        tokio::task::block_in_place(|| {
            let (base, mock) = serve(steps);
            let report = ServerTranscriber::with_session(
                worker_root.clone(),
                journal.clone(),
                AssemblySession::mock(&base, 3),
            )
            .run()
            .unwrap();
            mock.join().unwrap();
            report
        })
    };
    let report = run(vec![]);
    assert_eq!(report.missing_audio, vec!["_system/_recordings/first.m4a".to_string()]);
    let fetched = fetch_audio(&worker_root, &w, &client, &report.missing_audio).await.unwrap();
    assert_eq!(fetched, report.missing_audio);
    let completed = |id: &'static str, text: &'static str| {
        vec![
            step("POST /upload ", 200, r#"{"upload_url":"https://fixture.invalid/a"}"#),
            step("POST /transcript ", 200, format!(r#"{{"id":"{id}","status":"queued"}}"#)),
            step("GET /transcript/", 200, format!(r#"{{"id":"{id}","status":"completed","text":"{text}"}}"#)),
        ]
    };
    assert!(run(completed("t1", "first words")).changed());
    sync_folder(&worker_root, &state.0.join("w.json"), &mut w, &client, false)
        .await
        .unwrap();

    // The desktop was off the whole time; it and the phone both receive it.
    assert!(sync_folder(&desktop.0, &state.0.join("d.json"), &mut d, &client, true)
        .await
        .unwrap());
    let body = |root: &Path, name: &str| {
        crate::parse_note_front_matter(
            &fs::read_to_string(root.join(format!("_system/stream/{name}.md"))).unwrap(),
        )
    };
    let (front, text) = body(&desktop.0, "first");
    assert_eq!((front.transcription_status.as_deref(), text.as_str()), (Some("completed"), "first words\n"));
    assert!(sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, false)
        .await
        .unwrap());
    assert_eq!(body(&phone.0, "first").1, "first words\n");

    // The phone types into a second take while the relay transcribes it.
    recording(&phone.0, "second", "");
    sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, false)
        .await
        .unwrap();
    sync_folder(&worker_root, &state.0.join("w.json"), &mut w, &client, false)
        .await
        .unwrap();
    let missing = run(vec![]).missing_audio;
    fetch_audio(&worker_root, &w, &client, &missing).await.unwrap();
    write(
        &phone.0,
        "_system/stream/second.md",
        b"---\nid: second-uuid\ntype: audio_recording\nrecording_audio_path: _system/_recordings/second.m4a\ntranscription_status: pending\n---\n\ntyped meanwhile\n",
    );
    assert!(run(completed("t2", "second words")).changed());
    sync_folder(&worker_root, &state.0.join("w.json"), &mut w, &client, false)
        .await
        .unwrap();
    sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, false)
        .await
        .unwrap();
    // Git keeps the phone's copy and the relay's as a conflict sibling.
    assert_eq!(body(&phone.0, "second").1, "typed meanwhile\n");
    let sibling = fs::read_dir(phone.0.join("_system/stream"))
        .unwrap()
        .filter_map(|e| e.ok())
        .find(|e| e.file_name().to_string_lossy().contains("conflict"))
        .expect("conflict sibling");
    assert!(fs::read_to_string(sibling.path()).unwrap().contains("second words"));
    // The relay's next pass re-applies the kept transcript, without a request.
    sync_folder(&worker_root, &state.0.join("w.json"), &mut w, &client, false)
        .await
        .unwrap();
    assert!(run(vec![]).changed());
    sync_folder(&worker_root, &state.0.join("w.json"), &mut w, &client, false)
        .await
        .unwrap();
    sync_folder(&phone.0, &state.0.join("a.json"), &mut a, &client, false)
        .await
        .unwrap();
    let (front, text) = body(&phone.0, "second");
    assert_eq!(front.transcription_status.as_deref(), Some("completed"));
    assert_eq!(text, "typed meanwhile\n\nsecond words\n");
    drop(client);

    // A trusted pairing refuses an end-to-end relay.
    let plain_root = Temp::new();
    let plain = endpoint().await;
    let plain_token = random_secret();
    let plain_router = Router::builder(plain)
        .accept(ALPN, MailboxProtocol::new(Store::load(&plain_root.0, &plain_token, 1_000_000).unwrap()))
        .spawn();
    let plain_client = Client::connect_addr(&local, plain_router.endpoint().addr(), &plain_token)
        .await
        .unwrap();
    let mut t = config(&Pairing { token: plain_token, ..pairing.clone() });
    let refused = sync_folder(&desktop.0, &state.0.join("t.json"), &mut t, &plain_client, true)
        .await
        .unwrap_err();
    assert!(refused.contains("end-to-end"), "{refused}");
    drop(plain_client);
    plain_router.shutdown().await.unwrap();
    local.close().await;
    router.shutdown().await.unwrap();
}

#[test]
fn trusted_codes_pair_every_device_and_export_with_their_own_prefix() {
    let code = type_sync_peer::encode_trusted_code(&TrustedCode {
        endpoint: iroh::SecretKey::from_bytes(&[7; 32]).public().to_string(),
        token: random_secret(),
        vault: digest(b"v"),
        key: random_secret(),
    })
    .unwrap();
    let (pairing, create) = parse_pairing(&code).unwrap();
    assert!(pairing.trusted && !create);
    // A plain device code cannot smuggle the trusted flag.
    let forged = format!(
        "{PAIR_PREFIX}{}",
        URL_SAFE_NO_PAD.encode(serde_json::to_vec(&pairing).unwrap())
    );
    assert!(parse_pairing(&forged).is_err());
}
