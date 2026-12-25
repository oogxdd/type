// Settings → Additional appearance: the experiments the owner compares on the
// phone. Each option is declared next to the view that uses it (`PullStyle`,
// `NoteActionsStyle`, `RecordButtonStyle`...); this page only lists them.

import SwiftUI

/// Experiments and motion: compare them on the page itself.
struct AdditionalAppearanceView: View {
    @AppStorage(FilingTransition.storageKey) private var filingTransition = FilingTransition.quick
    @AppStorage(RecordButtonStyle.storageKey) private var recordButtonStyle = RecordButtonStyle.mic
    @AppStorage(MicIconSize.storageKey) private var micIconSize = MicIconSize.medium
    @AppStorage(StopTransition.storageKey) private var stopTransition = StopTransition.sequentialFast
    @AppStorage(SavedFeedback.storageKey) private var savedFeedback = SavedFeedback.label
    @AppStorage(PullGauge.storageKey) private var pullGauge = true
    @AppStorage(PullStyle.storageKey) private var pullStyle = PullStyle.header
    @AppStorage(DateSize.storageKey) private var dateSize = DateSize.small
    @AppStorage(MenuButtonAtTop.storageKey) private var menuButtonAtTop = true
    @AppStorage(NoteActionsStyle.storageKey) private var actionsStyle = NoteActionsStyle.overlayFlat
    @AppStorage(NoteActionsStyle.shiftKey) private var actionsShift = true
    @AppStorage(NoteActionsWidth.storageKey) private var actionsWidth = NoteActionsWidth.standard
    @AppStorage(NoteActionsStyle.fullHeightKey) private var actionsFullHeight = false

    // Every default is the owner's current pick (2026-11-26): Quick, Mic,
    // Medium, Seq. fast, Label, Pull gauge on, Overlay flat, Note shifts
    // left on, Standard width, full height off.
    var body: some View {
        Form {
            Section {
                Picker("New page transition", selection: $filingTransition) {
                    ForEach(FilingTransition.allCases) { Text($0.title).tag($0) }
                }
                Picker("Date size", selection: $dateSize) {
                    ForEach(DateSize.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Menu button only at top", isOn: $menuButtonAtTop)
            } header: {
                Text("Pages")
            } footer: {
                Text(filingTransition == .standard
                     ? "Standard: the page fades, then the blank page takes the cursor."
                     : "Quick: a shorter fade; the blank page takes the cursor almost immediately.")
            }

            Section {
                Picker("Style", selection: $pullStyle) {
                    ForEach(PullStyle.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Pull gauge", isOn: $pullGauge).disabled(pullStyle == .minimal)
            } header: {
                Text("Pull")
            } footer: {
                Text(pullStyle.detail)
            }

            Section("Recording") {
                Picker("Record button", selection: $recordButtonStyle) {
                    ForEach(RecordButtonStyle.allCases) { Text($0.title).tag($0) }
                }
                Picker("Mic icon size", selection: $micIconSize) {
                    ForEach(MicIconSize.allCases) { Text($0.title).tag($0) }
                }
                Picker("Stop transition", selection: $stopTransition) {
                    ForEach(StopTransition.allCases) { Text($0.title).tag($0) }
                }
                Picker("Saved feedback", selection: $savedFeedback) {
                    ForEach(SavedFeedback.allCases) { Text($0.title).tag($0) }
                }
            }

            Section {
                Picker("Style", selection: $actionsStyle) {
                    ForEach(NoteActionsStyle.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Note shifts left", isOn: $actionsShift)
                Picker("Width", selection: $actionsWidth) {
                    ForEach(NoteActionsWidth.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Full height", isOn: $actionsFullHeight)
            } header: {
                Text("Note actions")
            } footer: {
                Text("Swipe left on a saved note.")
            }
        }
        .navigationTitle("Additional appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}
