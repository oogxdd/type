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
    private static var folder: URL { Library.root.appendingPathComponent("Quick recordings") }
    /// The take while it records and until its file is closed.
    private static var take: URL?
    private static var stopping = false
    private static var filing: Task<Void, Never>?

    static var isActive: Bool { take != nil }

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
        if isActive { return stop() }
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
            return stop()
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
        let url = folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000)).m4a")
        take = url // Before any wait: a second tap meanwhile does nothing.
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
            if take == url { take = nil } else if microphone.recording { microphone.stop() }
            RecordingLiveActivity.end()
            return
        }
        QuickRecordingLog.add("Recording")
        fileLeftovers()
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
    static func stop() {
        guard take != nil else {
            if !Library.microphone.recording {
                QuickRecordingLog.add("Stop with nothing recording")
                RecordingLiveActivity.end()
                fileLeftovers()
            }
            return
        }
        guard !stopping else { return }
        stopping = true
        QuickRecordingLog.add("Stop")
        let grace = BackgroundGrace("File quick recording")
        let closed = Library.microphone.stop()
        RecordingLiveActivity.end()
        Task {
            defer { grace.end() }
            await closed?.value
            take = nil
            stopping = false
            await fileLeftovers().value
        }
    }

    /// Queued after any pass still running, so a take closed meanwhile is seen.
    @discardableResult static func fileLeftovers() -> Task<Void, Never> {
        let previous = filing
        let pass = Task {
            await previous?.value
            await fileAll()
        }
        filing = pass
        return pass
    }

    private static func fileAll() async {
        let files = FileManager.default
        let active = take?.path
        func listed(_ suffix: String) -> [URL] {
            ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(suffix) }.sorted()
                .map { folder.appendingPathComponent($0) }.filter { $0.path != active }
        }
        // Journals of takes that never closed (crash, force quit, dead battery).
        for journal in listed(".m4a.caf") {
            let destination = journal.deletingPathExtension()
            guard destination.path != active else { continue }
            QuickRecordingLog.add(await RecordingJournal.recover(at: destination)
                ? "Recovered a take that ended with Type"
                : "A take that ended with Type held no audio")
        }
        let takes = listed(".m4a")
        guard !takes.isEmpty, let library = try? Library.open() else { return }
        let options = #"{"mime_type":"audio/mp4","folder_path":"_system/stream"}"#
        struct Saved: Decodable { let note_path: String }
        var filed = false
        for url in takes {
            let saved: String
            do { saved = try await saveAudioRecordingFromFile(sourcePath: url.path, argsJson: options) } catch {
                QuickRecordingLog.add("Could not file a take: \(QuickRecordingLog.describe(error))")
                continue
            }
            guard let note = try? JSONDecoder().decode(Saved.self, from: Data(saved.utf8)) else { continue }
            QuickRecordingLog.add("Filed into Stream")
            try? files.removeItem(at: url)
            library.model.noteChanged(note.note_path)
            library.transcription.recordingSaved(note.note_path)
            filed = true
        }
        if filed { await sync(library.sync) }
    }

    /// A new note (a take, an AI call's transcript) goes to the desktop now if Type is in the background, as
    /// when it leaves the foreground: timers do not run while it is suspended.
    static func sync(_ sync: LibrarySync) async {
        if sync.pairing == nil { await sync.load() }
        sync.auto.schedule(.action)
        guard UIApplication.shared.applicationState == .background else { return }
        sync.auto.suspend() // Resumed when Type comes to the foreground.
        SyncWake.update(sync)
        let work = Task { await sync.auto.syncBeforeSuspend() }
        await BackgroundSave.wait(for: work, within: BackgroundSave.budget)
        SyncWake.update(sync)
    }
}
