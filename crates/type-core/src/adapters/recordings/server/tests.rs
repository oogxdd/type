use super::super::assembly::mock::{serve, step};
use super::*;

struct Fixture {
    dir: PathBuf,
    root: PathBuf,
    note: PathBuf,
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

/// A synthetic library in `server` mode with one pending recording.
fn fixture(mode: &str, front: &str, body: &str) -> Fixture {
    let dir = std::env::temp_dir().join(format!("type-relay-stt-{}", uuid::Uuid::now_v7()));
    let root = dir.join("notes");
    fs::create_dir_all(root.join("_system/stream")).unwrap();
    fs::create_dir_all(root.join("_system/_recordings")).unwrap();
    fs::create_dir_all(root.join(".type")).unwrap();
    crate::ensure_security_unlocked_for_app(&crate::AppEnv::new(dir.join("app"))).unwrap();
    fs::write(
        root.join(".type/settings.json"),
        format!(r#"{{"transcription_mode":"{mode}"}}"#),
    )
    .unwrap();
    fs::write(root.join("_system/_recordings/take.m4a"), b"synthetic audio").unwrap();
    let note = root.join("_system/stream/take.md");
    fs::write(
        &note,
        format!("---\nid: note-uuid\ntype: audio_recording\nfuture_field: kept\nrecording_audio_path: _system/_recordings/take.m4a\n{front}---\n\n{body}"),
    )
    .unwrap();
    Fixture { dir, root, note }
}

fn transcriber(f: &Fixture, base: &str) -> ServerTranscriber {
    ServerTranscriber::with_session(
        f.root.clone(),
        f.dir.join("state/transcriptions.json"),
        AssemblySession::mock(base, 3),
    )
}

fn submit_and_complete(id: &'static str, text: &str) -> Vec<super::super::assembly::mock::Step> {
    vec![
        step("POST /upload ", 200, r#"{"upload_url":"https://fixture.invalid/a"}"#),
        step("POST /transcript ", 200, format!(r#"{{"id":"{id}","status":"queued"}}"#)),
        step(
            if id == "t1" { "GET /transcript/t1 " } else { "GET /transcript/" },
            200,
            format!(r#"{{"id":"{id}","status":"completed","text":"{text}"}}"#),
        ),
    ]
}

/// A pass that must not contact the provider: an unexpected request would
/// be refused by the closed mock and show up as a job waiting to retry.
fn idle_run(f: &Fixture) -> ServerPassReport {
    let (base, idle) = serve(vec![]);
    let report = transcriber(f, &base).run().unwrap();
    assert!(idle.join().unwrap().is_empty());
    assert_eq!((report.waiting, report.failed.len()), (0, 0), "{report:?}");
    report
}

fn meta(f: &Fixture) -> (crate::NoteFrontMatter, String) {
    parse_note_front_matter(&fs::read_to_string(&f.note).unwrap())
}

#[test]
fn server_mode_transcribes_into_the_original_note_and_keeps_typed_text() {
    let f = fixture("server", "transcription_status: pending\n", "typed on the phone\n");
    let (base, mock) = serve(submit_and_complete("t1", "spoken words"));
    let report = transcriber(&f, &base).run().unwrap();
    assert!(report.enabled && report.changed());
    assert_eq!(report.completed, vec!["_system/stream/take.md".to_string()]);
    mock.join().unwrap();
    let (front, body) = meta(&f);
    assert_eq!(front.transcription_status.as_deref(), Some("completed"));
    assert_eq!(front.transcription_id.as_deref(), Some("t1"));
    assert_eq!(body, "typed on the phone\n\nspoken words\n");
    let raw = fs::read_to_string(&f.note).unwrap();
    assert!(raw.contains("future_field: kept"), "{raw}");
    // Provider JSON is kept beside the audio, as on the desktop.
    assert!(super::super::transcript_json_paths(&f.root.join("_system/_recordings/take.m4a"))
        .assemblyai
        .is_file());
    // Nothing is sent again on the next pass.
    assert!(!idle_run(&f).changed());
}

#[test]
fn other_modes_never_send_audio() {
    for mode in ["desktop", "assemblyai", "off", "native"] {
        let f = fixture(mode, "transcription_status: pending\n", "");
        let report = idle_run(&f);
        assert!(!report.enabled && !report.changed());
        assert_eq!(meta(&f).0.transcription_status.as_deref(), Some("pending"));
    }
    // An unset mode falls back to the legacy phone setting, never the server.
    let f = fixture("server", "transcription_status: pending\n", "");
    fs::write(f.root.join(".type/settings.json"), "{}").unwrap();
    assert!(!idle_run(&f).enabled);
}

#[test]
fn a_restart_polls_the_submitted_job_instead_of_uploading_again() {
    let f = fixture("server", "transcription_status: pending\n", "");
    let (base, mock) = serve(vec![
        step("POST /upload ", 200, r#"{"upload_url":"https://fixture.invalid/a"}"#),
        step("POST /transcript ", 200, r#"{"id":"t1","status":"queued"}"#),
        step("GET /transcript/t1 ", 503, "unavailable"),
    ]);
    let report = transcriber(&f, &base).run().unwrap();
    mock.join().unwrap();
    assert_eq!((report.waiting, report.changed()), (1, false));
    assert!(report.next_retry_ms.is_some());
    // Devices keep seeing a plain pending recording meanwhile.
    assert_eq!(meta(&f).0.transcription_status.as_deref(), Some("pending"));
    // A new process, after the back-off: only the poll is repeated.
    let journal = f.dir.join("state/transcriptions.json");
    let mut saved: serde_json::Value = serde_json::from_slice(&fs::read(&journal).unwrap()).unwrap();
    saved["jobs"]["note-uuid"]["retry_at_ms"] = 0.into();
    fs::write(&journal, serde_json::to_vec(&saved).unwrap()).unwrap();
    let (base, mock) = serve(vec![step(
        "GET /transcript/t1 ",
        200,
        r#"{"id":"t1","status":"completed","text":"after restart"}"#,
    )]);
    assert!(transcriber(&f, &base).run().unwrap().changed());
    mock.join().unwrap();
    assert_eq!(meta(&f).1, "after restart\n");
}

#[test]
fn a_kept_transcript_is_reapplied_and_replaced_audio_starts_over() {
    let f = fixture("server", "transcription_status: pending\n", "");
    let (base, mock) = serve(submit_and_complete("t1", "first take"));
    transcriber(&f, &base).run().unwrap();
    mock.join().unwrap();
    // A merge brought back an older pending copy of the note.
    fs::write(
        &f.note,
        "---\nid: note-uuid\ntype: audio_recording\nrecording_audio_path: _system/_recordings/take.m4a\ntranscription_status: pending\n---\n\n",
    )
    .unwrap();
    assert!(idle_run(&f).changed(), "re-applied without a provider request");
    assert_eq!(meta(&f).1, "first take\n");
    // The audio is replaced under the same note: a new job.
    fs::write(f.root.join("_system/_recordings/take.m4a"), b"another take").unwrap();
    let raw = fs::read_to_string(&f.note).unwrap().replace("completed", "pending");
    fs::write(&f.note, raw).unwrap();
    let (base, mock) = serve(submit_and_complete("t2", "second take"));
    assert!(transcriber(&f, &base).run().unwrap().changed());
    let requests = mock.join().unwrap();
    assert_eq!(requests[0].1, b"another take");
    assert!(meta(&f).1.ends_with("second take\n"));
}

#[test]
fn a_deleted_note_is_not_recreated_and_refusals_are_reported() {
    let f = fixture("server", "transcription_status: pending\n", "");
    let (base, mock) = serve(vec![
        step("POST /upload ", 200, r#"{"upload_url":"https://fixture.invalid/a"}"#),
        step("POST /transcript ", 200, r#"{"id":"t1","status":"queued"}"#),
        step("GET /transcript/t1 ", 503, "unavailable"),
    ]);
    transcriber(&f, &base).run().unwrap();
    mock.join().unwrap();
    fs::remove_file(&f.note).unwrap();
    assert!(!idle_run(&f).changed());
    assert!(!f.note.exists());

    let f = fixture("server", "transcription_status: pending\n", "");
    let (base, mock) = serve(vec![step("POST /upload ", 401, r#"{"error":"bad key"}"#)]);
    let report = transcriber(&f, &base).run().unwrap();
    mock.join().unwrap();
    assert_eq!(report.failed.len(), 1);
    let (front, _) = meta(&f);
    assert_eq!(front.transcription_status.as_deref(), Some("failed"));
    assert!(front.transcription_error.unwrap().starts_with("Relay:"));
    // A failed note stays terminal until a device asks again.
    assert!(!idle_run(&f).changed());
}

#[test]
fn missing_audio_is_reported_and_completed_or_phone_jobs_are_left_alone() {
    let f = fixture("server", "transcription_status: pending\n", "");
    fs::remove_file(f.root.join("_system/_recordings/take.m4a")).unwrap();
    let report = idle_run(&f);
    assert_eq!(report.missing_audio, vec!["_system/_recordings/take.m4a".to_string()]);

    let now = now_ms().unwrap();
    for front in [
        "transcription_status: completed\n".to_string(),
        format!("transcription_status: processing\ntranscription_id: phone\ntranscription_updated_ms: {now}\n"),
    ] {
        let f = fixture("server", &front, "");
        assert!(!idle_run(&f).changed());
    }
}

#[test]
fn the_journal_never_lives_in_the_notes_folder() {
    let f = fixture("server", "", "");
    assert!(ServerTranscriber::new(f.root.clone(), f.root.join(".type/j.json"), "k").is_err());
    assert!(ServerTranscriber::new(f.root.clone(), f.dir.join("j.json"), " ").is_err());
}
