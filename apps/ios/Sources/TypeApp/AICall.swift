import ActivityKit
import AVFoundation
import MobileWorkspace
import Observation
import os
import TypeCoreBindings
import UIKit

/// A voice call with an AI model that can read the notes, started by
/// `TalkToAIIntent` (a Shortcut on Back Tap) on a locked phone, or from
/// Settings → AI call. Like a Lock Screen take: an audio recording intent
/// starts the Live Activity card, then the microphone, in the background.
/// The model hears the call and speaks (speech-to-speech, no separate
/// transcription or voice); `AICallTools` read the notes on this phone.
///
/// The second press of the Shortcut, the card's Stop (which asks to unlock),
/// `end_call` from the model, an interruption (a phone call) or the 30-minute
/// limit hangs up. What was said is filed into Stream as a note.
@MainActor enum AICall {
    private static var call: Running?
    static var isActive: Bool { call != nil }
    /// The face on screen (`AICallScreen`), which reads the model's speech
    /// while the app is open.
    static var face: AvatarFace? {
        didSet { call?.audio.attach(face) }
    }
    /// A call that runs away from its owner still ends.
    private static let limit: Duration = .seconds(30 * 60)

    @MainActor private final class Running {
        let model: AICallModel
        let provider: AICallProvider
        let audio: AICallAudio
        let transcript = AICallTranscript()
        let started = Date.now
        var ending = false

        init(model: AICallModel, provider: AICallProvider, audio: AICallAudio) {
            self.model = model
            self.provider = provider
            self.audio = audio
        }
    }

    /// At launch: the card's Stop and interruptions reach a call that runs
    /// with no window open.
    static func listen() {
        let center = NotificationCenter.default
        center.addObserver(forName: StopRecordingIntent.stopRequested, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if isActive { hangUp("Stop on the card") } }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let began = CaptureMicrophone.interruptionBegan(note)
            MainActor.assumeIsolated { if began, isActive { hangUp("interrupted") } }
        }
    }

    /// The Shortcut: call, or hang up the call in progress.
    static func toggle() async throws {
        if isActive { return hangUp("pressed again") }
        try await start()
    }

    static func start() async throws {
        AICallLog.add("Call pressed (Type \(QuickRecordingLog.appState))")
        guard call == nil else { return AICallLog.add("Already in a call") }
        guard !QuickRecording.isActive, !Library.microphone.recording else {
            AICallLog.add("A recording is running")
            throw CaptureFailure.message("Stop the recording first.")
        }
        // In the background iOS cannot ask for the microphone.
        guard AVAudioApplication.shared.recordPermission == .granted else {
            AICallLog.add("No microphone permission")
            throw CaptureFailure.message("Open Type Swift once and allow the microphone.")
        }
        let model = AICallModel.current
        guard let key = AICallKeys.read(model.vendor) else {
            AICallLog.add("No \(model.vendor.name) key")
            throw CaptureFailure.message("Add a \(model.vendor.name) key in Type Swift → Settings → AI call.")
        }
        var brain = ""
        if model == .gptLive, GPTLiveBackend.current == .chatGPT {
            guard ChatGPTAccount.saved?.canUsePlan == true else {
                AICallLog.add("Not signed in with ChatGPT")
                throw CaptureFailure.message("Sign in with ChatGPT in Type Swift → Settings → AI call.")
            }
            guard let slug = GPTLiveBackend.chatGPTModel else {
                AICallLog.add("No ChatGPT model chosen")
                throw CaptureFailure.message("Choose the ChatGPT model in Type Swift → Settings → AI call.")
            }
            brain = ", brain \(slug) on the ChatGPT plan"
        }
        _ = try Library.open() // The core reads the notes and files the transcript.
        let provider = model.provider(key: key)
        let audio = AICallAudio(inputRate: provider.inputRate, outputRate: provider.outputRate) { message in
            Task { @MainActor in AICallLog.add(message) }
        }
        audio.attach(face)
        let running = Running(model: model, provider: provider, audio: audio)
        call = running // Before any wait: a second press meanwhile hangs up.
        AICallStatus.shared.active = true
        do {
            for stale in Activity<RecordingActivityAttributes>.activities {
                await stale.end(nil, dismissalPolicy: .immediate)
            }
            // The card comes first: iOS lets an audio recording intent start
            // the microphone in the background only while its card is up.
            try startCard()
            AICallLog.add("Live Activity started, calling \(model.title)\(brain)")
            audio.onCapture = { [provider] pcm in provider.send(audio: pcm) }
            try audio.start(inBackground: UIApplication.shared.applicationState == .background)
        } catch {
            AICallLog.add("Could not start: \(QuickRecordingLog.describe(error))")
            audio.stop()
            RecordingLiveActivity.end()
            if call === running { clear() }
            throw error
        }
        guard call === running, !running.ending else { // Hung up while starting.
            audio.stop()
            RecordingLiveActivity.end()
            if call === running { clear() }
            return
        }
        Task { await run(running) }
    }

    private static func run(_ running: Running) async {
        AICallIndex.prepare()
        let context = await AICallContext.load()
        AICallLog.add("Context: profile \(context.profile.count), review \(context.review.count) characters")
        let audio = running.audio
        let transcript = running.transcript
        let hooks = AICallHooks(
            play: { audio.play($0) },
            flush: { audio.flush() },
            heard: { transcript.add($0, $1) },
            tool: { await AICallTools.run($0, $1) },
            log: { message in Task { @MainActor in AICallLog.add(message) } })
        let timeout = Task {
            try await Task.sleep(for: limit)
            hangUp("30 minutes")
        }
        do {
            try await running.provider.run(context: context, hooks: hooks)
            AICallLog.add("Call over")
        } catch {
            AICallLog.add("Call failed: \(QuickRecordingLog.describe(error))")
        }
        timeout.cancel()
        await finish(running)
    }

    /// The card while the call lasts: the recording card, worded for a call.
    private static func startCard() throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            throw CaptureFailure.message("Live Activities are off for Type Swift in iOS Settings.")
        }
        let content = ActivityContent(state: RecordingActivityAttributes.ContentState(started: .now), staleDate: nil)
        _ = try Activity.request(attributes: RecordingActivityAttributes(title: "AI call", call: true),
                                 content: content, pushType: nil)
    }

    static func hangUp(_ why: String) {
        guard let running = call, !running.ending else { return }
        running.ending = true
        AICallLog.add("Hang up (\(why))")
        running.audio.stop()
        running.provider.close()
    }

    /// `end_call`: after the goodbye has played.
    static func endSoon() async {
        guard let running = call, !running.ending else { return }
        AICallLog.add("The model ends the call")
        try? await Task.sleep(for: .seconds(1.5))
        await running.audio.waitUntilQuiet(limit: .seconds(10))
        hangUp("the model said goodbye")
    }

    private static func clear() {
        call = nil
        AICallStatus.shared.active = false
    }

    private static func finish(_ running: Running) async {
        let grace = BackgroundGrace("Save AI call")
        defer { grace.end() }
        running.ending = true
        running.audio.stop()
        RecordingLiveActivity.end()
        if call === running { clear() }
        AICallIndex.forget()
        await file(running)
    }

    /// What was said, as a note in Stream.
    private static func file(_ running: Running) async {
        let turns = running.transcript.turns
        guard !turns.isEmpty else { return AICallLog.add("Nothing said: no note") }
        let minutes = max(1, Int(Date.now.timeIntervalSince(running.started) / 60 + 0.5))
        let when = running.started.formatted(.dateTime.day().month(.wide).year().hour().minute()
            .locale(Locale(identifier: "ru_RU")))
        var body = "Разговор с ИИ (\(running.model.title)), \(when), \(minutes) мин\n"
        for turn in turns {
            body += "\n\(turn.speaker == .caller ? "Я" : "ИИ"): \(turn.text)\n"
        }
        do {
            struct Args: Encodable { let folder_path: String; let content: String }
            struct Created: Decodable { let path: String }
            let args = String(decoding: try JSONEncoder().encode(Args(folder_path: "_system/stream", content: body)),
                              as: UTF8.self)
            let path = try JSONDecoder().decode(Created.self, from: Data(try await createNote(argsJson: args).utf8)).path
            AICallLog.add("Transcript filed into Stream (\(turns.count) turns)")
            if let library = try? Library.open() {
                library.model.noteChanged(path)
                await QuickRecording.sync(library.sync)
            }
        } catch {
            AICallLog.add("Could not file the transcript: \(QuickRecordingLog.describe(error))")
        }
    }
}

/// For Settings' Call / Hang Up.
@Observable @MainActor final class AICallStatus {
    static let shared = AICallStatus()
    var active = false
}

/// Who said what, merged into turns as the fragments arrive.
final class AICallTranscript: @unchecked Sendable {
    struct Turn {
        let speaker: AICallSpeaker
        var text: String
    }

    private let lock = OSAllocatedUnfairLock(initialState: [Turn]())

    func add(_ speaker: AICallSpeaker, _ fragment: String) {
        guard !fragment.isEmpty else { return }
        lock.withLock { turns in
            if turns.last?.speaker == speaker { turns[turns.count - 1].text += fragment }
            else { turns.append(Turn(speaker: speaker, text: fragment)) }
        }
    }

    var turns: [Turn] {
        lock.withLock { $0 }.compactMap { turn in
            let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : Turn(speaker: turn.speaker, text: text)
        }
    }

    /// The last turns as "Я:/ИИ:" lines, at most `limit` characters.
    func text(limit: Int) -> String {
        var lines: [String] = []
        var count = 0
        for turn in turns.reversed() {
            let line = "\(turn.speaker == .caller ? "Я" : "ИИ"): \(turn.text)"
            count += line.count + 1
            if count > limit, !lines.isEmpty { break }
            lines.append(line)
        }
        return lines.reversed().joined(separator: "\n")
    }
}
