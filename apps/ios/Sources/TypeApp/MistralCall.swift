import AVFoundation
import Foundation
import os

// MARK: - Mistral

/// Mistral has no speech-to-speech model, and its Voice Agents need a WebRTC
/// package, so this is a cascade run from the phone: Voxtral Realtime hears
/// and says when a turn is over, Mistral Small answers and calls the tools,
/// Voxtral TTS speaks it sentence by sentence. This class keeps the hearing
/// connected; `MistralTalk` holds the conversation.
/// docs/ai-call/mistral.md has the protocol notes.
final class MistralCall: AICallProvider, @unchecked Sendable {
    /// Only the first two are Russian; the others read Russian with an accent.
    static let voices = [
        AICallVoice(id: "voice_3132", name: "Tatiana", detail: "женский, русский"),
        AICallVoice(id: "voice_3156", name: "Dmitri", detail: "мужской, русский"),
        AICallVoice(id: "voice_3140", name: "Taras", detail: "мужской, украинский"),
        AICallVoice(id: "voice_447", name: "Margaret", detail: "женский, английский (США)"),
        AICallVoice(id: "voice_3150", name: "James", detail: "мужской, английский (США)"),
        AICallVoice(id: "voice_1787", name: "Mary", detail: "женский, английский (Британия)"),
        AICallVoice(id: "voice_1788", name: "David", detail: "мужской, английский (Британия)"),
    ]
    /// Pace and emotion tags exist, but Mistral does not name Russian among
    /// their languages, and free style instructions are not available yet.
    static let controls = AICallVoiceControls(midCall: true, cloning: AICallCloning(
        advice: "10–25 s of one person speaking Russian, clearly and with some life, no noise or music (only the "
            + "first 25 s are used; Mistral's voices are preview models, and its terms let it train on what they get)",
        formats: ["m4a", "mp3", "wav", "aac", "aiff", "aif", "caf", "flac"], maxBytes: 200 << 20))
    let inputRate = 16_000.0
    let outputRate = 24_000.0

    /// A session has one 64K-token context for all its audio (about 85
    /// minutes if a token is 80 ms, as in the open model): a new one before that.
    private static let renewal: Duration = .seconds(25 * 60)

    private struct State {
        var link = AICallLink()
        /// The first session was ready: from now on audio is kept over a gap.
        var begun = false
        var backlog = Data()
        var voice: String
        /// The conversation cannot go on (no credit, no voice).
        var failure: AICallFailure?
    }

    private let key: String
    private let state: OSAllocatedUnfairLock<State>

    init(key: String, model: String, voice: AICallVoiceChoice) {
        self.key = key
        state = OSAllocatedUnfairLock(initialState: State(voice: Self.id(voice)))
    }

    private static func id(_ voice: AICallVoiceChoice) -> String { voice.voice.isEmpty ? voices[0].id : voice.voice }

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        let talk = MistralTalk(key: key, context: context, hooks: hooks,
                               voice: { [state] in state.withLock { $0.voice } },
                               fail: { [weak self] failure in
                                   self?.state.withLock { $0.failure = failure }
                                   self?.close()
                               })
        var lost = 0
        while true {
            var ready = false
            do {
                try await listen(patient: context.patient, talk: talk, hooks: hooks) { ready = true }
                break
            } catch {
                let (closing, begun) = state.withLock { state in
                    state.link.ready = false
                    return (state.link.closing, state.begun)
                }
                if closing { break }
                lost = ready ? 1 : lost + 1
                let failure = MistralAPI.readable(error)
                // Not even one session, or the key stopped working: say why.
                if !begun || failure.fatal || lost > 10 {
                    await talk.end()
                    throw AICallFailure(message: failure.message)
                }
                hooks.log("Hearing lost (\(failure.message)), reconnecting")
                try? await Task.sleep(for: .milliseconds(min(300 * lost * lost, 4_000)))
            }
        }
        await talk.end()
        if let failure = state.withLock({ $0.failure }) { throw failure }
    }

    /// One transcription session; returns when hung up, throws when lost.
    private func listen(patient: Bool, talk: MistralTalk, hooks: AICallHooks, ready: () -> Void) async throws {
        let socket = AICallSocket(MistralAPI.request(
            "wss://api.mistral.ai/v1/audio/transcriptions/realtime?model=\(MistralAPI.hearing)", key: key), log: hooks.log)
        if state.withLock({ state -> Bool in
            state.link.socket = socket
            return state.link.closing
        }) { return socket.close() }
        defer { socket.close() }
        let opened = ContinuousClock.now
        while true {
            let event: [String: Any]
            do { event = try await socket.receive() } catch { throw socket.failure(error) }
            switch jsonString(event["type"]) {
            case "session.created":
                socket.send(["type": "session.update", "session": [
                    "audio_format": ["encoding": "pcm_s16le", "sample_rate": Int(inputRate)],
                    "target_streaming_delay_ms": 480,
                    "languages": ["ru", "en"],
                    "turn_detection": Self.turns(patient: patient),
                ] as [String: Any]])
            case "session.updated":
                ready()
                let first = state.withLock { state -> Bool in
                    // What he said while the connection was down goes first.
                    var rest = state.backlog[...]
                    state.backlog = Data()
                    while !rest.isEmpty {
                        Self.append(Data(rest.prefix(32_000)), to: socket)
                        rest = rest.dropFirst(32_000)
                    }
                    state.link.ready = true
                    defer { state.begun = true }
                    return !state.begun
                }
                hooks.log(first ? "Session started" : "Hearing again")
                if first { await talk.greet() } else { await talk.hearsAgain() }
            case "turn.start": await talk.callerStarts()
            case "transcription.text.delta": await talk.callerSays(jsonString(event["text"]) ?? "")
            case "turn.eager_end": await talk.callerPauses()
            case "turn.end":
                // The last words are still on their way: ask for them now.
                socket.send(["type": "input_audio.flush_now"])
                await talk.callerStops()
            case "transcription.flush_done", "transcription.done":
                await talk.callerDone()
                // He has just finished: the quietest moment there is.
                if .now - opened > Self.renewal { throw AICallFailure(message: "renewed for a long call") }
            case "error":
                let error = event["error"] as? [String: Any]
                let message = MistralAPI.text(error?["message"]) ?? "\(event)"
                hooks.log("Hearing error \(error?["code"] ?? ""): \(message)")
                if !state.withLock({ $0.link.ready }) { throw AICallFailure(message: message) }
            default: break
            }
        }
    }

    /// The model judges by meaning whether he has finished. Patient: it must
    /// be surer, after a longer pause, and an unfinished thought may hang for
    /// ten seconds. {} is Mistral's default (0.5 s, at most 3 s).
    private static func turns(patient: Bool) -> [String: Any] {
        patient ? ["start_threshold": 0.5, "eager_end_threshold": 0.4, "end_threshold": 0.2,
                   "min_silence_ms": 1_800, "end_timeout_ms": 10_000] : [:]
    }

    func send(audio: Data) {
        let socket = state.withLock { state -> AICallSocket? in
            guard !state.link.closing else { return nil }
            if state.link.ready { return state.link.socket }
            if state.begun { state.backlog = Data((state.backlog + audio).suffix(20 * 32_000)) } // 20 s
            return nil
        }
        if let socket { Self.append(audio, to: socket) }
    }

    private static func append(_ audio: Data, to socket: AICallSocket) {
        socket.send(text: #"{"type":"input_audio.append","audio":""# + base64Audio(audio) + #""}"#)
    }

    /// The next sentence is spoken with it.
    func change(_ voice: AICallVoiceChoice) -> Bool {
        state.withLock { $0.voice = Self.id(voice) }
        return true
    }

    func close() {
        let socket = state.withLock { state -> AICallSocket? in
            state.link.closing = true
            return state.link.socket
        }
        socket?.close()
    }

    /// Saved in the account by Mistral ("instant" cloning, no training);
    /// calls then use it by its ID like any preset.
    static func cloneVoice(key: String, name: String, recording: URL) async throws -> AICallVoice {
        struct Made: Decodable { let id: String; let name: String }
        var request = MistralAPI.request("https://api.mistral.ai/v1/audio/voices", key: key)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": String(name.prefix(128)),
            "sample_audio": try sample(of: recording).base64EncodedString(),
            "sample_filename": "voice.wav",
            // Mistral does not find the language out by itself.
            "languages": ["ru"],
            // Once deleted, erased after a day rather than after thirty.
            "retention_notice": 1,
        ] as [String: Any])
        let made = try JSONDecoder().decode(Made.self, from: try await MistralAPI.data(for: request))
        return AICallVoice(id: made.id, name: made.name, detail: "свой", cloned: true)
    }

    static func deleteVoice(key: String, id: String) async throws {
        var request = MistralAPI.request("https://api.mistral.ai/v1/audio/voices/\(id)", key: key)
        request.httpMethod = "DELETE"
        _ = try await MistralAPI.data(for: request, gone: true)
    }

    /// The first 25 s of speech as a WAV file: Mistral takes only WAV and MP3
    /// of at most 30 s, and a phone records M4A of any length.
    private static func sample(of recording: URL) throws -> Data {
        let rate = 24_000
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: recording) } catch {
            throw AICallFailure(message: "This file cannot be read as sound.")
        }
        let source = file.processingFormat
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 1, interleaved: true)!
        // A minute: the recording may begin with silence.
        let frames = AVAudioFrameCount(min(Double(file.length), source.sampleRate * 60))
        guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity:
                AVAudioFrameCount(Double(frames) * Double(rate) / source.sampleRate) + 4_096),
              let converter = AVAudioConverter(from: source, to: format) else {
            throw AICallFailure(message: "This file cannot be read as sound.")
        }
        converter.downmix = true
        try file.read(into: input, frameCount: frames)
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let read = input
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : read
        }
        if let failure { throw failure }
        let all = UnsafeBufferPointer(start: output.int16ChannelData![0], count: Int(output.frameLength))
        let loudest = all.reduce(0) { max($0, abs(Int($1))) }
        let begin = max(0, (all.firstIndex { abs(Int($0)) * 10 > loudest } ?? 0) - rate / 10)
        let speech = all[begin...].prefix(25 * rate)
        guard loudest > 300, speech.count >= 3 * rate else {
            throw AICallFailure(message: "The recording needs at least 3 seconds of speech, better 10–25.")
        }
        var wav = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(Data("RIFF".utf8)); put(UInt32(36 + speech.count * 2)); wav.append(Data("WAVEfmt ".utf8))
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        wav.append(Data("data".utf8)); put(UInt32(speech.count * 2))
        speech.forEach { put($0) }
        return wav
    }

    /// Presets and the account's own voices: Russian presets, then his own.
    static func loadVoices(key: String) async throws -> [AICallVoice] {
        struct Page: Decodable { let data: [Voice]; let next_page_token: String? }
        struct Voice: Decodable {
            let id: String, name: String, slug: String?, languages: [String]?, gender: String?, type: String
        }
        var found: [Voice] = []
        var token: String?
        repeat {
            var parts = URLComponents(string: "https://api.mistral.ai/v2/audio/voices")!
            parts.queryItems = [URLQueryItem(name: "page_size", value: "100")]
                + (token.map { [URLQueryItem(name: "page_token", value: $0)] } ?? [])
            let page = try JSONDecoder().decode(Page.self, from: try await MistralAPI.data(
                for: MistralAPI.request(parts.string!, key: key)))
            found += page.data
            token = page.next_page_token
        } while token != nil && found.count < 1_000
        func rank(_ voice: Voice) -> Int {
            if voice.type == "custom" { return 1 }
            return voice.languages?.contains { $0.hasPrefix("ru") } == true ? 0 : 2
        }
        let russian = Locale(identifier: "ru_RU")
        return (0...2).flatMap { place in found.filter { rank($0) == place } }.map { voice in
            let gender = ["female": "женский", "male": "мужской"][voice.gender?.lowercased() ?? ""]
            let languages = (voice.languages ?? []).compactMap { russian.localizedString(forIdentifier: $0) }
            return AICallVoice(id: voice.slug ?? voice.id, name: voice.name,
                               detail: ([gender, voice.type == "custom" ? "свой" : nil].compactMap { $0 } + languages)
                                   .joined(separator: ", "),
                               cloned: voice.type == "custom" ? true : nil)
        }
    }
}

// MARK: - Requests and errors

private enum MistralAPI {
    static let hearing = "voxtral-mini-transcribe-realtime-3-1"
    static let speaking = "voxtral-mini-tts-3-1"
    /// The newest Mistral model that can answer without reasoning first:
    /// Large 4 always reasons, and so, it seems, does Mistral 5.
    static let thinking = "mistral-small-2603"

    struct Trouble: Error {
        let message: String
        /// Trying again will not help.
        let fatal: Bool
    }

    static func request(_ address: String, key: String) -> URLRequest {
        var request = URLRequest(url: AICallServer.url(address))
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// `gone`: a missing thing is as good as done.
    static func data(for request: URLRequest, gone: Bool = false) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) || (gone && status == 404) else {
            throw AICallFailure(message: trouble(status, String(decoding: data, as: UTF8.self)).message)
        }
        return data
    }

    static func trouble(_ status: Int, _ body: String) -> Trouble {
        let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        let said = text(json?["message"]) ?? text(json?["detail"]) ?? String(body.prefix(200))
        return switch status {
        case 401: Trouble(message: "Mistral refused the API key (401).", fatal: true)
        case 402: Trouble(message: "No Mistral credit (402): \(said)", fatal: true)
        case 403: Trouble(message: "This Mistral account has no access to the model (403). \(said)", fatal: true)
        case 429, 500...: Trouble(message: "Mistral is busy (\(status)): \(said)", fatal: false)
        default: Trouble(message: "Mistral error \(status): \(said)", fatal: true)
        }
    }

    /// A lost socket: `AICallSocket.failure` puts the handshake's status in
    /// its text ("[HTTP 401]"; 101 once connected).
    static func readable(_ error: Error) -> Trouble {
        if let trouble = error as? Trouble { return trouble }
        let message = error.localizedDescription
        for status in [401, 402, 403] where message.contains("[HTTP \(status)]") { return trouble(status, "") }
        return Trouble(message: message, fatal: false)
    }

    /// Error messages come as a string or as an object.
    static func text(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        return value as? String ?? "\(value)"
    }
}

// MARK: - The conversation

/// Whose turn it is, what the model answers and how much of it he heard.
/// One reply runs at a time. `reply` is its number: whatever still arrives
/// for an older one is dropped.
private actor MistralTalk {
    private let key: String
    private let hooks: AICallHooks
    private let voice: @Sendable () -> String
    private let fail: @Sendable (AICallFailure) -> Void
    private var messages: [[String: Any]]
    private let cacheKey = UUID().uuidString

    /// His turn: the text so far, and whether he is speaking now.
    private var words = ""
    private var speaking = false
    private var stops = 0

    private var reply = 0
    private var answering: Task<Void, Never>?
    /// The reply's round between tool calls; `messages` has the earlier ones.
    private var round = 0
    private var spoken: [Sentence] = []
    /// When everything sent to the player will have been heard. Speech
    /// arrives faster than it plays, and the player does not report back.
    private var quietAt = ContinuousClock.now

    private var mouth: Task<AICallSocket, any Error>?
    private var mouthSettings = ""
    private var mouthUsed = ContinuousClock.now
    private var generating = false
    /// Sentences in a row that could not be spoken; nil before the first one.
    private var misses: Int?

    private struct Sentence {
        let round: Int
        let text: String
        var begins: ContinuousClock.Instant?
        var seconds = 0.0
        var whole = false
    }

    private struct ToolCall { var id = "", name = "", arguments = "" }

    /// The stages of an answer, for the log.
    private struct Stages {
        var pause, stop, text, sentence: ContinuousClock.Instant?
    }
    private var stages = Stages()

    init(key: String, context: AICallContext, hooks: AICallHooks, voice: @escaping @Sendable () -> String,
         fail: @escaping @Sendable (AICallFailure) -> Void) {
        self.key = key
        self.hooks = hooks
        self.voice = voice
        self.fail = fail
        messages = [["role": "system", "content": AICallPrompt.single(context) + """


            Твой текст сразу озвучивается: пиши только то, что произносится вслух, без скобок и эмодзи, числа и \
            даты словами. Реплики владельца — расшифровка его речи, в ней бывают ошибки распознавания. Если твоя \
            прошлая реплика обрывается многоточием, он тебя перебил и дальше не слышал.
            """]]
    }

    func greet() {
        messages.append(["role": "user", "content": "(Звонок начался.)"])
        _ = openMouth()
        answer()
    }

    // MARK: His turn

    func callerStarts() {
        speaking = true
        // The turn before was not answered yet: this one goes on from it.
        if !words.isEmpty { words += " " }
        // An idle connection may have died unnoticed: a new one is ready by
        // the time he has finished.
        if answering == nil, seconds(since: mouthUsed) > 30 { closeMouth() }
        _ = openMouth()
    }

    func callerPauses() { stages.pause = .now }

    func callerSays(_ text: String) {
        words += text
        guard answering != nil else { return }
        // Text comes in parts of words: the last one counts once nothing
        // more follows it.
        if let gap = words.lastIndex(where: { !$0.isLetter }), cutsIn(String(words[..<gap])) { return interrupt() }
        let (now, id) = (words, reply)
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            if words == now, reply == id, answering != nil, cutsIn(now) { interrupt() }
        }
    }

    func callerStops() {
        speaking = false
        stages.stop = .now
        stops += 1
        let stop = stops
        // `transcription.flush_done` may not come.
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if stops == stop { callerDone() }
        }
    }

    /// His turn's text is complete.
    func callerDone() {
        // He has gone on already: this becomes the beginning of that turn.
        guard !speaking else { return }
        stops += 1
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        words = ""
        guard text.contains(where: \.isLetter) || text.contains(where: \.isNumber) else { return }
        if answering != nil {
            guard cutsIn(text) else { return hooks.log("Talked on over «\(text)»") }
            interrupt()
        }
        hooks.heard(.caller, text + " ")
        // Interrupted before a word was said: one message, not two in a row.
        if messages.last?["role"] as? String == "user", let before = messages.last?["content"] as? String {
            messages[messages.count - 1]["content"] = before + " " + text
        } else {
            messages.append(["role": "user", "content": text])
        }
        stages.text = .now
        answer()
    }

    /// After a new connection: a turn cut by the gap gets its answer, unless
    /// he is still speaking.
    func hearsAgain() {
        speaking = false
        if !words.isEmpty { callerStops() }
    }

    private static let nods: Set = [
        "ага", "угу", "да", "так", "ну", "мм", "ммм", "хм", "э", "эм", "а", "о", "ого", "ок", "окей", "ясно", "понятно",
        "понял", "точно", "конечно", "верно", "хорошо", "ладно", "круто", "здорово", "yeah", "yes", "ok", "okay", "right", "mm", "hmm",
    ]

    /// Whether what he says over the model takes the turn. Sound alone never
    /// does; nor do a nod ("ага") or the model's own words (echo).
    private func cutsIn(_ text: String) -> Bool {
        let said = Self.words(text)
        guard said.contains(where: { !Self.nods.contains($0) }) else { return said.count > 4 }
        let mine = " " + Self.words(spoken.map(\.text).joined(separator: " ")).joined(separator: " ") + " "
        return !mine.contains(" " + said.joined(separator: " ") + " ")
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: The model's turn

    private func answer() {
        reply += 1
        round = 0
        stages.sentence = nil
        let id = reply
        answering = Task { await answer(id) }
    }

    private func answer(_ id: Int) async {
        let (sentences, feed) = AsyncStream.makeStream(of: String.self)
        let voice = Task { try await speak(sentences, id) }
        defer { feed.finish() }
        do {
            for turn in 0..<8 {
                let calls: [ToolCall], text: String
                do { (text, calls) = try await think(id) { feed.yield($0) } } catch {
                    guard id == reply else { return }
                    let trouble = MistralAPI.readable(error)
                    if trouble.fatal { throw trouble }
                    hooks.log("No answer: \(trouble.message)")
                    feed.yield("Связь с моделью прервалась. Повтори, пожалуйста.")
                    break
                }
                guard id == reply, !calls.isEmpty else { break }
                let running = calls.map { call in
                    hooks.log("Tool \(call.name) \(call.arguments)")
                    return Task { [tool = hooks.tool] in await tool(call.name, call.arguments) }
                }
                var results: [[String: Any]] = []
                for (call, run) in zip(calls, running) {
                    results.append(["role": "tool", "tool_call_id": call.id, "name": call.name, "content": await run.value])
                }
                guard id == reply else { return }
                // Together: a call without its result is refused.
                messages.append(["role": "assistant", "content": text, "tool_calls": calls.map {
                    ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any]
                }])
                messages += results
                round = turn + 1
            }
            feed.finish()
            try await voice.value
            guard id == reply else { return }
            try await Task.sleep(until: quietAt)
            if id == reply { settle() }
        } catch {
            guard id == reply else { return }
            settle()
            fail(AICallFailure(message: MistralAPI.readable(error).message))
        }
    }

    /// He took the turn: stop thinking and speaking, keep what he heard.
    private func interrupt() {
        let left = seconds(since: quietAt)
        if left < 0, spoken.contains(where: { $0.begins != nil }) {
            hooks.flush()
            hooks.log(String(format: "Interrupted, %.1f s unsaid", -left))
        }
        settle()
    }

    /// Ends the reply. Only what was heard of it goes into the transcript
    /// and the history.
    private func settle() {
        guard let task = answering else { return }
        task.cancel()
        answering = nil
        reply += 1
        // There is no message to cancel speech: a new connection instead.
        if generating { closeMouth() }
        let heard = spoken.map { (round: $0.round, text: Self.heard($0)) }.filter { !$0.text.isEmpty }
        if !heard.isEmpty { hooks.heard(.assistant, heard.map(\.text).joined(separator: " ") + " ") }
        let last = heard.filter { $0.round == round }.map(\.text).joined(separator: " ")
        // After a tool's result the API wants an assistant message, even an
        // empty-handed one.
        if !last.isEmpty || messages.last?["role"] as? String == "tool" {
            messages.append(["role": "assistant", "content": last.isEmpty ? "…" : last])
        }
        spoken = []
        quietAt = .now
    }

    /// The part of a sentence that has played, cut at a word.
    private static func heard(_ sentence: Sentence) -> String {
        guard let begins = sentence.begins else { return "" }
        let played = seconds(since: begins)
        if sentence.whole, played >= sentence.seconds { return sentence.text }
        // Its speech may still be arriving: guess the length, ~14 letters a second.
        let length = sentence.whole ? sentence.seconds : max(sentence.seconds, Double(sentence.text.count) / 14)
        let part = sentence.text.prefix(Int(Double(sentence.text.count) * min(max(played / length, 0), 1)))
        guard let space = part.lastIndex(of: " ") else { return "" }
        return part[..<space] + "…"
    }

    /// Hung up.
    func end() {
        settle()
        closeMouth()
        stops += 1
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { hooks.heard(.caller, text) }
        words = ""
    }

    // MARK: Thinking

    /// One streamed answer: gives out sentences as they are ready. Tries
    /// again only while nothing has been given out.
    private func think(_ id: Int, say: (String) -> Void) async throws -> (String, [ToolCall]) {
        shorten()
        var attempt = 0
        while true {
            var said = false
            do {
                return try await stream(id) {
                    said = true
                    say($0)
                }
            } catch {
                let trouble = MistralAPI.readable(error)
                attempt += 1
                guard id == reply, !trouble.fatal, !said, attempt < 3 else { throw trouble }
                hooks.log("\(trouble.message), trying again")
                try await Task.sleep(for: .milliseconds(600 * attempt * attempt))
            }
        }
    }

    private func stream(_ id: Int, say: (String) -> Void) async throws -> (String, [ToolCall]) {
        var request = MistralAPI.request("https://api.mistral.ai/v1/chat/completions", key: key)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": MistralAPI.thinking,
            "messages": messages,
            "stream": true,
            "reasoning_effort": "none",
            "temperature": 0.6,
            "max_tokens": 1_000,
            "prompt_cache_key": cacheKey,
            "tools": AICallTools.definitions.map {
                ["type": "function", "function": ["name": $0.name, "description": $0.description,
                                                  "parameters": $0.parameters] as [String: Any]] as [String: Any]
            },
        ] as [String: Any])
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var body = ""
            for try await line in bytes.lines { body += line }
            throw MistralAPI.trouble(status, body)
        }
        var text = "", waiting = "", calls: [Int: ToolCall] = [:]
        func give(_ sentence: String) {
            // Brackets are voice tags to the TTS, the rest is markup.
            let clean = sentence.filter { !"*_#`[]".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.contains(where: { $0.isLetter || $0.isNumber }) else { return }
            if stages.sentence == nil { stages.sentence = .now }
            say(clean)
        }
        for try await line in bytes.lines {
            guard id == reply else { throw CancellationError() }
            guard line.hasPrefix("data:"),
                  let event = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any] else { continue }
            guard let delta = (event["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any] else {
                if jsonString(event["object"]) == "error" {
                    throw MistralAPI.Trouble(message: MistralAPI.text(event["message"]) ?? "stream error", fatal: false)
                }
                continue
            }
            // A string, or chunks of which only the text ones are speech.
            let piece = jsonString(delta["content"]) ?? (delta["content"] as? [[String: Any]] ?? [])
                .compactMap { jsonString($0["type"]) == "text" ? jsonString($0["text"]) : nil }.joined()
            text += piece
            waiting += piece
            while let end = Self.sentenceEnd(waiting, first: stages.sentence == nil) {
                give(String(waiting[..<end]))
                waiting = String(waiting[end...])
            }
            for part in delta["tool_calls"] as? [[String: Any]] ?? [] {
                let index = part["index"] as? Int ?? 0
                let function = part["function"] as? [String: Any]
                var call = calls[index] ?? ToolCall()
                if let id = jsonString(part["id"]), id != "null", !id.isEmpty { call.id = id }
                if let name = jsonString(function?["name"]), !name.isEmpty { call.name = name }
                if let arguments = function?["arguments"] as? [String: Any],
                   let data = try? JSONSerialization.data(withJSONObject: arguments) {
                    call.arguments = String(decoding: data, as: UTF8.self)
                } else {
                    call.arguments += jsonString(function?["arguments"]) ?? ""
                }
                calls[index] = call
            }
        }
        give(waiting)
        return (text, calls.sorted { $0.key < $1.key }.map { _, call in
            var call = call
            if call.id.isEmpty { call.id = String(UUID().uuidString.filter(\.isLetter).prefix(4)) + "00000" }
            if call.arguments.isEmpty { call.arguments = "{}" }
            return call
        })
    }

    /// Where the first sentence can be cut off. The very first goes out at
    /// once, however short; later ones together, for a smoother voice.
    private static func sentenceEnd(_ text: String, first: Bool) -> String.Index? {
        var count = 0
        for index in text.indices.dropLast() {
            count += 1
            let next = text.index(after: index)
            if count >= (first ? 4 : 50), ".!?…\n".contains(text[index]), text[next].isWhitespace { return next }
        }
        return nil
    }

    /// Notes read long ago leave a long conversation first; the words stay.
    private func shorten() {
        var size = messages.reduce(0) { $0 + ((($1["content"] as? String)?.count) ?? 0) }
        guard size > 300_000 else { return }
        for index in messages.indices where messages[index]["role"] as? String == "tool" && size > 200_000 {
            size -= (messages[index]["content"] as? String)?.count ?? 0
            messages[index]["content"] = #"{"note":"Убрано из памяти, при необходимости прочти снова."}"#
        }
    }

    // MARK: Speaking

    private func speak(_ sentences: AsyncStream<String>, _ id: Int) async throws {
        for await text in sentences {
            guard id == reply else { return }
            spoken.append(Sentence(round: round, text: text))
            let index = spoken.count - 1
            do { try await speak(text, index, id) } catch {
                guard id == reply else { return }
                closeMouth()
                let trouble = MistralAPI.readable(error)
                // The connection had died while idle: once more on a new one.
                guard !trouble.fatal, spoken[index].begins == nil else { throw trouble }
                hooks.log("Voice lost (\(trouble.message)), trying again")
                do { try await speak(text, index, id) } catch {
                    guard id == reply else { return }
                    closeMouth()
                    // Mistral may refuse one text and speak the next.
                    guard let missed = misses, missed < 2 else { throw error }
                    misses = missed + 1
                    hooks.log("Not spoken: \(MistralAPI.readable(error).message)")
                }
            }
        }
    }

    /// One sentence, one generation: its audio is complete before the next
    /// begins, so what was heard is known to the word, and the voice can
    /// change in between.
    private func speak(_ text: String, _ index: Int, _ id: Int) async throws {
        let socket = try await openMouth().value
        guard id == reply else { return }
        generating = true
        // A server that says nothing: closing makes `receive` throw.
        let watchdog = Task {
            try await Task.sleep(for: .seconds(8))
            socket.close()
        }
        defer {
            watchdog.cancel()
            if id == reply {
                generating = false
                mouthUsed = .now
            }
        }
        // Forced, or a short "Да." might be read as another Slavic language.
        let cyrillic = text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
        let (voice, language) = (voice(), cyrillic ? "ru" : "en")
        if mouthSettings != voice + language {
            socket.send(["type": "session.update", "session": [
                "voice": voice, "language": language, "streaming_mode": "responsive", "response_format": "pcm",
            ]])
            try await wait(for: "session.updated", from: socket)
            guard id == reply else { return }
            mouthSettings = voice + language
        }
        socket.send(["type": "input_text.append", "text": text])
        socket.send(["type": "input_text.flush"])
        var rest = Data()
        while true {
            let event: [String: Any]
            do { event = try await socket.receive() } catch { throw socket.failure(error) }
            guard id == reply else { return }
            switch jsonString(event["type"]) {
            case "speech.audio.delta":
                guard let audio = jsonString(event["audio_data"]).flatMap({ Data(base64Encoded: $0) }) else { break }
                watchdog.cancel()
                rest += audio
                let pcm = Self.integers(&rest)
                if quietAt <= .now, !spoken.contains(where: { $0.begins != nil }) {
                    // He may be going on: his words will tell in a moment.
                    for _ in 0..<15 where speaking && id == reply { try await Task.sleep(for: .milliseconds(100)) }
                    guard id == reply else { return }
                    logStages()
                }
                let length = Double(pcm.count) / 2 / 24_000
                quietAt = max(quietAt, .now)
                if spoken[index].begins == nil { spoken[index].begins = quietAt }
                spoken[index].seconds += length
                quietAt += .seconds(length)
                hooks.play(pcm)
            case "speech.audio.done":
                spoken[index].whole = true
                misses = 0
                return
            case "error": throw Self.failure(event)
            default: break
            }
        }
    }

    /// "pcm" is 32-bit float, little-endian; the player takes 16-bit.
    /// A sample cut between two messages stays in `data`.
    private static func integers(_ data: inout Data) -> Data {
        let count = data.count / 4
        var pcm = Data(capacity: count * 2)
        data.withUnsafeBytes { raw in
            for index in 0..<count {
                let sample = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)))
                let value = sample.isFinite ? Int16(max(-1, min(1, sample)) * 32_767) : 0
                withUnsafeBytes(of: value.littleEndian) { pcm.append(contentsOf: $0) }
            }
        }
        data = Data(data.dropFirst(count * 4))
        return pcm
    }

    private func openMouth() -> Task<AICallSocket, any Error> {
        if let mouth { return mouth }
        let request = MistralAPI.request("wss://api.mistral.ai/v1/audio/speech/realtime?model=\(MistralAPI.speaking)", key: key)
        mouthSettings = ""
        mouthUsed = .now
        let task = Task { [log = hooks.log] in
            let socket = AICallSocket(request, log: log)
            try await wait(for: "session.created", from: socket)
            return socket
        }
        mouth = task
        return task
    }

    private func closeMouth() {
        guard let old = mouth else { return }
        mouth = nil
        generating = false
        Task { try? await old.value.close() }
    }

    private func wait(for type: String, from socket: AICallSocket) async throws {
        while true {
            let event: [String: Any]
            do { event = try await socket.receive() } catch { throw socket.failure(error) }
            if jsonString(event["type"]) == type { return }
            if jsonString(event["type"]) == "error" { throw Self.failure(event) }
        }
    }

    private static func failure(_ event: [String: Any]) -> MistralAPI.Trouble {
        let error = event["error"] as? [String: Any]
        return MistralAPI.Trouble(message: "Mistral voice: \(MistralAPI.text(error?["message"]) ?? "\(event)")", fatal: false)
    }

    private func logStages() {
        guard let stop = stages.stop, let text = stages.text, let sentence = stages.sentence else { return }
        let pause = stages.pause.map { String(format: "pause %.2f, ", max(0, Self.seconds(from: $0, to: stop))) } ?? ""
        hooks.log(pause + String(format: "last words %.2f, model %.2f, voice %.2f: speaks %.2f s after the turn's end",
                                 Self.seconds(from: stop, to: text), Self.seconds(from: text, to: sentence),
                                 Self.seconds(since: sentence), Self.seconds(since: stop)))
        stages = Stages(sentence: sentence)
    }

    private static func seconds(from: ContinuousClock.Instant, to: ContinuousClock.Instant) -> Double {
        (to - from) / .seconds(1)
    }

    private static func seconds(since: ContinuousClock.Instant) -> Double { seconds(from: since, to: .now) }
    private func seconds(since: ContinuousClock.Instant) -> Double { Self.seconds(since: since) }
}
