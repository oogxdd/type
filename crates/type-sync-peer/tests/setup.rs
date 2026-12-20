use std::{fs, process::Command};
use type_sync_peer::random_secret;

#[test]
fn init_preserves_identity_and_refuses_to_replace_missing_credentials() {
    let root = std::env::temp_dir().join(format!("type-setup-{}", random_secret()));
    let init = || {
        Command::new(env!("CARGO_BIN_EXE_type-sync-peer"))
            .arg("init")
            .arg(&root)
            .output()
            .unwrap()
    };
    let first = init();
    assert!(first.status.success());
    assert!(first.stdout.starts_with(b"type-peer-server-v1:"));
    let again = init();
    assert!(again.status.success() && first.stdout == again.stdout);
    let config = root.join("peer.json");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            fs::metadata(&config).unwrap().permissions().mode() & 0o777,
            0o600
        );
    }
    fs::create_dir(root.join("objects")).unwrap();
    fs::remove_file(&config).unwrap();
    assert!(!init().status.success());
    assert!(!config.exists());
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn trusted_init_generates_a_server_key_and_never_converts_an_encrypted_peer() {
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_type-sync-peer"))
            .args(args)
            .output()
            .unwrap()
    };
    let trusted = std::env::temp_dir().join(format!("type-trusted-{}", random_secret()));
    let path = trusted.to_str().unwrap();
    let first = run(&["init", "--trusted", path]);
    assert!(first.status.success());
    let code = String::from_utf8(first.stdout.clone()).unwrap();
    let decoded = type_sync_peer::decode_trusted_code(code.trim()).unwrap();
    let config = type_sync_peer::PeerConfig::load(&trusted).unwrap();
    let vault = config.trusted.clone().unwrap();
    assert_eq!((decoded.vault, decoded.key), (vault.vault, vault.key));
    assert_eq!(decoded.endpoint, config.endpoint_id().unwrap().to_string());
    // Repeating init prints the same code, with or without the flag.
    assert_eq!(run(&["init", "--trusted", path]).stdout, first.stdout);
    assert_eq!(run(&["init", path]).stdout, first.stdout);

    let encrypted = std::env::temp_dir().join(format!("type-e2ee-{}", random_secret()));
    let path = encrypted.to_str().unwrap();
    assert!(run(&["init", path]).status.success());
    let refused = run(&["init", "--trusted", path]);
    assert!(!refused.status.success());
    assert!(type_sync_peer::PeerConfig::load(&encrypted)
        .unwrap()
        .trusted
        .is_none());
    assert!(!run(&["init", "--bogus", path]).status.success());
    fs::remove_dir_all(trusted).unwrap();
    fs::remove_dir_all(encrypted).unwrap();
}
