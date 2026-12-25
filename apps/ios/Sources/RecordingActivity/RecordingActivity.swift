// The recording card on the Lock Screen and in the Dynamic Island: its data, its
// Stop button and the calls that show and end it (`RecordingWidget` draws it).
// Compiled into each app and its widget extension: ActivityKit matches the
// attributes by type, and a LiveActivityIntent runs in the app's process.

import ActivityKit
import AppIntents
import Foundation

/// The Lock Screen and Dynamic Island card while a take records, like Voice Memos.
struct RecordingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// The timer on the card counts up from here.
        var started: Date
    }
    /// The app's name, under "Recording".
    var title: String
    /// A call with the AI (`AICall`) rather than a take: the card says so.
    var call: Bool? = nil
}

/// The card's Stop button. It runs in the app, which still holds the take
/// (the `audio` background mode keeps it alive while recording). Also an
/// audio recording intent: on a locked phone iOS asks to unlock before other
/// Lock Screen buttons run, even with `.alwaysAllowed`.
struct StopRecordingIntent: LiveActivityIntent, AudioRecordingIntent {
    static let title: LocalizedStringResource = "Stop recording"
    static let stopRequested = Notification.Name("TypeStopRecordingRequested")

    func perform() async throws -> some IntentResult {
        await MainActor.run { NotificationCenter.default.post(name: Self.stopRequested, object: nil) }
        return .result()
    }
}

@MainActor enum RecordingLiveActivity {
    /// Follows the microphone: a card while recording, none otherwise.
    static func show(_ recording: Bool, title: String) {
        if recording { start(title: title) } else { end() }
    }

    private static func start(title: String) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              Activity<RecordingActivityAttributes>.activities.isEmpty else { return }
        let content = ActivityContent(state: RecordingActivityAttributes.ContentState(started: .now), staleDate: nil)
        _ = try? Activity.request(attributes: RecordingActivityAttributes(title: title), content: content, pushType: nil)
    }

    /// Also clears a card left over from a run that ended without Stop.
    static func end() {
        Task {
            for activity in Activity<RecordingActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
