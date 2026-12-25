// TypeCapture, the write-only app: write or record a page, file it, send it to
// the paired desktop. This file opens the queue and shows the one screen.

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
