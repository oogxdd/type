use iroh::{endpoint::presets, protocol::Router, Endpoint, SecretKey};
use std::path::PathBuf;
use type_sync_peer::{
    atomic_write, decode_secret, digest, err, random_secret, MailboxProtocol, PeerConfig, Store,
    TrustedVault, ALPN,
};

const USAGE: &str = "Usage: type-sync-peer init [--trusted] <data-directory>\n       type-sync-peer serve <data-directory>";

#[tokio::main]
async fn main() {
    if let Err(error) = run().await {
        eprintln!("{error}");
        std::process::exit(1);
    }
}
async fn run() -> Result<(), String> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let (command, trusted, directory) = match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["init", "--trusted", dir] => ("init", true, dir),
        ["init", dir] => ("init", false, dir),
        ["serve", dir] => ("serve", false, dir),
        _ => return Err(USAGE.into()),
    };
    let root = PathBuf::from(directory);
    let config_path = root.join("peer.json");
    if command == "init" && !config_path.try_exists().map_err(err)? {
        std::fs::create_dir_all(&root).map_err(err)?;
        let lock = std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .open(root.join("peer.lock"))
            .map_err(err)?;
        lock.try_lock()
            .map_err(|_| "Another process owns this directory")?;
        if config_path.try_exists().map_err(err)? {
            return Err("Peer was initialized concurrently. Run init again.".into());
        }
        if root.join("head.json").try_exists().map_err(err)?
            || root.join("objects").try_exists().map_err(err)?
        {
            return Err(
                "Existing store has no peer.json. Restore the original configuration.".into(),
            );
        }
        atomic_write(
            &config_path,
            &serde_json::to_vec(&PeerConfig {
                endpoint_secret: random_secret(),
                access_token: random_secret(),
                quota_bytes: 10 * 1024 * 1024 * 1024,
                // The server generates its own vault key. An existing
                // end-to-end key is never copied here.
                trusted: trusted.then(|| TrustedVault {
                    vault: digest(random_secret().as_bytes()),
                    key: random_secret(),
                }),
            })
            .map_err(err)?,
        )?;
    }
    let config = PeerConfig::load(&root)?;
    if command == "init" {
        match (trusted, config.trusted.is_some()) {
            (true, false) => {
                return Err("This peer is end-to-end encrypted. Use a new data directory for a trusted relay.".into())
            }
            (false, true) => eprintln!(
                "Trusted relay: the server keeps the vault key and can read this library."
            ),
            _ => {}
        }
        println!("{}", config.setup_code()?);
        return Ok(());
    }
    let secret = SecretKey::from_bytes(&decode_secret(&config.endpoint_secret)?);
    let store = Store::load(&root, &config.access_token, config.quota_bytes)?
        .with_trusted_vault(config.trusted.as_ref().map(|t| t.vault.clone()));
    let endpoint = Endpoint::builder(presets::N0)
        .secret_key(secret)
        .bind()
        .await
        .map_err(err)?;
    eprintln!(
        "Type sync peer ({}): {}",
        if config.trusted.is_some() { "trusted" } else { "end-to-end encrypted" },
        endpoint.id()
    );
    let mut protocol = MailboxProtocol::new(store);
    let mut http = None;
    match (std::env::var("TYPE_RELAY_HTTPS_UPLOAD_URL").ok(), std::env::var("TYPE_RELAY_HTTP_PORT").ok()) {
        (Some(url), Some(port)) => {
            let port: u16 = port.parse().map_err(err)?;
            let listener = tokio::net::TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, port)).await.map_err(err)?;
            if port == 0 || !url.starts_with("https://")
                || !url.ends_with(type_sync_peer::background::BACKGROUND_UPLOAD_PATH)
            {
                return Err("Configure a fixed local port and an HTTPS background publication URL".into());
            }
            protocol = protocol.with_upload_url(url);
            http = Some(tokio::spawn(type_sync_peer::background::serve(listener, protocol.clone())));
        }
        (None, None) => {}
        _ => return Err("Configure both TYPE_RELAY_HTTPS_UPLOAD_URL and TYPE_RELAY_HTTP_PORT".into()),
    }
    let router = Router::builder(endpoint)
        .accept(ALPN, protocol)
        .spawn();
    #[cfg(unix)]
    {
        let mut terminate =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
                .map_err(err)?;
        tokio::select! { _ = tokio::signal::ctrl_c() => {}, _ = terminate.recv() => {} }
    }
    #[cfg(not(unix))]
    tokio::signal::ctrl_c().await.map_err(err)?;
    if let Some(http) = http { http.abort(); }
    router.shutdown().await.map_err(err)
}
