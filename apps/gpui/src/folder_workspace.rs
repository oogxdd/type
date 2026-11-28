use super::*;
use gpui_kit::base::text::TableData;
use gpui_kit::component::table::{DataTable, TableState};
use std::{
    path::{Path, PathBuf},
    sync::Arc,
};
use type_gpui::{
    convert,
    files::{Entry, Folder, TextFile},
};

struct FileBuffer {
    file: TextFile,
    editor: Entity<EditorState>,
    _subscriptions: Vec<Subscription>,
}

/// A file that has no editor and is only shown rendered (DOCX).
struct DocumentView {
    markdown: SharedString,
    images: Arc<HashMap<String, Arc<Image>>>,
}

/// The preview of an editor buffer: a table for tabular data, else Markdown.
#[derive(Clone)]
enum Rendered {
    Markdown(SharedString),
    Grid(Entity<TableState<grid::GridDelegate>>),
}

/// Session-only state for an ordinary folder. It never calls the notes backend.
pub(crate) struct FolderWorkspace {
    pub folder: Folder,
    pub prefs: Preferences,
    pane_state: Entity<ResizableState>,
    pub(crate) tree: Entity<TreeState>,
    pub(crate) navigation_focus: FocusHandle,
    roots: Vec<TreeItem>,
    entries: HashMap<SharedString, Entry>,
    ids: HashMap<PathBuf, SharedString>,
    loaded: HashSet<PathBuf>,
    expanded: HashSet<PathBuf>,
    pub active: Option<SharedString>,
    documents: HashMap<PathBuf, FileBuffer>,
    message: String,
    pub error: Option<String>,
    pub(crate) vim: vim::Vim,
    replaying_vim_history: bool,
    /// Show the open file as rendered Markdown; the pane takes `preview_focus`.
    pub preview: bool,
    preview_focus: FocusHandle,
    views: HashMap<PathBuf, DocumentView>,
    /// The active buffer's converted preview, reused while its text is unchanged.
    preview_cache: Option<(PathBuf, SharedString, Rendered)>,
    /// A Markdown table opened from the preview, shown over its document.
    table: Option<(PathBuf, grid::Table)>,
    save_task: Option<Task<()>>,
    _subscriptions: Vec<Subscription>,
}

impl FolderWorkspace {
    pub fn new(
        folder: Folder,
        prefs: Preferences,
        pane_state: Entity<ResizableState>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let tree = cx.new(|cx| TreeState::new(cx));
        let mut workspace = Self {
            folder,
            prefs,
            pane_state,
            tree: tree.clone(),
            navigation_focus: cx.focus_handle(),
            roots: vec![],
            entries: HashMap::new(),
            ids: HashMap::new(),
            loaded: HashSet::new(),
            expanded: HashSet::new(),
            active: None,
            documents: HashMap::new(),
            message: "Select a file in the sidebar.".into(),
            error: None,
            vim: vim::Vim::default(),
            replaying_vim_history: false,
            preview: false,
            preview_focus: cx.focus_handle(),
            views: HashMap::new(),
            preview_cache: None,
            table: None,
            save_task: None,
            _subscriptions: vec![],
        };
        workspace.refresh(window, cx);
        workspace
            ._subscriptions
            .push(cx.observe_in(&tree, window, |this, tree, window, cx| {
                let id = tree.read(cx).selected_item().map(|item| item.id.clone());
                if let Some(id) = id.filter(|id| this.entries.get(id).is_some_and(|e| !e.directory))
                {
                    if this.active.as_ref() != Some(&id) {
                        this.open_file(id, false, window, cx);
                    }
                }
            }));
        workspace
    }

    pub fn label(&self) -> String {
        self.folder
            .root
            .file_name()
            .unwrap_or(self.folder.root.as_os_str())
            .to_string_lossy()
            .into_owned()
    }

    pub fn block_cursor(&self) -> bool {
        self.prefs.vim && self.vim.mode != vim::Mode::Insert
    }

    fn items(&mut self, parent: &Path) -> Result<Vec<TreeItem>, String> {
        let entries = self.folder.entries(parent)?;
        let mut items = vec![];
        for entry in entries {
            let next = self.ids.len();
            let id = self
                .ids
                .entry(entry.path.clone())
                .or_insert_with(|| format!("file-{next}").into())
                .clone();
            let mut item = TreeItem::new(id.clone(), entry.name.clone());
            if entry.directory {
                let children = if self.loaded.contains(&entry.path) {
                    self.items(&entry.path)?
                } else {
                    vec![]
                };
                item = item
                    .children(if children.is_empty() {
                        vec![
                            TreeItem::new(
                                format!("placeholder-{id}"),
                                if self.loaded.contains(&entry.path) {
                                    "Empty folder"
                                } else {
                                    "Loading…"
                                },
                            )
                            .disabled(true),
                        ]
                    } else {
                        children
                    })
                    .expanded(self.expanded.contains(&entry.path));
            }
            self.entries.insert(id, entry);
            items.push(item);
        }
        Ok(items)
    }

    pub fn refresh(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let selected = self.tree.read(cx).selected_item().cloned();
        match self.items(Path::new("")) {
            Ok(roots) => {
                self.roots = roots;
                self.tree.update(cx, |tree, cx| {
                    tree.set_items(self.roots.clone(), cx);
                    tree.set_selected_item(selected.as_ref(), cx);
                });
                // Clean buffers follow external edits; dirty drafts remain intact.
                for (path, buffer) in &mut self.documents {
                    if buffer.editor.read(cx).value().as_ref() == buffer.file.text {
                        if let Ok(file) = self.folder.read(path) {
                            if file.text != buffer.file.text {
                                buffer.editor.update(cx, |editor, cx| {
                                    editor.set_value(file.text.clone(), window, cx)
                                });
                            }
                            buffer.file = file;
                        }
                    }
                }
            }
            Err(error) => self.error = Some(error),
        }
        cx.notify();
    }

    pub(crate) fn toggle_directory(
        &mut self,
        id: &SharedString,
        expand: Option<bool>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(path) = self
            .entries
            .get(id)
            .filter(|e| e.directory)
            .map(|e| e.path.clone())
        else {
            return;
        };
        let expand = expand.unwrap_or(!self.expanded.contains(&path));
        if expand {
            self.loaded.insert(path.clone());
            self.expanded.insert(path);
        } else {
            self.expanded.remove(&path);
        }
        self.refresh(window, cx);
    }

    fn current_view(&self) -> Option<&DocumentView> {
        let entry = self.entries.get(self.active.as_ref()?)?;
        self.views.get(&entry.path)
    }

    pub fn current_editor(&self) -> Option<Entity<EditorState>> {
        let entry = self.entries.get(self.active.as_ref()?)?;
        self.documents
            .get(&entry.path)
            .map(|buffer| buffer.editor.clone())
    }

    #[cfg(test)]
    pub(crate) fn preview_text(&self) -> Option<SharedString> {
        self.current_view()
            .map(|view| view.markdown.clone())
            .or_else(|| match &self.preview_cache.as_ref()?.2 {
                Rendered::Markdown(text) => Some(text.clone()),
                Rendered::Grid(_) => None,
            })
    }

    #[cfg(test)]
    pub(crate) fn preview_grid(&self) -> Option<Entity<TableState<grid::GridDelegate>>> {
        match &self.preview_cache.as_ref()?.2 {
            Rendered::Grid(table) if self.preview => Some(table.clone()),
            _ => None,
        }
    }

    /// Convert the active buffer for the preview, reusing it while the text is unchanged.
    fn rendered_preview(&mut self, window: &mut Window, cx: &mut Context<Self>) -> Option<Rendered> {
        let editor = self.current_editor().filter(|_| self.preview)?;
        let path = self.entries.get(self.active.as_ref()?)?.path.clone();
        let text = editor.read(cx).value();
        if let Some((cached, source, out)) = &self.preview_cache {
            if *cached == path && *source == text {
                return Some(out.clone());
            }
        }
        let out = match convert::grid(&path, &text) {
            Some(data) => Rendered::Grid(grid::table(data, window, cx)),
            None => Rendered::Markdown(
                convert::preview_markdown(&path, &text)
                    .map(Into::into)
                    .unwrap_or_else(|| text.clone()),
            ),
        };
        self.preview_cache = Some((path, text, out.clone()));
        Some(out)
    }

    #[cfg(test)]
    pub(crate) fn entry_id(&self, path: &Path) -> SharedString {
        self.ids[path].clone()
    }

    pub fn refresh_from_disk(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.views.clear();
        if let Some(id) = self.active.clone() {
            if self.entries.get(&id).is_some_and(|e| convert::is_docx(&e.path)) {
                self.open_file(id, false, window, cx);
            }
        }
        if self.flush(cx).is_ok() {
            self.refresh(window, cx);
        } else {
            self.reload_file(window, cx);
        }
    }

    fn reload_file(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(path) = self
            .active
            .as_ref()
            .and_then(|id| self.entries.get(id))
            .map(|entry| entry.path.clone())
        else {
            return;
        };
        let Some(buffer) = self.documents.get(&path) else {
            return;
        };
        let dirty = buffer.editor.read(cx).value().as_ref() != buffer.file.text;
        if !dirty {
            self.apply_reload(&path, window, cx);
            return;
        }
        let answer = window.prompt(PromptLevel::Warning, "Reload this file from disk?",
            Some("Unsaved edits in this file will be discarded. Copy your draft first if you want to keep it."), &["Cancel", "Reload"], cx);
        cx.spawn_in(window, async move |view, cx| {
            if answer.await == Ok(1) {
                let _ = view.update_in(cx, |this, window, cx| this.apply_reload(&path, window, cx));
            }
        })
        .detach();
    }

    fn apply_reload(&mut self, path: &Path, window: &mut Window, cx: &mut Context<Self>) {
        match self.folder.read(path) {
            Ok(file) => {
                if let Some(buffer) = self.documents.get_mut(path) {
                    buffer.editor.update(cx, |editor, cx| {
                        editor.set_value(file.text.clone(), window, cx)
                    });
                    buffer.file = file;
                }
                self.error = None;
                self.vim.reset();
                self.refresh(window, cx);
            }
            Err(error) => self.error = Some(error),
        }
        cx.notify();
    }

    fn table_opener(
        &self,
        path: PathBuf,
        cx: &Context<Self>,
    ) -> impl Fn(&TableData, &mut Window, &mut App) + Send + Sync + 'static {
        let view = cx.weak_entity();
        move |data, window, cx| {
            let table = grid::from_markdown(data, window, cx);
            let _ = view.update(cx, |this, cx| {
                this.table = Some((path.clone(), table));
                cx.notify();
            });
        }
    }

    /// The opened Markdown table, while its document is still previewed.
    fn current_table(&self) -> Option<grid::Table> {
        let path = &self.entries.get(self.active.as_ref()?)?.path;
        let (owner, table) = self.table.as_ref()?;
        let previewed = self.current_view().is_some() || self.preview;
        (owner == path && previewed).then(|| table.clone())
    }

    pub fn focus(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if let Some(table) = self.current_table() {
            table.focus_handle(cx).focus(window, cx);
        } else if let Some(Rendered::Grid(table)) = self.rendered_preview(window, cx) {
            table.focus_handle(cx).focus(window, cx);
        } else if self.current_view().is_some() || self.preview && self.current_editor().is_some() {
            self.preview_focus.focus(window, cx);
        } else if let Some(editor) = self.current_editor() {
            editor.update(cx, |editor, cx| {
                editor.set_readonly(self.prefs.vim && self.vim.mode != vim::Mode::Insert, cx);
                editor.focus(window, cx);
            });
        } else {
            self.tree.update(cx, |tree, cx| tree.focus(window, cx));
        }
    }

    pub fn toggle_preview(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.current_view().is_some() {
            return;
        }
        self.preview = !self.preview;
        if !self.navigation_focus.contains_focused(window, cx) {
            self.focus(window, cx);
        }
        cx.notify();
    }

    pub fn open_file(
        &mut self,
        id: SharedString,
        focus: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(entry) = self.entries.get(&id).cloned() else {
            return;
        };
        if entry.directory || self.flush(cx).is_err() {
            return;
        }
        self.active = Some(id);
        self.error = None;
        self.vim.reset();
        if convert::is_docx(&entry.path) {
            if !self.views.contains_key(&entry.path) {
                match self.folder.read_docx(&entry.path) {
                    Ok(doc) => {
                        let images = doc
                            .images
                            .into_iter()
                            .filter_map(|(name, bytes)| {
                                let format = match convert::image_format(&name)? {
                                    "png" => ImageFormat::Png,
                                    "jpeg" => ImageFormat::Jpeg,
                                    "gif" => ImageFormat::Gif,
                                    "webp" => ImageFormat::Webp,
                                    "bmp" => ImageFormat::Bmp,
                                    "tiff" => ImageFormat::Tiff,
                                    _ => ImageFormat::Svg,
                                };
                                Some((name, Arc::new(Image::from_bytes(format, bytes))))
                            })
                            .collect();
                        self.views.insert(
                            entry.path.clone(),
                            DocumentView {
                                markdown: doc.markdown.into(),
                                images: Arc::new(images),
                            },
                        );
                    }
                    Err(message) => {
                        self.message = message;
                        cx.notify();
                        return;
                    }
                }
            }
            if focus {
                self.focus(window, cx);
            }
            cx.notify();
            return;
        }
        if !self.documents.contains_key(&entry.path) {
            let file = match self.folder.read(&entry.path) {
                Ok(file) if !entry.symlink => file,
                Ok(_) => {
                    self.message = "Symbolic links are not supported.".into();
                    cx.notify();
                    return;
                }
                Err(message) => {
                    self.message = message;
                    cx.notify();
                    return;
                }
            };
            let editor = cx.new(|cx| {
                let state = EditorState::new(window, cx)
                    .auto_close(false)
                    .smart_indent(false)
                    .line_number(false)
                    .soft_wrap(true)
                    .tab_size(TabSize {
                        tab_size: 2,
                        hard_tabs: false,
                    })
                    .default_value(file.text.clone());
                if entry
                    .path
                    .extension()
                    .is_some_and(|ext| ext.eq_ignore_ascii_case("md"))
                {
                    state
                        .language("markdown")
                        .folding(self.prefs.heading_folding)
                } else if entry
                    .path
                    .extension()
                    .is_some_and(|ext| ext.eq_ignore_ascii_case("json"))
                {
                    state.language("json")
                } else {
                    state
                }
            });
            let links = editor::link_support(&editor, cx);
            editor::color_links(&links, &editor.read(cx).value(), cx);
            let subscriptions = vec![
                cx.observe(&editor, |_, _, cx| cx.notify()),
                cx.subscribe(&editor, move |this, editor, event: &InputEvent, cx| {
                    if matches!(event, InputEvent::Change) {
                        editor::color_links(&links, &editor.read(cx).value(), cx);
                        this.schedule_save(cx);
                        cx.notify();
                    }
                }),
            ];
            self.documents.insert(
                entry.path,
                FileBuffer {
                    file,
                    editor,
                    _subscriptions: subscriptions,
                },
            );
        }
        if let Some(editor) = self.current_editor() {
            editor.update(cx, |editor, cx| editor.set_readonly(self.prefs.vim, cx));
            if focus {
                self.focus(window, cx);
            }
        }
        cx.notify();
    }

    fn schedule_save(&mut self, cx: &mut Context<Self>) {
        let delay = cx.background_executor().timer(Duration::from_millis(400));
        self.save_task = Some(cx.spawn(async move |view, cx| {
            delay.await;
            let _ = view.update(cx, |this, cx| {
                let _ = this.flush(cx);
            });
        }));
    }

    pub fn flush(&mut self, cx: &mut Context<Self>) -> Result<(), String> {
        for (path, buffer) in &mut self.documents {
            let text = buffer.editor.read(cx).value().to_string();
            if let Err(error) = self.folder.save(path, &mut buffer.file, &text) {
                if error == type_core::application::workspace::WORKSPACE_BUSY {
                    self.schedule_save(cx);
                    return Err(error);
                }
                let error = format!("{}: {error}", path.display());
                self.error = Some(error.clone());
                cx.notify();
                return Err(error);
            }
        }
        self.error = None;
        cx.notify();
        Ok(())
    }

    pub fn recover(&self, directory: &Path, encrypted: bool, cx: &App) {
        for (index, (path, buffer)) in self.documents.iter().enumerate() {
            let text = buffer.editor.read(cx).value();
            if text.as_ref() != buffer.file.text {
                let _ = std::fs::create_dir_all(directory);
                let text = if encrypted {
                    match type_core::encrypt_note_body_for_write(&text) {
                        Ok(text) => text,
                        Err(_) => continue,
                    }
                } else {
                    text.to_string()
                };
                let _ = std::fs::write(
                    directory.join(format!(
                        "folder-{}-{index}.txt",
                        type_core::now_ms().unwrap_or(0)
                    )),
                    text.as_bytes(),
                );
                eprintln!(
                    "Recovered unsaved file from {}",
                    self.folder.root.join(path).display()
                );
            }
        }
    }

    pub fn key_down(&mut self, event: &KeyDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        let editor_focused = self
            .current_editor()
            .is_some_and(|e| e.focus_handle(cx).is_focused(window));
        let content_focused = editor_focused || self.preview_focus.contains_focused(window, cx);
        if let Some(command) = keyboard::command(event, cfg!(target_os = "macos"), editor_focused) {
            window.prevent_default();
            cx.stop_propagation();
            match command {
                keyboard::Command::Save => {
                    let _ = self.flush(cx);
                }
                keyboard::Command::Refresh => self.refresh_from_disk(window, cx),
                keyboard::Command::Focus | keyboard::Command::Cycle => {
                    if content_focused {
                        self.prefs.sidebar = true;
                        self.tree.update(cx, |tree, cx| tree.focus(window, cx));
                    } else {
                        self.focus(window, cx);
                    }
                }
                keyboard::Command::Sidebar => {
                    self.prefs.sidebar = !self.prefs.sidebar;
                    if !self.prefs.sidebar {
                        self.focus(window, cx);
                    }
                }
                keyboard::Command::FontUp => {
                    self.prefs.font_size = (self.prefs.font_size + 1.).min(40.)
                }
                keyboard::Command::FontDown => {
                    self.prefs.font_size = (self.prefs.font_size - 1.).max(10.)
                }
                keyboard::Command::FontReset => self.prefs.font_size = 17.,
                keyboard::Command::Preview => self.toggle_preview(window, cx),
                // Profile CRUD and sync commands never act on an ordinary folder.
                _ => {}
            }
            cx.notify();
            return;
        }
        if self.navigation_focus.contains_focused(window, cx) {
            let key = event.keystroke.key.as_str();
            let m = event.keystroke.modifiers;
            if m.control && !m.platform && !m.alt && !m.shift && matches!(key, "d" | "u") {
                let entries = &self.entries;
                let mode = self.prefs.sidebar_paging;
                self.tree.update(cx, |tree, cx| {
                    paging::page(
                        tree,
                        mode,
                        key == "d",
                        |row| entries.get(&row.item().id).is_some_and(|e| e.directory),
                        cx,
                    )
                });
                window.prevent_default();
                cx.stop_propagation();
                cx.notify();
                return;
            }
            if event.keystroke.modifiers.control
                || event.keystroke.modifiers.platform
                || event.keystroke.modifiers.alt
            {
                return;
            }
            let index = self.tree.read(cx).selected_index().unwrap_or(0);
            let id = self
                .tree
                .read(cx)
                .selected_item()
                .map(|item| item.id.clone());
            match key {
                "j" | "down" | "k" | "up" => {
                    let next = if key == "j" || key == "down" {
                        if self.tree.read(cx).entry(index + 1).is_some() {
                            index + 1
                        } else {
                            index
                        }
                    } else {
                        index.saturating_sub(1)
                    };
                    self.tree.update(cx, |tree, cx| {
                        tree.set_selected_index(Some(next), cx);
                        tree.scroll_to_item(next, ScrollStrategy::Nearest);
                    });
                }
                "h" | "left" | "l" | "right" => {
                    if let Some(id) = id {
                        let folder = if self.entries.get(&id).is_some_and(|e| e.directory) {
                            Some(id)
                        } else {
                            parent_folder(&self.roots, &id)
                        };
                        if let Some(id) = folder {
                            self.toggle_directory(
                                &id,
                                Some(key == "l" || key == "right"),
                                window,
                                cx,
                            );
                        }
                    }
                }
                "enter" => {
                    if let Some(id) = id {
                        if self.entries.get(&id).is_some_and(|e| e.directory) {
                            self.toggle_directory(&id, None, window, cx);
                        } else {
                            self.open_file(id, true, window, cx);
                        }
                    }
                }
                _ => return,
            }
            window.prevent_default();
            cx.stop_propagation();
            cx.notify();
        } else if self.current_table().is_some() {
            if let grid::TableKey::Close = grid::key(event, true, window, cx) {
                self.table = None;
                self.focus(window, cx);
                cx.notify();
            }
        } else if self.preview && self.current_editor().is_some() {
            // The hidden editor must not receive Vim edits. Esc or i edits again.
            let stroke = &event.keystroke;
            let plain = !stroke.modifiers.control && !stroke.modifiers.platform;
            if plain && matches!(stroke.key.as_str(), "escape" | "i") {
                window.prevent_default();
                cx.stop_propagation();
                self.toggle_preview(window, cx);
            } else if let Some(Rendered::Grid(_)) = self.preview_cache.as_ref().map(|c| &c.2) {
                grid::key(event, false, window, cx);
            }
        } else {
            self.vim_key(event, window, cx);
        }
    }

    fn vim_key(&mut self, event: &KeyDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        use gpui_kit::component::input::{MoveDown, MoveUp, Search};
        if !self.prefs.vim {
            return;
        }
        let Some(editor) = self.current_editor() else {
            return;
        };
        if !editor.focus_handle(cx).is_focused(window) {
            return;
        }
        let stroke = &event.keystroke;
        if stroke.modifiers.platform || stroke.modifiers.alt {
            return;
        }
        let key = keyboard::modal_key(stroke);
        if stroke.modifiers.control
            && !matches!(
                key.as_str(),
                "ctrl-r" | "ctrl-[" | "ctrl-j" | "ctrl-k" | "ctrl-d" | "ctrl-u"
            )
        {
            return;
        }
        if key == "ctrl-j" || key == "ctrl-k" {
            for _ in 0..5 {
                window.dispatch_action(
                    if key == "ctrl-j" {
                        Box::new(MoveDown)
                    } else {
                        Box::new(MoveUp)
                    },
                    cx,
                );
            }
            window.prevent_default();
            cx.stop_propagation();
            return;
        }
        let value = editor.read(cx).value();
        let cursor = editor.read(cx).cursor();
        let literal = stroke.key_char.as_deref().unwrap_or(&stroke.key);
        let Some(effects) = self.vim.key(&key, literal, &value, cursor) else {
            return;
        };
        window.prevent_default();
        cx.stop_propagation();
        // Read-only Normal/Visual modes also reject IME commits and native paste.
        // Modal edit effects temporarily enter the engine's editable path.
        editor.update(cx, |state, cx| state.set_readonly(false, cx));
        let mut native_motion = false;
        for effect in effects {
            match effect {
                vim::Effect::Select(range) => {
                    editor.update(cx, |state, cx| state.set_selected_range(range, cx))
                }
                vim::Effect::Replace(range, text, cursor) => editor.update(cx, |state, cx| {
                    state.set_selected_range(range, cx);
                    state.replace(text, window, cx);
                    state.set_selected_range(cursor..cursor, cx);
                }),
                vim::Effect::Vertical(down, count) => {
                    if self.vim.visual() {
                        let head = self.vim.head;
                        editor.update(cx, |state, cx| state.set_selected_range(head..head, cx));
                    }
                    for _ in 0..count {
                        window.dispatch_action(
                            if down {
                                Box::new(MoveDown)
                            } else {
                                Box::new(MoveUp)
                            },
                            cx,
                        );
                    }
                    native_motion = true;
                }
                vim::Effect::HalfPage(down, count) => {
                    let state = editor.read(cx);
                    let rows = count.unwrap_or_else(|| {
                        state
                            .line_height()
                            .map(|height| {
                                (state.input_bounds().size.height / height / 2.)
                                    .floor()
                                    .max(1.) as usize
                            })
                            .unwrap_or(1)
                    });
                    // Native cursor-follow scrolls only when the destination leaves
                    // the viewport; paging must not pin the new row to the top.
                    if self.vim.visual() {
                        let head = self.vim.head;
                        editor.update(cx, |state, cx| state.set_selected_range(head..head, cx));
                    }
                    for _ in 0..rows {
                        window.dispatch_action(
                            if down {
                                Box::new(MoveDown)
                            } else {
                                Box::new(MoveUp)
                            },
                            cx,
                        );
                    }
                    native_motion = true;
                }
                vim::Effect::Undo(count) => {
                    self.replay_vim_history(editor.clone(), true, count, window, cx)
                }
                vim::Effect::Redo(count) => {
                    self.replay_vim_history(editor.clone(), false, count, window, cx)
                }
                vim::Effect::Search => window.dispatch_action(Box::new(Search), cx),
            }
        }
        let id = self.active.clone();
        let view = cx.weak_entity();
        // Native actions are deferred by GPUI. Restore the gate after they run.
        window.defer(cx, move |_, cx| {
            let _ = view.update(cx, |this, cx| {
                if this.active != id {
                    return;
                }
                if native_motion {
                    let state = editor.read(cx);
                    let range = this.vim.finish_motion(&state.value(), state.cursor());
                    if this.vim.visual() {
                        editor.update(cx, |state, cx| state.set_selected_range(range, cx));
                    }
                }
                editor.update(cx, |state, cx| {
                    state.set_readonly(this.prefs.vim && this.vim.mode != vim::Mode::Insert, cx)
                });
                cx.notify();
            });
        });
        cx.notify();
    }

    /// A click in the file enters Insert at the caret; see `editor::pointer_mode`.
    fn pointer_up(&mut self, event: &MouseUpEvent, window: &mut Window, cx: &mut Context<Self>) {
        if self.preview {
            return;
        }
        let Some(editor) = self.current_editor() else {
            return;
        };
        if editor::pointer_mode(&mut self.vim, self.prefs.vim, &editor, event, window, cx) {
            cx.notify();
        }
    }

    fn replay_vim_history(
        &self,
        editor: Entity<EditorState>,
        undo: bool,
        count: usize,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        use gpui_kit::component::input::{Redo, Undo};
        let id = self.active.clone();
        let owner = cx.weak_entity();
        window.defer(cx, move |window, cx| {
            let ready = owner
                .update(cx, |this, cx| {
                    if this.active != id {
                        return false;
                    }
                    this.replaying_vim_history = true;
                    editor.update(cx, |state, cx| state.set_readonly(false, cx));
                    cx.notify();
                    true
                })
                .unwrap_or(false);
            if !ready {
                return;
            }
            // Kit registers history listeners only when rendered editable and
            // exposes no public replay API. Rebuild those listeners, dispatch
            // synchronously, then restore the read-only frame in this callback.
            // No platform input can arrive between these two draws.
            window.draw(cx).clear(cx);
            let focus = editor.focus_handle(cx);
            for _ in 0..count {
                if undo {
                    focus.dispatch_action(&Undo, window, cx);
                } else {
                    focus.dispatch_action(&Redo, window, cx);
                }
            }
            let _ = owner.update(cx, |this, cx| {
                this.replaying_vim_history = false;
                let state = editor.read(cx);
                let cursor = state.selected_range().start;
                let range = this.vim.finish_motion(&state.value(), cursor);
                editor.update(cx, |state, cx| {
                    state.set_selected_range(range, cx);
                    state.set_readonly(this.prefs.vim && this.vim.mode != vim::Mode::Insert, cx);
                });
                cx.notify();
            });
            window.draw(cx).clear(cx);
        });
    }

    fn render_tree(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let view = cx.weak_entity();
        let entries = self.entries.clone();
        tree(&self.tree, move |_, row, selected, _, _cx| {
            let id = row.item().id.clone();
            let directory = entries.get(&id).is_some_and(|e| e.directory);
            let view = view.clone();
            ListItem::new(SharedString::from(format!("folder-row-{id}")))
                .selected(selected)
                .h(px(32.))
                .text_sm()
                .pl(px(12. + 16. * row.depth() as f32))
                .pr_2()
                .child(
                    h_flex()
                        .w_full()
                        .min_w_0()
                        .gap_2()
                        .child(div().w(px(12.)).flex_none().when(directory, |cell| {
                            cell.child(
                                Icon::new(if row.is_expanded() {
                                    IconName::ChevronDown
                                } else {
                                    IconName::ChevronRight
                                })
                                .size(px(12.)),
                            )
                        }))
                        .child(
                            Icon::new(if directory {
                                if row.is_expanded() {
                                    IconName::FolderOpen
                                } else {
                                    IconName::Folder
                                }
                            } else {
                                IconName::FileText
                            })
                            .size(px(15.))
                            .flex_none(),
                        )
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .truncate()
                                .child(row.item().label.clone()),
                        ),
                )
                .on_click(move |_, window, cx| {
                    let _ = view.update(cx, |this, cx| {
                        if !this.entries.contains_key(&id) {
                            return;
                        }
                        if directory {
                            this.tree.update(cx, |tree, cx| tree.focus(window, cx));
                            this.toggle_directory(&id, None, window, cx);
                        } else {
                            // The sidebar keeps focus; Enter or a click in the file edits.
                            this.open_file(id.clone(), false, window, cx);
                            this.tree.update(cx, |tree, cx| tree.focus(window, cx));
                        }
                        this.tree.update(cx, |tree, cx| {
                            tree.set_selected_item(Some(&TreeItem::new(id.clone(), "")), cx)
                        });
                    });
                })
        })
    }
}

impl Render for FolderWorkspace {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let editor = self.current_editor();
        let has_editor = editor.is_some();
        let path = self
            .active
            .as_ref()
            .and_then(|id| self.entries.get(id))
            .map(|entry| entry.path.clone())
            .unwrap_or_default();
        let id = path.to_string_lossy().into_owned();
        let preview = self.rendered_preview(window, cx);
        let view = self
            .current_view()
            .map(|view| (view.markdown.clone(), view.images.clone()));
        let has_view = view.is_some();
        let overlay = self.current_table();
        let view = view.filter(|_| overlay.is_none());
        let editor = editor.filter(|_| overlay.is_none());
        let dirty = self
            .active
            .as_ref()
            .and_then(|id| self.entries.get(id))
            .and_then(|entry| self.documents.get(&entry.path))
            .is_some_and(|buffer| buffer.editor.read(cx).value().as_ref() != buffer.file.text);
        let content = div()
            .relative()
            .size_full()
            .min_w_0()
            .min_h_0()
            .pt(px(64.))
            .when_some(view, |pane, (markdown, images)| {
                pane.child(
                    div()
                        .size_full()
                        .track_focus(&self.preview_focus)
                        .child(editor::markdown_preview(
                            markdown,
                            self.prefs.font_size,
                            &id,
                            move |uri| {
                                uri.strip_prefix("docx:")
                                    .and_then(|part| images.get(part))
                                    .map(|image| ImageSource::from(image.clone()))
                                    .unwrap_or_else(|| ImageSource::from(uri.clone()))
                            },
                            self.table_opener(path.clone(), cx),
                            cx,
                        )),
                )
            })
            .when_some(overlay, |pane, table| {
                let view = cx.weak_entity();
                pane.child(grid::overlay(
                    &table,
                    move |window, cx| {
                        let _ = view.update(cx, |this, cx| {
                            this.table = None;
                            this.focus(window, cx);
                            cx.notify();
                        });
                    },
                    cx,
                ))
            })
            .when_some(editor, |pane, editor| {
                if let Some(Rendered::Grid(table)) = preview {
                    pane.child(
                        div()
                            .id("note-preview")
                            .test_support()
                            .size_full()
                            .px_4()
                            .pb_6()
                            .track_focus(&self.preview_focus)
                            .child(DataTable::new(&table).stripe(true)),
                    )
                } else if let Some(Rendered::Markdown(preview)) = preview {
                    pane.child(
                        div()
                            .size_full()
                            .track_focus(&self.preview_focus)
                            .child(editor::markdown_preview(
                                preview,
                                self.prefs.font_size,
                                &id,
                                editor::attachment_images(self.folder.root.clone(), id.clone()),
                                self.table_opener(path.clone(), cx),
                                cx,
                            )),
                    )
                } else {
                    pane.child(
                        editor::EditorAppearance {
                            prefs: &self.prefs,
                            vim: &self.vim,
                            images: &[],
                        }
                        .render(
                            &editor,
                            false,
                            self.replaying_vim_history,
                            cx.listener(|this, event: &MouseUpEvent, window, cx| {
                                this.pointer_up(event, window, cx)
                            }),
                            cx,
                        ),
                    )
                }
            })
            .when(!has_editor && !has_view, |pane| {
                pane.child(
                    div()
                        .p_6()
                        .text_color(cx.theme().muted_foreground)
                        .child(self.message.clone()),
                )
            })
            .when(has_editor, |pane| {
                pane.child(
                    div()
                        .id("folder-save-state")
                        .test_support()
                        .absolute()
                        .bottom(px(8.))
                        .right(px(12.))
                        .text_size(px(11.))
                        .text_color(cx.theme().muted_foreground.opacity(0.55))
                        .child(if dirty { "Unsaved" } else { "Saved" }),
                )
            });
        let mut body = div()
            .id("folder-workspace")
            .test_support()
            .relative()
            .size_full()
            .min_h_0();
        if self.prefs.sidebar {
            body = body.child(
                h_resizable("folder-panes")
                    .with_state(&self.pane_state)
                    .child(
                        resizable_panel()
                            .size(px(330.))
                            .size_range(px(240.)..px(600.))
                            .child(
                                v_flex()
                                    .id("folder-sidebar")
                                    .test_support()
                                    .size_full()
                                    .pt(px(64.))
                                    .track_focus(&self.navigation_focus)
                                    .child(
                                        h_flex()
                                            .id("folder-sidebar-header")
                                            .test_support()
                                            .h(px(40.))
                                            .px_3()
                                            .gap_2()
                                            .flex_none()
                                            .text_sm()
                                            .child(
                                                div()
                                                    .flex_1()
                                                    .truncate()
                                                    .font_weight(FontWeight::SEMIBOLD)
                                                    .child(self.label()),
                                            )
                                            .child(
                                                Button::new("folder-refresh")
                                                    .ghost()
                                                    .small()
                                                    .icon(IconName::RefreshCw)
                                                    .tooltip("Refresh folder and open files")
                                                    .on_click(cx.listener(
                                                        |this, _, window, cx| {
                                                            this.refresh_from_disk(window, cx);
                                                        },
                                                    )),
                                            ),
                                    )
                                    .child(div().flex_1().min_h_0().child(self.render_tree(cx))),
                            ),
                    )
                    .child(
                        resizable_panel().size_range(px(380.)..Pixels::MAX).child(
                            div()
                                .id("folder-content-pane")
                                .test_support()
                                .size_full()
                                .child(content),
                        ),
                    ),
            );
        } else {
            body = body.child(content);
        }
        body.when_some(self.error.clone(), |body, error| {
            body.child(
                div()
                    .absolute()
                    .bottom(px(44.))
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
        })
    }
}
