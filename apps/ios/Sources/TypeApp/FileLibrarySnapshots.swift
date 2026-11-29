import Foundation
import TypeDomain
import TypeCoreBindings

/// The list as last read, in Caches (iOS may purge it; the next read writes
/// it again, and it stays out of backups). It holds titles and second
/// lines, so an encrypted library keeps none: AGENTS.md forbids plaintext
/// previews of encrypted bodies.
actor FileLibrarySnapshots: LibrarySnapshotStore {
    private let url: URL

    init(url: URL) { self.url = url }

    func load() async -> LibrarySnapshot? {
        guard await Self.mayKeepTitles() else { remove(); return nil }
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(LibrarySnapshot.self, from: data),
              snapshot.format == LibrarySnapshot.format else { return nil }
        return snapshot
    }

    func store(_ snapshot: LibrarySnapshot) async {
        guard await Self.mayKeepTitles() else { remove(); return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            // As the draft file: Type writes it with the device locked too.
            try JSONEncoder().encode(snapshot)
                .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // A list that cannot be kept is read in full next launch.
            remove()
        }
    }

    private func remove() { try? FileManager.default.removeItem(at: url) }

    /// Unencrypted notes only. An unreadable state counts as encrypted.
    private static func mayKeepTitles() async -> Bool {
        struct Security: Decodable { let encryption_enabled: Bool }
        guard let json = try? await getSecurityState(),
              let state = try? JSONDecoder().decode(Security.self, from: Data(json.utf8)) else { return false }
        return !state.encryption_enabled
    }
}
