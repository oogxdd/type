import Foundation
import os

// MARK: - Google Gemini Live

/// `gemini-3.8-live` or `gemini-4-live` over the Live API's
/// `BidiGenerateContent` WebSocket: 16 kHz in, 24 kHz out, the model calls
/// the tools itself (`toolCall` → `toolResponse`). A connection lasts about
/// 10 minutes; with a resumption handle the call reconnects and goes on.
final class GeminiLiveCall: AICallProvider, @unchecked Sendable {
    static let voices = [AICallVoice(id: "Puck", name: "Puck")]
    static let controls = AICallVoiceControls()
    let inputRate = 16_000.0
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
        var resumption: String?
        var reconnects = 0
        while true {
            var request = URLRequest(url: AICallServer.url("wss://generativelanguage.googleapis.com/ws/"
                + "google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"))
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
                    process(event, context: context, socket: socket, hooks: hooks, greet: greet, resumption: &resumption)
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

    private func process(_ event: [String: Any], context: AICallContext, socket: AICallSocket, hooks: AICallHooks,
                        greet: Bool, resumption: inout String?) {
        if event["setupComplete"] != nil {
            link.withLock { $0.ready = true }
            hooks.log(greet ? "Session started" : "Session resumed")
            if greet { socket.send(["realtimeInput": ["text": AICallPrompt.greeting(context)]]) }
        }
        if let content = event["serverContent"] as? [String: Any] {
            if content["interrupted"] as? Bool == true { hooks.flush() }
            let parts = (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            for part in parts {
                if let data = (part["inlineData"] as? [String: Any]).flatMap({ jsonString($0["data"]) })
                    .flatMap({ Data(base64Encoded: $0) }) { hooks.play(data) }
            }
            if let text = (content["inputTranscription"] as? [String: Any]).flatMap({ jsonString($0["text"]) }) {
                hooks.heard(.caller, text)
            }
            if let text = (content["outputTranscription"] as? [String: Any]).flatMap({ jsonString($0["text"]) }) {
                hooks.heard(.assistant, text)
            }
        }
        if let calls = (event["toolCall"] as? [String: Any])?["functionCalls"] as? [[String: Any]] {
            for call in calls {
                guard let name = jsonString(call["name"]) else { continue }
                let id = jsonString(call["id"])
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
           let next = jsonString(update["newHandle"]) {
            resumption = next
        }
        if let goAway = event["goAway"] as? [String: Any] {
            hooks.log("Server will disconnect (\(jsonString(goAway["timeLeft"]) ?? "soon"))")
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
