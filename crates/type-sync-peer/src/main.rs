use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use iroh::{endpoint::presets, protocol::Router, Endpoint, SecretKey};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use type_sync_peer::{
    atomic_write, decode_secret, err, random_secret, MailboxProtocol, Store, ALPN,
};

#[derive(Serialize, Deserialize)]
struct Config {
    endpoint_secret: String,
    access_token: String,
    quota_bytes: u64,
}

#[tokio::main]
async fn main() {
    if let Err(error) = run().await {
        eprintln!("{error}");
        std::process::exit(1);
    }
}
async fn run() -> Result<(), String> {
    let args: Vec<_> = std::env::args().collect();
    if args.len() != 3 || !matches!(args[1].as_str(), "init" | "serve") {
        return Err("Usage: type-sync-peer <init|serve> <data-directory>".into());
    }
    let root = PathBuf::from(&args[2]);
    let config_path = root.join("peer.json");
    if args[1] == "init" && !config_path.try_exists().map_err(err)? {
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
            &serde_json::to_vec(&Config {
                endpoint_secret: random_secret(),
                access_token: random_secret(),
                quota_bytes: 10 * 1024 * 1024 * 1024,
            })
            .map_err(err)?,
        )?;
    }
    let config: Config =
        serde_json::from_slice(&std::fs::read(config_path).map_err(err)?).map_err(err)?;
    let secret = SecretKey::from_bytes(&decode_secret(&config.endpoint_secret)?);
    if args[1] == "init" {
        let invite = serde_json::json!({ "endpoint": secret.public().to_string(), "token": config.access_token });
        println!(
            "type-peer-server-v1:{}",
            URL_SAFE_NO_PAD.encode(serde_json::to_vec(&invite).map_err(err)?)
        );
        return Ok(());
    }
    let store = Store::load(&root, &config.access_token, config.quota_bytes)?;
    let endpoint = Endpoint::builder(presets::N0)
        .secret_key(secret)
        .bind()
        .await
        .map_err(err)?;
    eprintln!("Type encrypted sync peer: {}", endpoint.id());
    let mut protocol = MailboxProtocol::new(store);
    let mut http = None;
    match (
        std::env::var("TYPE_RELAY_HTTPS_UPLOAD_URL").ok(),
        std::env::var("TYPE_RELAY_HTTP_PORT").ok(),
    ) {
        (Some(url), Some(port)) => {
            let port: u16 = port.parse().map_err(err)?;
            let listener = tokio::net::TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, port))
                .await
                .map_err(err)?;
            if port == 0
                || !url.starts_with("https://")
                || !url.ends_with(type_sync_peer::background::BACKGROUND_UPLOAD_PATH)
            {
                return Err(
                    "Configure a fixed local port and an HTTPS background publication URL".into(),
                );
            }
            protocol = protocol.with_upload_url(url);
            http = Some(tokio::spawn(type_sync_peer::background::serve(
                listener,
                protocol.clone(),
            )));
        }
        (None, None) => {}
        _ => {
            return Err(
                "Configure both TYPE_RELAY_HTTPS_UPLOAD_URL and TYPE_RELAY_HTTP_PORT".into(),
            )
        }
    }
    let router = Router::builder(endpoint).accept(ALPN, protocol).spawn();
    #[cfg(unix)]
    {
        let mut terminate =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
                .map_err(err)?;
        tokio::select! { _ = tokio::signal::ctrl_c() => {}, _ = terminate.recv() => {} }
    }
    #[cfg(not(unix))]
    tokio::signal::ctrl_c().await.map_err(err)?;
    if let Some(http) = http {
        http.abort();
    }
    router.shutdown().await.map_err(err)
}
