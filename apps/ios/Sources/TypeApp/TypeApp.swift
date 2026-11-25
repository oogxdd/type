import SwiftUI
import TypeDomain
import TypeCoreAdapter

@main struct TypeApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var invitation: URL?
    @State private var model: NotesModel?
    @State private var startupError: String?
    @State private var backgroundSave = BackgroundSave()

    var body: some Scene {
        WindowGroup {
            Group {
                if let model {
                    LibraryHome(model: model, root: Self.root, invitation: $invitation)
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
                guard phase != .active, let model else { return }
                backgroundSave.flush(model)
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
            model = NotesModel(repository: repository,
                               recovery: FileDraftRecovery(url: appData.appendingPathComponent("draft.json")))
        } catch { startupError = error.localizedDescription }
    }
}
