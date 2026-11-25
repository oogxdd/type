import SwiftUI

/// Both apps mount this same paper and menu. The owner supplies its storage
/// operations and any additional menu rows (the library in the full app).
public struct PaperWorkspace<MenuRows: View>: View {
    @Binding var text: String
    @Binding var menuOpen: Bool
    let pageID: UUID
    let editable: Bool
    let recording: Bool
    let attached: Bool
    let pending: Int?
    let connection: DesktopConnection
    let newPage: () -> Void
    let mic: () -> Void
    let sync: () async throws -> Void
    let pair: (String) async throws -> Void
    let rows: MenuRows

    @State private var settings = false
    @State private var link = ""
    @State private var status: String?
    @State private var failure: String?
    @State private var working = false
    @State private var pull: CGFloat = 0
    @State private var ready = false
    @State private var drag: CGFloat = 0
    @State private var desktop: String?
    @State private var filedPage: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(text: Binding<String>, menuOpen: Binding<Bool>, pageID: UUID,
                editable: Bool, recording: Bool, attached: Bool, pending: Int? = nil,
                connection: DesktopConnection, newPage: @escaping () -> Void,
                mic: @escaping () -> Void, sync: @escaping () async throws -> Void,
                pair: @escaping (String) async throws -> Void, @ViewBuilder menuRows: () -> MenuRows) {
        _text = text; _menuOpen = menuOpen
        self.pageID = pageID; self.editable = editable
        self.recording = recording; self.attached = attached; self.pending = pending
        self.connection = connection; self.newPage = newPage; self.mic = mic
        self.sync = sync; self.pair = pair; rows = menuRows()
    }

    private var motion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.22) }

    public var body: some View {
        GeometryReader { frame in
            let width = max(frame.size.width, 1)
            let offset = min(width, max(0, (menuOpen ? width : 0) + drag))
            ZStack(alignment: .leading) {
                menu
                    .offset(x: (offset - width) * 0.25)
                    .allowsHitTesting(menuOpen)
                    .accessibilityElement(children: .contain)
                    .accessibilityHidden(!menuOpen)
                paper
                    .background(Color(uiColor: .systemBackground))
                    .shadow(color: offset > 0 ? .black.opacity(0.12) : .clear, radius: 12)
                    .offset(x: offset)
                    .allowsHitTesting(!menuOpen)
                    .accessibilityElement(children: .contain)
                    .accessibilityHidden(menuOpen)
            }
            .contentShape(Rectangle())
            .gesture(MenuPan(open: menuOpen, enabled: editable && !working, moved: { drag = $0 }) { dx, speed, ended in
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
        .tint(.primary)
        .onAppear { desktop = connection.desktopName }
        .onChange(of: menuOpen) { _, open in
            if open {
                filedPage = nil
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
        .sheet(isPresented: $settings) { syncSettings }
        .alert("Sync", isPresented: Binding(get: { failure != nil && !settings }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
    }

    private var paper: some View {
        ZStack {
            NoteTextEditor(text: $text, pageID: pageID, editable: editable && !working && !menuOpen,
                           filedPage: filedPage, pullChanged: { value, armed in pull = value; ready = armed },
                           seal: filePage)
                .accessibilityAction(named: "Start new note", filePage)

            if text.isEmpty {
                VStack {
                    HStack { Text("Start typing…").font(.body).foregroundStyle(.secondary); Spacer() }
                    Spacer()
                }.padding(.leading, 20).padding(.top, 56).allowsHitTesting(false).accessibilityHidden(true)
            }
            VStack {
                Spacer()
                Image(systemName: "arrow.up")
                Text(ready ? "Release to start a new note" : "Pull to start a new note").font(.footnote)
            }
            .padding(.bottom, 26)
            .opacity(min(1, max(0, (pull - 52) / 20)))
            .allowsHitTesting(false).accessibilityHidden(pull < 52)
        }
        .overlay(alignment: .topLeading) {
            if pull < 52 {
                iconButton("Open menu", "line.3.horizontal", size: 38) { menuOpen = true }
                    .padding(.leading, 20).padding(.top, 8)
                    .disabled(working || !editable)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if pull < 52 && (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || recording || attached) {
                iconButton(recording ? "Stop recording" : attached ? "Audio attached" : "Record",
                           recording ? "stop.fill" : attached ? "waveform" : "mic", size: 64, action: mic)
                    .foregroundStyle(recording ? Color.red : .primary)
                    .padding(.trailing, 32).padding(.bottom, 36)
                    .disabled(working || !editable)
            }
        }
    }

    private func filePage() {
        guard editable, !working, !menuOpen, drag == 0 else { return }
        filedPage = pageID
        newPage()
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
                    Button {
                        if connection.configured { Task { await performSync() } }
                        else { settings = true }
                    } label: {
                        Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    Divider()
                    Button { settings = true } label: {
                        Label("Sync settings", systemImage: "slider.horizontal.3")
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(Rectangle())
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

    private var syncSettings: some View {
        NavigationStack {
            Form {
                if let desktop { LabeledContent("Desktop", value: desktop) }
                Section {
                    SecureField("Paste pairing link", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(working ? "Pairing…" : "Pair desktop") {
                        Task {
                            guard !working else { return }
                            working = true
                            defer { working = false }
                            do { try await pair(link); desktop = connection.desktopName; status = "Desktop paired"; settings = false }
                            catch { failure = error.localizedDescription }
                        }
                    }.disabled(link.isEmpty || working)
                } header: { Text("Pair with desktop") } footer: { Text("Copy the phone pairing link from Settings → Sync on your desktop.") }
            }
            .navigationTitle("Sync").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { settings = false }.disabled(working) }
        }
        .interactiveDismissDisabled(working)
        .onDisappear { link = "" }
        .alert("Pairing failed", isPresented: Binding(get: { failure != nil && settings }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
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
