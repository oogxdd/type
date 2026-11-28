import Foundation
import MobileWorkspace
import Observation
import TypeCoreBindings
import TypeDomain
import UIKit

/// Recordings transcribed on this phone through AssemblyAI, when the working
/// folder says so (docs/IOS_TRANSCRIPTION.md). Stop queues the new recording
/// at once inside background time, so its upload and submission finish even
/// if the app is closed right away. Core keeps the transcript id in the note;
/// `resumeTranscriptions()` fetches whatever is still owed. Core writes the
/// transcript into the note; this refreshes the note and schedules a sync.
/// Automatic work never raises an alert.
@MainActor @Observable final class LibraryTranscription {
    /// A recording that is not transcribed yet, for Settings.
    struct Recording: Identifiable, Equatable {
        let path: String
        let status: String
        let error: String?
        let updated: Date?
        let hasAudio: Bool
        var id: String { path }
    }

    private(set) var setup = TranscriptionSetup(mode: nil, hasKey: false)
    /// Newest first; read while Settings shows them.
    private(set) var waiting: [Recording] = []
    /// The last failure to queue or save, shown quietly in Settings.
    private(set) var problem: String?

    @ObservationIgnored private let model: NotesModel
    @ObservationIgnored private let sync: LibrarySync
    /// Recordings queued by this run, until they settle.
    @ObservationIgnored private var followed: Set<String> = []
    @ObservationIgnored private var follower: Task<Void, Never>?
    /// Left by core to resume (network trouble); queued again on the next resume.
    @ObservationIgnored private var owed: Set<String> = []
    /// The first resume of a run scans every recording; later ones only `owed`.
    @ObservationIgnored private var scanned = false
    @ObservationIgnored private var listing = false
    @ObservationIgnored private let time = TranscriptionTime()

    init(model: NotesModel, sync: LibrarySync) {
        self.model = model
        self.sync = sync
    }

    /// The folder's mode and whether this phone has a key: reads the
    /// settings files, nothing else.
    func load() async {
        if let setup = try? await Self.readSetup() { self.setup = setup }
    }

    // MARK: Stop

    /// A recording note was just saved. Background time is taken before
    /// anything else: the owner often closes the app right after Stop.
    func recordingSaved(_ path: String) {
        time.hold()
        Task {
            defer { time.release() }
            await load()
            guard setup.transcribesHere else { return }
            await queue(path)
        }
    }

    // MARK: Entry point

    /// Launch, return to the foreground, and the background refresh handler
    /// call this. It queues what this phone still owes AssemblyAI (a
    /// submitted job is polled, not uploaded again), waits while that runs,
    /// then refreshes the notes and schedules a sync. The first call of a run
    /// scans every recording; later calls only the ones left to resume.
    /// Returns when the queue is idle; a caller about to be suspended can stop
    /// waiting, since the work goes on (or freezes and resumes) by itself.
    func resumeTranscriptions() async {
        await load()
        guard setup.transcribesHere else { return }
        // A job from before a suspension settles first (its request may fail now).
        if let follower { await follower.value }
        if !scanned {
            scanned = true
            await queue(nil)
        } else {
            for path in owed {
                if await Self.unfinished(path) { await queue(path) } else { owed.remove(path) }
            }
        }
        if let follower { await follower.value }
    }

    /// Settings: queue one recording again, whatever happened to it.
    func retry(_ path: String) {
        time.hold()
        Task {
            defer { time.release() }
            await queue(path)
        }
    }

    // MARK: Settings

    func setMode(_ mode: TranscriptionMode) async {
        do {
            let raw = mode.rawValue
            try await Self.updateProfile { settings, _ in settings["transcription_mode"] = raw }
            setup.mode = mode
            problem = nil
            // The desktop follows the folder's choice after the next sync.
            sync.auto.schedule(.action)
            pickUpWaiting()
        } catch { problem = LibrarySync.message(error) }
    }

    /// Stored in this device's app config (never in the synced folder).
    func saveKey(_ key: String) async {
        do {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            try await Self.updateProfile { _, config in config?["assemblyai_api_key"] = trimmed }
            setup.hasKey = !trimmed.isEmpty
            problem = nil
            pickUpWaiting()
        } catch { problem = LibrarySync.message(error) }
    }

    /// Recordings that are not transcribed yet, while Settings shows them.
    func showRecordings(_ visible: Bool) async {
        listing = visible
        guard visible else { return }
        struct List: Decodable {
            struct Item: Decodable {
                let note_path: String
                let status: String
                let error: String?
                let updated_ms: Int64?
                let audio_path: String?
            }
            let recordings: [Item]
        }
        guard let json = try? await listRecordings(),
              let list = try? JSONDecoder().decode(List.self, from: Data(json.utf8)) else { return }
        waiting = list.recordings.filter { $0.status != "completed" }.prefix(20).map {
            Recording(path: $0.note_path, status: $0.status, error: $0.error,
                      updated: $0.updated_ms.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                      hasAudio: $0.audio_path != nil)
        }
    }

    /// The phone was just set up to transcribe: recordings already waiting go
    /// too. Settings does not wait for them.
    private func pickUpWaiting() {
        guard setup.transcribesHere else { return }
        scanned = false
        Task { await resumeTranscriptions() }
    }

    // MARK: Queue

    /// Queue one recording (`path`) or every waiting one (`nil`) as a phone
    /// job, then follow what was queued.
    private func queue(_ path: String?) async {
        struct Args: Encodable { let resumable = true; let note_path: String? }
        struct Result: Decodable { let queued_paths: [String]? }
        do {
            let args = String(decoding: try JSONEncoder().encode(Args(note_path: path)), as: UTF8.self)
            let json = try await queueRecordingTranscriptions(argsJson: args)
            let result = try JSONDecoder().decode(Result.self, from: Data(json.utf8))
            owed.subtract(result.queued_paths ?? [])
            follow(result.queued_paths ?? path.map { [$0] } ?? [])
            problem = nil
        } catch { problem = LibrarySync.message(error) }
    }

    /// Watch queued recordings until they settle (cheap: one note's
    /// frontmatter each), holding background time, then let the notes and
    /// the desktop know.
    private func follow(_ paths: [String]) {
        followed.formUnion(paths)
        guard follower == nil, !followed.isEmpty else { return }
        time.hold()
        follower = Task {
            var changed: Set<String> = []
            while !followed.isEmpty {
                try? await Task.sleep(for: .seconds(2))
                for path in followed {
                    let state = await Self.state(path)
                    guard state.map({ TranscriptionSetup.settled(status: $0.status, error: $0.error) }) ?? true else { continue }
                    followed.remove(path)
                    changed.insert(path)
                    // An error on an unfinished status: core left it to resume.
                    if let state, state.status != "completed", state.status != "failed", state.error != nil {
                        owed.insert(path)
                    } else { owed.remove(path) }
                }
            }
            follower = nil
            await landed(changed)
            time.release()
        }
    }

    /// Core rewrote these notes (a status, or the transcript in the body).
    private func landed(_ paths: Set<String>) async {
        guard !paths.isEmpty else { return }
        await model.reloaded(paths.sorted())
        if listing { await showRecordings(true) }
        sync.auto.schedule(.action)
        // Closed already: send it within the time that is left.
        if UIApplication.shared.applicationState == .background { await sync.auto.syncBeforeSuspend() }
    }

    // MARK: Core

    private struct NoteState: Decodable { let transcription_status: String?; let transcription_error: String?
        var status: String { transcription_status ?? "pending" }
        var error: String? { transcription_error }
    }

    /// `nil` when the note is gone.
    nonisolated private static func state(_ path: String) async -> NoteState? {
        guard let json = try? await getNoteMeta(path: path) else { return nil }
        return try? JSONDecoder().decode(NoteState.self, from: Data(json.utf8))
    }

    /// Still owed: neither transcribed nor failed (a sync may have finished it).
    nonisolated private static func unfinished(_ path: String) async -> Bool {
        guard let state = await state(path) else { return false }
        return state.status != "completed" && state.status != "failed"
    }

    /// The working folder's mode and whether the app config holds a key.
    nonisolated private static func readSetup() async throws -> TranscriptionSetup {
        struct Snapshot: Decodable {
            struct Profile: Decodable {
                struct Settings: Decodable { let transcription_mode: String? }
                let id: String
                let settings: Settings
            }
            struct Config: Decodable { let assemblyai_api_key: String? }
            let active_profile_id: String
            let profiles: [Profile]
            let app_config: Config
        }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(try await getProfiles().utf8))
        let mode = snapshot.profiles.first { $0.id == snapshot.active_profile_id }?.settings.transcription_mode
        let key = snapshot.app_config.assemblyai_api_key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return TranscriptionSetup(settingsMode: mode, hasKey: !key.isEmpty)
    }

    /// Change the working folder's settings (synced) or, when `config` is
    /// written, this device's app config (never synced). Every other field is
    /// sent back as core gave it.
    nonisolated private static func updateProfile(
        _ change: @Sendable (inout [String: Any], inout [String: Any]?) -> Void
    ) async throws {
        let snapshot = try await getProfiles()
        guard let object = try JSONSerialization.jsonObject(with: Data(snapshot.utf8)) as? [String: Any],
              let id = object["active_profile_id"] as? String,
              let profiles = object["profiles"] as? [[String: Any]],
              var settings = profiles.first(where: { $0["id"] as? String == id })?["settings"] as? [String: Any],
              let original = object["app_config"] as? [String: Any] else {
            throw CaptureFailure.message("Could not read working folder settings.")
        }
        var config: [String: Any]? = original
        let before = settings
        change(&settings, &config)
        if let config, !NSDictionary(dictionary: config).isEqual(to: original) {
            let data = try JSONSerialization.data(withJSONObject: ["config": config])
            _ = try await updateAppConfig(argsJson: String(decoding: data, as: UTF8.self))
        }
        if !NSDictionary(dictionary: settings).isEqual(to: before) {
            let data = try JSONSerialization.data(withJSONObject: ["profile_id": id, "settings": settings])
            _ = try await updateProfileSettings(argsJson: String(decoding: data, as: UTF8.self))
        }
    }
}

/// One background task shared by everything that holds it; it ends when
/// the last holder lets go, or when iOS says the time is up (the work then
/// freezes and resumes on the next launch or foreground).
@MainActor private final class TranscriptionTime {
    private var token = UIBackgroundTaskIdentifier.invalid
    private var holders = 0

    func hold() {
        holders += 1
        guard token == .invalid else { return }
        token = UIApplication.shared.beginBackgroundTask(withName: "Transcribe recording") { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func release() {
        holders = max(0, holders - 1)
        if holders == 0 { end() }
    }

    private func end() {
        guard token != .invalid else { return }
        UIApplication.shared.endBackgroundTask(token)
        token = .invalid
    }
}
