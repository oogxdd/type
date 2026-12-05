import Foundation
import os

/// Who does GPT-Live's thinking: the model behind the voice that reads the
/// notes and works out answers.
enum GPTLiveBackend: String, CaseIterable, Identifiable, Sendable {
    /// OpenAI runs the backend model (`GPTLiveCall.backend`), billed to the
    /// API key ("responses" delegation).
    case api
    /// The app runs it on the ChatGPT plan through Sign in with ChatGPT
    /// ("client" delegation, `ChatGPTBrain`). The voice stays on the API key.
    case chatGPT

    var id: String { rawValue }

    var title: String {
        switch self {
        case .api: "OpenAI API key"
        case .chatGPT: "ChatGPT subscription"
        }
    }

    private static let key = "aiCallBackend"
    private static let modelKey = "aiCallChatGPTModel"

    static var current: GPTLiveBackend {
        get { UserDefaults.standard.string(forKey: key).flatMap(GPTLiveBackend.init) ?? .api }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    /// The ChatGPT account's model that thinks (a slug from its catalog).
    static var chatGPTModel: String? {
        get { UserDefaults.standard.string(forKey: modelKey) }
        set { UserDefaults.standard.set(newValue, forKey: modelKey) }
    }
}

/// GPT-Live's brain on the ChatGPT plan. For each delegation GPT-Live
/// raises, the app sends the call's transcript to the Responses API with the
/// note tools (grouped in a namespace, as plan usage requires), runs the
/// tools here on the phone, and returns the answer for GPT-Live to say
/// (`session.commentary.append`). Plan usage takes `store: false` and
/// `stream: true`, so every request carries the whole exchange.
final class ChatGPTBrain: @unchecked Sendable {
    let model: String
    private let instructions: String
    private let tool: @Sendable (String, String) async -> String
    private let log: @Sendable (String) -> Void
    /// Optional fields the model refused once; not sent again this call.
    private let dropped = OSAllocatedUnfairLock(initialState: Set<String>())
    private static let url = URL(string: "\(ChatGPTAccount.resource)/responses")!
    private static let rounds = 6

    struct Failure: LocalizedError {
        let code: String
        let message: String
        let param: String?
        var errorDescription: String? { "\(code): \(message)" }

        /// What GPT-Live should tell the caller.
        var spoken: String {
            switch code {
            case "subscription_sharing_usage_limit_exceeded":
                "лимит подписки ChatGPT для Type Swift на эту неделю или эти пять часов исчерпан"
            case "subscription_sharing_user_not_eligible":
                "подписка ChatGPT недоступна для этого аккаунта"
            case "signed_out":
                "приложение не вошло в ChatGPT, нужно войти заново в настройках"
            case "HTTP 401", "subscription_sharing_invalid_user":
                "вход в ChatGPT больше не действует, нужно войти заново в настройках"
            default:
                "сервис не ответил (\(code))"
            }
        }
    }

    init(model: String, instructions: String, tool: @escaping @Sendable (String, String) async -> String,
         log: @escaping @Sendable (String) -> Void) {
        self.model = model
        self.instructions = instructions
        self.tool = tool
        self.log = log
    }

    /// The answer to `task`, after as many tool rounds as it takes.
    func answer(_ task: String) async throws -> String {
        var input: [[String: Any]] = [["role": "user", "content": task]]
        for _ in 0..<Self.rounds {
            let output = try await respond(input)
            let calls = output.filter { $0["type"] as? String == "function_call" }
            if calls.isEmpty { return text(of: output) }
            // Without stored responses, items go back without their IDs, and
            // reasoning only when it came encrypted.
            for var item in output {
                let type = item["type"] as? String
                if type == "reasoning", item["encrypted_content"] == nil { continue }
                item.removeValue(forKey: "id")
                input.append(item)
            }
            let tool = self.tool
            let log = self.log
            let results = await withTaskGroup(of: (Int, String).self) { group in
                for (index, call) in calls.enumerated() {
                    let name = call["name"] as? String ?? ""
                    let arguments = call["arguments"] as? String ?? "{}"
                    log("Brain tool \(name) \(arguments)")
                    group.addTask { (index, await tool(name, arguments)) }
                }
                var results = [String](repeating: "", count: calls.count)
                for await (index, output) in group { results[index] = output }
                return results
            }
            for (call, output) in zip(calls, results) {
                input.append(["type": "function_call_output", "call_id": call["call_id"] as? String ?? "",
                              "output": output])
            }
        }
        throw Failure(code: "too_many_steps", message: "No answer after \(Self.rounds) rounds of tools.", param: nil)
    }

    /// One streamed response: its output items.
    private func respond(_ input: [[String: Any]], renewed: Bool = false) async throws -> [[String: Any]] {
        var body: [String: Any] = [
            "model": model,
            "instructions": instructions,
            "input": input,
            "tools": [[
                "type": "namespace",
                "name": "notes",
                "description": "Заметки владельца на его телефоне.",
                "tools": AICallTools.definitions.map {
                    ["type": "function", "name": $0.name, "description": $0.description, "parameters": $0.parameters]
                },
            ] as [String: Any]],
            "tool_choice": "auto",
            "parallel_tool_calls": true,
            "store": false,
            "stream": true,
            // A voice is waiting: think briefly.
            "reasoning": ["effort": "low"],
            "include": ["reasoning.encrypted_content"],
        ]
        for field in dropped.withLock({ $0 }) { body.removeValue(forKey: field) }
        let token: String
        do { token = try await ChatGPTAccount.accessToken(renew: renewed) } catch {
            throw Failure(code: "signed_out", message: error.localizedDescription, param: nil)
        }
        var request = URLRequest(url: Self.url, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let requestID = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-request-id") ?? "?"
        guard status == 200 else {
            var text = ""
            for try await line in bytes.lines { text += line }
            let failure = Self.failure(status: status, body: text)
            log("Brain HTTP \(status) (\(requestID)): \(failure.code) \(failure.message) \(failure.param ?? "")")
            if status == 401, !renewed { return try await respond(input, renewed: true) }
            // A field this model or route does not take: try once without it.
            if status == 400, let field = Self.optional(failure.param), body[field] != nil {
                dropped.withLock { _ = $0.insert(field) }
                log("Brain: retrying without \(field)")
                return try await respond(input, renewed: renewed)
            }
            throw failure
        }
        var items: [[String: Any]] = []
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let event = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
                continue
            }
            switch event["type"] as? String {
            case "response.output_item.done":
                if let item = event["item"] as? [String: Any] { items.append(item) }
            case "response.completed":
                let output = (event["response"] as? [String: Any])?["output"] as? [[String: Any]] ?? []
                return output.isEmpty ? items : output
            case "response.failed":
                let error = (event["response"] as? [String: Any])?["error"] as? [String: Any]
                throw Failure(code: error?["code"] as? String ?? "failed",
                              message: error?["message"] as? String ?? "", param: nil)
            case "response.incomplete":
                let details = (event["response"] as? [String: Any])?["incomplete_details"] as? [String: Any]
                throw Failure(code: "incomplete", message: details?["reason"] as? String ?? "", param: nil)
            case "error":
                let error = event["error"] as? [String: Any] ?? event
                throw Failure(code: error["code"] as? String ?? "error", message: error["message"] as? String ?? "",
                              param: error["param"] as? String)
            default: break
            }
        }
        throw Failure(code: "interrupted", message: "The stream ended before the response completed.", param: nil)
    }

    private static func failure(status: Int, body: String) -> Failure {
        let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        if let error = json?["error"] as? [String: Any] {
            return Failure(code: error["code"] as? String ?? "HTTP \(status)", message: error["message"] as? String ?? "",
                           param: error["param"] as? String)
        }
        let detail = json?["detail"] as? String ?? String(body.prefix(300))
        return Failure(code: "HTTP \(status)", message: detail, param: nil)
    }

    /// The optional request field an error's `param` points at.
    private static func optional(_ param: String?) -> String? {
        guard let param else { return nil }
        return ["reasoning", "include", "parallel_tool_calls"].first { param == $0 || param.hasPrefix($0 + ".") }
    }

    private func text(of output: [[String: Any]]) -> String {
        output.filter { $0["type"] as? String == "message" }
            .flatMap { $0["content"] as? [[String: Any]] ?? [] }
            .compactMap { $0["type"] as? String == "output_text" ? $0["text"] as? String : nil }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
