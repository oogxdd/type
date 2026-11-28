import CaptureDomain
import Foundation
import Testing

@MainActor @Test func failedDeliverySurvivesRelaunchAndReceiptRemovesTextAndAudio() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let box = try CaptureOutbox(root: root)
    try box.save("Первая запись")
    try Data("audio".utf8).write(to: box.recordingURL)
    let id = box.current.id
    try box.seal()

    let restarted = try CaptureOutbox(root: root)
    #expect(restarted.current.body.isEmpty)
    #expect(!restarted.hasRecording)
    #expect(try restarted.pendingCount() == 1)
    try restarted.save("Вторая запись")
    enum Offline: Error { case lostReceipt }
    await #expect(throws: Offline.self) {
        try await restarted.deliver { _, _ in throw Offline.lostReceipt }
    }
    let retry = try CaptureOutbox(root: root)
    #expect(retry.current.body == "Вторая запись")
    try await retry.deliver { page, audio in
        #expect(page.id == id)
        #expect(page.body == "Первая запись")
        let bytes = try Data(contentsOf: #require(audio))
        #expect(bytes == Data("audio".utf8))
    }
    #expect(try retry.pendingCount() == 0)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("delivered").path).isEmpty)
    #expect(retry.current.body == "Вторая запись")
}

@MainActor @Test func emptySwipesAndAudioOnly() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let box = try CaptureOutbox(root: root)
    try box.seal()
    #expect(try box.pendingCount() == 0)
    try Data("audio".utf8).write(to: box.recordingURL)
    try box.seal()
    #expect(try box.pendingCount() == 1)
    try await box.deliver { page, audio in
        #expect(page.body.isEmpty)
        #expect(audio != nil)
    }
}

@MainActor @Test func missingOrTruncatedQueuedRecordingCannotBeAcknowledgedAsText() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    let box = try CaptureOutbox(root: root)
    try box.save("Keep the words and recording together")
    try Data("original".utf8).write(to: box.recordingURL)
    let id = box.current.id
    try box.seal()
    let audio = root.appendingPathComponent("pending/\(id.uuidString)/audio.m4a")
    try files.removeItem(at: audio)
    let restored = try CaptureOutbox(root: root)
    for replacement in [nil, Data("cut".utf8)] as [Data?] {
        try replacement?.write(to: audio)
        try restored.save("Send the next text-only page")
        try restored.seal()
        var received: [String] = []
        await #expect(throws: (any Error).self) {
            try await restored.deliver { page, recording in
                received.append(page.body)
                #expect(recording == nil)
            }
        }
        #expect(received == ["Send the next text-only page"])
        #expect(try restored.pendingCount() == 1)
    }
}

@MainActor @Test func pullingDownReopensEarlierQueuedPagesInOrder() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let box = try CaptureOutbox(root: root)
    #expect(try !box.hasPrevious())
    #expect(try !box.reopenPrevious())

    try box.save("First")
    try box.seal()
    try await Task.sleep(for: .milliseconds(2))
    try box.save("Second")
    try Data("audio".utf8).write(to: box.recordingURL)
    try box.seal()
    try await Task.sleep(for: .milliseconds(2))
    try box.save("Third, still open")

    // The open page is queued and the newest earlier one comes back, with its audio.
    #expect(try box.reopenPrevious())
    #expect(box.current.body == "Second")
    #expect(box.hasRecording)
    #expect(try box.pendingCount() == 2)

    // Only pages captured before the current one count as previous.
    #expect(try box.reopenPrevious())
    #expect(box.current.body == "First")
    #expect(!box.hasRecording)
    #expect(try !box.hasPrevious())
    #expect(try box.pendingCount() == 2)

    // An emptied reopened page is dropped, and the next page is new.
    let reopened = box.current.id
    try box.save("  ")
    try box.seal()
    #expect(box.current.id != reopened)
    #expect(box.current.body.isEmpty)
    #expect(try box.pendingCount() == 2)
    #expect(try box.hasPrevious())

    // From a blank page, previous is the newest queued page; the blank page is not queued.
    #expect(try box.reopenPrevious())
    #expect(box.current.body == "Third, still open")
    #expect(try box.pendingCount() == 1)

    var sent: [String] = []
    try box.seal()
    try await box.deliver { page, _ in sent.append(page.body) }
    #expect(Set(sent) == ["Second", "Third, still open"])
}

@MainActor @Test func browsingForwardReturnsToNewerQueuedPages() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let box = try CaptureOutbox(root: root)
    for body in ["One", "Two", "Three"] {
        try box.save(body)
        try box.seal()
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(try !box.hasNext())
    #expect(try !box.reopenNext())
    try box.reopenPrevious()
    try box.reopenPrevious()
    #expect(box.current.body == "Two")
    #expect(try box.hasNext())
    #expect(try box.reopenNext())
    #expect(box.current.body == "Three")
    #expect(try !box.hasNext())
    #expect(try box.reopenPrevious())
    #expect(try box.reopenPrevious())
    #expect(box.current.body == "One")
    #expect(try box.pendingCount() == 2)
}

@MainActor @Test func menuListsQueuedPagesNewestFirstAndOpensOneById() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let box = try CaptureOutbox(root: root)
    var ids: [UUID] = []
    for body in ["Oldest", "Middle", "Newest"] {
        try box.save(body)
        if body == "Middle" { try Data("audio".utf8).write(to: box.recordingURL) }
        ids.append(box.current.id)
        try box.seal()
        try await Task.sleep(for: .milliseconds(2))
    }
    let listed = try box.queuedPages()
    #expect(listed.map(\.page.body) == ["Newest", "Middle", "Oldest"])
    #expect(listed.map(\.hasAudio) == [false, true, false])

    try box.save("Being written")
    #expect(try box.reopen(id: ids[0]))
    #expect(box.current.body == "Oldest")
    #expect(try box.queuedPages().map(\.page.body) == ["Being written", "Newest", "Middle"])
    #expect(try !box.reopen(id: UUID()))
}

@MainActor private func writtenBody(_ root: URL) -> String? {
    struct Page: Decodable { let body: String }
    guard let data = try? Data(contentsOf: root.appendingPathComponent("current/page.json")) else { return nil }
    return try? JSONDecoder().decode(Page.self, from: data).body
}

@MainActor @Test func typingChangesThePageAtOnceAndTheFileShortlyAfter() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let box = try CaptureOutbox(root: root)
    for text in ["H", "He", "Hel", "Hello"] { try box.edit(text) }
    #expect(box.current.body == "Hello")
    #expect(writtenBody(root) == "")
    for _ in 0..<100 where writtenBody(root) != "Hello" { try await Task.sleep(for: .milliseconds(10)) }
    #expect(writtenBody(root) == "Hello")
    try box.edit("Hello again")
    try box.flush()
    #expect(writtenBody(root) == "Hello again")
    #expect(try CaptureOutbox(root: root).current.body == "Hello again")
}

/// The race: a page write queued (or running) as the page is sealed must not
/// land in, or recreate, the draft folder afterwards.
@MainActor @Test func aWriteQueuedBeforeSealingNeverRecreatesTheSealedPage() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    let box = try CaptureOutbox(root: root)
    var sealed: [String: String] = [:]
    for round in 0..<12 {
        let text = "Page \(round) " + String(repeating: "x", count: round * 5000)
        try box.edit(String(text.dropLast()))
        // Around the moment the coalesced write is queued.
        try await Task.sleep(for: .milliseconds(270 + round * 5))
        try box.edit(text)
        sealed[box.current.id.uuidString] = text
        try box.seal()
    }
    try await Task.sleep(for: .milliseconds(500))
    #expect(!files.fileExists(atPath: root.appendingPathComponent("current").path))
    #expect(try box.pendingCount() == 12)
    for (page, _) in try box.queuedPages() { #expect(sealed[page.id.uuidString] == page.body) }
    // The next page's typing creates the folder again, for that page only.
    try box.edit("Next")
    for _ in 0..<100 where writtenBody(root) != "Next" { try await Task.sleep(for: .milliseconds(10)) }
    let restarted = try CaptureOutbox(root: root)
    #expect(restarted.current.body == "Next")
    #expect(sealed[restarted.current.id.uuidString] == nil)
}

@MainActor @Test func reopeningRightAfterTypingKeepsBothPages() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let box = try CaptureOutbox(root: root)
    try box.edit("Earlier")
    // Page ids order by the millisecond they were made.
    try await Task.sleep(for: .milliseconds(2))
    try box.seal()
    try box.edit("Typed just now")
    #expect(try box.reopenPrevious())
    #expect(box.current.body == "Earlier")
    try await Task.sleep(for: .milliseconds(500))
    #expect(writtenBody(root) == "Earlier")
    #expect(try box.queuedPages().map(\.page.body) == ["Typed just now"])
}
