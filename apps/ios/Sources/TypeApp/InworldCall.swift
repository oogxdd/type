import Foundation
import os

// MARK: - Inworld

/// Inworld's Realtime API: recognition, a language model and Realtime TTS-2
/// in one WebSocket, on the OpenAI Realtime protocol with Inworld's own
/// settings under `providerData`. docs/ai-call/inworld.md has the facts.
///
/// The server keeps a conversation only as long as its connection, so this
/// keeps what was said and, after a drop, replays it into a new one.
final class InworldCall: AICallProvider, @unchecked Sendable {
    /// The Russian voices of inworld.ai/voices, calm ones first.
    static let voices = [
        AICallVoice(id: "Gleb", name: "Глеб", detail: "мужской, спокойный, приветливый"),
        AICallVoice(id: "Alyona", name: "Алёна", detail: "женский, мягкий, неторопливый"),
        AICallVoice(id: "Rodion", name: "Родион", detail: "мужской, спокойный, чёткий"),
        AICallVoice(id: "Polina", name: "Полина", detail: "женский, молодой, безмятежный"),
        AICallVoice(id: "Yegor", name: "Егор", detail: "мужской, спокойный, собранный"),
        AICallVoice(id: "Yulia", name: "Юлия", detail: "женский, нежный, естественный"),
        AICallVoice(id: "Stepan", name: "Степан", detail: "мужской, основательный, неспешный"),
        AICallVoice(id: "Tamara", name: "Тамара", detail: "женский, тихий, естественный"),
        AICallVoice(id: "Timofey", name: "Тимофей", detail: "мужской, молодой, разговорный"),
        AICallVoice(id: "Galina", name: "Галина", detail: "женский, лёгкий, ободряющий"),
        AICallVoice(id: "Arkady", name: "Аркадий", detail: "мужской, молодой, разговорный"),
        AICallVoice(id: "Snezhana", name: "Снежана", detail: "женский, молодой, ровный"),
        AICallVoice(id: "Lev", name: "Лев", detail: "мужской, уверенный, открытый"),
        AICallVoice(id: "Oksana", name: "Оксана", detail: "женский, сдержанный"),
        AICallVoice(id: "Vadim", name: "Вадим", detail: "мужской, деловой, открытый"),
        AICallVoice(id: "Svetlana", name: "Светлана", detail: "женский, высокий, с придыханием"),
        AICallVoice(id: "Ruslan", name: "Руслан", detail: "мужской, бодрый, оптимистичный"),
        AICallVoice(id: "Nikolai", name: "Николай", detail: "мужской, низкий, размеренный"),
        AICallVoice(id: "Dmitry", name: "Дмитрий", detail: "мужской, низкий, с хрипотцой"),
        AICallVoice(id: "Grigory", name: "Григорий", detail: "мужской, резкий, вежливый"),
        AICallVoice(id: "Elena", name: "Елена", detail: "женский, нейтральный, дикторский"),
    ]
    /// The session takes speed from 0.25, the voices themselves from 0.5.
    static let controls = AICallVoiceControls(speed: 0.5...1.5, style: true, midCall: true)

    /// Runs on Inworld's own servers (no third company gets the notes),
    /// calls functions, and starts to answer in about 0.2 s.
    static let brain = "inworld/models/gemma-4-31b-it"

    let inputRate = 24_000.0
    let outputRate = 24_000.0
    private let key: String

    private struct State {
        var socket: AICallSocket?
        var ready = false
        var closing = false
        var voice: AICallVoiceChoice
        /// The instructions without the manner, which can change.
        var prompt = ""
        /// The caller is talking: his turn will bring the next answer.
        var speaking = false
        /// Something has been heard from the model in this call.
        var spoken = false
        /// Why the call must end, when the server only sent an error.
        var fatal: String?
    }
    private let state: OSAllocatedUnfairLock<State>

    init(key: String, model: String, voice: AICallVoiceChoice) {
        self.key = key
        state = OSAllocatedUnfairLock(initialState: State(voice: voice))
    }

    // MARK: The call

    /// What outlives a connection.
    private struct Talk {
        struct Line { let caller: Bool; let text: String }
        var lines: [Line] = []
        /// Inworld's own summary of what has left its window.
        var memory = ""
        /// The answer being said now.
        var reply = ""
        /// The caller waits for an answer (at first, for the greeting).
        var owed = true
        var started = false

        mutating func add(caller: Bool, _ text: String) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { lines.append(Line(caller: caller, text: text)) }
        }
    }

    /// The connection ended, as opposed to the call failing.
    private struct Dropped: Error { let reason: String }

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        var talk = Talk()
        var drops = 0
        while true {
            let connected = ContinuousClock.now
            do { try await talkOnce(context, hooks, &talk) } catch {
                let (closing, fatal) = state.withLock { ($0.closing, $0.fatal) }
                if closing { return }
                if let fatal { throw AICallFailure(message: Self.explain(fatal)) }
                guard let dropped = error as? Dropped else { throw error }
                if ContinuousClock.now - connected > .seconds(60) { drops = 0 }
                drops += 1
                guard talk.started, drops <= 7, !dropped.reason.contains("[HTTP 4") else {
                    throw AICallFailure(message: Self.explain(dropped.reason))
                }
                hooks.log("Connection lost (\(dropped.reason)), reconnecting")
                talk.add(caller: false, talk.reply)
                talk.reply = ""
            }
            // 0, 1, 2, 4, 8, 8, 8 seconds, in short steps: a hang-up does not wait.
            for _ in 0..<(drops == 1 ? 0 : min(10 << (drops - 2), 80)) {
                try await Task.sleep(for: .milliseconds(100))
                if state.withLock({ $0.closing }) { return }
            }
        }
    }

    /// One connection. Only ever ends by throwing.
    private func talkOnce(_ context: AICallContext, _ hooks: AICallHooks, _ talk: inout Talk) async throws {
        // The session ID is ours to choose; a new one starts empty.
        let address = "wss://api.inworld.ai/api/v1/realtime/session?key=voice-\(UUID().uuidString)&protocol=realtime"
        var request = URLRequest(url: AICallServer.url(address))
        request.setValue("Basic \(Self.credential(key))", forHTTPHeaderField: "Authorization")
        let socket = AICallSocket(request, log: hooks.log)
        defer {
            state.withLock { state in
                state.ready = false
                state.speaking = false
            }
            socket.close()
        }
        let earlier = talk.memory
        let prompt = Self.prompt(context, memory: earlier)
        let hungUp = state.withLock { state -> Bool in
            state.socket = socket
            state.prompt = prompt
            return state.closing
        }
        if hungUp { throw Dropped(reason: "hung up") }

        var queue: [Playing] = []
        var response: String?, cut: String?
        var calls: [Task<(String, String), Never>] = []
        var tags = TagFilter()
        var failures = 0, memoryVersion = 0
        var lastError = ""
        while true {
            let event: [String: Any]
            do { event = try await socket.receive() } catch { throw Dropped(reason: socket.failure(error).message) }
            // What was still on its way from an answer he talked over.
            if let cut, jsonString(event["response_id"]) == cut,
               jsonString(event["type"])?.hasSuffix(".delta") == true { continue }
            switch jsonString(event["type"]) {
            case "session.created":
                let (prompt, voice) = state.withLock { ($0.prompt, $0.voice) }
                socket.send(["type": "session.update", "session": Self.session(prompt, voice, patient: context.patient)])
            case "session.updated":
                if let memory = Self.memory(event), memory.version > memoryVersion {
                    memoryVersion = memory.version
                    talk.memory = [earlier, memory.text].filter { !$0.isEmpty }.joined(separator: "\n")
                }
                let first = state.withLock { state -> Bool in
                    defer { state.ready = true }
                    return !state.ready
                }
                guard first else { break }
                hooks.log(talk.started ? "Session resumed with \(talk.lines.count) lines" : "Session started")
                talk.started = true
                // Models want a caller's message to answer, so he "asks" for the greeting.
                if talk.lines.isEmpty { socket.send(Self.message(caller: true, AICallPrompt.greeting(context))) }
                for line in talk.lines.suffix(60) { socket.send(Self.message(caller: line.caller, line.text)) }
                if talk.owed { socket.send(["type": "response.create"]) }
            case "response.created":
                response = jsonString((event["response"] as? [String: Any])?["id"])
                tags = TagFilter()
            case "response.output_audio.delta":
                guard let audio = jsonString(event["delta"]).flatMap({ Data(base64Encoded: $0) }), !audio.isEmpty else { break }
                state.withLock { $0.spoken = true }
                Playing.add(Double(audio.count) / 2 / outputRate, of: event, to: &queue)
                hooks.play(audio)
            case "response.output_audio_transcript.delta":
                let text = tags.spoken(jsonString(event["delta"]) ?? "")
                talk.reply += text
                hooks.heard(.assistant, text)
            case "input_audio_buffer.speech_started":
                // The server cancels the answer it is still making; it is
                // told here how much of the finished part was heard.
                state.withLock { $0.speaking = true }
                hooks.flush()
                cut = response
                let now = ContinuousClock.now
                for part in queue where part.ends > now {
                    let heard = max(.zero, now - part.begins) / .milliseconds(1)
                    socket.send(["type": "conversation.item.truncate", "item_id": part.item,
                                 "content_index": part.content, "audio_end_ms": Int(heard)])
                }
                queue = []
            case "input_audio_buffer.speech_stopped":
                state.withLock { $0.speaking = false }
            case "conversation.item.input_audio_transcription.completed":
                guard let text = jsonString(event["transcript"]), !text.isEmpty else { break }
                hooks.heard(.caller, text + " ")
                talk.add(caller: true, text)
                talk.owed = true
            case "response.function_call_arguments.done":
                guard let callID = jsonString(event["call_id"]), let name = jsonString(event["name"]) else { break }
                let arguments = jsonString(event["arguments"]).flatMap { $0.isEmpty ? nil : $0 } ?? "{}"
                hooks.log("Tool \(name) \(arguments)")
                let tool = hooks.tool
                calls.append(Task { (callID, await tool(name, arguments)) })
            case "response.done":
                let done = event["response"] as? [String: Any]
                if response == jsonString(done?["id"]) { response = nil }
                if !talk.reply.isEmpty { hooks.heard(.assistant, " ") }
                talk.add(caller: false, talk.reply)
                talk.reply = ""
                if !calls.isEmpty {
                    let pending = calls
                    calls = []
                    Task {
                        for call in pending {
                            let (callID, output) = await call.value
                            socket.send(["type": "conversation.item.create",
                                         "item": ["type": "function_call_output", "call_id": callID, "output": output]])
                        }
                        self.answer(socket)
                    }
                } else if jsonString(done?["status"]) == "failed" {
                    let details = done?["status_details"] as? [String: Any]
                    let why = jsonString((details?["error"] as? [String: Any])?["message"]) ?? lastError
                    failures += 1
                    guard failures < 3 else { throw AICallFailure(message: Self.explain(why)) }
                    hooks.log("No answer (\(why)), asking again")
                    Task {
                        try? await Task.sleep(for: .seconds(1))
                        self.answer(socket)
                    }
                } else {
                    failures = 0
                    talk.owed = false
                }
            case "error":
                let error = event["error"] as? [String: Any]
                let code = jsonString(error?["code"]) ?? jsonString(error?["type"]) ?? ""
                lastError = "\(code): \(jsonString(error?["message"]) ?? "\(event)")"
                hooks.log("Error \(lastError)")
                guard code != "unsupported_field" else { break } // A notice; the rest applies.
                // Refused settings never come back as `session.updated`.
                guard state.withLock({ $0.ready }) else { throw AICallFailure(message: Self.explain(lastError)) }
                endIfSilent(lastError, socket)
            default: break
            }
        }
    }

    /// Asks for an answer, unless he is talking: his turn brings one itself.
    private func answer(_ socket: AICallSocket) {
        if !state.withLock({ $0.speaking }) { socket.send(["type": "response.create"]) }
    }

    /// An error before the first word usually means no words at all (no
    /// credit, no such model): end the call rather than leave him in silence.
    private func endIfSilent(_ why: String, _ socket: AICallSocket) {
        guard !state.withLock({ $0.spoken }) else { return }
        Task {
            try? await Task.sleep(for: .seconds(8))
            let silent = state.withLock { state -> Bool in
                if !state.spoken { state.fatal = why }
                return !state.spoken
            }
            if silent { socket.close() }
        }
    }

    func send(audio: Data) {
        guard let socket = state.withLock({ $0.ready && !$0.closing ? $0.socket : nil }) else { return }
        socket.send(text: #"{"type":"input_audio_buffer.append","audio":""# + base64Audio(audio) + #""}"#)
    }

    /// Voice, speed and instructions all change inside a session, from the
    /// next answer on. While reconnecting, the new session takes them.
    func change(_ voice: AICallVoiceChoice) -> Bool {
        let (closing, socket, prompt) = state.withLock { state -> (Bool, AICallSocket?, String?) in
            let restyled = state.voice.style != voice.style
            state.voice = voice
            return (state.closing, state.ready ? state.socket : nil, restyled ? state.prompt : nil)
        }
        if closing { return false }
        var session: [String: Any] = ["type": "realtime", "audio": ["output": Self.output(voice)]]
        if let prompt { session["instructions"] = prompt + Self.manner(voice) }
        socket?.send(["type": "session.update", "session": session])
        return true
    }

    func close() {
        let socket = state.withLock { state -> AICallSocket? in
            state.closing = true
            return state.socket
        }
        socket?.close()
    }

    // MARK: What is sent

    private static func session(_ prompt: String, _ voice: AICallVoiceChoice, patient: Bool) -> [String: Any] {
        var more: [String: Any] = [
            "tts": ["language": "ru-RU", "delivery_mode": "CREATIVE", "segmenter_strategy": "fast_start",
                    "steering_handling": "emit_once"],
            // Long calls: what leaves the window stays as a summary.
            "memory": ["enabled": true, "turn_interval": 10, "max_transcript_items": 80, "max_memory_length": 4_000],
            // One answer once all the tools are back, not one per tool.
            "auto_tool_response": false,
        ]
        if patient {
            // Five seconds is the longest silence Inworld waits through.
            more["stt"] = ["end_of_turn_confidence_threshold": 0.85, "min_end_of_turn_silence": 1_500,
                           "max_turn_silence": 5_000]
        }
        return [
            "type": "realtime",
            "model": brain,
            "instructions": prompt + manner(voice),
            "output_modalities": ["audio"],
            "audio": [
                "input": [
                    "format": ["type": "audio/pcm", "rate": 24_000],
                    "transcription": ["model": "inworld/inworld-stt-1", "language": "ru"],
                    "turn_detection": ["type": "semantic_vad", "eagerness": "low", "create_response": true,
                                       "interrupt_response": true],
                ],
                "output": output(voice),
            ],
            "text_generation_config": ["reasoning": ["effort": "NONE"]],
            "tools": AICallTools.definitions.map {
                ["type": "function", "name": $0.name, "description": $0.description, "parameters": $0.parameters]
            },
            "tool_choice": "auto",
            "providerData": more,
        ]
    }

    private static func output(_ voice: AICallVoiceChoice) -> [String: Any] {
        // Only TTS-2 follows directions in brackets, its Flash version does not.
        ["model": "inworld-tts-2", "voice": voice.voice, "speed": voice.speed,
         "format": ["type": "audio/pcm", "rate": 24_000]]
    }

    private static func message(caller: Bool, _ text: String) -> [String: Any] {
        ["type": "conversation.item.create",
         "item": ["type": "message", "role": caller ? "user" : "assistant",
                  "content": [["type": caller ? "input_text" : "output_text", "text": text]]]]
    }

    /// Everything but the manner. The model writes for a voice that reads
    /// digits and signs badly and takes directions in English brackets.
    private static func prompt(_ context: AICallContext, memory: String) -> String {
        var text = AICallPrompt.single(context) + """


            Твой ответ сразу произносит синтезатор. Пиши так, как это звучит: числа, даты, единицы и сокращения \
            словами, без разметки, списков и эмодзи. Изредка, где человек сделал бы так сам, можно вставить звук: \
            [laugh], [sigh], [breathe]. Если настроение разговора изменилось, начни ответ с одного указания голосу \
            по-английски в квадратных скобках, например [speak softly and slowly, with warmth]. Скобки вслух не \
            читаются; ничего другого в них не пиши.
            """
        if context.patient {
            text += """


                Это свободный неспешный разговор: он думает вслух и подолгу молчит. Не торопи, не заполняй паузы \
                вопросами и не подводи итогов без просьбы. Если мысль явно не закончена, хватит пары слов.
                """
        }
        if !memory.isEmpty { text += "\n\nРанее в этом же звонке:\n\(memory)" }
        return text
    }

    /// There is no field for the manner: the model turns his words into
    /// the directions the voice understands.
    private static func manner(_ voice: AICallVoiceChoice) -> String {
        let style = voice.style.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(300)
        guard !style.isEmpty else { return "" }
        return """


            Владелец попросил говорить так: «\(style)». Каждый ответ начинай с указания голосу по-английски в \
            квадратных скобках, которое точно это передаёт, например [speak quietly and slowly].
            """
    }

    /// The Portal gives a ready Base64 credential. Also takes it with
    /// "Basic " in front, or as the bare `id:secret`.
    private static func credential(_ key: String) -> String {
        var key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.lowercased().hasPrefix("basic ") { key = String(key.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        return key.contains(":") ? Data(key.utf8).base64EncodedString() : key
    }

    // MARK: What comes back

    /// A piece of speech in the phone's player. It arrives faster than it
    /// plays, so what was heard is reckoned from the clock.
    private struct Playing {
        let item: String
        let content: Int
        var begins: ContinuousClock.Instant
        var ends: ContinuousClock.Instant

        static func add(_ seconds: Double, of event: [String: Any], to queue: inout [Playing]) {
            let now = ContinuousClock.now
            queue.removeAll { $0.ends < now && $0.item != jsonString(event["item_id"]) }
            guard let item = jsonString(event["item_id"]) else { return }
            if let last = queue.last, last.item == item {
                // Ran dry meanwhile: the silence was not part of the speech.
                let gap = max(.zero, now - last.ends)
                queue[queue.count - 1].begins += gap
                queue[queue.count - 1].ends += gap + .seconds(seconds)
            } else {
                let begins = max(now, queue.last?.ends ?? now)
                queue.append(Playing(item: item, content: (event["content_index"] as? NSNumber)?.intValue ?? 0,
                                     begins: begins, ends: begins + .seconds(seconds)))
            }
        }
    }

    /// Takes the voice's directions ("[sigh]") out of the transcript, also
    /// when one is split between fragments.
    private struct TagFilter {
        private var inside = false

        mutating func spoken(_ fragment: String) -> String {
            var text = ""
            for character in fragment {
                switch character {
                case "[": inside = true
                case "]" where inside: inside = false
                default: if !inside { text.append(character) }
                }
            }
            return text
        }
    }

    private static func memory(_ event: [String: Any]) -> (version: Int, text: String)? {
        let more = (event["session"] as? [String: Any])?["providerData"] as? [String: Any]
        guard let state = (more?["memory"] as? [String: Any])?["state"] as? [String: Any],
              let version = (state["version"] as? NSNumber)?.intValue else { return nil }
        let facts = (state["facts"] as? [String] ?? []).map { "- \($0)" }
        return (version, (facts + [jsonString(state["summary"]) ?? ""]).filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    /// The usual refusals in words, with the server's own text after them.
    private static func explain(_ reason: String) -> String {
        let text = reason.lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if has("[http 402]", "credit", "billing", "payment", "quota") {
            return "Inworld: no credit left, or this model needs a card on file (platform.inworld.ai → Billing). \(reason)"
        }
        if has("[http 401]", "[http 403]", "authentication_error", "unauthenticated") {
            return "Inworld refused the key: paste the whole Base64 key (type Standard) from platform.inworld.ai → API Keys. \(reason)"
        }
        if has("[http 429]", "rate_limit") { return "Inworld: too many calls at once, try in a minute. \(reason)" }
        if has("model_not_found", "session.model", "unknown model", "model not") { return "Inworld does not give this account the model \(brain). \(reason)" }
        return "Inworld: \(reason)"
    }

    // MARK: Voices

    /// The account's own voices (cloned, designed), then the Russian ones.
    /// The other five hundred are made for other languages.
    static func loadVoices(key: String) async throws -> [AICallVoice] {
        struct Page: Decodable {
            struct Voice: Decodable {
                let voiceId: String
                let displayName: String?
                let gender: String?
                let source: String?
            }
            let voices: [Voice]?
            let nextPageToken: String?
        }
        var found: [Page.Voice] = []
        var token = ""
        repeat {
            var parts = URLComponents(string: "https://api.inworld.ai/voices/v1/voices")!
            parts.queryItems = [URLQueryItem(name: "filter", value: #"owned="true" OR lang_code="ru""#),
                                URLQueryItem(name: "pageSize", value: "200"), URLQueryItem(name: "pageToken", value: token)]
            var request = URLRequest(url: AICallServer.url(parts.url!.absoluteString))
            request.setValue("Basic \(credential(key))", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                throw AICallFailure(message: explain(String(decoding: data.prefix(300), as: UTF8.self) + " [HTTP \(status)]"))
            }
            let page = try JSONDecoder().decode(Page.self, from: data)
            found += page.voices ?? []
            token = page.nextPageToken ?? ""
        } while !token.isEmpty && found.count < 1_000

        let live = Dictionary(found.map { ($0.voiceId, $0) }, uniquingKeysWith: { first, _ in first })
        let known = Set(voices.map(\.id))
        let others = live.values.filter { !known.contains($0.voiceId) }.map { voice -> (own: Bool, voice: AICallVoice) in
            let own = voice.source != nil && voice.source != "SYSTEM"
            let gender = ["male": "мужской", "female": "женский"][voice.gender ?? ""]
            return (own, AICallVoice(id: voice.voiceId, name: voice.displayName ?? voice.voiceId,
                                     detail: [own ? "свой" : nil, gender].compactMap { $0 }.joined(separator: ", ")))
        }.sorted { $0.voice.name < $1.voice.name }
        return others.filter(\.own).map(\.voice) + voices.filter { live[$0.id] != nil } + others.filter { !$0.own }.map(\.voice)
    }
}
