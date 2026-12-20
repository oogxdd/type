import MobileWorkspace
import SwiftUI
import TypeDomain

/// Type's entry in Settings: where this folder's recordings are transcribed.
struct TranscriptionSettingsSection: View {
    let transcription: LibraryTranscription

    var body: some View {
        Section {
            NavigationLink {
                TranscriptionSettingsView(transcription: transcription)
            } label: {
                SettingsRow("Transcription", icon: "text.bubble", tint: .orange, value: summary)
            }
        } footer: {
            if transcription.setup.needsKey { Text("Add an AssemblyAI key: recordings wait until then.") }
        }
        .task { await transcription.load() }
    }

    private var summary: String {
        switch transcription.setup.mode {
        case .desktop: "Desktop"
        case .assemblyai: "This phone"
        case .server: "Trusted server"
        case .off: "Off"
        case .native, nil: "Not chosen"
        }
    }
}

/// The folder's mode (React Native's choices, without on-device), this
/// phone's AssemblyAI key, and the recordings that are not transcribed yet.
struct TranscriptionSettingsView: View {
    let transcription: LibraryTranscription
    @State private var key = ""
    @State private var saving = false

    private struct Choice: Identifiable {
        let mode: TranscriptionMode
        let title: String
        let detail: String
        var id: TranscriptionMode { mode }
    }

    private static let choices = [
        Choice(mode: .desktop, title: "On the desktop after sync",
               detail: "Recordings wait on this phone; the desktop transcribes them after sync."),
        Choice(mode: .assemblyai, title: "On this phone (AssemblyAI)",
               detail: "Sent to AssemblyAI as soon as you stop recording, even if you close the app. Needs a key."),
        Choice(mode: .server, title: "On the trusted relay server",
               detail: "Recordings wait on this phone until sync; the relay transcribes them with its own AssemblyAI key, even if the Mac is off. Only for a relay connected with a trusted code: that server can read this library."),
        Choice(mode: .off, title: "Off", detail: "Never transcribe automatically."),
    ]

    private var setup: TranscriptionSetup { transcription.setup }

    var body: some View {
        Form {
            Section {
                ForEach(Self.choices) { choice in
                    Button { perform { await transcription.setMode(choice.mode) } } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(choice.title).foregroundStyle(.primary)
                                Text(choice.detail).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if setup.mode == choice.mode { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                }
            } header: {
                Text("Transcribe recordings")
            } footer: {
                Text(modeFooter)
            }

            Section {
                SecureField(setup.hasKey ? "Saved on this phone" : "API key", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save Key") { perform { await transcription.saveKey(key); key = "" } }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if setup.hasKey {
                    Button("Remove Key", role: .destructive) { perform { await transcription.saveKey("") } }
                }
            } header: {
                Text("AssemblyAI API key")
            } footer: {
                Text(setup.needsKey ? "Stored on this phone only, never synced. Recordings wait until you add one."
                     : "Stored on this phone only, never synced.")
            }

            if !transcription.waiting.isEmpty {
                Section("Not transcribed yet") {
                    ForEach(transcription.waiting) { row($0) }
                }
            }

            if let problem = transcription.problem {
                Section { Text(problem).font(.footnote).foregroundStyle(.red) }
            }
        }
        .disabled(saving)
        .navigationTitle("Transcription")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await transcription.load()
            await transcription.showRecordings(true)
        }
        .onDisappear { Task { await transcription.showRecordings(false) } }
    }

    private var modeFooter: String {
        switch setup.mode {
        case nil:
            "Not chosen for this folder yet, so this phone leaves recordings waiting. "
                + "The choice is saved with the folder; the desktop follows it after sync."
        case .native:
            "This folder was set to on-device transcription in the earlier app, which is not here yet: "
                + "recordings wait. Choose one of the options above."
        default:
            "Saved with this working folder; the desktop follows it after sync."
        }
    }

    private func row(_ recording: LibraryTranscription.Recording) -> some View {
        let date = LibraryHome.date(of: recording.path) ?? recording.updated
        let paused = recording.status != "failed" && recording.error != nil
        let canRetry = setup.transcribesHere && recording.hasAudio && (recording.status == "failed" || paused)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(date?.formatted(date: .abbreviated, time: .shortened) ?? "Recording")
                Text(setup.statusLine(status: recording.status, error: recording.error) ?? "")
                    .font(.footnote).foregroundStyle(.secondary)
                if let error = recording.error {
                    Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            if canRetry { Button("Retry") { transcription.retry(recording.path) }.buttonStyle(.borderless) }
        }
    }

    private func perform(_ action: @escaping @MainActor () async -> Void) {
        saving = true
        Task {
            await action()
            saving = false
        }
    }
}
