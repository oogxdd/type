import Foundation
import os

/// Who said what, merged into turns as the fragments arrive, and what of it
/// he asked not to record.
final class AICallTranscript: @unchecked Sendable {
    struct Turn: Sendable {
        let speaker: AICallSpeaker
        var text: String
        /// When its first and its last words came.
        var began = Date.now
        var at = Date.now
        /// Not to be recorded. Kept in memory only, until the call ends, in
        /// case he takes it back.
        var out = false
        /// What he asked for in this turn, already acted on.
        var asked: Request?
    }

    /// What of the coming words is left out too.
    private enum Tail {
        case none
        /// The rest of what he is saying, the answer to it, and `turns` more
        /// of his turns with their answers.
        case closing(turns: Int, answered: Bool)
        case paused
    }

    private struct State {
        var turns: [Turn] = []
        var tail = Tail.none
        /// The turns of the last request, to take it back.
        var last: [Int] = []
        /// The last request came from the model, not from his words alone.
        var byModel = false
    }

    /// A pause this long begins a new turn of the same speaker, so that a
    /// long monologue can be left out in part.
    private static let pause = 3.0
    /// He went on to something else, though the model said nothing.
    private static let moved = 10.0

    private let lock = OSAllocatedUnfairLock(initialState: State())
    /// Called after every change, on the caller's thread; `true`: something
    /// must leave the disk now. nil: a provider's own history, which lives as
    /// long as the call. It keeps everything, as the model has heard it, and
    /// GPT-Live's brain has to see the very request not to record.
    private let changed: (@Sendable (Bool) -> Void)?

    init(changed: (@Sendable (Bool) -> Void)? = nil) { self.changed = changed }

    func add(_ speaker: AICallSpeaker, _ fragment: String, at now: Date = .now) {
        guard !fragment.isEmpty else { return }
        let removed = lock.withLock { state -> Bool in
            let silence = state.turns.last.map { now.timeIntervalSince($0.at) } ?? 0
            let out = Self.follow(&state.tail, speaker, silence: silence)
            if let last = state.turns.last, last.speaker == speaker, last.out == out, silence < Self.pause {
                state.turns[state.turns.count - 1].text += fragment
                state.turns[state.turns.count - 1].at = now
            } else {
                state.turns.append(Turn(speaker: speaker, text: fragment, began: now, at: now, out: out))
            }
            // The model may miss it, or its tool call: the words themselves
            // are enough.
            guard changed != nil, speaker == .caller, let turn = state.turns.last, let what = AICallPrivateRequest(turn.text)?.what,
                  what != turn.asked else { return false }
            // The words arrive one by one: «не записывай» may go on «…, что я
            // сейчас скажу», which is about something else.
            if turn.asked != nil, what == .next, !state.byModel { Self.leave(&state, .undo) }
            state.turns[state.turns.count - 1].asked = what
            state.byModel = false
            Self.leave(&state, what)
            return true
        }
        changed?(removed)
    }

    /// Whether the next words are left out, moving the tail along.
    private static func follow(_ tail: inout Tail, _ speaker: AICallSpeaker, silence: Double) -> Bool {
        switch tail {
        case .none: return false
        case .paused: return true
        case .closing(let turns, let answered):
            if speaker == .assistant {
                tail = .closing(turns: turns, answered: true)
                return true
            }
            guard answered || silence > moved else { return true }
            tail = turns > 0 ? .closing(turns: turns - 1, answered: false) : .none
            return turns > 0
        }
    }

    // MARK: Not to record

    enum Request: Equatable, Sendable {
        /// What he just told.
        case last
        /// What he is about to tell.
        case next
        /// From the turn with these words.
        case since(String)
        case minutes(Double)
        /// The whole conversation, also what is still to come.
        case all
        /// Nothing until `resume`.
        case pause
        case resume
        /// He changed his mind, or it was a misunderstanding.
        case undo

        /// The tool's arguments; anything unclear leaves out more, not less.
        init(_ what: String, words: String?, minutes: Double?) {
            switch what {
            case "next": self = .next
            case "since": self = minutes.map { .minutes($0) } ?? words.map { .since($0) } ?? .last
            case "all": self = .all
            case "pause": self = .pause
            case "resume": self = .resume
            case "undo": self = .undo
            default: self = .last
            }
        }
    }

    func leaveOut(_ request: Request) {
        lock.withLock { state in
            state.byModel = true
            Self.leave(&state, request)
        }
        changed?(true)
    }

    private static func leave(_ state: inout State, _ request: Request) {
        func mark(from start: Int) {
            guard state.turns.indices.contains(start) else { return }
            // Together with the request it follows, for `undo`.
            state.last = Array(Set(state.last.filter { $0 >= start }).union((start..<state.turns.count).filter { !state.turns[$0].out }))
            for index in start..<state.turns.count { state.turns[index].out = true }
        }
        switch request {
        case .last:
            if case .paused = state.tail {} else { state.tail = .closing(turns: 0, answered: false) }
            mark(from: told(state.turns))
        case .next:
            if case .paused = state.tail {} else { state.tail = .closing(turns: 1, answered: false) }
            mark(from: state.turns.lastIndex { $0.speaker == .caller } ?? 0)
        case .since(let words):
            if case .paused = state.tail {} else { state.tail = .closing(turns: 0, answered: false) }
            mark(from: find(words, in: state.turns) ?? told(state.turns))
        case .minutes(let minutes):
            if case .paused = state.tail {} else { state.tail = .closing(turns: 0, answered: false) }
            let since = (state.turns.last?.at ?? .now).addingTimeInterval(-minutes * 60)
            mark(from: min(state.turns.firstIndex { $0.at >= since } ?? 0, told(state.turns)))
        case .all:
            state.tail = .paused
            mark(from: 0)
        case .pause:
            state.tail = .paused
            mark(from: state.turns.lastIndex { $0.speaker == .caller } ?? 0)
        case .resume:
            state.tail = .none
        case .undo:
            for index in state.last { state.turns[index].out = false }
            state.last = []
            state.tail = .none
        }
    }

    /// Where what he just told begins: his whole last turn, over the model's
    /// "угу"; the one before too when the last is only the request.
    private static func told(_ turns: [Turn]) -> Int {
        func beginning(_ end: Int) -> Int? {
            guard var start = turns[..<end].lastIndex(where: { $0.speaker == .caller }) else { return nil }
            while start > 0 {
                let previous = turns[start - 1]
                let nod = previous.text.count < 16 && !previous.text.contains("?")
                guard previous.speaker == .caller || nod && start > 1 else { break }
                start -= 1
            }
            return turns[start...].firstIndex { $0.speaker == .caller }
        }
        guard let start = beginning(turns.count) else { return 0 }
        let said = turns[start...].filter { $0.speaker == .caller }.map(\.text).joined(separator: " ")
        guard AICallPrivateRequest.rest(of: said).filter(\.isLetter).count < 25 else { return start }
        return beginning(start) ?? start
    }

    /// The latest turn of his with most of these words. The model quotes what
    /// it heard, which the transcript may spell another way.
    private static func find(_ words: String, in turns: [Turn]) -> Int? {
        let wanted = stems(words)
        guard !wanted.isEmpty else { return nil }
        let scores = turns.map { $0.speaker == .caller ? Double(wanted.intersection(stems($0.text)).count) / Double(wanted.count) : 0 }
        guard let best = scores.max(), best >= 0.5 else { return nil }
        return scores.lastIndex(of: best)
    }

    /// Words without their endings, as the search compares them.
    static func stems(_ text: String) -> Set<String> {
        Set(text.lowercased().replacingOccurrences(of: "ё", with: "е").split { !$0.isLetter && !$0.isNumber }
            .filter { $0.count >= 4 }.map { String($0.count >= 6 ? $0.dropLast(2) : $0) })
    }

    /// Whether this retells something he asked not to record: words said
    /// there and nowhere else.
    func retells(_ text: String) -> Bool {
        let turns = lock.withLock { $0.turns }
        let hidden = Set(turns.filter(\.out).flatMap { Self.stems(AICallPrivateRequest.rest(of: $0.text)) })
        guard !hidden.isEmpty else { return false }
        let open = Set(turns.filter { !$0.out }.flatMap { Self.stems($0.text) })
        let words = Self.stems(text)
        let secret = words.intersection(hidden.subtracting(open)).count
        return secret >= 2 || secret == 1 && words.count <= 4
    }

    /// When the left-out parts were said, up to the next kept words.
    var leftOutTimes: [Range<Date>] {
        let turns = lock.withLock { $0.turns }
        var times: [Range<Date>] = []
        var start: Date?
        for (index, turn) in turns.enumerated() {
            // From its first words: just before them the model may have
            // remembered what was said earlier.
            if turn.out, start == nil { start = index == 0 ? .distantPast : turn.began }
            if !turn.out, let from = start {
                times.append(from..<max(from, turn.began))
                start = nil
            }
        }
        if let start { times.append(start..<(isPaused ? .distantFuture : max(start, turns.last!.at))) }
        return times
    }

    var isPaused: Bool { lock.withLock { if case .paused = $0.tail { true } else { false } } }

    // MARK: Reading

    /// Everything that may be kept. A left-out part is an empty turn of his.
    var kept: [Turn] {
        var kept: [Turn] = []
        for var turn in lock.withLock({ $0.turns }) {
            turn.text = turn.out ? "" : turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if turn.out {
                if kept.last?.out == true { continue }
                kept.append(Turn(speaker: .caller, text: "", began: turn.began, at: turn.at, out: true))
            } else if turn.text.isEmpty {
                continue
            } else if let last = kept.last, !last.out, last.speaker == turn.speaker {
                kept[kept.count - 1].text += " " + turn.text
                kept[kept.count - 1].at = turn.at
            } else {
                kept.append(turn)
            }
        }
        return kept
    }

    var turns: [Turn] { kept.filter { !$0.out } }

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

/// «Не записывай это» in his own words, for when the model does not call
/// `do_not_record`.
struct AICallPrivateRequest {
    let what: AICallTranscript.Request

    private static let request = [
        #"не\s+(надо\s+|нужно\s+|стоит\s+|будем\s+|будешь\s+)?((это|этого|этот|все|пока|сейчас|дальше|больше|ничего|никуда|разговор|кусок)\s+){0,3}(записыва(й|йте|ть)|сохраня(й|йте|ть)|запомина(й|йте|ть)|запиши(те)?|фиксиру(й|йте))"#,
        #"(можешь|можно|лучше|давай|просьба)\s+((это|этого|все|пока)\s+){0,2}не\s+(записывать|сохранять|запоминать)"#,
        #"(не\s+(для|под)|без|вне)\s+запис(и|ь)"#,
        #"(убери|удали|сотри|вырежи|выкинь)(те)?\s+((это|этот|последнее|кусок|все|пожалуйста)\s+){0,3}(из|с)\s+(записи|расшифровки|заметок|памяти|разговора)"#,
        // Not «забудь об этом»: that is mostly "never mind".
        #"забудь(те)?,?\s+(то,?\s+)?что\s+я\s+(тебе\s+|только\s+что\s+|сейчас\s+)*(сказал|рассказал|говорил)"#,
        #"(don't|do not)\s+(record|save|write\s+down|remember)\s+(this|that|it)|off\s+the\s+record"#,
    ].joined(separator: "|")
    private static let whole = #"(весь|всего|целиком)\s+(этот\s+)?разговор|разговор\s+(целиком|весь)|вообще\s+ничего"#
    private static let pause = #"(пока|больше|дальше)\s+(ничего\s+|это\s+)?не\s+|не\s+(пока|больше|дальше)|пока\s+не\s+скажу"#
    private static let next = #"сейчас\s+(я\s+)?(кое-что\s+)?(расскажу|скажу)|(расскажу|скажу)\s+(тебе\s+)?(кое-что|одну\s+вещь)|то,?\s+что\s+(я\s+)?(сейчас\s+)?(расскажу|скажу)"#

    private static func plain(_ text: String) -> String { text.lowercased().replacingOccurrences(of: "ё", with: "е") }

    private static func holds(_ text: String, _ pattern: String) -> Bool {
        text.range(of: #"(?<![\p{L}])("# + pattern + ")", options: .regularExpression) != nil
    }

    init?(_ said: String) {
        let text = Self.plain(said)
        guard text.contains("не") || text.contains("без") || text.contains("забудь") || text.contains("record")
                || text.contains("из ") || text.contains("don't") || text.contains(" с ") else { return nil }
        guard Self.holds(text, Self.request) else { return nil }
        what = Self.holds(text, Self.whole) ? .all : Self.holds(text, Self.pause) ? .pause
            : Self.holds(text, Self.next) ? .next : .last
    }

    /// What he said besides the request.
    static func rest(of said: String) -> String {
        plain(said).replacingOccurrences(of: request, with: " ", options: .regularExpression)
    }
}
