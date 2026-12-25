// The screen both apps are built on: the paper lies as a sheet over the menu,
// the Sync panel and a saved note's quick actions, and a sideways swipe
// uncovers them. This file holds the app's inputs, which panel is open, and
// the swipe between them. The page itself is `PaperPage`, the panels are
// `MenuPanel`, `SyncPanel` and `QuickActions`.

import SwiftUI

/// Both apps mount this same paper and menu. The owner supplies its storage
/// operations and any additional menu rows (the library in the full app).
public struct PaperWorkspace<MenuRows: View>: View {
    // MARK: What the app supplies

    @Binding var text: String
    @Binding var menuOpen: Bool
    /// A pairing link opened from outside: shows the pairing page.
    @Binding var invitation: URL?
    let page: PageContent
    let neighbors: PageNeighbors
    let library: MenuLibrary
    let editable: Bool
    let microphone: CaptureMicrophone
    let pending: Int?
    let connection: DesktopConnection
    let mic: () -> Void
    let sync: () async throws -> Void
    let pair: (String) async throws -> Void
    /// Switches between P2P (false) and Relay (true); nil without a relay.
    let selectRelay: ((Bool) async throws -> Void)?
    /// The owner's sync state; nil keeps the paper's own Sync now status.
    /// Read only inside `SyncReader`s: a running sync updates its steps
    /// several times a second, which must not rebuild the whole workspace.
    let syncSource: (() -> SyncInfo?)?
    let rows: MenuRows

    // MARK: Panels

    /// The panel under the paper; it stays in place while the paper closes over it.
    @State private var side = SheetSide.menu
    @State private var syncOpen = false
    @State private var actionsOpen = false
    /// The swipe's distance. Only the `Slide` modifiers read it, so a frame
    /// of the swipe moves the layers without rebuilding the editor and menu.
    @State private var sheetDrag = SheetDrag()
    @State private var swipeGate = SwipeGate()
    @State private var folderPath: [FolderRoute] = []
    @State private var folderBackDrag: CGFloat = 0
    /// The swipe under way goes back a folder instead of closing the menu.
    @State private var draggingFolder = false
    @State private var tabsFrame = CGRect.zero
    @State private var turn = PageTurn()

    // MARK: Pushed pages and sync

    @State private var preferences = false
    @State private var settings = false
    @State private var scanOnOpen = false
    /// Stand-ins for `syncSource` in an app without one.
    @State private var configured = false
    @State private var desktop: String?
    @State private var status: String?
    @State private var working = false
    @State private var failure: String?

    @NoteTheme private var theme
    @AppStorage(NoteActionsStyle.storageKey) private var actionsStyle = NoteActionsStyle.overlayFlat
    /// Experiment: the note's left edge moves with quick actions.
    @AppStorage(NoteActionsStyle.shiftKey) private var actionsShift = true
    @AppStorage(NoteActionsWidth.storageKey) private var actionsWidth = NoteActionsWidth.standard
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
        page = PageContent(id: pageID, viewing: viewing, date: date, attached: attached,
                           audio: audio, audioUnavailable: audioUnavailable)
        neighbors = PageNeighbors(new: newPage, previous: previousPage, hasPrevious: previousPage != nil && hasPrevious,
                                  next: nextPage, hasNext: nextPage != nil && hasNext)
        library = MenuLibrary(notes: notes, folders: folders, revision: libraryRevision, open: openNote)
        self.editable = editable; self.microphone = microphone; self.pending = pending
        self.connection = connection; self.mic = mic
        self.sync = sync; self.pair = pair
        self.selectRelay = selectRelay
        self.syncSource = syncInfo
        rows = menuRows()
    }

    private var motion: Animation? { .panel(reduceMotion: reduceMotion) }
    /// Nothing is saving, opening or syncing that a tap or a swipe could disturb.
    private var ready: Bool { editable && !working }
    private var panelOpen: Bool { menuOpen || syncOpen || actionsOpen }

    /// Settings slides in from the right over the menu, like React Native's
    /// native stack, and swipes back to it.
    public var body: some View {
        NavigationStack {
            workspace
                .navigationTitle("Menu")
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(isPresented: $preferences) { SettingsView() }
                .navigationDestination(isPresented: $settings) { syncSetup }
        }
    }

    private var workspace: some View {
        GeometryReader { safe in
            GeometryReader { canvas in
                layers(width: max(1, canvas.size.width), insets: safe.safeAreaInsets)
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
        .onAppear { configured = connection.configured; desktop = connection.desktopName }
        .onChange(of: microphone.recording) { _, active in
            if active {
                preferences = false
                settings = false
                syncOpen = false
                actionsOpen = false
            }
        }
        // The app and the handlers here also open and close panels, past
        // `setPanel`; the side under the paper and the keyboard follow.
        .onChange(of: menuOpen) { _, open in if open { side = .menu; dismissKeyboard() } }
        .onChange(of: syncOpen) { _, open in if open { side = .sync; dismissKeyboard() } }
        .onChange(of: actionsOpen) { _, open in if open { side = .actions; dismissKeyboard() } }
        .onChange(of: page.id) { if actionsOpen { actionsOpen = false } }
        .onChange(of: invitation != nil && ready && !turn.active, initial: true) { _, present in
            if present { menuOpen = true; scanOnOpen = false; settings = true }
        }
        .onChange(of: settings) { _, open in if !open { invitation = nil } }
        .alert("Sync", isPresented: Binding(get: { failure != nil && !settings }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
    }

    // MARK: Layers

    /// The panels, the dimming over them and the paper on top. The paper
    /// moves right over the menu or left over sync. On a saved note it goes
    /// left as far as the quick actions, with some resistance beyond them.
    private func layers(width: CGFloat, insets: EdgeInsets) -> some View {
        let strip = min(actionsWidth.limit, (width * actionsWidth.fraction).rounded())
        let showing = showingSide
        let sheet = SheetGeometry(drag: sheetDrag, width: width, strip: strip,
                                  base: sheetBase(width: width, strip: strip), showing: showing)
        let _ = sheetDrag.measure(width: width, strip: strip)
        return ZStack(alignment: .leading) {
            MenuPanel(rows: rows, library: library, sync: syncControls, isOpen: menuOpen, enabled: ready,
                      paper: theme.background, insets: insets, width: width,
                      folderPath: $folderPath, folderBackDrag: folderBackDrag, tabsFrame: $tabsFrame,
                      openSettings: { preferences = true }, close: { setPanel(.menu, open: false) })
                .frame(width: width)
                .opacity(showing == .menu ? 1 : 0)
                // A swipe in progress lets go of the row it started on.
                .modifier(Slide(sheet: sheet, layer: .menu(open: menuOpen)))
                .accessibilityElement(children: .contain)
                .accessibilityHidden(!menuOpen)
            SyncPanel(sync: syncControls, pending: pending, enabled: ready,
                      close: { setPanel(.sync, open: false) })
                .padding(insets)
                .frame(width: width)
                .modifier(Slide(sheet: sheet, layer: .sync))
                .opacity(showing == .sync ? 1 : 0)
                .allowsHitTesting(syncOpen)
                .accessibilityElement(children: .contain)
                .accessibilityHidden(!syncOpen)
            if actionsStyle == .narrow {
                QuickActions(insets: insets, width: strip)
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
            paper(insets: insets)
                // Quick actions can keep the note's left edge in place:
                // either the note narrows from the right (the text reflows)
                // or the actions slide over it. Menu and sync move the page.
                .modifier(Slide(sheet: sheet, layer: .paper(
                    narrows: showing == .actions && actionsStyle == .narrow && !actionsShift,
                    pinned: showing == .actions && !actionsShift)))
            if actionsStyle != .narrow && showing == .actions {
                let flat = actionsStyle == .overlayFlat
                QuickActionsOverlay(insets: insets, width: strip, screen: width, flat: flat, paper: theme.background)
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
                         enabled: ready && !turn.active,
                         excluded: menuOpen && folderPath.isEmpty ? [tabsFrame] : [],
                         moved: { dx, direction in swipeMoved(dx, direction: direction, width: width, strip: strip) },
                         released: { speed, ended in swipeReleased(speed: speed, ended: ended, width: width, strip: strip) }))
        .animation(motion, value: menuOpen)
        .animation(motion, value: syncOpen)
        .animation(motion, value: actionsOpen)
    }

    private func paper(insets: EdgeInsets) -> some View {
        PaperPage(text: $text, page: page, neighbors: neighbors, turn: $turn,
                  editable: ready, panelOpen: panelOpen,
                  mayTurn: { ready && !panelOpen && !sheetDrag.active },
                  microphone: microphone, mic: mic,
                  openMenu: { setPanel(.menu, open: true) },
                  openSide: { setPanel(page.viewing ? .actions : .sync, open: true) },
                  theme: theme, insets: insets)
            .allowsHitTesting(!panelOpen) // Not while filing: that would drop the keyboard.
            .accessibilityElement(children: .contain)
            .accessibilityHidden(panelOpen)
            .background(theme.background)
            .overlay {
                // Tapping the narrowed note puts it back.
                if actionsOpen {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { setPanel(.actions, open: false) }
                        .accessibilityHidden(true)
                }
            }
    }

    // MARK: Opening and closing panels

    private var showingSide: SheetSide { menuOpen ? .menu : syncOpen ? .sync : actionsOpen ? .actions : side }

    /// Where the paper rests for the open panel.
    private func sheetBase(width: CGFloat, strip: CGFloat) -> CGFloat {
        menuOpen ? width : syncOpen ? -width : actionsOpen ? -strip : 0
    }

    /// From a button or a tap; a swipe ends in `swipeReleased`.
    private func setPanel(_ panel: SheetSide, open: Bool) {
        if open { dismissKeyboard() }
        moveSheet {
            if open { side = panel }
            switch panel {
            case .menu: menuOpen = open
            case .sync: syncOpen = open
            case .actions: actionsOpen = open
            }
        }
    }

    /// Opens or closes a panel with the paper kept where it stands on
    /// screen, then settles it frame by frame (`SheetDrag.settle`) rather
    /// than with a SwiftUI animation, so a touch can catch it mid-way, as in
    /// React Native.
    private func moveSheet(_ change: () -> Void) {
        let width = sheetDrag.width, strip = sheetDrag.strip
        guard width > 1 else { withAnimation(motion) { change() }; return }
        let before = SheetGeometry(drag: sheetDrag, width: width, strip: strip,
                                   base: sheetBase(width: width, strip: strip), showing: showingSide).offset
        withAnimation(motion) { change() }
        let showing = showingSide
        sheetDrag.settle(from: SheetGeometry.raw(visual: before, showing: showing, strip: strip),
                         to: sheetBase(width: width, strip: strip), showing: showing, animated: !reduceMotion)
    }

    private func swipeMoved(_ dx: CGFloat, direction: CGFloat, width: CGFloat, strip: CGFloat) {
        if !swipeGate.swiping {
            swipeGate.swiping = true
            draggingFolder = menuOpen && !folderPath.isEmpty && direction > 0 && !sheetDrag.settling
            // From the paper at rest, the first direction picks the
            // panel; a caught sheet keeps the one it shows.
            if !panelOpen && !sheetDrag.active { side = direction > 0 ? .menu : page.viewing ? .actions : .sync }
            // Going back a folder leaves the sheet at rest: once grabbed, it
            // would keep the menu from taking taps until the next swipe.
            if !draggingFolder { sheetDrag.grab(base: sheetBase(width: width, strip: strip), showing: showingSide) }
            // As in React Native: the keyboard goes as the swipe starts.
            dismissKeyboard()
        }
        if draggingFolder { folderBackDrag = min(width, max(0, dx)) }
        else { sheetDrag.follow(dx) }
    }

    /// A flick (over 500 pt/s) goes its own way; otherwise the distance
    /// decides. A cancelled swipe (`ended` false) puts everything back.
    private func swipeReleased(speed: CGFloat, ended: Bool, width: CGFloat, strip: CGFloat) {
        swipeGate.swiping = false
        swipeGate.endedAt = CACurrentMediaTime()
        if draggingFolder {
            draggingFolder = false
            withAnimation(motion) {
                if ended && (speed > 500 || (speed >= -500 && folderBackDrag >= width * 0.3)) {
                    _ = folderPath.popLast()
                }
                folderBackDrag = 0
            }
            return
        }
        // From where the sheet stands, which includes where it was caught.
        let base = sheetBase(width: width, strip: strip)
        let dx = sheetDrag.position(base: base) - base
        moveSheet {
            guard ended else { return }
            let flick: CGFloat = speed > 500 ? 1 : speed < -500 ? -1 : 0
            if menuOpen { menuOpen = flick != 0 ? flick > 0 : dx >= -width * 0.3 }
            else if syncOpen { syncOpen = flick != 0 ? flick < 0 : dx <= width * 0.3 }
            else if actionsOpen { actionsOpen = flick != 0 ? flick < 0 : dx <= strip * 0.4 }
            else if side == .menu { menuOpen = flick != 0 ? flick > 0 : dx >= width * 0.3 }
            else if side == .actions { actionsOpen = flick != 0 ? flick < 0 : dx <= -strip * 0.5 }
            else { syncOpen = flick != 0 ? flick < 0 : dx <= -width * 0.3 }
        }
    }

    // MARK: Sync

    private var syncControls: SyncControls {
        SyncControls(source: syncSource, configured: configured, desktop: desktop, status: status,
                     syncNow: performSync, openSetup: { scan in
                         scanOnOpen = scan
                         settings = true
                     })
    }

    private var syncSetup: some View {
        SyncReader(source: syncSource) { info in
            SyncSetupView(connection: connection, paired: syncControls.isPaired(info), desktop: syncControls.desktopName(for: info),
                          invitation: $invitation, scanOnOpen: scanOnOpen, info: info, selectRelay: selectRelay,
                          progress: info?.pairing) { value in
                try await pair(value)
                configured = true
                desktop = connection.desktopName
                if syncSource == nil { status = "Desktop paired" }
            }
        }
    }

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
