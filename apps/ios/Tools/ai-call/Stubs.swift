import Foundation

// What the call's files need from the parts of the app that do not build on a Mac.

/// GPT-Live's brain on the ChatGPT plan needs the phone's sign-in.
enum ChatGPTAccount {
    static let resource = "https://api.openai.com/v1"
    static func accessToken(renew: Bool = false) async throws -> String {
        throw AICallFailure(message: "ChatGPT sign-in works only on the phone.")
    }
}

@MainActor enum AICall {
    static var provider: (any AICallProvider)?
    static var ended = false

    static func endSoon() async {
        note("The model ends the call")
        try? await Task.sleep(for: .seconds(4))
        ended = true
        provider?.close()
    }

    static func changeVoice(name: String, speed: Double?, style: String?) -> [String: String] {
        guard let provider else { return ["error": "Звонка нет"] }
        return AICallModel.current.change(provider, name: name, speed: speed, style: style) { note($0) }
    }
}
