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
    @State private var controlsVisible = true
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var settings = false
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

    private var motion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.22) }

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
                    paper(insets: safe.safeAreaInsets)
                        .allowsHitTesting(!menuOpen && !filing)
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(menuOpen)
                        .background(Color(uiColor: .systemBackground))
                        .background(alignment: .leading) {
                            LinearGradient(colors: [.clear, .black.opacity(0.12)], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 12).offset(x: -12)
                                .opacity(min(1, min(offset, width - offset) / 12))
                        }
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
            .ignoresSafeArea(.container)
        }
        .tint(.primary)
        .onAppear { configured = connection.configured; desktop = connection.desktopName }
        .onChange(of: pageID) { controlsVisible = true }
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
                           tapped: { if !controlsVisible { withAnimation(motion) { controlsVisible = true } } })
                .padding(insets)
                .accessibilityAction(named: "Start new note", filePage)

            if text.isEmpty {
                VStack {
                    HStack { Text("Start typing…").font(.body).foregroundStyle(.secondary); Spacer() }
                    Spacer()
                }.padding(.leading, 20).padding(.top, 56).padding(insets).allowsHitTesting(false).accessibilityHidden(true)
            }
            GeometryReader { frame in
                let revealed = min(92, pull * 0.8) + min(insets.bottom, pull * 0.4)
                VStack(spacing: 5) {
                    Image(systemName: "arrow.up").font(.body)
                    Text(ready ? "Release for a new note" : "Pull for a new note").font(.footnote)
                }
                .foregroundStyle(ready ? .primary : .secondary)
                .padding(.top, 12)
                .opacity(filing ? 0 : min(1, max(0, (pull - 40) / 32)))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(uiColor: .systemBackground))
                .shadow(color: .black.opacity(revealed > 0 ? 0.12 : 0), radius: 8, y: -2)
                .offset(y: filing ? 0 : frame.size.height - revealed)
            }
            .clipped().allowsHitTesting(false).accessibilityHidden(true)
        }
        .overlay(alignment: .topLeading) {
            if !filing && pull < 52 && (controlsVisible || voiceOver) {
                iconButton("Open menu", "line.3.horizontal", size: 38) { menuOpen = true }
                    .padding(.leading, insets.leading + 20).padding(.top, insets.top + 8)
                    .disabled(working || !editable)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !filing && pull < 52 && (microphone.recording || ((controlsVisible || voiceOver) && (attached || recordedPage == pageID || text.allSatisfy(\.isWhitespace)))) {
                RecordingControl(microphone: microphone, action: mic)
                    .padding(.trailing, insets.trailing + 32).padding(.bottom, insets.bottom + 36)
                    .disabled(working || !editable)
            }
        }
    }

    private func filePage() {
        guard editable, !working, !filing, !menuOpen, drag == 0 else { return }
        filedPage = pageID
        // Continue the sheet from the finger's release position. Replace the
        // editor only once the incoming paper covers it and the save succeeds.
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24), completionCriteria: .logicallyComplete) {
            filing = true
        } completion: {
            Task { @MainActor in
                let saved = await newPage()
                if !saved { filedPage = nil }
                withAnimation(saved || reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    filing = false
                    pull = 0
                    ready = false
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
                iconButton("Return to note", "xmark", size: 38) { menuOpen = false }
            }.padding(.bottom, 22)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    rows
                    if configured {
                        Button { Task { await performSync() } } label: {
                            menuLabel("Sync now", icon: "arrow.triangle.2.circlepath")
                        }
                        Divider()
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
                }.frame(maxWidth: .infinity, alignment: .leading)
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
