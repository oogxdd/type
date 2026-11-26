import Foundation

public struct CapturePage: Codable, Sendable {
    public let id: UUID
    public let createdMs: Int64
    // nil identifies pages written before the sealed audio length was recorded.
    fileprivate var sealedAudioBytes: Int?
    public var body: String
    /// Reopened from the queue (browsing) rather than a page still being written.
    public var wasQueued: Bool { sealedAudioBytes != nil }
    public var created: Date { Date(timeIntervalSince1970: Double(createdMs) / 1000) }
    public init() {
        let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
        createdMs = timestamp
        // Stream sorts UUIDv7 filenames by capture time, including offline captures.
        var bytes = UUID().uuid
        withUnsafeMutableBytes(of: &bytes) { buffer in
            for i in 0..<6 {
                buffer[i] = UInt8(truncatingIfNeeded: timestamp >> ((5 - i) * 8))
            }
            buffer[6] = (buffer[6] & 0x0f) | 0x70
        }
        id = UUID(uuid: bytes)
        body = ""
    }
}

/// A sealed directory moves as one unit. Only the editor's current page can
/// be restored by the UI. Delivery sees sealed pages through the send closure.
@MainActor public final class CaptureOutbox {
    public private(set) var current: CapturePage
    public let root: URL
    private let files = FileManager.default
    private var draft: URL { root.appendingPathComponent("current") }
    private var pending: URL { root.appendingPathComponent("pending") }
    private var delivered: URL { root.appendingPathComponent("delivered") }
    public var recordingURL: URL { draft.appendingPathComponent("audio.m4a") }
    public var hasRecording: Bool { files.fileExists(atPath: recordingURL.path) }
    private var sending = false

    public init(root: URL) throws {
        self.root = root
        current = CapturePage()
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        #if os(iOS)
        var protectedRoot = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try protectedRoot.setResourceValues(values)
        try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                ofItemAtPath: root.path)
        #endif
        try files.createDirectory(at: pending, withIntermediateDirectories: true)
        try cleanDelivered()
        if files.fileExists(atPath: draft.appendingPathComponent("page.json").path) {
            current = try read(draft)
        } else {
            try save("")
        }
    }

    public func save(_ text: String) throws {
        var page = current
        page.body = text
        try files.createDirectory(at: draft, withIntermediateDirectories: true)
        try JSONEncoder().encode(page).write(to: draft.appendingPathComponent("page.json"), options: .atomic)
        current = page
    }

    public func seal() throws {
        guard hasRecording || !current.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // Nothing to send. A blank page starts over, so a reopened page
            // that was emptied does not keep its old place in the queue.
            current = CapturePage()
            try save("")
            return
        }
        // Leave oversize captures editable so they cannot wedge the sealed queue.
        guard try JSONEncoder().encode(current.body).count + 256 <= 4 * 1024 * 1024 else {
            throw NSError(domain: "Capture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Split this note into smaller pages before sending."])
        }
        var sealed = current
        sealed.sealedAudioBytes = 0
        if hasRecording {
            let size = try recordingURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= 2 * 1024 * 1024 * 1024 else {
                throw NSError(domain: "Capture", code: 2, userInfo: [NSLocalizedDescriptionKey: "Audio must be between 1 byte and 2 GiB. The draft remains on this phone."])
            }
            sealed.sealedAudioBytes = size
        }
        try JSONEncoder().encode(sealed).write(to: draft.appendingPathComponent("page.json"), options: .atomic)
        try files.moveItem(at: draft, to: pending.appendingPathComponent(current.id.uuidString))
        current = CapturePage()
    }

    public func pendingCount() throws -> Int { try directories(pending).count }

    /// The queued page just before (or after) the current one. UUIDv7 names
    /// sort by capture time.
    private func neighbor(newer: Bool) throws -> URL? {
        let id = current.id.uuidString
        let folders = try directories(pending)
        return newer
            ? folders.filter { $0.lastPathComponent > id }.min { $0.lastPathComponent < $1.lastPathComponent }
            : folders.filter { $0.lastPathComponent < id }.max { $0.lastPathComponent < $1.lastPathComponent }
    }

    public func hasPrevious() throws -> Bool { try neighbor(newer: false) != nil }
    /// True while browsing back: a page captured after this one is queued.
    public func hasNext() throws -> Bool { try neighbor(newer: true) != nil }

    /// Takes the newest queued page captured before the current one back into
    /// the editor. The current page is sealed first (a blank one is dropped).
    /// Returns false, changing nothing, when there is no earlier queued page.
    @discardableResult public func reopenPrevious() throws -> Bool { try reopen(newer: false) }
    /// The oldest queued page captured after the current one, the same way.
    @discardableResult public func reopenNext() throws -> Bool { try reopen(newer: true) }

    /// Queued pages, newest first, with whether each holds audio.
    public func queuedPages() throws -> [(page: CapturePage, hasAudio: Bool)] {
        try directories(pending)
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .compactMap { folder in
                guard let page = try? read(folder) else { return nil }
                return (page, files.fileExists(atPath: folder.appendingPathComponent("audio.m4a").path))
            }
    }

    /// Takes a specific queued page back into the editor, the same way.
    @discardableResult public func reopen(id: UUID) throws -> Bool {
        let folder = pending.appendingPathComponent(id.uuidString)
        guard !sending, files.fileExists(atPath: folder.path) else { return false }
        return try reopen(folder)
    }

    private func reopen(newer: Bool) throws -> Bool {
        guard !sending, let folder = try neighbor(newer: newer) else { return false }
        return try reopen(folder)
    }

    private func reopen(_ folder: URL) throws -> Bool {
        let page = try read(folder)
        try seal()
        // Sealing moved a written page away; a blank one is still here.
        if files.fileExists(atPath: draft.path) { try files.removeItem(at: draft) }
        try files.moveItem(at: folder, to: draft)
        current = page
        return true
    }

    public func deliver(using send: (CapturePage, URL?) async throws -> Void) async throws {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        try cleanDelivered()
        var incompleteRecordings = false
        for folder in try directories(pending) {
            let page = try read(folder)
            let audio = folder.appendingPathComponent("audio.m4a")
            let audioBytes: Int?
            do {
                audioBytes = try audio.resourceValues(forKeys: [.fileSizeKey]).fileSize
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                audioBytes = nil
            }
            if let expected = page.sealedAudioBytes, (audioBytes ?? 0) != expected {
                incompleteRecordings = true
                continue
            }
            try await send(page, audioBytes != nil ? audio : nil)
            let acknowledged = delivered.appendingPathComponent(folder.lastPathComponent)
            try files.moveItem(at: folder, to: acknowledged)
            try files.removeItem(at: acknowledged)
        }
        if incompleteRecordings {
            throw NSError(domain: "Capture", code: 3, userInfo: [NSLocalizedDescriptionKey: "A queued recording is missing or incomplete. The affected page stays on this phone."])
        }
    }

    private func read(_ folder: URL) throws -> CapturePage {
        try JSONDecoder().decode(CapturePage.self, from: Data(contentsOf: folder.appendingPathComponent("page.json")))
    }

    private func directories(_ folder: URL) throws -> [URL] {
        try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

    private func cleanDelivered() throws {
        try files.createDirectory(at: delivered, withIntermediateDirectories: true)
        for folder in try directories(delivered) { try files.removeItem(at: folder) }
    }
}
