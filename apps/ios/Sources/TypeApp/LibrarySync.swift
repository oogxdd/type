import Foundation
import MobileWorkspace
import Observation
import TypeCoreBindings
import TypeDomain

/// Syncs the working folder with the paired desktop: notes through Rust's
/// Git cycle over the Iroh tunnel, then recordings as a separate best-effort
/// transfer. The pairing lives in the working folder's settings (as in
/// React Native); `AutoSync` decides when to run.
@MainActor @Observable final class LibrarySync {
    struct Pairing: Equatable {
        let remote: String
        let ticket: String
        let branch: String
    }

    enum Recordings: Equatable {
        case transferring, transferred(Int), notFinished(String?), notPaired(String?)
    }

    let auto = AutoSync()
    private(set) var pairing: Pairing?
    private(set) var desktop: String?
    private(set) var progress: String?
    private(set) var recordings: Recordings?
    /// Runs before each cycle: a stopped take is filed first.
    @ObservationIgnored var beforeCycle: (@MainActor () async throws -> Void)?

    @ObservationIgnored private let model: NotesModel
    @ObservationIgnored let connection: DesktopConnection
    @ObservationIgnored private var archiving = false
    private static let desktopKey = "pairedDesktopName"

    init(model: NotesModel, root: URL) {
        self.model = model
        connection = DesktopConnection(root: root, saves: false)
        desktop = UserDefaults.standard.string(forKey: Self.desktopKey)
        auto.enabled = { [weak self] in self?.pairing != nil }
        auto.perform = { [weak self] in try await self?.cycle() }
        auto.explain = { [weak self] error in await self?.explain(error) ?? Self.message(error) }
        model.onSave = { [weak self] in self?.auto.schedule(.edit) }
    }

    /// The pairing from the working folder's settings. A TypeCapture-style
    /// `desktop.json` from earlier builds only gives its name, once.
    func load() async {
        pairing = try? await Self.readPairing()
        if let legacy = connection.legacyPairing() {
            if desktop == nil, let name = legacy.name { setDesktop(name) }
            if pairing != nil { connection.forgetLegacyPairing() }
        }
        if pairing == nil { pruneAudio() }
    }

    /// What the menu and the Sync panel show.
    var info: SyncInfo {
        SyncInfo(paired: pairing != nil, desktop: desktop, state: auto.state?.label, progress: progress,
                 lastSynced: auto.lastSynced, problem: auto.state == .waiting ? auto.problem : nil,
                 hint: auto.state == .waiting ? auto.hint : nil, recordings: recordingsLine)
    }

    private var recordingsLine: String? {
        switch recordings {
        case nil: nil
        case .transferring: "Recordings: transferring — keep Type open"
        case .transferred(let count): count == 1 ? "1 recording transferred" : "\(count) recordings transferred"
        case .notFinished: "Recordings not finished — they retry on the next sync"
        case .notPaired: "Recordings stay on this phone: the desktop has not allowed audio transfer"
        }
    }

    func pair(_ link: String) async throws {
        let result = try await connection.pair(link) { @Sendable remote, branch, fingerprint, ticket in
            try await Self.authorize(remote: remote, branch: branch, fingerprint: fingerprint, ticket: ticket)
        }
        setDesktop(result.desktop)
        pairing = try await Self.readPairing()
        recordings = result.audio ? nil : .notPaired(result.audioError)
        auto.schedule(.now)
    }

    /// One cycle: file a stopped take, save the open note, fetch/merge/push,
    /// apply what changed. Recordings follow on their own.
    private func cycle() async throws {
        guard let pairing else { throw CaptureFailure.message("Pair with the desktop first.") }
        try await beforeCycle?()
        let tunnel = try await connection.start(ticket: pairing.ticket, remote: pairing.remote)
        // Recordings travel over Iroh, never in Git.
        try await setMobileAudioGitExclusion(enabled: true)
        let poll = Task { [weak self] in
            while !Task.isCancelled {
                let next = Self.readProgress()
                if self?.progress != next { self?.progress = next }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { poll.cancel(); progress = nil }
        var pushError: String?
        try await model.syncing {
            auto.cycleBegins()
            let json = try await gitSyncCycle(argsJson: Self.gitArgs(tunnel.local_remote_url, pairing.branch))
            let changes = try JSONDecoder().decode(SyncChanges.self, from: Data(json.utf8))
            pushError = changes.push_error
            return changes
        }
        // The pull already landed and is applied; sending is what failed.
        if let pushError { throw CaptureFailure.message(pushError) }
        archiveAudio(paired: tunnel.paired, pairError: tunnel.pair_error)
    }

    /// Recordings after the notes, one pass at a time. Trouble here never
    /// fails the note sync: what did not go stays and retries next time.
    private func archiveAudio(paired: Bool, pairError: String?) {
        guard !archiving else { return }
        archiving = true
        if recordings != .transferring, paired { recordings = .transferring }
        Task {
            defer { archiving = false }
            struct Archive: Decodable { let uploaded: Int; let skipped: Int; let failed: Int; let error: String? }
            do {
                let result = try JSONDecoder().decode(Archive.self, from: Data(try await archiveMobileAudioWithIroh().utf8))
                recordings = result.failed > 0 ? .notFinished(result.error)
                    : result.skipped > 0 ? .notPaired(result.error ?? pairError)
                    : result.uploaded > 0 ? .transferred(result.uploaded) : nil
            } catch {
                recordings = .notFinished(Self.message(error))
            }
            pruneAudio()
        }
    }

    /// Drop week-old recordings the desktop has confirmed (core decides).
    private func pruneAudio() {
        Task { _ = try? await pruneMobileAudioCache() }
    }

    /// A failed sync in words: the tunnel's own error when the connection is
    /// what broke, rather than Git's text about a loopback port.
    private func explain(_ error: Error) async -> String {
        let message = Self.message(error)
        guard let pairing else { return message }
        struct Status: Decodable { let last_error: String? }
        guard let json = try? await irohClientStatus(remoteUrl: pairing.remote),
              let status = try? JSONDecoder().decode(Status?.self, from: Data(json.utf8)),
              let transport = status.last_error, !transport.isEmpty else { return message }
        return transport
    }

    private func setDesktop(_ name: String) {
        desktop = name
        UserDefaults.standard.set(name, forKey: Self.desktopKey)
    }

    /// Register this phone's SSH key with the desktop and save the pairing
    /// in the working folder's settings.
    nonisolated private static func authorize(remote: String, branch: String, fingerprint: String?, ticket: String) async throws {
        guard var url = URLComponents(string: remote), let host = url.host, let fingerprint, !fingerprint.isEmpty else {
            throw CaptureFailure.message("Copy a fresh pairing link with the desktop SSH fingerprint.")
        }
        if try await getSshPublicKey() == nil { _ = try await generateSshKey() }
        url.user = nil
        url.password = nil
        guard let durable = url.string else { throw CaptureFailure.message("Invalid desktop address.") }
        try await updateSettings { settings in
            settings["git_trusted_ssh_host"] = host
            settings["git_trusted_ssh_host_key_sha256"] = fingerprint
            settings["git_remote_url"] = durable
            settings["git_iroh_ticket"] = ticket
            settings["git_branch"] = branch
        }
        try await setMobileAudioGitExclusion(enabled: true)
        // First SSH auth registers this device's key. Replace the temporary
        // pairing user in origin with the durable URL after that succeeds.
        for address in [remote, durable] {
            _ = try await connectGitRepo(argsJson: gitArgs(address, branch))
        }
    }

    // MARK: Core

    nonisolated static func message(_ error: Error) -> String {
        if case CoreError.Failure(let message) = error { return message }
        return error.localizedDescription
    }

    nonisolated private static func readProgress() -> String? {
        struct Progress: Decodable { let phase: String; let objects_done: Int; let objects_total: Int }
        guard let json = try? getGitSyncProgress(),
              let progress = try? JSONDecoder().decode(Progress.self, from: Data(json.utf8)) else { return nil }
        let count = progress.objects_total > 0 ? " \(progress.objects_done) of \(progress.objects_total)" : ""
        switch progress.phase {
        case "receiving": return "Receiving\(count)"
        case "indexing": return "Indexing\(count)"
        case "pushing": return "Sending\(count)"
        default: return nil
        }
    }

    nonisolated private static func activeSettings() async throws -> (id: String, settings: [String: Any]) {
        let snapshot = try await getProfiles()
        guard let object = try JSONSerialization.jsonObject(with: Data(snapshot.utf8)) as? [String: Any],
              let id = object["active_profile_id"] as? String,
              let profiles = object["profiles"] as? [[String: Any]],
              let settings = profiles.first(where: { $0["id"] as? String == id })?["settings"] as? [String: Any] else {
            throw CaptureFailure.message("Could not read working folder settings.")
        }
        return (id, settings)
    }

    nonisolated private static func updateSettings(_ change: @Sendable (inout [String: Any]) -> Void) async throws {
        var (id, settings) = try await activeSettings()
        change(&settings)
        let data = try JSONSerialization.data(withJSONObject: ["profile_id": id, "settings": settings])
        _ = try await updateProfileSettings(argsJson: String(decoding: data, as: UTF8.self))
    }

    nonisolated private static func readPairing() async throws -> Pairing? {
        let settings = try await activeSettings().settings
        guard let remote = settings["git_remote_url"] as? String, !remote.isEmpty,
              let ticket = settings["git_iroh_ticket"] as? String, !ticket.isEmpty else { return nil }
        let branch = (settings["git_branch"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "main"
        return Pairing(remote: remote, ticket: ticket, branch: branch)
    }

    nonisolated private static func gitArgs(_ remote: String, _ branch: String) throws -> String {
        String(decoding: try JSONEncoder().encode(["remote_url": remote, "branch": branch]), as: UTF8.self)
    }
}
