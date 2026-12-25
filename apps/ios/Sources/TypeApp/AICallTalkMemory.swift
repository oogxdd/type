import Foundation

/// The memory of free conversations: one Markdown note, `_system/agent/talks.md`,
/// that a person can read, correct and cut. The model adds to it through
/// `remember`; the changes are written when the call is filed, into the note
/// as it is then, line by line, so what changed meanwhile stays.
struct AICallMemory {
    static let path = "_system/agent/talks.md"
    private(set) var lines: [String]

    enum Section: String { case topics = "## Темы", openings = "## Заходы", talks = "## Последние разговоры" }

    /// How many conversations «Последние разговоры» keeps.
    private static let kept = 12

    static let new = """
        # Разговоры вслух

        Память ИИ для свободных разговоров из Type. Пишет её модель во время звонка, чтобы в следующий раз быть в \
        курсе. Можно править и удалять что угодно.

        ## Темы

        ## Заходы

        ## Последние разговоры

        """

    init(_ body: String) { lines = body.isEmpty ? [] : body.components(separatedBy: "\n") }

    var body: String { lines.joined(separator: "\n") }

    static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "ё", with: "е")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .:—«»\"*"))
    }

    /// One line, with nothing in it that Markdown or the privacy marks read
    /// as syntax.
    static func plain(_ text: String) -> String {
        String(text.map { $0.isNewline ? " " : $0 }.filter { !"#[]{}*`<>".contains($0) })
            .replacingOccurrences(of: ":::", with: "").trimmingCharacters(in: .whitespaces)
    }

    private static func sentence(_ text: String) -> String { text.last.map { ".!?…".contains($0) } == true ? text : text + "." }

    static func day(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.day, .month, .year], from: date)
        return String(format: "%02d.%02d.%d", parts.day!, parts.month!, parts.year!)
    }

    // MARK: Reading

    private func range(of section: Section) -> Range<Int>? {
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == section.rawValue }) else { return nil }
        let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") || $0.hasPrefix("# ") } ?? lines.count
        return (start + 1)..<end
    }

    /// `- **Name** (date): text`.
    private static func name(_ line: String) -> String? {
        guard line.hasPrefix("- **"), let end = line.range(of: "**", range: line.index(line.startIndex, offsetBy: 4)..<line.endIndex)
        else { return nil }
        return key(String(line[line.index(line.startIndex, offsetBy: 4)..<end.lowerBound]))
    }

    private func item(_ name: String, in section: Section) -> Int? {
        range(of: section)?.first { Self.name(lines[$0]) == Self.key(name) }
    }

    func line(_ name: String, in section: Section) -> String? { item(name, in: section).map { lines[$0] } }

    /// Every topic's line, by `key`.
    var topics: [String: String] {
        Dictionary((range(of: .topics) ?? 0..<0).compactMap { index in Self.name(lines[index]).map { ($0, lines[index]) } },
                   uniquingKeysWith: { first, _ in first })
    }

    var openingsDone: Set<String> {
        Set((range(of: .openings) ?? 0..<0).filter { lines[$0].hasSuffix(": " + Self.done) }.compactMap { Self.name(lines[$0]) })
    }

    /// The path of the last conversation's transcript.
    var lastTranscript: String? {
        guard let first = range(of: .talks)?.first(where: { lines[$0].hasPrefix("- ") }) else { return nil }
        return lines[first].split(separator: "`").first { $0.hasPrefix("_system/") && $0.hasSuffix(".md") }.map(String.init)
    }

    /// Without the introduction, which is for a person, and without paths.
    var forModel: String {
        var text = ""
        for (section, title) in [(Section.topics, "Темы"), (.openings, "Заходы, которых касались"), (.talks, "Последние разговоры")] {
            let items = (range(of: section) ?? 0..<0).map { lines[$0] }.filter { !$0.allSatisfy(\.isWhitespace) }
                .map { $0.replacingOccurrences(of: #" Запись: `[^`]*`\.?"#, with: "", options: .regularExpression) }
            if !items.isEmpty { text += "\(title):\n" + items.joined(separator: "\n") + "\n" }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Changing

    static let done = "поговорили", begun = "коснулись"

    private mutating func insert(_ line: String, in section: Section) {
        if range(of: section) == nil {
            while lines.last?.isEmpty == true { lines.removeLast() }
            lines += (lines.isEmpty ? [] : [""]) + [section.rawValue, "", ""]
        }
        let range = range(of: section)!
        if let first = range.first(where: { !lines[$0].isEmpty }) { return lines.insert(line, at: first) }
        // An empty section: a blank line on both sides.
        lines.replaceSubrange(range, with: ["", line, ""])
    }

    /// `base`: the line as the model saw it when the call began. If someone
    /// changed it since, theirs stays and the new text goes under it.
    private mutating func put(_ name: String, _ day: String, _ text: String, in section: Section, base: String?) {
        let line = "- **\(name)** (\(day)): \(text)"
        guard let index = item(name, in: section) else { return insert(line, in: section) }
        if lines[index] == line { return }
        if lines[index] == base { lines[index] = line; return }
        let addition = "  - \(day): \(text)"
        if lines.indices.contains(index + 1), lines[index + 1] == addition { return }
        lines.insert(addition, at: index + 1)
    }

    private mutating func remove(_ name: String, in section: Section) {
        guard let index = item(name, in: section) else { return }
        // With what was written under it.
        var end = index + 1
        while end < lines.count, lines[end].first?.isWhitespace == true { end += 1 }
        lines.removeSubrange(index..<end)
    }

    /// One call's changes. Applying them again changes nothing, so a filing
    /// cut off half way can be repeated.
    mutating func apply(_ call: AICallRecord.Saved, transcript: String?) {
        if lines.isEmpty { lines = Self.new.components(separatedBy: "\n") }
        let day = Self.day(call.started)
        for (index, change) in call.memory.enumerated() {
            if let name = change.forget {
                remove(name, in: .topics)
                continue
            }
            // Said again later in the call: the later text is the whole of it.
            let later = call.memory[(index + 1)...].contains { $0.topic.map(Self.key) == change.topic.map(Self.key) }
            if let topic = change.topic, let text = change.text, !later {
                let back = change.open.map { " Можно вернуться: \(Self.sentence($0))" } ?? ""
                put(topic, day, Self.sentence(text) + back, in: .topics, base: call.seen[Self.key(topic)])
            }
            if let opening = change.opening {
                let before = line(opening, in: .openings)
                let finished = change.openingDone == true || before?.hasSuffix(": " + Self.done) == true
                // The state is one word: here the later one is right.
                put(opening, day, finished ? Self.done : Self.begun, in: .openings, base: before)
            }
        }
        // Picked by him and talked about, though the model did not note it.
        if let opening = call.opening, call.lines.filter(\.mine).count > 1, line(opening, in: .openings) == nil {
            insert("- **\(opening)** (\(day)): \(Self.begun)", in: .openings)
        }
        let time = "- \(day), " + call.started.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
            .locale(Locale(identifier: "ru_RU")))
        var line = time + "."
        if let stopped = call.memory.last(where: { $0.stopped != nil })?.stopped { line += " Остановились: \(Self.sentence(stopped))" }
        if call.leftOut { line += " Часть он попросил не записывать." }
        if let transcript { line += " Запись: `\(transcript)`." }
        // Two calls may begin in one minute: the transcript tells them apart.
        let old = range(of: .talks)?.first {
            lines[$0].hasPrefix(time + ".") && transcript.map(lines[$0].contains) ?? !lines[$0].contains("Запись:")
        }
        if let old { lines[old] = line }
        else { insert(line, in: .talks) }
        let talks = range(of: .talks)!.filter { lines[$0].hasPrefix("- ") }
        for index in talks.dropFirst(Self.kept).reversed() { lines.remove(at: index) }
    }
}
