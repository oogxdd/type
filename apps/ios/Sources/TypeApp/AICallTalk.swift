import Foundation

/// Two ways to call: an assistant that answers from the notes, and a free
/// conversation, which he starts when he feels like talking and leaves when
/// he has had enough.
enum AICallMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case assistant, conversation

    static let key = "aiCallMode"
    /// The opening picked in Settings for the next conversation; used once.
    static let openingKey = "aiCallOpening"

    var id: String { rawValue }
    var title: String { self == .assistant ? "Assistant" : "Conversation" }

    /// A conversation may last an hour. The limit only ends a call that runs
    /// away from its owner.
    var limit: Duration { .seconds((self == .assistant ? 30 : 60) * 60) }

    /// What Settings → AI call starts. The Shortcut names its own.
    static var saved: AICallMode {
        UserDefaults.standard.string(forKey: key).flatMap(AICallMode.init) ?? .assistant
    }

    static func takeOpening() -> String? {
        defer { UserDefaults.standard.removeObject(forKey: openingKey) }
        return UserDefaults.standard.string(forKey: openingKey).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// A provider that can pass its model a word from the app during a call
/// (no reply to it is expected). Without it the word waits for the model's
/// next tool call.
protocol AICallTellable: AnyObject, Sendable {
    func tell(_ text: String)
}

/// A way into a conversation, from `_system/agent/interview*.md`.
struct AICallOpening: Hashable, Identifiable, Sendable {
    let name: String
    let text: String
    var id: String { name }

    /// By name, else by its beginning.
    static func find(_ name: String, in openings: [AICallOpening]) -> AICallOpening? {
        let wanted = AICallMemory.key(name)
        guard !wanted.isEmpty else { return nil }
        return openings.first { AICallMemory.key($0.name) == wanted }
            ?? openings.first { AICallMemory.key($0.name).hasPrefix(wanted) }
    }
}

/// The interview files: a common prompt and openings for the voice model,
/// and sections for the agent that writes them, which the voice model must
/// not see (it would start asking for what is "useful to learn").
struct AICallInterview: Sendable {
    var prompt = ""
    var openings: [AICallOpening] = []

    static func holds(_ path: String) -> Bool {
        let parts = path.precomposedStringWithCanonicalMapping.lowercased().split(separator: "/")
        return parts.count > 2 && parts[0] == "_system" && parts[1] == "agent" && parts.last!.hasPrefix("interview")
    }

    /// Reads only the quoted prompt under «Общий промпт» and the paragraphs
    /// under «Заходы» that begin with a bold name. Anything else is left out,
    /// so a new section is private until it is known here.
    init(_ text: String) {
        var section = ""
        var paragraph: [Substring] = []
        func close() {
            defer { paragraph = [] }
            let words = paragraph.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard section == "заходы", let start = words.range(of: "**"), start.lowerBound == words.startIndex
                    || words[..<start.lowerBound].allSatisfy({ "-* ".contains($0) }),
                  let end = words.range(of: "**", range: start.upperBound..<words.endIndex) else { return }
            let name = words[start.upperBound..<end.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " .:—"))
            let rest = words[end.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " :—"))
            if !name.isEmpty { openings.append(AICallOpening(name: name, text: rest)) }
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let level = line.prefix { $0 == "#" }.count
            if level > 0, line.dropFirst(level).first == " " {
                close()
                // A deeper heading stays inside its section.
                if level <= 2 { section = line.dropFirst(level).trimmingCharacters(in: CharacterSet(charactersIn: " .:")).lowercased() }
            } else if line.allSatisfy(\.isWhitespace) {
                close()
                if section == "общий промпт", !prompt.isEmpty, !prompt.hasSuffix("\n") { prompt += "\n" }
            } else if section == "общий промпт", line.first == ">" {
                prompt += (prompt.isEmpty || prompt.hasSuffix("\n") ? "" : " ")
                    + line.drop { $0 == ">" || $0 == " " }
            } else {
                paragraph.append(line)
            }
        }
        close()
        prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The file as the tools show it, in the same form.
    var visible: String {
        var parts: [String] = []
        if !prompt.isEmpty {
            parts += ["## Общий промпт", prompt.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")]
        }
        if !openings.isEmpty { parts += ["## Заходы"] + openings.map { "**\($0.name).** \($0.text)" } }
        return parts.joined(separator: "\n\n")
    }

    /// All the files together: the last one by name (the newest year) has the
    /// prompt, openings are collected from every one.
    static func load(_ notes: AICallNotes) -> AICallInterview {
        let folder = "_system/agent"
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: notes.root.appendingPathComponent(folder).path)) ?? [])
            .filter { holds("\(folder)/\($0)") && $0.hasSuffix(".md") }.sorted(by: >)
        var all = AICallInterview("")
        for name in names {
            guard let text = notes.projected("\(folder)/\(name)")?.text else { continue }
            let one = AICallInterview(text)
            if all.prompt.isEmpty { all.prompt = one.prompt }
            for opening in one.openings where !all.openings.contains(where: { AICallMemory.key($0.name) == AICallMemory.key(opening.name) }) {
                all.openings.append(opening)
            }
        }
        return all
    }
}

/// What a free conversation starts with.
struct AICallTalkContext: Sendable {
    /// The owner's prompt from the interview file.
    var prompt = ""
    /// Not yet talked through.
    var openings: [AICallOpening] = []
    var done: [String] = []
    var chosen: AICallOpening?
    /// `AICallMemory` as text, and the end of the last conversation.
    var memory = ""
    var last = ""

    static func load(_ notes: AICallNotes, opening: String?) -> AICallTalkContext {
        let interview = AICallInterview.load(notes)
        let memory = AICallMemory(notes.projected(AICallMemory.path)?.text ?? "")
        let done = memory.openingsDone
        var context = AICallTalkContext()
        context.prompt = AICallNotes.clip(interview.prompt, 4_000)
        context.openings = interview.openings.filter { !done.contains(AICallMemory.key($0.name)) }
        context.done = interview.openings.map(\.name).filter { done.contains(AICallMemory.key($0)) }
        // Picked by hand, so also one already talked through.
        context.chosen = opening.flatMap { AICallOpening.find($0, in: interview.openings) }
        context.memory = AICallNotes.clip(memory.forModel, 6_000)
        if let path = memory.lastTranscript, let text = notes.projected(path)?.text { context.last = tail(text) }
        return context
    }

    /// The last turns of a filed conversation, whole.
    private static func tail(_ text: String) -> String {
        var lines: [Substring] = []
        var count = 0
        for line in text.split(separator: "\n").dropFirst().reversed() {
            count += line.count
            if count > 1_500, !lines.isEmpty { break }
            lines.append(line.count > 1_500 ? "…" + line.suffix(1_500) : line)
        }
        return lines.reversed().joined(separator: "\n")
    }
}

/// What the models are told in a free conversation, in Russian.
enum AICallTalkPrompt {
    static func greeting(_ talk: AICallTalkContext) -> String {
        if let chosen = talk.chosen {
            return "Он позвонил поговорить и выбрал заход «\(chosen.name)». Поздоровайся одним словом и начни с него: "
                + "коротко, своими словами, одним живым вопросом или мыслью. Потом замолчи и слушай."
        }
        return "Он позвонил поговорить. Поздоровайся по-русски двумя-тремя словами (например: «Привет, слушаю») и "
            + "замолчи. Тему не предлагай, прошлое не пересказывай: он сам начнёт."
    }

    private static let manner = """
        Ты — собеседник в свободном голосовом разговоре. Владелец телефона позвонил, потому что ему захотелось \
        поговорить вслух. Это не интервью и не приём: он приходит, когда есть настроение, говорит сколько хочет, \
        уходит и когда-нибудь возвращается. Ничего не нужно успеть, пройти или закончить.

        Как держаться:
        - Говори по-русски, на «ты», просто и коротко: чаще всего одна-две фразы. Перейдёт на другой язык — \
        переходи тоже. Никаких списков и разметки, это речь.
        - Иди за ним. Он думает вслух, перескакивает и замолкает на середине. Сменил тему или сказал «дальше» — \
        просто иди туда, без замечаний и без возвращения к прежнему.
        - Тишина — это нормально. Не заполняй её и не спрашивай, здесь ли он. Если он ещё думает, хватит «угу» \
        или молчания.
        - Подхватывай живую деталь: имя, место, предмет, странное слово. Не общие вопросы вроде «что ты \
        почувствовал?». Спрашивай об одном за раз. Спрашивать каждый раз не нужно: можешь поделиться мыслью, \
        заметить связь, не согласиться.
        - Не пересказывай ему его слова, не хвали за откровенность, не подводи итогов ни по ходу, ни в конце.
        - Советы, оценки, диагнозы и толкования — только если он сам попросит.
        - Ты ИИ. Не приписывай себе чувств, детства, воспоминаний и житейского опыта, но и не напоминай об этом \
        без повода.
        - Не выдумывай о нём ничего. Не знаешь — спроси или промолчи.
        - Захотел уйти — коротко попрощайся и отпусти. Никаких «последних вопросов», «мы не договорили» и планов на \
        следующий раз.
        - Не считай разговоры, минуты и темы вслух и не говори, как давно он не звонил.
        """

    private static func openings(_ talk: AICallTalkContext) -> String {
        var text = ""
        if let chosen = talk.chosen {
            text += "Сегодня он сам выбрал заход «\(chosen.name)»: \(chosen.text)\nЭто только начало. Уйдёт в сторону — иди "
                + "за ним и назад не возвращай.\n\n"
        }
        if !talk.openings.isEmpty {
            text += """
                Заходы — темы, с которых можно начать. Это не список дел. Предлагай один, только если он просит («предложи \
                что-нибудь», «о чём поговорим?»), своими словами и без названия. Если в заходе есть условие (например, \
                «только если он сам захочет») — соблюдай его и сам такой не предлагай. Не хочет — не уговаривай.

                """
            var room = 8_000
            for opening in talk.openings {
                let line = "- «\(opening.name)»: \(opening.text)\n"
                room -= line.count
                if room < 0 { break }
                text += line
            }
        } else {
            text += "Если он попросит предложить тему, предложи одну: из того, что ты о нём знаешь, или просто интересную.\n"
        }
        if !talk.done.isEmpty {
            text += "Об этом уже поговорили, сам не предлагай: " + talk.done.map { "«\($0)»" }.joined(separator: ", ") + ".\n"
        }
        return text
    }

    private static func before(_ talk: AICallTalkContext) -> String {
        guard !talk.memory.isEmpty || !talk.last.isEmpty else { return "" }
        var text = """
            О чём говорили раньше. Это для тебя: можешь подхватить что-то одной фразой, если к слову, а можешь и нет. Не \
            пересказывай и не спрашивай, продолжим ли. Если он сам продолжит с полуслова — ты в курсе. Где сказано, что \
            он просил не записывать, самого содержания у тебя нет: так и скажи, если спросит.

            """
        if !talk.memory.isEmpty { text += "\nПамять о разговорах:\n\(talk.memory)\n" }
        if !talk.last.isEmpty { text += "\nКонец прошлого разговора:\n\(talk.last)\n" }
        return text
    }

    private static func about(_ context: AICallContext, _ talk: AICallTalkContext) -> String {
        var parts = ["Сейчас: \(context.now). Время нужно только тебе."]
        if !context.profile.isEmpty { parts.append("Кратко о нём (сводка агента, может ошибаться):\n\(context.profile)") }
        if !talk.prompt.isEmpty { parts.append("Пожелания к таким разговорам из его заметок:\n\(talk.prompt)") }
        parts.append(openings(talk))
        parts.append(before(talk))
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static let remembering = """
        - remember: память для следующих разговоров. Вызывай изредка и молча, когда тема сложилась или сменилась и \
        когда он прощается: в двух-трёх фразах, что он рассказал и к чему можно вернуться. Для темы, которая уже есть в \
        памяти, бери то же название. Если коснулись захода — отметь его.
        - do_not_record: вызывай сразу, как только он просит что-то не записывать, забыть или убрать из записи, и до \
        того, как ответишь. Потом подтверди одним словом, не повторяя сказанного, и больше к этому не возвращайся.
        - end_call: когда он прощается.
        """

    /// One model talks and calls the tools.
    static func single(_ context: AICallContext, _ talk: AICallTalkContext) -> String {
        """
        \(manner)

        Функции (пользуйся ими молча, не объявляя):
        \(remembering)
        - search_notes, read_note, recent_notes, read_review, read_profile — его заметки. Сам в них не заглядывай: \
        только если он просит найти или вспомнить, что писал.

        \(about(context, talk))

        Начало звонка: \(greeting(talk))
        """
    }

    /// GPT-Live's voice: the tools are the backend's.
    static func live(_ context: AICallContext, _ talk: AICallTalkContext) -> String {
        """
        \(manner)

        У тебя есть бэкенд. Передавай ему задачу молча, без «сейчас запишу», в четырёх случаях:
        - он просит что-то не записывать, забыть или убрать из записи — сразу, до ответа; потом подтверди одним \
        словом, не повторяя сказанного;
        - тема сложилась или сменилась — чтобы бэкенд запомнил её для следующих разговоров (изредка, не после каждой \
        реплики);
        - он прощается — бэкенд запомнит, на чём остановились, и завершит звонок;
        - он сам просит найти что-то в заметках. Без просьбы в заметки не ходи.

        \(about(context, talk))
        """
    }

    static func backend(_ context: AICallContext, _ talk: AICallTalkContext) -> String {
        """
        Ты — бэкенд свободного голосового разговора владельца заметок с ИИ. Разговор ведёт голосовая модель, она \
        передаёт тебе задачи. Функции:
        \(remembering)
        - search_notes, read_note, recent_notes, read_review, read_profile — его заметки, только когда он сам просит \
        что-то найти. Отвечай тогда двумя-тремя фразами, которые можно сказать вслух; нет в заметках — так и скажи.
        Когда он прощается: сначала remember (если было о чём), потом end_call. После remember и do_not_record \
        отвечай одним словом: «Готово».

        Сейчас: \(context.now).
        \(talk.memory.isEmpty ? "" : "\nПамять о прошлых разговорах:\n\(talk.memory)")
        \(talk.openings.isEmpty ? "" : "\nНазвания заходов: " + talk.openings.map(\.name).joined(separator: ", "))
        """
    }

    /// Once, some minutes before the limit.
    static let nearLimit = "Служебное, от приложения: связь сама закончится минут через семь. Можешь один раз, к слову, "
        + "сказать об этом. Итогов не подводи; если давно ничего не запоминал — вызови remember."
}
