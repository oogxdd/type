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
