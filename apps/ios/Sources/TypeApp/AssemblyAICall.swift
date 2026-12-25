import Foundation
import os

// MARK: - AssemblyAI

/// AssemblyAI's Voice Agent API neither hears nor speaks Russian and closes on
/// 1 February 2027, so the phone joins the three services meant to replace
/// it, on one key: streaming speech-to-text, a language model behind LLM
/// Gateway, streaming text-to-speech. docs/ai-call/assemblyai.md.
///
/// All three run in the EU zone, whose data AssemblyAI does not train on.
final class AssemblyAICall: AICallProvider, @unchecked Sendable {
    /// Kliment is the only voice recorded in Russian that the documentation
    /// names; the others speak it with an accent. The rest are in the
    /// dashboard's catalog, and there is no request that lists them.
    static let voices = [
        AICallVoice(id: "aai-kliment", name: "Kliment", detail: "родной русский"),
        AICallVoice(id: "aai-selena", name: "Selena", detail: "женский, тёплый, ровный; русский неродной"),
        AICallVoice(id: "aai-charlotte", name: "Charlotte", detail: "женский, немолодой, глубокий; русский неродной"),
        AICallVoice(id: "aai-kendra", name: "Kendra", detail: "женский, низкий, неспешный; русский неродной"),
        AICallVoice(id: "aai-montgomery", name: "Montgomery", detail: "мужской, немолодой, хриплый, спокойный; русский неродной"),
        AICallVoice(id: "aai-irwin", name: "Irwin", detail: "мужской, низкий, мягкий; русский неродной"),
        AICallVoice(id: "aai-wallace", name: "Wallace", detail: "мужской, высокий, спокойный; русский неродной"),
    ]
    /// The API has no speed or manner. A voice belongs to a speech session:
    /// another one is opened, and the conversation goes on.
    ///
    /// No `cloning`: a copy speaks here like any other voice, but only the
    /// dashboard makes one, where the owner also gives the speaker's consent.
    static let controls = AICallVoiceControls(midCall: true)

    static func deleteVoice(key: String, id: String) async throws {
        guard let id = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(["-", "_"])) else { return }
        var request = URLRequest(url: AICallServer.url("https://tts.eu.assemblyai.com/v1/voices/\(id)"))
        request.httpMethod = "DELETE"
        request.setValue(key, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status != 204 else { return }
        throw AssemblyTrouble(status: status, data).failure("deleting the voice")
    }

    let inputRate = 16_000.0
    let outputRate = 24_000.0
    private let key: String
    private let link: OSAllocatedUnfairLock<AssemblyLink>

    init(key: String, model: String, voice: AICallVoiceChoice) {
        self.key = key
        link = OSAllocatedUnfairLock(initialState: AssemblyLink(voice: voice.voice))
    }

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        let (events, post) = AsyncStream<AssemblyEvent>.makeStream()
        guard link.withLock({ link -> Bool in
            link.post = post
            return !link.closing
        }) else { return }
        let ticks = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                post.yield(.tick)
            }
        }
        defer { ticks.cancel() }
        let talk = AssemblyTalk(key: key, context: context, hooks: hooks, link: link, post: post)
        defer { talk.hangUp() }
        try talk.start()
        for await event in events where try talk.handle(event) { return }
    }

    /// Frames of 20 ms to 1 s, or the server ends the session. What is said
    /// while a lost connection is replaced waits, up to five seconds of it.
    func send(audio: Data) {
        guard let (ear, audio) = link.withLock({ link -> (AssemblySocket, Data)? in
            guard link.started, !link.closing else { return nil }
            link.unsent.append(audio)
            guard let ear = link.ear else {
                link.unsent = Data(link.unsent.suffix(160_000))
                return nil
            }
            guard link.unsent.count >= 1_600 else { return nil }
            defer { link.unsent = Data() }
            link.sent += link.unsent.count
            return (ear, link.unsent)
        }) else { return }
        var rest = audio
        while rest.count > 32_000 {
            ear.send(Data(rest.prefix(16_000)))
            rest = Data(rest.dropFirst(16_000))
        }
        ear.send(rest)
    }

    func change(_ voice: AICallVoiceChoice) -> Bool {
        link.withLock { link in
            guard !link.closing, let post = link.post else { return false }
            link.voice = voice.voice
            post.yield(.voiceChanged)
            return true
        }
    }

    func close() {
        link.withLock { link in
            link.closing = true
            link.post?.yield(.close)
        }
    }
}

/// What the microphone's and the app's threads share with the conversation.
private struct AssemblyLink {
    var voice: String
    var post: AsyncStream<AssemblyEvent>.Continuation?
    /// The speech-to-text session, once it takes audio.
    var ear: AssemblySocket?
    var unsent = Data()
    /// Bytes sent in this session.
    var sent = 0
    var started = false
    var closing = false
}

/// Everything that happens in a call, handled one at a time. The numbers say
/// which connection or which request to the model it came from.
private enum AssemblyEvent: Sendable {
    case earOpen(Int)
    case earAlive(Int)
    case turn(Int, text: String, final: Bool, end: Double?)
    case earLost(Int, AssemblyTrouble)
    case mouthOpen(Int, expires: Double?)
    case audio(Int, Data)
    case lineDone(Int)
    case cancelled(Int)
    case mouthLost(Int, AssemblyTrouble)
    case words(Int, String)
    case thought(Int, [AssemblyToolCall])
    case thinkingFailed(Int, AssemblyTrouble)
    case toolsDone([String])
    case voiceChanged
    case tick
    case close
}

private struct AssemblyToolCall: Sendable {
    let id: String
    let name: String
    let arguments: String
    /// The whole call as it came: it goes back unchanged, with whatever else
    /// the model put there (Gemini signs its calls).
    let json: Data
}

/// Why a connection or a request ended: a WebSocket close code or an HTTP
/// status, with the server's words.
private struct AssemblyTrouble: Error {
    var code = 0
    var text: String
    /// The connection parameter at fault (text-to-speech only).
    var param = ""

    init(code: Int = 0, text: String, param: String = "") {
        self.code = code
        self.text = text
        self.param = param
    }

    /// An `Error` frame.
    init(_ frame: [String: Any]) {
        code = (frame["error_code"] as? NSNumber)?.intValue ?? 0
        text = jsonString(frame["error"]) ?? "\(frame)"
        param = jsonString(frame["param"]) ?? ""
    }

    /// An HTTP answer other than success.
    init(status: Int, _ data: Data) {
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        code = status
        text = jsonString(answer?["message"]) ?? jsonString(answer?["error"])
            ?? jsonString((answer?["error"] as? [String: Any])?["message"]) ?? String(decoding: data.prefix(300), as: UTF8.self)
        if let details = (answer?["metadata"] as? [String: Any])?["errors"] as? [String] { text += ": " + details.joined(separator: ", ") }
        if text.isEmpty { text = "HTTP \(status)" }
    }

    var tooManySessions: Bool { code == 3009 || text.contains("Too many concurrent sessions") }
    /// The key or the account: trying again changes nothing.
    var refused: Bool { [1008, 401, 402, 403].contains(code) && !tooManySessions }
    /// A request this file got wrong, or a model the account may not use.
    var invalid: Bool { (code == 3006 && !text.hasPrefix("No message received")) || code == 400 || code == 404 }
    var voice: Bool { code == 3012 || code == 3014 || (code == 3006 && param == "voice_id") }

    func failure(_ service: String) -> AICallFailure {
        let words = text.lowercased()
        if words.contains("insufficient") || words.contains("balance") || code == 402 {
            return AICallFailure(message: "AssemblyAI: no credit left for \(service). (\(text))")
        }
        if refused { return AICallFailure(message: "AssemblyAI does not accept the API key for \(service). (\(text))") }
        return AICallFailure(message: "AssemblyAI, \(service): \(text)\(code == 0 ? "" : " (\(code))")")
    }
}

/// The conversation: what was said, what is being said and thought. Lives in
/// `run`'s loop, so nothing here needs a lock.
private final class AssemblyTalk {
    /// The model that thinks: of those in the EU zone, the quickest to its
    /// first word (0.5 s by AssemblyAI's own measurements) with room for the
    /// notes. Any other from https://llm-gateway.assemblyai.com/v1/models
    /// with `stream` and `tools` works.
    private static let brain = "gemini-3.5-flash-lite"
    /// From another vendor, in case that one is down.
    private static let spareBrain = "claude-sonnet-4-6"

    /// One sentence on its way to the loudspeaker.
    private final class Line {
        enum State { case waiting, sent, done }
        let text: String
        let round: Int
        var state = State.waiting
        /// When it is heard, on `now`'s clock; set by its first audio.
        var start: Double?
        var end = 0.0
        init(_ text: String, round: Int) {
            self.text = text
            self.round = round
        }
    }

    /// Where the time goes before one round of the model is heard, for the log.
    private struct Wait {
        /// Since his last word, or since the tools began.
        var since: Double
        var parts: [String] = []
        var asked = 0.0
        var firstWord: Double?
        var firstLine: Double?

        mutating func add(_ stage: String, _ seconds: Double) { parts.append(stage + String(format: " %.2f", seconds)) }
    }

    private struct Message {
        var json: [String: Any]
        /// The request to the model that produced it.
        var round: Int?
        var role: String { jsonString(json["role"]) ?? "" }
    }

    private let key: String
    private let context: AICallContext
    private let hooks: AICallHooks
    private let link: OSAllocatedUnfairLock<AssemblyLink>
    private let post: AsyncStream<AssemblyEvent>.Continuation
    private var greeted = false
    private var closeBy: Double?

    private var ear: AssemblySocket?
    private var earID = 0
    private var earReady = false
    private var earSeen = 0.0
    private var earOpened = 0.0
    private var earTries = 0
    private var earRetry: Double?

    private var mouth: AssemblySocket?
    private var mouthID = 0
    private var mouthReady = false
    private var mouthSeen = 0.0
    private var mouthOpened = 0.0
    private var mouthTries = 0
    private var mouthRetry: Double?
    private var voice = ""
    /// The last voice that opened a session.
    private var goodVoice: String?
    /// Why the chosen voice did not start, for the greeting.
    private var voiceNote = ""
    /// `Cancel`s not answered yet: until then any audio is of the old reply.
    private var cancels = 0

    private var messages: [Message] = []
    /// Counts requests to the model; events of an earlier one are ignored.
    private var round = 0
    private var thinking: Task<Void, Never>?
    private var thinkTries = 0
    private var thinkRetry: Double?
    private var roundText = ""
    private var unsaid = ""
    /// The tools of this round are running, and what to do after them.
    private var toolRound: Int?
    private var toolsBegan = 0.0
    private var thinkAfterTools = false

    private var waits: [Int: Wait] = [:]
    /// Of the round to come.
    private var nextWait: Wait?

    private var lines: [Line] = []
    /// When everything received so far will have been played.
    private var playedBy = 0.0
    private var heardText: [Int: String] = [:]
    /// The reply just heard, for the speech-to-text's next turn.
    private var reply = ""

    init(key: String, context: AICallContext, hooks: AICallHooks, link: OSAllocatedUnfairLock<AssemblyLink>,
         post: AsyncStream<AssemblyEvent>.Continuation) {
        self.key = key
        self.context = context
        self.hooks = hooks
        self.link = link
        self.post = post
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func start() throws {
        openEar()
        openMouth()
    }

    func hangUp() {
        thinking?.cancel()
        link.withLock { $0.ear = nil }
        ear?.close()
        mouth?.close()
    }

    /// Returns whether the call is over.
    func handle(_ event: AssemblyEvent) throws -> Bool {
        if closeBy != nil { return closing(event) }
        switch event {
        case .earOpen(let id) where id == earID: earStarted()
        case .earAlive(let id) where id == earID: earSeen = now
        case .turn(let id, let text, let final, let end) where id == earID:
            earSeen = now
            // How long ago his last word ended, on the clock of the audio sent.
            if final {
                let pause = end.map { max(link.withLock { Double($0.sent) } / 32_000 - $0, 0) } ?? 0
                nextWait = Wait(since: now - pause)
                nextWait?.add("end of turn", pause)
            }
            heard(text, final: final)
        case .earLost(let id, let trouble) where id == earID: try earLost(trouble)
        case .mouthOpen(let id, let expires) where id == mouthID: mouthStarted(expires)
        case .audio(let id, let pcm) where id == mouthID: speak(pcm)
        case .lineDone(let id) where id == mouthID: lineDone()
        case .cancelled(let id) where id == mouthID:
            mouthSeen = now
            cancels -= 1
        case .mouthLost(let id, let trouble) where id == mouthID: try mouthLost(trouble)
        case .words(let from, let text) where from == round: say(text)
        case .thought(let from, let calls) where from == round: thought(calls)
        case .thinkingFailed(let from, let trouble) where from == round: try thinkingFailed(trouble)
        case .toolsDone(let outputs): toolsDone(outputs)
        case .close: return hangingUp()
        case .tick: try tick()
        default: break // Of a connection or a request already given up.
        }
        if !greeted, earReady, mouthReady {
            greeted = true
            hooks.log("Session started")
            messages = [Message(json: ["role": "user", "content": AICallPrompt.greeting(context) + (voiceNote.isEmpty ? "" : "\n" + voiceNote)])]
            think()
        }
        changeVoice()
        pump()
        return false
    }

    /// Ten times a second.
    private func tick() throws {
        commit()
        if let at = earRetry, now >= at { openEar() }
        if let at = mouthRetry, now >= at { openMouth() }
        if let at = thinkRetry, now >= at { think() }
        // The heartbeat comes every 5 s: a phone that changed networks may
        // not notice otherwise that the connection is gone.
        if earRetry == nil, now - earSeen > (earReady ? 16 : 10) {
            try earLost(AssemblyTrouble(text: "No answer from the server"))
        }
        if mouthRetry == nil {
            if !mouthReady ? now - mouthSeen > 10 : (cancels > 0 || lines.contains { $0.state == .sent }) && now - mouthSeen > 8 {
                try mouthLost(AssemblyTrouble(text: "No answer from the server"))
            } else if mouthReady, now - mouthSeen > 50 {
                mouthSeen = now
                mouth?.send(["type": "KeepAlive"]) // Else it closes after two quiet minutes.
            }
        }
    }

    // MARK: Hanging up

    /// The last words may still be on their way: up to a second for them.
    private func hangingUp() -> Bool {
        cut()
        thinking?.cancel()
        mouth?.close()
        guard earReady else { return true }
        ear?.send(["type": "Terminate"]) // Billed until the session ends.
        closeBy = now + 1
        return false
    }

    private func closing(_ event: AssemblyEvent) -> Bool {
        switch event {
        case .turn(let id, let text, true, _) where id == earID && !text.isEmpty: hooks.heard(.caller, text + " ")
        case .earLost(let id, _) where id == earID: return true
        case .tick: return now >= closeBy ?? 0
        default: break
        }
        return false
    }

    // MARK: Hearing

    private func openEar() {
        earRetry = nil
        earID += 1
        earSeen = now
        var address = URLComponents(string: "wss://streaming.eu.assemblyai.com/v3/ws")!
        address.queryItems = [
            URLQueryItem(name: "speech_model", value: "assemblyai-stt-3-7-realtime-agent"),
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "encoding", value: "pcm_s16le"),
            // A bias, not a filter: English words still come out in English.
            URLQueryItem(name: "language_codes", value: #"["ru"]"#),
            // A pause this long after a finished phrase, and after an
            // unfinished one, ends his turn. The model tells them apart.
            URLQueryItem(name: "min_turn_silence", value: context.patient ? "2000" : "400"),
            URLQueryItem(name: "max_turn_silence", value: context.patient ? "6000" : "1600"),
            URLQueryItem(name: "session_heartbeat", value: "true"),
        ]
        let socket = AssemblySocket(address.string!, key: key, log: hooks.log)
        ear = socket
        let (id, post) = (earID, post)
        Task {
            do {
                while true {
                    let frame = try await socket.receive()
                    switch jsonString(frame["type"]) {
                    case "Begin": post.yield(.earOpen(id))
                    case "Turn":
                        let text = (jsonString(frame["transcript"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let last = (frame["words"] as? [[String: Any]])?.last?["end"] as? NSNumber
                        post.yield(.turn(id, text: text, final: frame["end_of_turn"] as? Bool ?? false,
                                         end: last.map { $0.doubleValue / 1_000 }))
                    case "Error": return _ = post.yield(.earLost(id, AssemblyTrouble(frame)))
                    case "Termination": return _ = post.yield(.earLost(id, AssemblyTrouble(text: "The session ended")))
                    default: post.yield(.earAlive(id))
                    }
                }
            } catch { post.yield(.earLost(id, socket.trouble(error))) }
        }
    }

    private func earStarted() {
        earReady = true
        earSeen = now
        earOpened = now
        if greeted { hooks.log("Hearing again") }
        link.withLock { [ear] link in
            link.ear = ear
            link.sent = 0
            link.started = true
        }
        // A new session knows nothing of the conversation.
        if let last = messages.last(where: { $0.role == "assistant" }), let text = jsonString(last.json["content"]) {
            remind(text)
        }
    }

    private func earLost(_ trouble: AssemblyTrouble) throws {
        link.withLock { $0.ear = nil }
        ear?.close()
        ear = nil
        earID += 1 // Closing it reports the loss once more.
        // Only a session that held counts as a success.
        if earReady, now - earOpened > 10 { earTries = 0 }
        earReady = false
        earTries += 1
        guard !trouble.refused, !trouble.invalid, earTries <= (greeted ? 8 : 2) else { throw trouble.failure("speech recognition") }
        earRetry = now + pause(earTries, trouble)
        hooks.log("Hearing lost, connecting again: \(trouble.text) (\(trouble.code))")
    }

    private func pause(_ tries: Int, _ trouble: AssemblyTrouble) -> Double {
        // New sessions are limited per minute.
        trouble.tooManySessions ? 15 : min(0.3 * pow(2, Double(tries - 1)), 10)
    }

    /// The question he is about to answer helps to recognize the answer.
    private func remind(_ text: String) {
        guard earReady, !text.isEmpty else { return }
        ear?.send(["type": "UpdateConfiguration", "agent_context": String(text.suffix(1_500))])
    }

    /// Partial texts replace one another until the final one.
    private func heard(_ text: String, final: Bool) {
        guard greeted else { return }
        let busy = thinking != nil || toolRound != nil || thinkRetry != nil
        if !text.isEmpty, busy || !lines.isEmpty {
            // «Угу» under someone's speech is not an interruption; at the
            // very end of it, it may be the answer.
            if Self.isNod(text), busy || playedBy - now > 1 || lines.contains(where: { $0.state != .done }) {
                if final { hooks.heard(.caller, text + " ") }
                return
            }
            interrupt()
        }
        guard final else { return }
        if !text.isEmpty {
            hooks.heard(.caller, text + " ")
            // He went on before he got an answer: it is one thought.
            if let last = messages.last, last.role == "user" {
                messages[messages.count - 1].json["content"] = (jsonString(last.json["content"]) ?? "") + " " + text
            } else {
                messages.append(Message(json: ["role": "user", "content": text]))
            }
        }
        if thinking == nil, lines.isEmpty { think() }
    }

    private static let nods: Set<String> = [
        "угу", "ага", "да", "ну", "так", "мм", "ммм", "м", "мгм", "хм", "ого", "окей", "ок", "ясно", "понятно",
        "хорошо", "точно", "верно", "конечно", "а", "о", "э", "yeah", "ok", "okay", "mhm", "uh", "hm",
    ]

    private static func isNod(_ text: String) -> Bool {
        text.lowercased().split { !$0.isLetter }.allSatisfy { nods.contains(String($0)) }
    }

    // MARK: Interrupting

    /// He talks over the model: what he has not heard was never said.
    private func interrupt() {
        hooks.log("Interrupted")
        commit()
        let unheard = Set(lines.map(\.round))
        cut()
        thinking?.cancel()
        if thinking != nil, let said = heardText[round] { // Stopped before it finished its answer.
            messages.append(Message(json: ["role": "assistant", "content": said + " …"], round: round))
        }
        thinking = nil
        thinkRetry = nil
        for index in messages.indices.reversed() {
            guard let from = messages[index].round, unheard.contains(from) else { continue }
            let said = heardText[from].map { $0 + " …" } ?? ""
            if said.isEmpty, messages[index].json["tool_calls"] == nil { messages.remove(at: index) }
            else { messages[index].json["content"] = said }
        }
        reply = ""
        thinkAfterTools = false
        round += 1
    }

    /// Stops the speech and notes how much of it was heard.
    private func cut() {
        commit()
        if let line = lines.first, let start = line.start, now > start {
            // How long an unfinished sentence would last is a guess.
            let length = line.state == .done ? line.end - start : max(line.end - start, Double(line.text.count) / 14)
            let count = Int(Double(line.text.count) * min((now - start) / max(length, 0.1), 1))
            let part = line.text.prefix(count)
            let words = count == line.text.count ? part : part[..<(part.lastIndex(of: " ") ?? part.startIndex)]
            if !words.isEmpty { note(String(words), line.round) }
        }
        if lines.contains(where: { $0.start != nil }) { hooks.flush() }
        if mouthReady, lines.contains(where: { $0.state == .sent }) {
            mouth?.send(["type": "Cancel"])
            mouthSeen = now
            cancels += 1
        }
        lines = []
        unsaid = ""
        playedBy = 0
    }

    // MARK: Thinking

    private func think() {
        thinkRetry = nil
        guard toolRound == nil else { return thinkAfterTools = true }
        guard let last = messages.last, last.role != "assistant" else { return }
        round += 1
        roundText = ""
        unsaid = ""
        var wait = nextWait ?? Wait(since: now)
        wait.asked = now
        nextWait = nil
        waits = waits.filter { $0.key == round - 1 }
        waits[round] = wait
        shorten()
        let (from, post, key) = (round, post, key)
        let bodies = [true, false].map { stream in
            (try? JSONSerialization.data(withJSONObject: request(stream: stream))) ?? Data()
        }
        thinking = Task {
            do {
                var said = false
                var calls = try await AssemblyBrain.stream(bodies[0], key: key) { text in
                    said = true
                    post.yield(.words(from, text))
                }
                // How tool calls look in a stream is not documented: if
                // nothing was understood, ask for the answer in one piece.
                if !said, calls.isEmpty {
                    let whole = try await AssemblyBrain.whole(bodies[1], key: key)
                    if !whole.text.isEmpty { post.yield(.words(from, whole.text)) }
                    calls = whole.calls
                }
                post.yield(.thought(from, calls))
            } catch {
                guard !Task.isCancelled else { return }
                post.yield(.thinkingFailed(from, error as? AssemblyTrouble ?? AssemblyTrouble(text: error.localizedDescription)))
            }
        }
    }

    private func request(stream: Bool) -> [String: Any] {
        [
            "model": Self.brain,
            "fallbacks": [["model": Self.spareBrain]],
            "max_tokens": 800,
            "stream": stream,
            "messages": [["role": "system", "content": prompt]] + messages.map(\.json),
            "tools": AICallTools.definitions.map {
                ["type": "function",
                 "function": ["name": $0.name, "description": $0.description, "parameters": $0.parameters] as [String: Any]]
            },
        ]
    }

    private lazy var prompt: String = {
        var text = AICallPrompt.single(context) + """
            \n\nТвой ответ читает вслух синтезатор речи: пиши только то, что надо произнести, числа и даты — словами, \
            без разметки, скобок и эмодзи. Его слова приходят расшифровкой, в ней бывают ошибки распознавания. \
            Многоточие в конце твоей реплики значит, что он тебя перебил и остального не слышал.
            """
        if context.patient {
            text += """
                 Сейчас неспешный разговор: он думает вслух и подолгу молчит. Не торопи его, не заполняй паузы \
                вопросами. Если он явно не договорил, скажи только «угу» или «слушаю».
                """
        }
        return text
    }()

    /// An hour of notes read aloud may outgrow the model's memory: the oldest
    /// notes go first, what was said stays.
    private func shorten() {
        func size(_ message: Message) -> Int { (jsonString(message.json["content"]) ?? "").count }
        var total = messages.reduce(0) { $0 + size($1) }
        for index in messages.indices where total > 250_000 && messages[index].role == "tool" {
            total -= size(messages[index])
            messages[index].json["content"] = "(убрано, прочитай снова, если нужно)"
        }
    }

    /// Text goes to the voice sentence by sentence, as it is written.
    private func say(_ text: String) {
        if let wait = waits[round], wait.firstWord == nil {
            waits[round]?.firstWord = now
            waits[round]?.add("model's first word", now - wait.asked)
        }
        roundText += text
        unsaid += text
        while let end = Self.sentenceEnd(unsaid) {
            add(String(unsaid[..<end]))
            unsaid = String(unsaid[end...])
        }
    }

    private func add(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        lines.append(Line(text, round: round))
    }

    /// After «.», «!», «?» or «…» with a space behind, but not after an
    /// initial or «г.»; a very long sentence also ends at a space.
    private static func sentenceEnd(_ text: String) -> String.Index? {
        var word = 0
        for index in text.indices {
            let character = text[index], next = text.index(after: index)
            if character.isNewline, index > text.startIndex { return next }
            if next < text.endIndex, text[next].isWhitespace,
               "!?…".contains(character) || (character == "." && word > 2) { return next }
            word = character.isLetter || character.isNumber ? word + 1 : 0
            if character == " ", text.distance(from: text.startIndex, to: index) > 400 { return next }
        }
        return nil
    }

    private func thought(_ calls: [AssemblyToolCall]) {
        thinking = nil
        thinkTries = 0
        add(unsaid)
        unsaid = ""
        guard !roundText.isEmpty || !calls.isEmpty else { return hooks.log("The model said nothing") }
        var message: [String: Any] = ["role": "assistant", "content": roundText]
        if !calls.isEmpty {
            message["tool_calls"] = calls.compactMap { try? JSONSerialization.jsonObject(with: $0.json) as? [String: Any] }
        }
        messages.append(Message(json: message, round: round))
        guard !calls.isEmpty else { return }
        toolRound = round
        toolsBegan = now
        // A round without words is a part of the wait for the next one.
        nextWait = roundText.isEmpty ? waits.removeValue(forKey: round) : Wait(since: now)
        if roundText.isEmpty, let asked = nextWait?.asked {
            nextWait?.add("choosing tools", now - asked)
            nextWait?.firstWord = nil
        }
        // After a goodbye with `end_call` there is nothing to add.
        thinkAfterTools = !(calls.contains { $0.name == "end_call" } && !roundText.isEmpty)
        let (tool, log, post) = (hooks.tool, hooks.log, post)
        Task {
            var outputs: [String] = []
            for call in calls {
                log("Tool \(call.name) \(call.arguments)")
                outputs.append(await tool(call.name, call.arguments))
            }
            post.yield(.toolsDone(outputs))
        }
    }

    /// The results follow the message that asked, even if he spoke since.
    private func toolsDone(_ outputs: [String]) {
        guard let from = toolRound,
              let index = messages.lastIndex(where: { $0.round == from && $0.json["tool_calls"] != nil }) else { return }
        toolRound = nil
        nextWait?.add("tools", now - toolsBegan)
        let calls = messages[index].json["tool_calls"] as? [[String: Any]] ?? []
        messages.insert(contentsOf: zip(calls, outputs).map { call, output in
            Message(json: ["role": "tool", "tool_call_id": jsonString(call["id"]) ?? "", "content": output])
        }, at: index + 1)
        if thinkAfterTools { think() }
    }

    private func thinkingFailed(_ trouble: AssemblyTrouble) throws {
        thinking = nil
        thinkTries += 1
        guard !trouble.refused, !trouble.invalid, thinkTries <= 6 else { throw trouble.failure("the language model") }
        hooks.log("The model did not answer, asking again: \(trouble.text) (\(trouble.code))")
        // Half an answer may have been said already.
        if !roundText.isEmpty {
            add(unsaid)
            messages.append(Message(json: ["role": "assistant", "content": roundText], round: round))
            messages.append(Message(json: ["role": "user", "content": "(Связь прервалась, договори.)"]))
        }
        thinkRetry = now + pause(thinkTries, trouble)
    }

    // MARK: Speaking

    private func openMouth() {
        mouthRetry = nil
        mouthReady = false
        mouthID += 1
        mouthSeen = now
        cancels = 0
        voice = link.withLock { $0.voice }
        var address = URLComponents(string: "wss://tts.eu.assemblyai.com/v1/ws")!
        address.queryItems = [
            URLQueryItem(name: "voice_id", value: voice),
            URLQueryItem(name: "language", value: "russian"),
            URLQueryItem(name: "sample_rate", value: "24000"),
            URLQueryItem(name: "encoding", value: "pcm_s16le"),
        ]
        let socket = AssemblySocket(address.string!, key: key, log: hooks.log)
        mouth = socket
        let (id, post) = (mouthID, post)
        Task {
            do {
                while true {
                    let frame = try await socket.receive()
                    switch jsonString(frame["type"]) {
                    case "Begin":
                        let expires = (frame["configuration"] as? [String: Any])?["voice_expires_at"] as? NSNumber
                        post.yield(.mouthOpen(id, expires: expires?.doubleValue))
                    case "Audio":
                        if let pcm = jsonString(frame["audio"]).flatMap({ Data(base64Encoded: $0) }) { post.yield(.audio(id, pcm)) }
                    case "FlushDone": post.yield(.lineDone(id))
                    case "Cancelled": post.yield(.cancelled(id))
                    case "Error": return _ = post.yield(.mouthLost(id, AssemblyTrouble(frame)))
                    default: break
                    }
                }
            } catch { post.yield(.mouthLost(id, socket.trouble(error))) }
        }
    }

    private func mouthStarted(_ expires: Double?) {
        mouthReady = true
        mouthSeen = now
        mouthOpened = now
        goodVoice = voice
        hooks.log("Speaking as \(voice)")
        // A copy lapses 60 days after consent. Renewing it is a statement
        // about the speaker, which is not this app's to make.
        if let expires {
            hooks.log("This copied voice works until \(Date(timeIntervalSince1970: expires).formatted(.iso8601.year().month().day()))")
        }
    }

    private func mouthLost(_ trouble: AssemblyTrouble) throws {
        mouth?.close()
        mouthID += 1
        if mouthReady, now - mouthOpened > 10 { mouthTries = 0 }
        mouthReady = false
        mouthTries += 1
        // A sentence cut in the middle ends there; the ones not begun are asked for again.
        for line in lines where line.state == .sent { line.state = line.start == nil ? .waiting : .done }
        if trouble.voice, mouthTries <= 4, let spare = [goodVoice, AssemblyAICall.voices[0].id].compactMap({ $0 }).first(where: { $0 != voice }) {
            hooks.log("No voice \(voice), going on as \(spare): \(trouble.text)")
            let note = "(Служебное: голос \(voice) не включился, ты говоришь голосом \(spare). Скажи ему об этом. "
                + "Причина: \(trouble.text))"
            if greeted { messages.append(Message(json: ["role": "user", "content": note])) } else { voiceNote = note }
            link.withLock { [voice] in if $0.voice == voice { $0.voice = spare } }
            return openMouth()
        }
        guard !trouble.refused, !trouble.invalid, !trouble.voice, mouthTries <= (greeted ? 8 : 2) else {
            throw trouble.failure("the voice")
        }
        mouthRetry = now + pause(mouthTries, trouble)
        hooks.log("Voice lost, connecting again: \(trouble.text) (\(trouble.code))")
    }

    /// Once the old voice has finished what it was given.
    private func changeVoice() {
        guard mouthReady, cancels == 0, link.withLock({ $0.voice }) != voice,
              !lines.contains(where: { $0.state == .sent }) else { return }
        mouth?.close()
        openMouth()
    }

    /// A few sentences ahead: text sent is paid for, heard or not.
    private func pump() {
        guard mouthReady, link.withLock({ $0.voice }) == voice else { return }
        while playedBy - now < 15, lines.filter({ $0.state == .sent }).count < 3,
              let line = lines.first(where: { $0.state == .waiting }) {
            if !lines.contains(where: { $0.state == .sent }) { mouthSeen = now }
            line.state = .sent
            if let wait = waits[line.round], wait.firstLine == nil {
                waits[line.round]?.firstLine = now
                waits[line.round]?.add("first sentence", now - (wait.firstWord ?? now))
            }
            mouth?.send(["type": "Generate", "text": line.text])
            mouth?.send(["type": "Flush"])
        }
    }

    private func speak(_ pcm: Data) {
        mouthSeen = now
        guard cancels == 0, let line = lines.first(where: { $0.state == .sent }) else { return }
        if var wait = waits.removeValue(forKey: line.round) {
            wait.add("voice", now - (wait.firstLine ?? now))
            hooks.log("Latency, s: " + wait.parts.joined(separator: ", ") + String(format: "; %.2f in all", now - wait.since))
        }
        playedBy = max(playedBy, now)
        if line.start == nil { line.start = playedBy }
        playedBy += Double(pcm.count) / 48_000
        line.end = playedBy
        hooks.play(pcm)
    }

    private func lineDone() {
        mouthSeen = now
        guard cancels == 0 else { return }
        lines.first { $0.state == .sent }?.state = .done
    }

    /// Sentences played to their end go to the transcript.
    private func commit() {
        while let line = lines.first, line.state == .done, line.end <= now {
            lines.removeFirst()
            note(line.text, line.round)
        }
        if lines.isEmpty, thinking == nil, toolRound == nil, !reply.isEmpty {
            remind(reply)
            reply = ""
        }
    }

    private func note(_ text: String, _ from: Int) {
        heardText[from] = heardText[from].map { $0 + " " + text } ?? text
        reply += (reply.isEmpty ? "" : " ") + text
        hooks.heard(.assistant, text + " ")
    }
}

/// LLM Gateway: an OpenAI-style chat completion.
private enum AssemblyBrain {
    private static func request(_ body: Data, key: String) -> URLRequest {
        var request = URLRequest(url: AICallServer.url("https://llmgw.eu.assemblyai.com/v1/chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    /// Hands over the text as it comes; returns the tool calls.
    static func stream(_ body: Data, key: String, text: (String) -> Void) async throws -> [AssemblyToolCall] {
        let (bytes, response) = try await URLSession.shared.bytes(for: request(body, key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes.prefix(4_000) { data.append(byte) }
            throw AssemblyTrouble(status: status, data)
        }
        var calls: [[String: Any]] = []
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let data = Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
            guard let chunk = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue } // [DONE]
            guard let choices = chunk["choices"] as? [[String: Any]] else {
                if chunk["error"] != nil || chunk["message"] != nil { throw AssemblyTrouble(status: 500, data) }
                continue
            }
            for choice in choices {
                let delta = choice["delta"] as? [String: Any] ?? choice["message"] as? [String: Any] ?? [:]
                if let piece = jsonString(delta["content"]), !piece.isEmpty { text(piece) }
                for part in delta["tool_calls"] as? [[String: Any]] ?? [] { add(part, to: &calls) }
            }
        }
        return calls.map(checked)
    }

    static func whole(_ body: Data, key: String) async throws -> (text: String, calls: [AssemblyToolCall]) {
        let (data, response) = try await URLSession.shared.data(for: request(body, key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AssemblyTrouble(status: status, data)
        }
        var text = ""
        var calls: [[String: Any]] = []
        for choice in answer["choices"] as? [[String: Any]] ?? [] {
            let message = choice["message"] as? [String: Any] ?? [:]
            text += jsonString(message["content"]) ?? ""
            for part in message["tool_calls"] as? [[String: Any]] ?? [] { add(part, to: &calls) }
        }
        return (text, calls.map(checked))
    }

    /// A part with an ID of its own begins a call; the others continue it.
    private static func add(_ part: [String: Any], to calls: inout [[String: Any]]) {
        var function = part["function"] as? [String: Any] ?? [:]
        var call = part.filter { $0.key != "index" && !($0.value is NSNull) }
        if let id = jsonString(part["id"]), !id.isEmpty, jsonString(calls.last?["id"]) != id {
            call["type"] = "function"
        } else {
            guard let begun = calls.popLast() else { return }
            let earlier = begun["function"] as? [String: Any] ?? [:]
            function["arguments"] = (jsonString(earlier["arguments"]) ?? "") + (jsonString(function["arguments"]) ?? "")
            function = earlier.merging(function) { old, new in jsonString(new)?.isEmpty == false ? new : old }
            call = begun.merging(call) { old, new in jsonString(new) == "" ? old : new }
        }
        call["function"] = function
        calls.append(call)
    }

    /// The arguments go back with the conversation: they have to be JSON.
    private static func checked(_ call: [String: Any]) -> AssemblyToolCall {
        var call = call
        var function = call["function"] as? [String: Any] ?? [:]
        var arguments = jsonString(function["arguments"]) ?? ""
        if (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] == nil { arguments = "{}" }
        function["arguments"] = arguments
        call["function"] = function
        return AssemblyToolCall(id: jsonString(call["id"]) ?? "", name: jsonString(function["name"]) ?? "",
                                arguments: arguments, json: (try? JSONSerialization.data(withJSONObject: call)) ?? Data())
    }
}

/// `AICallSocket` sends text only, and the microphone goes in binary frames
/// here.
private final class AssemblySocket: @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let log: @Sendable (String) -> Void

    init(_ address: String, key: String, log: @escaping @Sendable (String) -> Void) {
        var request = URLRequest(url: AICallServer.url(address))
        request.setValue(key, forHTTPHeaderField: "Authorization")
        // Else a minute of silence counts as a dead connection.
        request.timeoutInterval = 4 * 3_600
        task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = 32 << 20
        self.log = log
        task.resume()
    }

    func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        task.send(.string(String(decoding: data, as: UTF8.self))) { [log] error in
            if let error { log("Send failed: \(error.localizedDescription)") }
        }
    }

    /// A lost connection shows in `receive`; no need to say so ten times a second.
    func send(_ audio: Data) { task.send(.data(audio)) { _ in } }

    func receive() async throws -> [String: Any] {
        while true {
            let data: Data
            switch try await task.receive() {
            case .string(let text): data = Data(text.utf8)
            case .data(let bytes): data = bytes
            @unknown default: continue
            }
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return object }
        }
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }

    /// Without an `Error` frame: the close code, else the HTTP status.
    func trouble(_ error: Error) -> AssemblyTrouble {
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return AssemblyTrouble(code: task.closeCode != .invalid ? task.closeCode.rawValue : status >= 400 ? status : 0,
                               text: reason.isEmpty ? error.localizedDescription : reason)
    }
}
