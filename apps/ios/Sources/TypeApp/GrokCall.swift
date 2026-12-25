import Foundation
import os

// MARK: - xAI Grok Voice

/// `grok-voice-latest` over `wss://api.grok.com/v1/realtime`, close to the
/// OpenAI Realtime protocol: the model calls the tools itself
/// (`response.function_call_arguments.done` → `function_call_output`, then
/// `response.create` once all are back). A dropped connection is dialled
/// again with the conversation so far in the instructions. Protocol notes
/// and what is still unverified: docs/ai-call/xai.md.
final class GrokCall: AICallProvider, @unchecked Sendable {
    /// Every voice speaks every language. The character is xAI's own
    /// description; the gender is judged by the pitch of xAI's samples.
    static let voices = [
        AICallVoice(id: "lux", name: "Lux", detail: "мужской, спокойный, мудрый"),
        AICallVoice(id: "luna", name: "Luna", detail: "женский, мягкий, терпеливый"),
        AICallVoice(id: "liora", name: "Liora", detail: "женский, низкий, спокойный"),
        AICallVoice(id: "sal", name: "Sal", detail: "мужской, ровный, мягкий"),
        AICallVoice(id: "ara", name: "Ara", detail: "женский, тёплый, дружелюбный"),
        AICallVoice(id: "aurora", name: "Aurora", detail: "женский, низкий, безмятежный"),
        AICallVoice(id: "carina", name: "Carina", detail: "женский, мягкий, утешающий"),
        AICallVoice(id: "castor", name: "Castor", detail: "мужской, простой, непринуждённый"),
        AICallVoice(id: "celeste", name: "Celeste", detail: "женский, уверенный, сочувствующий"),
        AICallVoice(id: "ursa", name: "Ursa", detail: "женский, тёплый, надёжный"),
        AICallVoice(id: "lumen", name: "Lumen", detail: "мужской, тёплый, чёткий"),
        AICallVoice(id: "cosmo", name: "Cosmo", detail: "мужской, живой, любознательный"),
        AICallVoice(id: "iris", name: "Iris", detail: "женский, бодрый, обаятельный"),
        AICallVoice(id: "sirius", name: "Sirius", detail: "мужской, остроумный, игривый"),
        AICallVoice(id: "helios", name: "Helios", detail: "мужской, низкий, бодрый"),
        AICallVoice(id: "kepler", name: "Kepler", detail: "мужской, харизматичный"),
        AICallVoice(id: "altair", name: "Altair", detail: "мужской, изысканный"),
        AICallVoice(id: "orion", name: "Orion", detail: "мужской, низкий, как в кино"),
        AICallVoice(id: "perseus", name: "Perseus", detail: "мужской, низкий, уверенный"),
        AICallVoice(id: "atlas", name: "Atlas", detail: "мужской, твёрдый, командный"),
        AICallVoice(id: "rex", name: "Rex", detail: "мужской, уверенный, ясный"),
        AICallVoice(id: "zenith", name: "Zenith", detail: "мужской, резкий, собранный"),
        AICallVoice(id: "zagan", name: "Zagan", detail: "мужской, мощный, драматичный"),
        AICallVoice(id: "helix", name: "Helix", detail: "женский, дерзкий, азартный"),
        AICallVoice(id: "eve", name: "Eve", detail: "женский, энергичный, британский акцент"),
        AICallVoice(id: "leo", name: "Leo", detail: "мужской, властный, британский акцент"),
        AICallVoice(id: "rigel", name: "Rigel", detail: "мужской, точный, австралийский акцент"),
        AICallVoice(id: "naksh", name: "Naksh", detail: "мужской, тёплый, индийский акцент"),
    ]
    /// No `style`: xAI says the instructions decide the words, not the sound.
    /// No `cloning`: making a voice through the API needs an Enterprise
    /// contract, and the console takes no ready recordings. One made there
    /// is in `loadVoices` and works in the call.
    static let controls = AICallVoiceControls(speed: 0.7...1.5, midCall: true)
    let inputRate = 24_000.0
    let outputRate = 24_000.0

    private static let server = "api.grok.com/v1"
    /// A pause this long ends his turn in a free conversation. Up to
    /// 10,000 was allowed; every answer comes this much later.
    private static let patientSilence = 2_500
    /// Seconds before each attempt to get a lost connection back.
    private static let retries = [0.0, 1, 2, 4, 8, 15]
    /// Half a minute of microphone, at most, is said again to a new connection.
    private static let audioLimit = 1_440_000

    private struct State {
        var socket: AICallSocket?
        var context: AICallContext?
        var ready = false
        var closing = false
        var voice: AICallVoiceChoice
        /// The last voice xAI confirmed: back to it if it refuses another.
        var goodVoice = GrokCall.voices[0].id
        /// `session.update`s not confirmed yet.
        var updates = 0
        /// The conversation before this connection, "Я:/ИИ:" lines.
        var before = ""
        /// What the first answer of this connection should say of the voice.
        var voiceNews = ""
        /// xAI refused the turn detection's silence: use its own.
        var plainTurns = false
        var speaking = false
        var responding = false
        /// Tool results went in while the model was talking: ask for the
        /// answer to them once it stops.
        var owes = false
        /// Tool results went in and their answer has not begun.
        var awaiting = false
        /// From when he began to talk until his words are in the transcript.
        var turn = false
        /// The microphone: his turn so far (else its last second), and what
        /// came while there was no connection. Said again after a reconnect.
        var recent = Data()

        mutating func keep(_ audio: Data) {
            recent.append(audio)
            let limit = turn || !ready ? GrokCall.audioLimit : 48_000
            if recent.count > limit { recent = Data(recent.suffix(limit)) }
        }
    }
    private let key: String
    private let model: String
    private let state: OSAllocatedUnfairLock<State>

    init(key: String, model: String, voice: AICallVoiceChoice) {
        self.key = key
        self.model = model
        state = OSAllocatedUnfairLock(initialState: State(voice: voice))
    }

    // MARK: Connections

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        state.withLock { $0.context = context }
        let history = AICallTranscript()
        var failures = 0
        /// Something said before a reconnect still needs an answer.
        var owed = false
        /// The voice a reconnect was already tried for.
        var redialled: String?
        while true {
            let started = ContinuousClock.now
            var request = URLRequest(url: AICallServer.url("wss://\(Self.server)/realtime?model=\(model)"),
                                     timeoutInterval: 15)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let socket = AICallSocket(request, log: hooks.log)
            let closing = state.withLock { state -> Bool in
                state.socket = socket
                state.ready = false
                state.updates = 0
                state.speaking = false
                state.responding = false
                state.owes = false
                state.awaiting = false
                if !state.turn { state.recent = Data() }
                state.before = history.text(limit: 12_000)
                if !state.closing { update(&state) }
                return state.closing
            }
            if closing { return socket.close() }
            // A server that takes the connection and then says nothing.
            let silence = Task { [state] in
                try await Task.sleep(for: .seconds(10))
                if !state.withLock({ $0.ready }) { socket.close() }
            }
            defer { silence.cancel() }

            var talk = Talk(history: history, owed: owed, redialled: redialled)
            var answered = false
            var why: String
            while true {
                let event: [String: Any]
                do { event = try await socket.receive() } catch {
                    why = socket.failure(error).message
                    break
                }
                answered = true
                if let reason = try process(event, socket: socket, talk: &talk, hooks: hooks) {
                    why = reason
                    break
                }
            }
            socket.close()
            let (ready, unanswered, turn, over) = state.withLock { state in
                defer { state.ready = false }
                return (state.ready, state.responding || state.awaiting, state.turn, state.closing)
            }
            talk.release(hooks)
            if over { return }
            if ready, ContinuousClock.now - started > .seconds(30) { failures = 0 }
            if !answered, let refusal = await Self.refusal(key: key, failure: why) { throw refusal }
            // The first connection fails soon; a call under way is worth waiting for.
            guard failures < (history.turns.isEmpty ? 2 : Self.retries.count) else { throw AICallFailure(message: why) }
            redialled = talk.redialled
            // His own turn is said again, and gets its answer by itself.
            if ready {
                owed = !turn && (unanswered || !talk.calls.isEmpty || history.turns.last?.speaker == .caller)
            }
            hooks.log("Reconnecting (\(why))")
            try? await Task.sleep(for: .seconds(Self.retries[failures]))
            failures += 1
            if state.withLock({ $0.closing }) { return }
        }
    }

    /// Why xAI does not let the call in. The socket only knows the HTTP
    /// status, so ask an ordinary endpoint for the words. nil: not a
    /// refusal, worth another try.
    private static func refusal(key: String, failure: String) async -> AICallFailure? {
        do { _ = try await get("tts/voices", key: key) } catch let refusal as AICallFailure { return refusal } catch { return nil }
        for (status, meaning) in [("402", "no credit left"), ("403", "no credit or no access to this model"),
                                  ("404", "no such model"), ("429", "too many calls or no credit")]
        where failure.contains("[HTTP \(status)]") {
            return AICallFailure(message: "xAI refused the call: \(meaning) (console.x.ai). \(failure)")
        }
        return nil
    }

    // MARK: Events

    /// What one connection's events add up to. Only `run` touches it.
    private struct Talk {
        let history: AICallTranscript
        let owed: Bool
        var redialled: String?
        var calls: [Task<(String, String), Never>] = []
        var response: String?
        /// The answer he talked over: what still arrives of it is dropped.
        var dropped: String?
        /// The answer's audio: its item, when it begins to sound, how much there is.
        var item: String?
        var itemStart = ContinuousClock.now
        var itemLength = Duration.zero
        /// When everything handed to the player will have sounded.
        var soundEnds = ContinuousClock.now
        /// Waits for the answer to end: xAI ignores it earlier.
        var truncation: (item: String, milliseconds: Int)?
        /// His words arrive after the answer to them began: the answer's
        /// text waits (not for ever), so the transcript stays in order.
        var transcribing: ContinuousClock.Instant?
        var held = ""
        var callerItem: String?
        var callerText = ""

        mutating func play(_ audio: Data, item id: String?, rate: Double) {
            let start = max(ContinuousClock.now, soundEnds)
            let length = Duration.seconds(Double(audio.count / 2) / rate)
            if id != item {
                item = id
                itemStart = start
                itemLength = .zero
            }
            itemLength += length
            soundEnds = start + length
        }

        /// He began to talk: how much of the answer had sounded by now.
        mutating func interrupt() {
            let now = ContinuousClock.now
            dropped = response
            guard let item else { return held = "" }
            guard now < soundEnds else { return }
            let heard = min(max(now - itemStart, .zero), itemLength)
            if heard < .milliseconds(300) { held = "" } // He never heard it.
            truncation = (item, Int(heard / .milliseconds(1)))
            soundEnds = now
            self.item = nil
        }

        func say(_ speaker: AICallSpeaker, _ text: String, _ hooks: AICallHooks) {
            history.add(speaker, text)
            hooks.heard(speaker, text)
        }

        mutating func release(_ hooks: AICallHooks) {
            transcribing = nil
            say(.assistant, held, hooks)
            held = ""
        }
    }

    /// Returns why the connection has to be made again, if it has.
    private func process(_ event: [String: Any], socket: AICallSocket, talk: inout Talk,
                         hooks: AICallHooks) throws -> String? {
        switch jsonString(event["type"]) {
        case "session.updated":
            return updated(event["session"] as? [String: Any] ?? [:], socket: socket, talk: &talk, hooks: hooks)
        case "ping":
            socket.send(["type": "pong", "ping_timestamp": event["ping_timestamp"] ?? 0])

        case "input_audio_buffer.speech_started":
            hooks.flush()
            talk.interrupt()
            state.withLock {
                $0.speaking = true
                $0.turn = true
                // xAI stops its answer by itself, and may never say so.
                $0.responding = false
                $0.owes = false
                $0.awaiting = false
            }
            finish(&talk, socket: socket, ask: false) // His turn gets an answer anyway.
        case "input_audio_buffer.speech_stopped":
            state.withLock { $0.speaking = false }
            talk.transcribing = .now
        case "input_audio_buffer.committed":
            truncate(&talk, socket: socket)
        case "conversation.item.input_audio_transcription.completed":
            // The whole turn so far each time: a turn he went on with comes again.
            guard let text = jsonString(event["transcript"]), !text.isEmpty,
                  (jsonString(event["status"]) ?? "completed") == "completed" else { break }
            let item = jsonString(event["item_id"])
            let known = item != nil && item == talk.callerItem ? talk.callerText : ""
            talk.callerItem = item
            talk.callerText = text
            let news = text.dropFirst(text.commonPrefix(with: known).count).drop { !$0.isLetter && !$0.isNumber }
            if !news.isEmpty { talk.say(.caller, news + " ", hooks) }
            talk.release(hooks)
            state.withLock { if !$0.speaking { $0.turn = false } }

        case "response.created":
            talk.response = jsonString((event["response"] as? [String: Any])?["id"])
            state.withLock {
                $0.responding = true
                $0.awaiting = false
            }
        case "response.output_audio.delta", "response.audio.delta":
            guard !isDropped(event, talk), let audio = jsonString(event["delta"]).flatMap({ Data(base64Encoded: $0) })
            else { break }
            talk.play(audio, item: jsonString(event["item_id"]), rate: outputRate)
            hooks.play(audio)
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            guard !isDropped(event, talk), let text = jsonString(event["delta"]) else { break }
            guard let since = talk.transcribing else { talk.say(.assistant, text, hooks); break }
            talk.held += text
            if ContinuousClock.now - since > .seconds(3) { talk.release(hooks) }
        case "response.function_call_arguments.done":
            guard !isDropped(event, talk), let callID = jsonString(event["call_id"]), let name = jsonString(event["name"])
            else { break }
            let arguments = jsonString(event["arguments"]) ?? "{}"
            hooks.log("Tool \(name) \(arguments)")
            let tool = hooks.tool
            talk.calls.append(Task { (callID, await tool(name, arguments)) })
        case "response.done":
            truncate(&talk, socket: socket)
            let response = event["response"] as? [String: Any]
            if let status = jsonString(response?["status"]), status != "completed", status != "cancelled" {
                hooks.log("Answer \(status): \(response?["status_details"] ?? "no details")")
            }
            // The end of an answer he talked over says nothing about the next one.
            if let id = jsonString(response?["id"]), id == talk.dropped { break }
            // Answered, and no words of his are still to come.
            let settled = talk.transcribing == nil
            let owes = state.withLock { state in
                defer { state.responding = false; state.owes = false }
                if settled, !state.speaking { state.turn = false }
                return state.owes && !state.speaking
            }
            if !talk.calls.isEmpty { finish(&talk, socket: socket, ask: true) }
            else if owes { socket.send(["type": "response.create"]) }

        case "error":
            return try failed(event, hooks: hooks)
        default: break
        }
        return nil
    }

    private func isDropped(_ event: [String: Any], _ talk: Talk) -> Bool {
        guard let id = jsonString(event["response_id"]) else { return false }
        return id == talk.dropped
    }

    private func updated(_ session: [String: Any], socket: AICallSocket, talk: inout Talk, hooks: AICallHooks) -> String? {
        let echoed = jsonString(session["voice"])
        let (first, wanted, latest, fresh) = state.withLock { state in
            state.updates = max(0, state.updates - 1)
            defer {
                if !state.ready {
                    state.ready = true
                    // In 100 ms pieces, before anything newer from the microphone.
                    var rest = state.recent[...]
                    while !rest.isEmpty {
                        Self.append(Data(rest.prefix(4_800)), to: socket)
                        rest = rest.dropFirst(4_800)
                    }
                }
            }
            return (!state.ready, state.voice.voice, state.updates == 0, state.before.isEmpty)
        }
        if first {
            hooks.log((fresh ? "Session started" : "Session resumed") + ", voice \(echoed ?? "?"), "
                + "silence \((session["turn_detection"] as? [String: Any])?["silence_duration_ms"] ?? "not stated")")
            // The greeting, or the answer the lost connection still owed.
            if fresh { socket.send(["type": "response.create"]) }
            else if talk.owed { resume(socket) }
            else { state.withLock { $0.voiceNews = "" } } // He is about to be heard again.
        }
        guard latest else { return nil }
        guard let echoed, echoed.lowercased() != wanted.lowercased() else {
            state.withLock { $0.goodVoice = wanted }
            return nil
        }
        guard talk.redialled != wanted else {
            hooks.log("xAI speaks with \(echoed), not \(wanted)")
            return nil
        }
        // The voice is fixed for the connection after all: make another.
        talk.redialled = wanted
        state.withLock { $0.voiceNews = " Твой голос только что сменился по его просьбе: скажи новым пару слов." }
        return "voice \(wanted) needs a new connection"
    }

    private func failed(_ event: [String: Any], hooks: AICallHooks) throws -> String? {
        // The reference nests the details; xAI's own iOS sample reads them flat.
        let error = event["error"] as? [String: Any] ?? event
        let code = jsonString(error["code"]) ?? jsonString(error["type"]) ?? ""
        let message = jsonString(error["message"]) ?? "\(event)"
        hooks.log("Error \(code): \(message)")
        let ends = ["max_duration", "timeout"]
        if ends.contains(code) || ends.contains(jsonString(error["type"]) ?? "") { return "xAI ended the session: \(code)" }
        let aboutVoice = (code + message + (jsonString(error["param"]) ?? "")).lowercased().contains("voice")
        return try state.withLock { state -> String? in
            if state.ready {
                guard aboutVoice, state.updates > 0 else { return nil }
                return "the voice did not change"
            }
            // The session was refused: without what may have caused it.
            if aboutVoice, state.voice.voice != state.goodVoice {
                state.voice.voice = state.goodVoice
                state.voiceNews = " Голос, о котором он просил, включить не вышло, хотя ты мог сказать иначе: так и скажи."
            } else if !state.plainTurns, state.context?.patient == true {
                state.plainTurns = true
            } else {
                throw AICallFailure(message: "xAI: \(message)")
            }
            state.updates = 0
            update(&state)
            return nil
        }
    }

    /// Gives back the tools' results, then asks for the answer to them: once
    /// for all, and not while he talks.
    private func finish(_ talk: inout Talk, socket: AICallSocket, ask: Bool) {
        guard !talk.calls.isEmpty else { return }
        let pending = talk.calls
        talk.calls = []
        if ask { state.withLock { $0.awaiting = true } }
        Task { [state] in
            for call in pending {
                let (callID, output) = await call.value
                socket.send(["type": "conversation.item.create",
                             "item": ["type": "function_call_output", "call_id": callID, "output": output]])
            }
            guard ask else { return }
            let now = state.withLock { state -> Bool in
                guard state.socket === socket, !state.speaking else { return false }
                if state.responding { state.owes = true }
                return !state.responding
            }
            if now { socket.send(["type": "response.create"]) }
        }
    }

    /// Tells xAI how much of its answer he heard.
    private func truncate(_ talk: inout Talk, socket: AICallSocket) {
        guard let cut = talk.truncation else { return }
        talk.truncation = nil
        socket.send(["type": "conversation.item.truncate", "item_id": cut.item, "content_index": 0,
                     "audio_end_ms": cut.milliseconds])
    }

    // MARK: Session

    /// Sends the whole session, so it does not matter whether xAI merges.
    private func update(_ state: inout State) {
        guard let socket = state.socket, let context = state.context else { return }
        state.updates += 1
        var turns: [String: Any] = ["type": "server_vad"]
        if context.patient, !state.plainTurns { turns["silence_duration_ms"] = Self.patientSilence }
        socket.send(["type": "session.update", "session": [
            "instructions": instructions(context, before: state.before),
            "voice": state.voice.voice,
            "turn_detection": turns,
            "audio": [
                "input": ["format": ["type": "audio/pcm", "rate": 24_000],
                          "transcription": ["language_hint": "ru"]],
                "output": ["format": ["type": "audio/pcm", "rate": 24_000], "speed": state.voice.speed],
            ],
            "tools": AICallTools.definitions.map {
                ["type": "function", "name": $0.name, "description": $0.description, "parameters": $0.parameters]
            },
        ] as [String: Any]])
    }

    private func instructions(_ context: AICallContext, before conversation: String) -> String {
        guard !conversation.isEmpty else { return AICallPrompt.single(context) }
        return """
            \(AICallPrompt.single(context))

            Этот звонок уже идёт: не здоровайся снова, продолжай разговор. Расшифровка его начала \
            («Я» — он, «ИИ» — ты):
            \(conversation)
            """
    }

    /// The answer the lost connection owed. What it needs to know is only in
    /// this response's instructions: the session's stay for the whole call.
    private func resume(_ socket: AICallSocket) {
        let text = state.withLock { state -> String in
            defer { state.voiceNews = "" }
            guard let context = state.context else { return "" }
            return instructions(context, before: state.before) + """


                Сейчас связь на миг прервалась и восстановилась; о связи не говори. Если последняя реплика его — \
                ответь на неё; если твоя оборвана — договори.\(state.voiceNews)
                """
        }
        socket.send(["type": "response.create", "response": ["instructions": text]])
    }

    func change(_ voice: AICallVoiceChoice) -> Bool {
        state.withLock { state in
            guard !state.closing else { return false }
            state.voice = voice
            // Between two connections, the next one starts with it.
            if state.ready || state.updates > 0 { update(&state) }
            return true
        }
    }

    func send(audio: Data) {
        state.withLock { state in
            guard !state.closing else { return }
            // Before the greeting there is nobody to talk to yet.
            guard state.ready || !state.before.isEmpty else { return }
            state.keep(audio)
            if state.ready, let socket = state.socket { Self.append(audio, to: socket) }
        }
    }

    private static func append(_ audio: Data, to socket: AICallSocket) {
        socket.send(text: #"{"type":"input_audio_buffer.append","audio":""# + base64Audio(audio) + #""}"#)
    }

    func close() {
        let socket = state.withLock { state -> AICallSocket? in
            state.closing = true
            return state.socket
        }
        socket?.close()
    }

    // MARK: Voices

    /// xAI's list and the account's own (cloned) voices, which come first.
    static func loadVoices(key: String) async throws -> [AICallVoice] {
        let listed = (try await get("tts/voices", key: key)["voices"] as? [[String: Any]] ?? []).compactMap { voice in
            jsonString(voice["voice_id"]).map { AICallVoice(id: $0, name: jsonString(voice["name"]) ?? $0) }
        }
        // Not every account and country has them: no reason to fail.
        let own = ((try? await get("custom-voices?limit=1000", key: key))?["voices"] as? [[String: Any]] ?? [])
            .compactMap { voice -> AICallVoice? in
                guard let id = jsonString(voice["voice_id"]) else { return nil }
                let gender = ["male": "мужской", "female": "женский"][jsonString(voice["gender"]) ?? ""]
                return AICallVoice(id: id, name: jsonString(voice["name"]) ?? id,
                                   detail: ["свой", gender].compactMap { $0 }.joined(separator: ", "), cloned: true)
            }
        let ids = Set(listed.map(\.id))
        let known = Set(voices.map(\.id))
        return own + voices.filter { ids.contains($0.id) } + listed.filter { !known.contains($0.id) }
    }

    static func deleteVoice(key: String, id: String) async throws {
        _ = try await get("custom-voices/\(id)", method: "DELETE", key: key)
    }

    private static func get(_ path: String, method: String = "GET", key: String) async throws -> [String: Any] {
        var request = URLRequest(url: AICallServer.url("https://\(server)/\(path)"), timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // The server's own trouble is not a refusal: `URLError`, so the call tries again.
        if status >= 500 { throw URLError(.badServerResponse) }
        guard status == 200 else {
            let words = jsonString(body["error"]) ?? jsonString((body["error"] as? [String: Any])?["message"]) ?? "refused"
            throw AICallFailure(message: "xAI: \(words) [HTTP \(status)]")
        }
        return body
    }
}
