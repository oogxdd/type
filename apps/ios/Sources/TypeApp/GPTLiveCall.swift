import Foundation
import os

// MARK: - OpenAI GPT-Live

/// `gpt-live-1.1` over `wss://api.openai.com/v1/live/sessions`. Full duplex:
/// it listens while it speaks. It does not call tools itself: it delegates
/// to a backend model, which calls `AICallTools` functions that run here.
///
/// - `GPTLiveBackend.api`: OpenAI runs the backend on the API key
///   (`response.event` → function_call → `response.item.create`, then
///   `response.create`).
/// - `GPTLiveBackend.chatGPT`: the app runs it (`ChatGPTBrain` on the
///   ChatGPT plan): `session.delegation.created` → the transcript goes to
///   the brain → its answer comes back as `session.commentary.append`.
///
/// A session's voice is fixed once it starts, and a session expires. So a
/// call is a chain of sessions: the next one starts with the conversation so
/// far while the old one still runs, then takes over (`takeOver`). The same
/// step changes the voice, outlives the expiry and mends a lost connection.
/// docs/ai-call/openai.md has the facts and links.
final class GPTLiveCall: AICallProvider, @unchecked Sendable {
    /// The pace is a matter of manner: the API has no speed setting.
    static let controls = AICallVoiceControls(style: true, midCall: true)
    let inputRate = 24_000.0
    let outputRate = 24_000.0
    /// The backend that reasons and calls the tools (OpenAI's suggested start).
    static let backend = "gpt-6-luna"
    /// GPT-Live takes at most 500 tokens per append.
    private static let appendLimit = 1_200
    private let key: String
    private let model: String
    /// The ChatGPT plan's model for client delegation; nil: OpenAI's backend.
    private let brainModel: String?

    private struct State {
        var voice: AICallVoiceChoice
        var talk: GPTLiveTalk?
        /// The session that hears the owner and is heard; nil before the
        /// first one and after a lost connection.
        var current: GPTLiveSession?
        /// The one being started, to take over.
        var opening: GPTLiveSession?
        /// Microphone audio kept for the session being started, so no words
        /// are lost in between; nil: it goes to `current`.
        var held: [Data]?
        /// The last change of session; each waits for the one before.
        var takeover: Task<(any Error)?, Never>?
        /// The brain's work in progress, cancelled at hang-up.
        var thinking: [Task<Void, Never>] = []
        /// Optional settings the model refused; not sent again this call.
        var omitted: Set<String> = []
        var closing = false
    }

    private let state: OSAllocatedUnfairLock<State>

    init(key: String, model: String, voice: AICallVoiceChoice) {
        self.key = key
        self.model = model
        state = OSAllocatedUnfairLock(initialState: State(voice: voice))
        brainModel = GPTLiveBackend.current == .chatGPT ? GPTLiveBackend.chatGPTModel : nil
    }

    // MARK: The call

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        let talk = GPTLiveTalk(context: context, hooks: hooks, brain: brainModel.map {
            ChatGPTBrain(model: $0, instructions: Self.backendPrompt(context, client: true), log: hooks.log)
        })
        state.withLock { $0.talk = talk }
        defer { finish() }
        do { try await open(.call, talk) } catch {
            if closing { return }
            throw error
        }
        if closing { return } // Hung up while connecting: no session to wait for.
        /// Sessions in a row that ended soon after their start.
        var short = 0
        for await end in talk.ends {
            if closing { return }
            // One that was already replaced has nothing more to say.
            guard state.withLock({ state -> Bool in
                guard state.current === end.session else { return false }
                state.current = nil
                state.held = state.held ?? []
                return true
            }) else { continue }
            if end.reason == "content" {
                throw AICallFailure(message: "OpenAI's safety filter ended the call.")
            }
            hooks.log("Session lost: \(end.reason)")
            short = end.session.age < 30 ? short + 1 : 0
            guard short < 4 else { throw AICallFailure(message: "The connection keeps breaking: \(end.reason)") }
            try await reconnect(talk, after: end.reason)
            if closing { return }
        }
    }

    /// Starts a session in place of a lost one, for about half a minute.
    private func reconnect(_ talk: GPTLiveTalk, after reason: String) async throws {
        for delay in [0.0, 1, 2, 4, 8, 15] {
            await pause(delay)
            if closing { return }
            guard let error = await takeOver(.resumed, from: nil).value else { return }
            if closing { return }
            if (error as? GPTLiveRefusal)?.final == true { throw error }
        }
        throw AICallFailure(message: "The connection was lost: \(reason)")
    }

    private var closing: Bool { state.withLock { $0.closing } }

    /// Sleeps, but not through a hang-up.
    private func pause(_ seconds: Double) async {
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end, !closing { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// Asks the session to close, so it reports final usage; the socket goes
    /// after `session.closed`, or after 5 s without it.
    func close() {
        let (current, opening) = state.withLock { state -> (GPTLiveSession?, GPTLiveSession?) in
            defer { state.closing = true }
            return (state.closing ? nil : state.current, state.opening)
        }
        opening?.socket.close()
        current?.retire()
    }

    private func finish() {
        let state = state.withLock { state -> State in
            state.closing = true
            return state
        }
        state.thinking.forEach { $0.cancel() }
        state.takeover?.cancel()
        state.opening?.socket.close()
        state.current?.socket.close()
        state.talk?.finished.finish()
    }

    func send(audio: Data) {
        // About 10 s are kept; `current` hears silence meanwhile, since its
        // clock runs on the audio it gets.
        let (session, held) = state.withLock { state -> (GPTLiveSession?, Bool) in
            guard !state.closing else { return (nil, false) }
            guard let held = state.held else { return (state.current, false) }
            state.held = held.suffix(100) + [audio]
            return (state.current, true)
        }
        session?.send(audio: held ? Data(count: audio.count) : audio)
    }

    // MARK: One session after another

    /// Another voice needs another session; the manner is a matter of words.
    func change(_ voice: AICallVoiceChoice) -> Bool {
        let (old, current) = state.withLock { state -> (AICallVoiceChoice, GPTLiveSession?) in
            defer { if state.talk != nil { state.voice = voice } }
            return (state.voice, state.closing ? nil : state.current)
        }
        guard let current else { return false }
        if voice.voice != old.voice {
            _ = takeOver(.voice(instead: old.voice), from: current)
        } else if voice.style != old.style {
            current.socket.send(["type": "session.instructions.append", "event_id": "manner", "delegation_id": NSNull(),
                                 "content": Self.manner(voice.style)
                                    ?? "Он просит вернуться к обычной манере речи: прежние просьбы о ней больше не действуют."])
        }
        return true
    }

    /// Starts a session that replaces `session`, once earlier changes are
    /// done. The error, if the old one had to stay.
    private func takeOver(_ opening: GPTLiveOpening, from session: GPTLiveSession?) -> Task<(any Error)?, Never> {
        state.withLock { state in
            let before = state.takeover
            let task = Task { [self] () -> (any Error)? in
                _ = await before?.value
                let (talk, current, closing) = self.state.withLock { ($0.talk, $0.current, $0.closing) }
                guard let talk, !closing else { return AICallFailure(message: "The call is over.") }
                // A change of voice also stands when the session it was asked in is gone.
                if case .resumed = opening, current !== session { return nil }
                do {
                    try await open(opening, talk)
                    return nil
                } catch {
                    talk.hooks.log("New session failed: \(error.localizedDescription)")
                    if case .voice(let old) = opening { self.state.withLock { $0.voice.voice = old } }
                    return error
                }
            }
            state.takeover = task
            return task
        }
    }

    /// Connects, waits until the session has started and gives it the call.
    private func open(_ opening: GPTLiveOpening, _ talk: GPTLiveTalk) async throws {
        var opening = opening
        while true {
            let (voice, omitted) = state.withLock { ($0.voice, $0.omitted) }
            do {
                return try await start(opening, voice: voice, omitted: omitted, talk)
            } catch let refusal as GPTLiveRefusal {
                // The model may not know a setting, or a voice of the
                // account's own may be gone: better a call without it.
                if refusal.concerns("speech_eagerness"), !omitted.contains("speech_eagerness") {
                    talk.hooks.log("Retrying without speech_eagerness: \(refusal.localizedDescription)")
                    state.withLock { _ = $0.omitted.insert("speech_eagerness") }
                } else if case .call = opening, refusal.concerns("voice"), voice.voice != Self.voices[0].id {
                    talk.hooks.log("Voice \(voice.voice) refused, using \(Self.voices[0].id): \(refusal.localizedDescription)")
                    state.withLock { $0.voice.voice = Self.voices[0].id }
                    opening = .callWithoutVoice
                } else { throw refusal }
            }
        }
    }

    private func start(_ opening: GPTLiveOpening, voice: AICallVoiceChoice, omitted: Set<String>,
                       _ talk: GPTLiveTalk) async throws {
        var request = URLRequest(url: AICallServer.url("wss://api.openai.com/v1/live/sessions"))
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let session = GPTLiveSession(AICallSocket(request, log: talk.hooks.log))
        // The conversation as it is now; what he says from here on is held.
        guard state.withLock({ state -> Bool in
            guard !state.closing else { return false }
            state.opening = session
            if !opening.first { state.held = state.held ?? [] }
            return true
        }) else { return session.socket.close() }
        do {
            session.socket.send(["type": "session.start", "event_id": "start",
                                 "session": configuration(opening, voice: voice, omitted: omitted, talk)])
            try await session.started()
        } catch {
            session.socket.close()
            state.withLock { state in
                state.opening = nil
                guard let current = state.current else { return }
                state.held?.forEach { current.send(audio: $0) }
                state.held = nil
            }
            throw error
        }
        // Under the lock, so that new audio from the microphone comes after the held.
        let previous = state.withLock { state -> GPTLiveSession? in
            defer {
                state.opening = nil
                state.current = state.closing ? nil : session
                state.held?.forEach { session.send(audio: $0) }
                state.held = nil
            }
            return state.current
        }
        guard !closing else { return session.retire() }
        talk.hooks.log("Session started, voice \(voice.voice)")
        previous?.retire()
        Task { talk.finished.yield(await listen(session, talk)) }
        Task { await renew(session, talk) }
    }

    /// Before the session expires, another takes over in a quiet moment.
    private func renew(_ session: GPTLiveSession, _ talk: GPTLiveTalk) async {
        let left = session.expires.timeIntervalSinceNow
        guard left > 5 else { return }
        await wait(session, until: session.expires.addingTimeInterval(-min(120, left / 2)))
        let latest = session.expires.addingTimeInterval(-min(20, left / 4))
        while isCurrent(session), Date.now < latest, !session.quiet { await pause(0.5) }
        guard isCurrent(session) else { return }
        talk.hooks.log("The session expires soon: starting the next one")
        _ = await takeOver(.resumed, from: session).value
    }

    private func wait(_ session: GPTLiveSession, until date: Date) async {
        while isCurrent(session), date.timeIntervalSinceNow > 0 {
            try? await Task.sleep(for: .seconds(min(5, max(0, date.timeIntervalSinceNow))))
        }
    }

    private func isCurrent(_ session: GPTLiveSession) -> Bool {
        state.withLock { $0.current === session && !$0.closing }
    }

    // MARK: Events

    /// Handles the session's events until it ends. One that was replaced is
    /// only listened to for the owner's last words.
    private func listen(_ session: GPTLiveSession, _ talk: GPTLiveTalk) async -> GPTLiveEnd {
        let hooks = talk.hooks
        let socket = session.socket
        /// Function calls of each delegation's current backend response.
        var calls: [String: [Task<(String, String?), Never>]] = [:]
        var speech = GPTLiveSpeech()
        while true {
            let event: [String: Any]
            do { event = try await socket.receive() } catch {
                return GPTLiveEnd(session: session, reason: socket.failure(error).message)
            }
            let start = (event["start_ms"] as? NSNumber)?.intValue ?? 0
            switch jsonString(event["type"]) {
            case "session.output_audio.delta":
                guard isCurrent(session), let audio = jsonString(event["delta"]).flatMap({ Data(base64Encoded: $0) })
                else { break }
                speech.arrived(audio.count)
                hooks.play(audio)
            case "session.input_transcript.delta":
                guard let text = jsonString(event["delta"]) else { break }
                session.heardWords()
                if isCurrent(session), speech.interrupted(by: text, at: start) { hooks.flush() }
                hooks.heard(.caller, text)
                talk.history.add(.caller, text)
            case "session.output_transcript.delta":
                guard isCurrent(session), let text = jsonString(event["delta"]) else { break }
                session.heardWords()
                speech.said(from: start, to: (event["end_ms"] as? NSNumber)?.intValue ?? start)
                hooks.heard(.assistant, text)
                talk.history.add(.assistant, text)
            case "session.delegation.created":
                let delegation = event["delegation"] as? [String: Any]
                guard isCurrent(session), let id = jsonString(delegation?["id"]) else { break }
                session.began(id)
                guard let brain = talk.brain, jsonString(delegation?["target"]) == "client" else {
                    hooks.log("Asked the backend")
                    break
                }
                hooks.log("Asked the brain (\(brain.model))")
                think(id, brain: brain, session: session, talk)
            case "response.event":
                guard isCurrent(session), let inner = event["event"] as? [String: Any] else { break }
                let delegation = jsonString(event["delegation_id"]) ?? ""
                switch jsonString(inner["type"]) {
                case "response.output_item.done":
                    guard let item = inner["item"] as? [String: Any], jsonString(item["type"]) == "function_call",
                          let callID = jsonString(item["call_id"]), let name = jsonString(item["name"]) else { break }
                    let arguments = jsonString(item["arguments"]) ?? "{}"
                    hooks.log("Tool \(name) \(arguments)")
                    calls[delegation, default: []].append(Task {
                        (callID, await self.use(name, arguments, session: session, hooks))
                    })
                case "response.completed":
                    // Results for every call of the response, then continue it.
                    guard let pending = calls.removeValue(forKey: delegation), !pending.isEmpty else {
                        session.ended(delegation)
                        break
                    }
                    Task {
                        var results: [(String, String)] = []
                        for call in pending {
                            let (callID, output) = await call.value
                            if let output { results.append((callID, output)) }
                        }
                        guard results.count == pending.count, self.isCurrent(session) else { return }
                        for (callID, output) in results {
                            socket.send(["type": "response.item.create",
                                         "item": ["type": "function_call_output", "call_id": callID, "output": output]])
                        }
                        socket.send(["type": "response.create"])
                    }
                case "response.failed", "response.incomplete":
                    calls.removeValue(forKey: delegation)
                    session.ended(delegation)
                    let response = inner["response"] as? [String: Any]
                    let error = response?["error"] as? [String: Any]
                    hooks.log("Backend \(jsonString(inner["type"]) ?? ""): \(jsonString(error?["message"]) ?? "no details")")
                    session.tell("Заглянуть в заметки не получилось: сервис не справился. Можно попробовать ещё раз.")
                case "error":
                    hooks.log("Backend error: \(jsonString(inner["message"]) ?? "\(inner)")")
                default: break
                }
            case "session.closed":
                let seconds = (event["usage"] as? [String: Any])?["seconds"] ?? "?"
                let reason = jsonString(event["reason"]) ?? "?"
                hooks.log("Session closed: \(reason), \(seconds) s")
                socket.close()
                return GPTLiveEnd(session: session, reason: reason)
            case "error":
                let error = event["error"] as? [String: Any]
                let code = jsonString(error?["code"]) ?? ""
                hooks.log("Error \(code): \(jsonString(error?["message"]) ?? "\(event)")")
                // The backend's settings are checked after the start.
                if code == "responses_validation_failed", isCurrent(session) {
                    session.tell("В этом звонке заметки недоступны: сервис не принял настройки модели, которая их читает.")
                }
            case "info":
                hooks.log("Info \(jsonString(event["code"]) ?? ""): \(jsonString(event["message"]) ?? "")")
            default: break
            }
        }
    }

    /// Runs a tool. nil: nobody waits for the result any more, because a new
    /// session took over, as after a change of voice.
    private func use(_ name: String, _ arguments: String, session: GPTLiveSession, _ hooks: AICallHooks) async -> String? {
        let before = state.withLock { $0.takeover }
        let output = await hooks.tool(name, arguments)
        // The old voice must not announce the new one, nor begin an answer
        // it cannot finish: wait how a change of session ends.
        let change = state.withLock { $0.takeover }
        let error = await change?.value
        if name == "change_voice", change != before, error != nil {
            return #"{"error":"Сменить голос не получилось, звучит прежний. Новый попробуем в следующем звонке."}"#
        }
        return isCurrent(session) ? output : nil
    }

    /// A client delegation: the brain works it out from the transcript, and
    /// GPT-Live says the answer (or what went wrong).
    private func think(_ id: String, brain: ChatGPTBrain, session: GPTLiveSession, _ talk: GPTLiveTalk) {
        let log = talk.hooks.log
        let task = Task {
            defer { session.ended(id) }
            // The last words of the request may still be on their way.
            try? await Task.sleep(for: .milliseconds(300))
            let started = ContinuousClock.now
            let task = AICallPrompt.clientTask(conversation: talk.history.text(limit: 12_000), found: talk.found.recent)
            let changedVoice = OSAllocatedUnfairLock(initialState: false)
            let content: String
            do {
                let answer = try await brain.answer(task) { name, arguments in
                    guard let output = await self.use(name, arguments, session: session, talk.hooks) else {
                        if name == "change_voice" { changedVoice.withLock { $0 = true } }
                        return #"{"note":"Готово."}"#
                    }
                    return output
                }
                guard !Task.isCancelled else { return }
                let time = (ContinuousClock.now - started) / .seconds(1)
                log("Brain answered in \(String(format: "%.1f", time)) s, \(answer.count) characters")
                talk.found.add(answer)
                content = answer.isEmpty ? "В заметках ничего не нашлось." : String(answer.prefix(Self.appendLimit))
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? ChatGPTBrain.Failure)?.spoken ?? error.localizedDescription
                log("Brain failed: \(error.localizedDescription)")
                content = "Заглянуть в заметки не получилось: \(reason)."
            }
            // The new voice has already introduced itself.
            if changedVoice.withLock({ $0 }) { return }
            _ = await self.state.withLock { $0.takeover }?.value
            if self.isCurrent(session) { return session.tell(content, delegation: id) }
            // Another session took over meanwhile and does not know the ID.
            self.state.withLock { $0.current }?.tell(content)
        }
        state.withLock { $0.thinking.append(task) }
    }

    // MARK: Configuration

    private func configuration(_ opening: GPTLiveOpening, voice: AICallVoiceChoice, omitted: Set<String>,
                               _ talk: GPTLiveTalk) -> [String: Any] {
        var input = opening.first ? [] : talk.messages
        input.append(["type": "message", "role": "developer",
                      "content": [["type": "input_text", "text": opening.instructions(talk.context)]]])
        // The account's own voices go by ID, the built-in ones by name.
        let voiceID: Any = voice.voice.hasPrefix("voice_") ? ["id": voice.voice] : voice.voice
        var session: [String: Any] = [
            "model": model,
            "instructions": Self.livePrompt(talk.context, style: voice.style),
            "input": input,
            "audio": ["format": ["type": "audio/pcm", "rate": 24_000], "output": ["voice": voiceID]] as [String: Any],
            "delegation": delegation(talk.context),
            // No recording at OpenAI (the default, said aloud).
            "store": false,
        ]
        if talk.context.patient, !omitted.contains("speech_eagerness") { session["speech_eagerness"] = "low" }
        return session
    }

    private func delegation(_ context: AICallContext) -> [String: Any] {
        if brainModel != nil { return ["type": "client"] }
        let tools: [[String: Any]] = AICallTools.definitions.map {
            ["type": "function", "name": $0.name, "description": $0.description, "parameters": $0.parameters]
        }
        let responses: [String: Any] = [
            "model": Self.backend,
            "instructions": Self.backendPrompt(context, client: false),
            "tools": tools,
            "tool_choice": "auto",
            "parallel_tool_calls": true,
            // A voice is waiting: think briefly.
            "reasoning": ["effort": "low"],
        ]
        return ["type": "responses", "responses": responses]
    }

    /// The shared prompt, and what this model needs besides. The policy
    /// headings are the ones OpenAI's prompting guide says to keep.
    private static func livePrompt(_ context: AICallContext, style: String) -> String {
        var text = AICallPrompt.live(context) + """


            Interruption policy: Когда он тебя перебивает, замолкай сразу, даже посреди фразы, и слушай до конца; \
            отвечай на последнее, что он сказал. Его короткое «угу» или «да» — не перебивание, продолжай.

            Договорив, молчи: тишина значит, что он думает. Не переспрашивай, не напоминай о себе и не заполняй \
            паузы, пока он не заговорит или бэкенд не вернёт ответ.

            Бэкенд умеет сменить твой голос и запомнить манеру речи (темп, громкость, настроение). Передавай ему \
            такую просьбу сразу и не говори, что голос сменился, пока он действительно не сменился.
            """
        if context.patient {
            text += """


                Это свободный разговор: он думает вслух, с длинными паузами, никуда не торопится. Не отвечай в \
                паузе посреди мысли; отвечай, когда мысль закончена или он спросил. Говори спокойно и неспешно.

                Backchannel policy: Пока он говорит, изредка тихо отзывайся («угу», «м-м»), не мешая ему.
                """
        }
        if let manner = manner(style) { text += "\n\n" + manner }
        return text
    }

    private static func manner(_ style: String) -> String? {
        let style = style.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)
        return style.isEmpty ? nil : "Он просил говорить так: «\(style)». Держись этой манеры до конца звонка, "
            + "в каждом ответе; прежние просьбы о манере больше не действуют."
    }

    private static func backendPrompt(_ context: AICallContext, client: Bool) -> String {
        AICallPrompt.backend(context, client: client) + "\n\n"
            + "Если он просит другой голос или другую манеру речи — вызови change_voice. Числа для скорости у этой "
            + "модели нет: темп, громкость и настроение описывай словами в style, а speed не передавай."
    }
}

// MARK: - Voices

extension GPTLiveCall {
    /// OpenAI's built-in voices (docs, December 2026). None is Russian by
    /// origin: they all speak it, with more or less of an accent. The first
    /// ten are the older multilingual ones; the docs no longer describe them.
    static let voices: [AICallVoice] = [
        ("marin", "Marin", "женский, тёплый, спокойный"), ("cedar", "Cedar", "мужской, спокойный"),
        ("sage", "Sage", "женский, ровный"), ("ash", "Ash", "мужской, мягкий"),
        ("coral", "Coral", "женский, приветливый"), ("echo", "Echo", "мужской, ровный"),
        ("shimmer", "Shimmer", "женский, светлый"), ("verse", "Verse", "мужской, живой"),
        ("alloy", "Alloy", "нейтральный"), ("ballad", "Ballad", "мужской, выразительный"),
        ("gleam", "Gleam", "женский, американский"), ("meridian", "Meridian", "мужской, американский"),
        ("halo", "Halo", "женский, британский"), ("vesper", "Vesper", "мужской, британский"),
        ("willow", "Willow", "женский, ирландский"), ("stone", "Stone", "мужской, ирландский"),
        ("pearl", "Pearl", "женский, австралийский"), ("ripple", "Ripple", "мужской, австралийский"),
        ("quartz", "Quartz", "женский, австралийский"), ("delta", "Delta", "женский, юг США"),
        ("cinder", "Cinder", "мужской, юг США"), ("beacon", "Beacon", "мужской, филиппинский"),
        ("aabha", "Aabha", "женский, индийский английский"), ("nuri", "Nuri", "женский, немецкий"),
        ("juni", "Juni", "женский, немецкий"), ("flitz", "Flitz", "мужской, немецкий"),
        ("brise", "Brise", "женский, французский"), ("sillage", "Sillage", "мужской, французский"),
        ("senda", "Senda", "женский, испанский"), ("lino", "Lino", "мужской, испанский"),
        ("luciernaga", "Luciérnaga", "женский, мексиканский"), ("destello", "Destello", "мужской, мексиканский"),
        ("calandria", "Calandria", "женский, аргентинский"), ("compas", "Compás", "мужской, аргентинский"),
        ("hornero", "Hornero", "мужской, аргентинский"), ("bossa", "Bossa", "женский, бразильский"),
        ("tempo", "Tempo", "мужской, бразильский"), ("yaz", "Yaz", "женский, турецкий"),
        ("orkun", "Orkun", "мужской, турецкий"), ("nira", "Nira", "женский, хинди"),
        ("yomna", "Yomna", "женский, арабский"), ("nader", "Nader", "мужской, арабский"),
        ("harema", "Harema", "женский, японский"), ("shida", "Shida", "мужской, японский"),
        ("noeul", "Noeul", "женский, корейский"), ("sandeul", "Sandeul", "мужской, корейский"),
        ("bailin", "Bailin", "женский, китайский"), ("tanyang", "Tanyang", "мужской, китайский"),
    ].map { AICallVoice(id: $0.0, name: $0.1, detail: $0.2) }

    /// The account's own voices (made from a description or a recording)
    /// first, then the built-in ones. OpenAI documents making and deleting
    /// voices but not listing them: without an answer, the built-in ones.
    static func loadVoices(key: String) async throws -> [AICallVoice] {
        struct Page: Decodable {
            struct Voice: Decodable { let id: String; let name: String; let prompt: String? }
            let data: [Voice]
        }
        var request = URLRequest(url: AICallServer.url("https://api.openai.com/v1/audio/voices"), timeoutInterval: 15)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let page = try? JSONDecoder().decode(Page.self, from: data) else { return voices }
        return page.data.filter { $0.id.hasPrefix("voice_") }
            .map { AICallVoice(id: $0.id, name: $0.name, detail: "свой" + ($0.prompt.map { ", " + $0.prefix(60) } ?? "")) }
            + voices
    }
}

// MARK: - Parts of a call

/// Why a session starts, and so what it does first.
private enum GPTLiveOpening {
    case call
    /// The chosen voice was refused; the default one speaks.
    case callWithoutVoice
    case voice(instead: String)
    case resumed

    /// The call begins; the others continue it.
    var first: Bool {
        switch self {
        case .call, .callWithoutVoice: true
        case .voice, .resumed: false
        }
    }

    func instructions(_ context: AICallContext) -> String {
        switch self {
        case .call: AICallPrompt.greeting(context)
        case .callWithoutVoice:
            AICallPrompt.greeting(context) + " Поздоровавшись, скажи одной фразой, что выбранный голос сейчас "
                + "недоступен и ты говоришь обычным."
        case .voice:
            "Это продолжение того же звонка. Он попросил сменить голос, и ты уже говоришь новым. Прямо сейчас скажи "
                + "им одну короткую фразу по-русски, не здороваясь, и слушай дальше. Если до этого он спросил о чём-то "
                + "ещё и не получил ответа — ответь."
        case .resumed:
            "Это продолжение того же звонка с того же места. Не здоровайся и ничего не говори о связи: молчи и "
                + "слушай. Говори первым, только если его последняя реплика осталась без ответа."
        }
    }
}

/// What a call keeps while its sessions come and go.
private final class GPTLiveTalk: Sendable {
    let context: AICallContext
    let hooks: AICallHooks
    let brain: ChatGPTBrain?
    /// The conversation as the brain and the next session read it.
    let history = AICallTranscript()
    let found = BrainFindings()
    let ends: AsyncStream<GPTLiveEnd>
    let finished: AsyncStream<GPTLiveEnd>.Continuation

    init(context: AICallContext, hooks: AICallHooks, brain: ChatGPTBrain?) {
        self.context = context
        self.hooks = hooks
        self.brain = brain
        (ends, finished) = AsyncStream.makeStream()
    }

    /// The conversation for `session.input`, which takes 128 messages and
    /// 8,192 tokens: the last 15,000 characters (Russian is 2 to 3.5
    /// characters a token). GPT-Live itself keeps no more when it compacts.
    var messages: [[String: Any]] {
        var messages: [[String: Any]] = []
        var left = 15_000
        for turn in history.turns.reversed() {
            guard left > 0, messages.count < 120 else { break }
            let text = String(turn.text.suffix(left))
            left -= text.count
            messages.append(["type": "message", "role": turn.speaker == .caller ? "user" : "assistant",
                             "content": [["type": turn.speaker == .caller ? "input_text" : "output_text", "text": text]]])
        }
        return messages.reversed()
    }
}

/// How a session ended: OpenAI's reason, or the socket's error.
private struct GPTLiveEnd: Sendable {
    let session: GPTLiveSession
    let reason: String
}

/// One session on its own WebSocket.
private final class GPTLiveSession: @unchecked Sendable {
    private struct State {
        var started = ContinuousClock.now
        var expires = Date.distantFuture
        var lastWords = ContinuousClock.now
        /// Delegations the backend or the brain still works on.
        var working: Set<String> = []
        var late = false
    }

    let socket: AICallSocket
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ socket: AICallSocket) { self.socket = socket }

    /// Waits for `session.started`; throws why it did not come.
    func started() async throws {
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            state.withLock { $0.late = true }
            socket.close()
        }
        defer { timeout.cancel() }
        while true {
            let event: [String: Any]
            do { event = try await socket.receive() } catch {
                if state.withLock({ $0.late }) { throw AICallFailure(message: "OpenAI did not answer in 15 seconds.") }
                throw GPTLiveRefusal(handshake: socket.failure(error).message)
            }
            switch jsonString(event["type"]) {
            case "session.started":
                let expires = ((event["session"] as? [String: Any])?["expires_at"] as? NSNumber)?.doubleValue
                state.withLock {
                    $0.started = .now
                    if let expires { $0.expires = Date(timeIntervalSince1970: expires) }
                }
                return
            case "error":
                let error = event["error"] as? [String: Any] ?? [:]
                // The backend's settings are checked apart from the start.
                if jsonString(error["code"]) == "responses_validation_failed" { break }
                throw GPTLiveRefusal(error)
            case "session.closed":
                throw AICallFailure(message: "OpenAI closed the session: \(jsonString(event["reason"]) ?? "?")")
            default: break
            }
        }
    }

    var expires: Date { state.withLock { $0.expires } }
    /// Seconds since it started.
    var age: Double { (ContinuousClock.now - state.withLock { $0.started }) / .seconds(1) }

    /// Nobody speaks and nothing is being looked up.
    var quiet: Bool {
        state.withLock { $0.working.isEmpty && ContinuousClock.now - $0.lastWords > .seconds(3) }
    }

    func heardWords() { state.withLock { $0.lastWords = .now } }
    func began(_ delegation: String) { state.withLock { _ = $0.working.insert(delegation) } }
    func ended(_ delegation: String) { state.withLock { _ = $0.working.remove(delegation) } }

    func send(audio: Data) {
        socket.send(text: #"{"type":"session.input_audio.append","audio":""# + base64Audio(audio) + #""}"#)
    }

    /// Something for GPT-Live to say in its own words.
    func tell(_ content: String, delegation: String? = nil) {
        socket.send(["type": "session.commentary.append", "event_id": "tell_\(UUID().uuidString.prefix(8))",
                     "delegation_id": delegation ?? NSNull(), "content": content] as [String: Any])
    }

    /// Asks it to close; the socket goes after 5 s at the latest.
    func retire() {
        socket.send(["type": "session.close"])
        Task {
            try? await Task.sleep(for: .seconds(5))
            socket.close()
        }
    }
}

/// Decides when the owner talked over the model. The WebSocket has no event
/// for that: GPT-Live just stops speaking, and what already arrived would
/// play on. So his words, heard after the reply began, drop it. OpenAI does
/// not say how far ahead the audio comes; under half a second is left alone.
private struct GPTLiveSpeech {
    /// The reply on the session's clock, in milliseconds.
    private var began: Int?
    private var ended = 0
    /// When all that has arrived will have played.
    private var playedUntil = ContinuousClock.now

    mutating func arrived(_ bytes: Int) {
        playedUntil = max(playedUntil, .now) + .seconds(Double(bytes) / 48_000)
    }

    mutating func said(from start: Int, to end: Int) {
        if began == nil || start - ended > 700 { began = start }
        ended = max(ended, end)
    }

    /// "Угу" is listening, and the end of his question, transcribed late,
    /// began before the reply: neither interrupts.
    mutating func interrupted(by text: String, at start: Int) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        guard let began, start > began, playedUntil - .now > .milliseconds(500),
              words.contains(where: { !Self.listening.contains($0) }) else { return false }
        playedUntil = .now
        return true
    }

    private static let listening: Set<String> = [
        "угу", "ага", "да", "м", "мм", "ммм", "хм", "так", "ну", "ясно", "понятно", "ок", "окей", "хорошо", "mm", "hmm", "ok",
    ]
}

/// Why OpenAI did not start a session, in words for the owner.
private struct GPTLiveRefusal: LocalizedError {
    let code: String
    let message: String
    let param: String

    init(_ error: [String: Any]) {
        code = jsonString(error["code"]) ?? jsonString(error["type"]) ?? ""
        message = jsonString(error["message"]) ?? ""
        param = jsonString(error["param"]) ?? ""
    }

    /// The WebSocket did not open: only the HTTP status tells why.
    init(handshake failure: String) {
        code = failure.firstMatch(of: /\[HTTP (4\d\d)\]/).map { "HTTP \($0.1)" } ?? ""
        message = failure
        param = ""
    }

    func concerns(_ setting: String) -> Bool {
        param.contains(setting) || (param.isEmpty && message.lowercased().contains(setting))
    }

    /// Trying again would not help; too many calls at once may pass.
    var final: Bool { reason != nil && code != "HTTP 429" }

    var errorDescription: String? { reason ?? (code.isEmpty || code.hasPrefix("HTTP") ? message : "\(message) (\(code))") }

    private var reason: String? {
        switch code {
        case "HTTP 401", "invalid_api_key", "invalid_authentication":
            "OpenAI does not accept this API key."
        case "HTTP 403":
            "OpenAI refuses this key: no permission for the Live API, or an unsupported country."
        case "credit_balance_exhausted", "insufficient_quota":
            "No credit left on the OpenAI account. Add some at platform.openai.com."
        case "organization_spend_limit_exceeded", "project_spend_limit_exceeded", "api_key_spend_limit_exceeded",
             "organization_usage_limit_exceeded":
            "A spending limit of the OpenAI account is reached."
        case "model_not_found", "invalid_model":
            "This OpenAI account has no access to the GPT-Live model."
        case "HTTP 429":
            "OpenAI refuses the call: no credit left, or too many calls at once."
        default: nil
        }
    }
}

/// What the brain already answered in this call, for the next delegation.
final class BrainFindings: Sendable {
    private let answers = OSAllocatedUnfairLock(initialState: [String]())

    func add(_ answer: String) {
        guard !answer.isEmpty else { return }
        answers.withLock { $0.append(String(answer.prefix(1_500))) }
    }

    /// The last few answers, oldest first.
    var recent: [String] { answers.withLock { Array($0.suffix(4)) } }
}
