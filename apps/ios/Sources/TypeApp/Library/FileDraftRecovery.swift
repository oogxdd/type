import Foundation
import TypeDomain

/// This initial shell supports only its own unencrypted workspace.
/// Before adding encryption, replace this with a recovery store that seals drafts.
@MainActor final class FileDraftRecovery: DraftRecovery {
    private let url: URL
    private let file: RecoveryFile
    init(url: URL) {
        self.url = url
        file = RecoveryFile(url: url)
    }

    /// Once, at launch, before any write.
    func load() throws -> Draft? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Draft.self, from: Data(contentsOf: url))
    }

    /// Encoded and written off the main thread. `NotesModel` sends one store
    /// at a time, in order.
    func store(_ draft: Draft?) async throws { try await file.store(draft) }
}

private actor RecoveryFile {
    let url: URL
    init(url: URL) { self.url = url }

    func store(_ draft: Draft?) throws {
        if let draft {
            // Not `.completeFileProtection`: Type keeps running with the device
            // locked (a recording in the background), when such a file cannot
            // be written. The notes themselves have iOS's default, this same class.
            try JSONEncoder().encode(draft).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
