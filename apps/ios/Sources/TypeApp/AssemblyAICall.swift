import Foundation
import os

// MARK: - AssemblyAI

/// Not written yet.
final class AssemblyAICall: AICallProvider, @unchecked Sendable {
    static let voices = [AICallVoice(id: "", name: "Default")]
    static let controls = AICallVoiceControls()
    let inputRate = 24_000.0
    let outputRate = 24_000.0

    init(key: String, model: String, voice: AICallVoiceChoice) {}

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        throw AICallFailure(message: "AssemblyAI is not connected yet.")
    }

    func send(audio: Data) {}

    func close() {}
}
