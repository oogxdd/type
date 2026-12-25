import MobileWorkspace
import SwiftUI
import TypeDomain
import TypeCoreAdapter

@main struct TypeApp: App {
    @UIApplicationDelegateAdaptor(TypeAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var invitation: URL?
    @State private var model: NotesModel?
    @State private var sync: LibrarySync?
    @State private var transcription: LibraryTranscription?
    @State private var wasInBackground = false
    @State private var startupError: String?
    @State private var backgroundSave = BackgroundSave()
    @State private var showingFace = AICallScreen.openedAtLaunch

    var body: some Scene {
        WindowGroup {
            Group {
                if let model, let sync, let transcription {
                    LibraryHome(model: model, sync: sync, transcription: transcription, root: Library.root,
                                invitation: $invitation)
                } else if let startupError {
                    ContentUnavailableView("Could not open Type", systemImage: "exclamationmark.triangle",
                                           description: Text(startupError))
                } else {
                    ProgressView().task { boot() }
                }
            }
            .onOpenURL { url in if url.scheme == "type2" && url.host == "sync" { invitation = url } }
            .fullScreenCover(isPresented: $showingFace) { AICallScreen() }
            .tint(.primary)
            .onChange(of: scenePhase) { _, phase in
                guard let model else { return }
                switch phase {
                case .active:
                    // Back from the background (or opened after a background
                    // wake launched Type): sync now and arm timers again.
                    if wasInBackground || sync?.auto.isSuspended == true {
                        sync?.auto.resume()
                        Task { await transcription?.resumeTranscriptions() }
                    }
                    wasInBackground = false
                case .background:
                    wasInBackground = true
                    backgroundSave.flush(model, sync: sync)
                default:
                    backgroundSave.flush(model)
                }
            }
        }
    }

    @MainActor private func boot() {
        do {
            let library = try Library.open()
            sync = library.sync
            transcription = library.transcription
            model = library.model
        } catch { startupError = error.localizedDescription }
    }
}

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

final class TypeAppDelegate: NSObject, UIApplicationDelegate {
    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        guard RecordingOutbox.hasPending else { return }
        SyncWake.ensureRecordingWake()
        QuickRecording.fileLeftovers()
    }

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        RelayUpload.shared.wake(identifier: identifier, completionHandler: completionHandler)
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // BackgroundTasks wants its handlers before launch ends.
        SyncWake.register()
        QuickRecording.listen()
        AICall.listen()
        return true
    }
}
