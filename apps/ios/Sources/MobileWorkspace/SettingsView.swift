import SwiftUI

extension EnvironmentValues {
    /// Sections an app adds to Settings after the device preferences
    /// (Type: Transcription). TypeCapture adds none.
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

/// Sample rate for new takes: a smaller journal while recording, a smaller file after.
struct RecordingSettingsView: View {
    @AppStorage(RecordingQuality.storageKey) private var quality = RecordingQuality.high

    var body: some View {
        List {
            Section {
                ForEach(RecordingQuality.allCases) { option in
                    Button { quality = option } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title).foregroundStyle(.primary)
                                Text(option.detail).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if option == quality { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                    .accessibilityAddTraits(option == quality ? .isSelected : [])
                }
            } header: {
                Text("Quality")
            } footer: {
                Text("While it records, a take is kept uncompressed so it survives a crash or a dead battery; Stop compresses it. Voice is enough for speech and transcription. Applies to the next take.")
            }
        }
        .navigationTitle("Recording")
        .navigationBarTitleDisplayMode(.inline)
    }
}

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
