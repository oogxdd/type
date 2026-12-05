import MobileWorkspace
import OSLog
import Security
import SwiftUI
import UIKit

/// API keys for the call's models, in this phone's Keychain (never synced,
/// not in the app's files). Readable after the first unlock since boot, so a
/// call starts on a locked phone.
enum AICallKeys {
    private static let service = "com.digital.type.swift.ai-call"

    static func read(_ vendor: AICallVendor) -> String? {
        var query = base(vendor)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        let key = String(decoding: data, as: UTF8.self)
        return key.isEmpty ? nil : key
    }

    static func save(_ key: String, for vendor: AICallVendor) -> Bool {
        SecItemDelete(base(vendor) as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var item = base(vendor)
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static func base(_ vendor: AICallVendor) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: vendor.rawValue]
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
    @State private var keys: [AICallVendor: String] = [:]
    @State private var saved: Set<AICallVendor> = []
    @State private var problem: String?
    private let status = AICallStatus.shared

    var body: some View {
        Form {
            Section {
                ForEach(AICallModel.allCases) { choice in
                    Button {
                        model = choice
                        AICallModel.current = choice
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
                Text("All three hear and speak themselves (speech to speech). They read the notes on this phone: "
                     + "search, recent notes, reviews, the profile.")
            }

            ForEach(AICallVendor.allCases) { vendor in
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
                    if vendor == AICallVendor.allCases.last {
                        Text("Stored in this phone's Keychain only, never synced.")
                    }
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
                NavigationLink("Log") {
                    DeviceLogView(title: "AI call", empty: "Nothing yet. Make a call, then come back.",
                                  read: AICallLog.read)
                }
            }
        }
        .navigationTitle("AI call")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { saved = Set(AICallVendor.allCases.filter { AICallKeys.read($0) != nil }) }
    }

    private func detail(_ model: AICallModel) -> String {
        switch model {
        case .gptLive: "OpenAI. Listens while it speaks; a backend model reads the notes."
        case .grok: "xAI."
        case .gemini38: "Google."
        case .gemini4: "Google, newer."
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
