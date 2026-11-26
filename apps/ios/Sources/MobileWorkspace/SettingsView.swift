import SwiftUI

/// Device-local app preferences, shared by Type and TypeCapture.
struct SettingsView: View {
    @AppStorage(FilingTransition.storageKey) private var filingTransition = FilingTransition.quick
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("New page transition", selection: $filingTransition) {
                        ForEach(FilingTransition.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("New page transition")
                } footer: {
                    Text(filingTransition == .standard
                         ? "The original pause: the page fades, then the blank page takes the cursor."
                         : "A shorter fade: the blank page takes the cursor almost immediately.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
