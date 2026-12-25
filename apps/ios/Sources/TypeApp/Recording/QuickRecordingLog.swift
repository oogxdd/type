import MobileWorkspace
import OSLog
import SwiftUI
import UIKit

/// What recording from the Lock Screen did, step by step, for finding out
/// why a take did not start on a locked phone. The last lines are kept in
/// Application Support/TypeSwift (device-local, never synced) and shown in
/// Settings → Lock Screen recording; they also go to the system log.
@MainActor enum QuickRecordingLog {
    private static var url: URL { Library.root.appendingPathComponent("lock-screen-recording.log") }
    private static let logger = Logger(subsystem: "com.digital.type.swift", category: "QuickRecording")
    private static let keep = 80

    static func add(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        let stamp = Date().formatted(.dateTime.day().month(.twoDigits).hour().minute().second().secondFraction(.fractional(3)))
        var lines = read()
        lines.append("\(stamp)  \(message)")
        try? FileManager.default.createDirectory(at: Library.root, withIntermediateDirectories: true)
        try? Data(lines.suffix(keep).joined(separator: "\n").utf8)
            .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func read() -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    static var appState: String {
        switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "in background"
        @unknown default: "unknown"
        }
    }

    /// Domain and code too: an audio session refusal is only a number.
    nonisolated static func describe(_ error: Error) -> String {
        if let failure = error as? CaptureFailure { return failure.localizedDescription }
        let ns = error as NSError
        return "\(ns.localizedDescription) [\(ns.domain) \(ns.code)]"
    }
}

struct QuickRecordingSettingsSection: View {
    var body: some View {
        Section {
            NavigationLink {
                DeviceLogView(title: "Lock Screen recording",
                              empty: "Nothing yet. Press Record audio note on the Lock Screen, then come back.",
                              read: QuickRecordingLog.read)
            } label: {
                SettingsRow("Lock Screen recording", icon: "lock", tint: .red, value: nil)
            }
        }
    }
}
