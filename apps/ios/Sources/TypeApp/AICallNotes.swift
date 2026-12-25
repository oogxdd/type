import Darwin
import Foundation
import TypeCoreBindings

/// What the model knows when the call starts: the time, the agent's short
/// profile of the owner and the latest weekly review. The rest it reads
/// through `AICallTools`.
struct AICallContext: Sendable {
    let now: String
    let profile: String
    let review: String
    let reviewName: String
    /// A free conversation: the caller thinks aloud and pauses. Providers
    /// wait longer before they take a pause for the end of his turn.
    var patient = false

    static func load() async -> AICallContext {
        let now = Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute()
            .locale(Locale(identifier: "ru_RU"))) + " (\(TimeZone.current.identifier))"
        guard let notes = try? await AICallNotes.open() else {
            return AICallContext(now: now, profile: "", review: "", reviewName: "")
        }
        let review = notes.latestReview(weekly: true)
        return AICallContext(now: now, profile: notes.text(of: "_system/me/summaries/short.md", limit: 8_000) ?? "",
                             review: review?.text ?? "", reviewName: review?.name ?? "")
    }
}

/// The working folder's notes, read straight from its files (the core's
/// active profile root): fast enough to search thousands in a moment.
struct AICallNotes: Sendable {
    let root: URL

    static func open() async throws -> AICallNotes {
        struct Profile: Decodable { let id: String; let notes_root: String }
        struct Profiles: Decodable { let active_profile_id: String; let profiles: [Profile] }
        let profiles = try JSONDecoder().decode(Profiles.self, from: Data(try await getProfiles().utf8))
        guard let root = profiles.profiles.first(where: { $0.id == profiles.active_profile_id })?.notes_root else {
            throw AICallFailure(message: "No working folder on this phone.")
        }
        return AICallNotes(root: URL(fileURLWithPath: root, isDirectory: true))
    }

    struct Note {
        let path: String
        let url: URL
        let date: Date
    }

    /// Folders of media and internals, not notes.
    private static let skipped: Set<String> = ["_attachments", "_handwriting", "_recordings", "node_modules"]

    func notes(under folder: String = "") -> [Note] {
        let base = folder.isEmpty ? root : root.appendingPathComponent(folder, isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: base, includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles]) else { return [] }
        let prefix = root.standardizedFileURL.path + "/"
        var notes: [Note] = []
        for case let url as URL in walk {
            if Self.skipped.contains(url.lastPathComponent) {
                walk.skipDescendants()
                continue
            }
            guard url.pathExtension == "md", let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, (values.fileSize ?? 0) < 400_000 else { continue }
            let path = String(url.standardizedFileURL.path.dropFirst(prefix.count))
            notes.append(Note(path: path, url: url,
                              date: Self.date(fromName: url.lastPathComponent) ?? values.contentModificationDate ?? .distantPast))
        }
        return notes
    }

    /// Stream notes are named by when they were written:
    /// `2026-12-05T12-37-21Z-note-….md`.
    static func date(fromName name: String) -> Date? {
        guard name.count >= 20 else { return nil }
        let stamp = String(name.prefix(20)).replacingOccurrences(of: "T", with: " ")
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd HH-mm-ss'Z'"
        return format.date(from: stamp)
    }

    /// The text without its front matter, at most `limit` characters.
    func text(of path: String, limit: Int) -> String? {
        guard let url = resolve(path), let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return Self.clip(Self.body(raw), limit)
    }

    func resolve(_ path: String) -> URL? {
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !clean.isEmpty, !clean.split(separator: "/").contains("..") else { return nil }
        let url = root.appendingPathComponent(clean).standardizedFileURL
        guard url.path.hasPrefix(root.standardizedFileURL.path + "/") else { return nil }
        return url
    }

    static func body(_ raw: String) -> String {
        guard raw.hasPrefix("---\n"), let end = raw.range(of: "\n---", range: raw.index(raw.startIndex, offsetBy: 4)..<raw.endIndex)
        else { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        return String(raw[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "\n…(cut, \(text.count) characters in all)"
    }

    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute()
            .locale(Locale(identifier: "ru_RU")))
    }

    /// The newest weekly (or monthly) review, or the one for `date` (YYYY-MM-DD).
    func latestReview(weekly: Bool, on date: String? = nil) -> (name: String, text: String)? {
        let folder = weekly ? "_system/reviews/weekly" : "_system/reviews/monthly"
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path))
            ?? []).filter { $0.hasSuffix(".md") }.sorted()
        var pick = names.last
        if let date, !date.isEmpty {
            // review-week-2026-11-30.md starts its week; review-month-2026-11.md.
            func stamp(_ name: String) -> String {
                name.replacingOccurrences(of: "review-week-", with: "").replacingOccurrences(of: "review-month-", with: "")
                    .replacingOccurrences(of: ".md", with: "")
            }
            pick = weekly ? names.last { stamp($0) <= date } : names.last { date.hasPrefix(stamp($0)) }
        }
        guard let pick, let text = text(of: "\(folder)/\(pick)", limit: 12_000) else { return nil }
        return (pick.replacingOccurrences(of: ".md", with: ""), text)
    }
}

/// The functions the model can call during a call. All read only, except
/// `end_call`.
enum AICallTools {
    struct Definition {
        let name: String
        let description: String
        /// JSON Schema of the arguments.
        let parameters: [String: Any]
    }

    static var definitions: [Definition] {
        [
            Definition(
                name: "search_notes",
                description: "Полнотекстовый поиск по всем заметкам владельца (поток, профиль, обзоры, память агента, "
                    + "его папки). Ищет подстроки без учёта регистра; лучше давать корни слов и синонимы через "
                    + "пробел (например «трениров спорт зал»). Возвращает пути, даты и фрагменты; найденное "
                    + "читай целиком через read_note.",
                parameters: object(["query": string("Слова для поиска"),
                                    "limit": integer("Сколько заметок вернуть, по умолчанию 8, максимум 20")],
                                   required: ["query"])),
            Definition(
                name: "read_note",
                description: "Текст одной заметки по пути из search_notes, recent_notes или из описания папок.",
                parameters: object(["path": string("Путь заметки, например _system/me/README.md")],
                                   required: ["path"])),
            Definition(
                name: "recent_notes",
                description: "Последние записи владельца за N дней, новые сверху, с началом текста. "
                    + "По умолчанию его поток (_system/stream).",
                parameters: object(["days": integer("За сколько дней, по умолчанию 3, максимум 31"),
                                    "folder": string("Папка, по умолчанию _system/stream")],
                                   required: [])),
            Definition(
                name: "read_review",
                description: "Обзор недели или месяца, написанный агентом по заметкам владельца. Без даты — последний.",
                parameters: object(["period": ["type": "string", "enum": ["week", "month"],
                                               "description": "week или month"] as [String: Any],
                                    "date": string("Дата внутри нужного периода, YYYY-MM-DD; пусто — последний")],
                                   required: ["period"])),
            Definition(
                name: "read_profile",
                description: "Представление агента о владельце: сводка short, medium или large.",
                parameters: object(["size": ["type": "string", "enum": ["short", "medium", "large"],
                                             "description": "short, medium или large"] as [String: Any]],
                                   required: ["size"])),
            Definition(
                name: "change_voice",
                description: changeVoice,
                parameters: object(["voice": string("Имя голоса из списка; пусто — не менять"),
                                    "speed": ["type": "number", "description": "Скорость речи, 1 — обычная"] as [String: Any],
                                    "style": string("Манера речи своими словами, например «тише и медленнее»")],
                                   required: [])),
            Definition(
                name: "end_call",
                description: "Завершить звонок. Вызывай, когда владелец прощается или просит закончить, "
                    + "после короткого прощания.",
                parameters: object([:], required: [])),
        ]
    }

    /// Names the current model's voices, so the model can match "давай
    /// женский" to one of them.
    private static var changeVoice: String {
        let model = AICallModel.current
        let names = model.voices.prefix(40).map { $0.detail.isEmpty ? $0.name : "\($0.name) (\($0.detail))" }
        return "Сменить голос, скорость или манеру речи, когда владелец об этом просит. Голоса: "
            + names.joined(separator: ", ") + "."
    }

    private static func object(_ properties: [String: Any], required: [String]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required]
    }

    private static func string(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }

    private static func integer(_ description: String) -> [String: Any] {
        ["type": "integer", "description": description]
    }

    /// Gemini's schema spells the types in capitals.
    static func gemini(_ schema: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in schema {
            switch (key, value) {
            case ("type", let type as String): result[key] = type.uppercased()
            case ("properties", let properties as [String: Any]):
                result[key] = properties.mapValues { ($0 as? [String: Any]).map(gemini) ?? $0 }
            default: result[key] = value
            }
        }
        if (result["properties"] as? [String: Any])?.isEmpty == true {
            result.removeValue(forKey: "properties")
            result.removeValue(forKey: "required")
        }
        return result
    }

    static func run(_ name: String, _ arguments: String) async -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
        func int(_ key: String) -> Int? { (args[key] as? NSNumber)?.intValue ?? (args[key] as? String).flatMap { Int($0) } }
        let result: Any
        do {
            if name == "end_call" {
                // The model may still say goodbye: it hangs up once that has played.
                Task { await AICall.endSoon() }
                return json(["ok": true, "note": "Звонок завершится, когда договоришь."])
            }
            if name == "change_voice" {
                return json(await AICall.changeVoice(name: args["voice"] as? String ?? "",
                                                     speed: (args["speed"] as? NSNumber)?.doubleValue,
                                                     style: args["style"] as? String))
            }
            let notes = try await AICallNotes.open()
            switch name {
            case "search_notes":
                result = await AICallIndex.shared(notes)
                    .search(args["query"] as? String ?? "", limit: min(max(int("limit") ?? 8, 1), 20))
            case "read_note":
                let path = args["path"] as? String ?? ""
                result = notes.text(of: path, limit: 15_000).map { ["path": path, "text": $0] }
                    ?? ["error": "Нет такой заметки: \(path)"]
            case "recent_notes":
                result = await AICallIndex.shared(notes).recent(
                    days: min(max(int("days") ?? 3, 1), 31),
                    folder: (args["folder"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "_system/stream")
            case "read_review":
                let weekly = (args["period"] as? String) != "month"
                result = notes.latestReview(weekly: weekly, on: args["date"] as? String)
                    .map { ["name": $0.name, "text": $0.text] } ?? ["error": "Такого обзора нет"]
            case "read_profile":
                let size = ["short", "medium", "large"].contains(args["size"] as? String ?? "") ? args["size"] as! String : "short"
                result = notes.text(of: "_system/me/summaries/\(size).md", limit: 20_000).map { ["text": $0] }
                    ?? ["error": "Сводки нет"]
            default:
                result = ["error": "Неизвестная функция \(name)"]
            }
        } catch {
            result = ["error": error.localizedDescription]
        }
        return json(result)
    }

    private static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value)
        else { return #"{"error":"bad result"}"# }
        return String(decoding: data, as: UTF8.self)
    }
}

/// The notes' text in memory for the length of a call (a few MB), so a
/// search answers in milliseconds instead of reading thousands of files
/// while the caller waits. Built when the call starts.
final class AICallIndex: Sendable {
    struct Entry: Sendable {
        let path: String
        let date: Date
        /// Lowercased UTF-8 of the text without front matter.
        let text: [UInt8]
        /// The beginning as written, for previews.
        let start: String
    }

    let entries: [Entry]

    private init(_ notes: AICallNotes) {
        entries = notes.notes().compactMap { note in
            guard let raw = try? String(contentsOf: note.url, encoding: .utf8) else { return nil }
            let body = AICallNotes.body(raw)
            return Entry(path: note.path, date: note.date, text: Array(body.lowercased().utf8),
                         start: String(body.prefix(400)).split(whereSeparator: \.isNewline).joined(separator: " "))
        }
    }

    private actor Cache {
        var root: URL?
        var building: Task<AICallIndex, Never>?

        func index(_ notes: AICallNotes) -> Task<AICallIndex, Never> {
            if let building, root == notes.root { return building }
            let task = Task.detached(priority: .userInitiated) { AICallIndex(notes) }
            root = notes.root
            building = task
            return task
        }

        func clear() {
            root = nil
            building = nil
        }
    }

    private static let cache = Cache()

    static func shared(_ notes: AICallNotes) async -> AICallIndex { await cache.index(notes).value }

    /// At the start of a call, so the first search does not wait.
    static func prepare() {
        Task.detached(priority: .utility) {
            guard let notes = try? await AICallNotes.open() else { return }
            _ = await shared(notes)
        }
    }

    /// After the call: the memory goes.
    static func forget() { Task { await cache.clear() } }

    /// Case-insensitive substring search. A long word also matches by its
    /// stem (Russian endings vary), so «тренировки» finds «тренировка»; a
    /// short one only at the start of a word, so «зал» does not find «сказал».
    func search(_ query: String, limit: Int) -> [String: Any] {
        let words: [String] = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let terms = Set(words.filter { $0.count >= 2 }.map { word -> String in
            word.count >= 6 ? String(word.dropLast(2)) : word
        }).map { (bytes: Array($0.utf8), wordStart: $0.count < 4) }
        guard !terms.isEmpty else { return ["error": "Пустой запрос"] }
        struct Hit { let entry: Entry; let matched: Int; let count: Int; let first: Int; let length: Int }
        var hits: [Hit] = []
        for entry in entries {
            var matched = 0, count = 0, first = Int.max, length = 0
            for term in terms {
                let (found, at) = Self.find(term.bytes, in: entry.text, wordStart: term.wordStart)
                guard found > 0 else { continue }
                matched += 1
                count += found
                if at < first { first = at; length = term.bytes.count }
            }
            if matched > 0 { hits.append(Hit(entry: entry, matched: matched, count: count, first: first, length: length)) }
        }
        hits.sort {
            if $0.matched != $1.matched { return $0.matched > $1.matched }
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.entry.date > $1.entry.date
        }
        return [
            "found": hits.count,
            "notes": hits.prefix(limit).map {
                ["path": $0.entry.path, "date": AICallNotes.day($0.entry.date),
                 "fragment": Self.fragment($0.entry.text, around: $0.first, length: $0.length)]
            },
        ]
    }

    func recent(days: Int, folder: String) -> [String: Any] {
        let since = Date.now.addingTimeInterval(-Double(days) * 86_400)
        let prefix = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        let recent = entries.filter { $0.date >= since && $0.path.hasPrefix(prefix) }.sorted { $0.date > $1.date }
        return [
            "count": recent.count,
            "notes": recent.prefix(30).map { ["path": $0.path, "date": AICallNotes.day($0.date), "start": $0.start] },
        ]
    }

    /// How many times (up to 50) and the first byte offset.
    private static func find(_ term: [UInt8], in text: [UInt8], wordStart: Bool) -> (count: Int, first: Int) {
        guard !term.isEmpty, text.count >= term.count else { return (0, .max) }
        var count = 0, first = Int.max, from = 0
        text.withUnsafeBytes { haystack in
            term.withUnsafeBytes { needle in
                guard let base = haystack.baseAddress, let pattern = needle.baseAddress else { return }
                while count < 50, from <= text.count - term.count,
                      let hit = memmem(base + from, text.count - from, pattern, term.count) {
                    let offset = base.distance(to: UnsafeRawPointer(hit))
                    from = offset + 1
                    if wordStart, !startsWord(text, at: offset) { continue }
                    if count == 0 { first = offset }
                    count += 1
                }
            }
        }
        return (count, first)
    }

    private static func startsWord(_ text: [UInt8], at offset: Int) -> Bool {
        var start = offset - 1
        while start > 0, text[start] & 0xC0 == 0x80 { start -= 1 }
        guard start >= 0 else { return true }
        let previous = String(decoding: text[start..<offset], as: UTF8.self)
        return !(previous.last?.isLetter ?? false) && !(previous.last?.isNumber ?? false)
    }

    /// About 120 characters before the hit and 200 after, cut on whole characters.
    private static func fragment(_ text: [UInt8], around offset: Int, length: Int) -> String {
        var start = max(0, offset - 240), end = min(text.count, offset + length + 400)
        while start < offset, text[start] & 0xC0 == 0x80 { start += 1 }
        while end < text.count, end > offset, text[end] & 0xC0 == 0x80 { end -= 1 }
        return String(decoding: text[start..<end], as: UTF8.self).split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}

/// What the models are told, in Russian: the owner speaks Russian.
enum AICallPrompt {
    static func greeting(_ context: AICallContext) -> String {
        "Звонок только начался. Сразу коротко поздоровайся по-русски (например: «Привет, слушаю»), "
            + "потом замолчи и слушай."
    }

    private static let style = """
        Ты — голосовой собеседник владельца этого телефона и его заметок в приложении Type. Он позвонил тебе \
        с телефона, скорее всего заблокированного, тройным стуком по задней крышке. Говори по-русски (если он \
        перейдёт на другой язык — переходи тоже), живо и коротко, как в телефонном разговоре с близким умным \
        другом: обычно одна-три фразы, без списков, разметки и чтения длинных текстов вслух. Пересказывай суть. \
        Не выдумывай факты о нём: если не знаешь — посмотри в заметках или спроси. Сводка и обзоры написаны \
        агентом и могут устареть или ошибаться: его собственные слова важнее.
        """

    private static let folders = """
        Заметки: _system/stream — его поток (дневниковые записи, мысли, расшифровки голосовых; имя файла \
        начинается с даты и времени UTC). _system/me — представление о нём, написанное агентом \
        (summaries/short|medium|large.md, тематические папки, карта в README.md). _system/reviews/weekly и \
        monthly — обзоры недель и месяцев. _system/agent — рабочая память агента (people.md, hypotheses.md, \
        questions.md, analyses). Остальные папки — его собственные.
        """

    private static func known(_ context: AICallContext) -> String {
        var text = "Сейчас: \(context.now)."
        if !context.profile.isEmpty { text += "\n\nКратко о нём (сводка агента):\n\(context.profile)" }
        if !context.review.isEmpty { text += "\n\nПоследний недельный обзор (\(context.reviewName)):\n\(context.review)" }
        return text
    }

    /// GPT-Live's voice model: conversation, and when to ask the backend.
    static func live(_ context: AICallContext) -> String {
        """
        \(style)

        Ты ведёшь разговор, а бэкенд умеет искать и читать его заметки, обзоры недель и месяцев и профиль, \
        а также завершать звонок. Передавай задачу бэкенду, когда нужен факт из заметок, что было в какой-то \
        период или что он писал о ком-то или о чём-то, и когда он прощается (чтобы бэкенд завершил звонок). \
        Пока бэкенд работает, можно коротко сказать, что смотришь.

        Сейчас: \(context.now).
        \(context.profile.isEmpty ? "" : "\nКратко о нём (сводка агента):\n\(context.profile)")
        """
    }

    /// GPT-Live's backend: the tools and what to give back. `client`: the
    /// app's own brain, which reads the transcript instead of being handed
    /// the conversation.
    static func backend(_ context: AICallContext, client: Bool = false) -> String {
        """
        Ты — бэкенд голосового звонка владельца заметок с ИИ. Голосовая модель передаёт тебе задачи из \
        разговора; ты ищешь и читаешь его заметки инструментами и отвечаешь коротко, по существу, на русском, \
        так, чтобы это можно было пересказать вслух в двух-трёх фразах (с датами, если они важны). \
        Не выдумывай: если в заметках нет — так и скажи. Когда он прощается или просит закончить — вызови end_call.
        \(client ? "\n" + voice : "")
        \(folders)

        \(known(context))
        """
    }

    private static let voice = """
        Задачу тебе не пересказывают: ты получаешь расшифровку звонка и сам понимаешь из последних реплик, \
        что ему нужно. В расшифровке бывают ошибки распознавания, оборванные фразы и поправки (верь последней). \
        Если без какой-то детали не обойтись — так и ответь, что нужно уточнить, не гадай. Твой ответ голосовая \
        модель перескажет своими словами: дай факты, без разметки и без обращений к ней. Если он прощается — \
        вызови end_call и ответь «Попрощайся».
        """

    /// One client delegation: what the brain gets as its task.
    static func clientTask(conversation: String, found: [String]) -> String {
        var text = "Расшифровка звонка (последние реплики внизу):\n\(conversation.isEmpty ? "(пусто)" : conversation)"
        if !found.isEmpty {
            text += "\n\nЧто ты уже находил в этом звонке:\n" + found.map { "- \($0)" }.joined(separator: "\n")
        }
        return text + "\n\nГолосовая модель только что передала тебе задачу из последних реплик. Выполни её."
    }

    /// Grok and Gemini: one model talks and calls the tools.
    static func single(_ context: AICallContext) -> String {
        """
        \(style)

        У тебя есть функции для его заметок: search_notes, read_note, recent_notes, read_review, read_profile. \
        Пользуйся ими, когда нужен факт из заметок, что было в какой-то период или что он писал о ком-то или \
        о чём-то. Пока ищешь, можно коротко сказать, что смотришь. Когда он прощается или просит закончить — \
        коротко попрощайся и вызови end_call. В начале звонка коротко поздоровайся и слушай.

        \(folders)

        \(known(context))
        """
    }
}
