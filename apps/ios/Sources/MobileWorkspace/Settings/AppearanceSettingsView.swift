// Settings → Appearance: how notes look. The values live in `Appearance.swift`.

import SwiftUI

/// Theme presets or custom colors, the note font and its size.
struct AppearanceSettingsView: View {
    @AppStorage(AppearanceKey.preset) private var preset = ThemePreset.system
    @AppStorage(AppearanceKey.background) private var background = "#EFE7FF"
    @AppStorage(AppearanceKey.text) private var text = "#251536"
    @AppStorage(AppearanceKey.font) private var font = NoteFont.system
    @AppStorage(AppearanceKey.fontSize) private var size = PaperTheme.defaultFontSize

    private var theme: PaperTheme { PaperTheme(preset: preset, background: background, text: text, font: font, size: size) }

    var body: some View {
        Form {
            Section {
                ForEach(ThemePreset.allCases) { option in
                    Button { choose(option) } label: {
                        HStack(spacing: 12) {
                            swatch(option)
                            Text(option.title).foregroundStyle(.primary)
                            Spacer()
                            if preset == option { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                }
            } header: {
                Text("Theme")
            } footer: {
                Text("System follows the phone's light or dark setting.")
            }

            Section {
                ColorPicker("Background", selection: colorBinding(background: true), supportsOpacity: false)
                ColorPicker("Text", selection: colorBinding(background: false), supportsOpacity: false)
            } header: {
                Text("Custom colors")
            } footer: {
                Text("Changing a color switches the theme to Custom. Panels follow whether the background is light or dark.")
            }

            Section("Font") {
                ForEach(NoteFont.allCases) { option in
                    Button { font = option } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title).font(Font(option.uiFont(size: 17))).foregroundStyle(.primary)
                                Text(option.detail).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if font == option { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                }
            }

            Section("Text size") {
                Stepper(value: $size, in: PaperTheme.fontSizes, step: 1) {
                    HStack {
                        Text("Size")
                        Spacer()
                        Text("\(Int(size)) pt").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }

            Section("Preview") {
                Text("The quick brown fox jumps over the lazy dog.\nСъешь же ещё этих мягких французских булок.")
                    .font(Font(theme.font))
                    .lineSpacing(theme.font.pointSize * 0.53)
                    .foregroundStyle(Color(uiColor: theme.text))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(theme.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    .accessibilityLabel("Preview text")
            }

            Section {
                Button("Reset to Defaults", role: .destructive) {
                    preset = .system
                    font = .system
                    size = PaperTheme.defaultFontSize
                }
            }
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Presets copy their colors into Custom, so editing starts from them.
    private func choose(_ option: ThemePreset) {
        if let colors = option.colors { background = colors.background; text = colors.text }
        preset = option
    }

    /// Editing a color switches to Custom, keeping the other color from the
    /// theme being replaced.
    private func colorBinding(background editsBackground: Bool) -> Binding<Color> {
        Binding(get: {
            editsBackground ? theme.background : Color(uiColor: theme.text)
        }, set: { value in
            let current = theme
            background = editsBackground ? UIColor(value).hex : UIColor(current.background).hex
            text = editsBackground ? current.text.hex : UIColor(value).hex
            preset = .custom
        })
    }

    private func swatch(_ option: ThemePreset) -> some View {
        let colors = option.colors ?? (option == .custom ? (background, text) : nil)
        let back = colors.flatMap { UIColor(hex: $0.0) }.map { Color(uiColor: $0) }
        let fore = colors.flatMap { UIColor(hex: $0.1) }.map { Color(uiColor: $0) } ?? .gray
        // System: half light, half dark.
        let fill = back.map { AnyShapeStyle($0) } ?? AnyShapeStyle(LinearGradient(
            stops: [.init(color: .white, location: 0.5), .init(color: .black, location: 0.5)],
            startPoint: .leading, endPoint: .trailing))
        return Text("Aa")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(fore)
            .frame(width: 32, height: 32)
            .background(fill, in: Circle())
            .overlay(Circle().strokeBorder(.separator, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
