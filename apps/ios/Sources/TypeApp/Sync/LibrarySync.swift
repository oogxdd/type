import Foundation
import MobileWorkspace
import Observation
import TypeCoreBindings
import TypeDomain

/// AutoSync runs either a single encrypted relay exchange (including uploads)
/// or a direct Git cycle with a separate desktop recording transfer.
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
    private var pairing: Pairing?
    private(set) var relay = false
    private(set) var relayStatusKnown = false
    private var relayConfigured = false
    var connected: Bool { relay || pairing != nil }

    struct RelayStatus: Decodable {
        let configured: Bool
        let enabled: Bool
        let revision: UInt64
        let applied_changes: Bool
        let needs_full_sync: Bool?
        let delivered_recordings: [String]?
        let prepared_upload: RelayUpload.Prepared?
    }

    private func mailbox(_ action: String, code: String? = nil) async throws -> RelayStatus {
        var args = ["action": action]
        args["secret_code"] = code
        let data = try JSONEncoder().encode(args)
        let json = try await mailboxSync(argsJson: String(decoding: data, as: UTF8.self))
        return try JSONDecoder().decode(RelayStatus.self, from: Data(json.utf8))
    }
    private(set) var desktop: String?
    /// The running sync's step as shown (each held a moment).
    private(set) var activity: SyncActivity?
    /// Notes the last cycle brought or removed.
    private(set) var updatedNotes = 0
    /// How the tunnel reached the desktop last: "direct" or "via relay".
    private(set) var route: String?
    private(set) var recordings: Recordings?
    /// While pairing runs. The first one fetches the desktop's notes, which
    /// can take minutes; its steps show like a sync's.
    private(set) var isPairing = false
    /// Why the last pairing did not finish, until the next one.
    private(set) var pairFailure: String?
    /// Runs before each cycle: a stopped take is filed first.
    @ObservationIgnored var beforeCycle: (@MainActor () async throws -> Void)?
    /// A background wake skips desktop audio and relay downloads. Relay uploads still run.
    @ObservationIgnored var skipsRecordings = false
    @ObservationIgnored var recordingDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var deliveryAttempt: String?

    @ObservationIgnored private let model: NotesModel
    @ObservationIgnored let connection: DesktopConnection
    @ObservationIgnored private var steps: SyncProgress?
    @ObservationIgnored private var cycleRunning = false
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var archive: Task<Void, Never>?
    @ObservationIgnored private var continued: ContinuedSync?
    private static let desktopKey = "pairedDesktopName"

    init(model: NotesModel, root: URL) {
        self.model = model
        connection = DesktopConnection(root: root, saves: false)
        desktop = UserDefaults.standard.string(forKey: Self.desktopKey)
        auto.enabled = { [weak self] in self?.connected == true }
        auto.perform = { [weak self] in try await self?.cycle() }
        auto.explain = { [weak self] error in await self?.explain(error) ?? Self.message(error) }
        // Synced with nothing owed: no background wake is needed any more.
        auto.onFinish = { [weak self] in
            guard let self, !auto.isOwed else { return }
            SyncWake.cancel()
        }
        model.onSave = { [weak self] in self?.auto.schedule(.edit) }
    }

    /// The pairing from the working folder's settings. A TypeCapture-style
    /// `desktop.json` from earlier builds only gives its name, once.
    func load() async {
        do {
            let status = try await mailbox("status")
            relayConfigured = status.configured
            relay = status.enabled
        } catch {
            // Never silently send to the old desktop on a relay config error.
            relayStatusKnown = false
            relay = false
            relayConfigured = false
            pairing = nil
            pairFailure = Self.message(error)
            return
        }
        pairing = try? await Self.readPairing()
        desktop = relay ? "Encrypted relay" : UserDefaults.standard.string(forKey: Self.desktopKey)
        if relay { return }
        if let legacy = connection.legacyPairing() {
            if desktop == nil, let name = legacy.name { setDesktop(name) }
            if pairing != nil { connection.forgetLegacyPairing() }
        }
        if pairing == nil { pruneAudio() }
    }

    /// What the menu and the Sync panel show.
    var info: SyncInfo {
        let steps = activity.map { activity in
            SyncInfo.Steps(titles: activity.stages.map(\.label),
                           current: activity.stages.firstIndex(of: activity.current) ?? 0,
                           fraction: activity.fraction)
        }
        let pairingSteps = isPairing
            ? steps ?? SyncInfo.Steps(titles: [SyncStage.connecting.label], current: 0, fraction: nil) : nil
        return SyncInfo(paired: connected, relay: relay, relayConfigured: relayConfigured,
                        desktopConfigured: pairing != nil, desktop: desktop, route: route,
                        state: relay && auto.state == .waiting ? "Waiting for relay" : auto.state?.label,
                        steps: isPairing ? nil : steps, pairing: pairingSteps,
                        updated: updatedNotes, lastSynced: auto.lastSynced,
                        problem: auto.state == .waiting ? auto.problem : pairFailure,
                        hint: auto.state == .waiting ? auto.hint : nil,
                        // While the steps show, their Recordings step says it.
                        recordings: steps != nil && recordings == .transferring ? nil : recordingsLine)
    }

    private var recordingsLine: String? {
        switch recordings {
        case nil: nil
        case .transferring: "Recordings: transferring"
        case .transferred(let count): count == 1 ? "1 recording transferred" : "\(count) recordings transferred"
        case .notFinished: "Recordings not finished — they retry on the next sync"
        case .notPaired: "Recordings stay on this phone: the desktop has not allowed audio transfer"
        }
    }

    func selectRelay(_ useRelay: Bool) async throws {
        guard useRelay != relay else { return }
        guard relayConfigured, pairing != nil else {
            throw CaptureFailure.message("Set up both connections before switching.")
        }
        guard !isPairing, !auto.isRunning, archive == nil else {
            throw CaptureFailure.message("Wait for the current sync or pairing to finish.")
        }
        isPairing = true
        defer { isPairing = false }
        try await activate(useRelay)
    }

    private func activate(_ useRelay: Bool) async throws {
        let scope = !useRelay ? try await RecordingOutbox.scope() : nil
        let status = try await mailbox(useRelay ? "use_relay" : "use_p2p")
        relay = status.enabled
        relayStatusKnown = true
        if let scope {
            await RelayUpload.shared.cancel(scope: scope)
            discardLocalRecordingDeliveries()
        }
        desktop = relay ? "Encrypted relay" : UserDefaults.standard.string(forKey: Self.desktopKey)
        didChangeRoute()
    }

    private func didChangeRoute() {
        pairFailure = nil
        route = nil
        recordings = nil
        updatedNotes = 0
        auto.schedule(.now)
    }

    func pair(_ link: String) async throws {
        guard !isPairing, !auto.isRunning, archive == nil else {
            throw CaptureFailure.message("Wait for the current sync or pairing to finish.")
        }
        isPairing = true
        pairFailure = nil
        defer { isPairing = false }
        let code = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if code.hasPrefix("type-peer-v1:") {
            relay = try await mailbox("configure", code: code).enabled
            relayConfigured = true
            desktop = "Encrypted relay"
            didChangeRoute()
            return
        }
        // Steps as for a sync (core reports the fetch), unless one shows its own.
        let shows = steps == nil
        if shows {
            steps = SyncProgress(at: .now, recordings: false)
            cycleRunning = true
            watch()
        }
        do {
            let result = try await connection.pair(link) { @Sendable remote, branch, fingerprint, ticket in
                try await Self.authorize(remote: remote, branch: branch, fingerprint: fingerprint, ticket: ticket)
            }
            if shows {
                cycleRunning = false
                steps?.notesSynced(at: .now)
            }
            guard let saved = try await Self.readPairing() else {
                throw CaptureFailure.message("Desktop pairing was not saved.")
            }
            pairing = saved
            if relay { try await activate(false) } else { didChangeRoute() }
            setDesktop(result.desktop)
            recordings = result.audio ? nil : .notPaired(result.audioError)
        } catch {
            if shows {
                cycleRunning = false
                steps = nil
                activity = nil
            }
            pairFailure = "Pairing did not finish: \(Self.message(error))"
            throw error
        }
    }

    /// The Sync button: the same sync auto-sync runs (joined if running).
    /// On iOS 26 it keeps going after the user leaves, recordings included,
    /// as a continued-processing task with progress (`ContinuedSync`).
    func syncNow() async throws {
        if continued == nil { continued = ContinuedSync.start(desktop: desktop) }
        let mine = continued
        do {
            try await auto.syncNow()
        } catch {
            endContinued(mine, success: false)
            throw error
        }
        guard let pass = archive else { return endContinued(mine, success: true) }
        Task {
            await pass.value
            endContinued(mine, success: true)
        }
    }

    private func endContinued(_ task: ContinuedSync?, success: Bool) {
        guard let task, task === continued else { return }
        task.finish(success: success)
        continued = nil
    }

    /// One cycle: file a stopped take, save the open note, fetch/merge/push,
    /// apply what changed. Recordings follow on their own.
    private func cycle() async throws {
        guard !isPairing else { throw CaptureFailure.message("Connection change in progress.") }
        try await beforeCycle?()
        if relay {
            let background = skipsRecordings || auto.isSuspended
            var failure: Error?
            try await model.syncing {
                auto.cycleBegins()
                do {
                    let status = try await deliverRecordings(background: background)
                    route = "Encrypted relay · revision \(status.revision)"
                    if status.needs_full_sync == true { auto.schedule(.action) }
                    if !status.applied_changes { return SyncChanges() }
                } catch {
                    // A local merge may already have landed before an upload failed.
                    failure = error
                }
                return SyncChanges(reset_required: true)
            }
            if let failure { throw failure }
            return
        }
        guard let pairing else { throw CaptureFailure.message("Pair with the desktop first.") }
        let audio = !skipsRecordings
        steps = SyncProgress(at: .now, recordings: audio)
        cycleRunning = true
        watch()
        defer { cycleRunning = false }
        do {
            let tunnel = try await connection.start(ticket: pairing.ticket, remote: pairing.remote)
            // Recordings travel over Iroh, never in Git.
            try await setMobileAudioGitExclusion(enabled: true)
            var pushError: String?
            try await model.syncing {
                auto.cycleBegins()
                let json = try await gitSyncCycle(argsJson: Self.gitArgs(tunnel.local_remote_url, pairing.branch))
                let changes = try JSONDecoder().decode(SyncChanges.self, from: Data(json.utf8))
                pushError = changes.push_error
                updatedNotes = changes.notePaths.count
                return changes
            }
            // The pull already landed and is applied; sending is what failed.
            if let pushError { throw CaptureFailure.message(pushError) }
            cycleRunning = false
            steps?.notesSynced(at: .now)
            await readRoute()
            if audio { archiveAudio(paired: tunnel.paired, pairError: tunnel.pair_error) }
        } catch {
            // "Waiting for computer" says why; no steps linger.
            steps = nil
            activity = nil
            route = nil
            throw error
        }
    }

    func discardLocalRecordingDeliveries() {
        guard relayStatusKnown, !relay else { return }
        Task {
            guard let scope = try? await RecordingOutbox.scope(), !relay,
                  let ids = try? RecordingOutbox.deliveries(in: scope).map(\.id) else { return }
            try? RecordingOutbox.finish(Set(ids), in: scope)
            SyncWake.ensureRecordingWake()
        }
    }

    private func deliverRecordings(background: Bool) async throws -> RelayStatus {
        guard RecordingOutbox.hasPending else { return try await mailbox(background ? "background_sync" : "sync") }
        let scope = try await RecordingOutbox.scope()
        let recordings = try RecordingOutbox.deliveries(in: scope)
        guard !recordings.isEmpty else { return try await mailbox(background ? "background_sync" : "sync") }
        if await RelayUpload.shared.restore(scope: scope) {
            if !background { return try await mailbox("sync") }
            throw CaptureFailure.message("Recording delivery is queued with iOS.")
        }
        struct Request: Encodable {
            let action = "deliver_recordings"
            let attempt_id: String
            let expected_root: String
            let recordings: [RecordingOutbox.Delivery]
            let budget_ms: UInt64
            let prepare_upload: Bool
            let retry_upload: Bool
            let receive_audio: Bool
        }
        let timeLeft = recordingDeadline.map { ContinuousClock.now.duration(to: $0) }
            ?? (background ? BackgroundSave.budget : .seconds(120))
        let parts = timeLeft.components
        guard timeLeft > .zero else { throw CancellationError() }
        let ms = max(1, parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000)
        let attempt = UUID().uuidString
        deliveryAttempt = attempt
        defer { deliveryAttempt = nil }
        let request = Request(attempt_id: attempt, expected_root: scope.root, recordings: recordings, budget_ms: UInt64(ms),
                              prepare_upload: background && RelayUpload.shared.canPrepare,
                              retry_upload: timeLeft > BackgroundSave.budget, receive_audio: !background)
        let json: String
        do {
            json = try await mailboxSync(argsJson: String(decoding: JSONEncoder().encode(request), as: UTF8.self))
        } catch {
            let message = Self.message(error)
            if message.contains("background upload limit") || message.contains("background upload header limit")
                || message.contains("Invalid Relay upload URL") {
                RelayUpload.shared.deferHTTPS()
            }
            throw error
        }
        let status = try JSONDecoder().decode(RelayStatus.self, from: Data(json.utf8))
        if let prepared = status.prepared_upload {
            try RelayUpload.shared.enqueue(prepared, scope: scope)
        }
        let ids = Set(status.delivered_recordings ?? [])
        try RecordingOutbox.finish(ids, in: scope)
        for id in ids { QuickRecordingLog.add("Relay confirmed revision \(status.revision) (\(id))") }
        SyncWake.ensureRecordingWake()
        return status
    }

    func cancelDelivery() {
        guard let id = deliveryAttempt else { return }
        Task {
            if let bytes = try? JSONEncoder().encode(["action": "cancel_recording_delivery", "id": id]) {
                _ = try? await mailboxSync(argsJson: String(decoding: bytes, as: UTF8.self))
            }
        }
    }

    /// Keeps `activity` current while the steps show: core's transfer
    /// progress is read about every 250 ms during the Git cycle, and held
    /// steps give way on time.
    private func watch() {
        guard watcher == nil else { return }
        watcher = Task {
            var tick = 0
            while !Task.isCancelled {
                if cycleRunning, tick % 2 == 0, let transfer = Self.readTransfer() {
                    steps?.observe(transfer, at: .now)
                }
                let next = steps?.activity(at: .now)
                if activity != next { activity = next }
                continued?.show(steps?.latest)
                guard next != nil else { break }
                tick += 1
                try? await Task.sleep(for: .milliseconds(125))
            }
            steps = nil
            watcher = nil
        }
    }

    /// Recordings after the notes, one pass at a time, with the extra time
    /// iOS gives if Type leaves meanwhile. Trouble here never fails the note
    /// sync: what did not go stays and retries next time.
    private func archiveAudio(paired: Bool, pairError: String?) {
        steps?.recordingsBegan(at: .now)
        guard archive == nil else { return }
        if recordings != .transferring, paired { recordings = .transferring }
        let time = BackgroundTime("Send recordings")
        archive = Task {
            defer {
                time.end()
                archive = nil
                steps?.recordingsEnded(at: .now)
            }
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

    /// Whether encryption has locked the notes (no background sync then).
    /// An unreadable state counts as locked.
    func isLocked() async -> Bool {
        struct Security: Decodable { let locked: Bool }
        guard let json = try? await getSecurityState(),
              let state = try? JSONDecoder().decode(Security.self, from: Data(json.utf8)) else { return true }
        return state.locked
    }

    /// A failed sync in words: the tunnel's own error when the connection is
    /// what broke, rather than Git's text about a loopback port.
    private func explain(_ error: Error) async -> String {
        let message = Self.message(error)
        guard let transport = await tunnelStatus()?.last_error, !transport.isEmpty else { return message }
        return transport
    }

    /// The path the last connection took (core re-reads it as hole punching
    /// settles); unknown says nothing.
    private func readRoute() async {
        let next: String? = switch await tunnelStatus()?.connection {
        case "direct": "direct"
        case "relay": "P2P via Iroh relay"
        default: nil
        }
        if route != next { route = next }
    }

    private struct TunnelStatus: Decodable {
        let connection: String?
        let last_error: String?
    }

    /// Core's `IrohClientStatus`; nil before the tunnel started this session.
    private func tunnelStatus() async -> TunnelStatus? {
        guard !relay, let pairing, let json = try? await irohClientStatus(remoteUrl: pairing.remote) else { return nil }
        return (try? JSONDecoder().decode(TunnelStatus?.self, from: Data(json.utf8))) ?? nil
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

    nonisolated private static func readTransfer() -> TransferProgress? {
        guard let json = try? getGitSyncProgress() else { return nil }
        return try? JSONDecoder().decode(TransferProgress.self, from: Data(json.utf8))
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
