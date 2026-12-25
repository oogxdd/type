import CryptoKit
import Foundation
import os

// MARK: - ElevenLabs

/// ElevenAgents over a plain WebSocket: Scribe hears, a chosen LLM thinks,
/// Eleven v4 Turbo speaks, and the tools run on this phone as "client tools"
/// (`client_tool_call` → `client_tool_result`).
///
/// The account needs one agent, which `ElevenLabsAgent` keeps. What is
/// personal (the prompt with the profile) goes with each connection and is
/// not stored in the agent. The vendor fixes voice, speed and prompt for the
/// length of a connection, so another voice, like a lost connection, means a
/// new one that gets the conversation so far in its prompt.
/// docs/ai-call/elevenlabs.md has the protocol notes.
final class ElevenLabsCall: AICallProvider, @unchecked Sendable {
    /// Russian voices of the Voice Library, then ElevenLabs' own "Infinity"
    /// voices, which stay when a library author leaves (v4 speaks Russian
    /// without an accent in any voice). The old default voices (Sarah,
    /// Brian, …) are not here: they expire on 2026-12-31.
    static let voices = [
        AICallVoice(id: "ymDCYd8puC7gYjxIamPt", name: "Marina", detail: "женский, мягкий, тёплый"),
        AICallVoice(id: "vQxSi2EuaRWwBw3nn6dK", name: "Marat", detail: "мужской, тёплый, спокойный"),
        AICallVoice(id: "qJBO8ZmKp4te7NTtYgzz", name: "Egor", detail: "мужской, бархатный, разговорный"),
        AICallVoice(id: "s0phbFBBp708ZeIy8oGx", name: "Arcadays", detail: "мужской, лёгкий, дружеский"),
        AICallVoice(id: "HcaxAsrhw4ByUo4CBCBN", name: "Maxim", detail: "мужской, спокойный, ровный"),
        AICallVoice(id: "hLjwV7lYzk15SWLUmhEH", name: "Marusya", detail: "женский, тихий, медленный, интимный"),
        AICallVoice(id: "ogi2DyUAKJb7CEdqqvlU", name: "Stanislav", detail: "мужской, низкий, сочувственный"),
        AICallVoice(id: "Vl27Cllkuw8BhyPqus2n", name: "Vasko", detail: "мужской, глубокий баритон"),
        AICallVoice(id: "rQOBu7YxCDxGiFdTm28w", name: "Artem", detail: "мужской, подкастный, уверенный"),
        AICallVoice(id: "0BcDz9UPwL3MpsnTeUlO", name: "Denis", detail: "мужской, молодой, приятный"),
        AICallVoice(id: "AB9XsbSA4eLG12t2myjN", name: "Larisa", detail: "женский, молодой, чёткий"),
        AICallVoice(id: "gedzfqL7OGdPbwm0ynTP", name: "Nadia", detail: "женский, молодой, бодрый"),
        AICallVoice(id: ElevenLabsAgent.ownVoice, name: "Talia", detail: "женский, тёплый, мягкий"),
        AICallVoice(id: "gOupLcAkjEnguROwi4oS", name: "Darian", detail: "мужской, тёплый, рассказчик"),
        AICallVoice(id: "QtY3JBOUKEB5xzrRfOKc", name: "Maisie", detail: "женский, дружеский, простой"),
        AICallVoice(id: "7QN34D2r3hCNwbOYIeK0", name: "Warren", detail: "мужской, непринуждённый"),
        AICallVoice(id: "8dEUmyPMdDdK91vboYih", name: "Sawyer", detail: "мужской, ночной рассказчик"),
        AICallVoice(id: "FrS6cKLB1wg4WYgPa9GW", name: "Wyatt", detail: "мужской, пожилой, наставник"),
    ]
    static let controls = AICallVoiceControls(speed: 0.7...1.2, style: true, midCall: true, cloning: AICallCloning(
        advice: "1–2 minutes (at least 10 s) of one person speaking clearly, in Russian, in the manner you want to hear, "
            + "without noise, echo or music; best as MP3, and an ElevenLabs plan from Starter up",
        maxBytes: 25 << 20)) // Ours: ElevenLabs names no limit. Two minutes of stereo WAV fit.
    let inputRate = 16_000.0
    let outputRate = 24_000.0

    private struct State {
        var socket: AICallSocket?
        var ready = false
        var closing = false
        /// What the owner wants now, and what this connection speaks with.
        var wanted: AICallVoiceChoice
        var inUse: AICallVoiceChoice
        /// Microphone audio while a lost connection is being replaced.
        var missed = Data()
        var keepMissed = false
    }

    private let server: ElevenLabsServer
    private let state: OSAllocatedUnfairLock<State>

    init(key: String, model: String, voice: AICallVoiceChoice) {
        server = ElevenLabsServer(key: key)
        state = OSAllocatedUnfairLock(initialState: State(wanted: voice, inUse: voice))
    }

    static func loadVoices(key: String) async throws -> [AICallVoice] {
        try await ElevenLabsServer(key: key).voices()
    }

    /// An "instant" copy, ready in seconds. The call speaks with it as with
    /// any voice of the account.
    static func cloneVoice(key: String, name: String, recording: URL) async throws -> AICallVoice {
        let reply = try await ElevenLabsServer(key: key).upload("/v1/voices/add", name: name, recording: recording)
        guard let id = jsonString(reply["voice_id"]) else { throw AICallFailure(message: "ElevenLabs made no voice.") }
        // Only a person can pass it, on the website; until then the voice stays silent.
        if reply["requires_verification"] as? Bool == true {
            throw AICallFailure(message: "ElevenLabs copied the voice but wants to check that it may be used: verify "
                + "“\(name)” under Voices → My Voices on elevenlabs.io, then choose it in the list here.")
        }
        return AICallVoice(id: id, name: name, detail: ElevenLabsServer.copyDetail, cloned: true)
    }

    static func deleteVoice(key: String, id: String) async throws {
        do { _ = try await ElevenLabsServer(key: key).request("DELETE", "/v1/voices/\(id)") } catch {
            guard (error as? ElevenLabsError)?.status == 404 else { throw error } // Deleted on the website.
        }
    }

    // MARK: The call

    /// How a connection begins.
    private enum Opening {
        case greeting
        /// After a lost connection: silence, or the answer he was waiting for.
        case resume
        case say(String)
    }

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        ElevenLabsLeftovers.delete(server, except: nil)
        defer { ElevenLabsLeftovers.delete(server, except: nil, after: .seconds(2)) }
        var agent = try await ElevenLabsAgent.id(server, patient: context.patient, log: hooks.log)
        let talk = ElevenLabsTalk(hooks: hooks)
        defer { talk.commitReply() }
        var opening = Opening.greeting
        /// The last voice that was heard to work.
        var proven: AICallVoiceChoice?
        var lostAt: ContinuousClock.Instant?
        var attempt = 0
        var renewed = false
        while !state.withLock({ $0.closing }) {
            let opened = ContinuousClock.now
            let choice = state.withLock { state -> AICallVoiceChoice in
                state.inUse = state.wanted
                return state.wanted
            }
            talk.begin()
            do {
                let url = try await signedURL(agent)
                try await converse(url, context: context, choice: choice, opening: opening, talk: talk, hooks: hooks)
            } catch {
                let (closing, wanted) = state.withLock { state in
                    state.ready = false
                    state.socket = nil
                    return (state.closing, state.wanted)
                }
                if closing { return }
                talk.commitReply()
                if talk.spoke { proven = choice }
                if !Self.soundsAlike(wanted, choice), talk.connected { // `change(_:)` closed the connection.
                    opening = .say(wanted.voice != choice.voice ? "Вот так я теперь звучу. Подходит?"
                        : "Теперь говорю в таком темпе. Так лучше?")
                    lostAt = nil
                    attempt = 0
                    continue
                }
                if let status = (error as? ElevenLabsError)?.status, [400, 404, 422].contains(status), !renewed {
                    // The agent was deleted on the website.
                    renewed = true
                    ElevenLabsAgent.forget()
                    agent = try await ElevenLabsAgent.id(server, patient: context.patient, log: hooks.log)
                    continue
                }
                // Refused before a word was said: perhaps because of the voice
                // (gone from the library, or not on this plan).
                let fallback = proven ?? AICallVoiceChoice(voice: "", speed: 1, style: choice.style)
                if !talk.spoke, Self.closedByServer(error), !Self.soundsAlike(fallback, choice) {
                    hooks.log("Refused with voice \(choice.voice): \(error.localizedDescription)")
                    state.withLock { $0.wanted = fallback }
                    if proven != nil {
                        AICallModel.elevenLabs.voice = fallback // Settings show what he hears.
                        opening = .say("Так не получилось, остаюсь с прежним голосом.")
                    } else { // Said aloud: he may be waiting for a voice he copied.
                        opening = .say("Привет. Выбранный голос сейчас недоступен, поэтому говорю другим. Слушаю.")
                    }
                    continue
                }
                guard talk.everConnected, (error as? ElevenLabsError)?.isFinal != true else { throw Self.readable(error) }
                // A connection that held for a while was a good one: start counting anew.
                if talk.connected, ContinuousClock.now - opened > .seconds(20) { lostAt = nil; attempt = 0 }
                let lost = lostAt ?? .now
                lostAt = lost
                guard ContinuousClock.now - lost < .seconds(90) else { throw Self.readable(error) }
                hooks.log("Connection lost (\(error.localizedDescription)), reconnecting")
                state.withLock { $0.keepMissed = true }
                if talk.connected { opening = .resume }
                try? await Task.sleep(for: .milliseconds(min(8_000, 250 << attempt)))
                attempt = min(attempt + 1, 5)
            }
        }
    }

    /// The same but for the manner, which needs no new connection.
    private static func soundsAlike(_ one: AICallVoiceChoice, _ other: AICallVoiceChoice) -> Bool {
        one.voice == other.voice && one.speed == other.speed
    }

    private func signedURL(_ agent: String) async throws -> URL {
        let reply = try await server.request("GET", "/v1/convai/conversation/get-signed-url", query: ["agent_id": agent])
        guard let address = jsonString(reply["signed_url"]), URL(string: address) != nil else {
            throw AICallFailure(message: "ElevenLabs gave no address to call.")
        }
        return AICallServer.url(address)
    }

    /// One connection, until it ends; always by throwing.
    private func converse(_ url: URL, context: AICallContext, choice: AICallVoiceChoice, opening: Opening,
                          talk: ElevenLabsTalk, hooks: AICallHooks) async throws {
        // He asked, and the connection was lost before the answer: ask again.
        var unanswered: String?
        if case .resume = opening { unanswered = talk.unanswered() }
        let socket = AICallSocket(URLRequest(url: url), log: hooks.log)
        if state.withLock({ state -> Bool in
            state.socket = socket
            return state.closing
        }) { socket.close() }
        let tending = Task { await tend(socket, talk: talk, patient: context.patient, log: hooks.log) }
        defer {
            tending.cancel()
            socket.close()
        }
        socket.send(["type": "conversation_initiation_client_data",
                     "conversation_config_override": overrides(context, choice: choice, opening: opening,
                                                               history: talk.history(before: unanswered))])
        while true {
            let event: [String: Any]
            do { event = try await socket.receive() } catch { throw socket.failure(error) }
            talk.alive()
            func body(_ key: String) -> [String: Any] { event[key] as? [String: Any] ?? [:] }
            switch jsonString(event["type"]) {
            case "conversation_initiation_metadata":
                let metadata = body("conversation_initiation_metadata_event")
                if let id = jsonString(metadata["conversation_id"]) {
                    ElevenLabsLeftovers.add(id)
                    ElevenLabsLeftovers.delete(server, except: id)
                }
                let formats = [metadata["user_input_audio_format"], metadata["agent_output_audio_format"]].map(jsonString)
                guard formats == ["pcm_16000", "pcm_24000"] else {
                    throw AICallFailure(message: "ElevenLabs wants other audio: \(formats.compactMap { $0 }.joined(separator: ", "))")
                }
                hooks.log(talk.everConnected ? "Session resumed" : "Session started")
                talk.connect()
                if let unanswered { socket.send(["type": "user_message", "text": unanswered]) }
                let (missed, stale) = state.withLock { state -> (Data, Bool) in
                    defer { state.missed = Data(); state.keepMissed = false }
                    state.ready = true
                    return (state.missed, !Self.soundsAlike(state.wanted, state.inUse))
                }
                if stale { socket.close() } // He changed the voice while this one was connecting.
                for start in stride(from: 0, to: missed.count, by: 3_200) {
                    Self.send(missed.subdata(in: start..<min(start + 3_200, missed.count)), to: socket)
                }
            case "ping":
                let ping = body("ping_event")
                talk.pinged()
                if let id = ping["event_id"] { socket.send(["type": "pong", "event_id": id]) }
            case "audio":
                let audio = body("audio_event")
                guard let pcm = jsonString(audio["audio_base_64"]).flatMap({ Data(base64Encoded: $0) }), !pcm.isEmpty,
                      talk.speaks(event: audio["event_id"] as? Int, seconds: Double(pcm.count) / 2 / outputRate)
                else { break }
                hooks.play(pcm)
            case "interruption":
                talk.interrupted(event: body("interruption_event")["event_id"] as? Int)
                hooks.flush()
            case "user_transcript":
                if let text = jsonString(body("user_transcription_event")["user_transcript"]) { talk.caller(text) }
            case "agent_response":
                if let text = jsonString(body("agent_response_event")["agent_response"]) { talk.reply(text) }
            case "agent_response_correction":
                // Only what was spoken before he cut in.
                if let text = jsonString(body("agent_response_correction_event")["corrected_agent_response"]) {
                    talk.correctReply(text)
                }
            case "agent_response_complete":
                talk.answered()
            case "vad_score":
                if let score = body("vad_score_event")["vad_score"] as? Double, score > 0.5 { talk.stir() }
            case "client_tool_call":
                let call = body("client_tool_call")
                guard let id = jsonString(call["tool_call_id"]), let name = jsonString(call["tool_name"]) else { break }
                let parameters = (try? JSONSerialization.data(withJSONObject: call["parameters"] as? [String: Any] ?? [:]))
                    .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                hooks.log("Tool \(name) \(parameters)")
                talk.working()
                Task { [weak self] in
                    let output = await hooks.tool(ElevenLabsAgent.appName(name), parameters)
                    // `change_voice` has closed this connection.
                    guard let self, self.state.withLock({ $0.ready && $0.socket === socket && Self.soundsAlike($0.wanted, $0.inUse) })
                    else { return }
                    socket.send(["type": "client_tool_result", "tool_call_id": id, "result": output, "is_error": false])
                }
            case "client_error":
                let error = body("error_event")
                hooks.log("Error \(jsonString(error["error_name"]) ?? ""): \(jsonString(error["message"]) ?? "\(event)")")
            default: break
            }
        }
    }

    /// Watches one connection: gives up on a dead one (a phone that changes
    /// networks may never be told), and in a free conversation keeps the
    /// agent from filling his silence: it speaks up after `turn_timeout`, at
    /// most 30 s, unless told that he is still there.
    private func tend(_ socket: AICallSocket, talk: ElevenLabsTalk, patient: Bool, log: @Sendable (String) -> Void) async {
        while true {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
            if talk.isDead {
                log("No sign of the server")
                return socket.close()
            }
            if patient, talk.isQuiet(for: .seconds(15)) {
                socket.send(["type": "user_activity"])
                talk.stir()
            }
        }
    }

    // MARK: What a connection is told

    private func overrides(_ context: AICallContext, choice: AICallVoiceChoice, opening: Opening,
                           history: String) -> [String: Any] {
        var agent: [String: Any] = [
            "prompt": ["prompt": Self.prompt(context, choice: choice, history: history)],
        ]
        // Left out, the agent's own empty one holds: it waits for him.
        switch opening {
        case .greeting: agent["first_message"] = "Привет, слушаю."
        case .say(let text): agent["first_message"] = text
        case .resume: break
        }
        var tts: [String: Any] = [:]
        if !choice.voice.isEmpty { tts["voice_id"] = choice.voice }
        if Self.paced(choice) { // v4 has no speed setting; Flash has.
            tts["model_id"] = "eleven_flash_v2_5"
            tts["speed"] = min(max(choice.speed, 0.7), 1.2)
        }
        return tts.isEmpty ? ["agent": agent] : ["agent": agent, "tts": tts]
    }

    private static func paced(_ choice: AICallVoiceChoice) -> Bool { abs(choice.speed - 1) > 0.01 }

    private static func prompt(_ context: AICallContext, choice: AICallVoiceChoice, history: String) -> String {
        var text = AICallPrompt.single(context)
        text += paced(choice) ? "\n\nНе пиши ремарок в квадратных скобках: их прочтут вслух." : """


            Твой голос понимает ремарки в квадратных скобках по-английски: [warmly], [softly], [thoughtful], \
            [slow], [whispers], [sighs], [laughs], [curious]. Ремарка действует на следующие четыре-пять слов. \
            Ставь их изредка, когда они правда к месту; вслух о них не говори.
            """
        if !choice.style.isEmpty { text += "\n\n" + manner(choice.style) }
        text += """


            Если он просит подождать или думает вслух и ответа не ждёт — вызови skip_turn и молчи. Если он просто \
            замолчал, не торопи его и не спрашивай, здесь ли он: тоже skip_turn.
            """
        if context.patient {
            text += """
                 Это неспешный разговор: он думает вслух, с длинными паузами. Не заполняй тишину, не подводи итогов \
                и не задавай вопрос в конце каждой реплики.
                """
        }
        if !history.isEmpty {
            text += """


                Разговор уже идёт: связь на секунду прервалась и восстановилась. Не здоровайся снова и не говори \
                об этом, продолжай с того же места. Расшифровка (последние реплики внизу):
                \(history)
                """
        }
        // {{name}} is a variable to ElevenLabs, and an unknown one ends the call.
        return text.replacingOccurrences(of: "{{", with: "{ {").replacingOccurrences(of: "end_call", with: ElevenLabsAgent.endCall)
    }

    private static func manner(_ style: String) -> String {
        "Он попросил говорить так: «\(style)». Держись этой манеры в каждой реплике — словами, длиной фраз и ремарками."
    }

    // MARK: From the app

    func send(audio: Data) {
        let socket = state.withLock { state -> AICallSocket? in
            if state.closing { return nil }
            if state.ready { return state.socket }
            if state.keepMissed { state.missed = (state.missed + audio).suffix(160_000) } // The last 5 s.
            return nil
        }
        if let socket { Self.send(audio, to: socket) }
    }

    private static func send(_ audio: Data, to socket: AICallSocket) {
        socket.send(text: #"{"user_audio_chunk":""# + base64Audio(audio) + #""}"#)
    }

    /// Another voice or speed: this connection ends, and `run` opens one
    /// that says a few words in it. Another manner is only a note to the model.
    func change(_ voice: AICallVoiceChoice) -> Bool {
        let (socket, old, open) = state.withLock { state in
            defer { state.wanted = voice }
            return (state.ready ? state.socket : nil, state.wanted, !state.closing)
        }
        guard open else { return false }
        if !Self.soundsAlike(voice, old) { socket?.close() } else if voice.style != old.style {
            let text = voice.style.isEmpty ? "Он просит говорить как обычно, без особой манеры." : Self.manner(voice.style)
            socket?.send(["type": "contextual_update", "context_id": "manner", "text": text])
        }
        return true
    }

    func close() {
        let socket = state.withLock { state -> AICallSocket? in
            state.closing = true
            return state.socket
        }
        socket?.close()
    }

    // MARK: Errors

    /// `AICallSocket.failure` puts the server's close code in its text;
    /// 1006 is a connection that broke.
    private static func closedByServer(_ error: Error) -> Bool {
        let text = error.localizedDescription
        return text.contains("(close ") && !text.contains("(close 1006")
    }

    private static func readable(_ error: Error) -> Error {
        let text = error.localizedDescription
        let lower = text.lowercased()
        if !(error is ElevenLabsError), lower.contains("quota") || lower.contains("credit") {
            return AICallFailure(message: "ElevenLabs: no credit left on this account. [\(text)]")
        }
        return error
    }
}

// MARK: - The conversation so far

/// Who said what and when, across the connections of one call. Used from the
/// socket's loop and from the task that watches it.
private final class ElevenLabsTalk: Sendable {
    private struct State {
        var turns: [(speaker: AICallSpeaker, text: String)] = []
        /// The reply being spoken: written down once it is over, because an
        /// interruption shortens it.
        var reply: String?
        var owed = false
        /// Sent again after a lost connection, so not to be written down twice.
        var resent: String?
        // This connection:
        var connected = false
        var everConnected = false
        var spoke = false
        var interruptedEvent = -1
        var opened = ContinuousClock.now
        var lastEvent = ContinuousClock.now
        var lastPing: ContinuousClock.Instant?
        var pings = 0
        var pingGap = Duration.zero
        /// When he or the agent was last heard; ahead of now while queued speech plays.
        var lastSound = ContinuousClock.now
    }

    private let hooks: AICallHooks
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(hooks: AICallHooks) { self.hooks = hooks }

    var connected: Bool { state.withLock { $0.connected } }
    var everConnected: Bool { state.withLock { $0.everConnected } }
    var spoke: Bool { state.withLock { $0.spoke } }

    func begin() {
        state.withLock { state in
            state.connected = false
            state.spoke = false
            state.interruptedEvent = -1
            state.pings = 0
            state.lastPing = nil
            state.pingGap = .zero
            state.opened = .now
            state.lastEvent = .now
        }
    }

    func connect() {
        state.withLock { state in
            state.connected = true
            state.everConnected = true
            state.lastSound = max(state.lastSound, .now)
        }
    }

    // MARK: Signs of life

    func alive() { state.withLock { $0.lastEvent = .now } }

    func pinged() {
        state.withLock { state in
            if let last = state.lastPing { state.pingGap = max(state.pingGap, .now - last) }
            state.lastPing = .now
            state.pings += 1
        }
    }

    /// No answer to the call within 15 s, or several pings missed. How often
    /// the server pings is not documented, so it is measured.
    var isDead: Bool {
        state.withLock { state in
            if !state.connected { return .now - state.opened > .seconds(15) }
            return state.pings >= 3 && .now - state.lastEvent > max(.seconds(15), state.pingGap * 4)
        }
    }

    func stir() { state.withLock { $0.lastSound = max($0.lastSound, .now) } }

    func isQuiet(for time: Duration) -> Bool { state.withLock { $0.connected && .now - $0.lastSound > time } }

    // MARK: Speech

    /// Whether to play this piece: not if it belongs to a reply he cut off.
    func speaks(event: Int?, seconds: Double) -> Bool {
        state.withLock { state in
            guard (event ?? .max) > state.interruptedEvent else { return false }
            state.spoke = true
            state.lastSound = max(state.lastSound, .now) + .seconds(seconds)
            return true
        }
    }

    func interrupted(event: Int?) {
        state.withLock { state in
            if let event { state.interruptedEvent = max(state.interruptedEvent, event) }
            state.lastSound = .now
        }
    }

    // MARK: Words

    func caller(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        commitReply()
        let new = state.withLockUnchecked { state -> Bool in
            state.lastSound = max(state.lastSound, .now)
            state.owed = true
            if state.resent == text { state.resent = nil; return false }
            state.turns.append((.caller, text))
            return true
        }
        if new { hooks.heard(.caller, text + " ") }
    }

    func reply(_ text: String) {
        commitReply()
        state.withLock { state in
            state.owed = false
            state.resent = nil
            state.reply = text
        }
    }

    func correctReply(_ text: String) { state.withLock { if $0.reply != nil { $0.reply = text } } }

    /// A tool runs for him: "сейчас посмотрю" was not the answer yet.
    func working() { state.withLock { $0.owed = true; $0.lastSound = max($0.lastSound, .now) } }

    func answered() { state.withLock { $0.owed = false } }

    func commitReply() {
        let text = state.withLockUnchecked { state -> String? in
            guard let reply = state.reply else { return nil }
            state.reply = nil
            // Without the stage directions: [laughs], [slow].
            let text = reply.replacingOccurrences(of: #"\[[A-Za-z][A-Za-z ,'-]{0,40}\]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            state.turns.append((.assistant, text))
            return text
        }
        if let text { hooks.heard(.assistant, text + " ") }
    }

    /// His last words, if they still wait for an answer.
    func unanswered() -> String? {
        state.withLockUnchecked { state in
            state.resent = state.owed ? state.turns.last { $0.speaker == .caller }?.text : nil
            return state.resent
        }
    }

    /// The last 30 000 characters: about an hour of talk. Up to his last
    /// words, if those are `resent` as a new message.
    func history(before resent: String?) -> String {
        state.withLockUnchecked { state in
            var turns = state.turns[...]
            if resent != nil, let last = turns.lastIndex(where: { $0.speaker == .caller }) { turns = turns[..<last] }
            var lines: [String] = []
            var count = 0
            for turn in turns.reversed() {
                let line = "\(turn.speaker == .caller ? "Он" : "Ты"): \(turn.text)"
                count += line.count
                if count > 30_000 { break }
                lines.append(line)
            }
            return lines.reversed().joined(separator: "\n")
        }
    }
}

// MARK: - The agent in the account

/// The one agent this app keeps in the account, with its tools: made on the
/// first call, found again by name (a new phone, a reinstall), updated when
/// the configuration below changes, and otherwise used without a question.
private enum ElevenLabsAgent {
    static let name = "Type Swift: AI call"
    /// The agent's own voice (Talia, one of ElevenLabs' own), for when the chosen one is refused.
    static let ownVoice = "OZ0L6eISlOejga3XjDFt"
    /// ElevenLabs' recommended start for agents: quick, calls tools well.
    /// Any ID of GET /v1/convai/llm/list will do.
    private static let llm = "gpt-6-luna"
    /// ElevenLabs has a system tool named end_call; ours goes by another name.
    static let endCall = "finish_call"
    /// Tells our tools from others of the same name in the account.
    private static let mark = " [Type Swift]"

    static func appName(_ tool: String) -> String { tool == endCall ? "end_call" : tool }

    private struct Saved: Codable {
        let account: String
        let agent: String
        let configuration: String
        let tools: [String]
        let toolConfiguration: String
    }

    private static let saved = "aiCallElevenLabsAgent"

    static func forget() { UserDefaults.standard.removeObject(forKey: saved) }

    static func id(_ server: ElevenLabsServer, patient: Bool, log: @Sendable (String) -> Void) async throws -> String {
        let tools = tools
        let toolConfiguration = digest(["tools": tools])
        let configuration = digest(["agent": body(patient: patient, tools: []), "tools": tools])
        func save(_ agent: String, _ ids: [String]) {
            UserDefaults.standard.set(try? JSONEncoder().encode(Saved(
                account: server.account, agent: agent, configuration: configuration, tools: ids,
                toolConfiguration: toolConfiguration)), forKey: saved)
        }
        if let data = UserDefaults.standard.data(forKey: saved),
           let last = try? JSONDecoder().decode(Saved.self, from: data), last.account == server.account {
            if last.configuration == configuration { return last.agent }
            // Another kind of conversation: the patience is the agent's, not the call's.
            if last.toolConfiguration == toolConfiguration {
                do {
                    _ = try await server.request("PATCH", "/v1/convai/agents/\(last.agent)",
                                                 body: body(patient: patient, tools: last.tools))
                    save(last.agent, last.tools)
                    log("ElevenLabs agent updated")
                    return last.agent
                } catch let error as ElevenLabsError where [400, 404, 422].contains(error.status) {
                    log("ElevenLabs agent or its tools are gone: \(error.message)")
                }
            }
        }
        let ids = try await keep(tools, server)
        let body = body(patient: patient, tools: ids)
        var agent = try await find(server)
        if let agent {
            _ = try await server.request("PATCH", "/v1/convai/agents/\(agent)", body: body)
            log("ElevenLabs agent updated")
        } else {
            agent = jsonString(try await server.request("POST", "/v1/convai/agents/create", body: body)["agent_id"])
            log("ElevenLabs agent created")
        }
        guard let agent else { throw AICallFailure(message: "ElevenLabs made no agent.") }
        save(agent, ids)
        return agent
    }

    /// The oldest agent with our name.
    private static func find(_ server: ElevenLabsServer) async throws -> String? {
        let agents = try await server.list("/v1/convai/agents", "agents", query: ["search": name])
            .filter { jsonString($0["name"]) == name && $0["archived"] as? Bool != true }
        func made(_ agent: [String: Any]) -> Int { agent["created_at_unix_secs"] as? Int ?? .max }
        return jsonString(agents.min { made($0) < made($1) }?["agent_id"])
    }

    /// Creates or updates our tools; returns their IDs.
    private static func keep(_ tools: [[String: Any]], _ server: ElevenLabsServer) async throws -> [String] {
        var existing: [String: [String]] = [:]
        for tool in try await server.list("/v1/convai/tools", "tools", query: ["types": "client"]) {
            guard let id = jsonString(tool["id"]), let config = tool["tool_config"] as? [String: Any],
                  let name = jsonString(config["name"]), jsonString(config["description"])?.hasSuffix(mark) == true
            else { continue }
            existing[name, default: []].append(id)
        }
        var ids: [String] = []
        for tool in tools {
            let name = jsonString(tool["name"]) ?? ""
            if let id = existing[name]?.first {
                _ = try await server.request("PATCH", "/v1/convai/tools/\(id)", body: ["tool_config": tool])
                ids.append(id)
            } else if let id = jsonString(try await server.request("POST", "/v1/convai/tools", body: ["tool_config": tool])["id"]) {
                ids.append(id)
            }
        }
        return ids
    }

    private static var tools: [[String: Any]] {
        AICallTools.definitions.map {
            ["type": "client", "name": $0.name == "end_call" ? endCall : $0.name, "description": $0.description + mark,
             "parameters": $0.parameters, "expects_response": true, "response_timeout_secs": 30,
             // By default a long note would reach the model as a preview.
             "large_result_handling": ["enabled": false]]
        }
    }

    private static func body(patient: Bool, tools: [String]) -> [String: Any] {
        [
            "name": name,
            "tags": ["type-swift"],
            "conversation_config": [
                "agent": [
                    "first_message": "",
                    "language": "ru",
                    "prompt": [
                        "prompt": "Голосовой собеседник в приложении Type. Инструкции приходят с каждым звонком.",
                        "llm": llm,
                        "tool_ids": tools,
                        "built_in_tools": ["skip_turn": ["type": "system", "name": "skip_turn", "description": "",
                                                         "params": ["system_tool_type": "skip_turn"]] as [String: Any]],
                    ] as [String: Any],
                ] as [String: Any],
                "asr": ["provider": "scribe_v3_live", "user_input_audio_format": "pcm_16000"],
                "tts": ["model_id": "eleven_v4_turbo", "expressive_mode": true, "voice_id": ownVoice,
                        "agent_output_audio_format": "pcm_24000"] as [String: Any],
                "turn": [
                    "turn_eagerness": patient ? "patient" : "normal",
                    "turn_timeout": 30, // The longest there is.
                    "silence_end_call_timeout": -1,
                    // "Угу" while it speaks is not an interruption.
                    "interruption_ignore_terms": ["ага", "угу", "мгм", "да-да"],
                    "interruption_ignore_term_languages": ["ru"],
                    "merge_with_default_ignore_terms": true,
                ] as [String: Any],
                "conversation": [
                    "max_duration_seconds": 7_200, // The longest there is; 10 minutes by default.
                    "client_events": ["conversation_initiation_metadata", "ping", "audio", "interruption", "user_transcript",
                                      "agent_response", "agent_response_correction", "agent_response_complete",
                                      "client_tool_call", "vad_score", "client_error"],
                ] as [String: Any],
            ] as [String: Any],
            "platform_settings": [
                // Only with a signed address, which takes the key.
                "auth": ["enable_auth": true],
                // Never at the double price for too many calls at once.
                "call_limits": ["bursting_enabled": false],
                "privacy": ["record_voice": false, "retention_days": 0, "delete_transcript_and_pii": true,
                            "delete_audio": true] as [String: Any],
                "overrides": ["conversation_config_override": [
                    "agent": ["first_message": true, "prompt": ["prompt": true]] as [String: Any],
                    "tts": ["voice_id": true, "model_id": true, "speed": true],
                ] as [String: Any]],
            ] as [String: Any],
        ]
    }

    private static func digest(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Conversations still in ElevenLabs' history. The app deletes each once it
/// is over; one it could not (no network, app suspended) waits for the next call.
private enum ElevenLabsLeftovers {
    private static let key = "aiCallElevenLabsConversations"
    private static let lock = OSAllocatedUnfairLock()

    static func add(_ id: String) {
        lock.withLock {
            let ids = UserDefaults.standard.stringArray(forKey: key) ?? []
            UserDefaults.standard.set(Array((ids + [id]).suffix(100)), forKey: key)
        }
    }

    static func delete(_ server: ElevenLabsServer, except current: String?, after delay: Duration = .zero) {
        // Now, not after the delay: by then another call may have begun.
        let over = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != current }
        guard !over.isEmpty else { return }
        Task {
            try? await Task.sleep(for: delay)
            for id in over {
                do { _ = try await server.request("DELETE", "/v1/convai/conversations/\(id)") } catch {
                    guard (error as? ElevenLabsError)?.status == 404 else { continue }
                }
                lock.withLock {
                    let ids = UserDefaults.standard.stringArray(forKey: key) ?? []
                    UserDefaults.standard.set(ids.filter { $0 != id }, forKey: key)
                }
            }
        }
    }
}

// MARK: - HTTP

private struct ElevenLabsError: LocalizedError {
    let status: Int
    /// "subscription_required", "missing_permissions", …
    let code: String
    let message: String

    /// Trying again will not help: the key, its rights or the money.
    var isFinal: Bool { [401, 402, 403].contains(status) }

    var errorDescription: String? {
        let about = (code + " " + message).lowercased()
        return if about.contains("permission") {
            "The ElevenLabs key lacks a permission: it needs ElevenAgents (write) and Voices (write). [\(message)]"
        } else if ["subscription", "feature_not_available", "instant_voice_cloning"].contains(where: about.contains) {
            "This ElevenLabs plan does not allow it; copying a voice needs Starter or higher. [\(message)]"
        } else if status == 401 {
            "ElevenLabs does not accept this key. [\(message)]"
        } else if status == 402 {
            "ElevenLabs: no credit left on this account, or its plan does not allow this. [\(message)]"
        } else {
            "ElevenLabs: \(message) [HTTP \(status)]"
        }
    }
}

private struct ElevenLabsServer: Sendable {
    let key: String

    /// Tells accounts apart in what the app remembers, without keeping the key there.
    var account: String { SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }

    /// A recording to copy a voice from. The file's own name stays here.
    func upload(_ path: String, name: String, recording: URL) async throws -> [String: Any] {
        let boundary = UUID().uuidString
        let kind = recording.pathExtension.lowercased()
        let type = ["mp3": "audio/mpeg", "m4a": "audio/mp4"][kind] ?? "audio/\(kind)"
        let form = Data("""
            --\(boundary)\r
            Content-Disposition: form-data; name="name"\r
            \r
            \(name)\r
            --\(boundary)\r
            Content-Disposition: form-data; name="files"; filename="voice.\(kind)"\r
            Content-Type: \(type)\r
            \r

            """.utf8) + (try Data(contentsOf: recording)) + Data("\r\n--\(boundary)--\r\n".utf8)
        return try await request("POST", path, form: (form, "multipart/form-data; boundary=\(boundary)"))
    }

    func request(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil,
                 form: (data: Data, type: String)? = nil) async throws -> [String: Any] {
        var parts = URLComponents(url: AICallServer.url("https://api.elevenlabs.io\(path)"), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: parts.url!, timeoutInterval: form == nil ? 15 : 120)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } else if let form {
            request.setValue(form.type, forHTTPHeaderField: "Content-Type")
            request.httpBody = form.data
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let detail = reply["detail"]
            let about = detail as? [String: Any]
            let code = [about?["code"], about?["status"]].compactMap(jsonString).joined(separator: " ")
            let message = jsonString(about?["message"]) ?? jsonString(detail)
                ?? String(decoding: data.prefix(400), as: UTF8.self)
            throw ElevenLabsError(status: status, code: code, message: message)
        }
        return reply
    }

    /// All pages of a list.
    func list(_ path: String, _ field: String, query: [String: String]) async throws -> [[String: Any]] {
        var items: [[String: Any]] = []
        var query = query.merging(["page_size": "100"]) { $1 }
        for _ in 0..<20 {
            let page = try await request("GET", path, query: query)
            items += page[field] as? [[String: Any]] ?? []
            // Voices call the cursor by another name.
            let voices = field == "voices"
            guard page["has_more"] as? Bool == true,
                  let next = jsonString(page[voices ? "next_page_token" : "next_cursor"]) else { break }
            query[voices ? "next_page_token" : "cursor"] = next
        }
        return items
    }

    static let copyDetail = "копия по записи"

    /// The account's own voices, copies first, the built-in list, then the library's most
    /// used Russian ones at the usual price. Not the old default voices
    /// ("premade"): they go away on 2026-12-31.
    func voices() async throws -> [AICallVoice] {
        let own = try await list("/v2/voices", "voices", query: [:]).filter { jsonString($0["category"]) != "premade" }
        let library = try? await request("GET", "/v1/shared-voices", query: [
            "language": "ru", "page_size": "60", "sort": "usage_character_count_1y", "include_custom_rates": "false",
        ])
        var voices: [AICallVoice] = []
        func add(_ voice: AICallVoice) {
            guard !voices.contains(where: { $0.id == voice.id }) else { return }
            // The model picks by name, so two of a name would hide one.
            let same = voices.filter { $0.name == voice.name || $0.name.hasPrefix(voice.name + " ") }.count
            voices.append(AICallVoice(id: voice.id, name: same == 0 ? voice.name : "\(voice.name) \(same + 1)",
                                      detail: voice.detail, cloned: voice.cloned))
        }
        for voice in own where Self.isCopy(voice) {
            guard var copy = Self.voice(voice, labels: [:]) else { continue }
            let check = voice["voice_verification"] as? [String: Any]
            let unchecked = check?["requires_verification"] as? Bool == true && check?["is_verified"] as? Bool != true
            copy.detail = Self.copyDetail + (unchecked ? ", ждёт проверки на elevenlabs.io" : "")
            copy.cloned = true
            add(copy)
        }
        for voice in own where !Self.isCopy(voice) {
            // One from the built-in list keeps its description there.
            if let known = ElevenLabsCall.voices.first(where: { $0.id == jsonString(voice["voice_id"]) }) { add(known) }
            else if let voice = Self.voice(voice, labels: voice["labels"] as? [String: Any] ?? [:]) { add(voice) }
        }
        ElevenLabsCall.voices.forEach(add)
        for voice in library?["voices"] as? [[String: Any]] ?? [] {
            if let voice = Self.voice(voice, labels: voice) { add(voice) }
        }
        return voices
    }

    /// An instant copy. A professional one ("professional") takes hours to
    /// make, so it is not offered for deletion here.
    private static func isCopy(_ voice: [String: Any]) -> Bool {
        jsonString(voice["category"]) == "cloned" && voice["is_owner"] as? Bool != false
    }

    /// "Egor - Calm, Natural and Clear" is Egor.
    private static func voice(_ voice: [String: Any], labels: [String: Any]) -> AICallVoice? {
        guard let id = jsonString(voice["voice_id"]), let full = jsonString(voice["name"]) else { return nil }
        let name = full.replacingOccurrences(of: " – ", with: " - ").components(separatedBy: " - ")[0]
            .trimmingCharacters(in: .whitespaces)
        let words = ["gender", "age", "descriptive"].compactMap { jsonString(labels[$0]).flatMap { russian[$0.lowercased()] } }
        return AICallVoice(id: id, name: name.isEmpty ? full : name, detail: words.joined(separator: ", "))
    }

    private static let russian = [
        "male": "мужской", "female": "женский", "neutral": "нейтральный",
        "young": "молодой", "middle_aged": "средних лет", "middle-aged": "средних лет", "old": "пожилой",
        "calm": "спокойный", "warm": "тёплый", "soft": "мягкий", "gentle": "мягкий", "relaxed": "расслабленный",
        "chill": "расслабленный", "casual": "непринуждённый", "deep": "низкий", "confident": "уверенный",
        "professional": "деловой", "formal": "официальный", "mature": "зрелый", "wise": "мудрый", "pleasant": "приятный",
        "upbeat": "бодрый", "energetic": "энергичный", "hyped": "энергичный", "excited": "восторженный",
        "cute": "милый", "sassy": "дерзкий", "raspy": "хриплый", "rough": "грубоватый", "husky": "хриплый",
        "whispery": "шёпот", "sad": "грустный", "serious": "серьёзный", "crisp": "чёткий", "classy": "благородный",
        "meditative": "медитативный", "soothing": "успокаивающий",
    ]
}
