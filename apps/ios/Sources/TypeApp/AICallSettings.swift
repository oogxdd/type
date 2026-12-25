import MobileWorkspace
import OSLog
import Security
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// API keys for the call's models, in this phone's Keychain (never synced,
/// not in the app's files). Readable after the first unlock since boot, so a
/// call starts on a locked phone.
enum AICallKeys {
    private static let service = "com.digital.type.swift.ai-call"

    static func read(_ vendor: AICallVendor) -> String? {
        guard let data = KeychainItem.read(service: service, account: vendor.rawValue) else { return nil }
        let key = String(decoding: data, as: UTF8.self)
        return key.isEmpty ? nil : key
    }

    static func save(_ key: String, for vendor: AICallVendor) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            KeychainItem.delete(service: service, account: vendor.rawValue)
            return true
        }
        return KeychainItem.save(Data(trimmed.utf8), service: service, account: vendor.rawValue)
    }
}

/// What the call did, step by step (as `QuickRecordingLog` for takes): the
/// last lines in Application Support/TypeSwift, never synced, shown in
/// Settings → AI call → Log.
@MainActor enum AICallLog {
    private static var url: URL { Library.root.appendingPathComponent("ai-call.log") }
    private static let logger = Logger(subsystem: "com.digital.type.swift", category: "AICall")
    private static let keep = 150

    static func add(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        let stamp = Date().formatted(.dateTime.day().month(.twoDigits).hour().minute().second().secondFraction(.fractional(3)))
        var lines = read()
        lines.append("\(stamp)  \(message)")
        try? FileManager.default.createDirectory(at: Library.root, withIntermediateDirectories: true)
        try? Data(lines.suffix(keep).joined(separator: "\n").utf8)
            .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func read() -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }
}

struct AICallSettingsSection: View {
    var body: some View {
        Section {
            NavigationLink {
                AICallSettingsView()
            } label: {
                SettingsRow("AI call", icon: "phone.fill", tint: .green, value: AICallModel.current.title)
            }
        }
    }
}

private struct AICallSettingsView: View {
    @State private var model = AICallModel.current
    @State private var voices = AICallModel.current.voices
    @State private var voice = AICallModel.current.voice
    @State private var choosingRecording = false
    @State private var recording: URL?
    @State private var cloneName = ""
    @State private var cloning = false
    @State private var addingVoice = false
    @State private var addedID = ""
    @State private var addedName = ""
    @State private var backend = GPTLiveBackend.current
    @State private var account = ChatGPTAccount.saved
    @State private var chatGPTModel = GPTLiveBackend.chatGPTModel
    @State private var catalog: [ChatGPTAccount.Model] = []
    @State private var signingIn = false
    @State private var keys: [AICallVendor: String] = [:]
    @State private var saved: Set<AICallVendor> = []
    @State private var problem: String?
    @State private var showingFace = false
    private let status = AICallStatus.shared

    var body: some View {
        Form {
            AICallTalkSection()
            Section {
                ForEach(AICallModel.allCases) { choice in
                    Button {
                        model = choice
                        AICallModel.current = choice
                        voices = choice.voices
                        voice = choice.voice
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(choice.title).foregroundStyle(.primary)
                                Text(detail(choice)).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model == choice { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                }
            } header: {
                Text("Model")
            } footer: {
                Text("They read the notes on this phone: search, recent notes, reviews, the profile.")
            }

            if model == .gptLive {
                brainSection
                if backend == .chatGPT { accountSection }
            }

            voiceSection

            ForEach([model.vendor]) { vendor in
                Section {
                    SecureField(saved.contains(vendor) ? "Saved on this phone" : "API key",
                                text: Binding(get: { keys[vendor] ?? "" }, set: { keys[vendor] = $0 }))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save Key") { save(keys[vendor] ?? "", vendor) }
                        .disabled((keys[vendor] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if saved.contains(vendor) {
                        Button("Remove Key", role: .destructive) { save("", vendor) }
                    }
                } header: {
                    Text("\(vendor.name) API key")
                } footer: {
                    Text("Stored in this phone's Keychain only, never synced.\n\n\(vendor.privacy)")
                }
            }

            Section {
                if status.active {
                    Button("Hang Up", role: .destructive) { AICall.hangUp("Settings") }
                } else {
                    Button("Call Now") {
                        Task {
                            do { try await AICall.start() } catch { problem = error.localizedDescription }
                        }
                    }
                }
            } footer: {
                Text("To call from a locked phone: in Shortcuts make a shortcut with the Talk to AI action, then "
                     + "choose it in Settings → Accessibility → Touch → Back Tap → Triple Tap. Run it again to hang "
                     + "up, or say goodbye. The conversation is saved to Stream.")
            }

            if let problem {
                Section { Text(problem).font(.footnote).foregroundStyle(.red) }
            }

            Section {
                Button("Show the Face") { showingFace = true }
            } footer: {
                Text("A face that moves its lips with the model's voice while this screen is open; the lip model "
                     + "runs on this phone. Test the Face tries it without a call.")
            }

            Section {
                NavigationLink("Log") {
                    DeviceLogView(title: "AI call", empty: "Nothing yet. Make a call, then come back.",
                                  read: AICallLog.read)
                }
            }
        }
        .navigationTitle("AI call")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showingFace) { AICallScreen() }
        .onAppear { saved = Set(AICallVendor.allCases.filter { AICallKeys.read($0) != nil }) }
        .task(id: account?.client_id) { await loadCatalog() }
        .task(id: model) { await loadVoices() }
        .onChange(of: voice) { _, new in model.voice = new }
    }

    private var voiceSection: some View {
        let controls = model.type.controls
        return Section {
            Picker("Voice", selection: $voice.voice) {
                if !voices.contains(where: { $0.id == voice.voice }) { Text(voice.voice).tag(voice.voice) }
                ForEach(voices) { Text($0.detail.isEmpty ? $0.name : "\($0.name) — \($0.detail)").tag($0.id) }
            }
            if let range = controls.speed {
                LabeledContent("Speed \(voice.speed, format: .number.precision(.fractionLength(1)))×") {
                    Slider(value: $voice.speed, in: range, step: 0.1)
                }
            }
            if controls.style {
                TextField("Manner, e.g. slower and softer", text: $voice.style, axis: .vertical)
            }
            Button("Add a Voice by ID") { addingVoice = true }
            if model.addedVoices.contains(where: { $0.id == voice.voice }) {
                Button("Remove from the List", role: .destructive) { removeAdded() }
            }
            if controls.cloning != nil {
                Button(cloning ? "Copying the voice…" : "Copy a Voice from a File") { choosingRecording = true }
                    .disabled(cloning || !saved.contains(model.vendor))
            }
            // Some vendors make copies only on their website; the app can still delete them.
            if voices.first(where: { $0.id == voice.voice })?.cloned == true {
                Button("Delete This Copy", role: .destructive) { deleteClone() }.disabled(cloning)
            }
        } header: {
            Text("Voice")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(controls.midCall ? "You can also ask for another voice during the call."
                     : "A new voice starts with the next call.")
                if let cloning = controls.cloning {
                    Text("A copy needs \(cloning.advice). The recording goes to \(model.vendor.name). Copy your own "
                         + "voice, or one whose owner agreed.")
                }
            }
        }
        .fileImporter(isPresented: $choosingRecording, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url):
                recording = url
                cloneName = url.deletingPathExtension().lastPathComponent
            case .failure(let error): problem = error.localizedDescription
            }
        }
        .alert("Add a voice by ID", isPresented: $addingVoice) {
            TextField("Voice ID", text: $addedID).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("Name", text: $addedName)
            Button("Add") { addVoice() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("From \(model.vendor.name)'s website, for a voice that is not in the list.")
        }
        .alert("Name the voice", isPresented: Binding(get: { recording != nil }, set: { if !$0 { recording = nil } }),
               presenting: recording) { url in
            TextField("Name", text: $cloneName)
            Button("Copy") { clone(url) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func addVoice() {
        let id = addedID.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = addedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        model.addedVoices = [AICallVoice(id: id, name: name.isEmpty ? id : name)]
            + model.addedVoices.filter { $0.id != id }
        voices = model.voices
        voice.voice = id
        addedID = ""
        addedName = ""
    }

    private func removeAdded() {
        model.addedVoices = model.addedVoices.filter { $0.id != voice.voice }
        voices = model.voices
        voice.voice = voices.first?.id ?? ""
    }

    private func clone(_ url: URL) {
        let model = model
        guard let rules = model.type.controls.cloning, let key = AICallKeys.read(model.vendor) else { return }
        let name = cloneName.trimmingCharacters(in: .whitespacesAndNewlines)
        cloning = true
        problem = nil
        Task {
            defer { cloning = false }
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            do {
                guard rules.formats.contains(url.pathExtension.lowercased()) else {
                    throw AICallFailure(message: "\(model.vendor.name) takes \(rules.formats.joined(separator: ", ")).")
                }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= rules.maxBytes else {
                    throw AICallFailure(message: "The file is too large: at most \(rules.maxBytes >> 20) MB.")
                }
                var made = try await model.type.cloneVoice(key: key, name: name.isEmpty ? "My voice" : name, recording: url)
                made.cloned = true
                model.listedVoices = [made] + model.listedVoices.filter { $0.id != made.id }
                model.voice.voice = made.id
                AICallLog.add("\(model.title): voice copied")
                if model == self.model {
                    voices = model.voices
                    voice = model.voice
                }
            } catch {
                problem = error.localizedDescription
                AICallLog.add("\(model.title): could not copy the voice: \(error.localizedDescription)")
            }
        }
    }

    private func deleteClone() {
        let model = model
        let id = voice.voice
        guard let key = AICallKeys.read(model.vendor) else { return }
        cloning = true
        Task {
            defer { cloning = false }
            do {
                try await model.type.deleteVoice(key: key, id: id)
                model.listedVoices = model.listedVoices.filter { $0.id != id }
                model.voice.voice = model.voices.first?.id ?? ""
                if model == self.model {
                    voices = model.voices
                    voice = model.voice
                }
            } catch { problem = error.localizedDescription }
        }
    }

    /// The account's own list, once there is a key; the built-in one until then.
    private func loadVoices() async {
        let model = model
        guard let key = AICallKeys.read(model.vendor) else { return }
        do {
            let list = try await model.type.loadVoices(key: key)
            guard !list.isEmpty else { return }
            model.listedVoices = list
            if model == self.model { voices = model.voices }
        } catch is CancellationError {
        } catch {
            AICallLog.add("\(model.title) voices: \(error.localizedDescription)")
        }
    }

    private var brainSection: some View {
        Section {
            ForEach(GPTLiveBackend.allCases) { choice in
                Button {
                    backend = choice
                    GPTLiveBackend.current = choice
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.title).foregroundStyle(.primary)
                            Text(choice == .api ? "OpenAI runs \(GPTLiveCall.backend), billed to the API key."
                                 : "Type Swift runs a ChatGPT model on your Plus or Pro plan.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if backend == choice { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
            }
        } header: {
            Text("Who thinks")
        } footer: {
            Text("GPT-Live talks and hands searches in the notes to a second model. The voice is always billed to "
                 + "the OpenAI API key ($0.05 a minute); ChatGPT plans do not cover it.")
        }
    }

    private var accountSection: some View {
        Section {
            if let account {
                LabeledContent("Account", value: account.email ?? "Signed in")
                if !account.canUsePlan {
                    Text("Using the ChatGPT plan was not allowed. Sign in again and allow it.")
                        .font(.footnote).foregroundStyle(.red)
                }
                Picker("Model", selection: Binding(get: { chatGPTModel ?? "" }, set: { choose($0) })) {
                    if chatGPTModel == nil { Text("Choose").tag("") }
                    if let chatGPTModel, !catalog.contains(where: { $0.slug == chatGPTModel }) {
                        Text(chatGPTModel).tag(chatGPTModel)
                    }
                    ForEach(catalog) { Text($0.display_name ?? $0.slug).tag($0.slug) }
                }
                Link("Usage and limits", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                Button("Sign Out", role: .destructive) { signOut() }
            } else {
                Button(signingIn ? "Signing in…" : "Continue with ChatGPT") { signIn() }
                    .disabled(signingIn)
            }
        } header: {
            Text("ChatGPT")
        } footer: {
            Text("Sign in with ChatGPT lets Type Swift use your plan's allowance for the thinking only. Set its "
                 + "weekly share in ChatGPT → Settings → Usage. Sign-in is kept in this phone's Keychain.")
        }
    }

    private func signIn() {
        signingIn = true
        problem = nil
        Task {
            defer { signingIn = false }
            do {
                account = try await ChatGPTAccount.signIn()
                AICallLog.add("Signed in with ChatGPT")
            } catch {
                problem = error.localizedDescription
                AICallLog.add("ChatGPT sign-in failed: \(error.localizedDescription)")
            }
        }
    }

    private func signOut() {
        Task {
            let revoked = await ChatGPTAccount.signOut()
            account = nil
            catalog = []
            problem = revoked ? nil : "Signed out on this phone; OpenAI did not confirm. You can disconnect "
                + "Type Swift in ChatGPT → Settings."
        }
    }

    private func choose(_ slug: String) {
        guard !slug.isEmpty else { return }
        chatGPTModel = slug
        GPTLiveBackend.chatGPTModel = slug
    }

    /// The account's models; the first time, a default: OpenAI's suggested
    /// backend if the plan has it, otherwise the first listed.
    private func loadCatalog() async {
        guard account?.canUsePlan == true else { return }
        do {
            catalog = try await ChatGPTAccount.models()
            if chatGPTModel == nil, let first = catalog.first(where: { $0.slug == GPTLiveCall.backend }) ?? catalog.first {
                choose(first.slug)
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func detail(_ model: AICallModel) -> String {
        switch model {
        case .gptLive: "OpenAI. Listens while it speaks; a second model reads the notes."
        case .grok: "xAI."
        case .gemini38: "Google."
        case .gemini4: "Google, newer."
        case .elevenLabs: "The widest choice of voices."
        case .mistral: "Voxtral hears and speaks, a Mistral model thinks."
        case .assemblyAI: "One key for hearing, thinking and speaking."
        case .inworld: "Expressive voices."
        }
    }

    private func save(_ key: String, _ vendor: AICallVendor) {
        guard AICallKeys.save(key, for: vendor) else {
            problem = "Could not save the key in the Keychain."
            return
        }
        keys[vendor] = ""
        problem = nil
        if AICallKeys.read(vendor) != nil { saved.insert(vendor) } else { saved.remove(vendor) }
    }
}
