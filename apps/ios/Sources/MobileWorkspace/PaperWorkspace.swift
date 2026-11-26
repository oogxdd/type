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
    /// A saved note opened by browsing rather than the page being written:
    /// no Record or placeholder, the date on top and the player under it.
    let viewing: Bool
    let date: Date?
    @State private var playback = AudioPlayback()
    let rows: MenuRows

    /// Which panel lies under the paper: the menu (swipe right) or sync (swipe left).
    /// On a saved note, swiping left reveals quick actions instead of sync.
    private enum Side { case menu, sync, actions }
    @State private var side = Side.menu
    @State private var syncOpen = false
    @State private var actionsOpen = false
    @State private var browsing = false
    @State private var steppingForward = false
    @State private var pullDown: CGFloat = 0
    @State private var readyDown = false
    @State private var topHintOpacity = 1.0

    @State private var recordedPage: UUID?
    // "Pause" fresh-note transition (React Native's second option).
    @State private var oldOpacity = 1.0
    /// The blank page's placeholder (and Record, when it was hidden) fade in
    /// on this; it may keep fading after the editor has been handed over.
    @State private var freshOpacity = 1.0
    @State private var recordFades = false
    @AppStorage(FilingTransition.storageKey) private var filingTransition = FilingTransition.quick
    @AppStorage(RecordButtonStyle.storageKey) private var recordButtonStyle = RecordButtonStyle.mic
    @AppStorage(SavedFeedback.storageKey) private var savedFeedback = SavedFeedback.label
    @AppStorage(MicIconSize.storageKey) private var micIconSize = MicIconSize.medium
    @AppStorage(StopTransition.storageKey) private var stopTransition = StopTransition.sequentialFast
    @AppStorage(PullGauge.storageKey) private var pullGauge = true
    @AppStorage(NoteActionsStyle.storageKey) private var actionsStyle = NoteActionsStyle.overlayFlat
    /// Experiment: the note's left edge moves with quick actions.
    @AppStorage(NoteActionsStyle.shiftKey) private var actionsShift = true
    @AppStorage(NoteActionsWidth.storageKey) private var actionsWidthChoice = NoteActionsWidth.standard
    /// Experiment: the actions share the whole screen height, safe areas included.
    @AppStorage("noteActionsFullHeight") private var actionsFullHeight = false
    @State private var hintOpacity = 1.0
    @State private var stripOpacity = 1.0
    @State private var controlsVisible = true
    @State private var keyboardUp = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var settings = false
    @State private var preferences = false
    @State private var scanOnOpen = false
    @State private var filing = false
    @State private var status: String?
    @State private var failure: String?
    @State private var working = false
    @State private var pull: CGFloat = 0
    /// 1: ready to release; 2: far enough for a new note while browsing.
    @State private var pullLevel = 0
    @State private var drag: CGFloat = 0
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
                viewing: Bool = false, date: Date? = nil,
                @ViewBuilder menuRows: () -> MenuRows) {
        _text = text; _menuOpen = menuOpen; _invitation = invitation
        self.pageID = pageID; self.editable = editable
        self.microphone = microphone; self.attached = attached; self.pending = pending
        self.connection = connection; self.newPage = newPage; self.mic = mic
        self.sync = sync; self.pair = pair
        self.previousPage = previousPage; self.hasPrevious = previousPage != nil && hasPrevious
        self.nextPage = nextPage; self.hasNext = nextPage != nil && hasNext
        self.audio = audio; self.viewing = viewing; self.date = date
        rows = menuRows()
    }

    /// Matches the React Native shell: 220 ms Reanimated `withTiming`
    /// (quadratic ease-in-out) for buttons and released swipes alike.
    private var motion: Animation? {
        reduceMotion ? nil : .timingCurve(0.455, 0.03, 0.515, 0.955, duration: 0.22)
    }

    private func setMenu(_ open: Bool) {
        if open {
            side = .menu
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        withAnimation(motion) { menuOpen = open }
    }

    private func setSync(_ open: Bool) {
        if open {
            side = .sync
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        withAnimation(motion) { syncOpen = open }
    }

    private func setActions(_ open: Bool) {
        if open {
            side = .actions
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        withAnimation(motion) { actionsOpen = open }
    }

    /// The quick actions strip, from a little under a third of the screen.
    private func actionsWidth(_ width: CGFloat) -> CGFloat {
        min(actionsWidthChoice.limit, (width * actionsWidthChoice.fraction).rounded())
    }

    /// A pull, filing or browsing transition owns the page.
    private var turning: Bool { filing || browsing }

    public var body: some View {
        GeometryReader { safe in
            GeometryReader { canvas in
                let width = max(1, canvas.size.width)
                let strip = actionsWidth(width)
                let showing = menuOpen ? Side.menu : syncOpen ? .sync : actionsOpen ? .actions : side
                let base: CGFloat = menuOpen ? width : syncOpen ? -width : actionsOpen ? -strip : 0
                // The paper moves right over the menu or left over sync. On a
                // saved note it narrows as far as the quick actions, with some
                // resistance beyond them.
                let raw = base + drag
                let offset: CGFloat = switch showing {
                case .menu: min(width, max(0, raw))
                case .sync: min(0, max(-width, raw))
                case .actions: min(0, raw < -strip ? -strip + (raw + strip) * 0.25 : raw)
                }
                let panelOpen = menuOpen || syncOpen || actionsOpen
                ZStack(alignment: .leading) {
                    menu
                        .padding(safe.safeAreaInsets)
                        .frame(width: width)
                        .offset(x: (offset - width) * 0.25)
                        .opacity(showing == .menu ? 1 : 0)
                        .allowsHitTesting(menuOpen)
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(!menuOpen)
                    syncPanel
                        .padding(safe.safeAreaInsets)
                        .frame(width: width)
                        .offset(x: (offset + width) * 0.25)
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
                    Color.black.opacity(0.08 * (1 - abs(offset) / width))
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
                        .background(Color(uiColor: .systemBackground))
                        .overlay(alignment: .trailing) {
                            if narrows && offset < 0 {
                                Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5)
                                    .accessibilityHidden(true)
                            }
                        }
                        .overlay {
                            // Tapping the narrowed note puts it back.
                            if actionsOpen {
                                Color.clear.contentShape(Rectangle())
                                    .onTapGesture { setActions(false) }
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(width: narrows ? width + offset : width)
                        .offset(x: showing == .actions && !actionsShift ? 0 : offset)
                    if actionsStyle != .narrow && showing == .actions {
                        let flat = actionsStyle == .overlayFlat
                        quickActions(insets: safe.safeAreaInsets, width: strip)
                            // The background runs on past the right edge, so a
                            // pull beyond the strip never shows where it ends.
                            .background(alignment: .leading) {
                                ZStack {
                                    Color(uiColor: .systemBackground)
                                    // Flat: the same tint as the panels under the paper.
                                    if flat { Color.black.opacity(0.08 * (1 - strip / width)) }
                                }
                                .frame(width: strip + width)
                            }
                            .overlay(alignment: .leading) {
                                Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5)
                            }
                            .shadow(color: .black.opacity(flat ? 0 : 0.1 * min(1, -offset / strip)), radius: 12)
                            .offset(x: strip + offset)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .allowsHitTesting(actionsOpen)
                            .accessibilityElement(children: .contain)
                            .accessibilityHidden(!actionsOpen)
                    }
                }
                .clipped()
                .contentShape(Rectangle())
                .gesture(MenuPan(right: !menuOpen, left: !syncOpen && !actionsOpen, enabled: editable && !working && !turning, moved: { dx, direction in
                    // From the paper, the first direction picks the panel.
                    if !panelOpen { side = direction > 0 ? .menu : viewing ? .actions : .sync }
                    drag = dx
                }) { dx, speed, ended in
                    withAnimation(motion) {
                        if ended {
                            let flick: CGFloat = speed > 500 ? 1 : speed < -500 ? -1 : 0
                            if menuOpen { menuOpen = flick != 0 ? flick > 0 : dx >= -width * 0.3 }
                            else if syncOpen { syncOpen = flick != 0 ? flick < 0 : dx <= width * 0.3 }
                            else if actionsOpen { actionsOpen = flick != 0 ? flick < 0 : dx <= strip * 0.4 }
                            else if side == .menu { menuOpen = flick != 0 ? flick > 0 : dx >= width * 0.3 }
                            else if side == .actions { actionsOpen = flick != 0 ? flick < 0 : dx <= -strip * 0.5 }
                            else { syncOpen = flick != 0 ? flick < 0 : dx <= -width * 0.3 }
                        }
                        drag = 0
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
        .tint(.primary)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .onAppear { configured = connection.configured; desktop = connection.desktopName }
        .onChange(of: pageID) { old, _ in
            // Filing keeps whatever the writer had: hidden icons stay hidden.
            if filedPage != old { controlsVisible = true }
        }
        // A page's audio keeps one path, so reload on every page and take.
        .onChange(of: PlaybackSource(page: pageID, audio: microphone.recording ? nil : audio,
                                     takes: microphone.savedTakes), initial: true) { _, source in
            playback.load(source.audio)
        }
        .onChange(of: microphone.recording) { _, active in
            if active { recordedPage = pageID }
            controlsVisible = true
        }
        .onChange(of: menuOpen) { _, open in
            if open { side = .menu }
            panelChanged(open)
        }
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
        .sheet(isPresented: $preferences) { SettingsView() }
        .sheet(isPresented: $settings, onDismiss: { invitation = nil }) {
            SyncSetupView(connection: connection, invitation: $invitation, scanOnOpen: scanOnOpen) { value in
                try await pair(value)
                configured = true
                desktop = connection.desktopName
                status = "Desktop paired"
            }
        }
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
    private var firstLineDrop: CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .body)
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
                               pull = value; pullLevel = armed
                           },
                           seal: filePage,
                           // With the keyboard up the last line sits 44 pt above it;
                           // otherwise it clears the record button.
                           chrome: UIEdgeInsets(top: insets.top + headerDrop, left: 0, bottom: keyboardUp ? 44 : 88 + insets.bottom, right: 0),
                           tapped: { if !controlsVisible { withAnimation(motion) { controlsVisible = true } } },
                           canPullDown: hasPrevious && !turning,
                           pullDownChanged: { value, armed in
                               guard !browsing else { return }
                               pullDown = value; readyDown = armed
                           },
                           previous: { step(forward: false) },
                           canPullFar: hasNext && !turning,
                           next: { step(forward: true) })
                // Full screen without the keyboard (text scrolls under the
                // status bar); with it, the editor ends at the keyboard.
                .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
                .padding(.bottom, keyboardUp ? insets.bottom : 0)
                // Cover rather than fade the UITextView itself, so it keeps
                // first responder and the keyboard through the transition.
                .overlay {
                    Color(uiColor: .systemBackground).opacity(1 - oldOpacity).allowsHitTesting(false)
                }
                .accessibilityAction(named: "Start new note", filePage)
                .accessibilityAction(named: "Open previous note") { if hasPrevious { step(forward: false) } }
                .accessibilityAction(named: "Open next note") { if hasNext { step(forward: true) } }
                .accessibilityAction(named: viewing ? "Note actions" : "Open sync") {
                    if viewing { setActions(true) } else { setSync(true) }
                }

            // One placeholder for both the filing transition and the blank
            // page, so the hand-off to the new editor never crossfades.
            if (text.isEmpty || filing) && !viewing {
                VStack {
                    HStack { Text("Start typing…").font(.body).foregroundStyle(.secondary); Spacer() }
                    Spacer()
                }.padding(.leading, 20).padding(.top, 56 + firstLineDrop).padding(insets)
                .opacity(freshOpacity)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            // React Native capture feedback: the text stays put while a
            // background gradient rises over its last lines with the hint.
            let reveal = min(1, max(0, (pull - 52) / 20))
            let paper = Color(uiColor: .systemBackground)
            ZStack(alignment: .bottom) {
                LinearGradient(stops: [.init(color: paper.opacity(0), location: 0),
                                       .init(color: paper.opacity(0.88), location: 0.37),
                                       .init(color: paper, location: 0.65)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 164)
                    .opacity(reveal * stripOpacity)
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
                .opacity(reveal * hintOpacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, keyboardUp ? insets.bottom : 0)
            .allowsHitTesting(false).accessibilityHidden(true)

            // Pulling down from the top: the text rubber-bands down and the
            // hint shows in the gap above it, like React Native's browsing.
            VStack(spacing: 7) {
                Text(readyDown || browsing ? "Release to open previous note" : "Pull down to open previous note")
                    .font(.system(size: 12))
                    .padding(.horizontal, 16)
                    .multilineTextAlignment(.center)
                Text("↓").font(.system(size: 26, weight: .light))
            }
            .foregroundStyle(readyDown || browsing ? .primary : .secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, insets.top + 48 + headerDrop)
            .opacity(min(1, max(0, (pullDown - 52) / 20)) * topHintOpacity)
            .allowsHitTesting(false).accessibilityHidden(true)

            if pullGauge {
                // Experiment: how far to pull, at the right edge.
                PullGauge(distance: pull, thresholds: hasNext ? [100, 150] : [100], level: pullLevel)
                    .padding(.trailing, insets.trailing + 6)
                    .padding(.bottom, (keyboardUp ? 0 : insets.bottom) + 16)
                    .padding(.bottom, keyboardUp ? insets.bottom : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .opacity(min(1, pull / 24) * hintOpacity)
                PullGauge(distance: pullDown, thresholds: [100], level: readyDown ? 1 : 0, fromTop: true)
                    .padding(.trailing, insets.trailing + 6)
                    .padding(.top, insets.top + 60 + headerDrop)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .opacity(min(1, pullDown / 24) * topHintOpacity)
            }
        }
        .overlay(alignment: .top) {
            if viewing { header(insets: insets).opacity(oldOpacity) }
        }
        .overlay(alignment: .topLeading) {
            // Icons keep their state through pulling and filing.
            if controlsVisible || voiceOver {
                iconButton("Open menu", "line.3.horizontal", size: 38) { setMenu(true) }
                    .padding(.leading, insets.leading + 20).padding(.top, insets.top + 8)
                    .disabled(working || !editable || turning)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            let onPage = recordOnPage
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

    /// Record shows on the page being written (and a recording keeps Stop).
    private var recordOnPage: Bool {
        microphone.recording || (!viewing && (controlsVisible || voiceOver)
            && (attached || recordedPage == pageID || text.allSatisfy(\.isWhitespace)))
    }

    /// Room under the date line for the player while viewing an audio note.
    private var headerDrop: CGFloat { viewing && audio != nil ? 64 : 0 }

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
            Text(dateTitle ?? "")
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 72) // Clear of the menu button.
                .accessibilityHidden(dateTitle == nil)
            if audio != nil {
                AudioPlayerRow(playback: playback)
                    .padding(.horizontal, 20)
            }
        }
        .padding(.top, insets.top + 8)
        .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
        .padding(.bottom, 8)
        .background {
            if audio != nil {
                Color(uiColor: .systemBackground)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
            }
        }
    }

    private func filePage() {
        guard editable, !working, !turning, !menuOpen, !syncOpen, !actionsOpen, drag == 0 else { return }
        filedPage = pageID
        recordFades = !recordOnPage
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
                    pull = 0; pullLevel = 0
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
                    filing = false; pull = 0; pullLevel = 0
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
        guard editable, !working, !turning, !menuOpen, !syncOpen, !actionsOpen, drag == 0, let open else {
            pullDown = 0; readyDown = false; pull = 0; pullLevel = 0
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
                pullDown = 0; readyDown = false; topHintOpacity = 1
                pull = 0; pullLevel = 0; hintOpacity = 1; stripOpacity = 1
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

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Menu").font(.title2.weight(.semibold))
                Spacer()
                iconButton("Return to note", "xmark", size: 38) { setMenu(false) }
            }.padding(.bottom, 22)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    rows
                    // History and folders will live here.
                    Text("History and folders will appear here.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 96)
                        .background(RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                        .padding(.top, 8)
                        .accessibilityHidden(true)
                    Divider().padding(.top, 16)
                    // Experiments, compared without leaving the menu. Every
                    // default is the owner's current pick (2026-11-26): Mic,
                    // Medium, Seq. fast, Pull gauge on, Overlay flat, Note
                    // shifts left on, Actions full height off, Standard width, Label.
                    HStack {
                        Label("Record button", systemImage: "mic")
                        Spacer()
                        Picker("Record button", selection: $recordButtonStyle) {
                            ForEach(RecordButtonStyle.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu).labelsHidden()
                    }
                    .frame(minHeight: 48)
                    HStack {
                        Label("Mic icon size", systemImage: "mic")
                        Spacer()
                        Picker("Mic icon size", selection: $micIconSize) {
                            ForEach(MicIconSize.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu).labelsHidden()
                    }
                    .frame(minHeight: 48)
                    HStack {
                        Label("Stop transition", systemImage: "stop.circle")
                        Spacer()
                        Picker("Stop transition", selection: $stopTransition) {
                            ForEach(StopTransition.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu).labelsHidden()
                    }
                    .frame(minHeight: 48)
                    Toggle(isOn: $pullGauge) { Label("Pull gauge", systemImage: "ruler") }
                        .frame(minHeight: 48)
                    HStack {
                        Label("Note actions", systemImage: "sidebar.right")
                        Spacer()
                        Picker("Note actions", selection: $actionsStyle) {
                            ForEach(NoteActionsStyle.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu).labelsHidden()
                    }
                    .frame(minHeight: 48)
                    Toggle(isOn: $actionsShift) { Label("Note shifts left", systemImage: "arrow.left.to.line") }
                        .frame(minHeight: 48)
                    Toggle(isOn: $actionsFullHeight) { Label("Actions full height", systemImage: "arrow.up.and.down") }
                        .frame(minHeight: 48)
                    HStack {
                        Label("Actions width", systemImage: "arrow.left.and.right")
                        Spacer()
                        Picker("Actions width", selection: $actionsWidthChoice) {
                            ForEach(NoteActionsWidth.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu).labelsHidden()
                    }
                    .frame(minHeight: 48)
                    HStack {
                        Label("Saved feedback", systemImage: "checkmark.circle")
                        Spacer()
                        Picker("Saved feedback", selection: $savedFeedback) {
                            ForEach(SavedFeedback.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu).labelsHidden()
                    }
                    .frame(minHeight: 48)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            // Sync and Settings stay pinned to the bottom of the menu.
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                if configured {
                    Button { Task { await performSync() } } label: {
                        menuLabel("Sync now", icon: "arrow.triangle.2.circlepath")
                    }
                }
                Button {
                    scanOnOpen = !configured
                    settings = true
                } label: {
                    if configured { menuLabel("Sync settings", icon: "slider.horizontal.3") }
                    else { menuLabel("Pair desktop", icon: "qrcode.viewfinder") }
                }
                if let detail = status ?? desktop {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                if let pending, pending > 0 {
                    Text("\(pending) queued").font(.footnote).foregroundStyle(.secondary)
                }
                Divider().padding(.top, (status ?? desktop) != nil || (pending ?? 0) > 0 ? 12 : 0)
                Divider()
                Button { preferences = true } label: { menuLabel("Settings", icon: "gearshape") }
            }
        }.padding(.horizontal, 24).padding(.top, 8)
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
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Sync").font(.title2.weight(.semibold))
                Spacer()
                iconButton("Return to note", "xmark", size: 38) { setSync(false) }
            }.padding(.bottom, 22)
            VStack(alignment: .leading, spacing: 6) {
                Label(configured ? desktop ?? "Paired desktop" : "Not paired",
                      systemImage: configured ? "desktopcomputer" : "desktopcomputer.trianglebadge.exclamationmark")
                    .font(.headline)
                Text(status ?? (configured ? "Notes sync with this desktop." : "Pair with Type on your Mac to send notes."))
                    .font(.subheadline).foregroundStyle(.secondary)
                if let pending {
                    Text(pending == 0 ? "Nothing queued" : "\(pending) queued")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Divider().padding(.top, 16)
            if configured {
                Button { Task { await performSync() } } label: {
                    menuLabel("Sync now", icon: "arrow.triangle.2.circlepath")
                }
            }
            Button {
                scanOnOpen = !configured
                settings = true
            } label: {
                if configured { menuLabel("Sync settings", icon: "slider.horizontal.3") }
                else { menuLabel("Pair desktop", icon: "qrcode.viewfinder") }
            }
            Spacer()
        }
        .padding(.horizontal, 24).padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .buttonStyle(.plain).disabled(working || !editable)
    }

    private func menuLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
    }

    private func performSync() async {
        guard !working else { return }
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
