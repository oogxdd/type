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

    /// Shortcuts made before there was a choice have no value here and get
    /// the default: the call they always started.
    @Parameter(title: "Kind", description: "Assistant answers from the notes. Conversation is for thinking aloud.",
               default: .assistant)
    var kind: TalkToAIKind

    static var parameterSummary: some ParameterSummary { Summary("Talk to AI: \(\.$kind)") }

    @MainActor func perform() async throws -> some IntentResult {
        try await AICall.toggle(kind == .conversation ? .conversation : .assistant)
        return .result()
    }
}

/// `AICallMode` as Shortcuts shows it.
enum TalkToAIKind: String, AppEnum {
    case assistant, conversation

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Kind of call"
    static let caseDisplayRepresentations: [TalkToAIKind: DisplayRepresentation] = [
        .assistant: "Assistant", .conversation: "Conversation",
    ]
}
