import Foundation
import os
import TypeCoreBindings

/// One call as it goes: what was said, what the model chose to remember,
/// what he asked not to record. Kept on disk while the call lasts, so that
/// one cut off (a crash, an empty battery) is filed at the next launch or
/// call. What is not to be recorded never reaches the disk: it is taken out
/// of the file at once.
final class AICallRecord: @unchecked Sendable {
    /// One `remember`.
    struct Memory: Codable, Sendable, Equatable {
        var at = Date.now
        var topic: String?
        var text: String?
        /// What he may come back to.
        var open: String?
        var opening: String?
        var openingDone: Bool?
        /// Where the conversation stopped.
        var stopped: String?
        /// A topic to delete from the memory.
        var forget: String?
    }

    struct Line: Codable, Sendable {
        let mine: Bool
        let text: String
        let at: Date
        /// Something here was left out.
        let out: Bool
    }

    /// The file, and what is filed from it.
    struct Saved: Codable, Sendable {
        let id: UUID
        let mode: AICallMode
        let model: String
        let started: Date
        var opening: String?
        /// The working folder it belongs to.
        var profile: String?
        var lines: [Line] = []
        var memory: [Memory] = []
        /// The memory's topics as the model saw them when the call began.
        var seen: [String: String] = [:]
        var leftOut = false
        /// Set just before the note is created, so that one filed in the last
        /// moment is not filed again.
        var filing = false
        var transcript: String?

        var spoke: Bool { lines.contains { $0.mine && !$0.out } }
        var ended: Date { lines.last?.at ?? started }

        var title: String {
            let when = started.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(Locale(identifier: "ru_RU")))
            guard mode == .assistant else { return "Разговор вслух с ИИ (\(model)), \(when)" }
            let minutes = max(1, Int(ended.timeIntervalSince(started) / 60 + 0.5))
            return "Разговор с ИИ (\(model)), \(when), \(minutes) мин"
        }

        var note: String {
            var body = title + "\n"
            for line in lines {
                body += line.out ? "\n(Часть разговора не записана: он так попросил.)\n"
                    : "\n\(line.mine ? "Я" : "ИИ"): \(line.text)\n"
            }
            return body
        }
    }

    private static let active = OSAllocatedUnfairLock<AICallRecord?>(initialState: nil)
    /// The call in progress, for the tools.
    static var current: AICallRecord? { active.withLock { $0 } }

    let mode: AICallMode
    var transcript: AICallTranscript { heard! }
    private var heard: AICallTranscript!
    private let state: OSAllocatedUnfairLock<Saved>
    /// Something the model should hear with its next tool result.
    private let word = OSAllocatedUnfairLock<String?>(initialState: nil)
    private let disk = DispatchQueue(label: "ai-call.record", qos: .utility)
    private let waiting = OSAllocatedUnfairLock(initialState: false)
    /// Only on `disk`: nothing is written after the call is over.
    private var closed = false

    init(mode: AICallMode, model: String, opening: String? = nil, started: Date = .now) {
        self.mode = mode
        state = OSAllocatedUnfairLock(initialState: Saved(id: UUID(), mode: mode, model: model, started: started, opening: opening))
        heard = AICallTranscript { [weak self] now in self?.save(now: now) }
        Self.active.withLock { $0 = self }
    }

    /// Once the notes are open: where it belongs, and the memory it began with.
    func begin(profile: String?, memory: AICallMemory, opening: String?) {
        state.withLock {
            $0.profile = profile
            $0.seen = memory.topics
            $0.opening = opening
        }
    }

    func tellLater(_ text: String) { word.withLock { $0 = text } }
    func takeWord() -> String? { word.withLock { word in defer { word = nil }; return word } }

    // MARK: The tools

    func remember(_ memory: Memory) -> [String: Any] {
        let texts = [memory.topic, memory.text, memory.open, memory.stopped].compactMap { $0 }
        if transcript.isPaused, !texts.isEmpty { return ["error": "Сейчас он просил ничего не записывать. Не запоминай."] }
        if transcript.retells(texts.joined(separator: " ")) {
            return ["error": "Это он просил не записывать. Не запоминай и не говори об этом."]
        }
        guard !texts.isEmpty || memory.opening != nil || memory.forget != nil else { return ["error": "Нечего запоминать"] }
        state.withLock { $0.memory.append(memory) }
        save(now: false)
        return ["ok": true, "note": "Запомнено. Не объявляй об этом, просто продолжай."]
    }

    func leaveOut(_ request: AICallTranscript.Request) -> [String: Any] {
        transcript.leaveOut(request)
        switch request {
        case .resume: return ["ok": true, "note": "Дальше записывается."]
        case .undo: return ["ok": true, "note": "Вернул: это останется в записи."]
        case .pause: return ["ok": true, "note": "Не записывается, пока он сам не скажет, что можно. Тогда вызови с what=resume."]
        case .all: return ["ok": true, "note": "Весь разговор останется незаписанным. Подтверди одним словом."]
        default: return ["ok": true, "note": "Этого не будет ни в записи, ни в памяти. Подтверди одним словом и не повторяй сказанного."]
        }
    }

    // MARK: On disk

    #if AICALL_MAC
    static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AI_CALL_STATE"]
        ?? NSTemporaryDirectory() + "ai-call-state", isDirectory: true)
    #else
    static let folder = URL.applicationSupportDirectory.appendingPathComponent("TypeSwift/AI calls", isDirectory: true)
    #endif

    private static func url(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    /// The call without what was left out.
    var snapshot: Saved {
        let kept = transcript.kept
        // Before the saved memory is read: a request that comes in between
        // is applied by the next save.
        let times = transcript.leftOutTimes
        var saved = state.withLock { $0 }
        saved.lines = kept.map { Line(mine: $0.speaker == .caller, text: $0.text, at: $0.at, out: $0.out) }
        saved.leftOut = kept.contains(where: \.out)
        // What the model remembered while he was telling it, and what retells it.
        saved.memory.removeAll { memory in
            guard memory.forget == nil else { return false }
            return times.contains { $0.contains(memory.at) }
                || transcript.retells([memory.topic, memory.text, memory.open, memory.stopped].compactMap { $0 }.joined(separator: " "))
        }
        return saved
    }

    /// Soon, together with the next words; or at once.
    private func save(now: Bool) {
        if now { return disk.async { self.write() } }
        guard !waiting.withLock({ waiting in defer { waiting = true }; return waiting }) else { return }
        disk.asyncAfter(deadline: .now() + 1.5) {
            self.waiting.withLock { $0 = false }
            self.write()
        }
    }

    private func write() {
        guard !closed else { return }
        Self.write(snapshot)
    }

    fileprivate static func write(_ saved: Saved) {
        var folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        #if os(iOS)
        try? data.write(to: url(saved.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url(saved.id), options: .atomic)
        #endif
    }

    /// The call is over: its last state, on disk.
    func close() -> Saved {
        let saved = snapshot
        disk.sync {
            guard !closed else { return }
            closed = true
            Self.write(saved)
        }
        Self.active.withLock { if $0 === self { $0 = nil } }
        return saved
    }

    /// The call never began.
    func discard() {
        disk.sync { closed = true }
        Self.active.withLock { if $0 === self { $0 = nil } }
    }

    /// Calls that ended without being filed.
    static var leftovers: [Saved] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let running = current.map { $0.state.withLock { $0.id } }
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: $0)) }
            .filter { $0.id != running }.sorted { $0.started < $1.started }
    }

    fileprivate static func remove(_ saved: Saved) { try? FileManager.default.removeItem(at: url(saved.id)) }

    /// A provider's log line without what the model wrote down and without
    /// quoted speech: the log outlives the call.
    static func redacted(_ line: String) -> String {
        for tool in ["remember", "do_not_record"] {
            if let range = line.range(of: tool) { return String(line[..<range.upperBound]) }
        }
        return line.replacingOccurrences(of: "«[^»]*»", with: "«…»", options: .regularExpression)
    }
}

/// Files a finished call: the transcript as a note in Stream, the memory
/// into `AICallMemory.path`. One at a time.
enum AICallFiling {
    struct Result: Sendable {
        /// Notes created or changed.
        var paths: [String] = []
        var log: [String] = []
    }

    private actor Line {
        private var last: Task<Result, Never>?
        func add(_ work: @escaping @Sendable () async -> Result) -> Task<Result, Never> {
            let before = last
            let task = Task {
                _ = await before?.value
                return await work()
            }
            last = task
            return task
        }
    }
    private static let line = Line()

    static func file(_ saved: AICallRecord.Saved) async -> Result {
        await line.add { await run([saved]) }.value
    }

    /// What earlier calls left. Read when its turn comes, so a call being
    /// filed is not filed twice.
    static func recover() async -> Result {
        await line.add { await run(AICallRecord.leftovers) }.value
    }

    private static func run(_ calls: [AICallRecord.Saved]) async -> Result {
        var result = Result()
        guard !calls.isEmpty else { return result }
        do {
            let notes = try await AICallNotes.open()
            for call in calls {
                // Another working folder's call waits until that one is open.
                if let profile = call.profile, profile != notes.profile { continue }
                do { try await file(call, notes, &result) } catch {
                    result.log.append("Could not file the call, will try again: \(error.localizedDescription)")
                }
            }
        } catch {
            result.log.append("Could not open the notes: \(error.localizedDescription)")
        }
        return result
    }

    private static func file(_ call: AICallRecord.Saved, _ notes: AICallNotes, _ result: inout Result) async throws {
        var call = call
        if call.spoke, call.transcript == nil {
            if call.filing { call.transcript = notes.filed(call) }
            if call.transcript == nil {
                call.filing = true
                AICallRecord.write(call)
                struct Args: Encodable { let folder_path: String; let content: String; let timestamp_ms: Int64 }
                struct Created: Decodable { let path: String }
                let args = Args(folder_path: "_system/stream", content: call.note,
                                timestamp_ms: Int64(call.started.timeIntervalSince1970 * 1_000))
                let created = try await createNote(argsJson: String(decoding: JSONEncoder().encode(args), as: UTF8.self))
                call.transcript = try JSONDecoder().decode(Created.self, from: Data(created.utf8)).path
                result.log.append("Transcript filed into Stream (\(call.lines.count) turns)")
            }
            AICallRecord.write(call)
            result.paths.append(call.transcript!)
        }
        if call.mode == .conversation, call.spoke || call.leftOut || !call.memory.isEmpty {
            try await remember(call, notes)
            result.paths.append(AICallMemory.path)
            result.log.append("Memory: \(call.memory.count) changes")
        }
        if !call.spoke { result.log.append("Nothing to file") }
        AICallRecord.remove(call)
    }

    /// Reads the note, changes its lines and writes it only if it is still
    /// what was read; otherwise again, from the new text.
    private static func remember(_ call: AICallRecord.Saved, _ notes: AICallNotes) async throws {
        for attempt in 1... {
            guard let before = try await readNoteForEditing(path: AICallMemory.path) else {
                try create(notes.root.appendingPathComponent(AICallMemory.path))
                continue
            }
            var memory = AICallMemory(before)
            memory.apply(call, transcript: call.transcript)
            guard memory.body != before else { return }
            do { return try await writeNoteChecked(path: AICallMemory.path, content: memory.body, baseline: before) } catch {
                guard attempt < 6 else { throw error }
                try await Task.sleep(for: .milliseconds(100 * attempt))
            }
        }
    }

    /// The core names new notes itself, so the first one is made here:
    /// nothing personal in it, and never over a file that appeared meanwhile.
    private static func create(_ url: URL) throws {
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        let text = "---\nid: \(UUID().uuidString.lowercased())\ncreated_ms: \(now)\nupdated_ms: \(now)\ngenerated_by: ai\n---\n\n"
            + AICallMemory.new
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try Data(text.utf8).write(to: url, options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists {}
    }
}
