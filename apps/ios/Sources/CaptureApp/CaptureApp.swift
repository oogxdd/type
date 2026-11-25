import AVFoundation
import CaptureDomain
import MobileWorkspace
import SwiftUI
import TypeCoreBindings

@main struct TypeCaptureApp: App {
    @State private var invitation: URL?
    @State private var outbox: CaptureOutbox?
    @State private var error: String?
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if let outbox { CaptureScreen(box: outbox, invitation: $invitation) }
                else if let error { ContentUnavailableView("Could not open Capture", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else { ProgressView().task { boot() } }
            }
            .onOpenURL { url in if url.scheme == "typecapture" && url.host == "sync" { invitation = url } }
            .privacySensitive()
            .overlay { if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() } }
        }
    }

    private func boot() {
        do {
            let root = URL.applicationSupportDirectory.appendingPathComponent("TypeCapture")
            let queue = try CaptureOutbox(root: root)
            try initCore(appDataDir: root.path, documentsDir: nil)
            outbox = queue
        } catch { self.error = error.localizedDescription }
    }
}

private struct CaptureScreen: View {
    @Binding var invitation: URL?
    let box: CaptureOutbox
    let delivery: DesktopConnection
    @Environment(\.scenePhase) private var phase
    @State private var text: String
    @State private var pageID: UUID
    @State private var pending = 0
    @State private var microphone = CaptureMicrophone()
    @State private var removeAudio = false
    @State private var menuOpen = false
    @State private var hasAudio: Bool
    @State private var busy = false
    @State private var error: String?

    init(box: CaptureOutbox, invitation: Binding<URL?>) {
        _invitation = invitation
        self.box = box
        delivery = DesktopConnection(root: box.root, captureOnly: true)
        _text = State(initialValue: box.current.body)
        _pageID = State(initialValue: box.current.id)
        _hasAudio = State(initialValue: box.hasRecording)
    }

    var body: some View {
        PaperWorkspace(text: Binding(get: { text }, set: { value in
            text = value
            do { try box.save(value) } catch { self.error = error.localizedDescription }
        }), menuOpen: $menuOpen, invitation: $invitation, pageID: pageID, editable: !busy,
        recording: microphone.recording, attached: hasAudio, pending: pending, connection: delivery,
        newPage: filePage, mic: microphoneTapped, sync: sync, pair: { try await delivery.pair($0) }) {
            EmptyView()
        }
        .onAppear { refreshCount() }
        .onChange(of: phase) { _, next in if next == .background { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in stop() }
        .confirmationDialog("Remove audio from this draft?", isPresented: $removeAudio) {
            Button("Remove audio", role: .destructive) {
                do {
                    try FileManager.default.removeItem(at: box.recordingURL)
                    hasAudio = false
                } catch { self.error = error.localizedDescription }
            }
        }
        .alert("Capture", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private func microphoneTapped() {
        if microphone.recording { stop() }
        else if hasAudio { removeAudio = true }
        else { Task { await record() } }
    }

    private func refreshCount() {
        do { pending = try box.pendingCount() } catch { self.error = error.localizedDescription }
    }

    private func seal() throws {
        stop()
        try box.save(text)
        if hasAudio {
            let audio = try AVAudioFile(forReading: box.recordingURL)
            guard audio.length > 0 else {
                throw CaptureFailure.message("The recording is empty. Tap Audio attached to remove it and record again.")
            }
        }
        try box.seal()
        text = box.current.body
        pageID = box.current.id
        hasAudio = box.hasRecording
        refreshCount()
    }

    private func filePage() -> Bool {
        guard !busy else { return false }
        do { try seal(); return true } catch { self.error = error.localizedDescription; return false }
    }

    private func record() async {
        guard !busy, !hasAudio else { return }
        busy = true
        defer { busy = false }
        do {
            try box.save(text)
            try await microphone.start(at: box.recordingURL)
        } catch { self.error = error.localizedDescription }
        hasAudio = box.hasRecording
    }

    private func stop() {
        microphone.stop()
        hasAudio = box.hasRecording
    }

    private func sync() async throws {
        try seal()
        defer { refreshCount() }
        try await delivery.prepare()
        try await box.deliver { page, audio in
            try await sendCapture(id: page.id.uuidString.lowercased(), createdMs: page.createdMs,
                                  body: page.body, audioPath: audio?.path)
        }
    }
}
