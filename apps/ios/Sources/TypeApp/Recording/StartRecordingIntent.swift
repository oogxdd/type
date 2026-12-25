import AppIntents
import Observation

/// The Home Screen widget's Record: opens Type and starts a take on a new page.
/// Runs in Type's foreground process so the regular recorder handles
/// microphone permission, the Live Activity and saving the recording.
struct StartRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Start recording"
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .foreground

    @MainActor static let request = RecordingRequest()

    @MainActor func perform() async throws -> some IntentResult {
        // The library view also reads this when mounting after a cold launch.
        Self.request.requested = true
        return .result()
    }
}

/// Set by the intent, cleared by `LibraryHome` once it starts the take.
@MainActor @Observable final class RecordingRequest {
    var requested = false
}
