import Foundation
import MobileWorkspace
import TypeCoreAdapter
import TypeDomain

/// The one library of this process, shared by the window and a background
/// wake (which can launch Type without one).
@MainActor enum Library {
    static let root = URL.applicationSupportDirectory.appendingPathComponent("TypeSwift")
    typealias Opened = (model: NotesModel, sync: LibrarySync, transcription: LibraryTranscription)
    private static var opened: Opened?
    /// The page's Record and a take started from the Lock Screen
    /// (`QuickRecording`) share it: there is one microphone.
    static let microphone = CaptureMicrophone()

    static func open() throws -> Opened {
        if let opened { return opened }
        let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
        let repository = try RustNotesRepository(appData: root, documents: documents)
        let notes = NotesModel(repository: repository,
                               recovery: FileDraftRecovery(url: root.appendingPathComponent("draft.json")),
                               snapshots: FileLibrarySnapshots(url: URL.cachesDirectory
                                   .appendingPathComponent("TypeSwift/library-list.json")))
        let sync = LibrarySync(model: notes, root: root)
        let library = (model: notes, sync: sync, transcription: LibraryTranscription(model: notes, sync: sync))
        opened = library
        return library
    }
}
