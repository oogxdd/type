import Foundation
import MobileWorkspace
import TypeCoreBindings

/// The encrypted relay as core offers it (`mailbox_sync`): a JSON request
/// with an `action`, answered with the relay's status. The relay holds the
/// library's changes while the desktop is away (docs/ENCRYPTED_SYNC_PEER.md).
/// `LibrarySync` decides when to use it.
@MainActor final class RelayMailbox {
    struct Status: Decodable {
        let configured: Bool
        let enabled: Bool
        let revision: UInt64
        let applied_changes: Bool
        let needs_full_sync: Bool?
        let delivered_recordings: [String]?
        let prepared_upload: RelayUpload.Prepared?
    }

    /// The delivery under way, for `cancelDelivery`.
    private var attempt: String?

    /// `status`, `configure` (with the relay's secret code), `use_relay`,
    /// `use_p2p`, `sync` or `background_sync`.
    func call(_ action: String, code: String? = nil) async throws -> Status {
        var args = ["action": action]
        args["secret_code"] = code
        let data = try JSONEncoder().encode(args)
        let json = try await mailboxSync(argsJson: String(decoding: data, as: UTF8.self))
        return try JSONDecoder().decode(Status.self, from: Data(json.utf8))
    }

    /// One relay sync. Quick recordings waiting in `RecordingOutbox` go along
    /// and leave it once the relay confirms them. In the `background` no audio
    /// is downloaded, and core may prepare the upload for iOS to finish after
    /// Type is suspended (`RelayUpload`): a big take, or a wake with time to
    /// spare. `deadline`: when the background time runs out.
    func exchange(background: Bool, deadline: ContinuousClock.Instant?) async throws -> Status {
        guard RecordingOutbox.hasPending else { return try await call(background ? "background_sync" : "sync") }
        let scope = try await RecordingOutbox.scope()
        let recordings = try RecordingOutbox.deliveries(in: scope)
        guard !recordings.isEmpty else { return try await call(background ? "background_sync" : "sync") }
        if await RelayUpload.shared.restore(scope: scope) {
            if !background { return try await call("sync") }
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
        let timeLeft = deadline.map { ContinuousClock.now.duration(to: $0) }
            ?? (background ? BackgroundSave.budget : .seconds(120))
        let parts = timeLeft.components
        guard timeLeft > .zero else { throw CancellationError() }
        let ms = max(1, parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000)
        let id = UUID().uuidString
        attempt = id
        defer { attempt = nil }
        let request = Request(attempt_id: id, expected_root: scope.root, recordings: recordings, budget_ms: UInt64(ms),
                              prepare_upload: background && RelayUpload.shared.canPrepare,
                              retry_upload: timeLeft > BackgroundSave.budget, receive_audio: !background)
        let json: String
        do {
            json = try await mailboxSync(argsJson: String(decoding: JSONEncoder().encode(request), as: UTF8.self))
        } catch {
            let message = LibrarySync.message(error)
            if message.contains("background upload limit") || message.contains("background upload header limit")
                || message.contains("Invalid Relay upload URL") {
                RelayUpload.shared.deferHTTPS()
            }
            throw error
        }
        let status = try JSONDecoder().decode(Status.self, from: Data(json.utf8))
        if let prepared = status.prepared_upload {
            try RelayUpload.shared.enqueue(prepared, scope: scope)
        }
        let ids = Set(status.delivered_recordings ?? [])
        try RecordingOutbox.finish(ids, in: scope)
        for id in ids { QuickRecordingLog.add("Relay confirmed revision \(status.revision) (\(id))") }
        SyncWake.ensureRecordingWake()
        return status
    }

    /// Core stops the delivery under way; what was not confirmed stays queued.
    func cancelDelivery() {
        guard let id = attempt else { return }
        Task {
            if let bytes = try? JSONEncoder().encode(["action": "cancel_recording_delivery", "id": id]) {
                _ = try? await mailboxSync(argsJson: String(decoding: bytes, as: UTF8.self))
            }
        }
    }
}
