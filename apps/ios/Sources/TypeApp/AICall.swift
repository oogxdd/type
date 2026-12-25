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
/// `end_call` from the model, an interruption (a phone call) or the time limit
/// (`AICallMode.limit`) hangs up. What was said is filed into Stream as a
/// note; `AICallRecord` keeps it on disk until then. A free conversation
/// also leaves a memory for the next one (`AICallMemory`).
@MainActor enum AICall {
    private static var call: Running?
    static var isActive: Bool { call != nil }
    /// The face on screen (`AICallScreen`), which reads the model's speech
    /// while the app is open.
    static var face: AvatarFace? {
        didSet { call?.audio.attach(face) }
    }
    /// How long before the limit the model hears of it.
    private static let warning: Duration = .seconds(7 * 60)

    @MainActor private final class Running {
        let model: AICallModel
        let provider: any AICallProvider
        let audio: AICallAudio
        let record: AICallRecord
        let opening: String?
        var ending = false

        init(model: AICallModel, provider: any AICallProvider, audio: AICallAudio, mode: AICallMode, opening: String?) {
            self.opening = opening
            record = AICallRecord(mode: mode, model: model.title)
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
        // A call that a crash or an empty battery cut off.
        guard !AICallRecord.leftovers.isEmpty else { return }
        Task {
            let grace = BackgroundGrace("File AI call")
            defer { grace.end() }
            guard (try? Library.open()) != nil else { return }
            await filed(AICallFiling.recover())
        }
    }

    /// The Shortcut: call, or hang up the call in progress.
    static func toggle(_ mode: AICallMode) async throws {
        if isActive { return hangUp("pressed again") }
        try await start(mode)
    }

    /// `mode`: nil for the one chosen in Settings.
    static func start(_ mode: AICallMode? = nil) async throws {
        let mode = mode ?? .saved
        AICallLog.add("Call pressed (Type \(QuickRecordingLog.appState)), \(mode.rawValue)")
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
        let running = Running(model: model, provider: provider, audio: audio, mode: mode,
                              opening: mode == .conversation ? AICallMode.takeOpening() : nil)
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
            running.record.discard()
            if call === running { clear() }
            throw error
        }
        guard call === running, !running.ending else { // Hung up while starting.
            audio.stop()
            RecordingLiveActivity.end()
            running.record.discard()
            if call === running { clear() }
            return
        }
        Task { await run(running) }
    }

    private static func run(_ running: Running) async {
        let record = running.record
        // First what an earlier call left: this one may go on from it.
        if !AICallRecord.leftovers.isEmpty {
            let earlier = await AICallFiling.recover()
            Task { await filed(earlier) } // Syncs: the call does not wait for that.
        }
        AICallIndex.prepare()
        let notes = try? await AICallNotes.open()
        let context = AICallContext.load(record.mode, opening: running.opening, notes: notes)
        record.begin(profile: notes?.profile, memory: AICallMemory(notes?.projected(AICallMemory.path)?.text ?? ""),
                     opening: context.talk?.chosen?.name)
        AICallLog.add("Context: profile \(context.profile.count), review \(context.review.count), memory "
                      + "\(context.talk?.memory.count ?? 0), last \(context.talk?.last.count ?? 0) characters, "
                      + "\(context.talk?.openings.count ?? 0) openings")
        let audio = running.audio
        let transcript = record.transcript
        let hooks = AICallHooks(
            play: { audio.play($0) },
            flush: { audio.flush() },
            heard: { transcript.add($0, $1) },
            tool: { await AICallTools.run($0, $1) },
            log: { message in Task { @MainActor in AICallLog.add(AICallRecord.redacted(message)) } })
        let timeout = Task {
            let limit = record.mode.limit
            if record.mode == .conversation {
                try await Task.sleep(for: limit - warning)
                if let provider = running.provider as? any AICallTellable { provider.tell(AICallTalkPrompt.nearLimit) }
                else { record.tellLater(AICallTalkPrompt.nearLimit) }
                try await Task.sleep(for: warning)
            } else {
                try await Task.sleep(for: limit)
            }
            await audio.waitUntilQuiet(limit: .seconds(15))
            // Ended meanwhile: `hangUp` would end the next call.
            guard !Task.isCancelled, call === running else { return }
            hangUp("\(limit.components.seconds / 60) minutes")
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

    /// `change_voice`: saved for this model, and used at once where the
    /// vendor allows it.
    static func changeVoice(name: String, speed: Double?, style: String?) -> [String: String] {
        guard let running = call else { return ["error": "Звонка нет"] }
        return running.model.change(running.provider, name: name, speed: speed, style: style) { AICallLog.add($0) }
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
        await filed(AICallFiling.file(running.record.close()))
    }

    /// The library shows the notes a filed call changed, and syncs them.
    private static func filed(_ result: AICallFiling.Result) async {
        result.log.forEach { AICallLog.add($0) }
        guard !result.paths.isEmpty, let library = try? Library.open() else { return }
        for path in result.paths { library.model.noteChanged(path) }
        await QuickRecording.sync(library.sync)
    }
}

/// For Settings' Call / Hang Up.
@Observable @MainActor final class AICallStatus {
    static let shared = AICallStatus()
    var active = false
}
