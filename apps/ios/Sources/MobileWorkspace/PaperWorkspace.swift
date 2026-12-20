import SwiftUI

/// Both apps mount this same paper and menu. The owner supplies its storage
/// operations and any additional menu rows (the library in the full app).
public struct PaperWorkspace<MenuRows: View>: View {
    @Binding var text: String
    @Binding var menuOpen: Bool
    @Binding var invitation: URL?
    let pageID: UUID
    let editable: Bool
    let microphone: CaptureMicrophone
    let attached: Bool
    let pending: Int?
    let connection: DesktopConnection
    let newPage: () async -> Bool
    let mic: () -> Void
    let sync: () async throws -> Void
    let pair: (String) async throws -> Void
    /// Opens the note before the current one (pull down from the top).
    let previousPage: (() async -> Bool)?
    let hasPrevious: Bool
    /// While browsing back, the note after this one (a short pull up).
    let nextPage: (() async -> Bool)?
    let hasNext: Bool
    /// The page's finished take, if any, for the player.
    let audio: URL?
    /// A saved note can still have a transcript when its audio is off-device.
    let audioUnavailable: String?
    /// A saved note opened by browsing rather than the page being written:
    /// no Record or placeholder, the date on top and the player under it.
    let viewing: Bool
    let date: Date?
    @State private var playback = AudioPlayback()
    /// The notes on this device for the menu, and opening one of them.
    let notes: () -> [NoteListItem]
    let openNote: (String) async -> Bool
    /// The library's folders; without them the Folders tab shows samples.
    let folders: (() -> FolderLibrary)?
    /// Changes whenever the owner's notes change, so an open menu relists.
    let libraryRevision: Int
    /// The owner's sync state; nil keeps the paper's own Sync now status.
    /// Read only inside `SyncReader`s: a running sync updates its steps
    /// several times a second, which must not rebuild the whole workspace.
    let selectRelay: ((Bool) async throws -> Void)?
    let syncSource: (() -> SyncInfo?)?
    @State private var menuNotes: [NoteListItem] = []
    @State private var menuFolders: FolderLibrary?
    @State private var menuTab = MenuTab.stream
    @AppStorage(NoteFilter.storageKey) private var filter = NoteFilter.active
    /// Folder pages pushed from the menu, and the tree's open folders; both
    /// survive closing the menu.
    @State private var folderPath: [FolderRoute] = []
    @State private var folderBackDrag: CGFloat = 0
    @State private var draggingFolder = false
    @State private var expandedFolders: Set<String> = ["Projects"]
    @State private var swipeGate = SwipeGate()
    let rows: MenuRows

    /// Which panel lies under the paper: the menu (swipe right) or sync (swipe left).
    /// On a saved note, swiping left reveals quick actions instead of sync.
    private typealias Side = SheetSide
    @State private var side = Side.menu
    @State private var syncOpen = false
    @State private var actionsOpen = false
    @State private var browsing = false
    @State private var steppingForward = false
    /// Pull distances past either end, read only by `PullFade` and
    /// `LivePullGauge`, so a frame of a pull does not rebuild the workspace.
    /// The levels it crosses (`pullLevel`, `readyDown`) change rarely.
    @State private var pulls = PullState()
    @State private var themeCache = ThemeCache()
    private var pullLevel: Int { pulls.level }
    private var readyDown: Bool { pulls.readyDown }
    @State private var topHintOpacity = 1.0

    @State private var recordedPage: UUID?
    // "Pause" fresh-note transition (React Native's second option).
    @State private var oldOpacity = 1.0
    /// The blank page's placeholder (and Record, when it was hidden) fade in
    /// on this; it may keep fading after the editor has been handed over.
    @State private var freshOpacity = 1.0
    @State private var recordFades = false
    @AppStorage(FilingTransition.storageKey) private var filingTransition = FilingTransition.quick
    @AppStorage(AppearanceKey.preset) private var themePreset = ThemePreset.system
    @AppStorage(AppearanceKey.background) private var themeBackground = "#EFE7FF"
    @AppStorage(AppearanceKey.text) private var themeText = "#251536"
    @AppStorage(AppearanceKey.font) private var noteFont = NoteFont.system
    @AppStorage(AppearanceKey.fontSize) private var noteFontSize = PaperTheme.defaultFontSize
    /// Read so a Dynamic Type change rescales the note font.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(PullGauge.storageKey) private var pullGauge = true
    @AppStorage(PullStyle.storageKey) private var pullStyle = PullStyle.header
    @AppStorage(DateSize.storageKey) private var dateSize = DateSize.small
    @AppStorage(MenuButtonAtTop.storageKey) private var menuButtonAtTop = true
    @AppStorage(NoteActionsStyle.storageKey) private var actionsStyle = NoteActionsStyle.overlayFlat
    /// Experiment: the note's left edge moves with quick actions.
    @AppStorage(NoteActionsStyle.shiftKey) private var actionsShift = true
    @AppStorage(NoteActionsWidth.storageKey) private var actionsWidthChoice = NoteActionsWidth.standard
    /// Experiment: the actions share the whole screen height, safe areas included.
    @AppStorage(NoteActionsStyle.fullHeightKey) private var actionsFullHeight = false
    @State private var hintOpacity = 1.0
    @State private var stripOpacity = 1.0
    @State private var controlsVisible = true
    /// The editor is scrolled to its first line: only then does the date show.
    @State private var scrollTop: CGFloat = 0
    /// The menu's Stream/Folders tabs, in window coordinates.
    @State private var tabsFrame = CGRect.zero
    @State private var keyboardUp = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var settings = false
    @State private var preferences = false
    @State private var scanOnOpen = false
    @State private var filing = false
    @State private var status: String?
    @State private var failure: String?
    @State private var working = false
    /// The swipe's distance. Only the `Slide` modifiers read it, so a frame
    /// of the swipe moves the layers without rebuilding the editor and menu.
    @State private var sheetDrag = SheetDrag()
    @State private var configured = false
    @State private var desktop: String?
    @State private var filedPage: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(text: Binding<String>, menuOpen: Binding<Bool>, invitation: Binding<URL?>, pageID: UUID,
                editable: Bool, microphone: CaptureMicrophone, attached: Bool, pending: Int? = nil,
                connection: DesktopConnection, newPage: @escaping () async -> Bool,
                mic: @escaping () -> Void, sync: @escaping () async throws -> Void,
                pair: @escaping (String) async throws -> Void,
                previousPage: (() async -> Bool)? = nil, hasPrevious: Bool = false,
                nextPage: (() async -> Bool)? = nil, hasNext: Bool = false, audio: URL? = nil,
                audioUnavailable: String? = nil, viewing: Bool = false, date: Date? = nil,
                notes: @escaping () -> [NoteListItem] = { [] },
                openNote: @escaping (String) async -> Bool = { _ in false },
                folders: (() -> FolderLibrary)? = nil, libraryRevision: Int = 0,
                syncInfo: (() -> SyncInfo?)? = nil,
                selectRelay: ((Bool) async throws -> Void)? = nil,
                @ViewBuilder menuRows: () -> MenuRows) {
        _text = text; _menuOpen = menuOpen; _invitation = invitation
        self.pageID = pageID; self.editable = editable
        self.microphone = microphone; self.attached = attached; self.pending = pending
        self.connection = connection; self.newPage = newPage; self.mic = mic
        self.sync = sync; self.pair = pair
        self.previousPage = previousPage; self.hasPrevious = previousPage != nil && hasPrevious
        self.nextPage = nextPage; self.hasNext = nextPage != nil && hasNext
        self.audio = audio; self.audioUnavailable = audioUnavailable
        self.viewing = viewing; self.date = date
        self.notes = notes; self.openNote = openNote
        self.folders = folders; self.libraryRevision = libraryRevision
        self.selectRelay = selectRelay
        self.syncSource = syncInfo
        rows = menuRows()
    }

    /// Matches the React Native shell: 220 ms Reanimated `withTiming`
    /// (quadratic ease-in-out) for buttons and released swipes alike.
    private var motion: Animation? {
        reduceMotion ? nil : .timingCurve(0.455, 0.03, 0.515, 0.955, duration: 0.22)
    }

    private func setMenu(_ open: Bool) {
        if open { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        moveSheet {
            if open { side = .menu }
            menuOpen = open
        }
    }

    private func setSync(_ open: Bool) {
        if open { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        moveSheet {
            if open { side = .sync }
            syncOpen = open
        }
    }

    private func setActions(_ open: Bool) {
        if open { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        moveSheet {
            if open { side = .actions }
            actionsOpen = open
        }
    }

    private var showingSide: Side { menuOpen ? .menu : syncOpen ? .sync : actionsOpen ? .actions : side }

    private func sheetBase(width: CGFloat, strip: CGFloat) -> CGFloat {
        menuOpen ? width : syncOpen ? -width : actionsOpen ? -strip : 0
    }

    /// Opens or closes a panel with the paper kept where it stands on
    /// screen, then settles it frame by frame (`SheetDrag.settle`) rather
    /// than with a SwiftUI animation, so a touch can catch it mid-way, as in
    /// React Native.
    private func moveSheet(_ change: () -> Void) {
        let width = sheetDrag.width, strip = sheetDrag.strip
        guard width > 1 else { withAnimation(motion) { change() }; return }
        let before = sheetDrag.active
            ? SheetGeometry.visual(raw: sheetDrag.raw, showing: sheetDrag.showing, width: width, strip: strip)
            : SheetGeometry.visual(raw: sheetBase(width: width, strip: strip), showing: showingSide,
                                   width: width, strip: strip)
        withAnimation(motion) { change() }
        let showing = showingSide
        sheetDrag.settle(from: SheetGeometry.raw(visual: before, showing: showing, strip: strip),
                         to: sheetBase(width: width, strip: strip), showing: showing, animated: !reduceMotion)
    }

    /// The quick actions strip, from a little under a third of the screen.
    private func actionsWidth(_ width: CGFloat) -> CGFloat {
        min(actionsWidthChoice.limit, (width * actionsWidthChoice.fraction).rounded())
    }

    /// A pull, filing or browsing transition owns the page.
    private var turning: Bool { filing || browsing }

    /// Settings slides in from the right over the menu, like React Native's
    /// native stack, and swipes back to it.
    public var body: some View {
        NavigationStack {
            workspace
                .navigationTitle("Menu")
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(isPresented: $preferences) { SettingsView() }
                .navigationDestination(isPresented: $settings) {
                    SyncReader(source: syncSource) { syncInfo in
                        SyncSetupView(connection: connection, paired: isPaired(syncInfo), desktop: desktopName(for: syncInfo),
                                      invitation: $invitation, scanOnOpen: scanOnOpen, info: syncInfo, selectRelay: selectRelay,
                                      progress: syncInfo?.pairing) { value in
                            try await pair(value)
                            configured = true
                            desktop = connection.desktopName
                            if syncSource == nil { status = "Desktop paired" }
                        }
                    }
                }

        }
    }

    private var workspace: some View {
        GeometryReader { safe in
            GeometryReader { canvas in
                let width = max(1, canvas.size.width)
                let strip = actionsWidth(width)
                let showing = showingSide
                let base = sheetBase(width: width, strip: strip)
                let _ = sheetDrag.measure(width: width, strip: strip)
                // The paper moves right over the menu or left over sync. On a
                // saved note it narrows as far as the quick actions, with some
                // resistance beyond them.
                let sheet = SheetGeometry(drag: sheetDrag, width: width, strip: strip, base: base, showing: showing)
                let panelOpen = menuOpen || syncOpen || actionsOpen
                ZStack(alignment: .leading) {
                    folderBrowser(insets: safe.safeAreaInsets, width: width)
                        .frame(width: width)
                        .opacity(showing == .menu ? 1 : 0)
                        // A swipe in progress lets go of the row it started on.
                        .modifier(Slide(sheet: sheet, layer: .menu(open: menuOpen)))
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(!menuOpen)
                    syncPanel
                        .padding(safe.safeAreaInsets)
                        .frame(width: width)
                        .modifier(Slide(sheet: sheet, layer: .sync))
                        .opacity(showing == .sync ? 1 : 0)
                        .allowsHitTesting(syncOpen)
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(!syncOpen)
                    if actionsStyle == .narrow {
                        quickActions(insets: safe.safeAreaInsets, width: strip)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .opacity(showing == .actions ? 1 : 0)
                            .allowsHitTesting(actionsOpen)
                            .accessibilityElement(children: .contain)
                            .accessibilityHidden(!actionsOpen)
                    }
                    // The covered panel is dimmed and brightens as the page
                    // slides away, instead of an edge shadow.
                    Color.black
                        .modifier(Slide(sheet: sheet, layer: .dim))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    // Quick actions keep the note's left edge in place: either
                    // the note narrows from the right (the text reflows) or
                    // the actions slide over it. Menu and sync move the page.
                    let narrows = showing == .actions && actionsStyle == .narrow && !actionsShift
                    paper(insets: safe.safeAreaInsets)
                        .allowsHitTesting(!panelOpen) // Not while filing: that would drop the keyboard.
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(panelOpen)
                        .background(theme.background)
                        .overlay {
                            // Tapping the narrowed note puts it back.
                            if actionsOpen {
                                Color.clear.contentShape(Rectangle())
                                    .onTapGesture { setActions(false) }
                                    .accessibilityHidden(true)
                            }
                        }
                        .modifier(Slide(sheet: sheet, layer: .paper(narrows: narrows,
                                                                   pinned: showing == .actions && !actionsShift)))
                    if actionsStyle != .narrow && showing == .actions {
                        let flat = actionsStyle == .overlayFlat
                        quickActions(insets: safe.safeAreaInsets, width: strip)
                            // The background runs on past the right edge, so a
                            // pull beyond the strip never shows where it ends.
                            .background(alignment: .leading) {
                                ZStack {
                                    theme.background
                                    // Flat: the same tint as the panels under the paper.
                                    if flat { Color.black.opacity(0.08 * (1 - strip / width)) }
                                }
                                .frame(width: strip + width)
                            }
                            .overlay(alignment: .leading) {
                                Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5)
                            }
                            .modifier(Slide(sheet: sheet, layer: .actions(flat: flat)))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .allowsHitTesting(actionsOpen)
                            .accessibilityElement(children: .contain)
                            .accessibilityHidden(!actionsOpen)
                    }
                }
                .clipped()
                .contentShape(Rectangle())
                // A sheet still settling can be caught and thrown either way.
                .gesture(MenuPan(right: !menuOpen || !folderPath.isEmpty || sheetDrag.settling,
                                 left: (!syncOpen && !actionsOpen) || sheetDrag.settling,
                                 enabled: editable && !working && !turning,
                                 excluded: menuOpen && folderPath.isEmpty ? [tabsFrame] : [], moved: { dx, direction in
                    if !swipeGate.swiping {
                        swipeGate.swiping = true
                        draggingFolder = menuOpen && !folderPath.isEmpty && direction > 0 && !sheetDrag.settling
                        // From the paper at rest, the first direction picks the
                        // panel; a caught sheet keeps the one it shows.
                        if !panelOpen && !sheetDrag.active { side = direction > 0 ? .menu : viewing ? .actions : .sync }
                        sheetDrag.grab(base: sheetBase(width: width, strip: strip), showing: showingSide)
                        // As in React Native: the keyboard goes as the swipe starts.
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    if draggingFolder { folderBackDrag = min(width, max(0, dx)) }
                    else { sheetDrag.follow(dx) }
                }) { _, speed, ended in
                    swipeGate.swiping = false
                    swipeGate.endedAt = CACurrentMediaTime()
                    if draggingFolder {
                        draggingFolder = false
                        withAnimation(motion) {
                            if ended && (speed > 500 || (speed >= -500 && folderBackDrag >= width * 0.3)) {
                                popFolder()
                            }
                            folderBackDrag = 0
                        }
                        return
                    }
                    // From where the sheet stands, which includes where it was caught.
                    let base = sheetBase(width: width, strip: strip)
                    let dx = sheetDrag.position(base: base) - base
                    moveSheet {
                        if ended {
                            let flick: CGFloat = speed > 500 ? 1 : speed < -500 ? -1 : 0
                            if menuOpen { menuOpen = flick != 0 ? flick > 0 : dx >= -width * 0.3 }
                            else if syncOpen { syncOpen = flick != 0 ? flick < 0 : dx <= width * 0.3 }
                            else if actionsOpen { actionsOpen = flick != 0 ? flick < 0 : dx <= strip * 0.4 }
                            else if side == .menu { menuOpen = flick != 0 ? flick > 0 : dx >= width * 0.3 }
                            else if side == .actions { actionsOpen = flick != 0 ? flick < 0 : dx <= -strip * 0.5 }
                            else { syncOpen = flick != 0 ? flick < 0 : dx <= -width * 0.3 }
                        }
                    }
                })
                .animation(motion, value: menuOpen)
                .animation(motion, value: syncOpen)
                .animation(motion, value: actionsOpen)
            }
            // The canvas spans the whole screen. `safe` reports the status
            // bar, home indicator and keyboard once; nothing else insets it.
            .ignoresSafeArea()
        }
        // The theme's paper is behind every panel too.
        .background(theme.background.ignoresSafeArea())
        .environment(\.swipeGate, swipeGate)
        .preferredColorScheme(theme.scheme)
        .tint(.primary)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .onAppear { configured = connection.configured; desktop = connection.desktopName }
        .onChange(of: pageID) { old, _ in
            // Filing keeps whatever the writer had: hidden icons stay hidden.
            if filedPage != old { controlsVisible = true }
            scrollTop = 0
        }
        // A page's audio keeps one path, so reload on every page and take.
        .onChange(of: PlaybackSource(page: pageID, audio: microphone.recording ? nil : audio,
                                     takes: microphone.savedTakes), initial: true) { _, source in
            playback.load(source.audio)
        }
        .onChange(of: microphone.recording) { _, active in
            if active {
                recordedPage = pageID
                preferences = false
                settings = false
                syncOpen = false
                actionsOpen = false
            }
            controlsVisible = true
        }
        .onChange(of: menuOpen) { _, open in
            if open { side = .menu; relist() }
            panelChanged(open)
        }
        .onChange(of: libraryRevision) { if menuOpen || !folderPath.isEmpty { relist() } }
        .onChange(of: syncOpen) { _, open in
            if open { side = .sync }
            panelChanged(open)
        }
        .onChange(of: actionsOpen) { _, open in
            if open { side = .actions }
            panelChanged(open)
        }
        .onChange(of: pageID) { if actionsOpen { actionsOpen = false } }
        .onChange(of: invitation != nil && editable && !working && !turning, initial: true) { _, present in
            if present { menuOpen = true; scanOnOpen = false; settings = true }
        }
        .onChange(of: settings) { _, open in if !open { invitation = nil } }
        .alert("Sync", isPresented: Binding(get: { failure != nil && !settings }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
    }

    private func panelChanged(_ open: Bool) {
        controlsVisible = true
        if open {
            filedPage = nil
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    /// The editor's 1.53x line height adds its extra space above the glyphs,
    /// so the first line sits this much below a plain SwiftUI `Text`.
    /// Built once per change of its settings, not on every read (a body
    /// reads it a dozen times, and each build makes a scaled UIFont).
    private var theme: PaperTheme {
        themeCache.theme(ThemeCache.Key(preset: themePreset, background: themeBackground, text: themeText,
                                        font: noteFont, size: noteFontSize, dynamicType: dynamicTypeSize))
    }

    private var firstLineDrop: CGFloat {
        let font = theme.font
        return max(0, 1.53 * font.pointSize - font.lineHeight)
    }

    private func paper(insets: EdgeInsets) -> some View {
        ZStack {
            NoteTextEditor(text: Binding(get: { text }, set: { value in
                text = value
                if controlsVisible { withAnimation(motion) { controlsVisible = false } }
            }), pageID: pageID, editable: editable && !working && !menuOpen && !syncOpen && !actionsOpen && !turning,
                           keepKeyboard: turning, filedPage: filedPage, pullChanged: { value, armed in
                               guard !turning else { return }
                               pulls.up(value, level: armed)
                           },
                           seal: filePage,
                           // With the keyboard up the last line sits 44 pt above it;
                           // otherwise it clears the record button.
                           chrome: UIEdgeInsets(top: insets.top + headerDrop, left: 0, bottom: keyboardUp ? 44 : 88 + insets.bottom, right: 0),
                           tapped: { if !controlsVisible { withAnimation(motion) { controlsVisible = true } } },
                           // A saved note being written: the menu button and
                           // date step aside, as they do while typing.
                           focused: { if viewing && controlsVisible { withAnimation(motion) { controlsVisible = false } } },
                           scrolled: { scrollTop = $0 },
                           canPullDown: hasPrevious && !turning,
                           holdUp: pullStyle.holdsUp, holdDown: pullStyle.holdsDown,
                           pullDownChanged: { value, armed in
                               guard !browsing else { return }
                               pulls.down(value, ready: armed)
                           },
                           previous: { step(forward: false) },
                           canPullFar: hasNext && !turning,
                           next: { step(forward: true) },
                           font: theme.font, textColor: theme.text)
                // Full screen without the keyboard (text scrolls under the
                // status bar); with it, the editor ends at the keyboard.
                .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
                .padding(.bottom, keyboardUp ? insets.bottom : 0)
                // Cover rather than fade the UITextView itself, so it keeps
                // first responder and the keyboard through the transition.
                .overlay {
                    theme.background.opacity(1 - oldOpacity).allowsHitTesting(false)
                }
                .accessibilityAction(named: "Start new note", filePage)
                .accessibilityAction(named: "Open previous note") { if hasPrevious { step(forward: false) } }
                .accessibilityAction(named: "Open next note") { if hasNext { step(forward: true) } }
                .accessibilityAction(named: viewing ? "Note actions" : "Open sync") {
                    if viewing { setActions(true) } else { setSync(true) }
                }

            // Text scrolled under the status bar fades out before the time
            // and battery, like the soft scroll edge of iOS apps.
            statusBarEdge(height: insets.top)

            // One placeholder for both the filing transition and the blank
            // page, so the hand-off to the new editor never crossfades.
            // The text is read in `TextReader`, so typing re-renders only it.
            TextReader(text: $text) { text in
                if (text.isEmpty || filing) && !viewing {
                    VStack {
                        HStack { Text("Start typing…").font(Font(theme.font)).foregroundStyle(Color(uiColor: theme.text).opacity(0.4)); Spacer() }
                        Spacer()
                    }.padding(.leading, 20).padding(.top, 56 + firstLineDrop).padding(insets)
                    .opacity(freshOpacity)
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            // React Native capture feedback: the text stays put while a
            // background gradient rises over its last lines with the hint.
            let paper = theme.background
            ZStack(alignment: .bottom) {
                LinearGradient(stops: [.init(color: paper.opacity(0), location: 0),
                                       .init(color: paper.opacity(0.88), location: 0.37),
                                       .init(color: paper, location: 0.65)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 164)
                    .modifier(PullFade(pulls: pulls, up: true) { pullStyle.gradient ? PullState.reveal($0) * stripOpacity : 0 })
                VStack(spacing: 7) {
                    Text("↑").font(.system(size: 26, weight: .light))
                    Text(pullTitle)
                        .font(.system(size: 12))
                        .padding(.horizontal, 16)
                        .multilineTextAlignment(.center)
                    // Browsing: say what pulling farther does.
                    if hasNext && pullLevel == 1 && !turning {
                        Text("Keep pulling for a new note")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(pullLevel > 0 || filing || steppingForward ? .primary : .secondary)
                .frame(maxWidth: .infinity, minHeight: 68)
                .padding(.bottom, 20 + (keyboardUp ? 0 : insets.bottom))
                .modifier(PullFade(pulls: pulls, up: true) { pullStyle.hints ? PullState.reveal($0) * hintOpacity : 0 })
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, keyboardUp ? insets.bottom : 0)
            .allowsHitTesting(false).accessibilityHidden(true)

            // Pulling down from the top: the hint shows in the gap above the
            // text (React Native's browsing), or over a gradient when the text
            // stays put (Still).
            if pullStyle == .header {
                // The bottom strip mirrored: the first lines fade the same way
                // the last ones do when pulling up.
                LinearGradient(stops: [.init(color: paper, location: 0),
                                       .init(color: paper, location: 0.35),
                                       .init(color: paper.opacity(0.88), location: 0.63),
                                       .init(color: paper.opacity(0), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: insets.top + 130)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .modifier(PullFade(pulls: pulls, up: false) { headerReveal($0) })
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            if pullStyle == .still {
                LinearGradient(stops: [.init(color: paper, location: 0),
                                       .init(color: paper, location: 0.55),
                                       .init(color: paper.opacity(0.88), location: 0.7),
                                       .init(color: paper.opacity(0), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: insets.top + 48 + headerDrop + 120)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .modifier(PullFade(pulls: pulls, up: false) { PullState.reveal($0) * topHintOpacity })
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            VStack(spacing: 7) {
                Text(topHintTitle)
                    .font(.system(size: 12))
                    .padding(.horizontal, 16)
                    .multilineTextAlignment(.center)
                Text("↓").font(.system(size: 26, weight: .light))
            }
            .foregroundStyle(readyDown || browsing ? .primary : .secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, insets.top + 48 + headerDrop)
            .modifier(PullFade(pulls: pulls, up: false) {
                pullStyle.hints && pullStyle != .header ? PullState.reveal($0) * topHintOpacity : 0
            })
            .allowsHitTesting(false).accessibilityHidden(true)

            if pullGauge || pullStyle == .minimal {
                // Experiment: how far to pull, at the right edge.
                LivePullGauge(pulls: pulls, up: true, thresholds: hasNext ? [100, 150] : [100])
                    .padding(.trailing, insets.trailing + 6)
                    .padding(.bottom, (keyboardUp ? 0 : insets.bottom) + 16)
                    .padding(.bottom, keyboardUp ? insets.bottom : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .modifier(PullFade(pulls: pulls, up: true) { min(1, $0 / 24) * hintOpacity })
                LivePullGauge(pulls: pulls, up: false, thresholds: [100])
                    .padding(.trailing, insets.trailing + 6)
                    .padding(.top, insets.top + 60 + headerDrop)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .modifier(PullFade(pulls: pulls, up: false) { hasPrevious ? min(1, $0 / 24) * topHintOpacity : 0 })
            }
        }
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                // Header pull style: the hint takes the header's place.
                if viewing {
                    header(insets: insets)
                        .modifier(PullFade(pulls: pulls, up: false) { oldOpacity * (pullStyle == .header ? 1 - headerReveal($0) : 1) })
                }
                if pullStyle == .header { headerHint(insets: insets) }
            }
        }
        .overlay(alignment: .topLeading) {
            // Icons keep their state through pulling and filing.
            // Away from the top it scrolls up and fades with the first line,
            // like the date (Menu button only at top).
            // Open question (owner, 2026-11-27): maybe let a further tap bring
            // the button back even on a scrolled note. Undecided; today only
            // scrolling back to the top (or the swipe) gets to the menu.
            let follows = menuButtonAtTop && !voiceOver
            if controlsVisible || voiceOver {
                iconButton("Open menu", "line.3.horizontal", size: 38) { setMenu(true) }
                    .padding(.leading, insets.leading + 20).padding(.top, insets.top + 8)
                    .offset(y: follows ? -scrollTop : 0)
                    .opacity(follows ? max(0, 1 - scrollTop / 28) : 1)
                    .allowsHitTesting(!follows || scrollTop < 14)
                    .disabled(working || !editable || turning)
            }
        }
        .overlay(alignment: .bottomTrailing) {
          TextReader(text: $text) { text in
            let onPage = recordOnPage(text)
            // The blank page offers Record; it fades in with the placeholder.
            if onPage || (turning && !viewing && (controlsVisible || voiceOver)) {
                // Show the controls in the same update as Stop, so a writer who
                // typed while recording does not see the button blink out.
                RecordingControl(microphone: microphone, playback: viewing ? nil : playback) {
                    controlsVisible = true
                    playback.stop() // Release playback before the recorder takes the session.
                    mic()
                }
                    .padding(.leading, insets.leading + 20)
                    .padding(.trailing, insets.trailing + 32).padding(.bottom, insets.bottom + 36)
                    .disabled(working || !editable || turning)
                    .opacity(recordFades ? freshOpacity : 1)
            }
          }
        }
    }

    /// Record shows on the page being written (and a recording keeps Stop).
    private func recordOnPage(_ text: String) -> Bool {
        microphone.recording || (!viewing && (controlsVisible || voiceOver)
            && (attached || recordedPage == pageID || text.allSatisfy(\.isWhitespace)))
    }

    /// Room under the date line for the player while viewing an audio note.
    private var headerDrop: CGFloat { viewing && (audio != nil || audioUnavailable != nil) ? 64 : 0 }

    private var dateTitle: String? {
        guard let date else { return nil }
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today, \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday, \(time)" }
        let day = calendar.isDate(date, equalTo: .now, toGranularity: .year)
            ? date.formatted(.dateTime.day().month(.abbreviated))
            : date.formatted(.dateTime.day().month(.abbreviated).year())
        return "\(day), \(time)"
    }

    /// The date sits on the menu button's line; the player below it. Text
    /// scrolling up passes under this paper-colored band.
    private func header(insets: EdgeInsets) -> some View {
        VStack(spacing: 4) {
            // Quieter than the other secondary text. It scrolls up with the
            // first line and fades over its first 28 pt, like an iOS title,
            // and hides with the menu button while writing.
            Text(dateTitle ?? "")
                .font(dateSize.font).foregroundStyle(Color(uiColor: theme.text).opacity(0.42))
                .offset(y: -scrollTop)
                .opacity(max(0, 1 - scrollTop / 28))
                .opacity(controlsVisible || voiceOver ? 1 : 0)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 72) // Clear of the menu button.
                .accessibilityHidden(dateTitle == nil)
            if audio != nil {
                AudioPlayerRow(playback: playback)
                    .padding(.horizontal, 20)
            } else if let audioUnavailable {
                Text(audioUnavailable)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .padding(.horizontal, 20)
            }
        }
        .padding(.top, insets.top + 8)
        .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
        .padding(.bottom, 8)
        .background {
            if headerDrop > 0 {
                theme.background
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
            }
        }
    }

    private func statusBarEdge(height: CGFloat) -> some View {
        let paper = theme.background
        let total = height + 20
        return LinearGradient(stops: [.init(color: paper, location: 0),
                                      .init(color: paper, location: max(0, height - 10) / total),
                                      .init(color: paper.opacity(0), location: 1)],
                              startPoint: .top, endPoint: .bottom)
            .frame(height: total)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// Pulling down: what releasing does, or that there is nothing before.
    private var topHintTitle: String {
        guard hasPrevious || browsing else { return viewing ? "This is the first note" : "No earlier notes" }
        return readyDown || browsing ? "Release to open previous note" : "Pull down to open previous note"
    }

    /// How far the header hint has replaced the date (Header pull style).
    private func headerReveal(_ down: CGFloat) -> CGFloat {
        PullState.reveal(down) * topHintOpacity
    }

    /// Pulling down in the Header style: the hint sits where the date is,
    /// on a blank page too.
    private func headerHint(insets: EdgeInsets) -> some View {
        // The bottom hint mirrored: same type, arrow and colors, starting at
        // the header's row and reaching a little below it.
        let ready = readyDown || browsing
        return VStack(spacing: 7) {
            Text(topHintTitle)
                .font(.system(size: 12))
                .padding(.horizontal, 16)
                .multilineTextAlignment(.center)
            Text("↓").font(.system(size: 26, weight: .light))
        }
        .foregroundStyle(ready ? .primary : .secondary)
        .frame(maxWidth: .infinity, minHeight: 68)
        .padding(.top, insets.top + 8)
        .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
        .modifier(PullFade(pulls: pulls, up: false) { headerReveal($0) })
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func filePage() {
        guard editable, !working, !turning, !menuOpen, !syncOpen, !actionsOpen, !sheetDrag.active else { return }
        filedPage = pageID
        recordFades = !recordOnPage(text)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { filing = true; freshOpacity = 0 }
        // React Native's "pause" transition (capture-motion.ts): the page
        // stays put, the release hint fades, the old text dissolves, then the
        // fresh placeholder appears. The editor is replaced (and focused) as
        // soon as the old text is fully covered and the save succeeds.
        let timing = filingTransition
        let released = ContinuousClock.now
        if reduceMotion {
            oldOpacity = 0; hintOpacity = 0; stripOpacity = 0; freshOpacity = 1
        } else {
            withAnimation(.linear(duration: timing.hint.duration).delay(timing.hint.delay)) { hintOpacity = 0 }
            withAnimation(.linear(duration: timing.oldText.duration).delay(timing.oldText.delay)) { oldOpacity = 0 }
            withAnimation(.linear(duration: timing.strip.duration).delay(timing.strip.delay)) { stripOpacity = 0 }
        }
        Task { @MainActor in
            if !reduceMotion { try? await Task.sleep(for: .seconds(timing.handoff)) }
            let saved = await newPage()
            if saved {
                // A still update: the new page is blank under the cover, and
                // the placeholder keeps its in-flight fade.
                withTransaction(still) {
                    filing = false
                    oldOpacity = 1; hintOpacity = 1; stripOpacity = 1
                    pulls.up(0, level: 0)
                }
                // The caret appears in this update. The placeholder starts at
                // its scheduled time, or in this same frame if the save ran late.
                let elapsed = (ContinuousClock.now - released) / .seconds(1)
                let wait = max(0, timing.placeholderStart - elapsed)
                withAnimation(reduceMotion ? nil : .linear(duration: timing.placeholderDuration).delay(wait)) { freshOpacity = 1 }
            } else {
                // Keep the intact draft; bring it back where it was.
                filedPage = nil
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                    oldOpacity = 1; freshOpacity = 1; hintOpacity = 1; stripOpacity = 1
                    filing = false; pulls.up(0, level: 0)
                }
            }
        }
    }

    private var pullTitle: String {
        if filing || pullLevel == 2 || (!hasNext && pullLevel == 1) { return "Release to start a new note" }
        if !hasNext { return "Pull to start a new note" }
        return pullLevel == 1 || steppingForward ? "Release to open next note" : "Pull up to open next note"
    }

    /// Browsing the list: the page dissolves (as in filing), the previous or
    /// next note replaces it under the cover, then fades in. The keyboard
    /// stays as it was.
    private func step(forward: Bool) {
        let open = forward ? (hasNext ? nextPage : nil) : (hasPrevious ? previousPage : nil)
        guard editable, !working, !turning, !menuOpen, !syncOpen, !actionsOpen, !sheetDrag.active, let open else {
            pulls.reset()
            return
        }
        recordFades = true
        // Opened notes are read first; tap to write.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { browsing = true; steppingForward = forward }
        let cover = 0.16
        withAnimation(reduceMotion ? nil : .linear(duration: 0.1)) {
            if forward { hintOpacity = 0; stripOpacity = 0 } else { topHintOpacity = 0 }
        }
        withAnimation(reduceMotion ? nil : .linear(duration: cover)) { oldOpacity = 0; freshOpacity = 0 }
        Task { @MainActor in
            if !reduceMotion { try? await Task.sleep(for: .seconds(cover)) }
            _ = await open()
            withTransaction(still) {
                browsing = false; steppingForward = false
                pulls.reset(); topHintOpacity = 1
                hintOpacity = 1; stripOpacity = 1
            }
            // Opened or not, whatever page is current fades back in.
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { oldOpacity = 1; freshOpacity = 1 }
        }
    }

    private func iconButton(_ label: String, _ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size < 40 ? 17 : 25))
                .frame(width: size, height: size)
                .background(Color(uiColor: .secondarySystemBackground), in: Circle())
                .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                .frame(width: max(44, size), height: max(44, size))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }

    private func pushFolder(_ route: FolderRoute) {
        withAnimation(motion) { folderPath.append(route) }
    }

    private func popFolder() {
        guard !folderPath.isEmpty else { return }
        folderPath.removeLast()
    }

    private func folderBrowser(insets: EdgeInsets, width: CGFloat) -> some View {
        ZStack {
            menu(insets: insets)
                .accessibilityHidden(!folderPath.isEmpty)
                .allowsHitTesting(folderPath.isEmpty)
            ForEach(folderPath, id: \.self) { route in
                if let folder = shownFolders.find(route.path) {
                    let top = route == folderPath.last
                    FolderPage(folder: folder, filter: $filter, expanded: $expandedFolders,
                               push: pushFolder, open: openFromFolder, back: {
                                   withAnimation(motion) { popFolder() }
                               })
                        .padding(insets)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(theme.background)
                        .offset(x: top ? folderBackDrag : 0)
                        .transition(.offset(x: width))
                        .zIndex(Double(folderPath.firstIndex(of: route) ?? 0) + 1)
                        .allowsHitTesting(top && editable)
                        .accessibilityHidden(!top)
                }
            }
        }
    }

    /// The header and the bottom rows (Sync and Settings) stay put; the list
    /// between them scrolls edge to edge, so its indicator sits at the
    /// screen's right edge rather than inside the menu's margin.
    private func menu(insets: EdgeInsets) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("Menu").font(.title2.weight(.semibold))
                Spacer()
                FilterMenu(filter: $filter)
                iconButton("Return to note", "xmark", size: 38) { setMenu(false) }
            }
            .padding(.bottom, 22)
            .padding(.horizontal, 24)
            .padding(.top, insets.top + 8)
            // The header, rows and tabs stay put; only the list scrolls.
            VStack(alignment: .leading, spacing: 0) {
                rows
                Picker("Notes", selection: $menuTab) {
                    ForEach(MenuTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                // Sliding between the tabs must not close the menu.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global).insetBy(dx: -4, dy: -8) } action: { tabsFrame = $0 }
                .padding(.vertical, 8)
            }
            .padding(.horizontal, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch menuTab {
                    case .stream: StreamList(notes: menuNotes, filter: filter, open: openFromMenu)
                    case .folders:
                        FolderTree(root: shownFolders.root, archive: shownFolders.archive,
                                   filter: filter, expanded: $expandedFolders,
                                   push: pushFolder, open: openFromFolder)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }
            // Sync and Settings stay pinned to the bottom of the menu.
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                SyncReader(source: syncSource) { syncInfo in
                    let paired = isPaired(syncInfo)
                    if paired {
                        Button { Task { await performSync() } } label: {
                            menuLabel("Sync now", icon: "arrow.triangle.2.circlepath")
                        }
                    }
                    Button {
                        scanOnOpen = !paired
                        settings = true
                    } label: {
                        if paired { menuLabel("Sync settings", icon: "slider.horizontal.3") }
                        else { menuLabel("Sync", icon: "arrow.triangle.2.circlepath") }
                    }
                    if let syncInfo, syncInfo.hasStatus {
                        SyncStatusLines(info: syncInfo)
                    } else if syncInfo == nil, let detail = status ?? desktop {
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                    Divider().padding(.top, paired || syncInfo?.hasStatus == true || status != nil || desktop != nil ? 12 : 0)
                }
                Button { preferences = true } label: { menuLabel("Settings", icon: "gearshape") }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, max(insets.bottom, 12))
        }
        .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
        .buttonStyle(.plain).disabled(working || !editable)
    }

    /// Placeholders for now: each action only gives a light tap. The actions
    /// share the strip's height on its own background, split by dividers,
    /// Publish on top and Delete at the bottom.
    private func quickActions(insets: EdgeInsets, width: CGFloat) -> some View {
        let actions: [(String, String, Bool)] = [
            ("Publish", "globe", false), ("Share", "square.and.arrow.up", false),
            ("Move", "folder", false), ("Archive", "archivebox", false),
            ("Delete", "trash", true),
        ]
        return VStack(spacing: 0) {
            ForEach(actions, id: \.0) { title, symbol, destructive in
                if title != actions[0].0 { Divider() }
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: symbol).font(.system(size: 22))
                        Text(title).font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(destructive ? Color(uiColor: .systemRed) : .primary)
                    // Full height: every action sits the same distance below
                    // its divider, so Publish lines up with the top of the
                    // menu button (8 pt padding + 3 pt inside its 44 pt frame).
                    .padding(.top, actionsFullHeight ? insets.top + 11 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: actionsFullHeight ? .top : .center)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityHint("Not available yet")
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .padding(.top, actionsFullHeight ? 0 : insets.top)
        .padding(.bottom, actionsFullHeight ? 0 : insets.bottom)
        .padding(.trailing, insets.trailing)
    }

    /// Swipe left from the paper. For now it holds sync; the menu keeps its
    /// own Sync rows too.
    private var syncPanel: some View {
        SyncReader(source: syncSource) { syncInfo in
            syncPanel(syncInfo)
        }
    }

    private func syncPanel(_ syncInfo: SyncInfo?) -> some View {
        let paired = isPaired(syncInfo)
        let desktopName = desktopName(for: syncInfo)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Sync").font(.title2.weight(.semibold))
                Spacer()
                iconButton("Return to note", "xmark", size: 38) { setSync(false) }
            }.padding(.bottom, 22)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label(paired ? desktopName ?? "Paired desktop" : "Not paired",
                          systemImage: paired ? "desktopcomputer" : "desktopcomputer.trianglebadge.exclamationmark")
                        .font(.headline)
                    // How the last sync reached it: "direct" or "via relay".
                    if paired, let route = syncInfo?.route {
                        Text(route).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let syncInfo, syncInfo.pairing != nil || (!syncInfo.paired && syncInfo.problem != nil)
                    || (syncInfo.paired && (syncInfo.state != nil || syncInfo.lastSynced != nil || syncInfo.steps != nil)) {
                    SyncStatusLines(info: syncInfo, font: .subheadline, detailed: true)
                } else {
                    Text(status ?? (paired ? "Notes sync with this desktop." : "Pair with Type on your Mac to send notes."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let pending {
                    Text(pending == 0 ? "Nothing queued" : "\(pending) queued")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Divider().padding(.top, 16)
            if paired {
                Button { Task { await performSync() } } label: {
                    menuLabel("Sync now", icon: "arrow.triangle.2.circlepath")
                }
            }
            Button {
                scanOnOpen = !paired
                settings = true
            } label: {
                if paired { menuLabel("Sync settings", icon: "slider.horizontal.3") }
                else { menuLabel("Pair desktop", icon: "qrcode.viewfinder") }
            }
            Spacer()
        }
        .padding(.horizontal, 24).padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .buttonStyle(.plain).disabled(working || !editable)
    }

    /// The menu closes as the note opens beneath it, unfocused.
    private func openFromMenu(_ note: NoteListItem) {
        setMenu(false)
        guard !note.current else { return }
        Task { _ = await openNote(note.id) }
    }

    private var shownFolders: FolderLibrary { menuFolders ?? SampleLibrary.library }

    private func relist() {
        menuNotes = notes()
        menuFolders = folders?()
        if let missing = folderPath.firstIndex(where: { shownFolders.find($0.path) == nil }) {
            folderPath.removeSubrange(missing...)
        }
    }

    private func openFromFolder(_ note: NoteListItem) {
        guard folders != nil else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            return
        }
        if note.current { setMenu(false); return }
        Task {
            if await openNote(note.id) { setMenu(false) }
        }
    }

    private func menuLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .imageScale(.small) // Icons a step under the title, not level with it.
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
    }

    /// Paired with a desktop, as the owner reports it when it does.
    private func isPaired(_ info: SyncInfo?) -> Bool { info?.paired ?? configured }
    private func desktopName(for info: SyncInfo?) -> String? { syncSource == nil ? desktop : info?.desktop }

    private func performSync() async {
        guard !working else { return }
        // With the owner's status the menu stays usable: Sync now only joins
        // or starts the same sync auto-sync runs, and its state shows below.
        guard syncSource == nil else {
            do { try await sync() } catch { failure = error.localizedDescription }
            return
        }
        working = true
        status = "Syncing…"
        defer { working = false }
        do { try await sync(); status = "Synced" }
        catch { status = nil; failure = error.localizedDescription }
    }
}

private struct PlaybackSource: Equatable {
    var page: UUID
    var audio: URL?
    var takes: Int
}

/// Experiment: how quick actions appear on a saved note, combined with
/// "Note shifts left" (`shiftKey`).
///
/// Owner's ranking so far (2026-11-26):
/// 1. Overlay flat + shift — the default.
/// 2. Overlay without shift.
/// 3. Overlay flat without shift — so-so, kept as a fallback.
/// Narrow (with or without shift) is out of the running.
enum NoteActionsStyle: String, CaseIterable, Identifiable {
    /// The note narrows from the right; its left edge stays put.
    case narrow
    /// The actions slide in over the note's right edge, with a shadow.
    case overlay
    /// The same, on the tinted background of Narrow and without a shadow.
    case overlayFlat
    static let storageKey = "noteActionsStyle"
    static let shiftKey = "noteActionsShift"
    static let fullHeightKey = "noteActionsFullHeight"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .narrow: "Narrow"
        case .overlay: "Overlay"
        case .overlayFlat: "Overlay flat"
        }
    }
}

/// Experiment: the quick actions strip's width (share of the screen, capped).
enum NoteActionsWidth: String, CaseIterable, Identifiable {
    /// 30%, at most 136 pt (~117 pt on a 390 pt iPhone).
    case standard
    /// 36%, at most 164 pt (~140 pt).
    case wider
    /// 44%, at most 200 pt (~172 pt).
    case widest
    static let storageKey = "noteActionsWidth"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "Standard"
        case .wider: "Wider"
        case .widest: "Widest"
        }
    }
    var fraction: CGFloat {
        switch self {
        case .standard: 0.30
        case .wider: 0.36
        case .widest: 0.44
        }
    }
    var limit: CGFloat {
        switch self {
        case .standard: 136
        case .wider: 164
        case .widest: 200
        }
    }
}

enum SheetSide { case menu, sync, actions }

/// Where the sheet stands while a swipe or a settle owns it: the finger's
/// position, then eased frame by frame to the open panel's. At rest the
/// workspace's panel state places it instead.
///
/// The position and its side live here together, not as a distance from the
/// workspace's base: `Slide` sees this object's changes in the same pass,
/// but a new base only once the workspace re-renders, sometimes a frame
/// later. A distance applied to the old base put the sheet on the far side
/// for that frame, and the panel animation then ran from there.
///
/// Observed only by `Slide` (and `settling`, which changes twice per settle,
/// by the gesture).
@Observable @MainActor final class SheetDrag: NSObject {
    /// Whether `raw` and `showing` place the sheet (a swipe or a settle).
    private(set) var active = false
    /// The sheet's position before its side's clamp (`SheetGeometry.visual`).
    private(set) var raw: CGFloat = 0
    private(set) var showing: SheetSide = .menu
    private(set) var settling = false
    @ObservationIgnored private(set) var width: CGFloat = 0
    @ObservationIgnored private(set) var strip: CGFloat = 0
    @ObservationIgnored private var origin: CGFloat = 0
    @ObservationIgnored private var from: CGFloat = 0
    @ObservationIgnored private var target: CGFloat = 0
    @ObservationIgnored private var began: CFTimeInterval = 0
    @ObservationIgnored private var link: CADisplayLink?
    /// React Native's 220 ms `withTiming`.
    static let duration: CFTimeInterval = 0.22

    /// Layout, for changes made outside the canvas (buttons, swipe release).
    func measure(width: CGFloat, strip: CGFloat) {
        self.width = width
        self.strip = strip
    }

    /// The position for a panel state: this one's while active.
    func position(base: CGFloat) -> CGFloat { active ? raw : base }

    /// A swipe takes the sheet from where it stands, settling or not. At
    /// rest it starts from the panel state's `base`.
    func grab(base: CGFloat, showing: SheetSide) {
        stop()
        if !active {
            raw = base
            if self.showing != showing { self.showing = showing }
            active = true
        }
        origin = raw
    }

    func follow(_ distance: CGFloat) { raw = origin + distance }

    /// Eases the sheet from `start` to the new panel state's `base`.
    func settle(from start: CGFloat, to base: CGFloat, showing: SheetSide, animated: Bool) {
        stop()
        if self.showing != showing { self.showing = showing }
        target = base
        guard animated, abs(start - base) > 0.5 else {
            raw = base
            active = false
            return
        }
        raw = start
        from = start
        if !active { active = true }
        began = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        settling = true
    }

    private func stop() {
        link?.invalidate()
        link = nil
        if settling { settling = false }
    }

    @objc private func step(_ link: CADisplayLink) {
        let t = min(1, (link.targetTimestamp - began) / Self.duration)
        // Quadratic ease-in-out, Reanimated's default `withTiming` curve.
        let eased = t < 0.5 ? 2 * t * t : 1 - (2 - 2 * t) * (2 - 2 * t) / 2
        raw = target + (from - target) * (1 - eased)
        if t >= 1 {
            raw = target
            stop()
            active = false
        }
    }
}

/// Where the paper sits for a swipe distance: over the menu (right), over
/// sync (left), or narrowed as far as a saved note's quick actions, with
/// some resistance beyond them.
struct SheetGeometry {
    let drag: SheetDrag
    let width: CGFloat
    let strip: CGFloat
    let base: CGFloat
    let showing: SheetSide

    @MainActor var offset: CGFloat {
        drag.active ? Self.visual(raw: drag.raw, showing: drag.showing, width: width, strip: strip)
            : Self.visual(raw: base, showing: showing, width: width, strip: strip)
    }

    static func visual(raw: CGFloat, showing: SheetSide, width: CGFloat, strip: CGFloat) -> CGFloat {
        switch showing {
        case .menu: min(width, max(0, raw))
        case .sync: min(0, max(-width, raw))
        case .actions: min(0, raw < -strip ? -strip + (raw + strip) * 0.25 : raw)
        }
    }

    /// The inverse of `visual` inside its range (undoes the strip's resistance).
    static func raw(visual: CGFloat, showing: SheetSide, strip: CGFloat) -> CGFloat {
        showing == .actions && visual < -strip ? -strip + (visual + strip) / 0.25 : visual
    }
}

/// One layer's response to the swipe. Its body is the only place that reads
/// the distance, so SwiftUI re-renders these modifiers and not their content.
struct Slide: ViewModifier {
    enum Layer {
        case menu(open: Bool), sync, dim
        /// `narrows`: the note's right edge follows the strip; `pinned`: the
        /// actions slide over a note that stays put.
        case paper(narrows: Bool, pinned: Bool)
        case actions(flat: Bool)
    }
    let sheet: SheetGeometry
    let layer: Layer

    func body(content: Content) -> some View {
        let offset = sheet.offset
        let width = sheet.width
        switch layer {
        case .menu(let open):
            content
                .offset(x: (offset - width) * 0.25)
                .allowsHitTesting(open && !sheet.drag.active)
        case .sync:
            content.offset(x: (offset + width) * 0.25)
        case .dim:
            // The covered panel brightens as the page slides away.
            content.opacity(0.08 * (1 - abs(offset) / width))
        case .paper(let narrows, let pinned):
            content
                .overlay(alignment: .trailing) {
                    if narrows && offset < 0 {
                        Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: narrows ? width + offset : width)
                .offset(x: pinned ? 0 : offset)
        case .actions(let flat):
            content
                .shadow(color: .black.opacity(flat ? 0 : 0.1 * min(1, -offset / sheet.strip)), radius: 12)
                .offset(x: sheet.strip + offset)
        }
    }
}

/// How far the page is pulled past its last line (`up`) or first line, and
/// the levels reached. Setters skip equal values: `@Observable` notifies on
/// every assignment.
@Observable @MainActor final class PullState {
    private(set) var upDistance: CGFloat = 0
    /// 1: ready to release; 2: far enough for a new note while browsing.
    private(set) var level = 0
    private(set) var downDistance: CGFloat = 0
    private(set) var readyDown = false

    func up(_ distance: CGFloat, level: Int) {
        if upDistance != distance { upDistance = distance }
        if self.level != level { self.level = level }
    }

    func down(_ distance: CGFloat, ready: Bool) {
        if downDistance != distance { downDistance = distance }
        if readyDown != ready { readyDown = ready }
    }

    func reset() {
        up(0, level: 0)
        down(0, ready: false)
    }

    /// The hints fade in between 52 and 72 pt of pull.
    nonisolated static func reveal(_ distance: CGFloat) -> CGFloat { min(1, max(0, (distance - 52) / 20)) }
}

/// Opacity from the live pull distance; only this modifier re-renders per frame.
struct PullFade: ViewModifier {
    let pulls: PullState
    let up: Bool
    let opacity: (CGFloat) -> CGFloat

    func body(content: Content) -> some View {
        content.opacity(opacity(up ? pulls.upDistance : pulls.downDistance))
    }
}

/// The pull gauge, reading the live distance itself.
struct LivePullGauge: View {
    let pulls: PullState
    let up: Bool
    let thresholds: [CGFloat]

    var body: some View {
        if up {
            PullGauge(distance: pulls.upDistance, thresholds: thresholds, level: pulls.level)
        } else {
            PullGauge(distance: pulls.downDistance, thresholds: thresholds, level: pulls.readyDown ? 1 : 0, fromTop: true)
        }
    }
}

/// Reads the owner's sync state in its own body, so only what shows it
/// re-renders while a sync reports its steps.
struct SyncReader<Content: View>: View {
    let source: (() -> SyncInfo?)?
    @ViewBuilder let content: (SyncInfo?) -> Content
    var body: some View { content(source?()) }
}

/// Reads the note's text in its own body: typing re-renders what depends on
/// it (the placeholder, Record) instead of the whole workspace.
struct TextReader<Content: View>: View {
    @Binding var text: String
    @ViewBuilder let content: (String) -> Content
    var body: some View { content(text) }
}

@MainActor final class ThemeCache {
    struct Key: Equatable {
        var preset: ThemePreset
        var background: String
        var text: String
        var font: NoteFont
        var size: Double
        var dynamicType: DynamicTypeSize
    }
    private var key: Key?
    private var value: PaperTheme?

    func theme(_ next: Key) -> PaperTheme {
        if let value, key == next { return value }
        let built = PaperTheme(preset: next.preset, background: next.background, text: next.text,
                               font: next.font, size: next.size)
        key = next
        value = built
        return built
    }
}
