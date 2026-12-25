import Foundation
import os

// MARK: - xAI Grok Voice

/// `grok-voice-latest` over `wss://api.x.ai/v1/realtime`, the OpenAI
/// Realtime protocol: the model calls the tools itself
/// (`response.function_call_arguments.done` → `function_call_output`, then
/// `response.create` once all are back).
final class GrokCall: AICallProvider, @unchecked Sendable {
    static let voices = [AICallVoice(id: "eve", name: "Eve")]
    static let controls = AICallVoiceControls()
    let inputRate = 24_000.0
    let outputRate = 24_000.0
    private let key: String
    private let model: String
    private let voice: AICallVoiceChoice
    private let link = OSAllocatedUnfairLock(initialState: AICallLink())

    init(key: String, model: String, voice: AICallVoiceChoice) {
        self.key = key
        self.voice = voice
        self.model = model
    }

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        var request = URLRequest(url: AICallServer.url("wss://api.x.ai/v1/realtime?model=\(model)"))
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
            switch jsonString(event["type"]) {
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
                if let audio = jsonString(event["delta"]).flatMap({ Data(base64Encoded: $0) }) { hooks.play(audio) }
            case "input_audio_buffer.speech_started":
                hooks.flush()
            case "conversation.item.input_audio_transcription.completed":
                if let text = jsonString(event["transcript"]) { hooks.heard(.caller, text + " ") }
            case "response.output_audio_transcript.delta":
                if let text = jsonString(event["delta"]) { hooks.heard(.assistant, text) }
            case "response.function_call_arguments.done":
                guard let callID = jsonString(event["call_id"]), let name = jsonString(event["name"]) else { break }
                let arguments = jsonString(event["arguments"]) ?? "{}"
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
                hooks.log("Error \(jsonString(error?["code"]) ?? ""): \(jsonString(error?["message"]) ?? "\(event)")")
            default: break
            }
        }
    }

    private func session(_ context: AICallContext) -> [String: Any] {
        [
            "instructions": AICallPrompt.single(context),
            "voice": voice.voice,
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
