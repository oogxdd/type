import Foundation
import os

// The models an `AICall` can talk to, each over its own WebSocket protocol.
// All three are speech-to-speech: the model hears the audio and speaks.
// docs/IOS_AI_CALL.md has the protocol notes and links.

enum AICallSpeaker: Sendable { case caller, assistant }

/// What a model's session needs from the call. All of it is safe to call
/// from the socket's thread.
struct AICallHooks: Sendable {
    /// The model's speech, 16-bit mono PCM at the provider's output rate.
    let play: @Sendable (Data) -> Void
    /// The caller talked over the model: drop its queued speech.
    let flush: @Sendable () -> Void
    /// Transcript text as it arrives.
    let heard: @Sendable (AICallSpeaker, String) -> Void
    /// Runs a tool (`AICallTools`): name and JSON arguments in, JSON out.
    let tool: @Sendable (String, String) async -> String
    let log: @Sendable (String) -> Void
}

protocol AICallProvider: AnyObject, Sendable {
    var inputRate: Double { get }
    var outputRate: Double { get }
    /// Connects and talks until the session ends; throws when it fails.
    func run(context: AICallContext, hooks: AICallHooks) async throws
    /// Microphone audio (16-bit mono PCM at `inputRate`), from the tap's
    /// thread. Dropped until the session is ready.
    func send(audio: Data)
    /// Hang up: `run` returns soon after.
    func close()
}

enum AICallModel: String, CaseIterable, Identifiable, Sendable {
    case gptLive = "gpt-live-1.1"
    case grok = "grok-voice-latest"
    case gemini38 = "gemini-3.8-live"
    case gemini4 = "gemini-4-live"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gptLive: "GPT-Live 1.1"
        case .grok: "Grok Voice"
        case .gemini38: "Gemini 3.8 Live"
        case .gemini4: "Gemini 4 Live"
        }
    }

    var vendor: AICallVendor {
        switch self {
        case .gptLive: .openai
        case .grok: .xai
        case .gemini38, .gemini4: .google
        }
    }

    private static let key = "aiCallModel"

    static var current: AICallModel {
        get { UserDefaults.standard.string(forKey: key).flatMap(AICallModel.init) ?? .gptLive }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    func provider(key: String) -> AICallProvider {
        switch self {
        case .gptLive: GPTLiveCall(key: key, brainModel: GPTLiveBackend.current == .chatGPT
                                   ? GPTLiveBackend.chatGPTModel : nil)
        case .grok: GrokCall(key: key, model: rawValue)
        case .gemini38, .gemini4: GeminiLiveCall(key: key, model: rawValue)
        }
    }
}

enum AICallVendor: String, CaseIterable, Identifiable, Sendable {
    case openai, xai, google

    var id: String { rawValue }

    var name: String {
        switch self {
        case .openai: "OpenAI"
        case .xai: "xAI"
        case .google: "Google AI Studio"
        }
    }
}

struct AICallFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// One WebSocket: JSON text out, JSON (text or binary frames) in.
final class AICallSocket: @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let log: @Sendable (String) -> Void

    init(_ request: URLRequest, log: @escaping @Sendable (String) -> Void) {
        task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = 32 << 20
        self.log = log
        task.resume()
    }

    func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        send(text: String(decoding: data, as: UTF8.self))
    }

    /// Sends keep their order (the task queues them).
    func send(text: String) {
        task.send(.string(text)) { [log] error in
            if let error { log("Send failed: \(error.localizedDescription)") }
        }
    }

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

    /// Why the connection ended, with the server's close code and reason.
    func failure(_ error: Error) -> AICallFailure {
        var text = error.localizedDescription
        if task.closeCode != .invalid {
            text += " (close \(task.closeCode.rawValue)"
            if let reason = task.closeReason.flatMap({ String(data: $0, encoding: .utf8) }), !reason.isEmpty {
                text += ": \(reason)"
            }
            text += ")"
        }
        if let response = task.response as? HTTPURLResponse { text += " [HTTP \(response.statusCode)]" }
        return AICallFailure(message: text)
    }
}

/// Socket, readiness and hang-up, shared by the providers.
private struct Link {
    var socket: AICallSocket?
    var ready = false
    var closing = false
}

private func base64Audio(_ pcm: Data) -> String { pcm.base64EncodedString() }

private func string(_ value: Any?) -> String? { value as? String }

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
    let inputRate = 24_000.0
    let outputRate = 24_000.0
    /// The backend that reasons and calls the tools (OpenAI's suggested start).
    static let backend = "gpt-6-luna"
    /// GPT-Live takes at most 500 tokens per append.
    private static let appendLimit = 1_200
    private let key: String
    /// The ChatGPT plan's model for client delegation; nil: OpenAI's backend.
    private let brainModel: String?
    private let link = OSAllocatedUnfairLock(initialState: Link())
    /// The brain's work in progress, cancelled at hang-up.
    private let thinking = OSAllocatedUnfairLock(initialState: [Task<Void, Never>]())

    init(key: String, brainModel: String? = nil) {
        self.key = key
        self.brainModel = brainModel
    }

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/live/sessions")!)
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
            switch string(event["type"]) {
            case "session.started":
                link.withLock { $0.ready = true }
                hooks.log("Session started")
            case "session.output_audio.delta":
                if let audio = string(event["delta"]).flatMap({ Data(base64Encoded: $0) }) { hooks.play(audio) }
            case "session.input_transcript.delta":
                if let text = string(event["delta"]) {
                    hooks.heard(.caller, text)
                    history.add(.caller, text)
                }
            case "session.output_transcript.delta":
                if let text = string(event["delta"]) {
                    hooks.heard(.assistant, text)
                    history.add(.assistant, text)
                }
            case "session.delegation.created":
                let delegation = event["delegation"] as? [String: Any]
                guard let brain, string(delegation?["target"]) == "client", let id = string(delegation?["id"]) else {
                    hooks.log("Asked the backend")
                    break
                }
                hooks.log("Asked the brain (\(brain.model))")
                think(id, brain: brain, history: history, found: found, socket: socket, log: hooks.log)
            case "session.commentary.appended", "session.thinking.appended":
                break
            case "response.event":
                guard let inner = event["event"] as? [String: Any] else { break }
                let delegation = string(event["delegation_id"]) ?? ""
                switch string(inner["type"]) {
                case "response.output_item.done":
                    guard let item = inner["item"] as? [String: Any], string(item["type"]) == "function_call",
                          let callID = string(item["call_id"]), let name = string(item["name"]) else { break }
                    let arguments = string(item["arguments"]) ?? "{}"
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
                    let error = (response?["error"] as? [String: Any]).flatMap { string($0["message"]) }
                    hooks.log("Backend \(string(inner["type"]) ?? ""): \(error ?? "no details")")
                case "error":
                    hooks.log("Backend error: \(string(inner["message"]) ?? "\(inner)")")
                default: break
                }
            case "session.usage.updated":
                break
            case "session.closed":
                let seconds = (event["usage"] as? [String: Any])?["seconds"] ?? "?"
                hooks.log("Session closed: \(string(event["reason"]) ?? "?"), \(seconds) s")
                link.withLock { $0.closing = true }
                socket.close()
                return
            case "error":
                let error = event["error"] as? [String: Any]
                hooks.log("Error \(string(error?["code"]) ?? ""): \(string(error?["message"]) ?? "\(event)")")
            case "info":
                hooks.log("Info \(string(event["code"]) ?? ""): \(string(event["message"]) ?? "")")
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
                       "content": [["type": "input_text", "text": AICallPrompt.greeting]]]],
            "audio": ["format": ["type": "audio/pcm", "rate": 24_000], "output": ["voice": "marin"]],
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

// MARK: - xAI Grok Voice

/// `grok-voice-latest` over `wss://api.x.ai/v1/realtime`, the OpenAI
/// Realtime protocol: the model calls the tools itself
/// (`response.function_call_arguments.done` → `function_call_output`, then
/// `response.create` once all are back).
final class GrokCall: AICallProvider, @unchecked Sendable {
    let inputRate = 24_000.0
    let outputRate = 24_000.0
    private let key: String
    private let model: String
    private let link = OSAllocatedUnfairLock(initialState: Link())

    init(key: String, model: String) {
        self.key = key
        self.model = model
    }

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        var request = URLRequest(url: URL(string: "wss://api.x.ai/v1/realtime?model=\(model)")!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let socket = AICallSocket(request, log: hooks.log)
        if link.withLock({ link -> Bool in
            link.socket = socket
            return link.closing
        }) { return socket.close() }
        socket.send(["type": "session.update", "session": session(context)])
        var calls: [Task<(String, String), Never>] = []
        while true {
            let event: [String: Any]
            do { event = try await socket.receive() } catch {
                if link.withLock({ $0.closing }) { return }
                throw socket.failure(error)
            }
            switch string(event["type"]) {
            case "session.updated":
                let first = link.withLock { link -> Bool in
                    defer { link.ready = true }
                    return !link.ready
                }
                if first {
                    hooks.log("Session started")
                    socket.send(["type": "response.create"]) // The greeting.
                }
            case "response.output_audio.delta", "response.audio.delta":
                if let audio = string(event["delta"]).flatMap({ Data(base64Encoded: $0) }) { hooks.play(audio) }
            case "input_audio_buffer.speech_started":
                hooks.flush()
            case "conversation.item.input_audio_transcription.completed":
                if let text = string(event["transcript"]) { hooks.heard(.caller, text + " ") }
            case "response.output_audio_transcript.delta":
                if let text = string(event["delta"]) { hooks.heard(.assistant, text) }
            case "response.function_call_arguments.done":
                guard let callID = string(event["call_id"]), let name = string(event["name"]) else { break }
                let arguments = string(event["arguments"]) ?? "{}"
                hooks.log("Tool \(name) \(arguments)")
                let tool = hooks.tool
                calls.append(Task { (callID, await tool(name, arguments)) })
            case "response.done":
                guard !calls.isEmpty else { break }
                let pending = calls
                calls = []
                Task {
                    for call in pending {
                        let (callID, output) = await call.value
                        socket.send(["type": "conversation.item.create",
                                     "item": ["type": "function_call_output", "call_id": callID, "output": output]])
                    }
                    socket.send(["type": "response.create"])
                }
            case "error":
                let error = event["error"] as? [String: Any]
                hooks.log("Error \(string(error?["code"]) ?? ""): \(string(error?["message"]) ?? "\(event)")")
            default: break
            }
        }
    }

    private func session(_ context: AICallContext) -> [String: Any] {
        [
            "instructions": AICallPrompt.single(context),
            "voice": "eve",
            "turn_detection": ["type": "server_vad"],
            "audio": [
                "input": ["format": ["type": "audio/pcm", "rate": 24_000],
                          "transcription": ["language_hint": "ru"]],
                "output": ["format": ["type": "audio/pcm", "rate": 24_000]],
            ],
            "tools": AICallTools.definitions.map {
                ["type": "function", "name": $0.name, "description": $0.description, "parameters": $0.parameters]
            },
        ]
    }

    func send(audio: Data) {
        guard let socket = link.withLock({ $0.ready && !$0.closing ? $0.socket : nil }) else { return }
        socket.send(text: #"{"type":"input_audio_buffer.append","audio":""# + base64Audio(audio) + #""}"#)
    }

    func close() {
        let socket = link.withLock { link -> AICallSocket? in
            link.closing = true
            return link.socket
        }
        socket?.close()
    }
}

// MARK: - Google Gemini Live

/// `gemini-3.8-live` or `gemini-4-live` over the Live API's
/// `BidiGenerateContent` WebSocket: 16 kHz in, 24 kHz out, the model calls
/// the tools itself (`toolCall` → `toolResponse`). A connection lasts about
/// 10 minutes; with a resumption handle the call reconnects and goes on.
final class GeminiLiveCall: AICallProvider, @unchecked Sendable {
    let inputRate = 16_000.0
    let outputRate = 24_000.0
    private let key: String
    private let model: String
    private let link = OSAllocatedUnfairLock(initialState: Link())

    init(key: String, model: String) {
        self.key = key
        self.model = model
    }

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        var resumption: String?
        var reconnects = 0
        while true {
            var request = URLRequest(url: URL(string: "wss://generativelanguage.googleapis.com/ws/"
                + "google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            let socket = AICallSocket(request, log: hooks.log)
            link.withLock {
                $0.socket = socket
                $0.ready = false
            }
            if link.withLock({ $0.closing }) { return socket.close() }
            socket.send(["setup": setup(context, resuming: resumption)])
            let greet = resumption == nil
            do {
                while true {
                    let event = try await socket.receive()
                    process(event, socket: socket, hooks: hooks, greet: greet, resumption: &resumption)
                }
            } catch {
                if link.withLock({ $0.closing }) { return }
                let failure = socket.failure(error)
                guard resumption != nil, reconnects < 5 else { throw failure }
                reconnects += 1
                hooks.log("Reconnecting (\(failure.message))")
            }
        }
    }

    private func process(_ event: [String: Any], socket: AICallSocket, hooks: AICallHooks, greet: Bool,
                        resumption: inout String?) {
        if event["setupComplete"] != nil {
            link.withLock { $0.ready = true }
            hooks.log(greet ? "Session started" : "Session resumed")
            if greet { socket.send(["realtimeInput": ["text": AICallPrompt.greeting]]) }
        }
        if let content = event["serverContent"] as? [String: Any] {
            if content["interrupted"] as? Bool == true { hooks.flush() }
            let parts = (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            for part in parts {
                if let data = (part["inlineData"] as? [String: Any]).flatMap({ string($0["data"]) })
                    .flatMap({ Data(base64Encoded: $0) }) { hooks.play(data) }
            }
            if let text = (content["inputTranscription"] as? [String: Any]).flatMap({ string($0["text"]) }) {
                hooks.heard(.caller, text)
            }
            if let text = (content["outputTranscription"] as? [String: Any]).flatMap({ string($0["text"]) }) {
                hooks.heard(.assistant, text)
            }
        }
        if let calls = (event["toolCall"] as? [String: Any])?["functionCalls"] as? [[String: Any]] {
            for call in calls {
                guard let name = string(call["name"]) else { continue }
                let id = string(call["id"])
                let arguments = (call["args"] as? [String: Any])
                    .flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                    .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                hooks.log("Tool \(name) \(arguments)")
                let tool = hooks.tool
                Task {
                    let output = await tool(name, arguments)
                    let result: Any = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) ?? output
                    var response: [String: Any] = ["name": name, "response": ["output": result]]
                    if let id { response["id"] = id }
                    socket.send(["toolResponse": ["functionResponses": [response]]])
                }
            }
        }
        if let update = event["sessionResumptionUpdate"] as? [String: Any], update["resumable"] as? Bool == true,
           let next = string(update["newHandle"]) {
            resumption = next
        }
        if let goAway = event["goAway"] as? [String: Any] {
            hooks.log("Server will disconnect (\(string(goAway["timeLeft"]) ?? "soon"))")
        }
    }

    private func setup(_ context: AICallContext, resuming handle: String?) -> [String: Any] {
        [
            "model": "models/\(model)",
            "generationConfig": ["responseModalities": ["AUDIO"]],
            "systemInstruction": ["parts": [["text": AICallPrompt.single(context)]]],
            "tools": [["functionDeclarations": AICallTools.definitions.map { tool -> [String: Any] in
                var declaration: [String: Any] = ["name": tool.name, "description": tool.description,
                                                  "behavior": "BLOCKING"]
                // A function without arguments has no schema.
                let parameters = AICallTools.gemini(tool.parameters)
                if parameters["properties"] != nil { declaration["parameters"] = parameters }
                return declaration
            }]],
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            "contextWindowCompression": ["slidingWindow": [String: Any]()],
            "sessionResumption": handle.map { ["handle": $0] } ?? [String: Any](),
        ]
    }

    func send(audio: Data) {
        guard let socket = link.withLock({ $0.ready && !$0.closing ? $0.socket : nil }) else { return }
        socket.send(text: #"{"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":""#
            + base64Audio(audio) + #""}}}"#)
    }

    func close() {
        let socket = link.withLock { link -> AICallSocket? in
            link.closing = true
            return link.socket
        }
        socket?.close()
    }
}
