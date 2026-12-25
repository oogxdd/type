// The paper itself: one note in the Markdown editor with the menu button, the
// date, Record and the pull hints around it, and the transitions to another
// page. `PaperWorkspace` slides it over the panels and lends it the app's
// actions.

import SwiftUI

/// Experiment: the menu button scrolls up and fades with the first line,
/// like the date; the swipe still opens the menu. The owner may later let an
/// extra tap bring it back on a scrolled note (undecided, 2026-11-27).
enum MenuButtonAtTop {
    static let storageKey = "menuButtonAtTop"
}

struct PaperPage: View {
    @Binding var text: String
    let page: PageContent
    let neighbors: PageNeighbors
    /// Shared with the workspace, whose swipes wait for a turn to end.
    @Binding var turn: PageTurn
    /// False while the app is busy saving, opening or syncing.
    let editable: Bool
    let panelOpen: Bool
    /// Asked at the moment of a pull: no panel is open or moving.
    let mayTurn: () -> Bool
    let microphone: CaptureMicrophone
    /// Record or Stop.
    let mic: () -> Void
    let openMenu: () -> Void
    /// What a left swipe opens: quick actions or sync.
    let openSide: () -> Void
    let theme: PaperTheme
    let insets: EdgeInsets

    /// Pull distances past either end, read only by the hint views, so a
    /// frame of a pull does not rebuild the page.
    @State private var pulls = PullState()
    @State private var playback = AudioPlayback()
    /// The menu button, the date and Record: they step aside while writing.
    @State private var controlsVisible = true
    /// How far the first line has scrolled up (clamped by the editor).
    @State private var scrollTop: CGFloat = 0
    @State private var keyboardUp = false
    /// The page a take was started on keeps its Record button.
    @State private var recordedPage: UUID?
    @AppStorage(FilingTransition.storageKey) private var filingTransition = FilingTransition.quick
    @AppStorage(PullStyle.storageKey) private var pullStyle = PullStyle.header
    @AppStorage(MenuButtonAtTop.storageKey) private var menuButtonAtTop = true
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation? { .panel(reduceMotion: reduceMotion) }
    /// VoiceOver keeps the controls: it has no swipe or tap to bring them back.
    private var showsControls: Bool { controlsVisible || voiceOver }
    private var headerDrop: CGFloat { PageHeader.drop(for: page) }

    var body: some View {
        ZStack {
            editor
            // Text scrolled under the status bar fades out before the time
            // and battery, like the soft scroll edge of iOS apps.
            statusBarEdge(height: insets.top)
            placeholder
            PullUpHint(pulls: pulls, turn: turn, hasNext: neighbors.hasNext, paper: theme.background,
                       insets: insets, keyboardUp: keyboardUp)
            PullDownHint(pulls: pulls, turn: turn, hasPrevious: neighbors.hasPrevious, viewing: page.viewing,
                         paper: theme.background, insets: insets, headerDrop: headerDrop)
            PullGauges(pulls: pulls, turn: turn, hasPrevious: neighbors.hasPrevious, hasNext: neighbors.hasNext,
                       insets: insets, headerDrop: headerDrop)
        }
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                // Header pull style: the hint takes the header's place.
                if page.viewing {
                    PageHeader(page: page, playback: playback, theme: theme, insets: insets,
                               scrollTop: scrollTop, showsDate: showsControls)
                        .modifier(PullFade(pulls: pulls, up: false) {
                            turn.oldOpacity * (pullStyle == .header ? 1 - PullState.reveal($0) * turn.topHintOpacity : 1)
                        })
                }
                if pullStyle == .header {
                    HeaderPullHint(pulls: pulls, turn: turn, hasPrevious: neighbors.hasPrevious,
                                   viewing: page.viewing, insets: insets)
                }
            }
        }
        .overlay(alignment: .topLeading) { menuButton }
        .overlay(alignment: .bottomTrailing) { recordButton }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .onChange(of: page.id) { old, _ in
            // Filing keeps whatever the writer had: hidden icons stay hidden.
            if turn.filedPage != old { controlsVisible = true }
            scrollTop = 0
        }
        // A page's audio keeps one path, so reload on every page and take.
        .onChange(of: PlaybackSource(page: page.id, audio: microphone.recording ? nil : page.audio,
                                     takes: microphone.savedTakes), initial: true) { _, source in
            playback.load(source.audio)
        }
        .onChange(of: microphone.recording) { _, active in
            if active { recordedPage = page.id }
            controlsVisible = true
        }
        .onChange(of: panelOpen) { _, open in
            controlsVisible = true
            if open { turn.filedPage = nil }
        }
    }

    // MARK: Layers

    private var editor: some View {
        NoteTextEditor(text: Binding(get: { text }, set: { value in
            text = value
            setControls(visible: false)
        }), pageID: page.id, editable: editable && !panelOpen && !turn.active,
                       keepKeyboard: turn.active, filedPage: turn.filedPage, pullChanged: { value, armed in
                           guard !turn.active else { return }
                           pulls.up(value, level: armed)
                       },
                       seal: filePage,
                       // With the keyboard up the last line sits 44 pt above it;
                       // otherwise it clears the record button.
                       chrome: UIEdgeInsets(top: insets.top + headerDrop, left: 0, bottom: keyboardUp ? 44 : 88 + insets.bottom, right: 0),
                       tapped: { setControls(visible: true) },
                       // A saved note being written: the menu button and
                       // date step aside, as they do while typing.
                       focused: { if page.viewing { setControls(visible: false) } },
                       scrolled: { scrollTop = $0 },
                       canPullDown: neighbors.hasPrevious && !turn.active,
                       holdUp: pullStyle.holdsUp, holdDown: pullStyle.holdsDown,
                       pullDownChanged: { value, armed in
                           guard !turn.browsing else { return }
                           pulls.down(value, ready: armed)
                       },
                       previous: { step(forward: false) },
                       canPullFar: neighbors.hasNext && !turn.active,
                       next: { step(forward: true) },
                       font: theme.font, textColor: theme.text)
            // Full screen without the keyboard (text scrolls under the
            // status bar); with it, the editor ends at the keyboard.
            .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
            .padding(.bottom, keyboardUp ? insets.bottom : 0)
            // Cover rather than fade the UITextView itself, so it keeps
            // first responder and the keyboard through the transition.
            .overlay {
                theme.background.opacity(1 - turn.oldOpacity).allowsHitTesting(false)
            }
            .accessibilityAction(named: "Start new note", filePage)
            .accessibilityAction(named: "Open previous note") { if neighbors.hasPrevious { step(forward: false) } }
            .accessibilityAction(named: "Open next note") { if neighbors.hasNext { step(forward: true) } }
            .accessibilityAction(named: page.viewing ? "Note actions" : "Open sync", openSide)
    }

    private func setControls(visible: Bool) {
        if controlsVisible != visible { withAnimation(motion) { controlsVisible = visible } }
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

    /// One placeholder for both the filing transition and the blank page, so
    /// the hand-off to the new editor never crossfades. The text is read in
    /// `TextReader`, so typing re-renders only it.
    private var placeholder: some View {
        // The editor's 1.53x line height adds its extra space above the
        // glyphs, so its first line sits this much below a plain `Text`.
        let firstLineDrop = max(0, 1.53 * theme.font.pointSize - theme.font.lineHeight)
        return TextReader(text: $text) { text in
            if (text.isEmpty || turn.filing) && !page.viewing {
                VStack {
                    HStack { Text("Start typing…").font(Font(theme.font)).foregroundStyle(Color(uiColor: theme.text).opacity(0.4)); Spacer() }
                    Spacer()
                }.padding(.leading, 20).padding(.top, 56 + firstLineDrop).padding(insets)
                .opacity(turn.freshOpacity)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    /// The button keeps its state through pulling and filing. Away from the
    /// top it scrolls up and fades with the first line, like the date.
    @ViewBuilder private var menuButton: some View {
        // Open question (owner, 2026-11-27): maybe let a further tap bring
        // the button back even on a scrolled note. Undecided; today only
        // scrolling back to the top (or the swipe) gets to the menu.
        let follows = menuButtonAtTop && !voiceOver
        if showsControls {
            PaperIconButton("Open menu", "line.3.horizontal", action: openMenu)
                .padding(.leading, insets.leading + 20).padding(.top, insets.top + 8)
                .offset(y: follows ? -scrollTop : 0)
                .opacity(follows ? max(0, 1 - scrollTop / 28) : 1)
                .allowsHitTesting(!follows || scrollTop < 14)
                .disabled(!editable || turn.active)
        }
    }

    private var recordButton: some View {
        TextReader(text: $text) { text in
            // The blank page offers Record; it fades in with the placeholder.
            if showsRecord(text) || (turn.active && !page.viewing && showsControls) {
                // Show the controls in the same update as Stop, so a writer who
                // typed while recording does not see the button blink out.
                RecordingControl(microphone: microphone, playback: page.viewing ? nil : playback) {
                    controlsVisible = true
                    playback.stop() // Release playback before the recorder takes the session.
                    mic()
                }
                    .padding(.leading, insets.leading + 20)
                    .padding(.trailing, insets.trailing + 32).padding(.bottom, insets.bottom + 36)
                    .disabled(!editable || turn.active)
                    .opacity(turn.recordFades ? turn.freshOpacity : 1)
            }
        }
    }

    /// Record shows on the page being written (and a recording keeps Stop).
    private func showsRecord(_ text: String) -> Bool {
        microphone.recording || (!page.viewing && showsControls
            && (page.attached || recordedPage == page.id || text.allSatisfy(\.isWhitespace)))
    }

    // MARK: Turning the page

    /// Pulled up and released: the page is saved and a blank one takes its
    /// place. React Native's "pause" transition (capture-motion.ts): the page
    /// stays put, the release hint fades, the old text dissolves, then the
    /// fresh placeholder appears. The editor is replaced (and focused) as
    /// soon as the old text is fully covered and the save succeeds.
    private func filePage() {
        guard !turn.active, mayTurn() else { return }
        turn.filedPage = page.id
        turn.recordFades = !showsRecord(text)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { turn.filing = true; turn.freshOpacity = 0 }
        let timing = filingTransition
        let released = ContinuousClock.now
        if reduceMotion {
            turn.oldOpacity = 0; turn.hintOpacity = 0; turn.stripOpacity = 0; turn.freshOpacity = 1
        } else {
            withAnimation(.linear(duration: timing.hint.duration).delay(timing.hint.delay)) { turn.hintOpacity = 0 }
            withAnimation(.linear(duration: timing.oldText.duration).delay(timing.oldText.delay)) { turn.oldOpacity = 0 }
            withAnimation(.linear(duration: timing.strip.duration).delay(timing.strip.delay)) { turn.stripOpacity = 0 }
        }
        Task { @MainActor in
            if !reduceMotion { try? await Task.sleep(for: .seconds(timing.handoff)) }
            let saved = await neighbors.new()
            if saved {
                // A still update: the new page is blank under the cover, and
                // the placeholder keeps its in-flight fade.
                withTransaction(still) {
                    turn.filing = false
                    turn.oldOpacity = 1; turn.hintOpacity = 1; turn.stripOpacity = 1
                    pulls.up(0, level: 0)
                }
                // The caret appears in this update. The placeholder starts at
                // its scheduled time, or in this same frame if the save ran late.
                let elapsed = (ContinuousClock.now - released) / .seconds(1)
                let wait = max(0, timing.placeholderStart - elapsed)
                withAnimation(reduceMotion ? nil : .linear(duration: timing.placeholderDuration).delay(wait)) { turn.freshOpacity = 1 }
            } else {
                // Keep the intact draft; bring it back where it was.
                turn.filedPage = nil
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                    turn.oldOpacity = 1; turn.freshOpacity = 1; turn.hintOpacity = 1; turn.stripOpacity = 1
                    turn.filing = false; pulls.up(0, level: 0)
                }
            }
        }
    }

    /// Browsing the list: the page dissolves (as in filing), the previous or
    /// next note replaces it under the cover, then fades in.
    private func step(forward: Bool) {
        let open = forward ? (neighbors.hasNext ? neighbors.next : nil) : (neighbors.hasPrevious ? neighbors.previous : nil)
        guard !turn.active, mayTurn(), let open else {
            pulls.reset()
            return
        }
        turn.recordFades = true
        // Opened notes are read first; tap to write.
        dismissKeyboard()
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { turn.browsing = true; turn.steppingForward = forward }
        let cover = 0.16
        withAnimation(reduceMotion ? nil : .linear(duration: 0.1)) {
            if forward { turn.hintOpacity = 0; turn.stripOpacity = 0 } else { turn.topHintOpacity = 0 }
        }
        withAnimation(reduceMotion ? nil : .linear(duration: cover)) { turn.oldOpacity = 0; turn.freshOpacity = 0 }
        Task { @MainActor in
            if !reduceMotion { try? await Task.sleep(for: .seconds(cover)) }
            _ = await open()
            withTransaction(still) {
                turn.browsing = false; turn.steppingForward = false
                pulls.reset(); turn.topHintOpacity = 1
                turn.hintOpacity = 1; turn.stripOpacity = 1
            }
            // Opened or not, whatever page is current fades back in.
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { turn.oldOpacity = 1; turn.freshOpacity = 1 }
        }
    }
}

/// What `AudioPlayback` was loaded for.
private struct PlaybackSource: Equatable {
    var page: UUID
    var audio: URL?
    var takes: Int
}

/// Reads the note's text in its own body: typing re-renders what depends on
/// it (the placeholder, Record) instead of the whole page.
private struct TextReader<Content: View>: View {
    @Binding var text: String
    @ViewBuilder let content: (String) -> Content
    var body: some View { content(text) }
}
