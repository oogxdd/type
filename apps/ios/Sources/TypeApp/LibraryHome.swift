import AVFoundation
import MobileWorkspace
import SwiftUI
import TypeCoreBindings
import TypeDomain

struct LibraryHome: View {
    @Bindable var model: NotesModel
    let root: URL
    @Binding var invitation: URL?
    @Environment(\.scenePhase) private var phase
    @State private var menu = false
    @State private var library = false
    @State private var pageID = UUID()
    @State private var busy = false
    @State private var loaded = false
    @State private var microphone = CaptureMicrophone()
    @State private var hasAudio = false
    @State private var message: String?
    @State private var discard = false
    private var sync: LibrarySync { LibrarySync(connection: DesktopConnection(root: root)) }
    private var recordingURL: URL { root.appendingPathComponent("pending-recording.m4a") }

    var body: some View {
        PaperWorkspace(text: Binding(get: { model.draft?.body ?? "" }, set: { model.edit($0) }),
                       menuOpen: $menu, invitation: $invitation, pageID: pageID, editable: loaded && !library && !busy && !model.isBusy,
                       recording: microphone.recording, attached: hasAudio, connection: sync.connection,
                       newPage: {
                           guard !busy else { return false }
                           busy = true
                           defer { busy = false }
                           do { try await leavePage(refreshLibrary: false); startPage(); return true }
                           catch { message = error.localizedDescription; return false }
                       },
                       mic: { perform { try await toggleMic() } },
                       sync: { try await syncAction { try await sync.sync() } },
                       pair: { link in try await syncAction { try await sync.pair(link) } }) {
            Button {
                perform {
                    try await leavePage()
                    library = true
                }
            } label: {
                Label("Library", systemImage: "books.vertical").padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.disabled(!loaded || busy)
            Divider()
            if let error = model.error {
                Text(error).font(.footnote).foregroundStyle(.red)
                if let draft = model.draft {
                    HStack {
                        Button("Retry save") { perform { _ = await model.flush() } }
                        ShareLink("Export", item: draft.body)
                        Button("Discard", role: .destructive) { discard = true }
                    }.padding(.vertical, 8)
                }
            }
        }
        .task {
            await model.start()
            if model.draft == nil { startPage() }
            hasAudio = FileManager.default.fileExists(atPath: recordingURL.path)
            loaded = true
        }
        .onChange(of: invitation) { _, link in if link != nil { library = false } }
        .sheet(isPresented: $library, onDismiss: { if model.draft == nil { startPage() } }) {
            LibraryView(model: model) {
                pageID = UUID()
                library = false
                menu = false
            }
        }
        .onChange(of: phase) { _, next in if next == .background { stopMic() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in stopMic() }
        .onChange(of: model.error) { _, error in if error != nil { menu = true } }
        .alert("Type", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: { Text(message ?? "") }
        .confirmationDialog("Discard unsaved changes?", isPresented: $discard) {
            Button("Discard", role: .destructive) { perform { await model.discardDraft(); if model.draft == nil { startPage() } } }
        }
    }

    private func startPage(folder: String = "_system/stream") {
        model.newNote(folder: folder)
        pageID = UUID()
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, loaded else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await action() } catch { message = error.localizedDescription }
        }
    }

    private func leavePage(refreshLibrary: Bool = true) async throws {
        stopMic()
        try await importAudio()
        guard await model.close(refreshLibrary: refreshLibrary) else { throw CaptureFailure.message(model.error ?? "Could not save the current note.") }
    }

    private func syncAction(_ action: () async throws -> Void) async throws {
        stopMic()
        try await importAudio()
        guard await model.flush() else { throw CaptureFailure.message(model.error ?? "Could not save the current note.") }
        do { try await action() }
        catch { await model.refreshAfterSync(); throw error }
        await model.refreshAfterSync()
    }

    private func toggleMic() async throws {
        if microphone.recording || hasAudio {
            stopMic()
            try await importAudio()
        } else {
            try await microphone.start(at: recordingURL)
            hasAudio = FileManager.default.fileExists(atPath: recordingURL.path)
        }
    }

    private func stopMic() {
        microphone.stop()
        hasAudio = FileManager.default.fileExists(atPath: recordingURL.path)
    }

    private func importAudio() async throws {
        guard hasAudio else { return }
        let options = ["mime_type": "audio/mp4", "folder_path": model.draft?.folder ?? "_system/stream"]
        let json = try JSONEncoder().encode(options)
        _ = try await saveAudioRecordingFromFile(sourcePath: recordingURL.path, argsJson: String(decoding: json, as: UTF8.self))
        try FileManager.default.removeItem(at: recordingURL)
        hasAudio = false
    }
}
