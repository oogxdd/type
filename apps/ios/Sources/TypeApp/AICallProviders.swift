import Foundation
import os

// The models an `AICall` can talk to, each over its own protocol, one file
// per vendor. docs/IOS_AI_CALL.md has the protocol notes and links.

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

/// One vendor's protocol. Each lives in its own file (`GPTLiveCall`,
/// `GrokCall`, …) and says itself which voices it has and how they change.
protocol AICallProvider: AnyObject, Sendable {
    /// Voices known without asking the vendor; the first is the default.
    static var voices: [AICallVoice] { get }
    static var controls: AICallVoiceControls { get }
    /// The vendor's current list (the account's own and cloned voices too).
    static func loadVoices(key: String) async throws -> [AICallVoice]
    /// Makes a voice from a recording (`controls.cloning`); it stays in the
    /// vendor's account and `loadVoices` lists it from then on.
    static func cloneVoice(key: String, name: String, recording: URL) async throws -> AICallVoice
    /// Deletes a voice made by `cloneVoice` from the vendor's account.
    static func deleteVoice(key: String, id: String) async throws

    init(key: String, model: String, voice: AICallVoiceChoice)

    var inputRate: Double { get }
    var outputRate: Double { get }
    /// Connects and talks until the session ends; throws when it fails.
    func run(context: AICallContext, hooks: AICallHooks) async throws
    /// Microphone audio (16-bit mono PCM at `inputRate`), from the tap's
    /// thread. Dropped until the session is ready.
    func send(audio: Data)
    /// Another voice, speed or style in the middle of a call. Returns
    /// whether this call will use it; the choice is saved either way.
    func change(_ voice: AICallVoiceChoice) -> Bool
    /// Hang up: `run` returns soon after.
    func close()
}

extension AICallProvider {
    static func loadVoices(key: String) async throws -> [AICallVoice] { voices }
    static func cloneVoice(key: String, name: String, recording: URL) async throws -> AICallVoice {
        throw AICallFailure(message: "This vendor does not copy voices.")
    }
    static func deleteVoice(key: String, id: String) async throws {
        throw AICallFailure(message: "This vendor does not copy voices.")
    }
    func change(_ voice: AICallVoiceChoice) -> Bool { false }
}

// MARK: - Voices

struct AICallVoice: Identifiable, Hashable, Codable, Sendable {
    /// What the vendor's API takes.
    let id: String
    let name: String
    /// How it sounds, in a few words ("женский, спокойный").
    var detail = ""
    /// Made by the owner from a recording; can be deleted.
    var cloned: Bool?

    /// By ID or name, else by the beginning of the name.
    static func match(_ name: String, in voices: [AICallVoice]) -> AICallVoice? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return nil }
        return voices.first { $0.id.lowercased() == wanted || $0.name.lowercased() == wanted }
            ?? voices.first { $0.name.lowercased().hasPrefix(wanted) }
    }
}

/// What of the voice a provider lets the owner set.
struct AICallVoiceControls: Sendable {
    /// nil: the vendor has no speed setting.
    var speed: ClosedRange<Double>?
    /// Takes a free description of the manner ("тише и медленнее").
    var style = false
    /// `change(_:)` works during a call.
    var midCall = false
    /// nil: no voices from a recording.
    var cloning: AICallCloning?
}

/// What a vendor needs to copy a voice from a recording.
struct AICallCloning: Sendable {
    /// What to give it, for the owner ("10–30 s of clean speech").
    var advice: String
    /// File extensions it takes.
    var formats: [String] = ["wav", "mp3", "m4a"]
    var maxBytes = 10 << 20
}

/// The owner's voice for one model, remembered on this phone.
struct AICallVoiceChoice: Hashable, Codable, Sendable {
    var voice: String
    var speed = 1.0
    var style = ""
}

// MARK: - Models

enum AICallModel: String, CaseIterable, Identifiable, Sendable {
    case gptLive = "gpt-live-1.1"
    case grok = "grok-voice-latest"
    case gemini38 = "gemini-3.8-live"
    case gemini4 = "gemini-4-live"
    case elevenLabs = "elevenlabs"
    case mistral = "mistral"
    case assemblyAI = "assemblyai"
    case inworld = "inworld"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gptLive: "GPT-Live 1.1"
        case .grok: "Grok Voice"
        case .gemini38: "Gemini 3.8 Live"
        case .gemini4: "Gemini 4 Live"
        case .elevenLabs: "ElevenLabs"
        case .mistral: "Mistral Voxtral"
        case .assemblyAI: "AssemblyAI"
        case .inworld: "Inworld"
        }
    }

    var vendor: AICallVendor {
        switch self {
        case .gptLive: .openai
        case .grok: .xai
        case .gemini38, .gemini4: .google
        case .elevenLabs: .elevenlabs
        case .mistral: .mistral
        case .assemblyAI: .assemblyai
        case .inworld: .inworld
        }
    }

    var type: any AICallProvider.Type {
        switch self {
        case .gptLive: GPTLiveCall.self
        case .grok: GrokCall.self
        case .gemini38, .gemini4: GeminiLiveCall.self
        case .elevenLabs: ElevenLabsCall.self
        case .mistral: MistralCall.self
        case .assemblyAI: AssemblyAICall.self
        case .inworld: InworldCall.self
        }
    }

    private static let key = "aiCallModel"

    static var current: AICallModel {
        get { AICallServer.defaults.string(forKey: key).flatMap(AICallModel.init) ?? .gptLive }
        set { AICallServer.defaults.set(newValue.rawValue, forKey: key) }
    }

    /// The voice chosen for this model; the vendor's first by default.
    var voice: AICallVoiceChoice {
        get {
            AICallServer.defaults.data(forKey: "aiCallVoice.\(rawValue)")
                .flatMap { try? JSONDecoder().decode(AICallVoiceChoice.self, from: $0) }
                ?? AICallVoiceChoice(voice: type.voices.first?.id ?? "")
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            AICallServer.defaults.set(data, forKey: "aiCallVoice.\(rawValue)")
        }
    }

    /// Voices the owner added by ID: some vendors list or copy voices only
    /// on their website.
    var addedVoices: [AICallVoice] {
        get {
            AICallServer.defaults.data(forKey: "aiCallAddedVoices.\(rawValue)")
                .flatMap { try? JSONDecoder().decode([AICallVoice].self, from: $0) } ?? []
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            AICallServer.defaults.set(data, forKey: "aiCallAddedVoices.\(rawValue)")
        }
    }

    /// The added ones, then the vendor's.
    var voices: [AICallVoice] {
        let added = addedVoices
        return added + listedVoices.filter { voice in !added.contains { $0.id == voice.id } }
    }

    /// The vendor's list as last loaded in Settings, else the built-in one.
    var listedVoices: [AICallVoice] {
        get {
            AICallServer.defaults.data(forKey: "aiCallVoices.\(rawValue)")
                .flatMap { try? JSONDecoder().decode([AICallVoice].self, from: $0) }
                .flatMap { $0.isEmpty ? nil : $0 } ?? type.voices
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            AICallServer.defaults.set(data, forKey: "aiCallVoices.\(rawValue)")
        }
    }

    func provider(key: String) -> any AICallProvider { type.init(key: key, model: rawValue, voice: voice) }

    /// The `change_voice` tool: saves the choice for this model, and uses it
    /// at once where the vendor allows it. What to tell the model.
    func change(_ provider: any AICallProvider, name: String, speed: Double?, style: String?,
                log: (String) -> Void) -> [String: String] {
        let controls = type.controls
        var choice = voice
        if !name.isEmpty {
            guard let found = AICallVoice.match(name, in: voices) else {
                return ["error": "Нет голоса «\(name)». Есть: " + voices.prefix(40).map(\.name).joined(separator: ", ")]
            }
            choice.voice = found.id
        }
        var ignored: [String] = []
        if let speed {
            if let range = controls.speed { choice.speed = min(max(speed, range.lowerBound), range.upperBound) }
            else { ignored.append("скорость") }
        }
        if let style {
            if controls.style { choice.style = style } else { ignored.append("манера речи") }
        }
        let missing = ignored.isEmpty ? "" : " У этой модели не настраивается: \(ignored.joined(separator: ", "))."
        guard choice != voice else { return ["note": "Ничего не изменилось." + missing] }
        let sameVoice = choice.voice == voice.voice
        voice = choice
        let now = controls.midCall && provider.change(choice)
        log("Voice \(choice.voice), speed \(choice.speed)\(now ? "" : ", from the next call")")
        return ["note": (now ? (sameVoice ? "Манера сменилась, говори так дальше." : "Голос сменился, скажи пару слов новым.") : "Сохранено, зазвучит со следующего звонка.")
            + missing]
    }
}

enum AICallVendor: String, CaseIterable, Identifiable, Sendable {
    case openai, xai, google, elevenlabs, mistral, assemblyai, inworld

    var id: String { rawValue }

    var name: String {
        switch self {
        case .openai: "OpenAI"
        case .xai: "xAI"
        case .google: "Google AI Studio"
        case .elevenlabs: "ElevenLabs"
        case .mistral: "Mistral"
        case .assemblyai: "AssemblyAI"
        case .inworld: "Inworld"
        }
    }

    /// What happens to the conversation and the notes read in it, for
    /// Settings. Sources and dates: docs/ai-call.
    var privacy: String {
        switch self {
        case .openai:
            "OpenAI does not train on calls; it keeps logs for abuse checks up to 30 days."
        case .xai:
            "xAI does not train on calls; it keeps them 30 days for abuse checks."
        case .google:
            "Use a key from a project with billing: on the free tier Google uses the conversation and people may read "
                + "it. With billing it keeps logs for 55 days."
        case .elevenlabs:
            "The app turns recording off and deletes the conversation after the call; the model that thinks still sees "
                + "the text. Turn off training in your ElevenLabs account."
        case .mistral:
            "Not for private talk: Mistral may train on what these voice models get, and you cannot opt out."
        case .assemblyai:
            "Turn off model training in your AssemblyAI account (paid accounts only); then speech is not kept."
        case .inworld:
            "Not for private talk: Inworld may keep the conversation for an unstated time, and its terms and privacy "
                + "notice disagree on training."
        }
    }
}

/// What differs in the Mac test tool: where the choices are kept, and
/// where the vendors' servers are. The Mac test tool can point every
/// request at a mock server on this computer.
enum AICallServer {
    /// The chosen model and voices. The Mac test tool keeps them in memory,
    /// so that runs side by side do not change each other's.
    #if AICALL_MAC
    nonisolated(unsafe) static let defaults: UserDefaults = MemoryDefaults()

    private final class MemoryDefaults: UserDefaults {
        private let values = OSAllocatedUnfairLock(uncheckedState: [String: Any]())
        override func object(forKey key: String) -> Any? { values.withLockUnchecked { $0[key] } }
        override func string(forKey key: String) -> String? { object(forKey: key) as? String }
        override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
        override func set(_ value: Any?, forKey key: String) { values.withLockUnchecked { $0[key] = value } }
    }
    #else
    static var defaults: UserDefaults { .standard }
    #endif

    static func url(_ address: String) -> URL {
        let url = URL(string: address)!
        #if AICALL_MAC
        if let mock = ProcessInfo.processInfo.environment["AI_CALL_MOCK_PORT"],
           var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = parts.scheme == "wss" ? "ws" : "http"
            parts.host = "127.0.0.1"
            parts.port = Int(mock)
            return parts.url!
        }
        #endif
        return url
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
    private let pongs = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
    private var pinging: Task<Void, Never>?
    private static let pingEvery = Duration.seconds(10)
    private static let pongLimit = Duration.seconds(25)

    init(_ request: URLRequest, log: @escaping @Sendable (String) -> Void) {
        task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = 32 << 20
        self.log = log
        task.resume()
        // A phone that loses its network hears nothing about it: without an
        // answer to pings the connection is given up, and `receive` throws.
        pinging = Task { [task, pongs, log] in
            while !Task.isCancelled, task.state == .running {
                try? await Task.sleep(for: Self.pingEvery)
                guard !Task.isCancelled, task.state == .running else { return }
                if pongs.withLock({ ContinuousClock.now - $0 }) > Self.pongLimit {
                    log("The connection does not answer")
                    return task.cancel(with: .goingAway, reason: nil)
                }
                task.sendPing { error in
                    if error == nil { pongs.withLock { $0 = .now } }
                }
            }
        }
    }

    deinit { pinging?.cancel() }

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

    func close() {
        pinging?.cancel()
        task.cancel(with: .normalClosure, reason: nil)
    }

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
struct AICallLink {
    var socket: AICallSocket?
    var ready = false
    var closing = false
}

func base64Audio(_ pcm: Data) -> String { pcm.base64EncodedString() }

func jsonString(_ value: Any?) -> String? { value as? String }
