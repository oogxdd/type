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
    let rows: MenuRows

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
    @State private var ready = false
    @State private var drag: CGFloat = 0
    @State private var configured = false
    @State private var desktop: String?
    @State private var filedPage: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(text: Binding<String>, menuOpen: Binding<Bool>, invitation: Binding<URL?>, pageID: UUID,
                editable: Bool, microphone: CaptureMicrophone, attached: Bool, pending: Int? = nil,
                connection: DesktopConnection, newPage: @escaping () async -> Bool,
                mic: @escaping () -> Void, sync: @escaping () async throws -> Void,
                pair: @escaping (String) async throws -> Void, @ViewBuilder menuRows: () -> MenuRows) {
        _text = text; _menuOpen = menuOpen; _invitation = invitation
        self.pageID = pageID; self.editable = editable
        self.microphone = microphone; self.attached = attached; self.pending = pending
        self.connection = connection; self.newPage = newPage; self.mic = mic
        self.sync = sync; self.pair = pair; rows = menuRows()
    }

    /// Matches the React Native shell: 220 ms Reanimated `withTiming`
    /// (quadratic ease-in-out) for buttons and released swipes alike.
    private var motion: Animation? {
        reduceMotion ? nil : .timingCurve(0.455, 0.03, 0.515, 0.955, duration: 0.22)
    }

    private func setMenu(_ open: Bool) {
        if open {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        withAnimation(motion) { menuOpen = open }
    }

    public var body: some View {
        GeometryReader { safe in
            GeometryReader { canvas in
                let width = max(1, canvas.size.width)
                let offset = min(width, max(0, (menuOpen ? width : 0) + drag))
                ZStack(alignment: .leading) {
                    menu
                        .padding(safe.safeAreaInsets)
                        .frame(width: width)
                        .offset(x: (offset - width) * 0.25)
                        .allowsHitTesting(menuOpen)
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(!menuOpen)
                    // The covered menu is dimmed and brightens as the page
                    // slides away, instead of an edge shadow.
                    Color.black.opacity(0.08 * (1 - offset / width))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    paper(insets: safe.safeAreaInsets)
                        .allowsHitTesting(!menuOpen) // Not while filing: that would drop the keyboard.
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(menuOpen)
                        .background(Color(uiColor: .systemBackground))
                        .offset(x: offset)
                }
                .clipped()
                .contentShape(Rectangle())
                .gesture(MenuPan(open: menuOpen, enabled: editable && !working && !filing, moved: { drag = $0 }) { dx, speed, ended in
                    withAnimation(motion) {
                        if ended {
                            if speed > 500 { menuOpen = true }
                            else if speed < -500 { menuOpen = false }
                            else { menuOpen = menuOpen ? dx >= -width * 0.3 : dx >= width * 0.3 }
                        }
                        drag = 0
                    }
                })
                .animation(motion, value: menuOpen)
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
        .onChange(of: microphone.recording) { _, active in
            if active { recordedPage = pageID }
            controlsVisible = true
        }
        .onChange(of: menuOpen) { _, open in
            controlsVisible = true
            if open {
                filedPage = nil
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
        .onChange(of: invitation != nil && editable && !working && !filing, initial: true) { _, present in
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
            }), pageID: pageID, editable: editable && !working && !menuOpen && !filing,
                           keepKeyboard: filing, filedPage: filedPage, pullChanged: { value, armed in
                               guard !filing else { return }
                               pull = value; ready = armed
                           },
                           seal: filePage,
                           // With the keyboard up the last line sits 44 pt above it;
                           // otherwise it clears the record button.
                           chrome: UIEdgeInsets(top: insets.top, left: 0, bottom: keyboardUp ? 44 : 88 + insets.bottom, right: 0),
                           tapped: { if !controlsVisible { withAnimation(motion) { controlsVisible = true } } })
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

            // One placeholder for both the filing transition and the blank
            // page, so the hand-off to the new editor never crossfades.
            if text.isEmpty || filing {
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
                    Text(ready || filing ? "Release to start a new note" : "Pull to start a new note")
                        .font(.system(size: 12))
                        .padding(.horizontal, 16)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(ready || filing ? .primary : .secondary)
                .frame(maxWidth: .infinity, minHeight: 68)
                .padding(.bottom, 20 + (keyboardUp ? 0 : insets.bottom))
                .opacity(reveal * hintOpacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, keyboardUp ? insets.bottom : 0)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .overlay(alignment: .topLeading) {
            // Icons keep their state through pulling and filing.
            if controlsVisible || voiceOver {
                iconButton("Open menu", "line.3.horizontal", size: 38) { setMenu(true) }
                    .padding(.leading, insets.leading + 20).padding(.top, insets.top + 8)
                    .disabled(working || !editable || filing)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            let shown = controlsVisible || voiceOver
            let onPage = microphone.recording || (shown && (attached || recordedPage == pageID || text.allSatisfy(\.isWhitespace)))
            // The blank page offers Record; it fades in with the placeholder.
            if onPage || (filing && shown) {
                // Show the controls in the same update as Stop, so a writer who
                // typed while recording does not see the button blink out.
                RecordingControl(microphone: microphone) { controlsVisible = true; mic() }
                    .padding(.leading, insets.leading + 20)
                    .padding(.trailing, insets.trailing + 32).padding(.bottom, insets.bottom + 36)
                    .disabled(working || !editable || filing)
                    .opacity(recordFades ? freshOpacity : 1)
            }
        }
    }

    private func filePage() {
        guard editable, !working, !filing, !menuOpen, drag == 0 else { return }
        filedPage = pageID
        recordFades = !(microphone.recording || ((controlsVisible || voiceOver)
            && (attached || recordedPage == pageID || text.allSatisfy(\.isWhitespace))))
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
                    pull = 0; ready = false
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
                    filing = false; pull = 0; ready = false
                }
            }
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
                    // Experiment: compare record-button looks without leaving the menu.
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
