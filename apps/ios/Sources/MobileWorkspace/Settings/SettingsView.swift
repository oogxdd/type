// Settings' first page, pushed from the menu, and the row style its entries
// share. The app adds its own sections through `settingsSections`.

import SwiftUI

extension EnvironmentValues {
    /// Sections an app adds to Settings after the shared device preferences.
    @Entry public var settingsSections: AnyView? = nil
}

/// Device-local app preferences, shared by Type and TypeCapture: a list of
/// pages, like React Native's Settings. The workspace pushes it from the menu.
struct SettingsView: View {
    @AppStorage(AppearanceKey.preset) private var preset = ThemePreset.system
    @AppStorage(AppearanceKey.font) private var font = NoteFont.system
    @AppStorage(RecordingQuality.storageKey) private var quality = RecordingQuality.high
    @Environment(\.settingsSections) private var sections

    var body: some View {
            List {
                Section {
                    NavigationLink {
                        AppearanceSettingsView()
                    } label: {
                        SettingsRow("Appearance", icon: "paintpalette", tint: .purple, value: "\(preset.title), \(font.title)")
                    }
                    NavigationLink {
                        AdditionalAppearanceView()
                    } label: {
                        SettingsRow("Additional appearance", icon: "slider.horizontal.3", tint: .gray, value: nil)
                    }
                    NavigationLink {
                        RecordingSettingsView()
                    } label: {
                        SettingsRow("Recording", icon: "waveform", tint: .red, value: quality.title)
                    }
                } footer: {
                    Text("Stored on this phone only; never synced with your notes.")
                }
                if let sections { sections }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// A Settings row: a tinted icon, the title and an optional value.
public struct SettingsRow: View {
    let title: String
    let icon: String
    let tint: Color
    let value: String?

    public init(_ title: String, icon: String, tint: Color, value: String?) {
        self.title = title; self.icon = icon; self.tint = tint; self.value = value
    }

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
            Spacer()
            if let value { Text(value).foregroundStyle(.secondary).lineLimit(1) }
        }
    }
}
