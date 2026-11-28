import SwiftUI
import TypeDomain
import TypeCoreAdapter

@main struct TypeApp: App {
    @UIApplicationDelegateAdaptor(TypeAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var invitation: URL?
    @State private var model: NotesModel?
    @State private var sync: LibrarySync?
    @State private var wasInBackground = false
    @State private var startupError: String?
    @State private var backgroundSave = BackgroundSave()

    var body: some Scene {
        WindowGroup {
            Group {
                if let model, let sync {
                    LibraryHome(model: model, sync: sync, root: Library.root, invitation: $invitation)
                } else if let startupError {
                    ContentUnavailableView("Could not open Type", systemImage: "exclamationmark.triangle",
                                           description: Text(startupError))
                } else {
                    ProgressView().task { boot() }
                }
            }
            .onOpenURL { url in if url.scheme == "type2" && url.host == "sync" { invitation = url } }
            .tint(.primary)
            .onChange(of: scenePhase) { _, phase in
                guard let model else { return }
                switch phase {
                case .active:
                    // Back from the background (or opened after a background
                    // wake launched Type): sync now and arm timers again.
                    if wasInBackground || sync?.auto.isSuspended == true { sync?.auto.resume() }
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
            model = library.model
        } catch { startupError = error.localizedDescription }
    }
}

/// The one library of this process, shared by the window and a background
/// wake (which can launch Type without one).
@MainActor enum Library {
    static let root = URL.applicationSupportDirectory.appendingPathComponent("TypeSwift")
    private static var opened: (model: NotesModel, sync: LibrarySync)?

    static func open() throws -> (model: NotesModel, sync: LibrarySync) {
        if let opened { return opened }
        let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
        let repository = try RustNotesRepository(appData: root, documents: documents)
        let notes = NotesModel(repository: repository,
                               recovery: FileDraftRecovery(url: root.appendingPathComponent("draft.json")))
        let library = (model: notes, sync: LibrarySync(model: notes, root: root))
        opened = library
        return library
    }
}

final class TypeAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // BackgroundTasks wants its handlers before launch ends.
        SyncWake.register()
        return true
    }
}
