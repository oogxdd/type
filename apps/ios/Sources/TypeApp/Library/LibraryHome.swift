import AVFoundation
import MobileWorkspace
import SwiftUI
import TypeCoreBindings
import TypeDomain

struct LibraryHome: View {
    private struct RecordingSource: Equatable {
        let notePath: String
        let audioPath: String
    }

    @Bindable var model: NotesModel
    let sync: LibrarySync
    let transcription: LibraryTranscription
    let root: URL
    @Binding var invitation: URL?
    @Environment(\.scenePhase) private var phase
    @State private var menu = false
    @State private var pageID = UUID()
    @State private var busy = false
    @State private var loaded = false
    /// Shared with a take started from the Lock Screen (`QuickRecording`).
    private var microphone: CaptureMicrophone { Library.microphone }
    @State private var startingRecording = false
    @State private var hasAudio = false
    @State private var savedAudio: (source: RecordingSource, url: URL?, error: String?)?
    /// A saved note opened from the list or by browsing.
    @State private var browsed = false
    @State private var importing: Task<Void, Error>?
    @State private var message: String?
    @State private var discard = false
    @State private var replace = false
    private var recordingURL: URL { root.appendingPathComponent("pending-recording.m4a") }

    private var recordingSource: RecordingSource? {
        guard let notePath = model.openPath,
              let audioPath = model.summaries[notePath]?.meta?.recording_audio_path else { return nil }
        return RecordingSource(notePath: notePath, audioPath: audioPath)
    }

    var body: some View {
        let source = recordingSource
        let resolved = savedAudio?.source == source ? savedAudio : nil
        PaperWorkspace(text: Binding(get: { model.draft?.body ?? "" }, set: { model.edit($0) }),
                       menuOpen: $menu, invitation: $invitation, pageID: pageID, editable: loaded && !busy && !model.isBusy,
                       microphone: microphone, attached: hasAudio, connection: sync.connection,
                       newPage: {
                           guard !busy else { return false }
                           busy = true
                           defer { busy = false }
                           do {
                               try await leavePage(refreshLibrary: false)
                               startPage()
                               sync.auto.finishEdits()
                               // The list catches up after the new page is up.
                               Task { await model.updateTouched() }
                               return true
                           }
                           catch { message = error.localizedDescription; return false }
                       },
                       mic: microphoneTapped,
                       sync: { try await sync.syncNow() },
                       pair: pairDesktop,
                       previousPage: { await browse(forward: false) },
                       hasPrevious: loaded && neighbor(forward: false) != nil,
                       nextPage: { await browse(forward: true) },
                       hasNext: loaded && neighbor(forward: true) != nil,
                       audio: hasAudio ? recordingURL : resolved?.url,
                       audioUnavailable: hasAudio ? nil : resolved?.error,
                       viewing: browsed || (!hasAudio && source != nil), date: noteDate,
                       notes: streamNotes, openNote: openListed,
                       folders: folderLibrary, libraryRevision: model.revision,
                       syncInfo: { sync.info }, selectRelay: sync.selectRelay) {
            if let error = model.error {
                Text(error).font(.footnote).foregroundStyle(.red)
                if let draft = model.draft {
                    if model.incoming != nil {
                        // Both versions are kept until the user picks one.
                        HStack {
                            Button("Keep mine") { perform { await model.keepMine() } }
                            Button("Take theirs") { replace = true }
                            ShareLink("Export", item: draft.body)
                        }.padding(.vertical, 8)
                    } else {
                        HStack {
                            Button("Retry save") { perform { _ = await model.flush() } }
                            ShareLink("Export", item: draft.body)
                            Button("Discard", role: .destructive) { discard = true }
                        }.padding(.vertical, 8)
                    }
                }
            }
        }
        .environment(\.settingsSections, AnyView(Group {
            AppIconSettingsSection()
            TranscriptionSettingsSection(transcription: transcription)
            QuickRecordingSettingsSection()
            AICallSettingsSection()
        }))
        .environment(\.libraryLoading, model.tree == nil && model.error == nil)
        .task(id: source) {
            guard let source else {
                savedAudio = nil
                return
            }
            do {
                let path = try await getRecordingPlaybackPath(path: source.audioPath)
                try Task.checkCancellation()
                savedAudio = (source, URL(fileURLWithPath: path), nil)
            } catch {
                guard !Task.isCancelled else { return }
                savedAudio = (source, nil, LibrarySync.message(error))
            }
        }
        .task {
            // The page and the menu work before the library is read: a big
            // one takes seconds, and the lists fill when it is.
            model.restore()
            // The list as last read shows in a moment; the read then only
            // reads the notes changed since.
            let list = Task { await model.restoreList() }
            if model.draft == nil { startPage() }
            // A take cut off by a crash, force quit or dead battery is
            // encoded now and imported with the next Stop, page change or sync.
            // Unless a take started from the Lock Screen is still recording,
            // or is starting: a background launch for the intent can mount
            // this view while the microphone opens under the new card, and
            // iOS needs that card up while an audio recording intent records.
            if !microphone.recording, !AICall.isActive, !QuickRecording.isActive { RecordingLiveActivity.end() }
            QuickRecording.fileLeftovers()
            await RecordingJournal.recover(at: recordingURL)
            hasAudio = FileManager.default.fileExists(atPath: recordingURL.path)
            loaded = true
            sync.beforeCycle = {
                // A take being recorded stays out of this sync; a stopped one
                // is filed first so its note goes along.
                guard !startingRecording, !microphone.recording else { return }
                try await finishAudio(scheduleSync: false).value
            }
            await list.value
            await model.refresh()
            // Phone transcriptions owed from earlier runs (docs/IOS_TRANSCRIPTION.md).
            Task { await transcription.resumeTranscriptions() }
            await sync.load()
            sync.auto.schedule(.now)
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard sync.relay, !sync.auto.isOwed, !sync.isPairing, !microphone.recording,
                      !busy, !model.isBusy else { continue }
                sync.auto.schedule(.now)
            }
        }
        // The list catches up with this phone's own saves when it shows.
        .onChange(of: menu) { _, open in if open && loaded { Task { await model.updateTouched() } } }
        // Recording goes on in the background and on the Lock Screen (the
        // `audio` background mode); a call or another app's audio stops it.
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            // QuickRecording stops its own take.
            if CaptureMicrophone.interruptionBegan(notification), !QuickRecording.isActive { microphone.stop() }
        }
        .onChange(of: microphone.recording) { _, recording in RecordingLiveActivity.show(recording, title: "Type") }
        .onChange(of: StartRecordingIntent.request.requested && loaded && !busy && !model.isBusy && phase == .active,
                  initial: true) { _, ready in
            guard ready else { return }
            StartRecordingIntent.request.requested = false
            menu = false
            guard !microphone.recording else { return }
            perform {
                try await leavePage(refreshLibrary: false)
                startPage()
                sync.auto.finishEdits()
                try await startRecording()
            }
        }
        // Stop on the Lock Screen card files the page like the button does.
        .onReceive(NotificationCenter.default.publisher(for: StopRecordingIntent.stopRequested)) { _ in
            if microphone.recording, !QuickRecording.isActive { microphoneTapped() }
        }
        .onChange(of: model.error) { _, error in if error != nil { menu = true } }
        .alert("Type", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: { Text(message ?? "") }
        .confirmationDialog("Discard unsaved changes?", isPresented: $discard) {
            Button("Discard", role: .destructive) { perform { await model.discardDraft(); if model.draft == nil { startPage() } } }
        }
        .confirmationDialog("Replace your text with the version from the other device?", isPresented: $replace,
                            titleVisibility: .visible) {
            Button("Take theirs", role: .destructive) { model.takeTheirs() }
        }
    }

    private func startPage(folder: String = "_system/stream") {
        model.newNote(folder: folder)
        pageID = UUID()
        browsed = false
    }

    /// The open note's creation time: core's `created_ms`, else its name.
    /// Reads `openPath`, not `draft`: this body must not depend on the text.
    private var noteDate: Date? {
        guard let path = model.openPath else { return nil }
        return model.summaries[path]?.meta?.created_ms.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            ?? Self.date(of: path)
    }

    /// Core names new notes with the time first: a UTC slug
    /// (`2026-11-27T07-08-45Z-title.md`, the default) or a UUIDv7.
    static func date(of path: String) -> Date? {
        let name = (path as NSString).lastPathComponent
        if let slug = slugTime.date(from: String(name.prefix(20))) { return slug }
        let hex = name.replacingOccurrences(of: "-", with: "").prefix(12)
        guard hex.count == 12, let ms = UInt64(hex, radix: 16) else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    private static let slugTime: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        return format
    }()

    /// Stream for the menu, newest first by creation time, as on the desktop.
    private func streamNotes() -> [NoteListItem] {
        (model.tree?.find("_system/stream")?.notes ?? []).map(item)
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// The menu's Folders: the user's folders in core's order (`_system`
    /// stays out of navigation) and the Archive pinned below them.
    private func folderLibrary() -> FolderLibrary {
        guard let tree = model.tree else {
            return FolderLibrary(root: LibraryFolder(path: "", name: "Notes"), archive: nil)
        }
        func folder(_ node: Folder, name: String? = nil) -> LibraryFolder {
            LibraryFolder(path: node.path, name: name ?? node.name,
                          folders: node.children.map { folder($0) }, notes: node.notes.map(item))
        }
        let root = LibraryFolder(path: tree.path, name: "Notes",
                                 folders: tree.children.filter { !Self.isSystem($0.path) }.map { folder($0) },
                                 notes: tree.notes.map(item))
        return FolderLibrary(root: root, archive: tree.find("_system/archive").map { folder($0, name: "Archive") })
    }

    private static func isSystem(_ path: String) -> Bool { path == "_system" || path.hasPrefix("_system/") }

    /// A note as the menu lists it, with core's markers for the filter.
    private func item(_ note: NoteEntry) -> NoteListItem {
        let summary = model.summaries[note.path]
        let meta = summary?.meta
        // A recording without its transcript says where it stands instead.
        let transcribing = meta?.recording_audio_path == nil ? nil
            : transcription.setup.statusLine(status: meta?.transcription_status, error: meta?.transcription_error)
        return NoteListItem(id: note.path, title: summary?.title.isEmpty == false ? summary!.title : "Untitled",
                            detail: summary?.second_line.isEmpty == false ? summary?.second_line : transcribing,
                            date: meta?.created_ms.map { Date(timeIntervalSince1970: Double($0) / 1000) }
                                ?? Self.date(of: note.path),
                            audio: meta?.recording_audio_path != nil,
                            current: note.path == model.draft?.path,
                            archived: meta?.archived_ms != nil, reviewed: meta?.reviewed_ms != nil,
                            reflection: meta?.reflection == true)
    }

    /// Any listed note, by path.
    private func entry(_ path: String) -> NoteEntry? {
        model.tree?.find((path as NSString).deletingLastPathComponent)?.notes.first { $0.path == path }
    }

    /// The previous note is listed after this one in its folder (Stream is
    /// newest first), the next one before it. A page that is not listed yet
    /// (new) goes back to the top of the list and has no next note.
    private func neighbor(forward: Bool) -> NoteEntry? {
        guard let folder = model.openFolder, let notes = model.tree?.find(folder)?.notes else { return nil }
        let open = model.openPath
        guard let path = open, let index = notes.firstIndex(where: { $0.path == path }) else {
            return forward ? nil : notes.first { $0.path != open }
        }
        let target = forward ? index - 1 : index + 1
        return notes.indices.contains(target) ? notes[target] : nil
    }

    /// Pull down, or a short pull up while browsing: save and leave this
    /// page, then open its neighbor.
    private func browse(forward: Bool) async -> Bool {
        // Chosen before leaving: an emptied note is deleted on the way out.
        await open { neighbor(forward: forward) }
    }

    /// From the menu's Stream, Folders or a folder page.
    private func openListed(_ path: String) async -> Bool {
        await open { entry(path) }
    }

    /// Save and leave this page, then open `target` (chosen after the save).
    private func open(_ target: () -> NoteEntry?) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            try await finishAudio().value
            guard await model.flush() else { throw CaptureFailure.message(model.error ?? "Could not save the current note.") }
            guard let target = target() else { return false }
            try await leavePage()
            sync.auto.finishEdits()
            await model.open(target)
            guard model.draft != nil else { startPage(); return false }
            pageID = UUID()
            browsed = true
            return true
        } catch { message = error.localizedDescription; return false }
    }

    @discardableResult
    private func perform(_ action: @escaping @MainActor () async throws -> Void) -> Task<Void, Never>? {
        guard !busy, loaded else { return nil }
        busy = true
        return Task {
            defer { busy = false }
            do { try await action() } catch { message = error.localizedDescription }
        }
    }

    private func leavePage(refreshLibrary: Bool = true) async throws {
        try await finishAudio().value
        guard await model.close(refreshLibrary: refreshLibrary) else { throw CaptureFailure.message(model.error ?? "Could not save the current note.") }
    }

    /// Pairing may check out the desktop's notes: the open note is saved
    /// first, and the whole library is read again after.
    private func pairDesktop(_ link: String) async throws {
        try await finishAudio().value
        do {
            try await model.syncing {
                try await sync.pair(link)
                return SyncChanges(reset_required: true)
            }
        } catch { throw CaptureFailure.message(LibrarySync.message(error)) }
    }

    private func microphoneTapped() {
        // A take from the Lock Screen is filed on its own; the page stays.
        if QuickRecording.isActive { QuickRecording.stop(); return }
        // One microphone: the call has it.
        if AICall.isActive, !microphone.recording {
            message = "Hang up the AI call first."
            return
        }
        if microphone.recording {
            // The page is about to be filed: no player while the take closes.
            hasAudio = false
            let completion = finishAudio()
            // Stopped from the Lock Screen, the app is in the background.
            let grace = BackgroundGrace("File recording")
            Task {
                defer { grace.end() }
                do { try await completion.value } catch {
                    hasAudio = FileManager.default.fileExists(atPath: recordingURL.path)
                    message = error.localizedDescription
                    return
                }
                await fileStoppedPage()?.value
            }
        } else {
            perform {
                try await finishAudio().value
                try await startRecording()
            }
        }
    }

    private func startRecording() async throws {
        guard phase == .active else { return }
        startingRecording = true
        defer { startingRecording = false }
        try await microphone.start { recordingURL }
        hasAudio = FileManager.default.fileExists(atPath: recordingURL.path)
    }

    /// Stop files the page, as in TypeCapture: the take is in its recording
    /// note, the text is saved (an empty page is dropped), and a blank page
    /// replaces it at once, without the page transition.
    @discardableResult private func fileStoppedPage() -> Task<Void, Never>? {
        perform {
            let folder = model.draft?.folder ?? "_system/stream"
            try await leavePage(refreshLibrary: false)
            startPage(folder: folder)
            sync.auto.schedule(.action)
            await model.updateTouched()
        }
    }

    /// Repeated Record, navigation and sync all await the same pending import.
    private func finishAudio(scheduleSync: Bool = true) -> Task<Void, Error> {
        if let importing { return importing }
        // Leaving the page does not stop a take from the Lock Screen.
        let closed = QuickRecording.isActive ? nil : microphone.stop()
        let url = recordingURL
        let folder = model.draft?.folder ?? "_system/stream"
        let task = Task {
            defer { importing = nil }
            await closed?.value
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let options = ["mime_type": "audio/mp4", "folder_path": folder]
            let json = try JSONEncoder().encode(options)
            struct Saved: Decodable { let note_path: String }
            let saved = try await saveAudioRecordingFromFile(sourcePath: url.path, argsJson: String(decoding: json, as: UTF8.self))
            if let note = try? JSONDecoder().decode(Saved.self, from: Data(saved.utf8)) {
                model.noteChanged(note.note_path)
                transcription.recordingSaved(note.note_path)
            }
            try FileManager.default.removeItem(at: url)
            hasAudio = false
            if scheduleSync { sync.auto.schedule(.action) }
        }
        importing = task
        return task
    }
}
