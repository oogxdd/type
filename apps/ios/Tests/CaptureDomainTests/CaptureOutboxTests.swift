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
