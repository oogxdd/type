use super::*;
use commands::Choice;
use gpui_kit::base::{Disableable, Selectable};
use gpui_kit::component::alert::Alert;
use gpui_kit::component::checkbox::Checkbox;
use gpui_kit::component::tab::TabBar;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum RecordingsView {
    Queue,
    SingleRecording,
}

fn recording_failure_summary(error: Option<&str>) -> &str {
    let Some(error) = error else {
        return "No error details were saved.";
    };
    let lower = error.to_ascii_lowercase();
    if lower.contains("no spoken audio") {
        "No speech detected."
    } else if lower.contains("model.bin")
        || lower.contains("localentrynotfound")
        || lower.contains("snapshot_download")
        || lower.contains("huggingface")
    {
        "Whisper couldn't load the model files."
    } else if lower.contains("moov atom")
        || lower.contains("invalid data found")
        || lower.contains("invaliddataerror")
        || lower.contains("could not find codec")
    {
        "The audio couldn't be decoded."
    } else {
        error
            .lines()
            .find(|line| !line.trim().is_empty())
            .unwrap_or("No error details were saved.")
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Section {
    General,
    Profiles,
    Appearance,
    Sync,
    Transcription,
    Handwriting,
    Import,
    Security,
    Keyboard,
    Updates,
}
impl Section {
    const GROUPS: [(&'static str, &'static [Self]); 3] = [
        (
            "Workspace",
            &[Self::General, Self::Profiles, Self::Appearance],
        ),
        (
            "Capture & data",
            &[
                Self::Transcription,
                Self::Handwriting,
                Self::Sync,
                Self::Import,
            ],
        ),
        ("App", &[Self::Security, Self::Keyboard, Self::Updates]),
    ];

    fn title(self) -> &'static str {
        match self {
            Self::General => "General",
            Self::Profiles => "Profiles",
            Self::Appearance => "Appearance & editor",
            Self::Sync => "Sync",
            Self::Transcription => "Transcription",
            Self::Handwriting => "Handwriting",
            Self::Import => "Import & backup",
            Self::Security => "Security",
            Self::Keyboard => "Keyboard",
            Self::Updates => "Updates",
        }
    }
    pub fn adjacent(self, direction: isize) -> Self {
        let mut sections = Self::GROUPS
            .iter()
            .flat_map(|(_, sections)| sections.iter().copied());
        let index = sections
            .clone()
            .position(|section| section == self)
            .unwrap_or(0);
        sections
            .nth(index.saturating_add_signed(direction))
            .unwrap_or(self)
    }
}

impl TypeApp {
    fn assembly_key_configured(&self) -> bool {
        !self
            .profiles
            .app_config
            .assemblyai_api_key
            .trim()
            .is_empty()
    }

    pub(super) fn selected_recording(&self) -> Option<&type_core::RecordingListItem> {
        let path = self.transcription_selection.as_deref()?;
        self.recordings
            .as_ref()?
            .recordings
            .iter()
            .find(|item| item.note_path == path)
    }

    pub(super) fn assembly_recording_args(
        &self,
    ) -> Result<type_core::RetriggerTranscriptionArgs, String> {
        let item = self
            .selected_recording()
            .ok_or("Select a recording first.")?;
        if item.audio_path.is_none() {
            return Err("Audio is unavailable on this device. Sync or restore it first.".into());
        }
        if item.is_processing || item.is_queued {
            return Err("This recording is already being transcribed.".into());
        }
        if !self.assembly_key_configured() {
            return Err("Add an AssemblyAI API key in these settings first.".into());
        }
        Ok(type_core::RetriggerTranscriptionArgs {
            note_path: item.note_path.clone(),
            provider: Some("assemblyai".into()),
            model: None,
            assembly_api_key: None,
            replace_note_body: self.prefs.assembly_replace_note_body,
        })
    }

    fn transcribe_selected_with_assembly(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        match self.assembly_recording_args() {
            Ok(args) => self.run_job(
                "Queuing AssemblyAI transcription…",
                window,
                cx,
                move |backend| {
                    type_core::application::recordings::RecordingsUseCases::new(
                        type_core::RecordingsAdapter::new(backend.env),
                    )
                    .retrigger(args)?;
                    Ok(jobs::ResultData::processing(
                        "AssemblyAI transcription queued",
                    ))
                },
            ),
            Err(error) => {
                self.error = Some(error);
                cx.notify();
            }
        }
    }

    fn render_recordings_list(&self, view: RecordingsView, cx: &mut Context<Self>) -> Div {
        const PER_PAGE: usize = 6;
        let manual = view == RecordingsView::SingleRecording;
        let query = self.transcription_search.read(cx).value().to_lowercase();
        let mut list = v_flex().gap_1();
        let recordings: Vec<_> = self
            .recordings
            .as_ref()
            .into_iter()
            .flat_map(|list| &list.recordings)
            .filter(|item| {
                if manual {
                    true
                } else if self.queue_failed_only {
                    item.status == "failed"
                } else {
                    item.status != "completed" || item.is_processing || item.is_queued
                }
            })
            .collect();
        let mut matches: Vec<_> = recordings
            .iter()
            .copied()
            .filter(|item| item.note_path.to_lowercase().contains(&query))
            .collect();
        if !manual {
            matches.sort_by_key(|item| {
                if item.is_processing {
                    0
                } else if item.is_queued {
                    1
                } else {
                    2
                }
            });
        }
        let pages = matches.len().div_ceil(PER_PAGE);
        let page = self.recordings_page.min(pages.saturating_sub(1));
        for item in matches.iter().skip(page * PER_PAGE).take(PER_PAGE) {
            let path = item.note_path.clone();
            let status = if item.is_processing {
                "processing"
            } else if item.is_queued {
                "queued"
            } else if item.audio_path.is_none() {
                "audio unavailable"
            } else {
                &item.status
            };
            list = list.child(
                Button::new(SharedString::from(format!("manual-recording-{}", path)))
                    .ghost()
                    .w_full()
                    .accessibility_label(format!("{path} · {status}"))
                    .h(if item.status == "failed" {
                        px(48.)
                    } else {
                        px(32.)
                    })
                    .child(
                        h_flex()
                            .w_full()
                            .min_w_0()
                            .gap_2()
                            .child(
                                v_flex()
                                    .flex_1()
                                    .min_w_0()
                                    .gap_0p5()
                                    .child(div().truncate().child(path.clone()))
                                    .when(item.status == "failed", |row| {
                                        row.child(
                                            div()
                                                .truncate()
                                                .text_xs()
                                                .text_color(cx.theme().muted_foreground)
                                                .child(
                                                    recording_failure_summary(
                                                        item.error.as_deref(),
                                                    )
                                                    .to_owned(),
                                                ),
                                        )
                                    }),
                            )
                            .child(
                                div()
                                    .flex_none()
                                    .text_xs()
                                    .text_color(cx.theme().muted_foreground)
                                    .child(status.to_owned()),
                            ),
                    )
                    .selected(self.transcription_selection.as_deref() == Some(path.as_str()))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.transcription_selection = Some(path.clone());
                        cx.notify();
                    })),
            );
        }
        if matches.is_empty() && (manual || !query.is_empty() || self.queue_failed_only) {
            list = list.child(
                div()
                    .text_sm()
                    .text_color(cx.theme().muted_foreground)
                    .child(if self.recordings.is_none() {
                        "Loading recordings…"
                    } else if self.queue_failed_only && !manual && query.is_empty() {
                        "No failed recordings."
                    } else {
                        "No recordings found."
                    }),
            );
        } else if pages > 1 {
            list = list.child(
                h_flex()
                    .gap_2()
                    .child(
                        Button::new("manual-recordings-prev")
                            .small()
                            .ghost()
                            .label("Previous")
                            .disabled(page == 0)
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.recordings_page = page.saturating_sub(1);
                                cx.notify();
                            })),
                    )
                    .child(
                        div()
                            .text_xs()
                            .text_color(cx.theme().muted_foreground)
                            .child(format!(
                                "{}–{} of {}",
                                page * PER_PAGE + 1,
                                ((page + 1) * PER_PAGE).min(matches.len()),
                                matches.len()
                            )),
                    )
                    .child(
                        Button::new("manual-recordings-next")
                            .small()
                            .ghost()
                            .label("Next")
                            .disabled(page + 1 == pages)
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.recordings_page = page + 1;
                                cx.notify();
                            })),
                    ),
            );
        }
        let mut card = v_flex()
            .gap_3()
            .when(manual && !self.assembly_key_configured(), |card| {
                card.child(
                    self.command_button(
                        "manual-assembly-key",
                        "Add AssemblyAI key…",
                        Choice::Config("assemblyai_api_key"),
                        cx,
                    )
                    .outline(),
                )
            })
            .when(!recordings.is_empty(), |card| {
                card.child(Input::new(&self.transcription_search))
            })
            .child(list);
        let selected = self.selected_recording().filter(|item| {
            matches
                .iter()
                .any(|recording| recording.note_path == item.note_path)
        });
        card = card.when(manual && selected.is_some(), |card| {
            card.child(
                Checkbox::new("assembly-replace-note-text")
                    .label("Replace note text after successful transcription")
                    .checked(self.prefs.assembly_replace_note_body)
                    .on_click(cx.listener(|this, checked: &bool, _, cx| {
                        this.prefs.assembly_replace_note_body = *checked;
                        this.persist_preferences();
                        cx.notify();
                    })),
            )
            .child(
                div()
                    .text_xs()
                    .text_color(cx.theme().muted_foreground)
                    .whitespace_normal()
                    .child("The transcript is saved separately in either case."),
            )
        });
        if let Some(item) = selected {
            card = card.child(
                div()
                    .text_sm()
                    .whitespace_normal()
                    .child(item.note_path.clone()),
            );
            if let Some(audio) = item.audio_path.as_ref().filter(|_| manual) {
                let paths = type_core::transcript_json_paths(&self.backend.root.join(audio));
                let saved = match (
                    paths.whisper.is_file() || paths.legacy_whisper.is_file(),
                    paths.assemblyai.is_file(),
                ) {
                    (true, true) => Some("Saved transcripts · Whisper and AssemblyAI"),
                    (true, false) => Some("Saved transcript · Whisper"),
                    (false, true) => Some("Saved transcript · AssemblyAI"),
                    (false, false) => None,
                };
                if let Some(saved) = saved {
                    card = card.child(
                        div()
                            .text_xs()
                            .text_color(cx.theme().muted_foreground)
                            .child(saved),
                    );
                }
            }
            if let Some(error) = &item.error {
                card = card.child(Alert::error("manual-recording-error", error.clone()));
            }
            let path = item.note_path.clone();
            card = card.child(
                Button::new("manual-recording-open")
                    .ghost()
                    .label("Open recording note")
                    .on_click(cx.listener(move |this, _, window, cx| {
                        this.open_note(path.clone().into(), true, window, cx);
                    })),
            );
        }
        card.when(manual && selected.is_some(), |card| {
            card.child(
                Button::new("manual-assembly-transcribe")
                    .primary()
                    .label("Transcribe with AssemblyAI")
                    .disabled(
                        selected.is_none()
                            || self.busy
                            || self.locked
                            || self.assembly_recording_args().is_err(),
                    )
                    .on_click(cx.listener(|this, _, window, cx| {
                        this.transcribe_selected_with_assembly(window, cx)
                    })),
            )
        })
    }

    fn editor_preference(
        &self,
        id: &'static str,
        label: &'static str,
        enabled: bool,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        Checkbox::new(id)
            .label(label)
            .checked(enabled)
            .on_click(cx.listener(move |this, checked: &bool, window, cx| {
                match id {
                    "line-numbers" => this.prefs.line_numbers = *checked,
                    "heading-folding" => {
                        this.prefs.heading_folding = *checked;
                        for note in this.notes.values() {
                            if let Some(editor) = &note.editor {
                                editor.update(cx, |state, cx| {
                                    state.set_folding(this.prefs.heading_folding, window, cx)
                                });
                            }
                        }
                    }
                    "current-line-highlight" => this.prefs.current_line_highlight = *checked,
                    _ => unreachable!(),
                }
                this.persist_preferences();
                cx.notify();
            }))
    }
    pub fn leave_settings(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.settings = false;
        self.focus_editor(window, cx);
        if self.active.is_empty() {
            self.focus.focus(window, cx);
        }
        cx.notify();
    }

    pub fn render_settings_navigation(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let nav = v_flex()
            .id("settings-navigation")
            .size_full()
            .p_3()
            .gap_3()
            .border_r_1()
            .border_color(cx.theme().border)
            .bg(cx.theme().list_hover)
            .track_focus(&self.navigation_focus)
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, _, window, cx| this.navigation_focus.focus(window, cx)),
            )
            .child(
                h_flex().flex_none().child(
                    Button::new("settings-back")
                        .ghost()
                        .small()
                        .size(px(32.))
                        .icon(IconName::ChevronLeft)
                        .accessibility_label("Back to notes")
                        .tooltip("Back to notes")
                        .on_click(cx.listener(|this, _, window, cx| {
                            this.execute(Choice::BackToNotes, window, cx)
                        })),
                ),
            )
            .child(
                div()
                    .px_2()
                    .flex_none()
                    .text_lg()
                    .font_weight(FontWeight::SEMIBOLD)
                    .child("Settings"),
            );
        let mut sections = v_flex()
            .id("settings-sections")
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .gap_3();
        for (label, group) in Section::GROUPS {
            let mut rows = v_flex().flex_none().gap_1().child(
                div()
                    .px_2()
                    .text_xs()
                    .font_weight(FontWeight::MEDIUM)
                    .text_color(cx.theme().muted_foreground)
                    .child(label),
            );
            for &section in group {
                rows = rows.child(
                    Button::new(SharedString::from(format!("settings-{:?}", section)))
                        .ghost()
                        .small()
                        .w_full()
                        .flex_none()
                        .accessibility_label(section.title())
                        .child(div().w_full().child(section.title()))
                        .selected(self.settings_section == section)
                        .on_click(cx.listener(move |this, _, window, cx| {
                            this.settings_section = section;
                            this.navigation_focus.focus(window, cx);
                            if matches!(
                                section,
                                Section::Transcription | Section::Handwriting | Section::Import
                            ) {
                                this.refresh(window, cx);
                            }
                            cx.notify();
                        })),
                );
            }
            sections = sections.child(rows);
        }
        nav.child(sections).child(
            div()
                .flex_none()
                .pt_2()
                .border_t_1()
                .border_color(cx.theme().border)
                .child(
                    Button::new("settings-trash")
                        .ghost()
                        .small()
                        .w_full()
                        .accessibility_label("Trash")
                        .child(div().w_full().child("Trash"))
                        .on_click(cx.listener(|this, _, window, cx| {
                            this.execute(Choice::TrashView, window, cx)
                        })),
                ),
        )
    }

    fn settings_card(&self, title: &'static str, description: &'static str, cx: &App) -> Div {
        v_flex()
            .gap_3()
            .pt_4()
            .border_t_1()
            .border_color(cx.theme().border)
            .child(
                div()
                    .text_sm()
                    .font_weight(FontWeight::SEMIBOLD)
                    .child(title),
            )
            .when(!description.is_empty(), |card| {
                card.child(
                    div()
                        .text_sm()
                        .text_color(cx.theme().muted_foreground)
                        .whitespace_normal()
                        .child(description),
                )
            })
    }

    pub fn setting_value(&self, field: &str) -> String {
        if field == "transcription_provider"
            && self.profiles.app_config.transcription_provider != "assemblyai"
        {
            return "whisper".into();
        }
        if field == "profile_name" {
            return self
                .active_profile()
                .map(|p| p.name.clone())
                .unwrap_or_default();
        }
        if field == "transcription_mode" {
            return self
                .active_profile()
                .and_then(|p| {
                    serde_json::to_value(p.settings.transcription_mode.unwrap_or(
                        if p.settings.mobile_auto_transcription_enabled {
                            type_core::ports::profiles::TranscriptionMode::AssemblyAi
                        } else {
                            type_core::ports::profiles::TranscriptionMode::Desktop
                        },
                    ))
                    .ok()
                })
                .and_then(|v| v.as_str().map(str::to_owned))
                .unwrap_or_else(|| "desktop".into());
        }
        serde_json::to_value(&self.profiles.app_config)
            .ok()
            .and_then(|v| v.get(field).cloned())
            .or_else(|| {
                self.active_profile()
                    .and_then(|p| serde_json::to_value(&p.settings).ok())
                    .and_then(|v| v.get(field).cloned())
            })
            .and_then(|v| v.as_str().map(str::to_owned))
            .unwrap_or_default()
    }

    fn setting_row(
        &self,
        field: &'static str,
        label: &'static str,
        help: &'static str,
        secret: bool,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let value = self.setting_value(field);
        let configured = !value.trim().is_empty();
        let display = if !configured {
            "Not set".into()
        } else if secret {
            "Key saved".into()
        } else {
            value
        };
        h_flex()
            .gap_4()
            .items_start()
            .w_full()
            .child(
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .gap_1()
                    .child(div().text_sm().child(label))
                    .when(!help.is_empty(), |row| {
                        row.child(
                            div()
                                .text_sm()
                                .text_color(cx.theme().muted_foreground)
                                .whitespace_normal()
                                .child(help),
                        )
                    })
                    .child(div().text_sm().whitespace_normal().child(display)),
            )
            .child(
                self.command_button(
                    field,
                    if configured { "Edit…" } else { "Set up…" },
                    Choice::Config(field),
                    cx,
                )
                .outline()
                .flex_none(),
            )
    }

    // Preset controls and text fields share validation and persistence.
    pub fn choose_setting(
        &mut self,
        field: &'static str,
        value: &'static str,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.busy || self.locked {
            return;
        }
        self.error = self.save_setting(field, value.to_owned()).err();
        cx.notify();
    }

    fn setting_options(
        &self,
        field: &'static str,
        options: &[(&'static str, &'static str)],
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let value = self.setting_value(field);
        let mut row = h_flex().flex_wrap().gap_2();
        for &(key, label) in options {
            row = row.child(
                Button::new(SharedString::from(format!("{field}-{key}")))
                    .small()
                    .ghost()
                    .selected(value == key)
                    .disabled(self.busy || self.locked)
                    .label(label)
                    .on_click(cx.listener(move |this, _, window, cx| {
                        this.choose_setting(field, key, window, cx);
                    })),
            );
        }
        row
    }

    fn render_transcription_settings(&self, cx: &mut Context<Self>) -> Div {
        let cloud = self.profiles.app_config.transcription_provider == "assemblyai";
        let has_key = self.assembly_key_configured();
        let failed = self.recordings.as_ref().map_or(0, |list| {
            list.recordings
                .iter()
                .filter(|item| item.status == "failed")
                .count()
        });
        let queue_summary = match &self.recordings {
            None => "Loading recordings…".into(),
            Some(list) => {
                let pending = list
                    .recordings
                    .iter()
                    .filter(|item| {
                        item.status == "pending"
                            && item.audio_path.is_some()
                            && !item.is_queued
                            && !item.is_processing
                    })
                    .count();
                let unavailable = list
                    .recordings
                    .iter()
                    .filter(|item| {
                        item.status != "completed"
                            && item.status != "failed"
                            && item.audio_path.is_none()
                    })
                    .count();
                let counts = [
                    (pending, "pending"),
                    (list.queue.in_flight, "in queue"),
                    (unavailable, "missing audio"),
                ];
                let activity = counts
                    .into_iter()
                    .filter(|(count, _)| *count > 0)
                    .map(|(count, label)| format!("{count} {label}"))
                    .collect::<Vec<_>>();
                if activity.is_empty() {
                    "No active jobs".into()
                } else {
                    activity.join(" · ")
                }
            }
        };
        let tabs = TabBar::new("recording-tabs")
            .underline()
            .small()
            .child("Queue")
            .child("Single recording")
            .selected_index(usize::from(
                self.recordings_view == RecordingsView::SingleRecording,
            ))
            .on_click(cx.listener(|this, index: &usize, _, cx| {
                this.recordings_view = if *index == 0 {
                    RecordingsView::Queue
                } else {
                    RecordingsView::SingleRecording
                };
                this.recordings_page = 0;
                this.transcription_selection = None;
                cx.notify();
            }));

        let queue_toolbar = h_flex()
            .flex_wrap()
            .gap_2()
            .child(
                div()
                    .flex_1()
                    .text_sm()
                    .text_color(cx.theme().muted_foreground)
                    .whitespace_normal()
                    .child(queue_summary),
            )
            .when(failed > 0 || self.queue_failed_only, |row| {
                row.child(
                    Button::new("queue-failures")
                        .small()
                        .ghost()
                        .outline()
                        .selected(self.queue_failed_only)
                        .label(if self.queue_failed_only {
                            "Show all".into()
                        } else {
                            format!("{failed} failed")
                        })
                        .on_click(cx.listener(|this, _, _, cx| {
                            this.queue_failed_only = !this.queue_failed_only;
                            this.recordings_page = 0;
                            this.transcription_selection = None;
                            cx.notify();
                        })),
                )
            })
            .child(
                if cloud && !has_key {
                    self.command_button(
                        "queue-add-assembly-key",
                        "Add AssemblyAI key…",
                        Choice::Config("assemblyai_api_key"),
                        cx,
                    )
                } else {
                    self.command_button("queue", "Process queue", Choice::QueueRecordings, cx)
                }
                .primary()
                .disabled(self.busy),
            );

        let mode = self.setting_value("transcription_mode");
        let relay_trusted =
            type_core::adapters::mailbox_sync::trusted(&self.backend.env, &self.backend.root);
        let mut setup = self.settings_card("Processing preferences", "", cx)
            .child(Checkbox::new("desktop-auto-transcription")
                .label("Automatically queue recordings on this Mac")
                .checked(mode == "desktop")
                .disabled(self.busy)
                .on_click(cx.listener(|this, checked: &bool, window, cx| {
                    this.choose_setting("transcription_mode", if *checked { "desktop" } else { "off" }, window, cx);
                    if *checked && this.error.is_none() {
                        this.transcribe_pending = true;
                        this.refresh_processing(window, cx);
                    }
                })))
            .when(matches!(mode.as_str(), "assemblyai" | "native" | "server"), |setup| {
                setup.child(div().text_xs().text_color(cx.theme().muted_foreground)
                    .whitespace_normal().child("Enabling this switches the profile’s automatic processing to this Mac."))
            })
            .when(relay_trusted || mode == "server", |setup| {
                setup
                    .child(Checkbox::new("server-transcription")
                        .label("Transcribe on the trusted relay server")
                        .checked(mode == "server")
                        .disabled(self.busy)
                        .on_click(cx.listener(|this, checked: &bool, window, cx| {
                            this.choose_setting("transcription_mode", if *checked { "server" } else { "off" }, window, cx);
                        })))
                    .child(div().text_xs().text_color(cx.theme().muted_foreground)
                        .whitespace_normal().child(if relay_trusted {
                            "Your phone and this Mac leave new recordings for the relay. It sends them to AssemblyAI with the server’s key and writes each transcript into its note, even while this Mac is off."
                        } else {
                            "This folder uses the trusted relay for transcription. Connect this Mac to the trusted relay to receive transcripts through it."
                        }))
            })
            .child(v_flex().gap_1()
                .child(div().text_sm().child("Provider on this Mac"))
                .child(self.setting_options(
                    "transcription_provider",
                    &[("whisper", "Local Whisper"), ("assemblyai", "AssemblyAI cloud")],
                    cx,
                )));
        if cloud {
            setup = setup.child(self.setting_row(
                "assemblyai_api_key",
                "AssemblyAI API key",
                "Stored on this Mac. STT 3.7 detects language changes automatically.",
                true,
                cx,
            ));
        } else {
            setup = setup
                .child(self.setting_row(
                    "whisper_model",
                    "Whisper model",
                    "Transcribes on this Mac. Use a model name or a local model folder.",
                    false,
                    cx,
                ))
                .child(
                    h_flex()
                        .flex_wrap()
                        .gap_2()
                        .child(
                            self.command_button(
                                "whisper-browse",
                                "Browse model folder…",
                                Choice::PickWhisper,
                                cx,
                            )
                            .disabled(self.busy),
                        )
                        .child(
                            self.command_button(
                                "whisper-check",
                                "Check / set up model",
                                Choice::CheckWhisper,
                                cx,
                            )
                            .disabled(self.busy),
                        ),
                );
        }

        v_flex()
            .gap_5()
            .child(
                v_flex()
                    .gap_3()
                    .child(tabs)
                    .when(self.recordings_view == RecordingsView::Queue, |pane| {
                        pane.child(queue_toolbar).when(cloud && has_key, |pane| {
                            pane.child(
                                div()
                                    .text_xs()
                                    .text_color(cx.theme().muted_foreground)
                                    .child("Processing sends pending audio to AssemblyAI."),
                            )
                        })
                    })
                    .child(self.render_recordings_list(self.recordings_view, cx)),
            )
            .child(setup)
    }

    pub fn render_settings(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let profile = self.active_profile();
        let mut settings = v_flex()
            .w_full()
            .max_w(px(696.))
            .gap_5()
            .px_6()
            .py_5()
            .child(
                div()
                    .text_2xl()
                    .font_weight(FontWeight::SEMIBOLD)
                    .child(self.settings_section.title()),
            );
        match self.settings_section {
            Section::Updates => {
                let available = self.updater.is_some();
                let automatic = self.updater.as_ref().is_some_and(|u| u.automatic());
                settings = settings.child(
                    self.settings_card("Installed version", "", cx)
                        .child(
                            div()
                                .text_sm()
                                .child(format!("Type {}", env!("CARGO_PKG_VERSION"))),
                        )
                        .when(!available, |card| {
                            card.child(
                                div()
                                    .text_sm()
                                    .text_color(cx.theme().muted_foreground)
                                    .child("Automatic updates are available in release builds."),
                            )
                        })
                        .child(
                            Button::new("check-updates")
                                .label("Check for updates…")
                                .disabled(!available)
                                .on_click(cx.listener(|this, _, _, cx| {
                                    if this.prepare_update(cx) {
                                        if let Some(updater) = &this.updater {
                                            updater.check();
                                        }
                                    }
                                })),
                        )
                        .when(available, |card| {
                            card.child(
                                Checkbox::new("automatic-updates")
                                    .label("Check for updates automatically")
                                    .checked(automatic)
                                    .on_click(cx.listener(|this, checked: &bool, _, cx| {
                                        if let Some(updater) = &this.updater {
                                            updater.set_automatic(*checked);
                                        }
                                        cx.notify();
                                    })),
                            )
                        }),
                );
            }
            Section::General => {
                let current = self.setting_value("note_file_name_format");
                let mut filenames = self.settings_card("New note filenames", "", cx).gap_1();
                for (format, label, example) in [
                    (
                        "utc_timestamp_slug",
                        "UTC timestamp + title",
                        "2026-12-03T14-30-00Z-weekly-planning.md",
                    ),
                    (
                        "uuid_v7",
                        "UUID v7",
                        "01a23c4f-ea40-7b12-8a34-567890abcdef.md",
                    ),
                    (
                        "uuid_v7_prefix_slug",
                        "UUID prefix + title",
                        "01a23c4f-ea40-weekly-planning.md",
                    ),
                ] {
                    filenames = filenames.child(
                        Button::new(SharedString::from(format!(
                            "note_file_name_format-{format}"
                        )))
                        .ghost()
                        .w_full()
                        .h(px(52.))
                        .selected(current == format)
                        .disabled(self.busy || self.locked)
                        .accessibility_label(format!("{label}, for example {example}"))
                        .child(
                            v_flex()
                                .w_full()
                                .min_w_0()
                                .gap_1()
                                .child(div().text_sm().child(label))
                                .child(
                                    div()
                                        .text_xs()
                                        .font_family(cx.theme().mono_font_family.clone())
                                        .text_color(cx.theme().muted_foreground)
                                        .child(example),
                                ),
                        )
                        .on_click(cx.listener(
                            move |this, _, window, cx| {
                                this.choose_setting("note_file_name_format", format, window, cx)
                            },
                        )),
                    );
                }
                settings = settings.child(filenames);
            }
            Section::Profiles => {
                let mut card = self.settings_card("Notes folders", "", cx);
                for p in &self.profiles.profiles {
                    let id = p.id.clone();
                    card =
                        card.child(
                            h_flex()
                                .gap_3()
                                .items_center()
                                .child(
                                    v_flex()
                                        .gap_1()
                                        .flex_1()
                                        .min_w_0()
                                        .child(
                                            div()
                                                .text_sm()
                                                .font_weight(FontWeight::MEDIUM)
                                                .child(p.name.clone()),
                                        )
                                        .child(
                                            div()
                                                .text_sm()
                                                .text_color(cx.theme().muted_foreground)
                                                .whitespace_normal()
                                                .child(p.notes_root.clone()),
                                        ),
                                )
                                .map(|row| {
                                    if p.id == self.profiles.active_profile_id {
                                        row.child(
                                            div()
                                                .text_xs()
                                                .text_color(cx.theme().muted_foreground)
                                                .child("Active"),
                                        )
                                    } else {
                                        row.child(
                                            Button::new(SharedString::from(format!(
                                                "profile-{}",
                                                p.id
                                            )))
                                            .small()
                                            .ghost()
                                            .outline()
                                            .label("Switch")
                                            .on_click(cx.listener(move |this, _, window, cx| {
                                                this.execute(
                                                    Choice::Profile(id.clone()),
                                                    window,
                                                    cx,
                                                )
                                            })),
                                        )
                                    }
                                }),
                        );
                }
                settings = settings
                    .child(
                        card.child(
                            h_flex()
                                .gap_2()
                                .child(self.command_button(
                                    "pick-profile",
                                    "Choose folder…",
                                    Choice::PickProfile,
                                    cx,
                                ))
                                .child(self.command_button(
                                    "new-profile",
                                    "Enter path…",
                                    Choice::NewProfile,
                                    cx,
                                )),
                        ),
                    )
                    .child(
                        self.settings_card("Active folder", "", cx)
                            .child(self.setting_row("profile_name", "Display name", "", false, cx))
                            .child(
                                h_flex()
                                    .gap_2()
                                    .child(self.command_button(
                                        "reveal-profile",
                                        "Show in Finder",
                                        Choice::RevealProfile,
                                        cx,
                                    ))
                                    .child(
                                        Button::new("remove-profile")
                                            .ghost()
                                            .label("Remove from Type")
                                            .disabled(self.profiles.profiles.len() <= 1)
                                            .on_click(cx.listener(|this, _, window, cx| {
                                                this.execute(Choice::RemoveProfile, window, cx)
                                            })),
                                    ),
                            ),
                    );
            }
            Section::Appearance => {
                settings = settings.child(
                    self.settings_card("Theme", "", cx).child(
                        Checkbox::new("theme")
                            .label("Dark appearance")
                            .checked(self.prefs.dark)
                            .on_click(cx.listener(|this, _, window, cx| {
                                this.execute(Choice::Theme, window, cx)
                            })),
                    ),
                );
                let mut size_row = h_flex().gap_2().child(
                    div()
                        .text_sm()
                        .child(format!("Font size · {} px", self.prefs.font_size)),
                );
                for (id, label, delta) in [
                    ("font-smaller", "−", -1.),
                    ("font-larger", "+", 1.),
                    ("font-default", "Reset", 0.),
                ] {
                    size_row =
                        size_row.child(Button::new(id).small().ghost().label(label).on_click(
                            cx.listener(move |this, _, _, cx| {
                                this.prefs.font_size = if delta == 0. {
                                    17.
                                } else {
                                    (this.prefs.font_size + delta).clamp(10., 40.)
                                };
                                this.persist_preferences();
                                cx.notify();
                            }),
                        ));
                }
                settings = settings.child(
                    self.settings_card("Editor", "", cx)
                        .child(size_row)
                        .child(self.editor_preference(
                            "line-numbers",
                            "Line numbers",
                            self.prefs.line_numbers,
                            cx,
                        ))
                        .child(self.editor_preference(
                            "heading-folding",
                            "Collapse headings",
                            self.prefs.heading_folding,
                            cx,
                        ))
                        .child(self.editor_preference(
                            "current-line-highlight",
                            "Highlight current line",
                            self.prefs.current_line_highlight,
                            cx,
                        ))
                        .child(
                            Checkbox::new("vim")
                                .label("Vim editing")
                                .checked(self.prefs.vim)
                                .on_click(cx.listener(|this, _, window, cx| {
                                    this.execute(Choice::Vim, window, cx)
                                })),
                        ),
                );
            }
            Section::Sync => {
                let diagnostic_env = self.backend.env.clone();
                let running = self.phone_sync_running();
                let relay_active = type_core::adapters::mailbox_sync::enabled(
                    &self.backend.env,
                    &self.backend.root,
                );
                let mut phone = self
                    .settings_card(
                        "P2P · Phone sync",
                        if running {
                            "Scan the pairing code on your phone."
                        } else {
                            "Select P2P to host this library on your Mac and show its pairing code."
                        },
                        cx,
                    )
                    .child(
                        h_flex()
                            .flex_wrap()
                            .gap_2()
                            .when(running, |row| {
                                row.child(
                                    self.command_button(
                                        "server-stop",
                                        "Stop phone sync",
                                        Choice::StopServer,
                                        cx,
                                    )
                                    .outline()
                                    .disabled(self.busy),
                                )
                            })
                            .child(
                                Button::new("sync-diagnostics-copy")
                                    .small()
                                    .ghost()
                                    .label("Copy diagnostics")
                                    .on_click(move |_, _, cx| {
                                        let history = type_core::sync_diagnostics(&diagnostic_env)
                                            .unwrap_or_else(|| "No events recorded yet.".into());
                                        cx.write_to_clipboard(ClipboardItem::new_string(format!(
                                            "Type desktop {}\n{history}",
                                            env!("CARGO_PKG_VERSION"),
                                        )));
                                    }),
                            ),
                    );
                if let Some(status) = &self.local_server {
                    if status.running {
                        if let Some(link) = jobs::pairing_link(
                            status,
                            profile.map(|p| p.name.as_str()).unwrap_or("Type"),
                            &self.backend.env,
                        ) {
                            if let Some(code) = ui::pairing_code("phone-pairing-code", &link, 240.)
                            {
                                phone = phone.child(code);
                            }
                            let clipboard_link = link.clone();
                            let mut links = h_flex().flex_wrap().gap_2().child(
                                Button::new("pairing-copy")
                                    .small()
                                    .ghost()
                                    .label("Copy pairing link")
                                    .on_click(move |_, _, cx| {
                                        cx.write_to_clipboard(ClipboardItem::new_string(
                                            clipboard_link.clone(),
                                        ))
                                    }),
                            );
                            if status.iroh_ticket.is_some() {
                                links = links.child(
                                    Button::new("capture-pairing-toggle")
                                        .small()
                                        .ghost()
                                        .icon(if self.capture_qr_open {
                                            IconName::ChevronDown
                                        } else {
                                            IconName::ChevronRight
                                        })
                                        .label("Type Capture QR")
                                        .on_click(cx.listener(|this, _, _, cx| {
                                            this.capture_qr_open = !this.capture_qr_open;
                                            cx.notify();
                                        })),
                                );
                            }
                            phone = phone.child(links);
                            if status.iroh_ticket.is_some() && self.capture_qr_open {
                                let capture = link.replacen("type2://", "typecapture://", 1);
                                if let Some(code) =
                                    ui::pairing_code("capture-pairing-code", &capture, 240.)
                                {
                                    phone = phone.child(code);
                                }
                            }
                        }
                        phone = phone.child(
                            div()
                                .text_sm()
                                .text_color(cx.theme().muted_foreground)
                                .child(format!("Paired devices · {}", status.paired_devices.len())),
                        );
                    }
                    if let Some(error) = &status.error {
                        phone = phone.child(Alert::error("phone-sync-error", error.clone()));
                    }
                }

                let remote = profile
                    .map(|p| p.settings.git_remote_url.as_str())
                    .filter(|url| !url.is_empty());
                let mut git = self
                    .settings_card("Git repository", "", cx)
                    .child(
                        div()
                            .text_sm()
                            .whitespace_normal()
                            .child(remote.unwrap_or("No remote connected").to_owned()),
                    )
                    .child(
                        h_flex()
                            .flex_wrap()
                            .gap_2()
                            .child(
                                self.command_button(
                                    "remote",
                                    if remote.is_some() {
                                        "Edit remote…"
                                    } else {
                                        "Connect remote…"
                                    },
                                    Choice::Remote,
                                    cx,
                                )
                                .outline(),
                            )
                            .child(self.command_button("pull", "Pull", Choice::Pull, cx))
                            .child(self.command_button("push", "Commit & push", Choice::Push, cx))
                            .child(self.command_button("commit", "Checkpoint", Choice::Commit, cx))
                            .child(self.command_button("history", "History", Choice::History, cx)),
                    )
                    .child(
                        Button::new("git-settings-toggle")
                            .small()
                            .ghost()
                            .icon(if self.git_settings_open {
                                IconName::ChevronDown
                            } else {
                                IconName::ChevronRight
                            })
                            .label("Git settings")
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.git_settings_open = !this.git_settings_open;
                                cx.notify();
                            })),
                    );
                if self.git_settings_open {
                    for (field, label, help, secret) in [
                        ("git_branch", "Branch", "", false),
                        (
                            "git_username",
                            "Username",
                            "For HTTPS authentication.",
                            false,
                        ),
                        (
                            "git_password",
                            "Access token / password",
                            "Stored on this Mac.",
                            true,
                        ),
                        ("git_commit_message", "Checkpoint message", "", false),
                    ] {
                        git = git.child(self.setting_row(field, label, help, secret, cx));
                    }
                    git = git.child(self.command_button("ssh", "Copy SSH key", Choice::Ssh, cx));
                }
                let connected = type_core::adapters::mailbox_sync::configured(
                    &self.backend.env,
                    &self.backend.root,
                );
                let trusted = type_core::adapters::mailbox_sync::trusted(
                    &self.backend.env,
                    &self.backend.root,
                );
                let relay = self.settings_card(if trusted {
                    "Trusted relay · not end-to-end encrypted"
                } else {
                    "Encrypted relay"
                }, if trusted && relay_active {
                    "Sync runs every 30 seconds. The server keeps this library's key: it can read your notes and recordings and transcribes them in server mode. Anyone with the device code can read and change this library."
                } else if relay_active {
                    "Sync runs every 30 seconds. Keep a private copy of the device code. Anyone with it can read and change this library."
                } else if connected {
                    "Relay is paused. Your device code and sync history are saved."
                } else {
                    "Copy a server setup code or a secret device code, then connect to sync this folder and its recordings. A trusted relay code (type-peer-trusted-v1) lets the server read the library and transcribe it."
                }, cx);
                let relay = if connected {
                    relay.child(
                        h_flex()
                            .gap_2()
                            .flex_wrap()
                            .when(relay_active, |row| {
                                row.child(self.command_button(
                                    "relay-sync",
                                    "Sync now",
                                    Choice::RelaySync,
                                    cx,
                                ))
                            })
                            .child(self.command_button(
                                "relay-pair",
                                if trusted {
                                    "Copy trusted device code"
                                } else {
                                    "Copy secret device code"
                                },
                                Choice::RelayPair,
                                cx,
                            )),
                    )
                } else {
                    relay.child(self.command_button(
                        "relay-connect",
                        "Connect from clipboard",
                        Choice::RelayConnect,
                        cx,
                    ))
                };
                let mode = if relay_active {
                    "Sync mode · Relay"
                } else if running {
                    "Sync mode · P2P"
                } else {
                    "Sync paused"
                };
                let p2p = self.command_button("server-start", "P2P", Choice::Server, cx);
                let via_relay = self.command_button("use-relay", "Relay", Choice::UseRelay, cx);
                let modes = h_flex()
                    .gap_2()
                    .child(
                        if running {
                            p2p.primary()
                        } else {
                            p2p.outline()
                        }
                        .disabled(self.busy || running),
                    )
                    .child(
                        if relay_active {
                            via_relay.primary()
                        } else {
                            via_relay.outline()
                        }
                        .disabled(self.busy || relay_active || !connected),
                    );
                let selector = self.settings_card(mode,
                    "Choose the same mode on your phone. Switching stops the other mode and keeps both connections saved.", cx)
                    .child(modes);
                settings = settings
                    .child(selector)
                    .child(relay)
                    .child(phone)
                    .child(git);
            }
            Section::Transcription => {
                settings = settings.child(self.render_transcription_settings(cx));
            }
            Section::Handwriting => {
                let config = &self.profiles.app_config;
                let provider = config.handwriting_ocr_provider.as_str();
                let mut card = self.settings_card("Recognition provider", "Local OCR stays on your device. Cloud providers upload the image when processing.", cx)
                    .child(self.setting_options("handwriting_ocr_provider", &[("local", "Local OCR"), ("openai", "OpenAI"), ("huggingface", "Hugging Face")], cx));
                let fields = match provider {
                    "huggingface" => vec![
                        ("huggingface_api_key", "Hugging Face API key", true),
                        ("huggingface_model", "Model", false),
                    ],
                    "openai" => vec![
                        ("openai_api_key", "OpenAI API key", true),
                        ("openai_model", "Model", false),
                    ],
                    _ => vec![("local_ocr_model_path", "Local model path", false)],
                };
                for (field, label, secret) in fields {
                    card = card.child(self.setting_row(
                        field,
                        label,
                        "Stored on this device.",
                        secret,
                        cx,
                    ));
                }
                let required_key = match provider {
                    "openai" if config.openai_api_key.trim().is_empty() => Some("OpenAI"),
                    "huggingface" if config.huggingface_api_key.trim().is_empty() => {
                        Some("Hugging Face")
                    }
                    _ => None,
                };
                if let Some(provider) = required_key {
                    card = card.child(Alert::warning(
                        "ocr-key-needed",
                        format!("Add the {provider} API key to process handwriting images."),
                    ));
                }
                let mut queue = self.settings_card(
                    "Handwriting images",
                    "Import an image or run text recognition on pending images.",
                    cx,
                );
                if let Some(list) = &self.handwriting_jobs {
                    queue = queue.child(
                        div()
                            .text_sm()
                            .text_color(cx.theme().muted_foreground)
                            .child(format!("{} queued or processing", list.queue.in_flight)),
                    );
                    for job in list
                        .jobs
                        .iter()
                        .filter(|job| job.status != "completed")
                        .take(5)
                    {
                        let detail = job.error.as_deref().unwrap_or(&job.status);
                        queue = queue.child(
                            div()
                                .text_sm()
                                .whitespace_normal()
                                .child(format!("{} · {detail}", job.note_path)),
                        );
                    }
                }
                settings = settings.child(card).child(
                    queue.child(
                        h_flex()
                            .gap_2()
                            .flex_wrap()
                            .child(
                                self.command_button(
                                    "handwriting",
                                    "Import image…",
                                    Choice::Handwriting,
                                    cx,
                                )
                                .outline()
                                .disabled(self.busy || self.locked),
                            )
                            .child(
                                self.command_button(
                                    "ocr-queue",
                                    "Process OCR queue",
                                    Choice::QueueHandwriting,
                                    cx,
                                )
                                .primary()
                                .disabled(self.busy || self.locked || required_key.is_some()),
                            ),
                    ),
                );
            }
            Section::Import => {
                settings = settings
                    .child(
                        self.settings_card(
                            "Apple Notes",
                            "Import an export into the active notes folder.",
                            cx,
                        )
                        .when(self.import_running, |card| {
                            card.child(div().text_sm().child("Apple Notes import is running"))
                        })
                        .child(self.command_button(
                            "import",
                            "Import Apple Notes…",
                            Choice::Import,
                            cx,
                        )),
                    )
                    .child(
                        self.settings_card("Backup & export", "", cx).child(
                            h_flex()
                                .gap_2()
                                .child(self.command_button(
                                    "backup",
                                    "Backup ZIP…",
                                    Choice::Backup,
                                    cx,
                                ))
                                .child(self.command_button(
                                    "export",
                                    "Export…",
                                    Choice::Export,
                                    cx,
                                )),
                        ),
                    );
            }
            Section::Security => {
                let state = self.backend.security().state();
                let enabled = state.as_ref().is_ok_and(|s| s.encryption_enabled);
                let mut card = self.settings_card(
                    if enabled {
                        "Note bodies are encrypted"
                    } else {
                        "Encryption is off"
                    },
                    "Encryption protects note bodies. Filenames and frontmatter stay readable.",
                    cx,
                );
                if let Ok(state) = &state
                    && state.encryption_enabled
                {
                    let auto_lock = state.auto_lock_on_background;
                    card = card.child(
                        Checkbox::new("security-auto-lock")
                            .label("Lock when Type goes into the background")
                            .checked(auto_lock)
                            .on_click(cx.listener(move |this, checked: &bool, _, cx| {
                                this.error = this
                                    .backend
                                    .security()
                                    .set_preferences(type_core::SetSecurityPreferencesArgs {
                                        auto_lock_on_background: *checked,
                                    })
                                    .err();
                                cx.notify();
                            })),
                    );
                }
                if let Err(error) = state {
                    card = card.child(div().text_sm().text_color(cx.theme().danger).child(error));
                }
                card = card.child(if enabled {
                    self.command_button("lock", "Lock now", Choice::Lock, cx)
                } else {
                    self.command_button("enable-security", "Enable encryption…", Choice::Enable, cx)
                });
                settings = settings.child(card);
            }
            Section::Keyboard => {
                let paging = self.prefs.sidebar_paging;
                settings = settings.child(
                    self.settings_card(
                        "Sidebar paging",
                        "Choose what Ctrl D and Ctrl U do in the sidebar.",
                        cx,
                    )
                    .child(
                        Button::new("sidebar-paging")
                            .ghost()
                            .label(format!(
                                "Ctrl D / Ctrl U: {} · switch to {}",
                                paging.label(),
                                paging.other().label()
                            ))
                            .on_click(cx.listener(|this, _, _, cx| {
                                let paging = this.prefs.sidebar_paging.other();
                                this.prefs.sidebar_paging = paging;
                                this.persist_preferences();
                                for tab in &this.folder_tabs {
                                    tab.update(cx, |tab, _| tab.prefs.sidebar_paging = paging);
                                }
                                cx.notify();
                            })),
                    ),
                );
                for (title, help) in [
                    (
                        "Application",
                        "⌘/Ctrl K — command palette\n⌘/Ctrl N — new note\nCtrl W — switch navigation / content\n⌘/Ctrl T — show or hide the sidebar\n⌘/Ctrl , — settings\nEsc — back to notes from settings\n⌘/Ctrl S — save\n⌘/Ctrl + / − / 0 — font size\n⌘/Ctrl Shift L — lock",
                    ),
                    (
                        "Navigation",
                        "j / k or ↑ / ↓ — navigate\nShift J / K or Shift ↑ / ↓ — select range\nSpace — toggle selection · Esc — clear\nm — command palette (same as Cmd K)\nmv then Tab — choose destination folder\nn — new folder (child in Folders, root in Stream)\nShift N — new root folder\nh / l — collapse / expand\nCtrl D / Ctrl U — half page, or next / previous day or folder (see Sidebar paging)\nEnter — open in the editor · click — select, keep the sidebar focused\nTab — Stream / Folders (notes navigation)\n⌘/Ctrl Backspace — move to Trash\n⌘/Ctrl Shift Backspace — delete permanently",
                    ),
                    (
                        "Vim editor",
                        "i / a / I / A — Insert · click — Insert at the pointer, drag — Visual\no / O — new line\nv / V — Visual / line selection\nCtrl D / Ctrl U — half page down / up\ndd / cc / yy — delete / change / copy line\np / P — paste\nu / Ctrl R — undo / redo\n/ — search\nEsc — Normal mode",
                    ),
                ] {
                    let mut group = self.settings_card(title, "", cx).gap_1();
                    for (shortcut, action) in help.lines().filter_map(|line| line.split_once(" — "))
                    {
                        group = group.child(
                            h_flex()
                                .gap_3()
                                .items_start()
                                .py_1()
                                .child(
                                    div()
                                        .flex_1()
                                        .min_w_0()
                                        .text_sm()
                                        .whitespace_normal()
                                        .child(action),
                                )
                                .child(
                                    div()
                                        .max_w(px(196.))
                                        .text_right()
                                        .text_sm()
                                        .text_color(cx.theme().muted_foreground)
                                        .whitespace_normal()
                                        .child(shortcut),
                                ),
                        );
                    }
                    settings = settings.child(group);
                }
            }
        }
        if !self.job_status.is_empty() {
            settings = settings.child(
                div()
                    .text_sm()
                    .whitespace_normal()
                    .child(self.job_status.clone()),
            );
        }
        let scroll = div()
            .id(SharedString::from(format!(
                "settings-scroll-{:?}",
                self.settings_section
            )))
            .w_full()
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, _, window, cx| this.focus.focus(window, cx)),
            )
            .child(h_flex().w_full().justify_center().child(settings));
        v_flex().size_full().child(scroll).when(
            self.status != "Ready" && self.error.is_none(),
            |panel| {
                panel.child(
                    div()
                        .flex_none()
                        .px_6()
                        .py_2()
                        .border_t_1()
                        .border_color(cx.theme().border)
                        .text_sm()
                        .text_color(cx.theme().muted_foreground)
                        .whitespace_normal()
                        .child(self.status.clone()),
                )
            },
        )
    }
}
