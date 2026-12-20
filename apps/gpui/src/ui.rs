use super::*;
use commands::{Choice, ModalKind};
use gpui_kit::base::Disableable;

impl TypeApp {
    pub(crate) fn command_button(
        &self,
        id: &'static str,
        label: &'static str,
        choice: Choice,
        cx: &mut Context<Self>,
    ) -> Button {
        Button::new(id).ghost().small().label(label).on_click(
            cx.listener(move |this, _, window, cx| this.execute(choice.clone(), window, cx)),
        )
    }

    fn sidebar_button(
        &self,
        id: &'static str,
        label: &'static str,
        choice: Choice,
        cx: &mut Context<Self>,
    ) -> Button {
        // The same 8px button inset as Stream, without an icon shifting the text.
        Button::new(id)
            .ghost()
            .small()
            .h(px(32.))
            .px_2()
            .accessibility_label(label)
            .child(div().w_full().text_sm().child(label))
            .on_click(cx.listener(move |this, _, window, cx| {
                this.execute(choice.clone(), window, cx);
            }))
    }

    pub(crate) fn phone_sync_running(&self) -> bool {
        self.local_server
            .as_ref()
            .is_some_and(|status| status.running)
    }

    fn render_sync_tooltip(&self, cx: &App) -> AnyElement {
        let mut content = v_flex().gap_2().py_2().text_sm();
        if self.phone_sync_running() {
            content = content.child("Phone sync is on");
            let name = self
                .profiles
                .profiles
                .iter()
                .find(|profile| profile.id == self.profiles.active_profile_id)
                .map(|profile| profile.name.as_str())
                .unwrap_or("Type");
            let code = self
                .local_server
                .as_ref()
                .and_then(|status| jobs::pairing_link(status, name, &self.backend.env))
                .and_then(|link| pairing_code("phone-pairing-code", &link, 220.));
            if let Some(code) = code {
                content = content.child(code).child(
                    div()
                        .text_xs()
                        .text_color(cx.theme().muted_foreground)
                        .child("Scan with Type on your phone to pair."),
                );
            } else {
                content = content.child("Preparing phone pairing…");
            }
            content = content.child(
                div()
                    .text_xs()
                    .text_color(cx.theme().muted_foreground)
                    .child("Click the dot to stop syncing."),
            );
        } else if type_core::adapters::mailbox_sync::enabled(&self.backend.env, &self.backend.root)
        {
            content = content
                .child("Encrypted relay is on")
                .child("Click to sync now.");
        } else {
            content = content.child("Phone sync is off").child(
                div()
                    .text_xs()
                    .text_color(cx.theme().muted_foreground)
                    .child("Click the dot to start syncing with your phone."),
            );
        }
        content.into_any_element()
    }

    fn render_modal(&self, window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        let Some(modal) = &self.modal else {
            return div().into_any_element();
        };
        if let Some(palette) = &modal.palette {
            let query = palette.read(cx).query(cx);
            let groups = self.palette_groups(&query, cx);
            let choices: Vec<Vec<_>> = groups
                .iter()
                .map(|(_, entries)| entries.iter().map(|e| e.choice.clone()).collect())
                .collect();
            let view = cx.weak_entity();
            let query_view = view.clone();
            let cancel_view = view.clone();
            let mut command = CommandPalette::new(palette).filterable(false);
            for (section, entries) in groups {
                command = command.group(
                    CommandGroup::new().label(section).items(
                        entries
                            .into_iter()
                            .map(|e| CommandItem::new().label(e.label)),
                    ),
                );
            }
            return div().absolute().inset_0().occlude().flex().items_start().justify_center().pt(px(90.))
                .child(div().id("palette-backdrop").absolute().inset_0().occlude().bg(rgba(0x00000066))
                    .on_mouse_down(MouseButton::Left, |_, window, cx| { window.prevent_default(); cx.stop_propagation(); })
                    .on_mouse_down(MouseButton::Right, |_, window, cx| { window.prevent_default(); cx.stop_propagation(); })
                    .on_click(cx.listener(|this, _, window, cx| { window.prevent_default(); cx.stop_propagation(); this.close_modal(window, cx); })))
                .child(div().id("palette-panel").occlude().child(command
                    .placeholder(if query.starts_with("mv ") {
                        format!("Move {} · destination folder path", self.palette_target_label(cx))
                    } else if query.starts_with("fl ") {
                        format!("Flag {} · flag name", self.palette_target_label(cx))
                    } else if query.starts_with("tag ") {
                        format!("Tag {} · tag name", self.palette_target_label(cx))
                    } else {
                        format!("Commands for {} · mv to folder", self.palette_target_label(cx))
                    })
                    .on_query(move |_, _, cx| { let _ = query_view.update(cx, |_, cx| cx.notify()); })
                    .on_confirm(move |index, window, cx| {
                        if let Some(choice) = choices.get(index.section).and_then(|items| items.get(index.row)).cloned() {
                            let _ = view.update(cx, |this, cx| { this.close_modal(window, cx); this.execute(choice, window, cx); });
                        }
                    })
                    .on_cancel(move |window, cx| { let _ = cancel_view.update(cx, |this, cx| this.close_modal(window, cx)); })
                    .footer(|_, _, cx| div().px_3().py_2().text_xs().text_color(cx.theme().muted_foreground).child("↑/↓ select · Enter run · Tab/→ drill into mv folder · Esc clear / close"))
                    .max_h(px(440.)).w(px(560.))))
                .into_any_element();
        }
        let title = match &modal.kind {
            ModalKind::Search => "Search notes · all words, any case".into(),
            ModalKind::Writing => "Writing practice · duration in minutes".into(),
            ModalKind::Palette => "Commands · type mv to file notes".into(),
            ModalKind::CreateFolder(parent) => format!(
                "New folder in {}",
                if parent.is_empty() {
                    "Folders root"
                } else {
                    parent
                }
            ),
            ModalKind::StreamDate => "Review a day · YYYY-MM-DD (local time)".into(),
            ModalKind::Rename(_) => "Rename".into(),
            ModalKind::CreateProfile => "Add profile · absolute folder path or ~/…".into(),
            ModalKind::Remote => "Git remote URL".into(),
            ModalKind::Unlock => "Unlock Type".into(),
            ModalKind::Delete(paths) => {
                if paths.len() == 1 {
                    format!("Permanently delete “{}” and its contents?", paths[0])
                } else {
                    format!(
                        "Permanently delete {} items and their contents?",
                        paths.len()
                    )
                }
            }
            ModalKind::Config(field) => format!("Edit {}", field.replace('_', " ")),
            ModalKind::EnablePassword => "Encryption password (at least 8 characters)".into(),
            ModalKind::EnablePanic(_) => {
                "Panic password · entering it on unlock wipes local data".into()
            }
        };
        let mut panel = v_flex()
            .gap_3()
            .p_4()
            .w(px(560.))
            .max_h(px(600.))
            .bg(cx.theme().popover)
            .border_1()
            .border_color(cx.theme().border)
            .rounded_lg()
            .shadow_lg()
            .child(
                div()
                    .text_sm()
                    .font_weight(FontWeight::SEMIBOLD)
                    .child(title),
            )
            .when(modal.delete_focus.is_none(), |panel| {
                panel.child(Input::new(&modal.input))
            });
        if matches!(modal.kind, ModalKind::CreateProfile) {
            panel = panel.child(div().text_sm().whitespace_normal()
                .child("Choose the folder containing your Markdown notes. A new path creates a folder; an existing path opens it in place."))
                .child(self.command_button("profile-picker", "Choose folder…", Choice::PickProfile, cx));
        }
        if let Some(handles) = &modal.delete_focus {
            panel =
                panel.child(
                    h_flex()
                        .gap_2()
                        .child(
                            div().track_focus(&handles[0]).child(
                                Button::new("delete-cancel")
                                    .ghost()
                                    .label("Cancel")
                                    .tab_stop(false)
                                    .when(handles[0].is_focused(window), |button| {
                                        button.border_color(cx.theme().primary)
                                    })
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        this.close_modal(window, cx)
                                    })),
                            ),
                        )
                        .child(
                            div().track_focus(&handles[1]).child(
                                Button::new("delete-confirm")
                                    .primary()
                                    .label("OK")
                                    .tab_stop(false)
                                    .when(handles[1].is_focused(window), |button| {
                                        button.border_color(cx.theme().primary)
                                    })
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        this.submit_modal(window, cx)
                                    })),
                            ),
                        ),
                );
        } else if matches!(modal.kind, ModalKind::Search) {
            let summary = if self.search.pending {
                "Searching…".to_string()
            } else if modal.input.read(cx).value().trim().is_empty() {
                "Type to search Stream and folders".to_string()
            } else {
                format!(
                    "{} matches · showing {}{}",
                    self.search.results.total,
                    self.search.results.hits.len(),
                    if self.search.results.skipped > 0 {
                        format!(" · {} unreadable files", self.search.results.skipped)
                    } else {
                        String::new()
                    }
                )
            };
            panel = panel.child(div().text_xs().child(summary));
            let start = modal.selected.saturating_sub(3);
            for (ix, hit) in self
                .search
                .results
                .hits
                .iter()
                .enumerate()
                .skip(start)
                .take(6)
            {
                panel = panel.child(
                    div()
                        .id(SharedString::from(format!("search-hit-{ix}")))
                        .px_2()
                        .py_1()
                        .rounded_md()
                        .cursor_pointer()
                        .when(ix == modal.selected, |row| row.bg(cx.theme().accent))
                        .child(div().text_sm().truncate().child(hit.title.clone()))
                        .child(
                            div()
                                .text_xs()
                                .text_color(cx.theme().muted_foreground)
                                .truncate()
                                .child(hit.path.clone()),
                        )
                        .child(div().text_xs().truncate().child(hit.snippet.clone()))
                        .on_click(cx.listener(move |this, _, window, cx| {
                            if let Some(modal) = &mut this.modal {
                                modal.selected = ix;
                            }
                            this.open_search_result(window, cx);
                        })),
                );
            }
            panel = panel.child(
                div()
                    .text_xs()
                    .child("↑/↓ select · Enter open · Esc close · first 100 results"),
            );
        } else if matches!(modal.kind, ModalKind::Palette) {
            let entries = self.entries(&modal.input.read(cx).value(), cx);
            let start = modal.selected.saturating_sub(5);
            let mut list = v_flex().gap_1();
            for (ix, entry) in entries.into_iter().enumerate().skip(start).take(10) {
                let choice = entry.choice;
                list = list.child(
                    Button::new(SharedString::from(format!("choice-{ix}")))
                        .ghost()
                        .label(entry.label)
                        .when(ix == modal.selected, |b| b.bg(cx.theme().accent))
                        .on_click(cx.listener(move |this, _, window, cx| {
                            this.close_modal(window, cx);
                            this.execute(choice.clone(), window, cx);
                        })),
                );
            }
            panel = panel.child(list).child(
                div()
                    .text_xs()
                    .text_color(cx.theme().muted_foreground)
                    .child("↑/↓ select · Enter run · Tab/→ drill into mv folder · Esc close"),
            );
        } else {
            panel = panel.child(
                h_flex()
                    .gap_2()
                    .child(
                        Button::new("submit")
                            .primary()
                            .label(if matches!(modal.kind, ModalKind::Writing) {
                                "Start"
                            } else if self.locked {
                                "Unlock"
                            } else {
                                "Apply"
                            })
                            .on_click(
                                cx.listener(|this, _, window, cx| this.submit_modal(window, cx)),
                            ),
                    )
                    .when(!self.locked, |r| {
                        r.child(Button::new("cancel").ghost().label("Cancel").on_click(
                            cx.listener(|this, _, window, cx| this.close_modal(window, cx)),
                        ))
                    }),
            );
        }
        if let Some(error) = &self.error {
            panel = panel.child(
                div()
                    .text_sm()
                    .whitespace_normal()
                    .text_color(cx.theme().danger)
                    .child(error.clone()),
            );
        }
        div()
            .absolute()
            .inset_0()
            .occlude()
            .flex()
            .items_start()
            .justify_center()
            .pt(px(90.))
            .child(
                div()
                    .id("modal-backdrop")
                    .absolute()
                    .inset_0()
                    .occlude()
                    .bg(rgba(0x00000088))
                    .on_mouse_down(MouseButton::Left, |_, window, cx| {
                        window.prevent_default();
                        cx.stop_propagation();
                    })
                    .on_mouse_down(MouseButton::Right, |_, window, cx| {
                        window.prevent_default();
                        cx.stop_propagation();
                    })
                    .on_click(cx.listener(|this, _, window, cx| {
                        window.prevent_default();
                        cx.stop_propagation();
                        if !this.locked {
                            this.close_modal(window, cx);
                        }
                    })),
            )
            .child(panel.occlude())
            .into_any_element()
    }
}

impl TypeApp {
    pub fn apply_theme(dark: bool, window: &mut Window, cx: &mut App) {
        Theme::change(
            if dark {
                ThemeMode::Dark
            } else {
                ThemeMode::Light
            },
            Some(window),
            cx,
        );
        let theme = Theme::global_mut(cx);
        let background = if dark { rgb(0x0d0c0b) } else { rgb(0xfaf9f6) };
        let foreground = if dark { rgb(0xd4d4d4) } else { rgb(0x282725) };
        let accent = if dark { rgb(0x2b2a29) } else { rgb(0xe6e4e0) };
        let border = if dark { rgb(0x242321) } else { rgb(0xe1dfda) };
        theme.colors.background = background.into();
        theme.colors.foreground = foreground.into();
        theme.colors.sidebar = background.into();
        theme.colors.sidebar_foreground = foreground.into();
        theme.colors.accent = accent.into();
        theme.colors.accent_foreground = foreground.into();
        theme.colors.list = background.into();
        theme.colors.list_active = accent.into();
        theme.colors.list_active_border = accent.into();
        theme.colors.list_hover = if dark {
            rgb(0x1a1918).into()
        } else {
            rgb(0xefede9).into()
        };
        theme.colors.border = border.into();
        theme.colors.sidebar_border = border.into();
        theme.colors.muted_foreground = if dark {
            rgb(0x85888b).into()
        } else {
            rgb(0x767471).into()
        };
        theme.colors.selection = rgba(0x3b82f64d).into();
    }

    fn render_navigation(&self, cx: &mut Context<Self>) -> impl IntoElement {
        use gpui_kit::assets::IconName as Icons;
        let view = cx.weak_entity();
        let root_menu_view = view.clone();
        let writing_menu_view = view.clone();
        let mut folder_rows = 0;
        if self.view == View::Folders {
            while self.tree.read(cx).entry(folder_rows).is_some() {
                folder_rows += 1;
            }
        }
        let relay_active =
            type_core::adapters::mailbox_sync::enabled(&self.backend.env, &self.backend.root);
        let sync_view = cx.weak_entity();
        let filter_icon = div()
            .id("nav-filter-icon")
            .map(|element| {
                #[cfg(test)]
                {
                    use gpui_kit::test::TestSupportExt;
                    element.test_support()
                }
                #[cfg(not(test))]
                {
                    element
                }
            })
            .size(px(14.))
            .flex_none()
            .child(
                Icon::new(Icons::ListFilter)
                    .with_size(px(14.))
                    .text_color(cx.theme().foreground.opacity(0.85)),
            );
        v_flex()
            .size_full()
            .track_focus(&self.navigation_focus)
            .child(
                h_flex().h(px(70.)).px_3().flex_none().child(
                    self.sidebar_button("new", "New note", Choice::New, cx)
                        .flex_1()
                        .context_menu(move |menu, _, _| {
                            let view = writing_menu_view.clone();
                            menu.item(
                                PopupMenuItem::new("Start writing timer…")
                                    .icon(Icons::Timer)
                                    .on_click(move |_, window, cx| {
                                        let _ = view.update(cx, |this, cx| {
                                            this.execute(Choice::Writing, window, cx);
                                        });
                                    }),
                            )
                        }),
                ),
            )
            .child(
                h_flex()
                    .h(px(44.))
                    .px_3()
                    .gap_1()
                    .flex_none()
                    .child(
                        self.command_button("nav-stream", "Stream", Choice::Feed, cx)
                            .text_color(if self.view == View::Feed {
                                cx.theme().foreground
                            } else {
                                cx.theme().muted_foreground
                            })
                            .when(self.view == View::Feed, |b| {
                                b.font_weight(FontWeight::SEMIBOLD)
                            }),
                    )
                    .child(
                        self.command_button("nav-folders", "Folders", Choice::Folders, cx)
                            .text_color(if self.view == View::Folders {
                                cx.theme().foreground
                            } else {
                                cx.theme().muted_foreground
                            })
                            .when(self.view == View::Folders, |b| {
                                b.font_weight(FontWeight::SEMIBOLD)
                            }),
                    )
                    .child(div().flex_1())
                    .child(
                        Button::new("search-notes")
                            .ghost()
                            .xsmall()
                            .icon(Icons::Search)
                            .accessibility_label("Search notes")
                            .tooltip("Search notes · Cmd+Shift+F")
                            .on_click(cx.listener(|this, _, window, cx| {
                                this.execute(Choice::Search, window, cx)
                            })),
                    )
                    .child(
                        Button::new("nav-filter")
                            .ghost()
                            .xsmall()
                            .h(px(24.))
                            .min_w(px(24.))
                            .px_1p5()
                            .bg(cx.theme().background)
                            .rounded(px(4.))
                            .when(self.filter == Filter::All, |button| {
                                button.w(px(24.)).px_0()
                            })
                            .when(self.filter != Filter::All, |button| {
                                button
                                    .border_1()
                                    .border_color(cx.theme().border.opacity(0.65))
                                    .child(div().text_size(px(11.)).child(self.filter.label()))
                            })
                            .child(filter_icon)
                            .text_color(if self.filter == Filter::All {
                                cx.theme().muted_foreground
                            } else {
                                cx.theme().foreground
                            })
                            .accessibility_label(format!("Stream filter: {}", self.filter.label()))
                            .tooltip(format!(
                                "Stream filter: {} · status and date",
                                self.filter.label()
                            ))
                            .dropdown_menu(move |mut menu, _, _| {
                                for filter in Filter::ALL {
                                    let view = view.clone();
                                    menu = menu.item(PopupMenuItem::new(filter.label()).on_click(
                                        move |_, window, cx| {
                                            let _ = view.update(cx, |this, cx| {
                                                this.execute(Choice::Filter(filter), window, cx);
                                            });
                                        },
                                    ));
                                }
                                let view_date = view.clone();
                                menu = menu.separator().item(
                                    PopupMenuItem::new("Review a day…").on_click(
                                        move |_, window, cx| {
                                            let _ = view_date.update(cx, |this, cx| {
                                                this.execute(Choice::StreamDate, window, cx)
                                            });
                                        },
                                    ),
                                );
                                let view_all = view.clone();
                                menu.item(PopupMenuItem::new("All dates").on_click(
                                    move |_, window, cx| {
                                        let _ = view_all.update(cx, |this, cx| {
                                            this.execute(Choice::ClearDate, window, cx)
                                        });
                                    },
                                ))
                            }),
                    ),
            )
            .when(
                self.view == View::Feed && self.prefs.stream_day.is_some(),
                |panel| {
                    panel.child(
                        div()
                            .px_5()
                            .py_2()
                            .text_sm()
                            .text_color(cx.theme().muted_foreground)
                            .child(format!("Reviewing {}", self.prefs.stream_day.unwrap())),
                    )
                },
            )
            .when(self.view == View::Trash, |panel| {
                panel.child(
                    div()
                        .px_5()
                        .py_2()
                        .text_sm()
                        .text_color(cx.theme().muted_foreground)
                        .child("Trash"),
                )
            })
            .child(
                v_flex()
                    .id("tree-viewport")
                    .flex_1()
                    .min_h_0()
                    .on_drag_move(
                        cx.listener(|this, event: &DragMoveEvent<DraggedRow>, _, cx| {
                            this.track_drag(event, cx)
                        }),
                    )
                    .child(
                        self.render_tree(cx)
                            .when(self.view == View::Folders, |tree| {
                                // Let the tree shrink when scrolling is needed, but use its
                                // content height for short lists. The rest is a root target.
                                tree.h(px(folder_rows as f32 * tree_moves::ROW_HEIGHT))
                                    .min_h_0()
                            }),
                    )
                    .when(self.view == View::Folders, |panel| {
                        panel.child(
                            div()
                                .id("root-drop")
                                .map(|element| {
                                    #[cfg(test)]
                                    {
                                        use gpui_kit::test::TestSupportExt;
                                        element.test_support()
                                    }
                                    #[cfg(not(test))]
                                    {
                                        element
                                    }
                                })
                                .flex_1()
                                .flex_shrink_0()
                                .min_h(px(24.))
                                .w_full()
                                .drag_over::<DraggedRow>(|style, _, _, cx| {
                                    style.bg(cx.theme().accent)
                                })
                                .on_drop(cx.listener(|this, drag: &DraggedRow, window, cx| {
                                    this.move_row(
                                        drag.id.clone(),
                                        None,
                                        tree_moves::Placement::Root,
                                        window,
                                        cx,
                                    )
                                }))
                                .context_menu(move |menu, _, _| {
                                    let view = root_menu_view.clone();
                                    menu.item(PopupMenuItem::new("New folder at root…").on_click(
                                        move |_, window, cx| {
                                            let _ = view.update(cx, |this, cx| {
                                                if this.view == View::Folders {
                                                    this.tree.update(cx, |tree, cx| {
                                                        tree.focus(window, cx)
                                                    });
                                                    this.execute(
                                                        Choice::NewFolder(String::new()),
                                                        window,
                                                        cx,
                                                    );
                                                }
                                            });
                                        },
                                    ))
                                }),
                        )
                    }),
            )
            .child(
                h_flex()
                    .h(px(48.))
                    .px_3()
                    .gap_2()
                    .flex_none()
                    .child(
                        self.sidebar_button("settings", "Settings", Choice::Settings, cx)
                            .flex_1(),
                    )
                    .child(
                        div()
                            .id("sync-hover")
                            .tooltip(move |window, cx| {
                                let view = sync_view.clone();
                                gpui_kit::component::tooltip::Tooltip::element(move |_, cx| {
                                    view.upgrade()
                                        .map(|view| view.read(cx).render_sync_tooltip(cx))
                                        .unwrap_or_else(|| div().into_any_element())
                                })
                                .build(window, cx)
                            })
                            .child(
                                Button::new("status")
                                    .ghost()
                                    .small()
                                    .disabled(self.busy || self.locked)
                                    .accessibility_label(if self.phone_sync_running() {
                                        "Stop phone sync server"
                                    } else if relay_active {
                                        "Sync encrypted relay now"
                                    } else {
                                        "Start phone sync server"
                                    })
                                    .child(div().size(px(9.)).rounded_full().bg(
                                        // Saves, recording, jobs and errors do not control this dot.
                                        if self.phone_sync_running() || relay_active {
                                            rgb(0x00b88b).into()
                                        } else {
                                            cx.theme().muted_foreground.opacity(0.45)
                                        },
                                    ))
                                    .on_click(cx.listener(move |this, _, window, cx| {
                                        let choice = if this.phone_sync_running() {
                                            Choice::StopServer
                                        } else if relay_active {
                                            Choice::RelaySync
                                        } else {
                                            Choice::Server
                                        };
                                        this.execute(choice, window, cx);
                                    })),
                            ),
                    ),
            )
    }
}

impl Render for TypeApp {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.tick_writing(cx);
        self.reconcile_playback();
        if self.modal.is_none() {
            self.navigation_focused = self.navigation_focus.contains_focused(window, cx);
        }
        // The native editor owns the blinking Insert caret. Normal and Visual
        // use our glyph-sized overlay; inputs in a modal keep their normal caret.
        let block_cursor = self.modal.is_none()
            && self.current_folder().map_or_else(
                || self.prefs.vim && self.vim.mode != vim::Mode::Insert,
                |tab| tab.read(cx).block_cursor(),
            );
        let theme = Theme::global_mut(cx);
        theme.colors.caret = if block_cursor {
            theme.colors.background
        } else {
            theme.colors.foreground
        };
        // Kit's active-line fill depends on native line numbers. Paint ours
        // independently so the two appearance preferences stay independent.
        std::sync::Arc::make_mut(&mut theme.highlight_theme)
            .style
            .editor_active_line = None;
        let mut body = v_flex()
            .relative()
            .size_full()
            .bg(cx.theme().background)
            .text_color(cx.theme().foreground)
            .track_focus(&self.focus)
            .key_context("Type")
            .on_action(cx.listener(Self::on_quit))
            .on_action(cx.listener(Self::on_open_folder))
            .on_action(cx.listener(Self::on_close_folder))
            .on_action(cx.listener(Self::on_save_file));
        let top_inset = if !self.folder_tabs.is_empty() && !self.locked && self.writing.is_none() {
            px(64.)
        } else {
            px(28.)
        };
        let content = if self.locked {
            div().flex_1().into_any_element()
        } else if self.active_folder.is_some() {
            div().into_any_element()
        } else if self.settings {
            self.render_settings(cx).into_any_element()
        } else if let Some(note) = self.notes.get(&self.active).filter(|n| n.editor.is_some()) {
            let editor = note.editor.as_ref().unwrap();
            let editor = if let Some(table) = self.current_table() {
                let view = cx.weak_entity();
                grid::overlay(
                    &table,
                    move |window, cx| {
                        let _ = view.update(cx, |this, cx| {
                            this.preview_table = None;
                            this.focus_editor(window, cx);
                            cx.notify();
                        });
                    },
                    cx,
                )
                .into_any_element()
            } else if self.preview {
                let view = cx.weak_entity();
                let note = self.active.clone();
                editor::markdown_preview(
                    editor.read(cx).value(),
                    self.prefs.font_size,
                    &self.active,
                    editor::attachment_images(self.backend.root.clone(), self.active.to_string()),
                    move |data, window, cx| {
                        let table = grid::from_markdown(data, window, cx);
                        let _ = view.update(cx, |this, cx| {
                            this.preview_table = Some((note.clone(), table));
                            cx.notify();
                        });
                    },
                    cx,
                )
                .into_any_element()
            } else {
                editor::EditorAppearance {
                    prefs: &self.prefs,
                    vim: &self.vim,
                    images: &note.images,
                }
                .render(
                    editor,
                    self.busy,
                    self.replaying_vim_history,
                    cx.listener(|this, event: &MouseUpEvent, window, cx| {
                        this.pointer_up(event, window, cx)
                    }),
                    cx,
                )
                .into_any_element()
            };
            v_flex()
                .size_full()
                .min_h_0()
                .when_some(self.writing.as_ref(), |pane, session| {
                    pane.child(
                        h_flex()
                            .px_3()
                            .h(px(36.))
                            .gap_3()
                            .flex_none()
                            .child(
                                div()
                                    .text_sm()
                                    .text_color(cx.theme().muted_foreground)
                                    .child(if session.seconds == 0 {
                                        "Time is up".to_string()
                                    } else {
                                        format!(
                                            "{}:{:02}",
                                            session.seconds / 60,
                                            session.seconds % 60
                                        )
                                    }),
                            )
                            .child(self.command_button(
                                "end-writing",
                                "Finish",
                                Choice::EndWriting,
                                cx,
                            )),
                    )
                })
                .when_some(self.render_recording(cx), |pane, recording| {
                    pane.child(recording)
                })
                .child(
                    div()
                        .id("editor-drop")
                        .flex_1()
                        .min_h_0()
                        .drag_over::<ExternalPaths>(|style, _, _, cx| {
                            style.bg(cx.theme().accent.opacity(0.35))
                        })
                        .on_drop(cx.listener(|this, paths: &ExternalPaths, window, cx| {
                            this.drop_images(paths, window, cx)
                        }))
                        .child(editor),
                )
                .into_any_element()
        } else {
            div()
                .p_6()
                .text_color(cx.theme().muted_foreground)
                .child(if self.loading {
                    "Loading notes…"
                } else {
                    "Create a note with ⌘/Ctrl N"
                })
                .into_any_element()
        };
        if let Some(tab) = self.current_folder().filter(|_| !self.locked) {
            body = body.child(div().size_full().min_h_0().child(tab));
        } else if self.settings && !self.locked {
            body = body.child(
                h_flex()
                    .size_full()
                    .min_h_0()
                    .pt(top_inset)
                    .child(
                        div()
                            .h_full()
                            .w(px(210.))
                            .flex_none()
                            .child(self.render_settings_navigation(cx)),
                    )
                    .child(div().h_full().flex_1().min_w_0().child(content)),
            );
        } else if self.prefs.sidebar && !self.locked && self.writing.is_none() {
            body = body.child(
                div().size_full().min_h_0().child(
                    h_resizable("main-panes")
                        .with_state(&self.pane_state)
                        .child(
                            resizable_panel()
                                .size(px(330.))
                                .size_range(px(240.)..px(600.))
                                .child(
                                    div()
                                        .size_full()
                                        .pt(top_inset)
                                        .child(self.render_navigation(cx)),
                                ),
                        )
                        .child(
                            resizable_panel().size_range(px(380.)..Pixels::MAX).child(
                                div()
                                    .id("content-pane")
                                    .size_full()
                                    .min_w_0()
                                    .min_h_0()
                                    .pt(top_inset)
                                    .child(content)
                                    .test_support(),
                            ),
                        ),
                ),
            );
        } else {
            body = body.child(
                div()
                    .size_full()
                    .min_h_0()
                    .pt(top_inset)
                    .pl(px(250.))
                    .child(content),
            );
        }
        if !self.folder_tabs.is_empty() && !self.locked && self.writing.is_none() {
            body = body.child(self.render_workspace_tabs(cx));
        }
        // Open-folder navigation is one uninterrupted strip across the window.
        body = body.child(div().absolute().top_0().left_0().w_full().h(px(28.)).child(
            TitleBar::new().h(px(28.)).w_full().border_0().bg(
                if !self.folder_tabs.is_empty() && !self.locked {
                    cx.theme().background
                } else {
                    transparent_black()
                },
            ),
        ));
        body.when_some(
            self.error.clone().filter(|_| self.modal.is_none()),
            |body, error| {
                body.child(
                    div()
                        .absolute()
                        .bottom(px(12.))
                        .right(px(18.))
                        .max_w(px(520.))
                        .px_3()
                        .py_2()
                        .rounded_md()
                        .bg(cx.theme().popover)
                        .text_sm()
                        .text_color(cx.theme().danger)
                        .child(error),
                )
            },
        )
        .when(self.modal.is_some(), |body| {
            body.child(self.render_modal(window, cx))
        })
    }
}

/// Pairing links use the same QR encoding and quiet zone in Settings and hover.
pub(crate) fn pairing_code(id: &'static str, link: &str, side: f32) -> Option<AnyElement> {
    let code = qrcode::QrCode::new(link.as_bytes()).ok()?;
    let width = code.width();
    let cells = code.to_colors();
    Some(
        div()
            .id(id)
            .map(|element| {
                #[cfg(test)]
                {
                    use gpui_kit::test::TestSupportExt;
                    element.test_support()
                }
                #[cfg(not(test))]
                {
                    element
                }
            })
            .size(px(side))
            .child(
                canvas(
                    move |_, _, _| (),
                    move |bounds, _, window, _| {
                        let scale = f32::from(bounds.size.width) / (width + 8) as f32;
                        window.paint_quad(fill(bounds, rgb(0xffffff)));
                        for y in 0..width {
                            for x in 0..width {
                                if cells[y * width + x] == qrcode::Color::Dark {
                                    window.paint_quad(fill(
                                        Bounds::new(
                                            point(
                                                bounds.origin.x + px((x + 4) as f32 * scale),
                                                bounds.origin.y + px((y + 4) as f32 * scale),
                                            ),
                                            size(px(scale + 0.1), px(scale + 0.1)),
                                        ),
                                        rgb(0x000000),
                                    ));
                                }
                            }
                        }
                    },
                )
                .size_full(),
            )
            .into_any_element(),
    )
}
