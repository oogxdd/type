use super::{Backend, TypeApp, View, vim};
use gpui_kit::test::TestWindowExt;
use gpui_kit::{
    AnyWindowHandle, AppContext, Bounds, Entity, Focusable, TestAppContext, VisualTestContext,
    WindowBounds, WindowOptions, point, px, size,
};
use type_core::{AppEnv, STREAM_FOLDER};

#[gpui_kit::test]
fn writing_timer_creates_editable_note_and_finishes_without_losing_text(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        window.right_click("new", cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.within("popup-menu").click(0usize, cx);
        assert_eq!(
            app.read(cx)
                .modal
                .as_ref()
                .unwrap()
                .input
                .read(cx)
                .value()
                .as_ref(),
            "15"
        );
    })
    .unwrap();
    press(cx, window, "enter");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let app = app.read(cx);
        assert!(app.modal.is_none());
        assert!(app.writing.is_some());
        assert!(window.try_find("new").is_none());
        assert!(window.try_find("end-writing").is_some());
        assert_eq!(app.vim.mode, vim::Mode::Insert);
        assert!(!app.preview);
        let editor = app.notes[&app.active].editor.as_ref().unwrap();
        assert!(editor.focus_handle(cx).is_focused(window));
    })
    .unwrap();
    cx.simulate_input(window, "Разгружаю мысли 🧠");
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.writing.as_mut().unwrap().deadline = std::time::Instant::now();
            app.tick_writing(cx);
            assert_eq!(app.writing.as_ref().unwrap().seconds, 0);
            app.flush(false, cx).unwrap();
            let text = app.notes[&app.active]
                .editor
                .as_ref()
                .unwrap()
                .read(cx)
                .value();
            assert_eq!(text.as_ref(), "Разгружаю мысли 🧠");
            assert!(
                std::fs::read_to_string(f.0.root.join(app.active.as_str()))
                    .unwrap()
                    .contains("Разгружаю мысли 🧠")
            );
        });
        window.render_frame(cx);
        window.click("end-writing", cx);
        window.render_frame(cx);
        assert!(app.read(cx).writing.is_none());
        assert!(window.try_find("new").is_some());
    })
    .unwrap();
}

#[gpui_kit::test]
fn writing_duration_validation_and_slash_palette_line_numbers(cx: &mut TestAppContext) {
    use super::commands::{Choice, ModalKind};
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            let before = app.active.clone();
            for value in ["0", "-1", "181", "1.5", "no"] {
                app.show_modal(ModalKind::Writing, value, window, cx);
                app.submit_modal(window, cx);
                assert!(app.error.is_some());
                assert!(app.writing.is_none());
                assert_eq!(app.active, before);
                assert!(app.modal.is_some());
            }
            app.close_modal(window, cx);
            app.prefs.line_numbers = true;
            app.execute(Choice::New, window, cx);
        });
    })
    .unwrap();
    press(cx, window, "cmd-/");
    assert!(cx.update(|cx| app.read(cx).modal.is_some()));
    cx.simulate_input(window, "Toggle line numbers");
    cx.run_until_parked();
    press(cx, window, "enter");
    cx.update_window(window, |_, _, cx| {
        assert!(!app.read(cx).prefs.line_numbers);
        let prefs = super::Preferences::load(&f.0.env);
        assert!(!prefs.line_numbers);
        assert!(app.read(cx).modal.is_none());
    })
    .unwrap();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.prefs.sidebar = false;
            app.show_modal(ModalKind::Writing, "1", window, cx);
            app.submit_modal(window, cx);
            assert_eq!(app.writing.as_ref().unwrap().seconds, 60);
            app.execute(Choice::EndWriting, window, cx);
            assert!(!app.prefs.sidebar);
            // Navigating to a different note ends the session.
            app.show_modal(ModalKind::Writing, "15", window, cx);
            app.submit_modal(window, cx);
            app.new_note(window, cx);
            app.tick_writing(cx);
            assert!(app.writing.is_none());
        });
    })
    .unwrap();
}

struct Fixture(Backend);
impl Fixture {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!(
            "type-gpui-ui-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        Self(Backend::new(AppEnv::new(dir)).unwrap())
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0.env.app_data_dir);
    }
}
fn launch(f: &Fixture, cx: &mut TestAppContext) -> (AnyWindowHandle, Entity<TypeApp>) {
    launch_sized(f, cx, size(px(1150.), px(780.)))
}

fn launch_sized(
    f: &Fixture,
    cx: &mut TestAppContext,
    window_size: gpui_kit::Size<gpui_kit::Pixels>,
) -> (AnyWindowHandle, Entity<TypeApp>) {
    cx.update(gpui_kit::init);
    let env = f.0.env.clone();
    let result = cx.update(|cx| {
        gpui_kit::open_window(
            WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(Bounds::new(
                    point(px(0.), px(0.)),
                    window_size,
                ))),
                ..super::TitleBar::window_options()
            },
            cx,
            |window, cx| cx.new(|cx| TypeApp::new(env, window, cx)),
        )
        .unwrap()
    });
    cx.run_until_parked();
    cx.update_window(result.0, |_, window, cx| window.render_frame(cx))
        .unwrap();
    result
}

fn press(cx: &mut TestAppContext, window: AnyWindowHandle, keys: &str) {
    for key in keys.split(' ') {
        cx.update_window(window, |_, window, cx| window.press(key, cx))
            .unwrap();
        cx.run_until_parked();
    }
}

fn synthetic_recording(f: &Fixture) -> type_core::RecordingWriteResult {
    use type_core::*;
    let mut bytes = std::io::Cursor::new(Vec::new());
    let mut writer = hound::WavWriter::new(
        &mut bytes,
        hound::WavSpec {
            channels: 1,
            sample_rate: 8000,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        },
    )
    .unwrap();
    for _ in 0..(22 * 8000) {
        writer.write_sample(0i16).unwrap();
    }
    writer.finalize().unwrap();
    application::recordings::RecordingsUseCases::new(RecordingsAdapter::new(f.0.env.clone()))
        .save(SaveRecordingArgs {
            audio_base64: BASE64.encode(bytes.into_inner()),
            mime_type: Some("audio/wav".into()),
            folder_path: None,
            file_name_format: NoteFileNameFormat::UtcTimestampSlug,
        })
        .unwrap()
}

#[gpui_kit::test]
fn manual_assembly_selection_preserves_default_and_persists_replace_option(
    cx: &mut TestAppContext,
) {
    use super::{commands::Choice, preferences::Preferences, settings::Section};
    let f = Fixture::new();
    std::fs::create_dir_all(f.0.root.join(".type")).unwrap();
    std::fs::write(
        f.0.root.join(".type/settings.json"),
        r#"{"transcription_mode":"off"}"#,
    )
    .unwrap();
    let recording = synthetic_recording(&f);
    let (window, app) = launch_sized(&f, cx, size(px(1150.), px(1600.)));
    cx.update_window(window, |_, window, cx| {
        let microphone = window
            .find(gpui_kit::SharedString::from(format!(
                "nav-audio-{}",
                recording.note_path
            )))
            .bounds();
        let row = window
            .find(gpui_kit::SharedString::from(format!(
                "nav-row-{}",
                recording.note_path
            )))
            .bounds();
        assert_eq!(microphone.size.width, px(14.));
        assert!(microphone.left() > row.left() + row.size.width / 2.);
        app.update(cx, |app, cx| {
            app.execute(Choice::Settings, window, cx);
            app.settings_section = Section::Transcription;
        });
        window.render_frame(cx);
        assert!(window.try_find("manual-assembly-transcribe").is_none());
        window.within("recording-tabs").click(1usize, cx);
        window.render_frame(cx);
        window.click(
            gpui_kit::SharedString::from(format!("manual-recording-{}", recording.note_path)),
            cx,
        );
        app.update(cx, |app, cx| {
            assert_eq!(
                app.selected_recording().unwrap().note_path,
                recording.note_path
            );
            assert!(
                app.assembly_recording_args()
                    .err()
                    .unwrap()
                    .contains("API key")
            );
            // Only inspect the request: never upload a fixture to a real endpoint.
            app.profiles.app_config.assemblyai_api_key = "synthetic".into();
            let args = app.assembly_recording_args().unwrap();
            assert_eq!(args.provider.as_deref(), Some("assemblyai"));
            assert_eq!(args.note_path, recording.note_path);
            assert!(args.replace_note_body);
            assert_eq!(app.profiles.app_config.transcription_provider, "whisper");
        });
        window.click("assembly-replace-note-text", cx);
        app.update(cx, |app, cx| {
            assert!(!app.assembly_recording_args().unwrap().replace_note_body);
            assert!(!Preferences::load(&app.backend.env).assembly_replace_note_body);
            app.recordings.as_mut().unwrap().recordings[0].is_processing = true;
            assert!(
                app.assembly_recording_args()
                    .err()
                    .unwrap()
                    .contains("already")
            );
            app.recordings.as_mut().unwrap().recordings[0].is_processing = false;
            app.recordings.as_mut().unwrap().recordings[0].audio_path = None;
            assert!(
                app.assembly_recording_args()
                    .err()
                    .unwrap()
                    .contains("unavailable")
            );
            app.reload_profiles().unwrap();
            assert!(app.transcription_selection.is_none());
            cx.notify();
        });
    })
    .unwrap();
    assert_eq!(
        f.0.profiles()
            .list()
            .unwrap()
            .app_config
            .transcription_provider,
        "whisper"
    );
}

#[gpui_kit::test]
fn transcription_settings_refresh_when_an_ordinary_folder_is_open(cx: &mut TestAppContext) {
    use super::{commands::Choice, settings::Section};
    let f = Fixture::new();
    std::fs::create_dir_all(f.0.root.join(".type")).unwrap();
    std::fs::write(
        f.0.root.join(".type/settings.json"),
        r#"{"transcription_mode":"off"}"#,
    )
    .unwrap();
    let recording = synthetic_recording(&f);
    let folder = f.0.env.app_data_dir.join("ordinary-folder");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join("note.txt"), "ordinary file").unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_folder_path(&folder, window, cx);
            app.execute(Choice::Settings, window, cx);
            app.settings_section = Section::Transcription;
            app.recordings = None;
            app.refresh(window, cx);
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        assert!(app.read(cx).settings);
        assert!(app.read(cx).active_folder.is_some());
        assert!(
            app.read(cx)
                .recordings
                .as_ref()
                .unwrap()
                .recordings
                .iter()
                .any(|item| item.note_path == recording.note_path)
        );
    })
    .unwrap();
}

#[cfg(target_os = "macos")]
#[gpui_kit::test]
fn recording_player_seeks_and_stops_on_navigation_and_missing_audio(cx: &mut TestAppContext) {
    let f = Fixture::new();
    std::fs::create_dir_all(f.0.root.join(".type")).unwrap();
    std::fs::write(
        f.0.root.join(".type/settings.json"),
        r#"{"transcription_mode":"off"}"#,
    )
    .unwrap();
    let recording = synthetic_recording(&f);
    let text =
        f.0.create(STREAM_FOLDER, "An ordinary note".into(), None)
            .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(recording.note_path.clone().into(), true, window, cx)
        });
        window.render_frame(cx);
        assert!(window.find("recording-panel").bounds().size.height > px(0.));
        assert!(
            app.read(cx).playback.is_none(),
            "Opening a note must not load or autoplay audio"
        );
        window.click("audio-forward", cx);
        let player = &app.read(cx).playback.as_ref().unwrap().player;
        assert!((player.duration() - 22.).abs() < 0.1);
        assert!((player.position() - 10.).abs() < 0.1);
        assert!(!player.playing());
        window.click("audio-toggle", cx);
        assert!(
            app.read(cx).playback.as_ref().unwrap().player.playing(),
            "Playback error: {:?}",
            app.read(cx).playback_error
        );
        window.click("audio-toggle", cx);
        assert!(!app.read(cx).playback.as_ref().unwrap().player.playing());
        window.click("audio-back", cx);
        assert!(app.read(cx).playback.as_ref().unwrap().player.position() < 0.1);
        app.update(cx, |app, cx| app.seek_playback(1000., cx));
        assert!(app.read(cx).playback.as_ref().unwrap().player.position() <= 22.);
        app.update(cx, |app, cx| {
            app.open_note(text.clone().into(), true, window, cx)
        });
        assert!(app.read(cx).playback.is_none());
        app.update(cx, |app, cx| {
            app.open_note(recording.note_path.clone().into(), true, window, cx);
            app.prepare_playback().unwrap();
            app.settings = true;
            app.reconcile_playback();
            assert!(app.playback.is_none());
            app.settings = false;
            app.prepare_playback().unwrap();
            app.locked = true;
            app.reconcile_playback();
            assert!(app.playback.is_none());
            assert!(app.prepare_playback().is_err());
            app.locked = false;
        });
    })
    .unwrap();
    std::fs::remove_file(f.0.root.join(&recording.audio_path)).unwrap();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.refresh(window, cx));
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click("audio-toggle", cx);
        assert!(app.read(cx).playback.is_none());
        assert!(
            app.read(cx)
                .recordings
                .as_ref()
                .unwrap()
                .recordings
                .iter()
                .find(|r| r.note_path == recording.note_path)
                .unwrap()
                .audio_path
                .is_none()
        );
    })
    .unwrap();
}

#[cfg(unix)]
#[test]
fn automatic_transcription_obeys_routing_and_completes_synthetic_work() {
    use std::os::unix::fs::PermissionsExt;
    use type_core::*;
    let f = Fixture::new();
    let settings = f.0.root.join(".type/settings.json");
    std::fs::create_dir_all(settings.parent().unwrap()).unwrap();
    let recording = synthetic_recording(&f);
    for mode in ["off", "native", "assemblyai", "server"] {
        std::fs::write(&settings, format!(r#"{{"transcription_mode":"{mode}"}}"#)).unwrap();
        assert!(!super::jobs::desktop_transcription_enabled(&f.0));
        super::jobs::processing_snapshot(&f.0, true);
        assert_eq!(
            f.0.notes()
                .unwrap()
                .get_note_meta(&recording.note_path)
                .unwrap()
                .transcription_status
                .as_deref(),
            Some("pending")
        );
    }
    std::fs::write(&settings, r#"{"mobile_auto_transcription_enabled":true}"#).unwrap();
    assert!(!super::jobs::desktop_transcription_enabled(&f.0));
    std::fs::write(&settings, r#"{"mobile_auto_transcription_enabled":false}"#).unwrap();
    assert!(
        super::jobs::desktop_transcription_enabled(&f.0),
        "Legacy routing with mobile processing disabled defaults to Desktop"
    );
    // A synthetic interpreter returns a deterministic transcript. No engine,
    // network, microphone, maintainer notes or model installation is used.
    let python = f.0.env.app_data_dir.join("whisper/env/bin/python3");
    std::fs::create_dir_all(python.parent().unwrap()).unwrap();
    std::fs::write(&python, "#!/bin/sh\ncat <<'JSON'\n{\"type\":\"result\",\"text\":\"Synthetic transcript\",\"words\":[]}\nJSON\n").unwrap();
    std::fs::set_permissions(&python, std::fs::Permissions::from_mode(0o755)).unwrap();
    std::fs::write(f.0.env.app_data_dir.join("whisper/.ready"), "fixture").unwrap();
    let mut config = load_app_config(&f.0.env.app_data_dir);
    config.transcription_provider = "unknown-provider".into();
    save_app_config(&f.0.env.app_data_dir, &config).unwrap();
    super::jobs::processing_snapshot(&f.0, false);
    assert_eq!(
        f.0.notes()
            .unwrap()
            .get_note_meta(&recording.note_path)
            .unwrap()
            .transcription_status
            .as_deref(),
        Some("pending")
    );
    super::jobs::processing_snapshot(&f.0, true);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while f
        .0
        .notes()
        .unwrap()
        .get_note_meta(&recording.note_path)
        .unwrap()
        .transcription_status
        .as_deref()
        != Some("completed")
    {
        assert!(
            std::time::Instant::now() < deadline,
            "Synthetic worker did not complete"
        );
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert_eq!(
        f.0.notes()
            .unwrap()
            .read_note(&recording.note_path)
            .unwrap(),
        "Synthetic transcript\n"
    );
    super::jobs::processing_snapshot(&f.0, true);
    assert_eq!(recording_queue_snapshot().in_flight, 0);
}

#[gpui_kit::test]
fn phone_sync_restore_respects_preference_and_lock_and_reports_failure(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    let preference = f.0.env.app_data_dir.join("direct-sync-enabled");
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.restore_phone_sync(window, cx);
            assert!(app.sync_start_task.is_none());
            assert!(!app.busy);
            std::fs::write(&preference, "enabled\n").unwrap();
            app.locked = true;
            app.restore_phone_sync(window, cx);
            assert!(app.sync_start_task.is_none());
            app.locked = false;
            // An unavailable synthetic root fails before binding any network port.
            std::fs::remove_dir_all(&f.0.root).unwrap();
            std::fs::write(&f.0.root, "unavailable folder").unwrap();
            app.restore_phone_sync(window, cx);
            assert!(app.sync_start_task.is_some());
            assert!(app.busy);
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert!(app.sync_start_task.is_none());
        assert!(!app.busy);
        assert!(
            app.error
                .as_ref()
                .unwrap()
                .starts_with("Phone sync could not start:")
        );
        assert!(type_core::local_sync_auto_start_enabled(&f.0.env));
    })
    .unwrap();
}

#[gpui_kit::test]
fn quitting_preserves_phone_sync_auto_start(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    std::fs::write(
        f.0.env.app_data_dir.join("direct-sync-enabled"),
        "enabled\n",
    )
    .unwrap();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.on_quit(&super::Quit, window, cx));
    })
    .unwrap();
    cx.run_until_parked();
    assert!(type_core::local_sync_auto_start_enabled(&f.0.env));
}

#[gpui_kit::test]
fn updates_flush_unicode_drafts_and_block_operations_and_conflicts(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let path = f.0.create(STREAM_FOLDER, "baseline".into(), None).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            assert!(
                app.updater.is_none(),
                "headless/dev builds never start Sparkle"
            );
            app.open_note(path.clone().into(), true, window, cx);
            let editor = app.notes[&app.active].editor.clone().unwrap();
            editor.update(cx, |editor, cx| {
                editor.set_value("черновик β😀", window, cx)
            });
            app.notes.get_mut(&app.active).unwrap().dirty = true;
            assert!(app.prepare_update(cx));
            assert_eq!(
                f.0.notes().unwrap().read_note(&path).unwrap(),
                "черновик β😀"
            );
            assert!(!app.notes[&app.active].dirty);
            app.busy = true;
            assert!(!app.prepare_update(cx));
            app.busy = false;
            app.recording = true;
            assert!(!app.prepare_update(cx));
            app.recording = false;
            app.pending_recording = Some(std::sync::Arc::new((vec![1, 2], "fixture".into())));
            assert!(!app.prepare_update(cx));
            app.pending_recording = None;
            editor.update(cx, |editor, cx| {
                editor.set_value("unsaved local draft", window, cx)
            });
            app.notes.get_mut(&app.active).unwrap().dirty = true;
            f.0.notes()
                .unwrap()
                .write_note(&path, "external change")
                .unwrap();
            assert!(!app.prepare_update(cx));
            assert_eq!(
                f.0.notes().unwrap().read_note(&path).unwrap(),
                "external change"
            );
            assert!(app.notes[&app.active].dirty);
            assert_eq!(editor.read(cx).value().as_ref(), "unsaved local draft");
            assert!(app.error.as_ref().unwrap().contains("changed outside"));
            app.settings = true;
            app.settings_section = super::settings::Section::Updates;
        });
        window.render_frame(cx);
        assert!(window.find("check-updates").bounds().size.width > px(0.));
    })
    .unwrap();
}

#[gpui_kit::test]
fn stream_and_folders_keep_their_own_expansion(cx: &mut TestAppContext) {
    let f = Fixture::new();
    f.0.create("Work", "# Nested note".into(), None).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Folders, window, cx);
            app.click_row("Work".into(), true, false, window, cx);
            assert!(
                app.roots
                    .iter()
                    .any(|row| row.id.as_ref() == "Work" && row.is_expanded())
            );
            app.set_view(View::Feed, window, cx);
            app.set_view(View::Folders, window, cx);
            assert!(
                app.roots
                    .iter()
                    .any(|row| row.id.as_ref() == "Work" && row.is_expanded())
            );
        })
    })
    .unwrap();
}

#[gpui_kit::test]
fn earlier_stream_section_expands_on_click(cx: &mut TestAppContext) {
    let f = Fixture::new();
    f.0.create(STREAM_FOLDER, "# Old note".into(), Some(1_609_459_200_000))
        .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        let earlier = app
            .roots
            .iter()
            .find(|row| row.id.as_ref() == "feed:section:earlier")
            .unwrap();
        assert!(!earlier.is_expanded());
        let month = earlier.children.first().unwrap();
        assert_eq!(month.label.as_ref(), "December 2020");
        assert!(app.tree.read(cx).index_of(&month.id).is_none());
    })
    .unwrap();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click("nav-row-feed:section:earlier", cx);
    })
    .unwrap();
    let mut visual = VisualTestContext::from_window(window, cx);
    visual.run_until_parked();
    visual.update(|_, cx| {
        let app = app.read(cx);
        let earlier = app
            .roots
            .iter()
            .find(|row| row.id.as_ref() == "feed:section:earlier")
            .unwrap();
        assert!(earlier.is_expanded());
        assert!(
            app.tree
                .read(cx)
                .index_of(&earlier.children[0].id)
                .is_some()
        );
    });
}

#[gpui_kit::test]
fn vim_history_round_trips_unicode_edits(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let original = "alpha βeta\nsecond line\n";
    let path = f.0.create(STREAM_FOLDER, original.into(), None).unwrap();
    let (window, app) = launch(&f, cx);
    let assert_body = |cx: &mut TestAppContext, expected: &str| {
        cx.update_window(window, |_, _, cx| {
            let app = app.read(cx);
            let state = app.notes[&app.active].editor.as_ref().unwrap().read(cx);
            assert_eq!(state.value().as_ref(), expected);
            assert_eq!(app.vim.mode, vim::Mode::Normal);
            assert!(!state.is_editable());
            assert!(state.selected_range().is_empty());
            assert_eq!(app.vim.head, state.cursor());
        })
        .unwrap();
    };
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(path.clone().into(), true, window, cx)
        });
    })
    .unwrap();
    cx.run_until_parked();
    press(cx, window, "i");
    cx.simulate_input(window, "Привет 🦀 ");
    press(cx, window, "escape u");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        let state = app.notes[&app.active].editor.as_ref().unwrap().read(cx);
        assert_eq!(state.value().as_ref(), original);
        assert_eq!(app.vim.mode, vim::Mode::Normal);
    })
    .unwrap();
    press(cx, window, "ctrl-r");
    let inserted = format!("Привет 🦀 {original}");
    assert_body(cx, &inserted);
    cx.update_window(window, |_, window, cx| {
        use gpui_kit::EntityInputHandler;
        let app = app.read(cx);
        let editor = app.notes[&app.active].editor.as_ref().unwrap().clone();
        editor.update(cx, |state, cx| {
            state.replace_text_in_range(None, "blocked IME", window, cx)
        });
    })
    .unwrap();
    cx.update(|cx| {
        cx.write_to_clipboard(gpui_kit::ClipboardItem::new_string("blocked paste".into()))
    });
    press(cx, window, "cmd-v");
    assert_body(cx, &inserted);
    press(cx, window, "g g d d");
    assert_body(cx, "second line\n");
    press(cx, window, "u");
    assert_body(cx, &inserted);
    press(cx, window, "ctrl-r 2 u");
    assert_body(cx, original);
    press(cx, window, "2 ctrl-r");
    assert_body(cx, "second line\n");
    press(cx, window, "u x ctrl-r");
    assert_body(cx, &inserted["П".len()..]);
    press(cx, window, "cmd-s");
    assert_eq!(
        f.0.notes().unwrap().read_note(&path).unwrap(),
        inserted["П".len()..]
    );
    press(cx, window, "u");
    assert_body(cx, &inserted);
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert!(
            app.notes[&app.active].dirty,
            "undo after saving must schedule another save"
        );
    })
    .unwrap();
    press(cx, window, "v u");
    assert_body(cx, original);
    press(cx, window, "ctrl-r");
    assert_body(cx, &inserted);
}

#[gpui_kit::test]
fn vim_half_page_uses_viewport_rows_and_preserves_visual_head(cx: &mut TestAppContext) {
    use gpui_kit::base::input::RopeExt;
    let f = Fixture::new();
    let body = (0..140)
        .map(|row| format!("row {row:03} Привет 🦀"))
        .collect::<Vec<_>>()
        .join("\n");
    let path = f.0.create(STREAM_FOLDER, body.clone(), None).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.open_note(path.into(), true, window, cx));
    })
    .unwrap();
    cx.run_until_parked();
    let rows = cx
        .update_window(window, |_, _, cx| {
            let app = app.read(cx);
            let state = app.notes[&app.active].editor.as_ref().unwrap().read(cx);
            let height = state.line_height().unwrap();
            (state.input_bounds().size.height / height / 2.)
                .floor()
                .max(1.) as usize
        })
        .unwrap();
    let assert_row = |cx: &mut TestAppContext, row: usize, visual: bool| {
        cx.update_window(window, |_, _, cx| {
            let app = app.read(cx);
            let state = app.notes[&app.active].editor.as_ref().unwrap().read(cx);
            assert_eq!(
                state.text().offset_to_position(app.vim.head).line as usize,
                row
            );
            assert_eq!(state.value().as_ref(), body);
            assert_eq!(app.vim.visual(), visual);
            assert!(!state.is_editable());
            assert_eq!(state.selected_range().is_empty(), !visual);
            assert!(state.value().is_char_boundary(app.vim.head));
            let cell = state
                .range_to_bounds(&(app.vim.head..app.vim.head))
                .unwrap();
            assert!(cell.bottom() > state.input_bounds().top());
            assert!(cell.top() < state.input_bounds().bottom());
            if visual {
                assert!(app.vim.head < state.selected_range().end);
            }
        })
        .unwrap();
    };
    press(cx, window, "ctrl-d");
    assert_row(cx, rows, false);
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        let state = app.notes[&app.active].editor.as_ref().unwrap().read(cx);
        assert_eq!(state.scroll_offset().y, px(0.));
        let cell = state
            .range_to_bounds(&(app.vim.head..app.vim.head))
            .unwrap();
        assert!(cell.top() >= state.input_bounds().top() + state.input_bounds().size.height * 0.4);
    })
    .unwrap();
    press(cx, window, "ctrl-d ctrl-d");
    assert_row(cx, rows * 3, false);
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        let state = app.notes[&app.active].editor.as_ref().unwrap().read(cx);
        assert!(state.scroll_offset().y < px(0.));
        let cell = state
            .range_to_bounds(&(app.vim.head..app.vim.head))
            .unwrap();
        assert!(cell.top() > state.input_bounds().top() + state.input_bounds().size.height / 2.);
    })
    .unwrap();
    press(cx, window, "ctrl-u ctrl-u ctrl-u");
    assert_row(cx, 0, false);
    press(cx, window, "3 ctrl-d");
    assert_row(cx, 3, false);
    press(cx, window, "3 ctrl-u v ctrl-d");
    assert_row(cx, rows, true);
    press(cx, window, "ctrl-u escape ctrl-u");
    assert_row(cx, 0, false);
    press(cx, window, "shift-g ctrl-d");
    assert_row(cx, 139, false);
    for _ in 0..5 {
        press(cx, window, "ctrl-d");
        assert_row(cx, 139, false);
    }
    press(cx, window, "g g i");
    cx.simulate_input(window, "u");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert!(
            app.notes[&app.active]
                .editor
                .as_ref()
                .unwrap()
                .read(cx)
                .value()
                .starts_with('u')
        );
    })
    .unwrap();
}

#[gpui_kit::test]
fn vim_half_page_moves_through_wrapped_unicode_rows(cx: &mut TestAppContext) {
    use gpui_kit::base::input::RopeExt;
    let f = Fixture::new();
    let body = format!("{}\ntail", "абв 🦀 ".repeat(1000));
    let path = f.0.create(STREAM_FOLDER, body.clone(), None).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.open_note(path.into(), true, window, cx));
    })
    .unwrap();
    cx.run_until_parked();
    press(cx, window, "v ctrl-d");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        let state = app.notes[&app.active].editor.as_ref().unwrap().read(cx);
        assert!(app.vim.head > 0);
        assert_eq!(state.text().offset_to_position(app.vim.head).line, 0);
        assert_eq!(state.scroll_offset().y, px(0.));
        assert!(body.is_char_boundary(app.vim.head));
        assert!(app.vim.head < state.selected_range().end);
        assert_eq!(state.value().as_ref(), body);
    })
    .unwrap();
    press(cx, window, "ctrl-u escape");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        let state = app.notes[&app.active].editor.as_ref().unwrap().read(cx);
        assert_eq!(state.cursor(), 0);
        assert_eq!(state.scroll_offset().y, px(0.));
        assert_eq!(state.value().as_ref(), body);
    })
    .unwrap();
}

#[gpui_kit::test]
fn keyboard_focus_tabs_vim_and_persistence(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let path =
        f.0.create(STREAM_FOLDER, "alpha βeta\nsecond line\n".into(), None)
            .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(path.clone().into(), true, window, cx);
        })
    })
    .unwrap();
    cx.run_until_parked();
    press(cx, window, "ctrl-w tab");
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        let app = app.read(cx);
        assert!(app.navigation_focus.contains_focused(window, cx));
        assert_eq!(app.view, View::Folders);
    })
    .unwrap();
    press(cx, window, "tab ctrl-w i");
    cx.run_until_parked();
    cx.simulate_input(window, "Привет ");
    press(cx, window, "cmd-s escape");
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert_eq!(app.view, View::Feed);
        assert_eq!(app.vim.mode, vim::Mode::Normal);
        assert!(
            app.notes[&app.active]
                .editor
                .as_ref()
                .unwrap()
                .read(cx)
                .value()
                .starts_with("Привет ")
        );
    })
    .unwrap();
    assert!(
        f.0.notes()
            .unwrap()
            .read_note(&path)
            .unwrap()
            .starts_with("Привет ")
    );
    press(cx, window, "v l");
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        let state = app.notes[&app.active].editor.as_ref().unwrap().read(cx);
        assert_eq!(app.vim.mode, vim::Mode::Visual);
        let range = state.selected_range();
        assert!(range.end > range.start);
        assert!(
            state.value().is_char_boundary(range.start)
                && state.value().is_char_boundary(range.end)
        );
        assert!(app.vim.head < range.end);
    })
    .unwrap();
    press(cx, window, "escape i ctrl-w ctrl-w");
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        let app = app.read(cx);
        assert_eq!(
            app.vim.mode,
            vim::Mode::Insert,
            "pane switching preserves editing mode"
        );
        assert!(
            app.notes[&app.active]
                .editor
                .as_ref()
                .unwrap()
                .focus_handle(cx)
                .is_focused(window)
        );
    })
    .unwrap();
}

#[gpui_kit::test]
fn editor_fills_pane_and_gutter_tracks_wrapping_folding_and_preferences(cx: &mut TestAppContext) {
    use super::settings::Section;
    let f = Fixture::new();
    let body = format!(
        "# Heading\n{}\n\nlast line\n",
        "Unicode β😀 word ".repeat(60)
    );
    let path = f.0.create(STREAM_FOLDER, body.clone(), None).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.open_note(path.into(), true, window, cx));
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let pane = window.find("content-pane").bounds();
        let editor = app.read(cx).notes[&app.read(cx).active]
            .editor
            .clone()
            .unwrap();
        let input = editor.read(cx).input_bounds();
        assert!(input.size.width > pane.size.width - px(50.));
        assert!(input.size.height > pane.size.height - px(50.));
        assert_eq!(pane.top(), px(0.));
        assert_eq!(pane.size.height, px(780.));
        window.render_frame(cx);
        let height = editor
            .read(cx)
            .line_height()
            .unwrap()
            .scale(window.scale_factor());
        let accent: gpui_kit::Background = super::Theme::global(cx).accent.into();
        let has_highlight = |window: &gpui_kit::Window| {
            window.painted_quads().iter().any(|quad| {
                quad.background == accent
                    && quad.bounds.size.height == height
                    && quad.bounds.size.width > px(500.).scale(window.scale_factor())
            })
        };
        assert!(
            has_highlight(window),
            "focused editor paints current-line highlight"
        );
        let labels = super::editor::visible_line_numbers(&editor, cx);
        assert_eq!(
            labels.iter().map(|l| l.0).collect::<Vec<_>>(),
            vec![1, 2, 3, 4, 5]
        );
        assert!(labels[2].1 - labels[1].1 > labels[1].2 * 2.);
        window.click(("fold-icon", 0usize), cx);
        window.render_frame(cx);
        let labels = super::editor::visible_line_numbers(&editor, cx);
        assert!(
            labels.len() < 5,
            "folding must hide section lines: {labels:?}"
        );
        app.update(cx, |app, cx| {
            app.settings = true;
            app.settings_section = Section::Appearance;
            cx.notify();
        });
        window.render_frame(cx);
        window.click("heading-folding", cx);
        window.render_frame(cx);
        window.click("current-line-highlight", cx);
        window.render_frame(cx);
        assert!(!app.read(cx).prefs.current_line_highlight);
        window.click("line-numbers", cx);
        window.render_frame(cx);
        app.update(cx, |app, cx| app.leave_settings(window, cx));
        window.render_frame(cx);
        window.render_frame(cx);
        assert!(
            !has_highlight(window),
            "highlight preference removes the fill"
        );
        assert!(window.try_find(("fold-icon", 0usize)).is_none());
        let labels = super::editor::visible_line_numbers(&editor, cx);
        assert_eq!(
            labels.iter().map(|l| l.0).collect::<Vec<_>>(),
            vec![1, 2, 3, 4, 5]
        );
        app.update(cx, |app, cx| {
            app.prefs.current_line_highlight = true;
            cx.notify();
        });
        window.render_frame(cx);
        window.render_frame(cx);
        assert!(
            has_highlight(window),
            "highlight works with line numbers disabled"
        );
        app.read(cx).navigation_focus.clone().focus(window, cx);
        window.render_frame(cx);
        assert!(
            !has_highlight(window),
            "unfocused editor has no current-line fill"
        );
        assert_eq!(editor.read(cx).value().as_ref(), body);
    })
    .unwrap();
}

#[gpui_kit::test]
fn current_line_highlight_survives_each_typing_frame(cx: &mut TestAppContext) {
    use gpui_kit::base::input::RopeExt;
    let f = Fixture::new();
    let path = f.0.create(STREAM_FOLDER, "".into(), None).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(path.into(), true, window, cx);
            app.prefs.vim = true;
            app.vim.mode = vim::Mode::Insert;
            app.prefs.current_line_highlight = true;
            app.notes[&app.active].editor.clone().unwrap()
                .update(cx, |state, cx| state.set_readonly(false, cx));
            cx.notify();
        });
        window.render_frame(cx);
        window.render_frame(cx);
        let editor = app.read(cx).notes[&app.read(cx).active].editor.clone().unwrap();
        editor.focus_handle(cx).focus(window, cx);
        window.render_frame(cx);
        for numbers in [true, false] {
            app.update(cx, |app, cx| {
                app.prefs.line_numbers = numbers;
                cx.notify();
            });
            for ch in format!("\naβ😀{}{}", " word".repeat(35), "\nnext line β😀".repeat(35)).chars() {
                if ch == '\n' {
                    let before = editor.read(cx).text().lines_len();
                    window.press("enter", cx);
                    assert_eq!(editor.read(cx).text().lines_len(), before + 1, "Enter inserts a line in Insert mode");
                } else {
                    window.input(&ch.to_string(), cx);
                }
                let height = editor.read(cx).line_height().unwrap().scale(window.scale_factor());
                let accent: gpui_kit::Background = super::Theme::global(cx).accent.into();
                assert!(window.painted_quads().iter().any(|quad| {
                    quad.background == accent
                        && quad.bounds.size.height == height
                        && quad.bounds.size.width > px(500.).scale(window.scale_factor())
                }), "highlight disappeared in the first frame after typing {ch:?}, numbers={numbers}");
                let state = editor.read(cx);
                let cell = state.range_to_bounds(&(state.cursor()..state.cursor())).unwrap();
                let expected_y = cell.top().scale(window.scale_factor());
                let quad = window.painted_quads().into_iter().find(|quad| {
                    quad.background == accent && quad.bounds.size.width > px(500.).scale(window.scale_factor())
                }).unwrap();
                assert!((quad.bounds.top() - expected_y).0.abs() <= px(1.).scale(window.scale_factor()).0,
                    "highlight trails the cursor after {ch:?}: {:?} vs {:?}, numbers={numbers}", quad.bounds.top(), expected_y);
                if let Some((caret, _)) = state.cursor_layout() {
                    let caret = Bounds::new(caret.origin + state.scroll_offset(), caret.size).scale(window.scale_factor());
                    if let Some(cursor) = window.painted_quads().into_iter().find(|q| {
                        q.bounds.size.width <= px(3.).scale(window.scale_factor())
                            && (q.bounds.left() - caret.left()).0.abs() <= 1.
                            && (q.bounds.top() - caret.top()).0.abs() <= 1.
                            && (q.bounds.size.height - caret.size.height).0.abs() <= 1.
                    }) {
                        assert!(quad.order < cursor.order, "highlight must stay behind the native caret");
                    }
                }


            }
        }
    }).unwrap();
}

#[gpui_kit::test]
fn editor_gutter_scrolls_and_large_windows_use_the_full_pane(cx: &mut TestAppContext) {
    use gpui_kit::base::input::RopeExt;
    let f = Fixture::new();
    let body = "Unicode β😀 line\n".repeat(120);
    let path = f.0.create(STREAM_FOLDER, body, None).unwrap();
    let (window, app) = launch_sized(&f, cx, size(px(3000.), px(900.)));
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.open_note(path.into(), true, window, cx));
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let editor = app.read(cx).notes[&app.read(cx).active]
            .editor
            .clone()
            .unwrap();
        let pane = window.find("content-pane").bounds();
        assert!(pane.size.width > px(1800.));
        let gutter = app.read(cx).line_number_width(&editor, cx);
        assert!(
            editor.read(cx).input_bounds().size.width >= pane.size.width - gutter - px(32.),
            "only the number/folding gutters and native padding may reduce text width"
        );
        editor.update(cx, |state, cx| {
            state.set_scroll_offset(point(px(0.), -state.line_height().unwrap() * 40.), cx);
        });
        window.render_frame(cx);
        window.render_frame(cx);
        let labels = super::editor::visible_line_numbers(&editor, cx);
        assert!(!labels.is_empty());
        assert!(labels[0].0 > 1, "scroll must advance gutter: {labels:?}");
        let state = editor.read(cx);
        for (number, y, _) in &labels {
            let start = state.text().line_start_offset(number - 1);
            assert_eq!(*y, state.range_to_bounds(&(start..start)).unwrap().top());
        }
        assert!(labels.windows(2).all(|pair| pair[1].0 == pair[0].0 + 1));
        let with_numbers = state.input_bounds().size.width;
        app.update(cx, |app, cx| {
            app.prefs.line_numbers = false;
            cx.notify();
        });
        window.render_frame(cx);
        assert!(editor.read(cx).input_bounds().size.width > with_numbers);
        assert!(app.read(cx).prefs.current_line_highlight);
        app.update(cx, |app, cx| {
            app.prefs.sidebar = false;
            cx.notify();
        });
        window.render_frame(cx);
        let input = editor.read(cx).input_bounds();
        assert!(input.left() >= px(330. * 0.75) && input.left() < px(330.));
        assert!(input.right() <= px(3000.) && input.right() > px(2950.));
        assert!(input.size.height > px(850.));
    })
    .unwrap();
}

#[gpui_kit::test]
fn palette_groups_confirm_the_right_action_and_backdrop_consumes_the_click(
    cx: &mut TestAppContext,
) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    press(cx, window, "cmd-k");
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let before = app.read(cx).active.clone();
        // This is the New note location in the underlying sidebar. The first
        // click belongs entirely to the modal backdrop.
        window.click("new", cx);
        assert!(app.read(cx).modal.is_none());
        assert_eq!(app.read(cx).active, before);
    })
    .unwrap();
    press(cx, window, "cmd-k");
    cx.run_until_parked();
    cx.simulate_input(window, "Open Folders");
    cx.run_until_parked();
    press(cx, window, "enter");
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        assert!(app.read(cx).modal.is_none());
        assert_eq!(app.read(cx).view, View::Folders);
    })
    .unwrap();
    cx.update_window(window, |_, _, cx| {
        let groups = app.read(cx).palette_groups("", cx);
        let headings: Vec<_> = groups.iter().map(|g| g.0).collect();
        assert_eq!(&headings[..4], &["Selection", "Create", "Navigate", "View"]);
    })
    .unwrap();
}

#[gpui_kit::test]
fn settings_sections_focus_and_controls_persist(cx: &mut TestAppContext) {
    use super::settings::Section;
    let f = Fixture::new();
    let path =
        f.0.create(STREAM_FOLDER, "unchanged draft".into(), None)
            .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(path.clone().into(), true, window, cx)
        });
    })
    .unwrap();
    press(cx, window, "cmd-,");
    cx.update_window(window, |_, window, cx| {
        assert!(app.read(cx).settings);
        assert!(app.read(cx).navigation_focus.contains_focused(window, cx));
    })
    .unwrap();
    press(cx, window, "k j j ctrl-w");
    cx.update_window(window, |_, window, cx| {
        assert_eq!(app.read(cx).settings_section, Section::Appearance);
        assert!(!app.read(cx).navigation_focus.contains_focused(window, cx));
        window.render_frame(cx);
        window.click("font-larger", cx);
        window.click("theme", cx);
        window.render_frame(cx);
        window.click("line-numbers", cx);
        window.render_frame(cx);
        window.click("heading-folding", cx);
        window.render_frame(cx);
        window.click("current-line-highlight", cx);
    })
    .unwrap();
    cx.run_until_parked();
    let saved = super::Preferences::load(&f.0.env);
    assert_eq!(saved.font_size, 18.);
    assert!(!saved.dark);
    assert!(!saved.line_numbers);
    assert!(!saved.heading_folding);
    assert!(!saved.current_line_highlight);
    press(cx, window, "ctrl-w");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click("settings-Transcription", cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click("transcription_provider-assemblyai", cx);
        if app.read(cx).setting_value("transcription_mode") != "desktop" {
            window.render_frame(cx);
            window.click("desktop-auto-transcription", cx);
        }
        window.render_frame(cx);
        window.click("desktop-auto-transcription", cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click("assemblyai_api_key", cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.simulate_input(window, "synthetic-secret");
    press(cx, window, "enter");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert!(app.modal.is_none());
        assert_eq!(app.setting_value("transcription_mode"), "off");
        assert_eq!(
            app.profiles.app_config.assemblyai_api_key,
            "synthetic-secret"
        );
        assert!(app.error.is_none(), "{:?}", app.error);
    })
    .unwrap();
    let snapshot = f.0.profiles().list().unwrap();
    assert_eq!(snapshot.app_config.transcription_provider, "assemblyai");
    assert_eq!(snapshot.app_config.assemblyai_api_key, "synthetic-secret");
    let root = &snapshot
        .profiles
        .iter()
        .find(|p| p.id == snapshot.active_profile_id)
        .unwrap()
        .notes_root;
    let synced =
        std::fs::read_to_string(std::path::Path::new(root).join(".type/settings.json")).unwrap();
    assert!(!synced.contains("synthetic-secret"));
    press(cx, window, "escape");
    cx.update_window(window, |_, window, cx| {
        let app = app.read(cx);
        assert!(!app.settings);
        assert_eq!(app.active.as_str(), path);
        assert!(
            app.notes[&app.active]
                .editor
                .as_ref()
                .unwrap()
                .focus_handle(cx)
                .is_focused(window)
        );
    })
    .unwrap();
    assert_eq!(
        f.0.notes().unwrap().read_note(&path).unwrap(),
        "unchanged draft"
    );
}

#[gpui_kit::test]
fn recording_queue_pages_and_scrolls_with_settings(cx: &mut TestAppContext) {
    use super::{commands::Choice, settings::Section};
    let f = Fixture::new();
    let (window, app) = launch_sized(&f, cx, size(px(1150.), px(530.)));
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.execute(Choice::Settings, window, cx);
            app.settings_section = Section::Transcription;
            let mut list = type_core::application::recordings::RecordingsUseCases::new(
                type_core::RecordingsAdapter::new(f.0.env.clone()),
            )
            .list()
            .unwrap();
            list.recordings = (0..9)
                .map(|index| type_core::RecordingListItem {
                    note_path: format!("Recording-{index}.md"),
                    folder_path: "".into(),
                    audio_path: Some(format!("Recording-{index}.wav")),
                    archived_on_desktop: false,
                    status: match index {
                        0 => "completed",
                        7 => "failed",
                        _ => "pending",
                    }
                    .into(),
                    error: (index == 7).then(|| {
                        "language_detection cannot be performed on files with no spoken audio."
                            .into()
                    }),
                    updated_ms: None,
                    is_queued: false,
                    is_processing: false,
                })
                .collect();
            app.recordings = Some(list);
            cx.notify();
        });
        window.render_frame(cx);
        assert!(window.try_find("manual-recording-Recording-0.md").is_none());
        assert!(window.try_find("manual-recording-Recording-7.md").is_none());
        let queue_button = window.find("queue").bounds().top();
        let first_row = window.find("manual-recording-Recording-1.md").bounds().top();
        let nav = window.find("settings-General").bounds().top();
        window.scroll(
            "manual-recording-Recording-1.md",
            gpui_kit::ScrollDelta::Pixels(point(px(0.), px(-60.))),
            cx,
        );
        window.render_frame(cx);
        let moved = queue_button - window.find("queue").bounds().top();
        assert!(moved > px(0.));
        assert_eq!(first_row - window.find("manual-recording-Recording-1.md").bounds().top(), moved);
        assert_eq!(window.find("settings-General").bounds().top(), nav);
        window.click("manual-recordings-next", cx);
        window.render_frame(cx);
        assert!(window.try_find("manual-recording-Recording-1.md").is_none());
        assert!(window.try_find("manual-recording-Recording-7.md").is_some());
        window.click("queue-failures", cx);
        window.render_frame(cx);
        assert!(window.try_find("manual-recording-Recording-8.md").is_none());
        window.click("manual-recording-Recording-7.md", cx);
        window.render_frame(cx);
        assert!(window.try_find("manual-recording-open").is_some());
        assert_eq!(
            app.read(cx).selected_recording().and_then(|item| item.error.as_deref()),
            Some("language_detection cannot be performed on files with no spoken audio.")
        );
    })
    .unwrap();
}

#[gpui_kit::test]
fn settings_filename_rows_save_format_and_sidebar_opens_trash(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    press(cx, window, "cmd-,");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click("note_file_name_format-uuid_v7_prefix_slug", cx);
        assert_eq!(app.read(cx).setting_value("note_file_name_format"), "uuid_v7_prefix_slug");
        window.click("settings-Keyboard", cx);
        window.render_frame(cx);
        window.within("settings-navigation").click("settings-trash", cx);
        let app = app.read(cx);
        assert!(!app.settings);
        assert_eq!(app.view, View::Trash);
    })
    .unwrap();
    assert_eq!(
        f.0.profiles().list().unwrap().app_config.note_file_name_format,
        "uuid_v7_prefix_slug"
    );
}

#[gpui_kit::test]
fn settings_queues_use_only_their_own_provider_credentials(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let mut config = type_core::load_app_config(&f.0.env.app_data_dir);
    config.transcription_provider = "assemblyai".into();
    config.assemblyai_api_key = "synthetic-audio-key".into();
    config.handwriting_ocr_provider = "openai".into();
    config.openai_api_key.clear();
    type_core::save_app_config(&f.0.env.app_data_dir, &config).unwrap();
    let (window, app) = launch(&f, cx);
    press(cx, window, "cmd-,");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click("settings-Transcription", cx);
        window.render_frame(cx);
        window.click("queue", cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        assert!(app.read(cx).error.is_none(), "{:?}", app.read(cx).error);
        assert_eq!(app.read(cx).status, "No recordings ready to queue");
        window.render_frame(cx);
        window.click("settings-Handwriting", cx);
        window.render_frame(cx);
        window.click("ocr-queue", cx);
        assert!(!app.read(cx).busy);
        app.update(cx, |app, cx| {
            app.save_setting("assemblyai_api_key", String::new())
                .unwrap();
            app.save_setting("openai_api_key", "synthetic-ocr-key".into())
                .unwrap();
            cx.notify();
        });
        window.render_frame(cx);
        window.click("ocr-queue", cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update(|cx| {
        let app = app.read(cx);
        assert!(app.error.is_none(), "{:?}", app.error);
        assert_eq!(app.status, "No handwriting images ready to queue");
        assert!(!app.transcribe_pending);
    });
}

#[gpui_kit::test]
fn settings_rename_and_invalid_provider_keep_other_config(cx: &mut TestAppContext) {
    use super::commands::Choice;
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.execute(Choice::Settings, window, cx);
            app.execute(Choice::Vim, window, cx);
            assert!(!super::Preferences::load(&f.0.env).vim);
            app.execute(Choice::Config("profile_name"), window, cx);
            assert_eq!(
                app.modal.as_ref().unwrap().input.read(cx).value(),
                app.active_profile().unwrap().name
            );
            app.save_setting("openai_model", "fixture-model".into())
                .unwrap();
            assert!(
                app.save_setting("handwriting_ocr_provider", "invalid".into())
                    .is_err()
            );
            assert_eq!(app.profiles.app_config.handwriting_ocr_provider, "local");
            app.close_modal(window, cx);
            app.show_modal(
                super::commands::ModalKind::Config("profile_name"),
                "Renamed fixture",
                window,
                cx,
            );
        });
    })
    .unwrap();
    cx.run_until_parked();
    press(cx, window, "enter");
    cx.update_window(window, |_, window, cx| {
        let app = app.read(cx);
        assert!(app.settings);
        assert!(app.modal.is_none());
        assert!(app.navigation_focus.contains_focused(window, cx));
        assert_eq!(app.active_profile().unwrap().name, "Renamed fixture");
        assert_eq!(app.profiles.app_config.openai_model, "fixture-model");
    })
    .unwrap();
    let snapshot = f.0.profiles().list().unwrap();
    assert!(
        snapshot
            .profiles
            .iter()
            .any(|p| p.name == "Renamed fixture")
    );
    assert_eq!(snapshot.app_config.openai_model, "fixture-model");
}

#[gpui_kit::test]
fn profile_path_opens_in_place_flushes_draft_and_forgets_without_deleting(cx: &mut TestAppContext) {
    use super::commands::{Choice, ModalKind};
    let f = Fixture::new();
    let path = f.0.create(STREAM_FOLDER, "original".into(), None).unwrap();
    let folder =
        f.0.env
            .app_data_dir
            .canonicalize()
            .unwrap()
            .join("selected-folder");
    std::fs::create_dir_all(folder.join(".git")).unwrap();
    std::fs::write(folder.join("existing.md"), "existing note").unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(path.clone().into(), true, window, cx);
            let editor = app.notes[&app.active].editor.clone().unwrap();
            editor.update(cx, |editor, cx| {
                editor.set_value("saved before switch", window, cx)
            });
            app.notes.get_mut(&app.active).unwrap().dirty = true;
            app.show_modal(
                ModalKind::CreateProfile,
                folder.to_str().unwrap(),
                window,
                cx,
            );
        });
    })
    .unwrap();
    press(cx, window, "enter");
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            assert!(app.error.is_none(), "{:?}", app.error);
            assert!(app.modal.is_none());
            assert_eq!(app.backend.root, folder);
            assert_eq!(
                app.backend
                    .notes()
                    .unwrap()
                    .read_note("existing.md")
                    .unwrap(),
                "existing note"
            );
            assert_eq!(
                f.0.notes().unwrap().read_note(&path).unwrap(),
                "saved before switch"
            );
            assert!(folder.join(".git").is_dir());
            app.execute(Choice::RemoveProfile, window, cx);
            assert!(app.error.is_none(), "{:?}", app.error);
            assert_eq!(app.backend.root, f.0.root);
            assert_eq!(app.profiles.profiles.len(), 1);
            assert!(folder.join("existing.md").exists());
            assert!(folder.join(".type/profile.json").exists());
        });
    })
    .unwrap();
}

#[gpui_kit::test]
fn new_note_stays_selected_through_typing_saves_and_refresh(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let old = f.0.create("Work", "Old note".into(), None).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Folders, window, cx);
            app.open_note(old.clone().into(), true, window, cx);
            // A background read is already in flight when Cmd+N arrives.
            app.refresh(window, cx);
        });
    })
    .unwrap();
    press(cx, window, "cmd-n");
    let first = app.read_with(cx, |app, _| app.active.clone());
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            assert_eq!(app.view, View::Feed);
            assert!(first.starts_with(STREAM_FOLDER));
            assert_eq!(f.0.notes().unwrap().read_note(&first).unwrap(), "");
            assert_eq!(app.notes[&first].title.as_ref(), "New note");
            assert_eq!(app.tree.read(cx).selected_item().unwrap().id, first);
            let today: gpui_kit::SharedString = format!(
                "feed:this-week:day:{}",
                chrono::Local::now().format("%Y-%m-%d")
            )
            .into();
            assert!(
                super::tree_moves::find(&app.roots, &today)
                    .unwrap()
                    .is_expanded()
            );
            let editor = app.notes[&first].editor.clone().unwrap();
            assert!(editor.focus_handle(cx).is_focused(window));
            assert_eq!(app.vim.mode, vim::Mode::Insert);
        });
    })
    .unwrap();
    cx.simulate_input(window, "#work\n\nOne two three four five six");
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            assert_eq!(app.active, first);
            assert_eq!(app.notes[&first].title.as_ref(), "One two three four five");
            assert_eq!(
                super::tree_moves::find(&app.roots, &first)
                    .unwrap()
                    .label
                    .as_ref(),
                "One two three four five"
            );
            app.flush(false, cx).unwrap();
            app.refresh(window, cx);
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            assert_eq!(app.active, first);
            assert_eq!(app.tree.read(cx).selected_item().unwrap().id, first);
            assert!(
                app.notes[&first]
                    .editor
                    .as_ref()
                    .unwrap()
                    .focus_handle(cx)
                    .is_focused(window)
            );
            assert_eq!(app.vim.mode, vim::Mode::Insert);
            assert_eq!(
                f.0.notes().unwrap().read_note(&first).unwrap(),
                "#work\n\nOne two three four five six"
            );
        });
    })
    .unwrap();
    press(cx, window, "cmd-n cmd-n");
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            assert_ne!(app.active, first);
            let latest = app.active.clone();
            assert!(latest.starts_with(STREAM_FOLDER));
            assert_eq!(app.tree.read(cx).selected_item().unwrap().id, latest);
            assert_eq!(app.notes[&latest].title.as_ref(), "New note");
            assert!(
                app.notes[&latest]
                    .editor
                    .as_ref()
                    .unwrap()
                    .focus_handle(cx)
                    .is_focused(window)
            );
            app.refresh(window, cx);
        });
    })
    .unwrap();
    cx.run_until_parked();
    app.read_with(cx, |app, cx| {
        assert_ne!(app.active.as_ref(), old);
        assert_eq!(app.tree.read(cx).selected_item().unwrap().id, app.active);
    });
}

#[gpui_kit::test]
fn line_number_gutter_reserves_two_digits(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.prefs.line_numbers = true;
            let editor = app.notes[&app.active].editor.clone().unwrap();
            let width = app.line_number_width(&editor, cx);
            for count in [9, 10, 99, 100, 1000] {
                editor.update(cx, |editor, cx| {
                    editor.set_value(vec!["line"; count].join("\n"), window, cx)
                });
                let next = app.line_number_width(&editor, cx);
                if count < 100 {
                    assert_eq!(next, width);
                } else {
                    assert!(next > width);
                }
            }
        });
    })
    .unwrap();
}

#[gpui_kit::test]
fn background_refresh_preserves_manual_navigation_scroll(cx: &mut TestAppContext) {
    let f = Fixture::new();
    for i in 0..80 {
        f.0.create(&format!("Folder {i:02}"), "Fixture note".into(), None)
            .unwrap();
    }
    let (window, app) = launch(&f, cx);
    let selected: gpui_kit::SharedString = "Folder 79".into();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Folders, window, cx);
            app.click_row(selected.clone(), true, false, window, cx);
        });
        window.render_frame(cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let scroll = app.read(cx).tree.read(cx).scroll_handle().clone();
        assert!(scroll.0.borrow().base_handle.offset().y < px(0.));
        // Scroll back to the first row while keeping the far-away folder selected.
        scroll.scroll_to_item_strict(0, gpui_kit::ScrollStrategy::Top);
        window.render_frame(cx);
        assert_eq!(scroll.0.borrow().base_handle.offset().y, px(0.));
    })
    .unwrap();
    for _ in 0..3 {
        cx.update_window(window, |_, window, cx| {
            app.update(cx, |app, cx| app.refresh(window, cx));
        })
        .unwrap();
        cx.run_until_parked();
        cx.update_window(window, |_, window, cx| {
            window.render_frame(cx);
            let app = app.read(cx);
            let tree = app.tree.read(cx);
            assert_eq!(tree.selected_item().unwrap().id, selected);
            assert_eq!(
                tree.scroll_handle().0.borrow().base_handle.offset().y,
                px(0.),
                "background reconciliation must not scroll to the selected folder"
            );
        })
        .unwrap();
    }
    // An explicit navigation request still reveals the selected row.
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.select_row(&selected, cx));
        window.render_frame(cx);
        assert!(
            app.read(cx)
                .tree
                .read(cx)
                .scroll_handle()
                .0
                .borrow()
                .base_handle
                .offset()
                .y
                < px(0.)
        );
    })
    .unwrap();
}

#[gpui_kit::test]
fn folder_creation_move_palette_and_daily_review(cx: &mut TestAppContext) {
    use super::commands::{Choice, ModalKind};
    use chrono::TimeZone;
    let f = Fixture::new();
    let day = chrono::Local::now().date_naive();
    let ms = chrono::Local
        .from_local_datetime(&day.and_hms_opt(12, 0, 0).unwrap())
        .single()
        .unwrap()
        .timestamp_millis();
    let first =
        f.0.create(STREAM_FOLDER, "first review".into(), Some(ms + 2000))
            .unwrap();
    let second =
        f.0.create(STREAM_FOLDER, "second review".into(), Some(ms + 1000))
            .unwrap();
    let third =
        f.0.create(STREAM_FOLDER, "third review".into(), Some(ms))
            .unwrap();
    let older =
        f.0.create(STREAM_FOLDER, "yesterday".into(), Some(ms - 86400000))
            .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Folders, window, cx);
            app.execute(Choice::NewFolder("".into()), window, cx);
            app.modal
                .as_ref()
                .unwrap()
                .input
                .update(cx, |input, cx| input.set_value("Projects", window, cx));
            app.submit_modal(window, cx);
            app.execute(Choice::NewFolder("Projects".into()), window, cx);
            app.modal
                .as_ref()
                .unwrap()
                .input
                .update(cx, |input, cx| input.set_value("Demo", window, cx));
            app.submit_modal(window, cx);
            assert!(f.0.root.join("Projects/Demo").is_dir());
            assert!(f.0.create_folder("Projects/Demo").is_err());
            assert!(f.0.create_folder("_system/me").is_err());
            assert!(f.0.create_folder("../escape").is_err());
            app.show_modal(ModalKind::StreamDate, &day.to_string(), window, cx);
            app.submit_modal(window, cx);
            assert!(!super::navigation::contains(&app.nav_items, &older));
            app.open_note(first.clone().into(), true, window, cx);
            app.select_row(&first.clone().into(), cx);
            // A stale navigation multiselection must never override the focused editor.
            app.selected.insert(older.clone().into());
            assert_eq!(app.targets(cx), vec![first.clone()]);
        });
    })
    .unwrap();
    cx.run_until_parked();
    press(cx, window, "cmd-k");
    cx.simulate_input(window, "Archive / unarchive");
    cx.run_until_parked();
    press(cx, window, "enter");
    cx.update_window(window, |_, window, cx| {
        assert_eq!(app.read(cx).active.as_str(), second);
        assert!(
            app.read(cx).notes[&app.read(cx).active]
                .editor
                .as_ref()
                .unwrap()
                .focus_handle(cx)
                .is_focused(window)
        );
        assert!(!super::navigation::contains(
            &app.read(cx).nav_items,
            &first
        ));
        assert!(
            f.0.notes()
                .unwrap()
                .get_note_meta(&first)
                .unwrap()
                .archived_ms
                .is_some()
        );
    })
    .unwrap();
    press(cx, window, "cmd-k");
    cx.simulate_input(window, "mv Projects/De");
    cx.run_until_parked();
    press(cx, window, "tab");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert_eq!(
            app.modal
                .as_ref()
                .unwrap()
                .palette
                .as_ref()
                .unwrap()
                .read(cx)
                .query(cx),
            "mv Projects/Demo/"
        );
        assert!(
            app.entries("mv Projects/Demo/", cx)
                .iter()
                .any(|e| matches!(&e.choice, Choice::Move(p) if p == "Projects/Demo"))
        );
    })
    .unwrap();
    press(cx, window, "enter");
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            assert_eq!(app.active.as_str(), third);
            let moved = format!("Projects/Demo/{}", second.rsplit('/').next().unwrap());
            assert_eq!(
                f.0.notes().unwrap().read_note(&moved).unwrap(),
                "second review"
            );
            assert!(!f.0.root.join(&second).exists());
            app.execute(Choice::Filter(super::Filter::Unreviewed), window, cx);
            app.open_note(third.clone().into(), true, window, cx);
            app.execute(Choice::Reviewed, window, cx);
            assert!(app.active.is_empty());
            assert!(
                f.0.notes()
                    .unwrap()
                    .get_note_meta(&third)
                    .unwrap()
                    .reviewed_ms
                    .is_some()
            );
            assert_eq!(super::Preferences::load(&f.0.env).stream_day, Some(day));
            assert!(
                app.entries("", cx)
                    .iter()
                    .all(|e| !matches!(e.choice, Choice::MoveNote(_)))
            );
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        assert!(app.read(cx).active.is_empty());
    })
    .unwrap();
}

#[gpui_kit::test]
fn folders_right_click_creates_root_and_child_without_blocking_rows(cx: &mut TestAppContext) {
    use super::commands::ModalKind;
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.set_view(View::Folders, window, cx));
        window.render_frame(cx);
        assert!(
            window.find("root-drop").bounds().size.height > px(300.),
            "the entire unused Folders area must open the root context menu"
        );
        window.right_click("root-drop", cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(
            window.within("popup-menu").find(0usize).label(),
            Some("New folder at root…")
        );
        window.within("popup-menu").click(0usize, cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            assert!(matches!(&app.modal.as_ref().unwrap().kind, ModalKind::CreateFolder(parent) if parent.is_empty()));
            app.modal.as_ref().unwrap().input.update(cx, |input, cx| input.set_value("Root folder", window, cx));
            app.submit_modal(window, cx);
        });
        window.render_frame(cx);
        let row = window.find("nav-row-Root folder").bounds();
        let blank = window.find("root-drop").bounds();
        assert!(blank.size.height > px(300.));
        assert!((blank.top() - row.bottom()).abs() <= px(1.));
        window.right_click("nav-row-Root folder", cx);
    }).unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        // The first row is a label, then New note and New folder.
        assert_eq!(
            window.within("popup-menu").find(2usize).label(),
            Some("New folder here…")
        );
        window.within("popup-menu").click(2usize, cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            assert!(matches!(&app.modal.as_ref().unwrap().kind, ModalKind::CreateFolder(parent) if parent == "Root folder"));
            app.modal.as_ref().unwrap().input.update(cx, |input, cx| input.set_value("Child", window, cx));
            app.submit_modal(window, cx);
        });
    }).unwrap();
    assert!(f.0.root.join("Root folder/Child").is_dir());
}

#[gpui_kit::test]
fn navigation_folder_range_create_and_move(cx: &mut TestAppContext) {
    let f = Fixture::new();
    for folder in ["Alpha", "Beta", "Gamma"] {
        f.0.create_folder(folder).unwrap();
        f.0.create(folder, format!("{folder} body"), None).unwrap();
    }
    f.0.create(STREAM_FOLDER, "Unrelated open note".into(), None)
        .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Folders, window, cx);
            app.select_row(&"Alpha".into(), cx);
            app.click_row("Beta".into(), true, true, window, cx);
            assert_eq!(app.targets(cx), ["Alpha", "Beta"]);
            assert!(
                !super::tree_moves::find(&app.roots, &"Beta".into())
                    .unwrap()
                    .is_expanded()
            );
            app.selected.clear();
            app.select_row(&"Alpha".into(), cx);
        });
    })
    .unwrap();
    press(cx, window, "shift-j shift-j");
    cx.update_window(window, |_, _, cx| {
        assert_eq!(app.read(cx).targets(cx), ["Alpha", "Beta", "Gamma"]);
    })
    .unwrap();
    press(cx, window, "shift-k");
    cx.update_window(window, |_, _, cx| {
        assert_eq!(app.read(cx).targets(cx), ["Alpha", "Beta"]);
    })
    .unwrap();
    press(cx, window, "shift-j shift-n");
    cx.simulate_input(window, "Projects");
    press(cx, window, "enter");
    cx.update_window(window, |_, _, cx| {
        assert!(f.0.root.join("Projects").is_dir());
        assert_eq!(app.read(cx).targets(cx), ["Alpha", "Beta", "Gamma"]);
        assert_eq!(
            app.read(cx)
                .tree
                .read(cx)
                .selected_item()
                .unwrap()
                .id
                .as_str(),
            "Gamma"
        );
    })
    .unwrap();
    press(cx, window, "m");
    cx.simulate_input(window, "mv");
    press(cx, window, "tab");
    cx.simulate_input(window, "Projects");
    press(cx, window, "enter");
    cx.update_window(window, |_, _, cx| {
        assert!(app.read(cx).error.is_none(), "{:?}", app.read(cx).error);
        for folder in ["Alpha", "Beta", "Gamma"] {
            assert!(!f.0.root.join(folder).exists());
            let path = std::fs::read_dir(f.0.root.join(format!("Projects/{folder}")))
                .unwrap()
                .map(|entry| entry.unwrap().path())
                .find(|path| path.extension().is_some_and(|e| e == "md"))
                .unwrap();
            assert!(
                std::fs::read_to_string(path)
                    .unwrap()
                    .contains(&format!("{folder} body"))
            );
        }
    })
    .unwrap();
    // Selecting both a folder and its child must carry the subtree just once.
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.select_row(&"Projects/Alpha".into(), cx);
            app.tree.update(cx, |tree, cx| tree.focus(window, cx));
        });
    })
    .unwrap();
    press(cx, window, "l shift-j");
    cx.update_window(window, |_, _, cx| {
        assert_eq!(app.read(cx).selected.len(), 2);
        assert_eq!(app.read(cx).targets(cx), ["Projects/Alpha"]);
    })
    .unwrap();
    press(cx, window, "m");
    cx.simulate_input(window, "mv");
    press(cx, window, "tab");
    cx.simulate_input(window, "Collected");
    press(cx, window, "enter");
    assert!(f.0.root.join("Collected/Alpha").is_dir());
    assert!(!f.0.root.join("Projects/Alpha").exists());
}

#[gpui_kit::test]
fn navigation_stream_selection_create_move_and_trash(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let timestamp = type_core::now_ms().unwrap();
    let first =
        f.0.create(STREAM_FOLDER, "one".into(), Some(timestamp + 3))
            .unwrap();
    let second =
        f.0.create(STREAM_FOLDER, "two".into(), Some(timestamp + 2))
            .unwrap();
    let third =
        f.0.create(STREAM_FOLDER, "three".into(), Some(timestamp + 1))
            .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.select_row(&first.clone().into(), cx);
            app.tree.update(cx, |tree, cx| tree.focus(window, cx));
        });
    })
    .unwrap();
    press(cx, window, "shift-j shift-k");
    cx.update_window(window, |_, _, cx| {
        assert_eq!(app.read(cx).targets(cx), [first.clone()]);
        assert!(
            app.read(cx)
                .selected
                .iter()
                .all(|id| !id.starts_with("feed:"))
        );
    })
    .unwrap();
    press(cx, window, "escape");
    // Space marks remain while moving through unselected rows.
    press(cx, window, "space j j space");
    cx.update_window(window, |_, _, cx| {
        let targets = app.read(cx).targets(cx);
        assert_eq!(targets.len(), 2);
        assert!(targets.contains(&first));
        assert!(targets.contains(&third));
        assert!(!targets.contains(&second));
    })
    .unwrap();
    press(cx, window, "n");
    cx.simulate_input(window, "Reading");
    press(cx, window, "enter m");
    cx.simulate_input(window, "mv");
    press(cx, window, "tab");
    cx.simulate_input(window, "Reading");
    press(cx, window, "enter");
    for path in [&first, &third] {
        assert!(!f.0.root.join(path).exists());
        assert!(
            f.0.root
                .join("Reading")
                .join(path.rsplit('/').next().unwrap())
                .is_file()
        );
    }
    assert!(f.0.root.join(&second).is_file());
    // Refocus navigation after Stream advances to the remaining note's editor.
    press(cx, window, "ctrl-w space cmd-backspace");
    assert!(!f.0.root.join(&second).exists());
    assert!(
        f.0.root
            .join(type_core::ARCHIVE_FOLDER)
            .join(second.rsplit('/').next().unwrap())
            .is_file()
    );
}

#[gpui_kit::test]
fn palette_creation_and_actions_describe_the_focused_filesystem_targets(cx: &mut TestAppContext) {
    use super::commands::{Choice, ModalKind};
    let f = Fixture::new();
    f.0.create_folder("Projects").unwrap();
    f.0.create_folder("Other").unwrap();
    let editor_note =
        f.0.create(STREAM_FOLDER, "Unrelated editor note".into(), None)
            .unwrap();
    let root_note = f.0.create("", "Root note".into(), None).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Folders, window, cx);
            app.select_row(&"Projects".into(), cx);
        });
    })
    .unwrap();
    press(cx, window, "cmd-k");
    cx.simulate_input(window, "new folder");
    cx.update_window(window, |_, _, cx| {
        let entries = app.read(cx).entries("new folder", cx);
        assert_eq!(entries[0].label, "New folder inside “Projects”…");
        assert!(matches!(&entries[0].choice, Choice::NewFolder(parent) if parent == "Projects"));
        assert!(
            entries
                .iter()
                .any(|e| matches!(&e.choice, Choice::NewFolder(parent) if parent.is_empty()))
        );
    })
    .unwrap();
    press(cx, window, "enter");
    cx.simulate_input(window, "Ideas");
    press(cx, window, "enter");
    assert!(f.0.root.join("Projects/Ideas").is_dir());
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.select_row(&"Projects".into(), cx);
            app.selected.extend(["Projects".into(), "Other".into()]);
            assert_eq!(app.palette_target_label(cx), "2 folders");
            app.selected.remove("Other");
            app.selected.insert(root_note.clone().into());
            assert_eq!(app.palette_target_label(cx), "1 folder and 1 note");
            app.selected.clear();
            app.tree.update(cx, |tree, cx| tree.focus(window, cx));
        });
    })
    .unwrap();
    press(cx, window, "cmd-k");
    cx.simulate_input(window, "to folder");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert_eq!(app.targets(cx), ["Projects"]);
        assert_eq!(
            app.entries("to folder", cx)[0].label,
            "Move folder “Projects” to folder… (mv)"
        );
    })
    .unwrap();
    press(cx, window, "enter");
    cx.update_window(window, |_, _, cx| {
        assert!(matches!(
            app.read(cx).modal.as_ref().unwrap().kind,
            ModalKind::Palette
        ));
        assert_eq!(app.read(cx).targets(cx), ["Projects"]);
    })
    .unwrap();
    cx.simulate_input(window, "Elsewhere");
    press(cx, window, "enter");
    assert!(f.0.root.join("Elsewhere/Projects/Ideas").is_dir());
    assert!(!f.0.root.join("Projects").exists());
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.selected.insert("Other".into());
            app.open_note(editor_note.clone().into(), true, window, cx);
            app.notes[&app.active]
                .editor
                .as_ref()
                .unwrap()
                .update(cx, |editor, cx| {
                    editor.set_selected_range(0..9, cx);
                });
        });
    })
    .unwrap();
    press(cx, window, "cmd-k");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert_eq!(app.targets(cx), [editor_note.clone()]);
        assert_eq!(app.palette_target_label(cx), "note “Unrelated editor note”");
        assert!(
            app.entries("new folder", cx)
                .iter()
                .all(|e| !e.label.contains("inside"))
        );
        assert_eq!(
            app.entries("to folder", cx)[0].label,
            "Move note “Unrelated editor note” to folder… (mv)"
        );
    })
    .unwrap();
}

#[gpui_kit::test]
fn folders_full_list_keeps_blank_root_context_space(cx: &mut TestAppContext) {
    let f = Fixture::new();
    for index in 0..80 {
        f.0.create_folder(&format!("Folder {index:02}")).unwrap();
    }
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Folders, window, cx);
            app.select_row(&"Folder 79".into(), cx);
        });
        window.render_frame(cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let blank = window.find("root-drop").bounds();
        assert!(blank.size.height >= px(24.));
        assert!(
            blank.size.height <= px(25.),
            "a long tree should use all remaining height"
        );
        assert!(window.find("nav-row-Folder 79").bounds().bottom() <= blank.top() + px(1.));
        window.right_click("root-drop", cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(
            window.within("popup-menu").find(0usize).label(),
            Some("New folder at root…")
        );
    })
    .unwrap();
}

#[gpui_kit::test]
fn rename_updates_tree_and_previews_before_background_refresh(cx: &mut TestAppContext) {
    use super::commands::Choice;
    let f = Fixture::new();
    let note =
        f.0.create("Work/Child", "Title stays visible".into(), None)
            .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(note.clone().into(), false, window, cx);
            let editor_id = app.notes[&app.active].editor.as_ref().unwrap().entity_id();
            app.set_view(View::Folders, window, cx);
            app.select_row(&note.clone().into(), cx);
            app.select_row(&"Work".into(), cx);
            app.execute(Choice::Rename, window, cx);
            app.modal
                .as_ref()
                .unwrap()
                .input
                .update(cx, |input, cx| input.set_value("Renamed", window, cx));
            // Keep refresh unavailable: assertions must pass synchronously, with no polling.
            app.refreshing = true;
            app.submit_modal(window, cx);
            let renamed_note = note.replacen("Work/", "Renamed/", 1);
            assert!(app.error.is_none(), "{:?}", app.error);
            assert!(!super::navigation::contains(&app.nav_items, "Work"));
            assert!(super::navigation::contains(&app.nav_items, &renamed_note));
            assert_eq!(
                app.tree.read(cx).selected_item().unwrap().id.as_str(),
                "Renamed"
            );
            assert!(
                super::tree_moves::find(&app.roots, &"Renamed".into())
                    .unwrap()
                    .is_expanded()
            );
            assert!(
                super::tree_moves::find(&app.roots, &"Renamed/Child".into())
                    .unwrap()
                    .is_expanded()
            );
            assert_eq!(app.active.as_str(), renamed_note);
            assert_eq!(
                app.notes[&app.active].editor.as_ref().unwrap().entity_id(),
                editor_id
            );
            assert_eq!(app.previews[&renamed_note].content, "Title stays visible");
            app.select_row(&renamed_note.clone().into(), cx);
            app.execute(Choice::Rename, window, cx);
            app.modal
                .as_ref()
                .unwrap()
                .input
                .update(cx, |input, cx| input.set_value("new-name", window, cx));
            app.submit_modal(window, cx);
            let new_note = "Renamed/Child/new-name.md";
            assert!(!super::navigation::contains(&app.nav_items, &renamed_note));
            assert!(super::navigation::contains(&app.nav_items, new_note));
            assert_eq!(
                app.tree.read(cx).selected_item().unwrap().label.as_str(),
                "Title stays visible"
            );
            assert_eq!(app.active.as_str(), new_note);
            assert_eq!(app.previews[new_note].path, new_note);
            assert!(!f.0.root.join(renamed_note).exists());
            assert!(f.0.root.join(new_note).is_file());
            app.refreshing = false;
        });
        window.render_frame(cx);
    })
    .unwrap();
}

#[gpui_kit::test]
fn navigation_m_opens_empty_palette_and_mv_tab_starts_at_root(cx: &mut TestAppContext) {
    use super::commands::Choice;
    let f = Fixture::new();
    for folder in ["Source", "Destination/Nested"] {
        f.0.create_folder(folder).unwrap();
    }
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Folders, window, cx);
            app.select_row(&"Source".into(), cx);
        });
    })
    .unwrap();
    press(cx, window, "m");
    cx.update_window(window, |_, _, cx| {
        assert_eq!(
            app.read(cx)
                .modal
                .as_ref()
                .unwrap()
                .palette
                .as_ref()
                .unwrap()
                .read(cx)
                .query(cx),
            ""
        );
    })
    .unwrap();
    cx.simulate_input(window, "mv");
    press(cx, window, "tab");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert_eq!(
            app.modal
                .as_ref()
                .unwrap()
                .palette
                .as_ref()
                .unwrap()
                .read(cx)
                .query(cx),
            "mv "
        );
        let entries = app.entries("mv ", cx);
        assert!(
            entries
                .iter()
                .any(|e| matches!(&e.choice, Choice::Move(path) if path.is_empty()))
        );
        assert!(
            entries
                .iter()
                .any(|e| matches!(&e.choice, Choice::Move(path) if path == "Destination"))
        );
        assert!(entries.iter().all(
            |e| !matches!(&e.choice, Choice::Move(path) if path == "Source" || path.contains('/'))
        ));
    })
    .unwrap();
    cx.simulate_input(window, "Destination");
    press(cx, window, "tab");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        let query = app
            .modal
            .as_ref()
            .unwrap()
            .palette
            .as_ref()
            .unwrap()
            .read(cx)
            .query(cx);
        assert_eq!(query, "mv Destination/");
        assert!(
            app.entries(&query, cx)
                .iter()
                .any(|e| matches!(&e.choice, Choice::Move(path) if path == "Destination/Nested"))
        );
    })
    .unwrap();
}

#[gpui_kit::test]
fn deletion_skips_empty_folders_and_confirms_contents_with_cancel_focused(cx: &mut TestAppContext) {
    use super::commands::{Choice, ModalKind};
    let f = Fixture::new();
    for folder in ["Empty", "Ordered empty", "Hidden content", "Also empty"] {
        f.0.create_folder(folder).unwrap();
    }
    std::fs::write(f.0.root.join("Ordered empty/.notes-order.json"), "{}").unwrap();
    std::fs::write(
        f.0.root.join("Hidden content/attachment.bin"),
        b"not a Markdown note",
    )
    .unwrap();
    let note =
        f.0.create("Full/Child", "Preserve on cancel".into(), None)
            .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Folders, window, cx);
            app.select_row(&"Empty".into(), cx);
            app.execute(Choice::Delete, window, cx);
            assert!(app.modal.is_none());
            assert!(!f.0.root.join("Empty").exists());
            assert!(!super::navigation::contains(&app.nav_items, "Empty"));
            app.selected
                .extend(["Ordered empty".into(), "Also empty".into()]);
            app.execute(Choice::Delete, window, cx);
            assert!(app.modal.is_none());
            assert!(!f.0.root.join("Ordered empty").exists());
            assert!(!f.0.root.join("Also empty").exists());
            app.select_row(&"Full".into(), cx);
        });
    })
    .unwrap();
    press(cx, window, "cmd-shift-backspace");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let modal = app.read(cx).modal.as_ref().unwrap();
        assert!(matches!(modal.kind, ModalKind::Delete(_)));
        assert!(modal.delete_focus.as_ref().unwrap()[0].is_focused(window));
        assert_eq!(window.find("delete-cancel").label(), Some("Cancel"));
        assert_eq!(window.find("delete-confirm").label(), Some("OK"));
        assert!(f.0.root.join(&note).is_file());
    })
    .unwrap();
    press(cx, window, "enter");
    assert!(f.0.root.join(&note).is_file());
    cx.update_window(window, |_, _, cx| assert!(app.read(cx).modal.is_none()))
        .unwrap();
    press(cx, window, "cmd-shift-backspace tab shift-tab enter");
    assert!(f.0.root.join(&note).is_file());
    press(cx, window, "cmd-shift-backspace tab enter");
    assert!(!f.0.root.join("Full").exists());
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            assert!(app.error.is_none(), "{:?}", app.error);
            assert!(!super::navigation::contains(&app.nav_items, "Full"));
            app.select_row(&"Hidden content".into(), cx);
            app.tree.update(cx, |tree, cx| tree.focus(window, cx));
            app.execute(Choice::Delete, window, cx);
            assert!(app.modal.is_some(), "unrecognized content still needs confirmation");
            assert_eq!(app.view, View::Folders);
            assert!(matches!(&app.modal.as_ref().unwrap().kind, ModalKind::Delete(paths) if paths == &["Hidden content"]));
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click("delete-confirm", cx);
    })
    .unwrap();
    cx.run_until_parked();
    assert!(!f.0.root.join("Hidden content").exists());
}

#[gpui_kit::test]
fn sidebar_actions_and_filter_menu_keep_their_behavior(cx: &mut TestAppContext) {
    use super::{Filter, commands::Choice};
    let f = Fixture::new();
    std::fs::write(
        f.0.env.app_data_dir.join("gpui-appearance.json"),
        r#"{"sidebar":true,"rail":false}"#,
    )
    .unwrap();
    let (window, app) = launch(&f, cx);
    let original = cx.read(|cx| app.read(cx).active.clone());
    cx.update_window(window, |_, window, cx| {
        let new = window.find("new").bounds();
        let settings = window.find("settings").bounds();
        let stream = window.find("nav-stream").bounds();
        assert!(window.try_find("writing-timer").is_none());
        assert_eq!(new.left(), stream.left());
        assert_eq!(settings.left(), stream.left());
        assert_eq!(new.size.height, px(32.));
        assert_eq!(settings.size.height, px(32.));
        assert_eq!(window.viewport_size().height - settings.bottom(), px(8.));
        assert_eq!(window.viewport_size().height - settings.center().y, px(24.));
        assert!(new.size.width > px(280.));
        assert!(settings.size.width > px(240.));
        window.right_click("new", cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(
            window.within("popup-menu").find(0usize).label(),
            Some("Start writing timer…")
        );
        window.within("popup-menu").click(0usize, cx);
        assert_eq!(app.read(cx).active, original);
        window.press("escape", cx);
        assert!(!app.read(cx).recording);
        assert!(app.read(cx).capture.is_none());
        assert!(!app.read(cx).busy);
        app.update(cx, |app, cx| {
            app.execute(Choice::Filter(Filter::All), window, cx)
        });
        window.render_frame(cx);
        let filter = window.find("nav-filter").bounds();
        assert_eq!(filter.size.width, filter.size.height);
        assert_eq!(filter.size.height, px(24.));
        let icon = window.find("nav-filter-icon").bounds();
        assert_eq!(icon.size, size(px(14.), px(14.)));
        assert!(filter.contains(&icon.origin) && filter.contains(&icon.bottom_right()));
        window.click("nav-filter", cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(
            window.within("popup-menu").find(3usize).label(),
            Some("Unreviewed")
        );
        window.within("popup-menu").click(3usize, cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(app.read(cx).filter, Filter::Unreviewed);
        let filter = window.find("nav-filter").bounds();
        assert!(filter.size.width > filter.size.height && filter.size.width < px(100.));
        assert_eq!(filter.size.height, px(24.));
        let icon = window.find("nav-filter-icon").bounds();
        assert_eq!(icon.size, size(px(14.), px(14.)));
        assert!(filter.contains(&icon.origin) && filter.contains(&icon.bottom_right()));
        let before = app.read(cx).active.clone();
        window.click_at("new", point(px(270.), px(20.)), cx);
        assert_ne!(app.read(cx).active, before);
        window.click("settings", cx);
        assert!(app.read(cx).settings);
    })
    .unwrap();
    assert_eq!(
        super::Preferences::load(&f.0.env).stream_filter,
        Filter::Active
    );
}

#[gpui_kit::test]
fn settings_hides_capture_pairing_code_until_expanded(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let diagnostics = f.0.env.app_data_dir.join("iroh/sync-diagnostics.log");
    std::fs::create_dir_all(diagnostics.parent().unwrap()).unwrap();
    std::fs::write(&diagnostics, "2026-12-03T00:00:00Z desktop Iroh relay: advertised\n").unwrap();
    let (window, app) = launch_sized(&f, cx, size(px(1150.), px(1900.)));
    let mut server = type_core::local_sync_server_status(&f.0.env).unwrap();
    server.running = true;
    server.ssh_url = Some("ssh://pair-fixture@127.0.0.1:9418/notes".into());
    server.iroh_ticket = Some("fixture-ticket".into());
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.settings = true;
            app.settings_section = super::settings::Section::Sync;
            app.local_server = Some(server);
            cx.notify();
        });
        window.render_frame(cx);
        assert!(window.try_find("phone-pairing-code").is_some());
        assert!(window.try_find("capture-pairing-code").is_none());
        window.click("sync-diagnostics-copy", cx);
        let report = cx.read_from_clipboard().unwrap().text().unwrap();
        assert!(report.contains("desktop Iroh relay: advertised"));
        assert!(!report.contains("pair-fixture"));
        window.click("capture-pairing-toggle", cx);
        window.render_frame(cx);
        assert!(window.try_find("capture-pairing-code").is_some());
    }).unwrap();
}

#[gpui_kit::test]
fn sidebar_sync_hover_and_stop_keep_notes_open(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    // Publish a synthetic running status through the same completion path as Start.
    // No server is bound and no phone or real profile is used.
    let mut running = type_core::local_sync_server_status(&f.0.env).unwrap();
    running.running = true;
    running.ssh_url = Some("ssh://type@127.0.0.1:1234/notes".into());
    running.iroh_ticket = Some("synthetic-ticket".into());
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.run_job("Synthetic start", window, cx, move |_| {
                let mut result = super::jobs::ResultData::message("Started");
                result.server = Some(running);
                Ok(result)
            });
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        assert!(!app.read(cx).settings);
        // Polling correctly reads the actual inactive daemon. Supply the pairing
        // fixture again solely for the hover and stop-click behavior.
        app.update(cx, |app, cx| {
            let status = app.local_server.as_mut().unwrap();
            status.running = true;
            status.ssh_url = Some("ssh://type@127.0.0.1:1234/notes".into());
            cx.notify();
        });
        window.render_frame(cx);
        window.hover("status", cx);
    })
    .unwrap();
    cx.background_executor
        .advance_clock(std::time::Duration::from_millis(600));
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        assert!(window.find("phone-pairing-code").bounds().size.width >= px(220.));
        window.click("status", cx);
        assert!(!app.read(cx).settings);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        assert!(!app.read(cx).busy);
        assert!(!app.read(cx).settings);
        assert!(!app.read(cx).local_server.as_ref().unwrap().running);
        assert_eq!(app.read(cx).status, "Phone sync server stopped");
    })
    .unwrap();
    assert!(!type_core::local_sync_auto_start_enabled(&f.0.env));
}

#[gpui_kit::test]
fn sidebar_sync_start_failure_does_not_open_settings(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        // Fail before Git setup or socket binding, using only the fixture root.
        std::fs::remove_dir_all(&f.0.root).unwrap();
        std::fs::write(&f.0.root, "unavailable folder").unwrap();
        window.click("status", cx);
        assert!(app.read(cx).busy);
        assert!(!app.read(cx).settings);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        assert!(!app.read(cx).busy);
        assert!(!app.read(cx).settings);
        assert!(app.read(cx).error.is_some());
    })
    .unwrap();
}

#[test]
fn application_assets_render_sidebar_icons_with_visible_pixels() {
    use gpui_kit::{AssetSource, SvgRenderer, assets::IconName};
    let renderer = SvgRenderer::new(std::sync::Arc::new(super::AppAssets));
    for icon in [IconName::ListFilter, IconName::Mic] {
        let path = icon.path();
        let bytes = super::AppAssets
            .load(&path)
            .unwrap_or_else(|error| panic!("Missing application icon {path}: {error}"))
            .unwrap_or_else(|| panic!("Missing application icon {path}"));
        let parsed = renderer.parse_svg(&bytes).unwrap();
        let requested = size(gpui_kit::DevicePixels(14), gpui_kit::DevicePixels(14));
        let image = renderer
            .render_parsed(&parsed, gpui_kit::SvgSize::ExactSize(requested))
            .unwrap();
        assert_eq!(image.size(0), requested);
        assert!(
            image
                .as_bytes(0)
                .unwrap()
                .chunks_exact(4)
                .any(|pixel| pixel[3] > 0),
            "Icon {path} must paint visible pixels"
        );
    }
}

#[gpui_kit::test]
fn folder_chrome_and_refresh_use_the_home_editor(cx: &mut TestAppContext) {
    use std::{fs, path::Path};
    let f = Fixture::new();
    let body = "same text β😀\nsecond line\n";
    let note = f.0.create(STREAM_FOLDER, body.into(), None).unwrap();
    let folder = f.0.env.app_data_dir.join("chrome-fixture");
    fs::create_dir_all(&folder).unwrap();
    fs::write(folder.join("file.md"), body).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.prefs.line_numbers = true;
            app.open_note(note.into(), true, window, cx);
        });
        window.render_frame(cx);
        window.render_frame(cx);
        let main = app.read(cx).notes[&app.read(cx).active]
            .editor
            .clone()
            .unwrap();
        let main_gutter =
            main.read(cx).input_bounds().left() - window.find("editor-pane").bounds().left();
        app.update(cx, |app, cx| app.open_folder_path(&folder, window, cx));
        let tab = app.read(cx).current_folder().unwrap();
        tab.update(cx, |tab, cx| {
            let id = tab.entry_id(Path::new("file.md"));
            tab.open_file(id, true, window, cx);
        });
        window.render_frame(cx);
        window.render_frame(cx);
        let editor = tab.read(cx).current_editor().unwrap();
        assert_eq!(
            editor.read(cx).input_bounds().left() - window.find("editor-pane").bounds().left(),
            main_gutter
        );
        let sidebar = window.find("folder-sidebar").bounds();
        let content = window.find("folder-content-pane").bounds();
        assert_eq!(sidebar.top(), px(0.));
        assert_eq!(content.top(), px(0.));
        let tabs = window.find("workspace-tabs").bounds();
        assert_eq!(tabs.top(), px(28.));
        assert_eq!(tabs.size.height, px(36.));
        assert_eq!(tabs.left(), px(0.));
        for y in [px(14.), px(46.)] {
            let probe = point(content.left(), y).scale(window.scale_factor());
            let top = window
                .painted_quads()
                .into_iter()
                .filter(|quad| quad.bounds.contains(&probe))
                .filter(|quad| {
                    quad.background
                        .as_solid()
                        .is_some_and(|color| color.a == 1.)
                })
                .max_by_key(|quad| quad.order)
                .unwrap();
            assert_eq!(
                top.background,
                super::Theme::global(cx).background.into(),
                "the pane divider must not show through either top row"
            );
        }
        assert_eq!(
            window.find("folder-sidebar-header").bounds().top(),
            tabs.bottom()
        );
        assert!(window.try_find("folder-editor-footer").is_none());
        assert!(window.try_find("folder-sidebar-footer").is_none());
        let saved = window.find("folder-save-state").bounds();
        assert!(saved.bottom() <= content.bottom());
        assert!(saved.top() > content.bottom() - px(40.));
        assert!(saved.left() > content.right() - px(100.));
        fs::write(folder.join("file.md"), "updated from disk β😀").unwrap();
        fs::write(folder.join("new-config.json"), "{}").unwrap();
        window.click("folder-refresh", cx);
        assert_eq!(editor.read(cx).value().as_ref(), "updated from disk β😀");
        assert_eq!(
            tab.read(cx).current_editor().unwrap().entity_id(),
            editor.entity_id()
        );
        assert!(
            !tab.read(cx)
                .entry_id(Path::new("new-config.json"))
                .is_empty()
        );
        window.render_frame(cx);
        let folder_tab_id = format!("workspace-tab-{:?}", tab.entity_id());
        let tab_before_resize = window.find(folder_tab_id.clone()).bounds();
        let main_tab = window.find("workspace-main").bounds();
        assert!(tab_before_resize.left() >= main_tab.right());
        assert!(
            tab_before_resize.left() - main_tab.right() < px(12.),
            "folder tabs sit directly beside Type"
        );
        let panes = app.read(cx).pane_state.clone();
        panes.update(cx, |panes, cx| panes.resize_panel(0, px(410.), window, cx));
        window.render_frame(cx);
        window.render_frame(cx);
        let content = window.find("folder-content-pane").bounds();
        assert_eq!(
            window.find(folder_tab_id.clone()).bounds(),
            tab_before_resize,
            "resizing the sidebar must not move workspace tabs"
        );
        window.click("workspace-main", cx);
        assert!(
            app.read(cx).active_folder.is_none(),
            "native tab click returns Home"
        );
        window.render_frame(cx);
        window.render_frame(cx);
        let main_pane = window.find("content-pane").bounds();
        assert_eq!(main_pane.top(), px(0.));
        assert_eq!(
            main_pane.left(),
            content.left(),
            "pane widths survive workspace switching"
        );
        assert_eq!(window.find(folder_tab_id).bounds(), tab_before_resize);
        window.click(format!("workspace-close-{:?}", tab.entity_id()), cx);
        assert!(app.read(cx).folder_tabs.is_empty());
        assert!(
            app.read(cx).active_folder.is_none(),
            "close does not select its folder tab"
        );
        window.render_frame(cx);
        assert!(window.try_find("workspace-tabs").is_none());
    })
    .unwrap();
}

#[gpui_kit::test]
fn ordinary_folder_tabs_preserve_main_and_save_real_files_without_profile_setup(
    cx: &mut TestAppContext,
) {
    use std::{fs, path::Path};
    let f = Fixture::new();
    let main_path =
        f.0.create(STREAM_FOLDER, "# Main note".into(), None)
            .unwrap();
    let folder = f.0.env.app_data_dir.join("ordinary-folder");
    fs::create_dir_all(folder.join("nested")).unwrap();
    fs::write(
        folder.join("note.md"),
        "---\nid: untouched\n---\n# Original\n",
    )
    .unwrap();
    fs::write(folder.join("nested/plain.txt"), "Привет 😀").unwrap();
    fs::write(folder.join("image.png"), [0, 1, 2]).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(main_path.clone().into(), true, window, cx);
        });
        window.render_frame(cx);
        assert!(window.try_find("workspace-tabs").is_none());
        let profile_id = app.read(cx).profiles.active_profile_id.clone();
        app.update(cx, |app, cx| app.open_folder_path(&folder, window, cx));
        window.render_frame(cx);
        assert!(window.find("workspace-tabs").visible());
        let tab = app.read(cx).current_folder().unwrap();
        tab.update(cx, |tab, cx| {
            let id = tab.entry_id(Path::new("note.md"));
            tab.open_file(id, true, window, cx);
            let editor = tab.current_editor().unwrap();
            assert_eq!(
                editor.read(cx).value().as_ref(),
                "---\nid: untouched\n---\n# Original\n"
            );
            editor.update(cx, |editor, cx| {
                editor.set_value("---\nid: untouched\n---\n# Edited β😀\n", window, cx)
            });
        });
        app.update(cx, |app, cx| app.switch_workspace(None, window, cx));
        assert_eq!(app.read(cx).active.as_ref(), main_path);
        assert_eq!(app.read(cx).profiles.active_profile_id, profile_id);
        assert_eq!(
            fs::read_to_string(folder.join("note.md")).unwrap(),
            "---\nid: untouched\n---\n# Edited β😀\n"
        );
        app.update(cx, |app, cx| {
            app.open_folder_path(&folder.join("."), window, cx)
        });
        assert_eq!(
            app.read(cx).folder_tabs.len(),
            1,
            "same canonical folder reuses its tab"
        );
        tab.update(cx, |tab, cx| {
            let nested = tab.entry_id(Path::new("nested"));
            tab.toggle_directory(&nested, Some(true), window, cx);
            let text = tab.entry_id(Path::new("nested/plain.txt"));
            tab.open_file(text, true, window, cx);
            tab.current_editor()
                .unwrap()
                .update(cx, |editor, cx| editor.set_value("", window, cx));
            let unsupported = tab.entry_id(Path::new("image.png"));
            tab.open_file(unsupported, true, window, cx);
            assert!(tab.current_editor().is_none());
        });
        assert!(
            folder.join("nested/plain.txt").is_file(),
            "empty ordinary files are not deleted"
        );
        assert_eq!(
            fs::read_to_string(folder.join("nested/plain.txt")).unwrap(),
            ""
        );
        assert!(!folder.join("_system").exists());
        assert!(!folder.join(".type").exists());
        assert!(!folder.join(".git").exists());
        app.update(cx, |app, cx| app.close_folder(tab.entity_id(), window, cx));
        window.render_frame(cx);
        assert!(window.try_find("workspace-tabs").is_none());
        assert!(app.read(cx).current_folder().is_none());
    })
    .unwrap();
}

#[gpui_kit::test]
fn folder_conflicts_keep_the_tab_and_draft_and_block_quit_and_updates(cx: &mut TestAppContext) {
    use std::{fs, path::Path};
    let f = Fixture::new();
    let folder = f.0.env.app_data_dir.join("ordinary-folder");
    fs::create_dir_all(&folder).unwrap();
    fs::write(folder.join("note.txt"), "original").unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.open_folder_path(&folder, window, cx));
        let tab = app.read(cx).current_folder().unwrap();
        tab.update(cx, |tab, cx| {
            tab.open_file(tab.entry_id(Path::new("note.txt")), true, window, cx);
            tab.current_editor()
                .unwrap()
                .update(cx, |editor, cx| editor.set_value("local draft", window, cx));
        });
        fs::write(folder.join("note.txt"), "external change").unwrap();
        app.update(cx, |app, cx| {
            app.close_folder(tab.entity_id(), window, cx);
            assert_eq!(app.folder_tabs.len(), 1);
            assert_eq!(app.active_folder, Some(tab.entity_id()));
            assert!(app.flush(false, cx).is_err());
            assert!(!app.prepare_update(cx));
        });
        assert_eq!(
            tab.read(cx)
                .current_editor()
                .unwrap()
                .read(cx)
                .value()
                .as_ref(),
            "local draft"
        );
        assert_eq!(
            fs::read_to_string(folder.join("note.txt")).unwrap(),
            "external change"
        );
    })
    .unwrap();
}

#[gpui_kit::test]
fn external_folder_shortcuts_cannot_create_or_delete_profile_notes(cx: &mut TestAppContext) {
    use std::{fs, path::Path};
    let f = Fixture::new();
    let main_path =
        f.0.create(STREAM_FOLDER, "# Main note".into(), None)
            .unwrap();
    let folder = f.0.env.app_data_dir.join("ordinary-folder");
    fs::create_dir_all(&folder).unwrap();
    fs::write(folder.join("plain.txt"), "hello").unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.open_folder_path(&folder, window, cx));
        let tab = app.read(cx).current_folder().unwrap();
        tab.update(cx, |tab, cx| {
            tab.open_file(tab.entry_id(Path::new("plain.txt")), true, window, cx)
        });
    })
    .unwrap();
    press(cx, window, "cmd-n cmd-backspace cmd-shift-backspace cmd-k");
    assert_eq!(
        f.0.notes().unwrap().read_note(&main_path).unwrap(),
        "# Main note"
    );
    assert_eq!(
        fs::read_to_string(folder.join("plain.txt")).unwrap(),
        "hello"
    );
    // Cmd+K opens, but only with commands that never touch profile notes.
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert!(app.modal.is_some());
        let labels: Vec<_> = app.entries("", cx).into_iter().map(|e| e.label).collect();
        assert_eq!(labels, ["Toggle line numbers", "Toggle Markdown preview", "Toggle light / dark theme"]);
        assert!(app.entries("mv ", cx).iter().all(|e| !e.label.starts_with("Move")));
    })
    .unwrap();
}

#[gpui_kit::test]
fn arbitrary_text_files_accept_native_input_and_vim_and_autosave(cx: &mut TestAppContext) {
    use std::{fs, path::Path};
    let f = Fixture::new();
    let folder = f.0.env.app_data_dir.join("ordinary-folder");
    fs::create_dir_all(&folder).unwrap();
    fs::write(folder.join("mcp.json"), "hello").unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.open_folder_path(&folder, window, cx));
        let tab = app.read(cx).current_folder().unwrap();
        tab.update(cx, |tab, cx| {
            tab.open_file(tab.entry_id(Path::new("mcp.json")), true, window, cx)
        });
        window.render_frame(cx);
    })
    .unwrap();
    press(cx, window, "i");
    cx.update_window(window, |_, window, cx| window.input("Привет 😀 ", cx))
        .unwrap();
    cx.run_until_parked();
    press(cx, window, "escape cmd-s");
    assert_eq!(
        fs::read_to_string(folder.join("mcp.json")).unwrap(),
        "Привет 😀 hello"
    );
    cx.update_window(window, |_, window, cx| {
        let tab = app.read(cx).current_folder().unwrap();
        tab.update(cx, |tab, cx| {
            let editor = tab.current_editor().unwrap();
            editor.update(cx, |editor, cx| editor.set_value("autosaved", window, cx));
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.executor()
        .advance_clock(std::time::Duration::from_millis(500));
    cx.run_until_parked();
    assert_eq!(
        fs::read_to_string(folder.join("mcp.json")).unwrap(),
        "autosaved"
    );
}

#[gpui_kit::test]
fn ordinary_folder_preserves_vim_history_and_half_page_movement(cx: &mut TestAppContext) {
    use std::{fs, path::Path};
    let f = Fixture::new();
    let folder = f.0.env.app_data_dir.join("folder-vim-release-fixture");
    fs::create_dir_all(&folder).unwrap();
    let original = (0..80)
        .map(|n| format!("line {n} β😀\n"))
        .collect::<String>();
    fs::write(folder.join("note.txt"), &original).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.open_folder_path(&folder, window, cx));
        let tab = app.read(cx).current_folder().unwrap();
        tab.update(cx, |tab, cx| {
            tab.open_file(tab.entry_id(Path::new("note.txt")), true, window, cx)
        });
    })
    .unwrap();
    cx.run_until_parked();
    press(cx, window, "i");
    cx.simulate_input(window, "Привет 🦀 ");
    press(cx, window, "escape u");
    cx.update_window(window, |_, _, cx| {
        let tab = app.read(cx).current_folder().unwrap();
        let editor = tab.read(cx).current_editor().unwrap();
        assert_eq!(editor.read(cx).value().as_ref(), original);
        assert!(!editor.read(cx).is_editable());
    })
    .unwrap();
    press(cx, window, "ctrl-r cmd-s");
    assert_eq!(
        fs::read_to_string(folder.join("note.txt")).unwrap(),
        format!("Привет 🦀 {original}")
    );
    press(cx, window, "g g 3 ctrl-d");
    cx.update_window(window, |_, _, cx| {
        use gpui_kit::base::input::RopeExt;
        let tab = app.read(cx).current_folder().unwrap();
        let editor = tab.read(cx).current_editor().unwrap();
        let state = editor.read(cx);
        assert_eq!(state.text().offset_to_position(state.cursor()).line, 3);
        assert_eq!(state.scroll_offset().y, px(0.));
        assert!(!state.is_editable());
    })
    .unwrap();
}

fn queue_pushes(app: &mut TypeApp, roots: Vec<std::path::PathBuf>) {
    let (send, receive) = std::sync::mpsc::channel();
    for root in roots {
        send.send(type_core::LocalSyncEvent::Push { root }).unwrap();
    }
    app.sync_events = receive;
}

#[gpui_kit::test]
fn incoming_push_coalesces_busy_refresh_and_preserves_dirty_baseline(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let dirty =
        f.0.create(STREAM_FOLDER, "original draft baseline".into(), None)
            .unwrap();
    let clean =
        f.0.create(STREAM_FOLDER, "clean before push".into(), None)
            .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(dirty.clone().into(), true, window, cx);
            app.notes[&app.active]
                .editor
                .as_ref()
                .unwrap()
                .update(cx, |editor, cx| {
                    editor.set_value("unsaved local draft", window, cx)
                });
            app.notes.get_mut(&app.active).unwrap().dirty = true;
            app.busy = true;
            f.0.notes()
                .unwrap()
                .write_note(&dirty, "incoming competing body")
                .unwrap();
            f.0.notes()
                .unwrap()
                .write_note(&clean, "incoming clean body")
                .unwrap();
            queue_pushes(
                app,
                vec![
                    f.0.root.clone(),
                    f.0.root.clone(),
                    f.0.root.join("old-profile"),
                ],
            );
            app.drain_sync_events(window, cx);
            assert!(app.refresh_pending);
            assert!(!app.refreshing);
            app.busy = false;
            app.refresh(window, cx);
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert_eq!(app.previews[&clean].content, "incoming clean body");
        let note = &app.notes[dirty.as_str()];
        assert!(note.dirty);
        assert_eq!(note.saved_body, "original draft baseline");
        assert_eq!(
            note.editor.as_ref().unwrap().read(cx).value().as_ref(),
            "unsaved local draft"
        );
        assert_eq!(app.active.as_str(), dirty);
        assert!(!app.refresh_pending);
        assert!(app.processing_task.is_none());
        assert!(app.handwriting_jobs.is_none());
        assert!(!app.import_running);
    })
    .unwrap();
}

#[gpui_kit::test]
fn incoming_push_reconciles_home_with_active_folder_and_survives_lock(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let note =
        f.0.create(STREAM_FOLDER, "before push".into(), None)
            .unwrap();
    let folder = f.0.env.app_data_dir.join("ordinary");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join("plain.md"), "ordinary").unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_folder_path(&folder, window, cx);
            assert!(app.active_folder.is_some());
            f.0.notes()
                .unwrap()
                .write_note(&note, "received while folder active")
                .unwrap();
            queue_pushes(app, vec![f.0.root.clone()]);
            app.locked = true;
            app.drain_sync_events(window, cx);
            assert!(app.refresh_pending);
            assert!(!app.refreshing);
            app.locked = false;
            app.refresh(window, cx);
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert!(app.active_folder.is_some());
        assert_eq!(app.previews[&note].content, "received while folder active");
        assert!(!app.refresh_pending);
    })
    .unwrap();
    // A notification from a different root cannot trigger or change this profile.
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            queue_pushes(app, vec![f.0.root.join("old-profile")]);
            app.drain_sync_events(window, cx);
            assert!(!app.refreshing);
            assert!(!app.refresh_pending);
        });
    })
    .unwrap();
}

#[gpui_kit::test]
fn stale_reconcile_keeps_pending_and_idle_poll_does_not_scan_processing(cx: &mut TestAppContext) {
    let f = Fixture::new();
    f.0.create(STREAM_FOLDER, "original".into(), None).unwrap();
    let (window, app) = launch(&f, cx);
    // Launch queues pending recordings once; idle work must not scan again.
    cx.run_until_parked();
    let scans = super::jobs::PROCESSING_SCANS.load(std::sync::atomic::Ordering::SeqCst);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.refresh(window, cx);
            app.revision += 1; // edit after the background snapshot started
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        assert!(app.read(cx).refresh_pending);
    })
    .unwrap();
    cx.background_executor
        .advance_clock(std::time::Duration::from_millis(200));
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        assert!(!app.read(cx).refresh_pending);
        assert!(!app.read(cx).refreshing);
        assert_eq!(
            super::jobs::PROCESSING_SCANS.load(std::sync::atomic::Ordering::SeqCst),
            scans
        );
        assert!(app.read(cx).processing_updated.is_none());
        assert!(app.read(cx).processing_task.is_none());
    })
    .unwrap();
}

fn synthetic_image(format: image::ImageFormat) -> Vec<u8> {
    let mut bytes = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(image::RgbaImage::from_pixel(
        8,
        4,
        image::Rgba([200, 40, 40, 255]),
    ))
    .write_to(&mut bytes, format)
    .unwrap();
    bytes.into_inner()
}

#[gpui_kit::test]
fn pasted_and_dropped_images_are_stored_linked_and_previewed(cx: &mut TestAppContext) {
    use gpui_kit::{ClipboardEntry, ClipboardItem, ExternalPaths, Image, ImageFormat};
    let f = Fixture::new();
    let path =
        f.0.create(STREAM_FOLDER, "first line".into(), None)
            .unwrap();
    let (window, app) = launch(&f, cx);
    let png = synthetic_image(image::ImageFormat::Png);
    cx.write_to_clipboard(ClipboardItem {
        entries: vec![ClipboardEntry::Image(Image::from_bytes(
            ImageFormat::Png,
            png.clone(),
        ))],
    });
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(path.clone().into(), true, window, cx)
        });
        window.render_frame(cx);
        let editor = app.read(cx).notes[&app.read(cx).active]
            .editor
            .clone()
            .unwrap();
        editor.update(cx, |state, cx| state.set_selected_range(10..10, cx));
    })
    .unwrap();
    press(
        cx,
        window,
        if cfg!(target_os = "macos") {
            "cmd-v"
        } else {
            "ctrl-v"
        },
    );
    let (body, target) = cx
        .update_window(window, |_, _, cx| {
            let app = app.read(cx);
            let body = app.notes[&app.active]
                .editor
                .as_ref()
                .unwrap()
                .read(cx)
                .value()
                .to_string();
            (body.clone(), body.lines().nth(1).unwrap().to_string())
        })
        .unwrap();
    assert!(
        target.starts_with("![](/_system/_attachments/") && target.ends_with(".png)"),
        "{body:?}"
    );
    assert_eq!(body, format!("first line\n{target}\n"));
    let stored = f.0.root.join(&target[5..target.len() - 1]);
    assert_eq!(std::fs::read(&stored).unwrap(), png);

    // Dropped TIFF files are converted so every client can show them.
    let tiff = f.0.env.app_data_dir.join("drop.tiff");
    std::fs::write(&tiff, synthetic_image(image::ImageFormat::Tiff)).unwrap();
    let text = f.0.env.app_data_dir.join("notes.txt");
    std::fs::write(&text, "x").unwrap();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.drop_images(&ExternalPaths(vec![text.clone()].into()), window, cx);
            assert!(app.error.take().unwrap().contains("Only images"));
            app.drop_images(&ExternalPaths(vec![tiff.clone()].into()), window, cx);
            assert!(app.error.is_none());
            let note = &app.notes[&app.active];
            assert_eq!(note.images.len(), 2);
            assert!(note.images.iter().all(|(_, path)| path.is_file()));
        });
    })
    .unwrap();
    let stored: Vec<_> = std::fs::read_dir(f.0.root.join(type_core::ATTACHMENTS_STORAGE_FOLDER))
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .collect();
    assert_eq!(stored.len(), 2);
    assert!(stored.iter().all(|path| path.extension().unwrap() == "png"));

    // Away from the cursor line, the source is covered by the decoded preview.
    cx.update_window(window, |_, window, cx| {
        let editor = app.read(cx).notes[&app.read(cx).active]
            .editor
            .clone()
            .unwrap();
        editor.update(cx, |state, cx| state.set_selected_range(0..0, cx));
        window.render_frame(cx);
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let editor = app.read(cx).notes[&app.read(cx).active]
            .editor
            .clone()
            .unwrap();
        let state = editor.read(cx);
        let line = state
            .range_to_bounds(&(11..11))
            .unwrap()
            .top()
            .scale(window.scale_factor());
        let background: gpui_kit::Background = super::Theme::global(cx).background.into();
        assert!(
            window
                .painted_quads()
                .iter()
                .any(|quad| quad.background == background
                    && (quad.bounds.top() - line).0.abs() <= 1.),
            "image line is not covered by its preview"
        );
        // On the cursor line the Markdown source stays visible and editable.
        editor.update(cx, |state, cx| state.set_selected_range(12..12, cx));
        window.render_frame(cx);
        assert!(
            !window
                .painted_quads()
                .iter()
                .any(|quad| quad.background == background
                    && (quad.bounds.top() - line).0.abs() <= 1.),
            "cursor line must show its source"
        );
    })
    .unwrap();
}

#[gpui_kit::test]
fn pinned_folders_repeat_first_sync_to_disk_and_act_on_real_paths(cx: &mut TestAppContext) {
    use super::commands::Choice;
    let f = Fixture::new();
    let note =
        f.0.create("projects/type", "Type plan".into(), None)
            .unwrap();
    f.0.create("Work", "Other".into(), None).unwrap();
    std::fs::write(f.0.root.join("AGENTS.md"), "# Agents\n").unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Folders, window, cx);
            app.execute(Choice::TogglePin("projects/type".into()), window, cx);
            assert_eq!(app.roots[0].id.as_ref(), "pin:projects/type");
            assert!(app.roots.iter().any(|i| i.id.as_ref() == "projects"));
            assert!(app.roots.iter().all(|i| i.id.as_ref() != "AGENTS.md"));
            assert_eq!(type_core::load_pinned_folders(&f.0.root), ["projects/type"]);
            let pinned_note: gpui_kit::SharedString = format!("pin:{note}").into();
            app.click_row("pin:projects/type".into(), true, false, window, cx);
            app.click_row(pinned_note.clone(), false, false, window, cx);
            assert_eq!(app.active.as_ref(), note);
            app.navigation_focused = true;
            app.select_row(&pinned_note, cx);
            assert_eq!(app.targets(cx), [note.clone()]);
            app.remap("projects/type", "projects/type2");
            assert_eq!(
                type_core::load_pinned_folders(&f.0.root),
                ["projects/type2"]
            );
            app.execute(Choice::TogglePin("projects/type2".into()), window, cx);
            assert!(type_core::load_pinned_folders(&f.0.root).is_empty());
            assert!(!app.roots[0].id.starts_with("pin:"));
        });
    })
    .unwrap();
}

#[gpui_kit::test]
fn day_moves_regroup_early_notes_without_touching_files(cx: &mut TestAppContext) {
    use super::commands::Choice;
    use super::navigation::{self, Item};
    use chrono::TimeZone;
    let f = Fixture::new();
    let day = chrono::NaiveDate::from_ymd_opt(2026, 1, 14).unwrap();
    let at = |day: chrono::NaiveDate, hour| {
        chrono::Local
            .from_local_datetime(&day.and_hms_opt(hour, 0, 0).unwrap())
            .single()
            .unwrap()
            .timestamp_millis()
    };
    let create = |title: &str, ms| f.0.create(STREAM_FOLDER, title.into(), Some(ms)).unwrap();
    let late = create("late evening", at(day.pred_opt().unwrap(), 22));
    let one = create("one am", at(day, 1));
    let three = create("three am", at(day, 3));
    let four = create("four am", at(day, 4));
    let noon = create("noon", at(day, 12));
    let body = std::fs::read_to_string(f.0.root.join(&four)).unwrap();
    fn day_notes(items: &[Item], day: chrono::NaiveDate) -> Vec<String> {
        let id = format!("feed:day:{}", day.format("%Y-%m-%d"));
        for item in items {
            if item.id == id {
                let mut notes: Vec<_> = item.children.iter().map(|i| i.id.clone()).collect();
                notes.sort();
                return notes;
            }
            let found = day_notes(&item.children, day);
            if !found.is_empty() {
                return found;
            }
        }
        vec![]
    }
    let sorted = |mut v: Vec<String>| {
        v.sort();
        v
    };
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.set_view(View::Feed, window, cx);
            let yesterday = day.pred_opt().unwrap();
            assert_eq!(day_notes(&app.nav_items, yesterday), [late.clone()]);
            app.navigation_focused = true;
            app.select_row(&four.clone().into(), cx);
            let labels: Vec<_> = app
                .entries("day", cx)
                .into_iter()
                .map(|e| e.choice)
                .collect();
            assert!(labels.iter().any(|c| matches!(c, Choice::PreviousDay)));
            assert!(!labels.iter().any(|c| matches!(c, Choice::NextDay)));
            app.execute(Choice::PreviousDay, window, cx);
            assert_eq!(
                day_notes(&app.nav_items, yesterday),
                sorted(vec![late.clone(), one.clone(), three.clone(), four.clone()])
            );
            assert_eq!(day_notes(&app.nav_items, day), [noon.clone()]);
            assert_eq!(type_core::load_day_cutoffs(&f.0.root), [at(day, 4)]);
            assert_eq!(std::fs::read_to_string(f.0.root.join(&four)).unwrap(), body);
            assert!(
                app.entries("day", cx)
                    .iter()
                    .any(|e| matches!(e.choice, Choice::NextDay))
            );
            app.select_row(&three.clone().into(), cx);
            app.execute(Choice::NextDay, window, cx);
            assert_eq!(
                day_notes(&app.nav_items, yesterday),
                sorted(vec![late.clone(), one.clone()])
            );
            assert_eq!(
                day_notes(&app.nav_items, day),
                sorted(vec![three.clone(), four.clone(), noon.clone()])
            );
            assert!(navigation::day_shifted(at(day, 1), &app.day_cutoffs));
            app.select_row(&one.clone().into(), cx);
            app.execute(Choice::NextDay, window, cx);
            assert!(type_core::load_day_cutoffs(&f.0.root).is_empty());
            assert_eq!(day_notes(&app.nav_items, yesterday), [late.clone()]);
        });
    })
    .unwrap();
}

#[gpui_kit::test]
fn palette_flags_and_tags_multiple_notes_and_active_hides_reflections(cx: &mut TestAppContext) {
    use super::commands::Choice;
    use super::navigation::{self, Filter};
    let f = Fixture::new();
    let a =
        f.0.create(STREAM_FOLDER, "First thought".into(), None)
            .unwrap();
    let b =
        f.0.create(STREAM_FOLDER, "Second thought".into(), None)
            .unwrap();
    let (window, app) = launch(&f, cx);
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.navigation_focused = true;
            app.selected.insert(a.clone().into());
            app.selected.insert(b.clone().into());
            let entries = app.entries("fl refl", cx);
            assert_eq!(entries[0].label, "Flag 2 notes · reflection");
            assert!(
                app.entries("", cx)
                    .iter()
                    .any(|e| e.label == "Flag 2 notes… (fl)")
            );
            assert!(
                app.entries("", cx)
                    .iter()
                    .any(|e| e.label == "Tag 2 notes… (tag)")
            );
            app.execute(Choice::Flag("reflection".into()), window, cx);
            for path in [&a, &b] {
                let raw = std::fs::read_to_string(f.0.root.join(path)).unwrap();
                assert!(raw.contains("reflection: true"), "{raw}");
                assert!(raw.ends_with("thought"), "body is untouched: {raw}");
            }
            assert_eq!(app.filter, Filter::Active);
            assert!(!navigation::contains(&app.nav_items, &a));
            app.execute(Choice::Filter(Filter::Reflections), window, cx);
            assert!(navigation::contains(&app.nav_items, &a));
            assert!(navigation::contains(&app.nav_items, &b));
            app.navigation_focused = true;
            app.selected.clear();
            app.selected.insert(a.clone().into());
            app.execute(Choice::Tag("work".into()), window, cx);
            assert_eq!(
                f.0.notes().unwrap().get_note_meta(&a).unwrap().tags,
                Some(vec!["work".into()])
            );
            app.navigation_focused = true;
            app.selected.insert(a.clone().into());
            app.execute(Choice::Flag("reflection".into()), window, cx);
            assert!(
                !std::fs::read_to_string(f.0.root.join(&a))
                    .unwrap()
                    .contains("reflection")
            );
        });
    })
    .unwrap();
}

#[gpui_kit::test]
fn dragged_root_folders_hit_rendered_rows_reorder_and_nest(cx: &mut TestAppContext) {
    use super::tree_moves::{self, Placement};
    let f = Fixture::new();
    for name in ["Alpha", "Beta", "Gamma"] {
        f.0.create_folder(name).unwrap();
    }
    let (window, app) = launch(&f, cx);
    let order = cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.set_view(View::Folders, window, cx));
        window.render_frame(cx);
        let ids = |app: &TypeApp| app.roots.iter().map(|i| i.id.to_string()).collect::<Vec<_>>();
        let order = app.read_with(cx, |app, _| ids(app));
        // Drag hit testing maps viewport y to rows; it must agree with layout.
        let top = window.find(format!("nav-row-{}", order[0])).bounds().top();
        for (index, id) in order.iter().enumerate() {
            let row = window.find(format!("nav-row-{id}")).bounds();
            assert_eq!(row.size.height, px(tree_moves::ROW_HEIGHT));
            let middle = f32::from(row.top() - top) + tree_moves::ROW_HEIGHT / 2.;
            let (hit, fraction) = tree_moves::row_at(middle);
            assert_eq!(hit, index);
            assert_eq!(tree_moves::placement_at(fraction, true), Placement::Inside);
        }
        (order, ids)
    })
    .unwrap();
    let (order, ids) = order;
    let (first, last) = (order[0].clone(), order[2].clone());
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.move_row(last.clone().into(), Some(first.clone().into()), Placement::Before, window, cx);
            assert_eq!(app.error, None);
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, window, cx| {
        assert_eq!(app.read_with(cx, |app, _| ids(app)), [last.clone(), first.clone(), order[1].clone()]);
        app.update(cx, |app, cx| {
            app.move_row(order[1].clone().into(), Some(last.clone().into()), Placement::Inside, window, cx);
            assert_eq!(app.error, None);
        });
    })
    .unwrap();
    cx.run_until_parked();
    assert!(f.0.root.join(&last).join(&order[1]).is_dir());
    assert!(!f.0.root.join(&order[1]).exists());
    cx.update_window(window, |_, _, cx| {
        assert_eq!(app.read_with(cx, |app, _| ids(app)), [last.clone(), first.clone()]);
    })
    .unwrap();
    // Sibling folders inside a folder reorder the same way.
    for name in ["One", "Two", "Three"] {
        f.0.create_folder(&format!("{first}/{name}")).unwrap();
    }
    let children = |app: &TypeApp| {
        tree_moves::find(&app.roots, &first.clone().into())
            .unwrap()
            .children
            .iter()
            .map(|i| i.id.to_string())
            .collect::<Vec<_>>()
    };
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.refresh(window, cx));
    })
    .unwrap();
    cx.run_until_parked();
    let nested = cx
        .update_window(window, |_, _, cx| app.read_with(cx, |app, _| children(app)))
        .unwrap();
    assert_eq!(nested.len(), 3);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.move_row(nested[0].clone().into(), Some(nested[2].clone().into()), Placement::After, window, cx);
            assert_eq!(app.error, None);
        });
    })
    .unwrap();
    cx.run_until_parked();
    cx.update_window(window, |_, _, cx| {
        assert_eq!(
            app.read_with(cx, |app, _| children(app)),
            [nested[1].clone(), nested[2].clone(), nested[0].clone()]
        );
    })
    .unwrap();
}

#[gpui_kit::test]
fn markdown_preview_replaces_the_editor_and_blocks_hidden_vim_edits(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let body = "## Steps\n\n| No | Step |\n| --- | --- |\n| 1 | First<br>- item |\n";
    let path = f.0.create(STREAM_FOLDER, body.into(), None).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(path.clone().into(), true, window, cx)
        });
        window.render_frame(cx);
        assert!(window.try_find("editor-pane").is_some());
    })
    .unwrap();
    let primary = if cfg!(target_os = "macos") {
        "cmd-e"
    } else {
        "ctrl-e"
    };
    press(cx, window, primary);
    // Vim Normal keys must not edit the hidden buffer.
    press(cx, window, "x d d");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        assert!(app.read(cx).preview);
        assert!(window.try_find("note-preview").is_some());
        assert!(window.try_find("editor-pane").is_none());
        let app = app.read(cx);
        let text = app.notes[&app.active]
            .editor
            .as_ref()
            .unwrap()
            .read(cx)
            .value();
        assert_eq!(text.as_ref(), body);
    })
    .unwrap();
    press(cx, window, "escape");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        assert!(!app.read(cx).preview);
        assert!(window.try_find("editor-pane").is_some());
        let app = app.read(cx);
        let editor = app.notes[&app.active].editor.as_ref().unwrap();
        assert!(editor.focus_handle(cx).is_focused(window));
    })
    .unwrap();
}

#[gpui_kit::test]
fn ordinary_folder_palette_is_folder_safe_and_previews_markdown(cx: &mut TestAppContext) {
    use std::{fs, path::Path};
    let f = Fixture::new();
    let folder = f.0.env.app_data_dir.join("ordinary-folder");
    fs::create_dir_all(&folder).unwrap();
    let body = "| No | Step |\n| --- | --- |\n| 1 | First<br>- item |\n";
    fs::write(folder.join("roadmap.md"), body).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.open_folder_path(&folder, window, cx));
        let tab = app.read(cx).current_folder().unwrap();
        tab.update(cx, |tab, cx| {
            tab.open_file(tab.entry_id(Path::new("roadmap.md")), true, window, cx)
        });
        window.render_frame(cx);
    })
    .unwrap();
    let mac = cfg!(target_os = "macos");
    press(cx, window, if mac { "cmd-k" } else { "ctrl-k" });
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert!(app.modal.is_some());
        let labels: Vec<_> = app.entries("", cx).into_iter().map(|e| e.label).collect();
        assert_eq!(labels, ["Toggle line numbers", "Toggle Markdown preview", "Toggle light / dark theme"]);
    })
    .unwrap();
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.close_modal(window, cx);
            app.execute(super::commands::Choice::Preview, window, cx);
        });
    })
    .unwrap();
    cx.run_until_parked();
    press(cx, window, "x d d");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let tab = app.read(cx).current_folder().unwrap();
        assert!(tab.read(cx).preview);
        assert!(window.try_find("note-preview").is_some());
        assert!(window.try_find("editor-pane").is_none());
        let text = tab.read(cx).current_editor().unwrap().read(cx).value();
        assert_eq!(text.as_ref(), body);
    })
    .unwrap();
    press(cx, window, "escape");
    press(cx, window, if mac { "cmd-e" } else { "ctrl-e" });
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let tab = app.read(cx).current_folder().unwrap();
        assert!(tab.read(cx).preview);
    })
    .unwrap();
    press(cx, window, "escape");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        let tab = app.read(cx).current_folder().unwrap();
        assert!(!tab.read(cx).preview);
        assert!(window.try_find("editor-pane").is_some());
        let editor = tab.read(cx).current_editor().unwrap();
        assert!(editor.focus_handle(cx).is_focused(window));
    })
    .unwrap();
    press(cx, window, if mac { "cmd-e" } else { "ctrl-e" });
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click("open-table", cx);
        window.render_frame(cx);
        assert!(window.try_find("table-overlay").is_some());
    })
    .unwrap();
    press(cx, window, "x d d escape");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        assert!(window.try_find("table-overlay").is_none());
        assert!(window.try_find("note-preview").is_some());
    })
    .unwrap();
    assert_eq!(fs::read_to_string(folder.join("roadmap.md")).unwrap(), body);
}

#[gpui_kit::test]
fn ordinary_folder_previews_csv_json_and_readonly_docx(cx: &mut TestAppContext) {
    use std::{fs, io::Write, path::Path};
    let f = Fixture::new();
    let folder = f.0.env.app_data_dir.join("ordinary-folder");
    fs::create_dir_all(&folder).unwrap();
    let csv = "name;n\nAnn;10\nBob;9\n";
    let json = r#"[{"id":1,"ok":true}]"#;
    fs::write(folder.join("people.csv"), csv).unwrap();
    fs::write(folder.join("rows.json"), json).unwrap();
    let mut docx = std::io::Cursor::new(vec![]);
    let mut zip = zip::ZipWriter::new(&mut docx);
    zip.start_file("word/document.xml", zip::write::FileOptions::default())
        .unwrap();
    zip.write_all(br#"<w:document xmlns:w="w"><w:body><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Report</w:t></w:r></w:p></w:body></w:document>"#)
        .unwrap();
    zip.finish().unwrap();
    drop(zip);
    let docx = docx.into_inner();
    fs::write(folder.join("report.docx"), &docx).unwrap();
    let (window, app) = launch(&f, cx);
    let mac = cfg!(target_os = "macos");
    let open = |cx: &mut TestAppContext, name: &'static str| {
        cx.update_window(window, |_, window, cx| {
            let tab = app.read(cx).current_folder().unwrap();
            tab.update(cx, |tab, cx| {
                tab.open_file(tab.entry_id(Path::new(name)), true, window, cx)
            });
            window.render_frame(cx);
        })
        .unwrap();
    };
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| app.open_folder_path(&folder, window, cx));
    })
    .unwrap();
    let preview = |cx: &mut TestAppContext| {
        cx.update_window(window, |_, window, cx| {
            window.render_frame(cx);
            assert!(window.try_find("note-preview").is_some());
            let tab = app.read(cx).current_folder().unwrap();
            tab.read(cx).preview_text().unwrap().to_string()
        })
        .unwrap()
    };
    let dump = |cx: &mut TestAppContext| {
        cx.update_window(window, |_, window, cx| {
            window.render_frame(cx);
            assert!(window.try_find("note-preview").is_some());
            let tab = app.read(cx).current_folder().unwrap();
            let table = tab.read(cx).preview_grid().unwrap();
            assert!(table.focus_handle(cx).is_focused(window));
            table.read(cx).dump(cx)
        })
        .unwrap()
    };
    open(cx, "people.csv");
    press(cx, window, if mac { "cmd-e" } else { "ctrl-e" });
    press(cx, window, "x d d j");
    let (header, rows) = dump(cx);
    assert_eq!(header, ["name", "n"]);
    assert_eq!(rows, [["Ann", "10"], ["Bob", "9"]]);
    cx.update_window(window, |_, window, cx| {
        let tab = app.read(cx).current_folder().unwrap();
        let table = tab.read(cx).preview_grid().unwrap();
        assert!(table.read(cx).selected_cell().is_some() || table.read(cx).selected_row().is_some());
        table.update(cx, |table, cx| {
            use gpui_kit::component::table::{ColumnSort, TableDelegate};
            table
                .delegate_mut()
                .perform_sort(1, ColumnSort::Ascending, window, cx)
        });
    })
    .unwrap();
    // Numbers sort numerically; the file keeps its order.
    assert_eq!(dump(cx).1, [["Bob", "9"], ["Ann", "10"]]);
    open(cx, "rows.json");
    let (header, rows) = dump(cx);
    assert_eq!(header, ["id", "ok"]);
    assert_eq!(rows, [["1", "true"]]);
    open(cx, "report.docx");
    press(cx, window, "x d d i escape");
    press(cx, window, if mac { "cmd-e" } else { "ctrl-e" });
    assert_eq!(preview(cx), "**Report**\n");
    cx.update_window(window, |_, window, cx| {
        let tab = app.read(cx).current_folder().unwrap();
        assert!(tab.read(cx).current_editor().is_none());
        assert!(window.try_find("editor-pane").is_none());
    })
    .unwrap();
    cx.run_until_parked();
    assert_eq!(fs::read_to_string(folder.join("people.csv")).unwrap(), csv);
    assert_eq!(fs::read_to_string(folder.join("rows.json")).unwrap(), json);
    assert_eq!(fs::read(folder.join("report.docx")).unwrap(), docx);
}

#[gpui_kit::test]
fn markdown_preview_opens_a_table_as_a_sortable_grid(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let body = "Intro\n\n| No | Step |\n| --- | --- |\n| 2 | Second |\n| 1 | First<br>- item |\n";
    let path = f.0.create(STREAM_FOLDER, body.into(), None).unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        app.update(cx, |app, cx| {
            app.open_note(path.clone().into(), true, window, cx)
        });
        window.render_frame(cx);
    })
    .unwrap();
    press(cx, window, if cfg!(target_os = "macos") { "cmd-e" } else { "ctrl-e" });
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click("open-table", cx);
        window.render_frame(cx);
        assert!(window.try_find("table-overlay").is_some());
        assert!(window.try_find("note-preview").is_none());
        let table = app.read(cx).current_table().unwrap();
        assert!(table.focus_handle(cx).is_focused(window));
        let (header, rows) = table.read(cx).dump(cx);
        assert_eq!(header, ["No", "Step"]);
        assert_eq!(rows[0], ["2", "Second"]);
        assert_eq!(rows.len(), 2);
    })
    .unwrap();
    // Vim keys move the selection and never reach the hidden editor.
    press(cx, window, "j x d d");
    press(cx, window, "escape");
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        assert!(window.try_find("table-overlay").is_none());
        assert!(window.try_find("note-preview").is_some());
        let app = app.read(cx);
        assert!(app.preview && app.current_table().is_none());
        let text = app.notes[&app.active].editor.as_ref().unwrap().read(cx).value();
        assert_eq!(text.as_ref(), body);
    })
    .unwrap();
}

#[gpui_kit::test]
fn links_are_colored_and_cmd_click_opens_them_in_the_browser(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    press(cx, window, "cmd-n");
    let body = "Read https://example.com/Привет?a=1 now and https://rust-lang.org.";
    cx.simulate_input(window, body);
    cx.executor()
        .advance_clock(std::time::Duration::from_millis(300));
    cx.run_until_parked();
    let link = body.find("https").unwrap()..body.find(" now").unwrap();
    let (editor, links) = app.read_with(cx, |app, cx| {
        let note = &app.notes[&app.active];
        (
            note.editor.clone().unwrap(),
            note.links.as_ref().unwrap().get_ranges(cx),
        )
    });
    assert_eq!(links.len(), 2);
    assert_eq!(links[0], link);

    cx.update_window(window, |_, window, _| window.refresh())
        .unwrap();
    cx.run_until_parked();
    let middle = link.start + 8;
    let bounds = editor
        .read_with(cx, |state, _| {
            state.range_to_bounds(&(middle..middle + 1))
        })
        .unwrap();
    let target = bounds.center();
    let mut visual = VisualTestContext::from_window(window, cx);
    // A plain click only places the caret.
    visual.simulate_click(target, gpui_kit::Modifiers::default());
    visual.run_until_parked();
    assert_eq!(visual.opened_url(), None);
    let command = gpui_kit::Modifiers::secondary_key();
    visual.simulate_mouse_move(target, None, command);
    visual.run_until_parked();
    visual.simulate_click(target, command);
    visual.run_until_parked();
    assert_eq!(
        visual.opened_url().as_deref(),
        Some("https://example.com/%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82?a=1")
    );
    // Cmd pressed while the pointer already rests on another link.
    let second = body.rfind("https").unwrap() + 8;
    let rest = editor
        .read_with(&visual, |state, _| {
            state.range_to_bounds(&(second..second + 1))
        })
        .unwrap()
        .center();
    visual.simulate_mouse_move(rest, None, gpui_kit::Modifiers::default());
    visual.run_until_parked();
    visual.simulate_modifiers_change(command);
    visual.run_until_parked();
    visual.simulate_click(rest, command);
    visual.run_until_parked();
    assert_eq!(visual.opened_url().as_deref(), Some("https://rust-lang.org"));
}

// Synthetic multi-link note with enough rows to exercise scrolling.
const LISTING_URLS: [&str; 3] = [
    "https://example.com/item/1001",
    "https://example.com/item/1002",
    "https://example.com/item/1003",
];
const LISTING_BODY: &str = "\n\n\n\n\n\n\n\nFirst\nhttps://example.com/item/1001\n\nSome text\n\n\n\nSecond\nhttps://example.com/item/1002\n\nMore text\n\nDetails\n\nMore details\n\nNotes\n\nFurther notes\n\n\n\n\n\nThird\nhttps://example.com/item/1003\n\nLast details\n\nEnd\n";

/// The engine's Cmd-hover path rejects pointers outside the scroll-shifted
/// text bounds, so every link below the first viewport was unreachable.
#[gpui_kit::test]
fn cmd_click_opens_a_link_below_the_first_viewport(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    press(cx, window, "cmd-n");
    cx.simulate_input(window, LISTING_BODY);
    cx.executor()
        .advance_clock(std::time::Duration::from_millis(300));
    cx.run_until_parked();
    let editor = app.read_with(cx, |app, _| app.notes[&app.active].editor.clone().unwrap());
    cx.update_window(window, |_, window, _| window.refresh())
        .unwrap();
    cx.run_until_parked();
    let mut visual = VisualTestContext::from_window(window, cx);
    for _ in 0..3 {
        visual.simulate_event(gpui_kit::ScrollWheelEvent {
            position: point(px(700.), px(400.)),
            delta: gpui_kit::ScrollDelta::Lines(point(0., -6.)),
            modifiers: gpui_kit::Modifiers::default(),
            touch_phase: Default::default(),
        });
        visual.run_until_parked();
    }
    let url = LISTING_URLS[2];
    let start = LISTING_BODY.find(url).unwrap();
    let target = editor
        .read_with(&visual, |state, _| {
            state.range_to_bounds(&(start..start + 1))
        })
        .unwrap()
        .center();
    let command = gpui_kit::Modifiers::secondary_key();
    visual.simulate_mouse_move(target, None, command);
    visual.run_until_parked();
    assert_eq!(
        visual.update(|_, cx| super::editor::underline_ranges(&editor, cx)),
        vec![start..start + url.len()]
    );
    visual.simulate_click(target, command);
    visual.run_until_parked();
    assert_eq!(visual.opened_url().as_deref(), Some(url));
    // A plain click still places the caret instead of opening anything.
    visual.simulate_modifiers_change(gpui_kit::Modifiers::default());
    visual.run_until_parked();
    assert_eq!(
        visual.update(|_, cx| super::editor::underline_ranges(&editor, cx)),
        Vec::<std::ops::Range<usize>>::new()
    );
    visual.simulate_click(target, gpui_kit::Modifiers::default());
    visual.run_until_parked();
    assert_eq!(visual.opened_url().as_deref(), Some(url));
    assert!(
        (start..start + url.len()).contains(&editor.read_with(&visual, |state, _| state.cursor()))
    );
}

#[gpui_kit::test]
fn grep_search_debounces_opens_results_and_cancels_on_close(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let target =
        f.0.create("Work", "Other title\nПРИВЕТ searchable 🦀".into(), None)
            .unwrap();
    let (window, app) = launch(&f, cx);
    press(cx, window, "cmd-shift-f");
    assert!(app.read_with(cx, |app, _| app.modal.is_some() && !app.search.pending));
    cx.simulate_input(window, "searchable");
    cx.run_until_parked();
    assert!(app.read_with(cx, |app, _| app.search.pending
        && app.search.results.hits.is_empty()));
    cx.executor()
        .advance_clock(std::time::Duration::from_millis(200));
    cx.run_until_parked();
    app.read_with(cx, |app, _| {
        assert!(!app.search.pending);
        assert_eq!(app.search.results.total, 1);
        assert_eq!(app.search.results.hits[0].path, target);
    });
    press(cx, window, "enter");
    app.read_with(cx, |app, _| {
        assert_eq!(app.active.as_ref(), target);
        assert!(app.modal.is_none());
        assert!(app.search.results.hits.is_empty());
    });
    // Pending work cannot repopulate a closed modal or a newer query.
    press(cx, window, "cmd-shift-f");
    cx.simulate_input(window, "searchable");
    press(cx, window, "escape");
    cx.executor()
        .advance_clock(std::time::Duration::from_millis(300));
    cx.run_until_parked();
    assert!(app.read_with(cx, |app, _| app.modal.is_none()
        && app.search.results.hits.is_empty()));
    press(cx, window, "cmd-shift-f");
    cx.simulate_input(window, "searchable");
    press(cx, window, "cmd-a");
    cx.simulate_input(window, "absent");
    cx.run_until_parked();
    cx.executor()
        .advance_clock(std::time::Duration::from_millis(300));
    cx.run_until_parked();
    assert_eq!(app.read_with(cx, |app, _| app.search.results.total), 0);
}

#[gpui_kit::test]
fn grep_search_flushes_drafts_and_backdrop_consumes_click(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let (window, app) = launch(&f, cx);
    press(cx, window, "cmd-n");
    cx.simulate_input(window, "unsavedneedle");
    press(cx, window, "cmd-shift-f");
    cx.simulate_input(window, "unsavedneedle");
    cx.executor()
        .advance_clock(std::time::Duration::from_millis(200));
    cx.run_until_parked();
    let before = app.read_with(cx, |app, _| {
        assert_eq!(app.search.results.total, 1);
        app.active.clone()
    });
    let target = cx
        .update_window(window, |_, window, cx| {
            window.render_frame(cx);
            window.find("new").bounds().center()
        })
        .unwrap();
    let mut visual = VisualTestContext::from_window(window, cx);
    visual.simulate_click(target, Default::default());
    visual.run_until_parked();
    drop(visual);
    cx.run_until_parked();
    app.read_with(cx, |app, _| {
        assert!(app.modal.is_none());
        assert_eq!(app.active, before);
    });
}

fn nav_row(id: &str) -> gpui_kit::SharedString {
    format!("nav-row-{id}").into()
}

fn tree_rows(
    tree: &gpui_kit::Entity<gpui_kit::component::tree::TreeState>,
    cx: &gpui_kit::App,
) -> Vec<String> {
    let tree = tree.read(cx);
    (0..)
        .map_while(|ix| tree.entry(ix).map(|entry| entry.item().id.to_string()))
        .collect()
}

#[gpui_kit::test]
fn sidebar_click_keeps_navigation_and_editor_click_follows_the_pointer(cx: &mut TestAppContext) {
    use gpui_kit::{Modifiers, MouseButton};
    let f = Fixture::new();
    let now = type_core::now_ms().unwrap();
    let first_body = "первая заметка\nline two\n";
    let first =
        f.0.create(STREAM_FOLDER, first_body.into(), Some(now - 2_000))
            .unwrap();
    let second =
        f.0.create(STREAM_FOLDER, "second note\n".into(), Some(now - 1_000))
            .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click(nav_row(&first), cx);
    })
    .unwrap();
    cx.run_until_parked();
    let editor_focused = |cx: &mut TestAppContext| {
        cx.update_window(window, |_, window, cx| {
            let app = app.read(cx);
            let editor = app.notes[&app.active].editor.as_ref().unwrap();
            (
                app.active.to_string(),
                app.navigation_focus.contains_focused(window, cx),
                editor.focus_handle(cx).is_focused(window),
            )
        })
        .unwrap()
    };
    // The click opened the note but left the sidebar focused for j/k.
    assert_eq!(editor_focused(cx), (first.clone(), true, false));
    press(cx, window, "k");
    assert_eq!(editor_focused(cx), (second.clone(), true, false));
    press(cx, window, "j enter");
    assert_eq!(editor_focused(cx), (first.clone(), false, true));
    assert_eq!(app.read_with(cx, |app, _| app.vim.mode), vim::Mode::Normal);

    // From the sidebar, a click in the note enters Insert at the pointer.
    press(cx, window, "ctrl-w");
    assert_eq!(editor_focused(cx), (first.clone(), true, false));
    cx.update_window(window, |_, window, _| window.refresh())
        .unwrap();
    cx.run_until_parked();
    let editor = app.read_with(cx, |app, _| app.notes[&app.active].editor.clone().unwrap());
    let at = |offset: usize, cx: &mut TestAppContext| {
        let bounds = editor
            .read_with(cx, |state, _| state.range_to_bounds(&(offset..offset)))
            .unwrap();
        point(bounds.left() + px(1.), bounds.center().y)
    };
    let space = "первая".len();
    let target = at(space, cx);
    let mut visual = VisualTestContext::from_window(window, cx);
    visual.simulate_click(target, Modifiers::default());
    visual.run_until_parked();
    assert_eq!(editor_focused(cx), (first.clone(), false, true));
    app.read_with(cx, |app, cx| {
        assert_eq!(app.vim.mode, vim::Mode::Insert);
        let state = editor.read(cx);
        assert_eq!(state.cursor(), space);
    });
    cx.simulate_input(window, "!");
    press(cx, window, "escape");
    let text = "первая! заметка\nline two\n";
    editor.read_with(cx, |state, _| assert_eq!(state.value().as_ref(), text));
    assert_eq!(app.read_with(cx, |app, _| app.vim.mode), vim::Mode::Normal);

    // A drag selects in Visual; the operator acts on exactly that text.
    cx.update_window(window, |_, window, _| window.refresh())
        .unwrap();
    cx.run_until_parked();
    let line = text.find("line").unwrap();
    let (from, to) = (at(line, cx), at(line + "line".len(), cx));
    let mut visual = VisualTestContext::from_window(window, cx);
    visual.simulate_mouse_down(from, MouseButton::Left, Modifiers::default());
    visual.simulate_mouse_move(to, MouseButton::Left, Modifiers::default());
    visual.simulate_mouse_up(to, MouseButton::Left, Modifiers::default());
    visual.run_until_parked();
    app.read_with(cx, |app, cx| {
        assert_eq!(app.vim.mode, vim::Mode::Visual);
        assert_eq!(editor.read(cx).selected_range(), line..line + 4);
    });
    press(cx, window, "d");
    editor.read_with(cx, |state, _| {
        assert_eq!(state.value().as_ref(), "первая! заметка\n two\n")
    });
    assert_eq!(app.read_with(cx, |app, _| app.vim.mode), vim::Mode::Normal);
}

#[gpui_kit::test]
fn sidebar_ctrl_d_u_moves_half_a_page_or_between_days(cx: &mut TestAppContext) {
    use super::paging::SidebarPaging;
    let f = Fixture::new();
    let now = type_core::now_ms().unwrap();
    let notes: Vec<String> = (0..40)
        .map(|ix| {
            f.0.create(
                STREAM_FOLDER,
                format!("Note {ix:02}\n"),
                Some(now - ix * 1_000),
            )
            .unwrap()
        })
        .collect();
    // Far enough back to sit under Earlier on any weekday.
    f.0.create(
        STREAM_FOLDER,
        "Old note\n".into(),
        Some(now - 60 * 86_400_000),
    )
    .unwrap();
    let (window, app) = launch(&f, cx);
    cx.update_window(window, |_, window, cx| {
        window.render_frame(cx);
        window.click(nav_row(&notes[0]), cx);
        window.render_frame(cx);
    })
    .unwrap();
    cx.run_until_parked();
    let tree = app.read_with(cx, |app, _| app.tree.clone());
    let rows = cx.update(|cx| tree_rows(&tree, cx));
    let today = rows.iter().position(|id| id.contains(":day:")).unwrap();
    let start = rows.iter().position(|id| *id == notes[0]).unwrap();
    assert_eq!(start, today + 1);
    assert_eq!(rows.last().unwrap(), "feed:section:earlier");
    let (half, row_height) = cx.update(|cx| {
        let state = tree.read(cx).scroll_handle().0.borrow();
        let size = state.last_item_size.unwrap();
        let row = size.contents.height / rows.len() as f32;
        (((size.item.height / row).floor() as usize / 2).max(1), row)
    });
    assert!(half >= 3 && start + half < rows.len() - 1);
    let state = |cx: &mut TestAppContext| {
        cx.update_window(window, |_, window, cx| {
            let app = app.read(cx);
            assert!(app.navigation_focus.contains_focused(window, cx));
            let offset = tree
                .read(cx)
                .scroll_handle()
                .0
                .borrow()
                .base_handle
                .offset()
                .y;
            (
                tree.read(cx).selected_index().unwrap(),
                app.active.to_string(),
                offset,
            )
        })
        .unwrap()
    };
    // Half page, like the editor: the viewport scrolls with the selection.
    press(cx, window, "ctrl-d");
    let (index, active, offset) = state(cx);
    assert_eq!(index, start + half);
    assert_eq!(active, rows[start + half]);
    assert_eq!(offset, -(row_height * half as f32));
    press(cx, window, "ctrl-u");
    let (index, active, offset) = state(cx);
    assert_eq!((index, active.as_str()), (start, notes[0].as_str()));
    assert_eq!(offset, px(0.));
    for _ in 0..rows.len() {
        press(cx, window, "ctrl-d");
    }
    assert_eq!(state(cx).0, rows.len() - 1);
    for _ in 0..rows.len() {
        press(cx, window, "ctrl-u");
    }
    assert_eq!(state(cx).0, 0);

    // Day / folder: Today, then the collapsed Earlier section.
    cx.update(|cx| {
        app.update(cx, |app, cx| {
            app.prefs.sidebar_paging = SidebarPaging::Groups;
            app.tree
                .update(cx, |tree, cx| tree.set_selected_index(Some(start + 5), cx));
        })
    });
    press(cx, window, "ctrl-u");
    assert_eq!(state(cx).0, today);
    press(cx, window, "ctrl-u");
    assert_eq!(state(cx).0, 0);
    press(cx, window, "ctrl-d");
    assert_eq!(state(cx).0, today);
    press(cx, window, "ctrl-d");
    assert_eq!(state(cx).0, rows.len() - 1);
    // Expanded month/week containers are skipped; a collapsed month stops.
    cx.update_window(window, |_, window, cx| {
        window.click(nav_row("feed:section:earlier"), cx);
        window.render_frame(cx);
    })
    .unwrap();
    cx.run_until_parked();
    let rows = cx.update(|cx| tree_rows(&tree, cx));
    let month = rows
        .iter()
        .position(|id| id.starts_with("feed:month:"))
        .unwrap();
    assert_eq!(month, rows.len() - 1);
    cx.update(|cx| {
        tree.update(cx, |tree, cx| tree.set_selected_index(Some(today), cx));
    });
    press(cx, window, "ctrl-d");
    assert_eq!(state(cx).0, month);
    let prefs = super::Preferences::load(&f.0.env);
    assert_eq!(prefs.sidebar_paging, SidebarPaging::HalfPage);
}

#[gpui_kit::test]
fn folder_tab_click_keeps_sidebar_and_ctrl_d_jumps_to_folders(cx: &mut TestAppContext) {
    use super::paging::SidebarPaging;
    use gpui_kit::Modifiers;
    use std::{fs, path::Path};
    let f = Fixture::new();
    let folder = f.0.env.app_data_dir.join("paging-fixture");
    fs::create_dir_all(folder.join("inner")).unwrap();
    fs::write(folder.join("a.md"), "alpha текст\n").unwrap();
    fs::write(folder.join("b.md"), "beta\n").unwrap();
    fs::write(folder.join("inner/c.md"), "gamma\n").unwrap();
    let (window, app) = launch(&f, cx);
    let tab = cx
        .update_window(window, |_, window, cx| {
            app.update(cx, |app, cx| app.open_folder_path(&folder, window, cx));
            window.render_frame(cx);
            app.read(cx).current_folder().unwrap()
        })
        .unwrap();
    let (a, inner) = tab.read_with(cx, |tab, _| {
        (
            tab.entry_id(Path::new("a.md")),
            tab.entry_id(Path::new("inner")),
        )
    });
    cx.update_window(window, |_, window, cx| {
        window.click(gpui_kit::SharedString::from(format!("folder-row-{a}")), cx);
        window.render_frame(cx);
    })
    .unwrap();
    cx.run_until_parked();
    let focus = |cx: &mut TestAppContext| {
        cx.update_window(window, |_, window, cx| {
            let tab = tab.read(cx);
            let editor = tab.current_editor().unwrap();
            (
                tab.navigation_focus.contains_focused(window, cx),
                editor.focus_handle(cx).is_focused(window),
            )
        })
        .unwrap()
    };
    assert_eq!(focus(cx), (true, false));
    let tree = tab.read_with(cx, |tab, _| tab.tree.clone());
    let rows = cx.update(|cx| tree_rows(&tree, cx));
    let a_row = rows.iter().position(|id| *id == a.as_ref()).unwrap();
    let inner_row = rows.iter().position(|id| *id == inner.as_ref()).unwrap();
    tab.update(cx, |tab, _| {
        tab.prefs.sidebar_paging = SidebarPaging::Groups
    });
    press(
        cx,
        window,
        if inner_row > a_row {
            "ctrl-d"
        } else {
            "ctrl-u"
        },
    );
    assert_eq!(
        cx.update(|cx| tree.read(cx).selected_index()),
        Some(inner_row)
    );

    // A click in the file enters Insert at the pointer.
    cx.update_window(window, |_, window, cx| {
        tab.update(cx, |tab, cx| {
            let id = tab.entry_id(Path::new("a.md"));
            tab.open_file(id, false, window, cx);
        });
        window.render_frame(cx);
    })
    .unwrap();
    cx.run_until_parked();
    let editor = tab.read_with(cx, |tab, _| tab.current_editor().unwrap());
    let offset = "alpha".len();
    let bounds = editor
        .read_with(cx, |state, _| state.range_to_bounds(&(offset..offset)))
        .unwrap();
    let mut visual = VisualTestContext::from_window(window, cx);
    visual.simulate_click(
        point(bounds.left() + px(1.), bounds.center().y),
        Modifiers::default(),
    );
    visual.run_until_parked();
    assert_eq!(focus(cx), (false, true));
    tab.read_with(cx, |tab, cx| {
        assert_eq!(tab.vim.mode, vim::Mode::Insert);
        assert_eq!(editor.read(cx).cursor(), offset);
    });
}

#[gpui_kit::test]
fn server_transcription_mode_is_a_synced_choice_the_mac_never_runs(cx: &mut TestAppContext) {
    let f = Fixture::new();
    let settings = f.0.root.join(".type/settings.json");
    std::fs::create_dir_all(settings.parent().unwrap()).unwrap();
    std::fs::write(&settings, r#"{"transcription_mode":"server"}"#).unwrap();
    assert!(!super::jobs::desktop_transcription_enabled(&f.0));
    let (window, app) = launch(&f, cx);
    press(cx, window, "cmd-,");
    press(cx, window, "ctrl-w");
    let click = |cx: &mut TestAppContext, id: &'static str| {
        cx.update_window(window, |_, window, cx| {
            window.render_frame(cx);
            window.click(id, cx);
        })
        .unwrap();
        cx.run_until_parked();
    };
    click(cx, "settings-Transcription");
    cx.update_window(window, |_, _, cx| {
        assert_eq!(app.read(cx).setting_value("transcription_mode"), "server");
    })
    .unwrap();
    click(cx, "server-transcription");
    cx.update_window(window, |_, _, cx| {
        assert_eq!(app.read(cx).setting_value("transcription_mode"), "off");
    })
    .unwrap();
    // Without a trusted relay on this Mac the option is offered only while chosen.
    click(cx, "desktop-auto-transcription");
    cx.update_window(window, |_, _, cx| {
        let app = app.read(cx);
        assert_eq!(app.setting_value("transcription_mode"), "desktop");
        assert!(app.error.is_none(), "{:?}", app.error);
    })
    .unwrap();
    assert!(super::jobs::desktop_transcription_enabled(&f.0));
}
