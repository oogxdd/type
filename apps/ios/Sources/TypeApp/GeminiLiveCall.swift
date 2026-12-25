import Foundation
import os

// MARK: - Google Gemini Live

/// `gemini-3.8-live` or `gemini-4-live` over the Live API's
/// `BidiGenerateContent` WebSocket: 16 kHz in, 24 kHz out, the model calls
/// the tools itself (`toolCall` → `toolResponse`).
///
/// A connection ends after about 10 minutes (3.8) or an hour (4), and the
/// voice is fixed while it is open. In both cases the call moves to a new
/// connection and hands it the conversation so far as text. Google's own
/// session resumption would do it too, but keeps the conversation, audio
/// included, on its servers for up to 24 hours; this keeps it on the phone.
/// docs/ai-call/google.md has the protocol notes and links.
final class GeminiLiveCall: AICallProvider, @unchecked Sendable {
    /// The 30 voices both models have; all of them speak Russian. The calm
    /// ones come first.
    static let voices = [
        AICallVoice(id: "Sulafat", name: "Sulafat", detail: "женский, тёплый"),
        AICallVoice(id: "Vindemiatrix", name: "Vindemiatrix", detail: "женский, мягкий"),
        AICallVoice(id: "Achernar", name: "Achernar", detail: "женский, тихий"),
        AICallVoice(id: "Umbriel", name: "Umbriel", detail: "мужской, спокойный"),
        AICallVoice(id: "Algieba", name: "Algieba", detail: "мужской, плавный"),
        AICallVoice(id: "Achird", name: "Achird", detail: "мужской, дружелюбный"),
        AICallVoice(id: "Schedar", name: "Schedar", detail: "мужской, ровный"),
        AICallVoice(id: "Despina", name: "Despina", detail: "женский, плавный"),
        AICallVoice(id: "Callirrhoe", name: "Callirrhoe", detail: "женский, непринуждённый"),
        AICallVoice(id: "Gacrux", name: "Gacrux", detail: "женский, зрелый"),
        AICallVoice(id: "Enceladus", name: "Enceladus", detail: "мужской, с придыханием"),
        AICallVoice(id: "Zubenelgenubi", name: "Zubenelgenubi", detail: "мужской, простой"),
        AICallVoice(id: "Aoede", name: "Aoede", detail: "женский, лёгкий"),
        AICallVoice(id: "Algenib", name: "Algenib", detail: "мужской, хрипловатый"),
        AICallVoice(id: "Charon", name: "Charon", detail: "мужской, рассудительный"),
        AICallVoice(id: "Rasalgethi", name: "Rasalgethi", detail: "мужской, рассудительный"),
        AICallVoice(id: "Sadaltager", name: "Sadaltager", detail: "мужской, знающий"),
        AICallVoice(id: "Iapetus", name: "Iapetus", detail: "мужской, ясный"),
        AICallVoice(id: "Erinome", name: "Erinome", detail: "женский, ясный"),
        AICallVoice(id: "Kore", name: "Kore", detail: "женский, твёрдый"),
        AICallVoice(id: "Orus", name: "Orus", detail: "мужской, твёрдый"),
        AICallVoice(id: "Alnilam", name: "Alnilam", detail: "мужской, твёрдый"),
        AICallVoice(id: "Pulcherrima", name: "Pulcherrima", detail: "женский, напористый"),
        AICallVoice(id: "Zephyr", name: "Zephyr", detail: "женский, звонкий"),
        AICallVoice(id: "Autonoe", name: "Autonoe", detail: "женский, звонкий"),
        AICallVoice(id: "Leda", name: "Leda", detail: "женский, юный"),
        AICallVoice(id: "Puck", name: "Puck", detail: "мужской, бодрый"),
        AICallVoice(id: "Laomedeia", name: "Laomedeia", detail: "женский, бодрый"),
        AICallVoice(id: "Sadachbia", name: "Sadachbia", detail: "мужской, оживлённый"),
        AICallVoice(id: "Fenrir", name: "Fenrir", detail: "мужской, взволнованный"),
    ]
    /// The API has no speed; the manner goes into the instructions. No
    /// `cloning`: Google wants a second recording, of the speaker reading a
    /// consent phrase, and allows copies in a call only from its $1,000 tier.
    static let controls = AICallVoiceControls(style: true, midCall: true)

    let inputRate = 16_000.0
    let outputRate = 24_000.0
    private let key: String
    private let model: String
    private let state: OSAllocatedUnfairLock<State>

    private struct State {
        var voice: AICallVoiceChoice
        var socket: AICallSocket?
        /// Set up, and given the conversation so far: audio goes straight in.
        var ready = false
        var closing = false
        /// This connection was closed to open another.
        var leaving = false
        /// Another connection is needed: the server is about to end this
        /// one, or the voice changed.
        var renew = false
        /// The model is in the middle of an answer.
        var speaking = false
        /// Its words in this answer, not yet passed on.
        var words = ""
        var memory = Memory()
        var tools: [String: Task<Void, Never>] = [:]
        /// The caller's audio while there is no connection.
        var held: [Data] = []
        var usage = (prompt: 0, response: 0)
    }

    init(key: String, model: String, voice: AICallVoiceChoice) {
        self.key = key
        self.model = model
        var voice = voice
        if !Self.has(voice.voice, model) { voice.voice = Self.voices[0].id }
        state = OSAllocatedUnfairLock(initialState: State(voice: voice))
    }

    /// Gemini 3.8 has only the 30 voices above.
    private static func has(_ voice: String, _ model: String) -> Bool {
        !voice.isEmpty && (model != AICallModel.gemini38.rawValue || voices.contains { $0.id == voice })
    }

    // MARK: Connections

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        // What to go back to when the server refuses a voice.
        var accepted = AICallVoiceChoice(voice: Self.voices[0].id)
        var talked = false
        var failures = 0
        while true {
            // A result that comes after the connection it was for goes to
            // the next one with the rest of the conversation.
            for tool in state.withLock({ Array($0.tools.values) }) { await tool.value }
            guard let (socket, voice, resuming, unfinished) = connect(hooks) else { return finish(hooks) }
            socket.send(["setup": setup(context, voice: voice, resuming: resuming)])
            let watchdog = Task { [weak self] in
                try await Task.sleep(for: .seconds(10))
                if self?.state.withLock({ $0.socket === socket && !$0.ready }) == true { socket.close() }
            }
            var readySince: ContinuousClock.Instant?
            do {
                while true {
                    let event = try await socket.receive()
                    if event["setupComplete"] != nil {
                        watchdog.cancel()
                        readySince = .now
                        talked = true
                        accepted = voice
                        hooks.log(resuming ? "Conversation moved to a new connection, voice \(voice.voice)" : "Session started, voice \(voice.voice)")
                        begin(socket, context: context, resuming: resuming, unfinished: unfinished)
                    }
                    process(event, socket: socket, hooks: hooks)
                }
            } catch {
                watchdog.cancel()
                passOn(hooks)
                let (closing, leaving) = state.withLock { state in
                    state.ready = false
                    return (state.closing, state.leaving)
                }
                if closing { return finish(hooks) }
                if leaving { continue }
                let failure = Self.explain(socket.failure(error), model)
                if readySince == nil, voice.voice != accepted.voice { // Perhaps the voice was refused.
                    hooks.log("Voice \(voice.voice) did not connect, trying \(accepted.voice): \(failure.message)")
                    state.withLock { [accepted] in $0.voice = accepted }
                    continue
                }
                if let readySince, .now - readySince > .seconds(30) { failures = 0 }
                guard talked, failures < 6 else { throw failure }
                hooks.log("Reconnecting (\(failure.message))")
                for _ in 0..<(1 << failures) where !state.withLock({ $0.closing }) {
                    try await Task.sleep(for: .milliseconds(250))
                }
                failures += 1
            }
        }
    }

    /// nil after a hang-up.
    private func connect(_ hooks: AICallHooks)
        -> (socket: AICallSocket, voice: AICallVoiceChoice, resuming: Bool, unfinished: Bool)? {
        var request = URLRequest(url: AICallServer.url("wss://generativelanguage.googleapis.com/ws/"
            + "google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"))
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let socket = AICallSocket(request, log: hooks.log)
        let next = state.withLock { state -> (AICallSocket, AICallVoiceChoice, Bool, Bool)? in
            guard !state.closing else { return nil }
            // Something waits for an answer: a tool's result, an answer that
            // was cut off, or his words when the line broke. In a planned
            // move he is still talking, and the rest of it is on its way.
            let unfinished = state.speaking || state.memory.endsWithResult
                || (state.memory.endsWithCaller && !state.leaving)
            state.socket = socket
            state.leaving = false
            state.renew = false
            state.speaking = false
            return (socket, state.voice, !state.memory.isEmpty, unfinished)
        }
        if next == nil { socket.close() }
        return next
    }

    /// The first thing after the setup: the greeting, or the conversation
    /// so far; then the audio held meanwhile.
    private func begin(_ socket: AICallSocket, context: AICallContext, resuming: Bool, unfinished: Bool) {
        if resuming {
            let memory = state.withLock { $0.memory }
            socket.send(["clientContent": ["turns": memory.contents, "turnComplete": true] as [String: Any]])
            if unfinished {
                socket.send(["realtimeInput": ["text": "(Служебное: соединение обновилось, он этого не заметил. "
                    + "Не упоминай об этом и не здоровайся. Если он ждёт ответа — ответь; если не договорил — "
                    + "молчи и слушай.)"]])
            }
        } else {
            socket.send(["realtimeInput": ["text": AICallPrompt.greeting(context)]])
        }
        state.withLock { state in
            // Under the lock, so that newer audio cannot get ahead.
            for audio in state.held { Self.send(audio, to: socket) }
            state.held = []
            state.ready = true
        }
        leaveIfQuiet() // The voice may have changed again meanwhile.
    }

    /// Moves to a new connection, if one is needed, when nobody is talking.
    private func leaveIfQuiet(afterTool: Bool = false) {
        let socket = state.withLock { state -> AICallSocket? in
            guard state.renew, state.ready, state.tools.isEmpty,
                  afterTool || !(state.speaking || state.memory.endsWithCaller) else { return nil }
            return state.socket
        }
        if let socket { leave(socket) }
    }

    private func leave(_ socket: AICallSocket) {
        let current = state.withLock { state -> Bool in
            guard state.socket === socket, !state.leaving, !state.closing else { return false }
            state.leaving = true
            state.ready = false
            return true
        }
        if current { socket.close() }
    }

    // MARK: Events

    private func process(_ event: [String: Any], socket: AICallSocket, hooks: AICallHooks) {
        if let content = event["serverContent"] as? [String: Any] {
            if content["interrupted"] as? Bool == true {
                hooks.flush()
                state.withLock { $0.speaking = false }
                passOn(hooks)
            }
            let parts = (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            for part in parts {
                guard let data = (part["inlineData"] as? [String: Any]).flatMap({ jsonString($0["data"]) })
                    .flatMap({ Data(base64Encoded: $0) }), !data.isEmpty else { continue }
                state.withLock { $0.speaking = true }
                hooks.play(data)
            }
            if let text = (content["inputTranscription"] as? [String: Any]).flatMap({ jsonString($0["text"]) }) {
                state.withLock { $0.memory.add(.caller, text) }
                hooks.heard(.caller, text)
            }
            if let text = (content["outputTranscription"] as? [String: Any]).flatMap({ jsonString($0["text"]) }) {
                state.withLock { $0.words += text }
            }
            if content["turnComplete"] as? Bool == true {
                state.withLock { $0.speaking = false }
                passOn(hooks)
                leaveIfQuiet()
            }
        }
        if let calls = (event["toolCall"] as? [String: Any])?["functionCalls"] as? [[String: Any]] {
            passOn(hooks)
            for call in calls { run(call, socket: socket, hooks: hooks) }
        }
        // He talked over the call: the server no longer wants the result.
        for id in (event["toolCallCancellation"] as? [String: Any])?["ids"] as? [String] ?? [] {
            state.withLock { $0.tools[id]?.cancel() }
        }
        if let goAway = event["goAway"] as? [String: Any] {
            let left = jsonString(goAway["timeLeft"]).flatMap { Double($0.dropLast()) } ?? 10 // "50s"
            hooks.log("The server ends this connection in \(Int(left)) s")
            state.withLock { $0.renew = true }
            leaveIfQuiet()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(left - 5, 0.5)))
                self?.leave(socket)
            }
        }
        if let usage = event["usageMetadata"] as? [String: Any] {
            let prompt = usage["promptTokenCount"] as? Int ?? 0, response = usage["responseTokenCount"] as? Int ?? 0
            state.withLock {
                $0.usage.prompt += prompt
                $0.usage.response += response
            }
        }
    }

    private func run(_ call: [String: Any], socket: AICallSocket, hooks: AICallHooks) {
        guard let name = jsonString(call["name"]) else { return }
        let id = jsonString(call["id"])
        let slot = id ?? UUID().uuidString
        let arguments = (call["args"] as? [String: Any])
            .flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        hooks.log("Tool \(name) \(arguments)")
        state.withLock { state in
            state.tools[slot] = Task { [weak self] in
                let output = await hooks.tool(name, arguments)
                guard let self else { return }
                let cancelled = Task.isCancelled
                let (current, renew) = self.state.withLock { state in
                    state.tools[slot] = nil
                    if !cancelled { state.memory.add(result: output, of: name, arguments) }
                    return (state.socket === socket && state.ready, state.renew)
                }
                guard current else { return }
                // The next connection gets the result with the conversation.
                if renew { return self.leaveIfQuiet(afterTool: true) }
                guard !cancelled else { return }
                let result: Any = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) ?? output
                var response: [String: Any] = ["name": name, "response": ["output": result]]
                if let id { response["id"] = id }
                socket.send(["toolResponse": ["functionResponses": [response]]])
            }
        }
    }

    /// The model's words, once its answer is over: the caller's transcript
    /// has no set order against them and may come later than their start.
    private func passOn(_ hooks: AICallHooks) {
        let words = state.withLock { state -> String in
            defer { state.words = "" }
            state.memory.add(.assistant, state.words)
            return state.words
        }
        if !words.isEmpty { hooks.heard(.assistant, words) }
    }

    /// Google bills every turn for the whole context again.
    private func finish(_ hooks: AICallHooks) {
        let usage = state.withLock { $0.usage }
        if usage.prompt > 0 { hooks.log("Tokens, all turns together: \(usage.prompt) in, \(usage.response) out") }
    }

    /// The common refusals in plain words.
    private static func explain(_ failure: AICallFailure, _ model: String) -> AICallFailure {
        let text = failure.message.lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        let reason = if has("api key", "unauthenticated", "[http 401]") { "Google did not accept the key" }
            else if has("quota", "exhausted", "billing", "credit") { "Google: no quota or credit left on this key's project" }
            else if has("not found", "permission", "[http 403]") { "This key has no access to \(model)" }
            else { "" }
        return reason.isEmpty ? failure : AICallFailure(message: "\(reason): \(failure.message)")
    }

    // MARK: Setup

    private func setup(_ context: AICallContext, voice: AICallVoiceChoice, resuming: Bool) -> [String: Any] {
        var instructions = [AICallPrompt.single(context)]
        if context.patient { instructions.append(Self.patience) }
        if !voice.style.isEmpty { instructions.append("Манера речи, о которой он попросил: \(voice.style)") }
        if resuming { instructions.append("Разговор уже идёт, вы уже поздоровались: просто продолжай его.") }
        var setup: [String: Any] = [
            "model": "models/\(model)",
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": [
                    // Without it the voices speak with an American accent.
                    "languageCode": "ru-RU",
                    "voiceConfig": voice.voice.hasPrefix("voice") // voice_…: the account's own.
                        ? ["voice": voice.voice] : ["prebuiltVoiceConfig": ["voiceName": voice.voice]],
                ] as [String: Any],
            ] as [String: Any],
            "systemInstruction": ["parts": instructions.map { ["text": $0] }],
            "tools": [["functionDeclarations": AICallTools.definitions.map { tool -> [String: Any] in
                var declaration: [String: Any] = ["name": tool.name, "description": tool.description,
                                                  "behavior": "BLOCKING"]
                // A function without arguments has no schema.
                let parameters = AICallTools.gemini(tool.parameters)
                if parameters["properties"] != nil { declaration["parameters"] = parameters }
                return declaration
            }]],
            "inputAudioTranscription": ["languageCodes": ["ru-RU", "en-US"]],
            "outputAudioTranscription": [String: Any](),
            // Lifts the 15-minute limit, and the price of a long call: a
            // second of audio is 25 tokens, paid for again in every turn.
            "contextWindowCompression": ["triggerTokens": "40000", "slidingWindow": ["targetTokens": "20000"]]
                as [String: Any],
        ]
        if context.patient {
            setup["realtimeInputConfig"] = ["automaticActivityDetection": [
                "endOfSpeechSensitivity": "END_SENSITIVITY_LOW", "silenceDurationMs": 2_000,
            ] as [String: Any]]
        }
        if resuming { setup["historyConfig"] = ["initialHistoryInClientContent": true] }
        return setup
    }

    /// Both models may leave a turn without an answer ("proactive audio" is
    /// always on), so a pause longer than the detector's can stay a pause.
    private static let patience = """
        Это неспешный разговор: он думает вслух и подолгу молчит. Пауза — не вопрос и не приглашение говорить. \
        Если он не договорил мысль и ни о чём не спросил, промолчи или отзовись одним-двумя словами. \
        Не подгоняй его и не спрашивай, здесь ли он.
        """

    // MARK: The call's side

    func send(audio: Data) {
        state.withLock { state in
            if state.ready, let socket = state.socket { return Self.send(audio, to: socket) }
            guard !state.closing, !state.memory.isEmpty else { return }
            state.held.append(audio)
            while state.held.reduce(0, { $0 + $1.count }) > 320_000 { state.held.removeFirst() } // 10 s
        }
    }

    private static func send(_ audio: Data, to socket: AICallSocket) {
        socket.send(text: #"{"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":""#
            + base64Audio(audio) + #""}}}"#)
    }

    /// The next connection speaks with it; it opens in the first quiet
    /// moment, or as soon as the tool that asked for it is done.
    func change(_ voice: AICallVoiceChoice) -> Bool {
        guard Self.has(voice.voice, model) else { return false }
        state.withLock {
            $0.voice = voice
            $0.renew = true
        }
        leaveIfQuiet()
        return true
    }

    func close() {
        let socket = state.withLock { state -> AICallSocket? in
            state.closing = true
            return state.socket
        }
        socket?.close()
    }

    // MARK: Voices

    /// The account's own voices (copied in Google AI Studio) and Google's
    /// Russian ones, then the 30 above. Gemini 4 only: 3.8 has no others.
    static func loadVoices(key: String) async throws -> [AICallVoice] {
        guard AICallModel.current != .gemini38 else { return voices }
        async let own = list("type=replicated", key: key)
        async let russian = list("type=prebuilt&language_code=ru-RU&language_code=ru", key: key)
        let known = Set(voices.map(\.id))
        // Copies are for paid projects; without them the rest still counts.
        return try await ((try? own) ?? []) + russian.filter { !known.contains($0.id) } + voices
    }

    static func deleteVoice(key: String, id: String) async throws {
        _ = try await request("voices/\(id)", method: "DELETE", key: key)
    }

    private static func request(_ path: String, method: String = "GET", key: String) async throws -> Data {
        var request = URLRequest(url: AICallServer.url("https://generativelanguage.googleapis.com/v1beta/\(path)"))
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let error = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any]
            let failure = AICallFailure(message: "\(jsonString(error?["message"]) ?? "") [HTTP \(status)]")
            throw status == 404 ? failure : explain(failure, "the voices")
        }
        return data
    }

    private static func list(_ filter: String, key: String) async throws -> [AICallVoice] {
        struct Page: Decodable {
            struct Voice: Decodable {
                let id: String?
                let type: String?
                let display_name: String?
                let gender: String?
                let pitch: String?
                let persona: String?
            }
            let voices: [Voice]?
            let next_page_token: String?
        }
        var result: [AICallVoice] = []
        var token = ""
        repeat {
            let data = try await request("voices?page_size=1000&\(filter)" + (token.isEmpty ? "" : "&page_token=\(token)"),
                                         key: key)
            let page = try JSONDecoder().decode(Page.self, from: data)
            for voice in page.voices ?? [] {
                guard let id = voice.id else { continue }
                let gender = ["female": "женский", "male": "мужской"][voice.gender?.lowercased() ?? ""]
                let pitch = ["low": "низкий", "medium": "средний", "high": "высокий"][voice.pitch?.lowercased() ?? ""]
                result.append(AICallVoice(id: id, name: voice.display_name ?? id,
                                          detail: [gender, pitch, voice.persona].compactMap(\.self).joined(separator: ", "),
                                          cloned: voice.type == "replicated" ? true : nil))
            }
            token = page.next_page_token?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        } while !token.isEmpty
        return result
    }
}

/// The conversation as text, for the next connection.
private struct Memory {
    private struct Turn {
        let role: String
        var text: String
        /// More of the same speaker's words may be added.
        var open = true
    }

    private var turns: [Turn] = []

    var isEmpty: Bool { turns.isEmpty }
    /// The model has not answered yet.
    var endsWithCaller: Bool { turns.last?.role == "user" }
    var endsWithResult: Bool { turns.last?.open == false }

    mutating func add(_ speaker: AICallSpeaker, _ text: String) {
        guard !text.isEmpty else { return }
        let role = speaker == .caller ? "user" : "model"
        if let last = turns.last, last.open, last.role == role { turns[turns.count - 1].text += text }
        else { turns.append(Turn(role: role, text: text)) }
    }

    /// As the user's words: `clientContent` is documented for text only.
    mutating func add(result: String, of tool: String, _ arguments: String) {
        turns.append(Turn(role: "user", text: "(Функция \(tool) \(arguments) вернула: \(AICallNotes.clip(result, 3_000)))",
                          open: false))
    }

    /// `clientContent.turns`: the last 40,000 characters or so (more than
    /// half an hour of talk), starting with the user.
    var contents: [[String: Any]] {
        var kept: [Turn] = []
        var count = 0
        for turn in turns.reversed() {
            count += turn.text.count
            if count > 40_000, !kept.isEmpty { break }
            kept.append(turn)
        }
        if kept.last?.role == "model" { kept.append(Turn(role: "user", text: "(Начало разговора.)")) }
        return kept.reversed().map { ["role": $0.role, "parts": [["text": $0.text]]] }
    }
}
