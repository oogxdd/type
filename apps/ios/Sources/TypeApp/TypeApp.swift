import SwiftUI
import TypeDomain
import TypeCoreAdapter

@main struct TypeApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var invitation: URL?
    @State private var model: NotesModel?
    @State private var sync: LibrarySync?
    @State private var transcription: LibraryTranscription?
    @State private var wasInBackground = false
    @State private var startupError: String?
    @State private var backgroundSave = BackgroundSave()

    var body: some Scene {
        WindowGroup {
            Group {
                if let model, let sync, let transcription {
                    LibraryHome(model: model, sync: sync, transcription: transcription, root: Self.root,
                                invitation: $invitation)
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
                    // Back from the background: sync now (and arm timers again).
                    if wasInBackground {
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

    private static let root = URL.applicationSupportDirectory.appendingPathComponent("TypeSwift")

    @MainActor private func boot() {
        do {
            let files = FileManager.default
            let appData = Self.root
            let documents = try files.url(for: .documentDirectory, in: .userDomainMask,
                                          appropriateFor: nil, create: true)
            let repository = try RustNotesRepository(appData: appData, documents: documents)
            let notes = NotesModel(repository: repository,
                                   recovery: FileDraftRecovery(url: appData.appendingPathComponent("draft.json")))
            let library = LibrarySync(model: notes, root: appData)
            sync = library
            transcription = LibraryTranscription(model: notes, sync: library)
            model = notes
        } catch { startupError = error.localizedDescription }
    }
}
