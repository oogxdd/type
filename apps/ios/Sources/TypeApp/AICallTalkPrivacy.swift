import Foundation

/// What of a note the call's model may see. The rules of the notes MCP
/// (`apps/notes-mcp/src/projection.ts`, tags as in `packages/shared/src/tags.ts`):
/// a note tagged `skip-ai`, a block that begins with `#skip-ai`, a
/// `[span]{#skip-ai}` and a `::: #skip-ai` container are hidden, and a mark
/// that cannot be read hides the whole note. `nontake` hides the same way.
///
/// The MCP parses Markdown in full; this reads lines, which is quick enough
/// for thousands of notes on a phone. Where a line alone does not settle how
/// Markdown would read it, more is hidden, never less.
enum AICallPrivacy {
    struct Projection {
        /// Markdown without front matter, tag syntax, comments and link targets.
        var text: String
        /// Something in the note was marked, so its file name (made from its
        /// first words) may give it away.
        var marked: Bool
    }

    static let marks: Set<String> = ["skip-ai", "nontake"]

    /// nil: the note is withheld.
    static func project(_ raw: String) -> Projection? { project(Array(raw.utf8)) }

    static func project(_ raw: [UInt8]) -> Projection? {
        var bytes = raw
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        if bytes.contains(13) { bytes = newlines(bytes) }
        var marked = false
        var start = 0
        if bytes.starts(with: Array("---\n".utf8)) {
            guard let end = find("\n---", in: bytes, from: 4) else { return nil }
            let header = String(decoding: bytes[4..<end], as: UTF8.self)
            guard allowed(header: header) else { return nil }
            start = end + 4
            if start < bytes.count, bytes[start] == 10 { start += 1 }
        }
        var first = start
        while first < bytes.count, bytes[first] <= 32 { first += 1 }
        if bytes[first...].starts(with: Array("NV_ENC_V1:".utf8)) { return nil }

        // One pass: most notes have no syntax to take out.
        var syntax = false
        bytes.withUnsafeBufferPointer { text in
            let count = text.count
            func next(_ index: Int) -> UInt8 { index + 1 < count ? text[index + 1] : 0 }
            for index in start..<max(start, count) {
                switch text[index] {
                case UInt8(ascii: "s"), UInt8(ascii: "S"), UInt8(ascii: "n"), UInt8(ascii: "N"):
                    if !marked, isMark(text, at: index) { marked = true }
                case 0xE2: // The Kelvin sign is a "k" to the MCP.
                    if index + 2 < count, text[index + 1] == 0x84, text[index + 2] == 0xAA { marked = true }
                case UInt8(ascii: ":"), UInt8(ascii: "#"):
                    // `:::` or `#tag` where a line may begin; not `# Heading`.
                    let after = next(index)
                    if index == start || text[index - 1] <= 32 || text[index - 1] == UInt8(ascii: ">"),
                       after > 32, text[index] == UInt8(ascii: ":") ? after == text[index] : after != text[index] { syntax = true }
                case UInt8(ascii: "]"):
                    let after = next(index)
                    if after == UInt8(ascii: "{") || after == UInt8(ascii: "(") || after == UInt8(ascii: ":") { syntax = true }
                case UInt8(ascii: "<"): if next(index) == UInt8(ascii: "!") { syntax = true }
                case UInt8(ascii: "_"): if next(index) == UInt8(ascii: "b") { syntax = true } // type_annotations_b64
                default: break
                }
            }
        }
        // A file that is not valid UTF-8 is withheld.
        guard let body = String(bytes: bytes[start...], encoding: .utf8) else { return nil }
        guard marked || syntax else { return Projection(text: trimmed(body), marked: false) }
        if body.range(of: "data-tag-attrs", options: .caseInsensitive) != nil { return nil }
        var lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for line in lines {
            // As the MCP, also in code: a wrong opener may be a private one.
            let content = line.drop { $0 == ">" || $0.isWhitespace }
            if let fence = fence(content), !fence.rest.isEmpty, TagAttributes(fence.rest) == nil { return nil }
        }
        if marked {
            guard let kept = hide(lines) else { return nil }
            lines = kept
        }
        guard let text = clean(lines, marked: marked) else { return nil }
        return Projection(text: trimmed(text), marked: marked)
    }

    // MARK: Front matter

    private static func allowed(header: String) -> Bool {
        let lines = header.split(separator: "\n", omittingEmptySubsequences: true)
        let blank = header.allSatisfy(\.isWhitespace)
        guard blank || lines.contains(where: { $0.contains(":") && isKey($0.prefix { $0 != ":" }) }) else { return false }
        if holdsMark(header) { return false }
        let tags = lines.filter {
            let name = $0.prefix { $0 != ":" }
            return name.count < $0.count && name.trimmingCharacters(in: .whitespaces).lowercased() == "tags"
        }
        guard !tags.isEmpty else { return true }
        guard tags.count == 1 else { return false }
        let value = tags[0].drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)
        guard value.hasPrefix("["), value.hasSuffix("]") else { return false }
        let names: [String]
        if let list = try? JSONSerialization.jsonObject(with: Data(value.utf8)) {
            guard let list = list as? [String] else { return false }
            names = list
        } else {
            names = value.dropFirst().dropLast().split(separator: ",").map {
                var name = $0.trimmingCharacters(in: .whitespaces)
                if name.hasPrefix("'") { name.removeFirst() }
                if name.hasSuffix("'") { name.removeLast() }
                return name
            }.filter { !$0.isEmpty }
        }
        return names.allSatisfy { TagAttributes("#" + $0)?.tags.count == 1 && !marks.contains(key($0)) }
    }

    private static func isKey(_ name: Substring) -> Bool {
        let name = name.trimmingCharacters(in: .whitespaces)
        return !name.isEmpty && name.utf8.allSatisfy { isWord($0) || $0 == UInt8(ascii: "-") }
    }

    // MARK: Marked blocks

    /// The lines without the hidden blocks; nil when the note is withheld.
    private static func hide(_ lines: [String]) -> [String]? {
        let blocks = lines.map(Block.init)
        // Where code begins and ends is certain only with plain, closed code
        // fences and no HTML. Otherwise tags in code count as tags, and
        // nothing closes a private container.
        var literal = [Bool](repeating: false, count: lines.count)
        var certain = !blocks.contains { $0.content.first == "<" }
        var index = 0
        while certain, index < lines.count {
            defer { index += 1 }
            guard let code = codeFence(blocks[index].content) else { continue }
            guard blocks[index].plain, !(code.mark == "`" && code.rest.contains("`")) else { certain = false; break }
            let end = lines.indices[(index + 1)...].first {
                guard let other = codeFence(blocks[$0].content) else { return false }
                return other.mark == code.mark && other.length >= code.length
                    && other.rest.allSatisfy { $0 == "`" || $0 == "~" || $0 == " " }
            }
            guard let end, blocks[end].plain, codeFence(blocks[end].content)?.rest.allSatisfy({ $0 == " " }) == true
            else { certain = false; break }
            for line in index...end { literal[line] = true }
            index = end
        }
        if !certain { literal = [Bool](repeating: false, count: lines.count) }

        var kept: [String] = []
        index = 0
        while index < lines.count {
            let block = blocks[index]
            if literal[index] {
                kept.append(lines[index])
                index += 1
                continue
            }
            if let opener = fence(Substring(block.content)), !opener.rest.isEmpty {
                guard let attributes = TagAttributes(opener.rest) else { return nil }
                if attributes.isPrivate {
                    guard certain, block.plain,
                          let end = closing(opener.fence, blocks, from: index + 1, literal: literal) else { return kept }
                    kept.append("")
                    index = end + 1
                    continue
                }
            } else {
                switch leadingMark(block.content) {
                case .none: break
                case .bare: return nil // A mark on its own: it is meant for the note.
                case .text:
                    kept.append("")
                    index = end(of: block, blocks, from: index + 1, literal: literal)
                    continue
                }
            }
            kept.append(lines[index])
            index += 1
        }
        return kept
    }

    /// The line that closes a container, as the MCP's tokenizer finds it.
    private static func closing(_ fence: String, _ blocks: [Block], from start: Int, literal: [Bool]) -> Int? {
        var nested: [String] = []
        for index in start..<max(start, blocks.count) where !literal[index] {
            let block = blocks[index]
            guard let other = self.fence(Substring(block.content)) else { continue }
            if !other.rest.isEmpty { nested.append(other.fence) }
            else if !block.plain { continue }
            else if let last = nested.last { if last == other.fence { nested.removeLast() } }
            else if other.fence == fence { return index }
        }
        return nil
    }

    /// Where a block that began with a private tag ends: its paragraph, or a
    /// heading's whole section.
    private static func end(of block: Block, _ blocks: [Block], from start: Int, literal: [Bool]) -> Int {
        for index in start..<max(start, blocks.count) {
            let next = blocks[index]
            if block.heading > 0 {
                if !literal[index], next.heading > 0, next.heading <= block.heading { return index }
                continue
            }
            if next.content.isEmpty { return index }
            if next.plain, next.content.hasPrefix(":::") { return index }
            if next.plain, next.content.first == "#", let second = next.content.dropFirst().first,
               second != "#", !second.isWhitespace { return index }
            if let own = block.item, let other = next.item, next.quotes == block.quotes, other <= own { return index }
        }
        return blocks.count
    }

    private enum Leading { case none, bare, text }

    /// Whether a block begins with a private tag, alone or in a run of tags.
    /// Signs before it do not matter (`**#skip-ai …**`), except a backtick,
    /// a tag being quoted, and `{`, the end of a span from the line above.
    private static func leadingMark(_ content: String) -> Leading {
        var rest = Substring(content)
        while true {
            guard let start = rest.firstIndex(where: { $0.isLetter || $0.isNumber }), start > rest.startIndex else { return .none }
            let hash = rest.index(before: start)
            guard rest[hash] == "#" else { return .none }
            if hash > rest.startIndex, "`{".contains(rest[rest.index(before: hash)]) { return .none }
            let name = rest[start...].prefix { $0.isLetter || $0.isNumber || "_./-\\".contains($0) }
            rest = rest[name.endIndex...]
            var plain = name
            while let last = plain.last, "_./-\\".contains(last) { plain.removeLast() }
            if marks.contains(key(String(plain))) {
                // Other tags after it do not make it content.
                let words = rest.split(whereSeparator: \.isWhitespace).filter { !$0.hasPrefix("#") }
                return words.contains { $0.contains { !$0.isPunctuation } } ? .text : .bare
            }
            guard rest.first?.isWhitespace == true, rest.first(where: { !$0.isWhitespace }) == "#" else { return .none }
        }
    }

    /// A line without the quote, list, task and heading marks before its text.
    private struct Block {
        var quotes = 0
        /// The indentation of its (last) list marker.
        var item: Int?
        var heading = 0
        /// No indentation and no marks.
        var plain = true
        /// What was taken off the beginning, and the text after it.
        private(set) var marks = ""
        var content = ""

        init(_ line: String) {
            var rest = Substring(line)
            var column = 0
            func drop(_ count: Int) { rest = rest.dropFirst(count); column += count; plain = false }
            while let first = rest.first {
                if first.isWhitespace { drop(1); continue }
                if first == ">" { quotes += 1; drop(1); continue }
                let digits = rest.prefix { $0.isASCII && $0.isNumber }.count
                let marker = "-*+".contains(first) ? 1
                    : (1...9).contains(digits) && ".)".contains(rest.dropFirst(digits).first ?? " ") ? digits + 1 : 0
                guard marker > 0, rest.dropFirst(marker).first?.isWhitespace ?? true else { break }
                item = column
                drop(marker)
                let task = rest.drop { $0 == " " }
                if task.hasPrefix("[ ] ") || task.hasPrefix("[x] ") || task.hasPrefix("[X] ") { rest = task.dropFirst(4) }
            }
            let level = rest.prefix { $0 == "#" }.count
            if (1...6).contains(level), rest.dropFirst(level).first?.isWhitespace == true {
                heading = level
                rest = rest.dropFirst(level).drop(while: \.isWhitespace)
            }
            marks = String(line[..<rest.startIndex])
            content = String(rest)
            while content.last?.isWhitespace == true { content.removeLast() }
        }
    }

    // MARK: Syntax

    /// Takes out tag syntax, comments, annotation copies and link targets,
    /// and private spans. nil: a private span that cannot be read.
    private static func clean(_ lines: [String], marked: Bool) -> String? {
        var output: [String] = []
        var code: (mark: Character, length: Int)?
        for line in lines {
            if line.contains("type_annotations_b64:") { continue }
            let block = Block(line)
            if let fence = codeFence(block.content) {
                if let open = code {
                    if open.mark == fence.mark, fence.length >= open.length, fence.rest.isEmpty { code = nil }
                } else { code = (fence.mark, fence.length) }
                output.append(line)
                continue
            }
            if code != nil { output.append(line); continue }
            if fence(Substring(block.content)) != nil { output.append(""); continue }
            // A link's definition: `[name]: https://…`.
            if block.content.first == "[", let end = block.content.range(of: "]:"),
               !block.content[..<end.lowerBound].contains("]"),
               block.content[end.upperBound...].split(separator: " ").dropFirst().first.map({ "\"'(".contains($0.first!) }) ?? true {
                continue
            }
            if block.heading == 0, let rest = afterTags(block.content) { output.append(block.marks + rest); continue }
            output.append(line)
        }
        return inline(output.joined(separator: "\n"), marked: marked)
    }

    /// The text after a leading run of tags (`parseLeadingTagRun`); nil when
    /// there is no run, or nothing after it.
    private static func afterTags(_ content: String) -> String? {
        var rest = Substring(content)
        while rest.first == "#" {
            let word = rest.prefix { $0 != " " && $0 != "\t" }
            guard word.endIndex < rest.endIndex, TagAttributes(word) != nil else { break }
            rest = rest[word.endIndex...].drop { $0 == " " || $0 == "\t" }
        }
        guard rest.startIndex > content.startIndex, !rest.isEmpty, rest.first != "#" || TagAttributes(rest) == nil else { return nil }
        return String(rest)
    }

    private static func inline(_ text: String, marked: Bool) -> String? {
        var bytes = Array(text.utf8)
        // After the private blocks are gone: a comment could begin before one.
        let opener = Array("<!--".utf8), closer = "-->"
        while let start = find("<!--", in: bytes, from: 0) {
            let end = find(closer, in: bytes, from: start + opener.count).map { $0 + 3 } ?? bytes.count
            bytes.removeSubrange(start..<end)
        }
        let result = spans(bytes[...], marked: marked)
        guard marked else { return String(decoding: result, as: UTF8.self) }
        // A private span that did not parse; and `nontake` where it hides
        // nothing by itself: the MCP withholds such a note.
        let kept = String(decoding: result, as: UTF8.self)
        if find("#nontake", in: Array(kept.lowercased().utf8), from: 0) != nil { return nil }
        for line in kept.split(separator: "\n") {
            var rest = line
            while let brace = rest.firstIndex(of: "{") {
                if rest[..<brace].last(where: { $0 != " " }) == "]", holdsMark(rest[brace...]) { return nil }
                rest = rest[rest.index(after: brace)...]
            }
        }
        return kept
    }

    /// Text with `[words]{#tag}` and `[words](url)` reduced to the words,
    /// images dropped, and private spans left out.
    private static func spans(_ text: ArraySlice<UInt8>, marked: Bool) -> [UInt8] {
        let open = UInt8(ascii: "["), slash = UInt8(ascii: "\\")
        guard text.contains(open) else { return Array(text) }
        var output: [UInt8] = []
        output.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            let byte = text[index]
            let escaped = byte == slash && index + 1 < text.endIndex
            let bracket = escaped ? index + 1 : index
            if text[bracket] == open {
                // In a marked note a private span counts however its brackets
                // are escaped.
                if marked, let span = [true, false].lazy.compactMap({ Span(text, at: bracket, escapes: $0) })
                    .first(where: { $0.attributes?.isPrivate == true }) {
                    index = span.end
                    continue
                }
                if !escaped, let span = Span(text, at: index, escapes: true) {
                    if span.attributes == nil, output.last == UInt8(ascii: "!") { output.removeLast() }
                    else { output += spans(span.text, marked: marked) }
                    index = span.end
                    continue
                }
            }
            output.append(byte)
            index += 1
            if escaped {
                output.append(text[index])
                index += 1
            }
        }
        return output
    }

    /// `[text]{#tag key=value}`, or a link `[text](target)` (no attributes).
    private struct Span {
        let text: ArraySlice<UInt8>
        let attributes: TagAttributes?
        let end: Int

        init?(_ source: ArraySlice<UInt8>, at start: Int, escapes: Bool) {
            var depth = 1, index = start + 1
            while index < source.endIndex, depth > 0 {
                switch source[index] {
                case UInt8(ascii: "\\") where escapes: index += 1
                case UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "]"): depth -= 1
                // Neither crosses a blank line.
                case 10 where index + 1 < source.endIndex && source[index + 1] == 10: return nil
                default: break
                }
                index += 1
            }
            guard depth == 0, index < source.endIndex else { return nil }
            text = source[(start + 1)..<(index - 1)]
            var close = index + 1
            if source[index] == UInt8(ascii: "{") {
                var quoted = false
                while close < source.endIndex {
                    if source[close] == UInt8(ascii: "\\") { close += 2; continue }
                    if source[close] == UInt8(ascii: "\"") { quoted.toggle() }
                    if source[close] == UInt8(ascii: "}"), !quoted { break }
                    close += 1
                }
                guard close < source.endIndex,
                      let found = TagAttributes(String(decoding: source[(index + 1)..<close], as: UTF8.self)) else { return nil }
                attributes = found
            } else if source[index] == UInt8(ascii: "(") {
                var parentheses = 1
                while close < source.endIndex, source[close] != 10 {
                    if source[close] == UInt8(ascii: "(") { parentheses += 1 }
                    if source[close] == UInt8(ascii: ")") { parentheses -= 1 }
                    if parentheses == 0 { break }
                    close += 1
                }
                guard close < source.endIndex, parentheses == 0 else { return nil }
                attributes = nil
            } else { return nil }
            end = close + 1
        }
    }

    /// `:::` and what follows it on the line.
    private static func fence(_ content: Substring) -> (fence: String, rest: String)? {
        let fence = content.prefix { $0 == ":" }
        guard fence.count >= 3 else { return nil }
        return (String(fence), content[fence.endIndex...].trimmingCharacters(in: .whitespaces))
    }

    private static func codeFence(_ content: String) -> (mark: Character, length: Int, rest: Substring)? {
        guard let mark = content.first, mark == "`" || mark == "~" else { return nil }
        let run = content.prefix { $0 == mark }
        return run.count >= 3 ? (mark, run.count, content[run.endIndex...]) : nil
    }

    // MARK: Letters

    /// Identity of a tag's name, as the MCP's `tagKey`.
    static func key(_ name: String) -> String {
        name.replacingOccurrences(of: "\\_", with: "_").precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func holdsMark(_ text: some StringProtocol) -> Bool {
        let text = key(String(text))
        return marks.contains { text.contains($0) }
    }

    private static func isWord(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == UInt8(ascii: "_")
    }

    private static let markBytes = marks.map { Array($0.utf8) }

    private static func isMark(_ text: UnsafeBufferPointer<UInt8>, at index: Int) -> Bool {
        markBytes.contains { mark in
            guard index + mark.count <= text.count else { return false }
            for offset in 0..<mark.count {
                let byte = text[index + offset]
                guard ((65...90).contains(byte) ? byte + 32 : byte) == mark[offset] else { return false }
            }
            return true
        }
    }

    private static func newlines(_ bytes: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        for (index, byte) in bytes.enumerated() {
            if byte == 13 { output.append(10) }
            else if byte != 10 || index == 0 || bytes[index - 1] != 13 { output.append(byte) }
        }
        return output
    }

    private static func find(_ needle: String, in bytes: [UInt8], from start: Int) -> Int? {
        guard start < bytes.count else { return nil }
        return bytes.withUnsafeBytes { text in
            Array(needle.utf8).withUnsafeBytes { needle in
                memmem(text.baseAddress! + start, text.count - start, needle.baseAddress!, needle.count)
                    .map { text.baseAddress!.distance(to: UnsafeRawPointer($0)) }
            }
        }
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// A run of `#tag` and `key=value` (`parseTagAttrs`): read whole or not at all.
struct TagAttributes {
    private(set) var tags: [String] = []
    private(set) var flags: [String: String] = [:]

    var isPrivate: Bool { tags.contains { AICallPrivacy.marks.contains(AICallPrivacy.key($0)) } }

    init?(_ source: some StringProtocol) {
        let text = Array(source.unicodeScalars)
        var index = 0
        func space(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isWhitespace || scalar.value == 0xFEFF }
        func skip() { while index < text.count, space(text[index]) { index += 1 } }
        skip()
        guard index < text.count else { return nil }
        while index < text.count {
            if text[index] == "#" {
                index += 1
                guard index < text.count, Self.letter(text[index]) else { return nil }
                var name = String.UnicodeScalarView()
                while index < text.count {
                    if text[index] == "\\", index + 1 < text.count, text[index + 1] == "_" { index += 1 }
                    else if !Self.letter(text[index]), !"_./-".unicodeScalars.contains(text[index]) { break }
                    name.append(text[index])
                    index += 1
                }
                guard String(name).precomposedStringWithCanonicalMapping.unicodeScalars.count <= 80 else { return nil }
                tags.append(String(name))
            } else {
                var name = String.UnicodeScalarView()
                while index < text.count, text[index].isASCII, text[index].properties.isAlphabetic || text[index] == "_"
                    || !name.isEmpty && (("0"..."9").contains(text[index]) || text[index] == "-") {
                    name.append(text[index])
                    index += 1
                }
                guard !name.isEmpty, index + 1 < text.count, text[index] == "=" else { return nil }
                index += 1
                var value = String.UnicodeScalarView()
                if text[index] == "\"" {
                    index += 1
                    while index < text.count, text[index] != "\"" {
                        if text[index] == "\\" { index += 1 }
                        guard index < text.count else { return nil }
                        value.append(text[index])
                        index += 1
                    }
                    guard index < text.count else { return nil }
                    index += 1
                } else {
                    while index < text.count, !space(text[index]), text[index] != "}" {
                        value.append(text[index])
                        index += 1
                    }
                    guard !value.isEmpty else { return nil }
                }
                flags[String(name)] = String(value)
            }
            // `#a#b` is not two tags.
            guard index == text.count || space(text[index]) else { return nil }
            skip()
        }
    }

    private static func letter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }
}
