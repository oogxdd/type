import AppIntents

/// Shortcuts (and so Back Tap): a voice call with an AI model that can read
/// the notes, on a locked phone, without Face ID or the passcode, like
/// `RecordAudioNoteIntent`. It never opens Type; as a Live Activity intent it
/// runs in Type's process in the background, and as an audio recording
/// intent it may start the microphone there while its Live Activity is up.
/// Run again during the call, it hangs up (`AICall`).
struct TalkToAIIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Talk to AI"
    static let description: IntentDescription? = IntentDescription(
        "Starts a voice call with the AI in Type Swift without unlocking the phone; run it again to hang up.")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .background

    @MainActor func perform() async throws -> some IntentResult {
        try await AICall.toggle()
        return .result()
    }
}
