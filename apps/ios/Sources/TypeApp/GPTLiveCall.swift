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
final class GPTLiveCall: AICallProvider, @unchecked Sendable {
    static let voices = [AICallVoice(id: "marin", name: "Marin")]
    static let controls = AICallVoiceControls()
    let inputRate = 24_000.0
    let outputRate = 24_000.0
    /// The backend that reasons and calls the tools (OpenAI's suggested start).
    static let backend = "gpt-6-luna"
    /// GPT-Live takes at most 500 tokens per append.
    private static let appendLimit = 1_200
    private let key: String
    /// The ChatGPT plan's model for client delegation; nil: OpenAI's backend.
    private let brainModel: String?
    private let link = OSAllocatedUnfairLock(initialState: AICallLink())
    /// The brain's work in progress, cancelled at hang-up.
    private let thinking = OSAllocatedUnfairLock(initialState: [Task<Void, Never>]())

    private let voice: AICallVoiceChoice

    init(key: String, model: String, voice: AICallVoiceChoice) {
        self.key = key
        self.voice = voice
        brainModel = GPTLiveBackend.current == .chatGPT ? GPTLiveBackend.chatGPTModel : nil
    }

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        var request = URLRequest(url: AICallServer.url("wss://api.openai.com/v1/live/sessions"))
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let socket = AICallSocket(request, log: hooks.log)
        if link.withLock({ link -> Bool in
            link.socket = socket
            return link.closing
        }) { return socket.close() }
        defer { thinking.withLock { $0 }.forEach { $0.cancel() } }
        socket.send(["type": "session.start", "event_id": "start", "session": session(context)])
        /// Function calls of each delegation's current backend response.
        var calls: [String: [Task<(String, String), Never>]] = [:]
        /// The conversation as the brain reads it.
        let history = AICallTranscript()
        let brain = brainModel.map {
            ChatGPTBrain(model: $0, instructions: AICallPrompt.backend(context, client: true), tool: hooks.tool,
                         log: hooks.log)
        }
        let found = BrainFindings()
        while true {
            let event: [String: Any]
            do { event = try await socket.receive() } catch {
                if link.withLock({ $0.closing }) { return }
                throw socket.failure(error)
            }
            switch jsonString(event["type"]) {
            case "session.started":
                link.withLock { $0.ready = true }
                hooks.log("Session started")
            case "session.output_audio.delta":
                if let audio = jsonString(event["delta"]).flatMap({ Data(base64Encoded: $0) }) { hooks.play(audio) }
            case "session.input_transcript.delta":
                if let text = jsonString(event["delta"]) {
                    hooks.heard(.caller, text)
                    history.add(.caller, text)
                }
            case "session.output_transcript.delta":
                if let text = jsonString(event["delta"]) {
                    hooks.heard(.assistant, text)
                    history.add(.assistant, text)
                }
            case "session.delegation.created":
                let delegation = event["delegation"] as? [String: Any]
                guard let brain, jsonString(delegation?["target"]) == "client", let id = jsonString(delegation?["id"]) else {
                    hooks.log("Asked the backend")
                    break
                }
                hooks.log("Asked the brain (\(brain.model))")
                think(id, brain: brain, history: history, found: found, socket: socket, log: hooks.log)
            case "session.commentary.appended", "session.thinking.appended":
                break
            case "response.event":
                guard let inner = event["event"] as? [String: Any] else { break }
                let delegation = jsonString(event["delegation_id"]) ?? ""
                switch jsonString(inner["type"]) {
                case "response.output_item.done":
                    guard let item = inner["item"] as? [String: Any], jsonString(item["type"]) == "function_call",
                          let callID = jsonString(item["call_id"]), let name = jsonString(item["name"]) else { break }
                    let arguments = jsonString(item["arguments"]) ?? "{}"
                    hooks.log("Tool \(name) \(arguments)")
                    let tool = hooks.tool
                    calls[delegation, default: []].append(Task { (callID, await tool(name, arguments)) })
                case "response.completed":
                    // Results for every call of the response, then continue it.
                    guard let pending = calls.removeValue(forKey: delegation), !pending.isEmpty else { break }
                    Task {
                        for call in pending {
                            let (callID, output) = await call.value
                            socket.send(["type": "response.item.create",
                                         "item": ["type": "function_call_output", "call_id": callID, "output": output]])
                        }
                        socket.send(["type": "response.create"])
                    }
                case "response.failed", "response.incomplete":
                    calls.removeValue(forKey: delegation)
                    let response = inner["response"] as? [String: Any]
                    let error = (response?["error"] as? [String: Any]).flatMap { jsonString($0["message"]) }
                    hooks.log("Backend \(jsonString(inner["type"]) ?? ""): \(error ?? "no details")")
                case "error":
                    hooks.log("Backend error: \(jsonString(inner["message"]) ?? "\(inner)")")
                default: break
                }
            case "session.usage.updated":
                break
            case "session.closed":
                let seconds = (event["usage"] as? [String: Any])?["seconds"] ?? "?"
                hooks.log("Session closed: \(jsonString(event["reason"]) ?? "?"), \(seconds) s")
                link.withLock { $0.closing = true }
                socket.close()
                return
            case "error":
                let error = event["error"] as? [String: Any]
                hooks.log("Error \(jsonString(error?["code"]) ?? ""): \(jsonString(error?["message"]) ?? "\(event)")")
            case "info":
                hooks.log("Info \(jsonString(event["code"]) ?? ""): \(jsonString(event["message"]) ?? "")")
            default: break
            }
        }
    }

    /// A client delegation: the brain works it out from the transcript, and
    /// GPT-Live says the answer (or what went wrong).
    private func think(_ id: String, brain: ChatGPTBrain, history: AICallTranscript, found: BrainFindings,
                       socket: AICallSocket, log: @escaping @Sendable (String) -> Void) {
        let task = Task {
            // The last words of the request may still be on their way.
            try? await Task.sleep(for: .milliseconds(300))
            let started = ContinuousClock.now
            let task = AICallPrompt.clientTask(conversation: history.text(limit: 12_000), found: found.recent)
            let content: String
            do {
                let answer = try await brain.answer(task)
                guard !Task.isCancelled else { return }
                let seconds = Double((ContinuousClock.now - started).components.seconds)
                    + Double((ContinuousClock.now - started).components.attoseconds) / 1e18
                log("Brain answered in \(String(format: "%.1f", seconds)) s, \(answer.count) characters")
                found.add(answer)
                content = answer.isEmpty ? "В заметках ничего не нашлось." : String(answer.prefix(Self.appendLimit))
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? ChatGPTBrain.Failure)?.spoken ?? error.localizedDescription
                log("Brain failed: \(error.localizedDescription)")
                content = "Заглянуть в заметки не получилось: \(reason)."
            }
            socket.send(["type": "session.commentary.append", "event_id": "brain_\(UUID().uuidString.prefix(8))",
                         "delegation_id": id, "content": content])
        }
        thinking.withLock { $0.append(task) }
    }

    private func session(_ context: AICallContext) -> [String: Any] {
        [
            "model": "gpt-live-1.1",
            "instructions": AICallPrompt.live(context),
            "input": [["type": "message", "role": "developer",
                       "content": [["type": "input_text", "text": AICallPrompt.greeting(context)]]]],
            "audio": ["format": ["type": "audio/pcm", "rate": 24_000], "output": ["voice": voice.voice]],
            "delegation": delegation(context),
        ]
    }

    private func delegation(_ context: AICallContext) -> [String: Any] {
        if brainModel != nil { return ["type": "client"] }
        let tools: [[String: Any]] = AICallTools.definitions.map {
            ["type": "function", "name": $0.name, "description": $0.description, "parameters": $0.parameters]
        }
        let responses: [String: Any] = [
            "model": Self.backend,
            "instructions": AICallPrompt.backend(context),
            "tools": tools,
            "tool_choice": "auto",
            "parallel_tool_calls": true,
        ]
        return ["type": "responses", "responses": responses]
    }

    func send(audio: Data) {
        guard let socket = link.withLock({ $0.ready && !$0.closing ? $0.socket : nil }) else { return }
        socket.send(text: #"{"type":"session.input_audio.append","audio":""# + base64Audio(audio) + #""}"#)
    }

    /// Asks the session to close, so it reports final usage; the socket goes
    /// after `session.closed`, or after 5 s without it.
    func close() {
        let (socket, ready) = link.withLock { link -> (AICallSocket?, Bool) in
            defer { link.closing = true }
            return (link.socket, link.ready && !link.closing)
        }
        guard let socket else { return }
        guard ready else { return socket.close() }
        socket.send(["type": "session.close"])
        Task {
            try? await Task.sleep(for: .seconds(5))
            socket.close()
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
