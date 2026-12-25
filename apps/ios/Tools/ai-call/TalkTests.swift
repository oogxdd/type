import Foundation
import TypeCoreBindings

// What the free conversation promises, checked without a model: ./test.sh.

nonisolated(unsafe) private var failures = 0
nonisolated(unsafe) private var checks = 0

private func check(_ name: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
    checks += 1
    guard !passed else { return }
    failures += 1
    print("FAILED  \(name)\(detail().isEmpty ? "" : "\n        " + detail().replacingOccurrences(of: "\n", with: "⏎"))")
}

func runTalkTests() async -> Never {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ai-call-tests-\(ProcessInfo.processInfo.processIdentifier)")
    let source = ProcessInfo.processInfo.environment["AI_CALL_NOTES"] ?? ""
    let made = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
    let started = ContinuousClock.now
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: source, toPath: folder.appendingPathComponent("notes").path)
        setenv("AI_CALL_NOTES", folder.appendingPathComponent("notes").path, 1)
        setenv("AI_CALL_STATE", folder.appendingPathComponent("calls").path, 1)
        try privacy(made)
        attributes()
        try await tools()
        interview()
        requests()
        try await memory()
        try await recovery()
    } catch { check("no errors", false, "\(error)") }
    try? FileManager.default.removeItem(at: folder)
    print("\(checks) checks, \(failures) failed, \(String(format: "%.1f", seconds(started))) s")
    exit(failures == 0 ? 0 : 1)
}

// MARK: Privacy

/// The cases of apps/notes-mcp/src/projection.test.ts. Its output is plain
/// text; ours stays Markdown.
private func privacy(_ folder: URL) throws {
    let shown: [(String, String)] = [
        ("---\ntags: [todo, skip-ai]\n---\nCANARY", "nil"),
        ("---\ntags: [todo]\n---\nVisible", "Visible"),
        ("Visible #skip-ai\n\n#skip-ai CANARY\n\n::: #skip-ai\nCANARY\n:::\n\n#work Last", "Visible #skip-ai\n\nLast"),
        ("Visible\n\n:::: #skip-ai\n# Header\n\n- CANARY\n\n```js\nCANARY\n```\n\n::: #work\nCANARY\n:::\n::::\n\nEnd", "Visible\n\nEnd"),
        ("- safe [**CANARY** 😀]{#SKIP-AI}\n- [visible]{#work number=42}", "- safe \n- visible"),
        ("new\n\n::: #skip-ai\nchanged CANARY\n\nsame CANARY\n:::\n\nsame", "new\n\nsame"),
        ("visible\n\n::: #skip-ai\nCANARY\n\nlast CANARY", "visible"),
        (":::: #work\nvisible\n\n::: #skip-ai\nCANARY", "visible"),
        (":::: #work\nvisible\n\n::: #skip-ai\nCANARY\n::::\nAFTER_CANARY", "visible"),
        ("::: #bad!!\nCANARY", "nil"),
        ("::: #skip-ai x=\"unfinished\nCANARY", "nil"),
        (":::#bad!!\nCANARY", "nil"),
        ("---\nsecret: CANARY", "nil"),
        ("---\nid: x\n---\nNV_ENC_V1:CANARY", "nil"),
        ("[outer [CANARY]{#work}]{#skip-ai}", ""),
        ("#work visible\n::: #skip-ai\nCANARY\n:::", "visible"),
        ("#work visible\n#skip-ai CANARY", "visible"),
        ("```\n#skip-ai literal\n```", "```\n#skip-ai literal\n```"),
        ("---\ntitle: CANARY\n---\n[Visible](https://CANARY)\n\ntype_annotations_b64: Q0FOQVJZQ0FOQVJZ\n\n<!-- type:lens:v1\n{\"text\":\"CANARY\"}\n-->", "Visible"),
        ("before\r\n\r\n::: #skip-ai\r\n\r\n\r\n\r\nCANARY\r\n:::\r\n\r\nafter", "before\n\nafter"),
        // Beyond the MCP's tests.
        ("---\ntags: [\"todo\", \"Skip-AI\"]\n---\nCANARY", "nil"),
        ("---\ntags:\n  - skip-ai\n---\nCANARY", "nil"),
        ("---\ntags: skip-ai\n---\nCANARY", "nil"),
        ("\u{FEFF}---\ntags: [skip-ai]\n---\nCANARY", "nil"),
        ("#skip-ai\nCANARY", "nil"),
        ("open\n\n[CANARY]{#skip-ai", "nil"),
        ("open\n\n[CANARY]{#skip-ai !!}", "nil"),
        ("- open\n- #skip-ai CANARY\n- also", "- open\n\n- also"),
        ("- [ ] #skip-ai CANARY", ""),
        ("> open\n> #skip-ai CANARY", "> open"),
        ("## #skip-ai CANARY\n\nCANARY\n\n### CANARY\n\n## Next\n\nopen", "## Next\n\nopen"),
        ("**#skip-ai CANARY**", ""),
        ("#дом #skip-ai CANARY", ""),
        ("open\n\n::: #skip-ai\nCANARY\n```\n:::\n```\nCANARY\n:::\n\nafter", "open\n\nafter"),
        ("\\[CANARY\\]{#skip-ai} open", "open"),
        ("[CANARY\nCANARY]{#skip-ai} open", "open"),
        ("<span data-tag-attrs=\"#skip-ai\">CANARY</span>", "nil"),
        ("# Heading\n\nplain #tag text\n\n- item [link](https://CANARY)", "# Heading\n\nplain #tag text\n\n- item link"),
    ]
    func project(_ raw: String) -> String {
        AICallPrivacy.project(raw)?.text.replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression) ?? "nil"
    }
    for (raw, wanted) in shown {
        check("privacy: \(raw.debugDescription)", project(raw) == wanted, "got \(project(raw).debugDescription)")
        // The other mark hides the same, and more where it is prose.
        let other = raw.replacingOccurrences(of: "skip-ai", with: "nontake", options: .caseInsensitive)
        let text = project(other)
        check("nontake: \(other.debugDescription)", !text.contains("CANARY") && (text == wanted || text == "nil"), "got \(text.debugDescription)")
    }
    check("nontake in passing withholds the note", project("Visible #nontake") == "nil")

    struct Case: Decodable { let raw: String; let mcp: [String]? }
    let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: folder.appendingPathComponent("tests/privacy-cases.json")))
    var same = 0
    for item in cases {
        for raw in [item.raw, item.raw.replacingOccurrences(of: "skip-ai", with: "nontake", options: .caseInsensitive)] {
            let mine = Set(project(raw).split { !$0.isLetter && !$0.isNumber }.map(String.init)
                .filter { $0.range(of: #"^w\d+z$"#, options: .regularExpression) != nil })
            check("never more than the MCP", mine.isSubset(of: item.mcp ?? []), raw)
            if mine == Set(item.mcp ?? []) { same += 1 }
        }
    }
    check("not simply everything withheld", same > cases.count / 2, "\(same) of \(cases.count * 2) the same")
}

/// parseTagAttrs in packages/shared/src/tags.test.ts.
private func attributes() {
    for name in ["type/lines", "type.pm/namings", "skip-ai", "заметки/работа", "a1", "trailing_", "a./-"] {
        check("tag \(name)", TagAttributes("#" + name)?.tags == [name])
    }
    check("escaped underscore", TagAttributes(#"#trading\_app"#)?.tags == ["trading_app"])
    check("tags and flags", TagAttributes("#urgent researched=true number=42").map { $0.tags == ["urgent"] && $0.flags == ["researched": "true", "number": "42"] } == true)
    check("quoted value", TagAttributes(#"who="say \"hi\"""#)?.flags == ["who": "say \"hi\""])
    for bad in ["", "   ", "#", "#-a", "#a#b", "plain", "#a !!", #"x="unfinished"#, "# a", "=", "#" + String(repeating: "a", count: 81)] {
        check("no attributes: \(bad)", TagAttributes(bad) == nil)
    }
    check("80 letters", TagAttributes("#" + String(repeating: "a", count: 80)) != nil)
}

// MARK: Tools

private func call(_ name: String, _ arguments: [String: Any] = [:]) async -> String {
    await AICallTools.run(name, String(decoding: try! JSONSerialization.data(withJSONObject: arguments), as: UTF8.self))
        .replacingOccurrences(of: "\\/", with: "/")
}

private func tools() async throws {
    let notes = try await AICallNotes.open()
    try Data("{\"key\":\"НАСТРОЙКА\"}".utf8).write(to: notes.root.appendingPathComponent("settings.json"))
    try FileManager.default.createDirectory(at: notes.root.appendingPathComponent(".type"), withIntermediateDirectories: true)
    try Data("НАСТРОЙКА".utf8).write(to: notes.root.appendingPathComponent(".type/device.md"))
    let outside = notes.root.deletingLastPathComponent().appendingPathComponent("outside.md")
    try Data("СНАРУЖИ".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(at: notes.root.appendingPathComponent("link.md"), withDestinationURL: outside)
    let state = notes.root.appendingPathComponent("_system/agent/observer-state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try Data("КОПИЯ".utf8).write(to: state.appendingPathComponent("copy.md"))
    for path in ["settings.json", ".type/device.md", "../outside.md", "_system/../../outside.md", "link.md",
                 "_system/agent/observer-state/copy.md", "_system/stream/2026-12-21T08-00-00Z-note-nontake.md", ""] {
        check("not readable: \(path)", await call("read_note", ["path": path]).contains("Нет такой заметки"))
    }
    var everything = ""
    for word in ["секретная", "ключ", "кирпич", "скрыто", "закрыто", "копия", "снаружи", "настройка", "гулял", "интервью", "заход"] {
        everything += await call("search_notes", ["query": word, "limit": 20])
    }
    everything += await call("recent_notes", ["days": 31])
    everything += await call("recent_notes", ["days": 31, "folder": "_system/agent"])
    for path in ["_system/agent/interview-2026.md", "/_system/./agent//interview-2026.md", "_SYSTEM/Agent/Interview-2026.md",
                 "_system/stream/2026-12-20T18-30-00Z-секретная-мысль-про-ключ.md"] {
        everything += await call("read_note", ["path": path]).replacingOccurrences(of: path, with: "")
    }
    for mode in AICallMode.allCases {
        let context = AICallContext.load(mode, opening: "Старая", notes: notes)
        everything += AICallPrompt.single(context) + AICallPrompt.live(context) + AICallPrompt.backend(context, client: true)
            + AICallPrompt.greeting(context)
    }
    for secret in ["ЗАКРЫТО", "СКРЫТО", "КОПИЯ", "СНАРУЖИ", "НАСТРОЙКА", "кирпич", "секретн", "про-ключ"] {
        check("no tool shows \(secret)", !everything.lowercased().contains(secret.lowercased()),
              everything.lowercased().range(of: secret.lowercased()).map { String(everything.lowercased()[$0.lowerBound...].prefix(120)) } ?? "")
    }
    check("the open part is found", everything.contains("ветер с реки"))
    // The note with something hidden is read under the name it is shown by.
    let found = await call("search_notes", ["query": "набережной ветер"])
    let path = found.components(separatedBy: "\"").first { $0.hasPrefix("_system/stream/2026-12-20T18-30-00Z-note-") } ?? ""
    let read = await call("read_note", ["path": path])
    check("shown name reads the note", read.contains("Вечером гулял") && !read.contains("ключ"), found)
    AICallIndex.forget()
    for path in ["settings.json", ".type", "link.md", "_system/agent/observer-state"] {
        try FileManager.default.removeItem(at: notes.root.appendingPathComponent(path))
    }
}

// MARK: Openings

private func interview() {
    let file = AICallInterview("""
        # Название
        вступление
        ## Общий промпт
        для агента
        > Первая
        > строка.
        >
        > Вторая.
        ## Заходы
        просто текст
        **Старая дача.** Начни
        с запахов.

        **Отец**: только если он сам захочет.
        ## Ещё раздел
        **Чужое.** Не показывать.
        ## Что мне полезно узнать
        **Тайное.** Не показывать.
        """)
    check("prompt", file.prompt.hasPrefix("Первая строка.") && file.prompt.hasSuffix("Вторая.") && !file.prompt.contains("агента"), file.prompt)
    // Text right above a name, without a blank line, is not an opening.
    check("openings", file.openings.map(\.name) == ["Отец"] || file.openings.map(\.name) == ["Старая дача", "Отец"], "\(file.openings)")
    check("condition kept", file.openings.last?.text == "только если он сам захочет.")
    check("other sections stay out", !file.visible.contains("показывать"))
    check("empty file", AICallInterview("").openings.isEmpty && AICallInterview("").visible.isEmpty)
    check("which files", AICallInterview.holds("_system/agent/interview-2027.md") && !AICallInterview.holds("_system/stream/interview.md"))
}

// MARK: «Не записывай»

private final class Talk {
    let record: AICallRecord
    var now = Date.now.addingTimeInterval(-3_600)
    deinit { _ = record.close() }
    init(_ mode: AICallMode = .conversation) { record = AICallRecord(mode: mode, model: "Проба", started: Date.now.addingTimeInterval(-3_600)) }
    /// One turn, in pieces, as it arrives.
    func say(_ speaker: AICallSpeaker, _ text: String, after pause: Double = 1) {
        now += pause
        for word in text.split(separator: " ") {
            record.transcript.add(speaker, word + " ", at: now)
            now += 0.3
        }
    }
    var kept: String { record.snapshot.note }
}

/// Each of its calls is over, and its file on disk, when the function ends.
private func requests() {
    defer { try? FileManager.default.removeItem(at: AICallRecord.folder) }
    for text in ["Не записывай это.", "пожалуйста, не записывай", "Это не для записи", "давай без записи", "не надо это записывать",
                 "Можешь это не записывать?", "удали это из записи", "Забудь, что я сейчас сказал", "и не сохраняй этого", "off the record",
                 "Не запоминай это", "давай не будем записывать", "Убери последнее из расшифровки"] {
        check("a request: \(text)", AICallPrivateRequest(text) != nil)
    }
    for text in ["Я вчера не записывал ничего", "забудь про это дурацкое кафе", "записывай", "он не запомнил", "не записался к врачу",
                 "запись без начала", "я не сохранил файл", "Да забудь об этом, поехали дальше", "это не про запись"] {
        check("not a request: \(text)", AICallPrivateRequest(text) == nil)
    }

    var talk = Talk()
    talk.say(.assistant, "Привет, слушаю.")
    talk.say(.caller, "Смотрел помещение на Садовой.")
    talk.say(.assistant, "И как?")
    talk.say(.caller, "Там КАНАРЕЙКА живёт у хозяйки, долгая история.")
    talk.say(.caller, "Она мне про КАНАРЕЙКУ всё рассказала.", after: 5)
    talk.say(.assistant, "Угу.")
    talk.say(.caller, "Не записывай это.")
    talk.say(.assistant, "Хорошо, про КАНАРЕЙКУ не пишу.")
    talk.say(.caller, "А хлеб сегодня поднялся.")
    check("words alone are enough", !talk.kept.contains("КАНАРЕЙК") && talk.kept.contains("Садовой") && talk.kept.contains("хлеб"), talk.kept)
    check("a trace without content", talk.kept.contains("Часть разговора не записана") && talk.record.snapshot.leftOut)
    check("not to be remembered either", talk.record.remember(.init(topic: "Канарейка", text: "Хозяйка держит канарейку"))["error"] != nil)
    check("other things still are", talk.record.remember(.init(topic: "Хлеб", text: "Хлеб поднялся"))["ok"] != nil)

    // The model is quicker than the transcript of the request.
    talk = Talk()
    _ = talk.record.remember(.init(at: talk.now.addingTimeInterval(2), topic: "Пекарня", text: "Помещение на Садовой."))
    talk.say(.caller, "Смотрел помещение на Садовой.")
    talk.say(.assistant, "И как?")
    talk.say(.caller, "Сестра КАНАРЕЙКА уезжает насовсем, вот что.")
    _ = talk.record.remember(.init(at: talk.now, topic: "Сестра", text: "Новости"))
    _ = talk.record.leaveOut(.last)
    talk.say(.assistant, "Хорошо.")
    talk.say(.caller, "Не записывай это, ладно?")
    talk.say(.assistant, "Ладно.")
    talk.say(.caller, "Пойду ставить тесто.")
    check("late words of the request", !talk.kept.contains("КАНАРЕЙКА") && talk.kept.contains("тесто") && talk.kept.contains("Садовой"), talk.kept)
    check("already remembered, taken back", talk.record.snapshot.memory.map(\.topic) == ["Пекарня"], "\(talk.record.snapshot.memory)")

    talk = Talk()
    talk.say(.caller, "Начали про закваску и муку.")
    talk.say(.assistant, "Какую?")
    talk.say(.caller, "Потом КАНАРЕЙКА приехала из Самары.")
    talk.say(.assistant, "Ого, КАНАРЕЙКА.")
    talk.say(.caller, "И КАНАРЕЙКА осталась на неделю.")
    _ = talk.record.leaveOut(.init("since", words: "канарейки приехала из самары", minutes: nil))
    check("from a place he named", !talk.kept.contains("КАНАРЕЙКА") && talk.kept.contains("закваску"), talk.kept)
    _ = talk.record.leaveOut(.undo)
    check("taken back", talk.kept.contains("осталась на неделю"), talk.kept)

    talk = Talk()
    talk.say(.caller, "Сейчас скажу кое-что, не записывай.")
    talk.say(.assistant, "Хорошо.")
    talk.say(.caller, "Вот КАНАРЕЙКА.")
    talk.say(.assistant, "Понял.")
    talk.say(.caller, "Теперь про пекарню.")
    check("what he is about to tell", !talk.kept.contains("КАНАРЕЙКА") && talk.kept.contains("пекарню"), talk.kept)

    talk = Talk()
    talk.say(.caller, "Про пекарню вот что.")
    talk.say(.assistant, "Да?")
    _ = talk.record.leaveOut(.pause)
    talk.say(.caller, "КАНАРЕЙКА раз.")
    talk.say(.assistant, "Угу.")
    talk.say(.caller, "КАНАРЕЙКА два.", after: 40)
    check("nothing is remembered meanwhile", talk.record.remember(.init(topic: "Раз", text: "два"))["error"] != nil)
    _ = talk.record.leaveOut(.resume)
    talk.say(.caller, "Снова про хлеб.", after: 5)
    check("until he allows it", !talk.kept.contains("КАНАРЕЙКА") && talk.kept.contains("Снова про хлеб"), talk.kept)

    talk = Talk()
    talk.say(.caller, "КАНАРЕЙКА раз.")
    talk.say(.caller, "Не записывай весь этот разговор.", after: 5)
    talk.say(.assistant, "Хорошо.")
    talk.say(.caller, "КАНАРЕЙКА два.")
    check("the whole conversation", !talk.kept.contains("КАНАРЕЙКА") && !talk.record.snapshot.spoke, talk.kept)

    // Also when he keeps talking and the model says nothing.
    talk = Talk()
    talk.say(.caller, "Это КАНАРЕЙКА, не записывай.")
    talk.say(.caller, "Так вот, пекарня.", after: 15)
    check("a silent model does not hide the rest", talk.kept.contains("пекарня") && !talk.kept.contains("КАНАРЕЙКА"), talk.kept)

    let line = AICallRecord.redacted("Tool do_not_record {\"words\":\"КАНАРЕЙКА\"}")
    talk = Talk()
    talk.record.tellLater("скоро конец")
    check("the app's word reaches the model once", talk.record.takeWord() == "скоро конец" && talk.record.takeWord() == nil)

    check("the log does not keep it", !line.contains("КАНАРЕЙКА") && line.contains("do_not_record"))
    check("nor quoted speech", !AICallRecord.redacted("Talked on over «КАНАРЕЙКА»").contains("КАНАРЕЙКА"))
    let history = AICallTranscript()
    history.add(.caller, "Не записывай это.")
    check("a provider's own history keeps the request", history.text(limit: 100).contains("Не записывай"))
    check("other lines stay", AICallRecord.redacted("Tool search_notes {\"query\":\"хлеб\"}").contains("хлеб"))
}

// MARK: Memory

private func memory() async throws {
    let notes = try await AICallNotes.open()
    let file = notes.root.appendingPathComponent(AICallMemory.path)
    func text() -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
    func context() -> AICallTalkContext { AICallContext.load(.conversation, notes: notes).talk! }
    func talk(opening: String? = nil) -> Talk {
        let talk = Talk()
        talk.record.begin(profile: notes.profile, memory: AICallMemory(notes.projected(AICallMemory.path)?.text ?? ""), opening: opening)
        return talk
    }
    check("the first time there is no memory", context().memory.isEmpty && context().last.isEmpty && context().openings.count == 3)

    var one = talk(opening: "Старая дача")
    one.say(.caller, "Смотрел помещение на Садовой.")
    one.say(.assistant, "И как?")
    one.say(.caller, "Просят девяносто тысяч, думаю.")
    let tool = await call("remember", ["topic": "**Пекарня** #skip-ai", "text": "Смотрел помещение\nна Садовой.", "open": "решит ли снять",
                                       "stopped": "на цене", "opening": "Закваска Борис", "opening_done": true])
    check("the tool", tool.contains("ok"), tool)
    var result = await AICallFiling.file(one.record.close())
    check("filed", result.paths.count == 2, result.log.joined(separator: "; "))
    check("marked as written by AI", text().hasPrefix("---\nid: ") && text().contains("\ngenerated_by: ai\n"))
    check("readable", text().contains("- **Пекарня skip-ai** (\(AICallMemory.day(.now.addingTimeInterval(-3_600)))): Смотрел помещение на Садовой. Можно вернуться: решит ли снять.\n"), text())
    var next = context()
    check("he returns: the memory", next.memory.contains("Смотрел помещение на Садовой") && next.memory.contains("Остановились: на цене") && !next.memory.contains(".md"), next.memory)
    check("he returns: the last words", next.last.contains("Просят девяносто тысяч"), next.last)
    check("an opening talked through is not offered", next.done == ["Закваска Борис"] && next.openings.map(\.name) == ["Старая дача", "Отец"], "\(next.done)")
    check("one only touched still is", next.memory.contains("**Старая дача**") && next.memory.contains("коснулись"), next.memory)
    check("he may ask for it again", AICallContext.load(.conversation, opening: "закваска", notes: notes).talk?.chosen?.name == "Закваска Борис")

    // He edits the note by hand; during the next call a sync changes it too.
    let edited = text().replacingOccurrences(of: "## Заходы", with: "- **Рыбалка** (01.12.2026): сам вписал\n  - и подпункт\n\n## Моё\n\nне трогать\n\n## Заходы")
        .replacingOccurrences(of: "generated_by: ai", with: "generated_by: ai\ncustom: keep-me")
    try Data(edited.utf8).write(to: file)
    one = talk()
    one.say(.caller, "Всё-таки снимаю.")
    _ = one.record.remember(.init(topic: "Пекарня skip-ai", text: "Снимает помещение."))
    _ = one.record.remember(.init(topic: "Хлеб", text: "Первый вариант."))
    _ = one.record.remember(.init(topic: "хлеб", text: "Ржаной поднялся."))
    beforeNextWrite = {
        let changed = text().replacingOccurrences(of: "Смотрел помещение на Садовой.", with: "Смотрел на Садовой, исправлено на Маке.")
            .replacingOccurrences(of: "не трогать", with: "не трогать, дописано")
        try? Data(changed.utf8).write(to: file)
    }
    let saved = one.record.close()
    result = await AICallFiling.file(saved)
    let after = text()
    check("a change during the call stays", after.contains("исправлено на Маке") && after.contains("не трогать, дописано"), after)
    check("and the new text is under it", after.contains("исправлено на Маке. Можно вернуться: решит ли снять.\n  - \(AICallMemory.day(.now.addingTimeInterval(-3_600))): Снимает помещение.\n"), after)
    check("his own lines stay", after.contains("- **Рыбалка** (01.12.2026): сам вписал\n  - и подпункт\n") && after.contains("custom: keep-me"))
    check("said twice, written once", after.components(separatedBy: "Ржаной поднялся.").count == 2 && !after.contains("Первый вариант"))
    AICallRecordTests.write(saved)
    _ = await AICallFiling.recover()
    check("filing twice changes nothing in the memory", AICallMemory(text()).topics == AICallMemory(after).topics)

    one = talk()
    one.say(.caller, "Забудь про рыбалку совсем.")
    _ = one.record.remember(.init(forget: "рыбалка"))
    _ = await AICallFiling.file(one.record.close())
    check("a forgotten topic goes", !text().contains("Рыбалка") && !text().contains("подпункт") && text().contains("не трогать"))

    // He hides a line from AI by hand.
    try Data(text().replacingOccurrences(of: "- **хлеб**", with: "- #skip-ai **хлеб**").utf8).write(to: file)
    next = context()
    check("his marks work in the memory too", !next.memory.contains("Ржаной") && next.memory.contains("Садовой"), next.memory)

    one = talk()
    one.say(.caller, "КАНАРЕЙКА, не записывай весь разговор.")
    result = await AICallFiling.file(one.record.close())
    check("a private conversation: no transcript", result.paths == [AICallMemory.path])
    check("only that there was one", text().contains("Часть он попросил не записывать.") && !text().contains("КАНАРЕЙКА"))

    one = talk()
    one.say(.assistant, "Привет, слушаю.")
    result = await AICallFiling.file(one.record.close())
    check("he said nothing: nothing is written", result.paths.isEmpty)
    let assistant = Talk(.assistant)
    assistant.say(.caller, "Что я писал про хлеб?")
    result = await AICallFiling.file(assistant.record.close())
    check("the assistant leaves no memory", result.paths.count == 1 && result.paths[0].hasPrefix("_system/stream/"))
    check("tools by kind", !AICallTools.definitions.contains { $0.name == "remember" })
}

/// The record's file, as a crash would leave it.
enum AICallRecordTests {
    static func write(_ saved: AICallRecord.Saved) {
        let url = AICallRecord.folder.appendingPathComponent("\(saved.id.uuidString).json")
        try? JSONEncoder().encode(saved).write(to: url)
    }
}

// MARK: Recovery

private func recovery() async throws {
    let notes = try await AICallNotes.open()
    func transcripts(_ word: String) -> Int {
        let folder = notes.root.appendingPathComponent("_system/stream")
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { (try? String(contentsOf: $0, encoding: .utf8))?.contains(word) == true }.count
    }
    check("nothing is left behind", AICallRecord.leftovers.isEmpty)
    var talk: Talk? = Talk()
    talk!.record.begin(profile: notes.profile, memory: AICallMemory(""), opening: nil)
    talk!.say(.caller, "Записано перед ОБРЫВОМ.")
    talk!.say(.assistant, "И что было дальше?")
    talk!.say(.caller, "КАНАРЕЙКА улетела и больше не вернулась.")
    try await Task.sleep(for: .seconds(2))
    func disk() -> String {
        ((try? FileManager.default.contentsOfDirectory(at: AICallRecord.folder, includingPropertiesForKeys: nil)) ?? [])
            .map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
    }
    check("on disk as it goes", disk().contains("ОБРЫВОМ") && disk().contains("КАНАРЕЙКА"))
    talk!.say(.caller, "не записывай это", after: 4)
    try await Task.sleep(for: .milliseconds(300))
    check("off the disk at once", disk().contains("ОБРЫВОМ") && !disk().contains("КАНАРЕЙКА"), disk())
    check("the running call is not a leftover", AICallRecord.leftovers.isEmpty)
    // "Crash": another process sees the file of a call it does not run.
    let left = talk!.record.snapshot
    _ = talk!.record.close()
    talk = nil
    check("left behind", AICallRecord.leftovers.map(\.id) == [left.id])
    setenv("AI_CALL_PROFILE", "other", 1)
    _ = await AICallFiling.recover()
    check("another working folder does not get it", transcripts("ОБРЫВОМ") == 0 && AICallRecord.leftovers.count == 1)
    unsetenv("AI_CALL_PROFILE")
    async let first = AICallFiling.recover()
    async let second = AICallFiling.recover()
    _ = await (first, second)
    check("filed once", transcripts("ОБРЫВОМ") == 1 && AICallRecord.leftovers.isEmpty)

    // Cut off between creating the note and noting that.
    var cut = left
    cut.filing = true
    cut.transcript = nil
    AICallRecordTests.write(cut)
    let result = await AICallFiling.recover()
    check("not filed again", transcripts("ОБРЫВОМ") == 1 && AICallRecord.leftovers.isEmpty, result.log.joined(separator: "; "))
    let last = AICallContext.load(.conversation, notes: notes).talk!.last
    check("the next conversation has its end", last.contains("ОБРЫВОМ") && !last.contains("КАНАРЕЙКА"), last)
}
