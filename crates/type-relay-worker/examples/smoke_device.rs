//! Manual smoke test: a synthetic device that pairs with a trusted relay.
//! `smoke_device <code> <state-dir> record|sync|show`. Never use real notes.
use type_core::{
    adapters::mailbox_sync::MailboxAdapter, domain::mailbox_sync::MailboxAction,
    ports::mailbox_sync::MailboxGateway, AppEnv,
};

fn main() -> Result<(), String> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let [code, state, command] = &args[..] else {
        return Err("smoke_device <code> <state-dir> record|sync|show".into());
    };
    let state = std::path::PathBuf::from(state);
    let root = state.join("notes");
    std::fs::create_dir_all(root.join("_system/_recordings")).map_err(|e| e.to_string())?;
    let adapter = MailboxAdapter::for_root(AppEnv::new(state.join("app")), root.clone());
    if !adapter.execute(MailboxAction::Status)?.configured {
        let status = adapter.execute(MailboxAction::Configure { secret_code: code.clone() })?;
        println!("paired, trusted={}", status.trusted);
    }
    match command.as_str() {
        "record" => {
            std::fs::create_dir_all(root.join(".type")).map_err(|e| e.to_string())?;
            std::fs::create_dir_all(root.join("_system/stream")).map_err(|e| e.to_string())?;
            std::fs::write(root.join(".type/settings.json"), r#"{"transcription_mode":"server"}"#)
                .map_err(|e| e.to_string())?;
            std::fs::write(root.join("_system/_recordings/smoke.m4a"), b"synthetic smoke audio")
                .map_err(|e| e.to_string())?;
            std::fs::write(
                root.join("_system/stream/smoke.md"),
                "---\nid: smoke-uuid\ntype: audio_recording\nrecording_audio_path: _system/_recordings/smoke.m4a\ntranscription_status: pending\n---\n\n",
            )
            .map_err(|e| e.to_string())?;
            let status = adapter.execute(MailboxAction::BackgroundSync)?;
            println!("published revision {}", status.revision);
        }
        "sync" => println!("revision {}", adapter.execute(MailboxAction::Sync)?.revision),
        _ => {}
    }
    print!(
        "{}",
        std::fs::read_to_string(root.join("_system/stream/smoke.md")).unwrap_or_default()
    );
    Ok(())
}
