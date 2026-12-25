import AppIntents

/// Lock Screen and Control Center control, Lock Screen widget, Action Button
/// and Shortcuts: start an audio note on a locked phone, without Face ID or
/// the passcode. It never opens Type (opening an app is what asks to
/// unlock); being a Live Activity intent, it runs in Type's process in the
/// background, and as an audio recording intent it may start the microphone
/// there while the Live Activity it starts is up. Pressed again while it
/// records, it stops and files the take into Stream, as the card's Stop does
/// (`QuickRecording`): no unlocking either way.
///
/// Compiled into the widget extension too, which only needs the type: the
/// system performs it in the app.
struct RecordAudioNoteIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Record audio note"
    static let description: IntentDescription? = IntentDescription(
        "Starts an audio note in Type Swift without unlocking the phone; run it again to stop and save it.")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .background

    @MainActor func perform() async throws -> some IntentResult {
        #if !TYPE_WIDGET_EXTENSION
        try await QuickRecording.toggle()
        #endif
        return .result()
    }
}
