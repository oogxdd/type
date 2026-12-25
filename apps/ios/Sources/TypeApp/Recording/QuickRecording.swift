import ActivityKit
import AVFoundation
import MobileWorkspace
import TypeCoreBindings
import UIKit

/// A take started by `RecordAudioNoteIntent` (Lock Screen, Control Center),
/// with Type in the background and maybe no window at all. It is not tied to
/// a page: it records on the app's one microphone (so an opened Type shows
/// it as Stop on the page), page changes leave it running, and Stop (the
/// Live Activity card, the page's button, or an interruption) files it into
/// Stream as its own recording note, then syncs within the background time.
///
/// Each take has its own file in Application Support/TypeSwift/Quick
/// recordings. One that could not be filed, or a journal cut off by a crash,
/// is filed with the next take or when Type next opens.
@MainActor enum QuickRecording {
    private static var folder: URL { RecordingOutbox.folder }
    /// The take while it records and until its file is closed.
    private static var take: URL?
    private static var stopping = false
    private static var filing: Task<Bool, Never>?

    static var isActive: Bool { take != nil }
    static var activePath: String? { take?.path }

    /// At launch: Stop on the card and interruptions reach a take that runs
    /// with no window open.
    static func listen() {
        QuickRecordingLog.add("Type launched (\(QuickRecordingLog.appState))")
        let center = NotificationCenter.default
        center.addObserver(forName: StopRecordingIntent.stopRequested, object: nil, queue: .main) { _ in
            // The card of an AI call is `AICall`'s.
            MainActor.assumeIsolated { if !AICall.isActive { stop() } }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let began = CaptureMicrophone.interruptionBegan(note)
            MainActor.assumeIsolated { if began, isActive { stop() } }
        }
    }

    /// The Lock Screen control: record, or stop what is recording.
    static func toggle() async throws {
        if isActive { await stop()?.value; return }
        if AICall.isActive { return QuickRecordingLog.add("Not recording during an AI call") }
        if Library.microphone.recording {
            // A take started on the page: the page files it, as on Stop.
            QuickRecordingLog.add("Stop pressed for the page's take")
            NotificationCenter.default.post(name: StopRecordingIntent.stopRequested, object: nil)
            return
        }
        if hasOrphanedCard {
            // The process that recorded under this card ended (a crash, or iOS
            // stopped Type) and the card kept counting. Whoever presses now
            // means Stop: starting a take here would put every later press
            // out of step, Record for Stop. `stop` clears the card and files
            // what the journal kept.
            QuickRecordingLog.add("Stop pressed for a take that ended with Type")
            await stop()?.value
            return
        }
        try await start()
    }

    static func start() async throws {
        QuickRecordingLog.add("Record pressed (Type \(QuickRecordingLog.appState))")
        let microphone = Library.microphone
        guard take == nil, !microphone.recording else {
            QuickRecordingLog.add("Already recording")
            return
        }
        // In the background iOS cannot ask for the microphone.
        guard AVAudioApplication.shared.recordPermission == .granted else {
            QuickRecordingLog.add("No microphone permission")
            throw CaptureFailure.message("Open Type Swift once and allow the microphone.")
        }
        let createdMS = Int64(Date().timeIntervalSince1970 * 1000)
        let url = folder.appendingPathComponent("\(createdMS)-\(UUID().uuidString).m4a")
        take = url // Before any wait: a second tap meanwhile does nothing.
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = try Library.open()
            let scope = try await RecordingOutbox.scope()
            guard take == url, !stopping else { return }
            _ = try RecordingOutbox.record(url, scope: scope, createdMS: createdMS)
            // A card left by a run that ended without Stop would keep its old timer.
            for stale in Activity<RecordingActivityAttributes>.activities {
                await stale.end(nil, dismissalPolicy: .immediate)
            }
            // The card comes first: iOS lets an audio recording intent start
            // the microphone in the background only while its card is up.
            try startCard()
            QuickRecordingLog.add("Live Activity started")
            try await microphone.start(inBackground: true) { url }
        } catch {
            QuickRecordingLog.add("Could not start: \(QuickRecordingLog.describe(error))")
            RecordingLiveActivity.end()
            if take == url { take = nil }
            throw error
        }
        // Stopped while starting (an interruption): `stop` cleared the take.
        guard take == url, microphone.recording else {
            QuickRecordingLog.add("Stopped while starting")
            if take == url { take = nil } else if microphone.recording { microphone.stop(encode: false) }
            RecordingLiveActivity.end()
            return
        }
        QuickRecordingLog.add("Recording")
    }

    /// A recording card (not a call's) up while this process records nothing.
    private static var hasOrphanedCard: Bool {
        take == nil && !Library.microphone.recording && Activity<RecordingActivityAttributes>.activities.contains {
            $0.attributes.call != true && ($0.activityState == .active || $0.activityState == .stale)
        }
    }

    /// The recording card, with the reason when iOS refuses it.
    private static func startCard() throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            throw CaptureFailure.message("Live Activities are off for Type Swift in iOS Settings.")
        }
        let content = ActivityContent(state: RecordingActivityAttributes.ContentState(started: .now), staleDate: nil)
        _ = try Activity.request(attributes: RecordingActivityAttributes(title: "Type"), content: content, pushType: nil)
    }

    /// With no take, a Stop came from a card left by a run that ended
    /// without one: it goes, and what that run recorded is filed.
    @discardableResult static func stop() -> Task<Void, Never>? {
        guard let destination = take else {
            if !Library.microphone.recording {
                QuickRecordingLog.add("Stop with nothing recording")
                RecordingLiveActivity.end()
                SyncWake.ensureRecordingWake()
                fileLeftovers()
            }
            return nil
        }
        guard !stopping else { return nil }
        stopping = true
        let id = (try? RecordingOutbox.entry(for: destination))?.id ?? "unknown"
        QuickRecordingLog.add("Stop (\(id))")
        let deadline = ContinuousClock.now.advanced(by: BackgroundSave.budget)
        let grace = BackgroundGrace("File quick recording") {
            if let library = try? Library.open() { library.sync.cancelDelivery() }
        }
        let closed = Library.microphone.stop(encode: false)
        return Task {
            await closed?.value
            RecordingLiveActivity.end()
            take = nil
            stopping = false
            SyncWake.ensureRecordingWake()
            QuickRecordingLog.add("PCM closed (\(id))")
            let local = filePending(only: destination)
            Task {
                defer { grace.end() }
                if await local.value, let library = try? Library.open() {
                    await sync(library.sync, deadline: deadline)
                }
            }
        }
    }

    static func fileLeftovers() {
        let local = filePending()
        Task {
            if await local.value, let library = try? Library.open() {
                await sync(library.sync)
            }
        }
    }

    /// Wait for disk work only. The next Stop can file while a sync is running.
    @discardableResult static func filePending(only destination: URL? = nil) -> Task<Bool, Never> {
        let previous = filing
        let pass = Task {
            _ = await previous?.value
            return await fileAll(only: destination)
        }
        filing = pass
        return pass
    }

    private static func fileAll(only destination: URL?) async -> Bool {
        let pending = destination.map { [$0] } ?? (try? RecordingOutbox.destinations()) ?? []
        guard !pending.isEmpty,
              let library = try? Library.open(), let scope = try? await RecordingOutbox.scope() else { return false }
        var ready = false
        for url in pending where url.path != activePath {
            do {
                let createdMS = Int64(url.deletingPathExtension().lastPathComponent)
                    ?? Int64(Date().timeIntervalSince1970 * 1000)
                var entry = try RecordingOutbox.entry(for: url)
                    ?? RecordingOutbox.record(url, scope: scope, createdMS: createdMS)
                guard entry.matches(scope) else { continue }
                if entry.delivery != nil {
                    ready = true
                    continue
                }
                guard try await RecordingJournal.finalizePending(at: url) else {
                    try RecordingOutbox.remove(url)
                    continue
                }
                struct Capture: Encodable {
                    let id: String
                    let created_ms: Int64
                    let expected_root: String
                }
                struct Options: Encodable { let quick_capture: Capture }
                struct Saved: Decodable { let note_path: String; let audio_path: String }
                let capture = Capture(id: entry.id, created_ms: entry.createdMS, expected_root: scope.root)
                let options = try JSONEncoder().encode(Options(quick_capture: capture))
                let saved = try await saveAudioRecordingFromFile(
                    sourcePath: url.path, argsJson: String(decoding: options, as: UTF8.self)
                )
                let paths = try JSONDecoder().decode(Saved.self, from: Data(saved.utf8))
                entry.delivery = .init(id: entry.id, note_path: paths.note_path, audio_path: paths.audio_path)
                try RecordingOutbox.save(entry, for: url)
                try? FileManager.default.removeItem(at: url)
                ready = true
                QuickRecordingLog.add("Filed into Stream (\(entry.id))")
                library.model.noteChanged(paths.note_path)
                library.transcription.recordingSaved(paths.note_path)
            } catch {
                let error = error as NSError
                QuickRecordingLog.add("Quick recording still pending [\(error.domain) \(error.code)]")
            }
        }
        return ready
    }

    /// A new note (a take, an AI call's transcript) goes to the desktop now if Type is in the background, as
    /// when it leaves the foreground: timers do not run while it is suspended.
    static func sync(_ sync: LibrarySync, deadline: ContinuousClock.Instant? = nil) async {
        if !sync.connected { await sync.load() }
        sync.discardLocalRecordingDeliveries()
        sync.auto.scheduleQuickRecording(relay: sync.relay)
        guard UIApplication.shared.applicationState != .active else { return }
        let deadline = deadline ?? ContinuousClock.now.advanced(by: BackgroundSave.budget)
        guard ContinuousClock.now < deadline else { return }
        sync.recordingDeadline = deadline
        defer { sync.recordingDeadline = nil }
        sync.auto.suspend() // Resumed when Type comes to the foreground.
        SyncWake.update(sync)
        if sync.relay { QuickRecordingLog.add("Trying encrypted relay") }
        let work = Task { await sync.auto.syncBeforeSuspend() }
        await BackgroundSave.wait(for: work, within: ContinuousClock.now.duration(to: deadline))
        if ContinuousClock.now >= deadline { sync.cancelDelivery() }
        SyncWake.update(sync)
        if sync.relay {
            QuickRecordingLog.add(sync.auto.isOwed ? "Relay upload pending" : "Relay sync complete")
        }
    }
}
