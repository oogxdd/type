import Foundation
import os

/// Who said what, merged into turns as the fragments arrive.
final class AICallTranscript: @unchecked Sendable {
    struct Turn {
        let speaker: AICallSpeaker
        var text: String
    }

    private let lock = OSAllocatedUnfairLock(initialState: [Turn]())

    func add(_ speaker: AICallSpeaker, _ fragment: String) {
        guard !fragment.isEmpty else { return }
        lock.withLock { turns in
            if turns.last?.speaker == speaker { turns[turns.count - 1].text += fragment }
            else { turns.append(Turn(speaker: speaker, text: fragment)) }
        }
    }

    var turns: [Turn] {
        lock.withLock { $0 }.compactMap { turn in
            let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : Turn(speaker: turn.speaker, text: text)
        }
    }

    /// The last turns as "Я:/ИИ:" lines, at most `limit` characters.
    func text(limit: Int) -> String {
        var lines: [String] = []
        var count = 0
        for turn in turns.reversed() {
            let line = "\(turn.speaker == .caller ? "Я" : "ИИ"): \(turn.text)"
            count += line.count + 1
            if count > limit, !lines.isEmpty { break }
            lines.append(line)
        }
        return lines.reversed().joined(separator: "\n")
    }
}
