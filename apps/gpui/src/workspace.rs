use super::*;
use type_core::{AppEnv, STREAM_FOLDER, SetOrderArgs};

impl TypeApp {
    pub fn new(env: AppEnv, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let backend = Backend::new(env).expect("Initialize core");
        let profiles = backend.profiles().list().expect("Load working folders");
        let locked = backend.security().state().map(|s| s.locked).unwrap_or(true);
        let prefs = Preferences::load(&backend.env);
        Self::apply_theme(prefs.dark, window, cx);
        let tree = cx.new(|cx| TreeState::new(cx));
        let pane_state = cx.new(|_| ResizableState::default());
        let (sync_sender, sync_events) = std::sync::mpsc::channel();
        let sync_subscription = type_core::subscribe_local_sync_events(move |event| {
            let _ = sync_sender.send(event);
        });
        let transcription_search = cx.new(|cx| {
            InputState::new(window, cx).placeholder("Search recordings by name or folder…")
        });
        let mut app = Self {
            search: search_ui::State::default(),
            writing: None,
            pane_state: pane_state.clone(),
            updater: None,
            folder_tabs: vec![],
            active_folder: None,
            folder_subscriptions: HashMap::new(),
            backend,
            profiles,
            filter: prefs.stream_filter,
            prefs,
            locked,
            focus: cx.focus_handle(),
            navigation_focus: cx.focus_handle(),
            view: View::Feed,
            navigation_focused: false,
            folder_tree: None,
            previews: HashMap::new(),
            nav_items: vec![],
            selected: HashSet::new(),
            selection_anchor: None,
            saved_selection: HashMap::new(),
            expanded_by_view: HashMap::new(),
            settings: false,
            settings_section: settings::Section::General,
            modal: None,
            modal_subscription: None,
            status: "Ready".into(),
            error: None,
            busy: false,
            loading: !locked,
            refreshing: false,
            refresh_pending: false,
            sync_events,
            _sync_subscription: sync_subscription,
            processing_task: None,
            server_status_task: None,
            processing_updated: None,
            transcribe_pending: true,
            suppress_selection: false,
            revision: 0,
            refresh_task: None,
            save_task: None,
            poll_task: None,
            job_task: None,
            sync_start_task: None,
            recording: false,
            capture: None,
            pending_recording: None,
            handwriting_jobs: None,
            import_running: false,
            recordings: None,
            playback: None,
            playback_task: None,
            playback_error: None,
            audio_details: false,
            transcription_selection: None,
            transcription_search: transcription_search.clone(),
            recordings_view: settings::RecordingsView::Queue,
            queue_failed_only: false,
            recordings_page: 0,
            git_settings_open: false,
            capture_qr_open: false,
            local_server: None,
            job_status: String::new(),
            vim: vim::Vim::default(),
            replaying_vim_history: false,
            preview: false,
            preview_table: None,
            roots: vec![],
            tree: tree.clone(),
            notes: HashMap::new(),
            active: "".into(),
            folder_ids: HashSet::new(),
            pins: Vec::new(),
            day_cutoffs: Vec::new(),
            drop_target: None,
            drag_task: None,
            drag_pointer: None,
            hover_since: Instant::now(),
            tag_count: 0,
            tag_task: None,
            subscriptions: vec![],
        };
        cx.defer_in(window, |this, _, cx| {
            let owner = cx.weak_entity();
            let app = cx.to_async();
            this.updater = updater::Updater::new(move || {
                app.update(|cx| {
                    owner
                        .update(cx, |this, cx| this.prepare_update(cx))
                        .unwrap_or(false)
                })
            });
        });
        // Kit dispatches matched bindings (e.g. Tab and Escape) before raw key
        // listeners. Keep one owner, ahead of native actions, so Vim and pane
        // navigation work consistently rather than only for unmatched keys.
        app.subscriptions
            .push(cx.observe(&pane_state, |_, _, cx| cx.notify()));
        app.subscriptions.push(cx.subscribe(
            &transcription_search,
            |this, _, event: &InputEvent, cx| {
                if matches!(event, InputEvent::Change) {
                    this.recordings_page = 0;
                }
                cx.notify()
            },
        ));
        let owner = cx.weak_entity();
        let app_window = window.window_handle();
        app.subscriptions
            .push(cx.intercept_keystrokes(move |event, window, cx| {
                if window.window_handle() != app_window {
                    return;
                }
                let _ = owner.update(cx, |this, cx| {
                    this.key_down(
                        &KeyDownEvent {
                            keystroke: event.keystroke.clone(),
                            is_held: false,
                            prefer_character_input: false,
                        },
                        window,
                        cx,
                    )
                });
            }));
        app.subscriptions
            .push(cx.observe_in(&tree, window, |this, state, window, cx| {
                if this.suppress_selection || this.locked || this.modal.is_some() {
                    return;
                }
                let id = state.read(cx).selected_item().map(|item| item.id.clone());
                if let Some(id) = id {
                    // Repainting the same row is not a navigation request.
                    if this.saved_selection.get(&this.view) == Some(&id) {
                        return;
                    }
                    this.saved_selection.insert(this.view, id.clone());
                    if this.selected.is_empty()
                        && !this.folder_ids.contains(&id)
                        && navigation::path(&id) != this.active.as_ref()
                    {
                        this.open_note(id, false, window, cx);
                    }
                }
            }));
        app.subscriptions
            .push(cx.observe_window_activation(window, |this, window, cx| {
                if !window.is_window_active() && !this.locked {
                    if this.flush(false, cx).is_err() {
                        return;
                    }
                    if this
                        .backend
                        .security()
                        .state()
                        .is_ok_and(|s| s.encryption_enabled && s.auto_lock_on_background)
                    {
                        this.lock(window, cx);
                    }
                } else if !this.locked {
                    if let Some(tab) = this.current_folder() {
                        tab.update(cx, |tab, cx| tab.refresh(window, cx));
                    }
                    this.refresh(window, cx);
                }
            }));
        let weak = cx.weak_entity();
        window.on_window_should_close(cx, move |_, cx| {
            weak.update(cx, |this, cx| {
                if this.recording || this.busy || this.pending_recording.is_some() {
                    this.error = Some("Finish the current operation before closing.".into());
                    cx.notify();
                    return false;
                }
                if this.flush(true, cx).is_err() {
                    return false;
                }
                type_core::shutdown_local_sync_server();
                this.persist_preferences();
                true
            })
            .unwrap_or(true)
        });
        app.subscriptions.push(cx.on_app_quit(|this, cx| {
            if let Err(error) = this.flush(false, cx) {
                // Quit cannot be cancelled by GPUI. A recovery body stays local
                // to app data, never enters a sync root or a preview cache.
                this.recover_drafts(cx);
                eprintln!("Save failed on quit: {error}");
            }
            if let Some(recording) = &this.pending_recording {
                let dir = this.backend.env.app_data_dir.join("gpui-recovery");
                let _ = std::fs::create_dir_all(&dir);
                let _ = std::fs::write(dir.join("unsaved-recording.wav"), &recording.0);
            }
            type_core::shutdown_local_sync_server();
            async {}
        }));
        app.focus.focus(window, cx);
        if locked {
            app.show_modal(commands::ModalKind::Unlock, "", window, cx);
        } else {
            app.refresh(window, cx);
            app.restore_phone_sync(window, cx);
        }
        app.poll_task = Some(cx.spawn_in(window, async move |view, cx| {
            let mut fallback_ticks = 0;
            let mut relay_ticks = 150;
            loop {
                // Cheap channel drain, not a note/body scan. Pushes coalesce to
                // one reconcile; requests to flush are answered before Git locks.
                cx.background_executor()
                    .timer(Duration::from_millis(200))
                    .await;
                fallback_ticks += 1;
                relay_ticks += 1;
                if view
                    .update_in(cx, |this, window, cx| {
                        this.tick_writing(cx);
                        this.drain_sync_events(window, cx);
                        if !this.locked && !this.busy && !this.recording {
                            if relay_ticks >= 150 {
                                relay_ticks = 0;
                                if type_core::adapters::mailbox_sync::enabled(
                                    &this.backend.env,
                                    &this.backend.root,
                                ) {
                                    if let Err(error) =
                                        this.execute_job(commands::Choice::RelaySync, window, cx)
                                    {
                                        this.error = Some(error);
                                    }
                                    return;
                                }
                            }
                            if fallback_ticks >= 75 {
                                this.refresh_pending = true;
                            }
                            if this.refresh_pending {
                                this.refresh(window, cx);
                            }
                            this.refresh_processing(window, cx);
                            if fallback_ticks % 15 == 0 && fallback_ticks < 75 {
                                this.refresh_server_status(window, cx);
                            }
                        }
                    })
                    .is_err()
                {
                    break;
                }
                if fallback_ticks >= 75 {
                    fallback_ticks = 0;
                }
            }
        }));
        app
    }

    pub(crate) fn drain_sync_events(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let mut pushed = false;
        while let Ok(event) = self.sync_events.try_recv() {
            match event {
                type_core::LocalSyncEvent::Prepare { root, reply } => {
                    let relevant = root == self.backend.root
                        || self
                            .folder_tabs
                            .iter()
                            .any(|tab| tab.read(cx).folder.root.starts_with(&root));
                    let result = if !relevant {
                        Ok(())
                    } else if self.locked {
                        Err("Unlock the desktop before syncing.".into())
                    } else if self.busy {
                        Err("The desktop is finishing another operation. Retry sync.".into())
                    } else {
                        self.flush(false, cx)
                    };
                    let _ = reply.send(result);
                }
                type_core::LocalSyncEvent::Push { root } => {
                    if root == self.backend.root {
                        self.refresh_pending = true;
                        self.transcribe_pending = true;
                        pushed = true;
                    }
                    if !self.locked {
                        for tab in &self.folder_tabs {
                            if tab.read(cx).folder.root.starts_with(&root) {
                                tab.update(cx, |tab, cx| tab.refresh(window, cx));
                            }
                        }
                    }
                }
            }
        }
        if pushed {
            self.refresh(window, cx);
        }
    }

    fn refresh_server_status(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.server_status_task.is_some() {
            return;
        }
        let backend = self.backend.clone();
        let root = backend.root.clone();
        let task = cx
            .background_executor()
            .spawn(async move { type_core::local_sync_server_status(&backend.env) });
        self.server_status_task = Some(cx.spawn_in(window, async move |view, cx| {
            let result = task.await;
            let _ = view.update_in(cx, |this, _, cx| {
                this.server_status_task = None;
                if this.locked || this.backend.root != root {
                    return;
                }
                if let Ok(server) = result {
                    this.local_server = Some(server);
                    cx.notify();
                }
            });
        }));
    }

    pub(crate) fn refresh_processing(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        // Launch, pushes and jobs may deliver synced recordings; queue them once
        // no draft is dirty. Otherwise scan only while processing is visible:
        // the relevant Settings view or an open recording note's panel.
        let auto_transcribe = self.transcribe_pending && !self.notes.values().any(|n| n.dirty);
        let throttle = if self.settings {
            matches!(
                self.settings_section,
                settings::Section::Transcription
                    | settings::Section::Handwriting
                    | settings::Section::Import
            )
            .then_some(Duration::from_secs(10))
        } else {
            (self.active_folder.is_none() && self.active_is_recording())
                .then_some(Duration::from_secs(3))
        };
        if self.locked
            || self.processing_task.is_some()
            || !auto_transcribe
                && throttle.is_none_or(|throttle| {
                    self.processing_updated
                        .is_some_and(|at| at.elapsed() < throttle)
                })
        {
            return;
        }
        self.transcribe_pending &= !auto_transcribe;
        let visible = throttle.is_some();
        let backend = self.backend.clone();
        let root = backend.root.clone();
        let revision = self.revision;
        let task = cx
            .background_executor()
            .spawn(async move { jobs::processing_snapshot(&backend, auto_transcribe) });
        self.processing_task = Some(cx.spawn_in(window, async move |view, cx| {
            let (recordings, handwriting, import_running) = task.await;
            let _ = view.update_in(cx, |this, _, cx| {
                this.processing_task = None;
                if this.locked || this.backend.root != root || this.revision != revision {
                    return;
                }
                this.recordings = recordings;
                // A hidden queuing scan must not throttle the next visible one.
                if visible {
                    this.handwriting_jobs = handwriting;
                    this.import_running = import_running;
                    this.processing_updated = Some(Instant::now());
                }
                cx.notify();
            });
        }));
    }

    pub fn persist_preferences(&self) {
        if let Err(e) = self.prefs.save(&self.backend.env) {
            eprintln!("Appearance save: {e}");
        }
    }

    pub fn recover_drafts(&self, cx: &App) {
        // Encryption users must never get plaintext recovery files.
        let encrypted = self
            .backend
            .security()
            .state()
            .is_ok_and(|s| s.encryption_enabled);
        let dir = self.backend.env.app_data_dir.join("gpui-recovery");
        for tab in &self.folder_tabs {
            tab.read(cx).recover(&dir, encrypted, cx);
        }
        let _ = std::fs::create_dir_all(&dir);
        for (index, (path, note)) in self.notes.iter().filter(|(_, n)| n.dirty).enumerate() {
            let body = note
                .editor
                .as_ref()
                .map(|e| e.read(cx).value().to_string())
                .unwrap_or_else(|| note.initial_body.clone());
            let body = if encrypted {
                match type_core::encrypt_note_body_for_write(&body) {
                    Ok(body) => body,
                    Err(_) => continue,
                }
            } else {
                body
            };
            let file = dir.join(format!("{}-{index}.md", type_core::now_ms().unwrap_or(0)));
            let _ = std::fs::write(file, format!("<!-- Recovery for {path} -->\n{body}"));
        }
    }

    pub fn refresh(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        // A reconcile may change recordings; rescan only what is visible.
        self.processing_updated = None;
        self.refresh_processing(window, cx);
        self.refresh_pending = true;
        if self.locked || self.refreshing || self.busy {
            return;
        }
        self.refreshing = true;
        self.refresh_pending = false;
        let backend = self.backend.clone();
        let revision = self.revision;
        let refresh_root = backend.root.clone();
        let started_at = Instant::now();
        let core_state = type_core::application::workspace::workspace_state(&backend.root).ok();
        let disk_revision = core_state.as_ref().map(|state| state.revision());
        let versions: HashMap<_, _> = self
            .previews
            .iter()
            .map(|(p, n)| (p.clone(), n.version.clone()))
            .collect();
        let task = cx.background_executor().spawn(async move {
            let server = type_core::local_sync_server_status(&backend.env).ok();
            let profiles = backend.profiles().list().ok();
            let notes = backend.notes()?;
            let root = notes.get_tree()?;
            fn changed(
                root: &FolderNode,
                versions: &HashMap<String, Option<String>>,
                paths: &mut Vec<String>,
            ) {
                for n in &root.notes {
                    if !versions.contains_key(&n.path) || versions[&n.path] != n.version {
                        paths.push(n.path.clone());
                    }
                }
                for child in &root.children {
                    changed(child, versions, paths);
                }
            }
            let mut paths = vec![];
            changed(&root, &versions, &mut paths);
            let previews = notes.list_note_previews(paths)?;
            Ok::<_, String>((root, previews, server, profiles))
        });
        self.refresh_task = Some(cx.spawn_in(window, async move |view, cx| {
            let result = task.await;
            let _ = view.update_in(cx, |this, window, cx| {
                this.refreshing = false;
                if revision != this.revision
                    || this.backend.root != refresh_root
                    || this.locked
                    || core_state.as_ref().map(|state| state.revision()) != disk_revision
                {
                    this.refresh_pending = true;
                    return;
                }
                match result {
                    Ok((root, previews, server, profiles)) => {
                        eprintln!(
                            "[local-sync] UI reconcile changed_previews={} elapsed_ms={}",
                            previews.len(),
                            started_at.elapsed().as_millis()
                        );
                        if let Some(profiles) = profiles {
                            this.profiles = profiles;
                        }
                        if let Some(server) = server {
                            this.local_server = Some(server);
                        }
                        let paths: HashSet<_> = navigation::note_paths(&root).into_iter().collect();
                        this.previews.retain(|p, _| paths.contains(p));
                        for preview in previews {
                            let id: SharedString = preview.path.clone().into();
                            if let Some(note) = this.notes.get_mut(&id) {
                                if !note.dirty && note.saved_body != preview.content {
                                    note.saved_body = preview.content.clone();
                                    note.initial_body = preview.content.clone();
                                    if let Some(editor) = &note.editor {
                                        editor.update(cx, |s, cx| {
                                            s.set_value(preview.content.clone(), window, cx)
                                        });
                                    }
                                }
                                if !note.dirty {
                                    note.title = navigation::title(&preview.content).into();
                                }
                            }
                            this.previews.insert(preview.path.clone(), preview);
                        }
                        this.notes.retain(|p, n| {
                            n.dirty || n.draft_folder.is_some() || paths.contains(p.as_str())
                        });
                        this.folder_tree = Some(root);
                        this.pins = type_core::load_pinned_folders(&this.backend.root);
                        this.day_cutoffs = type_core::load_day_cutoffs(&this.backend.root);
                        this.rebuild_navigation(cx);
                        this.loading = false;
                        if this.active_folder.is_none()
                            && (!this.notes.contains_key(&this.active)
                                || (!this.active.starts_with("draft:")
                                    && !this
                                        .notes
                                        .get(&this.active)
                                        .is_some_and(|note| note.dirty)
                                    && !navigation::contains(&this.nav_items, &this.active)))
                        {
                            this.active = "".into();
                            if let Some(id) = this.first_note(cx) {
                                this.open_note(id, false, window, cx);
                            } else if this.view == View::Feed
                                && this.previews.is_empty()
                                && this.prefs.stream_day.is_none()
                                && this.filter == Filter::Active
                            {
                                this.new_note(window, cx);
                            }
                        }
                        // Reconciliation retains selection in rebuild_navigation.
                        // Revealing it here would override manual scrolling every poll.
                        this.refresh_tags(cx);
                    }
                    Err(error) => {
                        this.error = Some(error);
                        this.loading = false;
                    }
                }
                cx.notify();
            });
        }));
    }

    pub fn rebuild_navigation(&mut self, cx: &mut Context<Self>) {
        let Some(root) = &self.folder_tree else {
            return;
        };
        self.nav_items = match self.view {
            View::Folders => {
                let folders = navigation::folders(root, &self.previews);
                let mut items = navigation::pinned(&folders, &self.pins);
                items.extend(folders);
                items
            }
            View::Feed | View::Trash => navigation::feed(
                &self.previews,
                self.filter,
                chrono::Local::now().date_naive(),
                self.view == View::Trash,
                &self.day_cutoffs,
            ),
        };
        if self.view == View::Feed {
            if let Some(day) = self.prefs.stream_day {
                navigation::retain_day(&mut self.nav_items, &self.previews, day, &self.day_cutoffs);
            }
        }
        fn live_titles(items: &mut [navigation::Item], notes: &HashMap<SharedString, Note>) {
            for item in items {
                if let Some(note) = notes.get(navigation::path(&item.id)) {
                    item.label = note.title.to_string();
                }
                live_titles(&mut item.children, notes);
            }
        }
        live_titles(&mut self.nav_items, &self.notes);
        let defaults = self.roots.is_empty() && !self.expanded_by_view.contains_key(&self.view);
        let mut expanded = if self.roots.is_empty() {
            self.expanded_by_view
                .get(&self.view)
                .cloned()
                .unwrap_or_default()
        } else {
            HashSet::new()
        };
        fn expansion(items: &[TreeItem], out: &mut HashSet<SharedString>) {
            for i in items {
                if i.is_expanded() {
                    out.insert(i.id.clone());
                }
                expansion(&i.children, out);
            }
        }
        expansion(&self.roots, &mut expanded);
        let today_id = format!(
            "feed:this-week:day:{}",
            chrono::Local::now().format("%Y-%m-%d")
        );
        fn convert(
            items: &[navigation::Item],
            expanded: &HashSet<SharedString>,
            today_id: &str,
            defaults: bool,
        ) -> Vec<TreeItem> {
            items
                .iter()
                .map(|i| {
                    TreeItem::new(i.id.clone(), i.label.clone())
                        .children(convert(&i.children, expanded, today_id, defaults))
                        .expanded(
                            i.id == "feed:section:this-week"
                                || expanded.contains(i.id.as_str())
                                || (defaults && i.id == today_id),
                        )
                })
                .collect()
        }
        if self.view == View::Feed && self.prefs.stream_day.is_some() {
            fn expand(items: &[navigation::Item], out: &mut HashSet<SharedString>) {
                for item in items {
                    if item.folder {
                        out.insert(item.id.clone().into());
                        expand(&item.children, out);
                    }
                }
            }
            expand(&self.nav_items, &mut expanded);
        }
        self.roots = convert(&self.nav_items, &expanded, &today_id, defaults);
        self.folder_ids.clear();
        fn collect(items: &[navigation::Item], folders: &mut HashSet<SharedString>) {
            for i in items {
                if i.folder {
                    folders.insert(i.id.clone().into());
                }
                collect(&i.children, folders);
            }
        }
        collect(&self.nav_items, &mut self.folder_ids);
        let selected = self.tree.read(cx).selected_index().unwrap_or(0);
        let id = self.tree.read(cx).selected_item().map(|i| i.id.clone());
        self.tree.update(cx, |tree, cx| {
            tree.set_items(self.roots.clone(), cx);
            if let Some(id) = id.filter(|id| tree.index_of(id).is_some()) {
                tree.set_selected_item(Some(&TreeItem::new(id, "")), cx);
            } else {
                let mut last = 0;
                while tree.entry(last + 1).is_some() {
                    last += 1;
                }
                tree.set_selected_index(tree.entry(0).map(|_| selected.min(last)), cx);
            }
        });
        self.selected
            .retain(|id| navigation::contains(&self.nav_items, id));
    }

    pub fn first_note(&self, cx: &App) -> Option<SharedString> {
        let mut index = 0;
        while let Some(entry) = self.tree.read(cx).entry(index) {
            if !self.folder_ids.contains(&entry.item().id) {
                return Some(entry.item().id.clone());
            }
            index += 1;
        }
        None
    }

    pub fn select_row(&mut self, id: &SharedString, cx: &mut Context<Self>) {
        self.tree.update(cx, |state, cx| {
            state.reveal_item(id, ScrollStrategy::Nearest, cx);
            state.set_selected_item(Some(&TreeItem::new(id.clone(), "")), cx);
        });
    }

    pub fn ensure_editor(
        &mut self,
        id: &SharedString,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Option<Entity<EditorState>> {
        if let Some(editor) = self.notes.get(id).and_then(|n| n.editor.clone()) {
            return Some(editor);
        }
        if !self.notes.contains_key(id) {
            let body = match self.backend.notes().and_then(|n| n.read_note(id)) {
                Ok(body) => body,
                Err(e) => {
                    self.error = Some(e);
                    cx.notify();
                    return None;
                }
            };
            self.notes.insert(
                id.clone(),
                Note {
                    title: navigation::title(&body).into(),
                    saved_body: body.clone(),
                    initial_body: body,
                    dirty: false,
                    draft_folder: None,
                    fills: None,
                    markers: None,
                    links: None,
                    images: Vec::new(),
                    editor: None,
                },
            );
        }
        let body = self.notes[id].initial_body.clone();
        let editor = cx.new(|cx| {
            EditorState::new(window, cx)
                .language("markdown")
                .auto_close(false)
                .smart_indent(false)
                // The shell paints quieter numbers using the engine's row geometry.
                .line_number(false)
                .folding(self.prefs.heading_folding)
                .soft_wrap(true)
                .tab_size(TabSize {
                    tab_size: 2,
                    hard_tabs: false,
                })
                .default_value(body)
        });
        self.subscriptions
            .push(cx.observe(&editor, |_, _, cx| cx.notify()));
        self.subscriptions.push(
            cx.subscribe(&editor, |this, engine, event: &InputEvent, cx| {
                if matches!(event, InputEvent::Change) {
                    let mut title_changed = false;
                    if let Some(note) = this.notes.values_mut().find(|n| {
                        n.editor
                            .as_ref()
                            .is_some_and(|e| e.entity_id() == engine.entity_id())
                    }) {
                        note.dirty = engine.read(cx).value().as_ref() != note.saved_body;
                        let title: SharedString =
                            navigation::title(&engine.read(cx).value()).into();
                        title_changed = note.title != title;
                        note.title = title;
                    }
                    this.revision += 1;
                    if title_changed {
                        this.rebuild_navigation(cx);
                    }
                    this.schedule_save(cx);
                    this.schedule_tags(cx);
                }
            }),
        );
        let (fills, markers) = editor.update(cx, |s, cx| {
            (
                s.create_range_decorations_collection(vec![], cx),
                s.create_decorations_collection(vec![], cx),
            )
        });
        let note = self.notes.get_mut(id).unwrap();
        note.editor = Some(editor.clone());
        note.fills = Some(fills);
        note.markers = Some(markers);
        let links = editor::link_support(&editor, cx);
        editor::color_links(&links, &editor.read(cx).value(), cx);
        self.notes.get_mut(id).unwrap().links = Some(links);
        Some(editor)
    }

    pub fn open_note(
        &mut self,
        id: SharedString,
        focus: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.locked || self.busy {
            return;
        }
        let id = file_id(&id);
        if id != self.active && self.flush(true, cx).is_err() {
            return;
        }
        let Some(editor) = self.ensure_editor(&id, window, cx) else {
            return;
        };
        if self.active != id {
            self.stop_playback();
        }
        self.active = id;
        self.settings = false;
        self.vim.reset();
        self.tag_task = None;
        editor.update(cx, |s, cx| s.set_readonly(self.prefs.vim, cx));
        self.refresh_tags(cx);
        if focus {
            self.navigation_focused = false;
            let handle = editor.focus_handle(cx);
            window.defer(cx, move |window, cx| handle.focus(window, cx));
        }
        cx.notify();
    }

    pub fn schedule_save(&mut self, cx: &mut Context<Self>) {
        let delay = cx.background_executor().timer(Duration::from_millis(400));
        self.save_task = Some(cx.spawn(async move |view, cx| {
            delay.await;
            let _ = view.update(cx, |this, cx| {
                let _ = this.flush(false, cx);
            });
        }));
    }

    pub fn flush(&mut self, leaving: bool, cx: &mut Context<Self>) -> Result<(), String> {
        let root = self.backend.root.clone();
        let result = self.flush_folders(cx).and_then(|_| {
            type_core::application::workspace::try_workspace_write(&root, || {
                self.try_flush(leaving, cx)
            })
        });
        if result.as_ref().err().map(String::as_str)
            == Some(type_core::application::workspace::WORKSPACE_BUSY)
        {
            self.schedule_save(cx);
            return result;
        }
        if let Err(error) = &result {
            self.error = Some(error.clone());
            cx.notify();
        } else if self.active_folder.is_some() {
            self.error = None;
        }
        result
    }

    fn try_flush(&mut self, leaving: bool, cx: &mut Context<Self>) -> Result<(), String> {
        let ids: Vec<_> = self
            .notes
            .iter()
            .filter(|(_, n)| n.dirty)
            .map(|(id, _)| id.clone())
            .collect();
        for id in ids {
            let note = &self.notes[&id];
            let body = note
                .editor
                .as_ref()
                .map(|e| e.read(cx).value().to_string())
                .unwrap_or_else(|| note.initial_body.clone());
            let folder = note.draft_folder.clone();
            let result = if body.trim().is_empty() && leaving {
                if folder.is_none() {
                    if self.backend.notes()?.read_note(&id)? != note.saved_body {
                        return Err("This note changed outside the editor. Reload or copy your draft before deleting.".into());
                    }
                    self.backend.notes()?.delete_items(vec![id.to_string()])?;
                }
                self.notes.remove(&id);
                self.previews.remove(id.as_str());
                self.revision += 1;
                continue;
            } else if body.trim().is_empty() && folder.is_some() {
                continue;
            } else if let Some(folder) = folder {
                self.backend.create(&folder, body.clone(), None)
            } else {
                self.backend
                    .save(&id, &note.saved_body, &body)
                    .map(|_| id.to_string())
            };
            match result {
                Ok(path) => {
                    let new_id: SharedString = path.clone().into();
                    let mut note = self.notes.remove(&id).unwrap();
                    note.saved_body = body.clone();
                    note.initial_body = body;
                    note.dirty = false;
                    note.draft_folder = None;
                    self.notes.insert(new_id.clone(), note);
                    if id != new_id && self.active == id {
                        self.active = new_id.clone();
                        self.saved_selection.insert(self.view, new_id);
                    }
                    self.revision += 1;
                    if let Ok(mut entries) = self.backend.notes()?.list_note_previews(vec![path]) {
                        if let Some(preview) = entries.pop() {
                            self.previews.insert(preview.path.clone(), preview);
                        }
                    }
                    self.status = "Saved".into();
                    self.error = None;
                }
                Err(error) => {
                    self.error = Some(error.clone());
                    cx.notify();
                    return Err(error);
                }
            }
        }
        cx.notify();
        Ok(())
    }

    pub fn new_note(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.locked || self.busy || self.flush(true, cx).is_err() {
            return;
        }
        // Persist immediately so the first save never replaces the row identity.
        let created = (|| -> Result<_, String> {
            let path = self.backend.create(STREAM_FOLDER, String::new(), None)?;
            let root = self.backend.notes()?.get_tree()?;
            let previews = self
                .backend
                .notes()?
                .list_note_previews(vec![path.clone()])?;
            Ok((path, root, previews))
        })();
        let (path, root, previews) = match created {
            Ok(created) => created,
            Err(error) => {
                self.error = Some(error);
                cx.notify();
                return;
            }
        };
        self.revision += 1; // Reject refreshes started before creation.
        if self.view != View::Feed {
            fn expansion(items: &[TreeItem], out: &mut HashSet<SharedString>) {
                for item in items {
                    if item.is_expanded() {
                        out.insert(item.id.clone());
                    }
                    expansion(&item.children, out);
                }
            }
            let mut expanded = HashSet::new();
            expansion(&self.roots, &mut expanded);
            self.expanded_by_view.insert(self.view, expanded);
            self.roots.clear();
        }
        self.view = View::Feed;
        self.filter = navigation::Filter::Active;
        self.prefs.stream_filter = self.filter;
        self.prefs.stream_day = None;
        self.persist_preferences();
        self.settings = false;
        self.selected.clear();
        self.selection_anchor = None;
        let paths: HashSet<_> = navigation::note_paths(&root).into_iter().collect();
        self.previews.retain(|path, _| paths.contains(path));
        self.folder_tree = Some(root);
        for preview in previews {
            self.previews.insert(preview.path.clone(), preview);
        }
        let id: SharedString = path.into();
        self.saved_selection.insert(View::Feed, id.clone());
        self.rebuild_navigation(cx);
        let today: SharedString = format!(
            "feed:this-week:day:{}",
            chrono::Local::now().format("%Y-%m-%d")
        )
        .into();
        if let Some(item) = tree_moves::find(&self.roots, &today) {
            item.clone().expanded(true);
        }
        self.tree
            .update(cx, |tree, cx| tree.set_items(self.roots.clone(), cx));
        self.select_row(&id, cx);
        self.open_note(id, true, window, cx);
        self.vim.mode = vim::Mode::Insert;
        if let Some(editor) = self.notes[&self.active].editor.as_ref() {
            editor.update(cx, |s, cx| s.set_readonly(false, cx));
        }
    }

    pub fn set_view(&mut self, view: View, window: &mut Window, cx: &mut Context<Self>) {
        if self.locked || self.busy || self.flush(true, cx).is_err() {
            return;
        }
        fn expansion(items: &[TreeItem], out: &mut HashSet<SharedString>) {
            for item in items {
                if item.is_expanded() {
                    out.insert(item.id.clone());
                }
                expansion(&item.children, out);
            }
        }
        let mut expanded = HashSet::new();
        expansion(&self.roots, &mut expanded);
        self.expanded_by_view.insert(self.view, expanded);
        self.view = view;
        self.settings = false;
        self.selected.clear();
        self.selection_anchor = None;
        self.roots.clear();
        self.rebuild_navigation(cx);
        if let Some(id) = self.saved_selection.get(&view).cloned() {
            if navigation::contains(&self.nav_items, &id) {
                self.select_row(&id, cx);
            }
        }
        if view == View::Feed && !navigation::contains(&self.nav_items, &self.active) {
            self.active = "".into();
            if let Some(id) = self.first_note(cx) {
                self.open_note(id.clone(), false, window, cx);
                self.select_row(&id, cx);
            }
        }
        self.navigation_focused = true;
        self.tree.update(cx, |t, cx| t.focus(window, cx));
        cx.notify();
    }

    pub fn click_row(
        &mut self,
        id: SharedString,
        folder: bool,
        multiple: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.navigation_focused = true;
        self.selection_anchor = None;
        if multiple && !id.starts_with("feed:") {
            if self.selected.is_empty() {
                if let Some(current) = self.tree.read(cx).selected_item() {
                    if !current.id.starts_with("feed:") && current.id != id {
                        self.selected.insert(current.id.clone());
                    }
                }
            }
            if !self.selected.remove(&id) {
                self.selected.insert(id.clone());
            }
            self.select_row(&id, cx);
            self.tree.update(cx, |s, cx| s.focus(window, cx));
        } else {
            self.selected.clear();
            self.selection_anchor = None;
            self.select_row(&id, cx);
            if folder {
                if let Some(item) = tree_moves::find(&self.roots, &id) {
                    item.clone().expanded(!item.is_expanded());
                }
                self.tree.update(cx, |s, cx| {
                    s.set_items(self.roots.clone(), cx);
                    s.set_selected_item(Some(&TreeItem::new(id, "")), cx);
                    s.focus(window, cx);
                });
            } else {
                // Clicking the sidebar keeps the sidebar focused, so j/k keep
                // navigating. Enter or Ctrl-W (or a click in the note) edits.
                self.open_note(id, false, window, cx);
                self.tree.update(cx, |s, cx| s.focus(window, cx));
            }
        }
        cx.notify();
    }

    pub fn targets(&self, cx: &App) -> Vec<String> {
        if !self.navigation_focused && !self.active.is_empty() && !self.active.starts_with("draft:")
        {
            return vec![self.active.to_string()];
        }
        if !self.selected.is_empty() {
            let mut paths: Vec<String> = self
                .selected
                .iter()
                .filter(|p| !p.starts_with("draft:") && !p.starts_with("feed:"))
                .map(|p| navigation::path(p).to_string())
                .collect();
            paths.sort();
            paths.dedup(); // A pinned row and its tree row are one target.
            // A selected folder already carries its selected descendants.
            let all = paths.clone();
            paths.retain(|path| {
                !all.iter()
                    .any(|parent| path.starts_with(&format!("{parent}/")))
            });
            return paths;
        }
        let editor = self.notes.get(&self.active).and_then(|n| n.editor.as_ref());
        if editor.is_some() && !self.navigation_focused && !self.active.starts_with("draft:") {
            return vec![self.active.to_string()];
        }
        self.tree
            .read(cx)
            .selected_item()
            .filter(|i| !i.id.starts_with("feed:") && !i.id.starts_with("draft:"))
            .map(|i| vec![navigation::path(&i.id).to_string()])
            .unwrap_or_default()
    }

    pub fn remap(&mut self, old: &str, new: &str) {
        fn map(path: &str, old: &str, new: &str) -> String {
            if path == old {
                new.into()
            } else if let Some(tail) = path.strip_prefix(&format!("{old}/")) {
                format!("{new}/{tail}")
            } else {
                path.into()
            }
        }
        self.notes = self
            .notes
            .drain()
            .map(|(p, n)| (map(&p, old, new).into(), n))
            .collect();
        self.active = map(&self.active, old, new).into();
        if let Some(pins) = type_core::remap_pinned_folders(&self.pins, old, new) {
            if let Err(e) = type_core::save_pinned_folders(&self.backend.root, &pins) {
                self.error = Some(e);
            }
            self.pins = pins;
        }
        self.previews = self
            .previews
            .drain()
            .map(|(path, mut preview)| {
                let next = map(&path, old, new);
                preview.path = next.clone();
                (next, preview)
            })
            .collect();
        self.selected.clear();
        self.selection_anchor = None;
        self.saved_selection.insert(self.view, self.active.clone());
        self.revision += 1;
    }

    pub fn move_row(
        &mut self,
        source: SharedString,
        target: Option<SharedString>,
        placement: tree_moves::Placement,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.flush(false, cx).is_err() || source.starts_with("feed:") {
            return;
        }
        if source.starts_with(navigation::PIN_PREFIX)
            || target
                .as_ref()
                .is_some_and(|t| t.starts_with(navigation::PIN_PREFIX))
        {
            self.error = Some("Pinned rows are shortcuts. Move the folder in the tree.".into());
            return;
        }
        if target.as_ref().is_some_and(|t| t.starts_with("feed:")) {
            self.error =
                Some("Date groups are not move destinations. Use mv in the palette.".into());
            return;
        }
        let destination = if placement == tree_moves::Placement::Inside {
            target.as_ref().map(ToString::to_string).unwrap_or_default()
        } else {
            target
                .as_ref()
                .map(|t| type_core::note_parent_folder_path(t))
                .unwrap_or_default()
        };
        let paths = if self.selected.contains(&source) && self.selected.len() > 1 {
            self.targets(cx)
        } else {
            vec![source.to_string()]
        };
        match self.backend.move_items(paths.clone(), &destination, false) {
            Ok(()) => {
                let mut reordered = self.roots.clone();
                if self.view == View::Folders {
                    tree_moves::move_item(&mut reordered, &source, target.as_ref(), placement);
                }
                for path in paths {
                    let name = path.rsplit('/').next().unwrap_or(&path);
                    let next = if destination.is_empty() {
                        name.into()
                    } else {
                        format!("{destination}/{name}")
                    };
                    self.remap(&path, &next);
                }
                if self.view == View::Folders {
                    let siblings = if destination.is_empty() {
                        Some(&reordered)
                    } else {
                        tree_moves::find(&reordered, &SharedString::from(destination.clone()))
                            .map(|t| &t.children)
                    };
                    if let Some(siblings) = siblings {
                        let folders: Vec<_> = siblings
                            .iter()
                            .filter(|i| self.folder_ids.contains(&i.id))
                            .map(|i| i.id.rsplit('/').next().unwrap().into())
                            .collect();
                        let notes: Vec<_> = siblings
                            .iter()
                            .filter(|i| !self.folder_ids.contains(&i.id))
                            .map(|i| i.id.rsplit('/').next().unwrap().into())
                            .collect();
                        if let Err(e) = self.backend.notes().and_then(|n| {
                            n.set_order(SetOrderArgs {
                                parent: destination,
                                folder_order: folders,
                                note_order: notes,
                            })
                        }) {
                            self.error = Some(e);
                        }
                    }
                }
                self.status = "Moved".into();
            }
            Err(e) => self.error = Some(e),
        }
        self.drop_target = None;
        self.drag_task = None;
        self.drag_pointer = None;
        self.refresh(window, cx);
        cx.notify();
    }

    pub fn add_note(
        &mut self,
        folder: SharedString,
        source: Option<SharedString>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.flush(false, cx).is_err() {
            return;
        }
        if let Some(source) = source {
            if let Ok(body) = self.backend.notes().and_then(|n| n.read_note(&source)) {
                match self.backend.create(&folder, body, None) {
                    Ok(path) => {
                        self.previews.clear();
                        self.revision += 1;
                        self.open_note(path.into(), true, window, cx);
                        self.refresh(window, cx);
                    }
                    Err(e) => self.error = Some(e),
                }
            }
        } else {
            self.new_note(window, cx);
            if let Some(note) = self
                .notes
                .get_mut(&self.active)
                .filter(|n| n.draft_folder.is_some())
            {
                note.draft_folder = Some(folder.to_string());
            }
        }
    }
}

/// Tree rows may be pinned copies; notes and files are keyed by real paths.
pub(crate) fn file_id(id: &SharedString) -> SharedString {
    match id.strip_prefix(navigation::PIN_PREFIX) {
        Some(path) => path.to_string().into(),
        None => id.clone(),
    }
}

impl TypeApp {
    pub fn pinned(&self, folder: &str) -> bool {
        self.pins.iter().any(|pin| pin == folder)
    }

    /// Ends the previous day after the latest targeted note, or returns the
    /// earliest shifted target and everything after it to its calendar date.
    pub fn shift_day(&mut self, previous: bool, cx: &mut Context<Self>) -> Result<(), String> {
        let instants: Vec<_> = self
            .targets(cx)
            .iter()
            .filter_map(|path| self.previews.get(path))
            .filter_map(|note| Some((navigation::note_ms(note)?, note.path.clone())))
            .collect();
        let (next, path, status) = if previous {
            let Some((ms, path)) = instants.iter().cloned().max() else {
                return Err("Select a dated note".into());
            };
            (
                navigation::cutoffs_ending_day_at(&self.day_cutoffs, ms, &chrono::Local),
                path,
                "Moved to previous day",
            )
        } else {
            let Some((ms, path)) = instants
                .iter()
                .cloned()
                .filter(|(ms, _)| navigation::day_shifted(*ms, &self.day_cutoffs))
                .min()
            else {
                return Err("Selection is already on its own day".into());
            };
            let mut next =
                navigation::cutoffs_starting_day_at(&self.day_cutoffs, ms, &chrono::Local);
            // A cutoff that no longer moves any note is dropped.
            if !self
                .previews
                .values()
                .filter_map(navigation::note_ms)
                .any(|other| other < ms && navigation::day_shifted(other, &next))
            {
                next.retain(|&cutoff| cutoff != ms - 1);
            }
            (next, path, "Moved back to its day")
        };
        type_core::save_day_cutoffs(&self.backend.root, &next)?;
        self.day_cutoffs = next;
        self.status = status.into();
        self.rebuild_navigation(cx);
        // Follow the anchor note into its new day group.
        let groups: HashSet<_> = navigation::ancestors(&self.nav_items, &path)
            .into_iter()
            .collect();
        if !groups.is_empty() {
            fn open(items: &[TreeItem], groups: &HashSet<String>) {
                for item in items {
                    if groups.contains(item.id.as_ref()) {
                        let _ = item.clone().expanded(true);
                        open(&item.children, groups);
                    }
                }
            }
            open(&self.roots, &groups);
            self.rebuild_navigation(cx);
            self.select_row(&path.into(), cx);
        }
        cx.notify();
        Ok(())
    }

    /// Pins/unpins a real folder path in the synced pin file.
    pub fn toggle_pin(&mut self, folder: &str, cx: &mut Context<Self>) {
        let mut pins = self.pins.clone();
        if self.pinned(folder) {
            pins.retain(|pin| pin != folder);
        } else {
            pins.push(folder.to_string());
        }
        match type_core::save_pinned_folders(&self.backend.root, &pins) {
            Ok(()) => {
                self.status = if pins.len() > self.pins.len() {
                    "Pinned".into()
                } else {
                    "Unpinned".into()
                };
                self.pins = pins;
                self.rebuild_navigation(cx);
            }
            Err(e) => self.error = Some(e),
        }
        cx.notify();
    }
}
