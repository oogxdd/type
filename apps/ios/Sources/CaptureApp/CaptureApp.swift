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
                else { ProgressView().task { await boot() } }
            }
            .onOpenURL { url in if url.scheme == "typecapture" && url.host == "sync" { invitation = url } }
            .privacySensitive()
            .overlay { if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() } }
            // Typing is written shortly after each keystroke; leaving the
            // foreground writes the page now. A failure leaves it unsaved, to
            // be written with the next keystroke or filing.
            .onChange(of: phase) { _, phase in if phase != .active { try? outbox?.flush() } }
        }
    }

    private func boot() async {
        do {
            let root = URL.applicationSupportDirectory.appendingPathComponent("TypeCapture")
            let queue = try CaptureOutbox(root: root)
            try initCore(appDataDir: root.path, documentsDir: nil)
            // A take cut off by a crash, force quit or dead battery becomes
            // the open page's recording again.
            RecordingLiveActivity.end()
            await RecordingJournal.recover(at: queue.recordingURL)
            outbox = queue
        } catch { self.error = error.localizedDescription }
    }
}

private struct CaptureScreen: View {
    @Binding var invitation: URL?
    let box: CaptureOutbox
    let delivery: DesktopConnection
    @State private var text: String
    @State private var pageID: UUID
    @State private var pending = 0
    @State private var hasPrevious = false
    @State private var hasNext = false
    @State private var microphone = CaptureMicrophone()
    @State private var unreadableAudio = false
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
            // In memory now; the page file follows off the main thread.
            do { try box.edit(value) } catch { self.error = error.localizedDescription }
        }), menuOpen: $menuOpen, invitation: $invitation, pageID: pageID, editable: !busy,
        microphone: microphone, attached: hasAudio, pending: pending, connection: delivery,
        newPage: filePage, mic: microphoneTapped, sync: sync, pair: { try await delivery.pair($0) },
        previousPage: { await browse(forward: false) }, hasPrevious: hasPrevious,
        nextPage: { await browse(forward: true) }, hasNext: hasNext, audio: hasAudio ? box.recordingURL : nil,
        viewing: box.current.wasQueued, date: box.current.created,
        notes: listedPages, openNote: openListed) {
            EmptyView()
        }
        .onAppear { refreshCount() }
        // Recording goes on in the background and on the Lock Screen (the
        // `audio` background mode); a call or another app's audio stops it.
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if CaptureMicrophone.interruptionBegan(notification) { microphone.stop() }
        }
        .onChange(of: microphone.recording) { _, recording in RecordingLiveActivity.show(recording, title: "Type Capture") }
        // Stop on the Lock Screen card files the take like the button does.
        .onReceive(NotificationCenter.default.publisher(for: StopRecordingIntent.stopRequested)) { _ in
            if microphone.recording { microphoneTapped() }
        }
        .alert("Capture", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            if unreadableAudio {
                Button("Discard unusable audio", role: .destructive) {
                    do {
                        try FileManager.default.removeItem(at: box.recordingURL)
                        hasAudio = false
                        unreadableAudio = false
                    } catch { self.error = error.localizedDescription }
                }
            }
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private func microphoneTapped() {
        if microphone.recording {
            let stopping = microphone.stop()
            // The page is about to be filed: no player while the file closes.
            hasAudio = false
            Task { await stopping?.value; fileStoppedTake() }
            return
        }
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false; hasAudio = box.hasRecording }
            do {
                try await microphone.start {
                    // A finished take files its page (with the text typed so
                    // far); the new take starts on the next blank page.
                    // Saving also recreates the draft folder that sealing moved.
                    if box.hasRecording { try sealClosedPage(); try box.save(box.current.body) }
                    else { try box.save(text) }
                    return box.recordingURL
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    /// Stop files the page with its take (and any text) and the blank next
    /// page replaces it at once, without the filing transition, like React
    /// Native, where every recording became its own note. Background and
    /// interruption stops leave the page as it was.
    private func fileStoppedTake() {
        guard !busy, box.hasRecording else { hasAudio = box.hasRecording; return }
        do { try sealClosedPage() } catch {
            hasAudio = box.hasRecording
            self.error = error.localizedDescription
        }
    }

    private func refreshCount() {
        do {
            pending = try box.pendingCount()
            hasPrevious = try box.hasPrevious()
            hasNext = try box.hasNext()
        } catch { self.error = error.localizedDescription }
    }

    private func sealClosedPage() throws {
        try saveCheckingAudio()
        try box.seal()
        showCurrent()
    }

    private func saveCheckingAudio() throws {
        try box.save(text)
        if box.hasRecording {
            guard let audio = try? AVAudioFile(forReading: box.recordingURL), audio.length > 0 else {
                unreadableAudio = true
                throw CaptureFailure.message("This recording cannot be read. Your text is still saved.")
            }
        }
    }

    /// The phone's queue and the open page (if it holds anything), newest first.
    private func listedPages() -> [NoteListItem] {
        func item(_ page: CapturePage, body: String, audio: Bool, current: Bool) -> NoteListItem {
            let lines = NoteListItem.lines(of: body)
            return NoteListItem(id: page.id.uuidString, title: lines.title ?? (audio ? "Audio note" : "Empty page"),
                                detail: lines.detail, date: page.created, audio: audio, current: current)
        }
        var pages = ((try? box.queuedPages()) ?? []).map { item($0.page, body: $0.page.body, audio: $0.hasAudio, current: false) }
        if box.current.wasQueued || hasAudio || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pages.append(item(box.current, body: text, audio: hasAudio, current: true))
        }
        return pages.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// A page picked in the menu comes back to the editor; this one is queued.
    private func openListed(_ id: String) async -> Bool {
        guard !busy, let uuid = UUID(uuidString: id) else { return false }
        busy = true
        defer { busy = false }
        await microphone.stop()?.value
        do {
            try saveCheckingAudio()
            let opened = try box.reopen(id: uuid)
            showCurrent()
            return opened
        } catch { self.error = error.localizedDescription; return false }
    }

    private func showCurrent() {
        text = box.current.body
        pageID = box.current.id
        hasAudio = box.hasRecording
        refreshCount()
    }

    /// Pull down (or a short pull up while browsing back): the queued page
    /// before (after) this one comes back to the editor, and this page is
    /// queued in its place. Pages already sent are gone.
    private func browse(forward: Bool) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        await microphone.stop()?.value
        do {
            try saveCheckingAudio()
            let opened = try forward ? box.reopenNext() : box.reopenPrevious()
            showCurrent()
            return opened
        } catch { self.error = error.localizedDescription; return false }
    }

    private func filePage() async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        await microphone.stop()?.value
        do { try sealClosedPage(); return true } catch { self.error = error.localizedDescription; return false }
    }

    private func sync() async throws {
        await microphone.stop()?.value
        try sealClosedPage()
        defer { refreshCount() }
        try await delivery.prepare()
        try await box.deliver { page, audio in
            try await sendCapture(id: page.id.uuidString.lowercased(), createdMs: page.createdMs,
                                  body: page.body, audioPath: audio?.path)
        }
    }
}
