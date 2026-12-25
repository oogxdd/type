import Foundation
import os

// MARK: - ElevenLabs

/// Not written yet.
final class ElevenLabsCall: AICallProvider, @unchecked Sendable {
    static let voices = [AICallVoice(id: "", name: "Default")]
    static let controls = AICallVoiceControls()
    let inputRate = 16_000.0
    let outputRate = 24_000.0

    init(key: String, model: String, voice: AICallVoiceChoice) {}

    func run(context: AICallContext, hooks: AICallHooks) async throws {
        throw AICallFailure(message: "ElevenLabs is not connected yet.")
    }

    func send(audio: Data) {}

    func close() {}
}
