// `@NoteTheme var theme` gives a view the current `PaperTheme` from Settings →
// Appearance and re-renders it when one of those settings changes.

import SwiftUI

@MainActor @propertyWrapper struct NoteTheme: DynamicProperty {
    @AppStorage(AppearanceKey.preset) private var preset = ThemePreset.system
    @AppStorage(AppearanceKey.background) private var background = "#EFE7FF"
    @AppStorage(AppearanceKey.text) private var text = "#251536"
    @AppStorage(AppearanceKey.font) private var font = NoteFont.system
    @AppStorage(AppearanceKey.fontSize) private var fontSize = PaperTheme.defaultFontSize
    /// Read so a Dynamic Type change rescales the note font.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var cache = ThemeCache()

    var wrappedValue: PaperTheme {
        cache.theme(ThemeCache.Key(preset: preset, background: background, text: text,
                                   font: font, size: fontSize, dynamicType: dynamicTypeSize))
    }
}

/// Builds the theme once per change of its settings, not on every read (a body
/// reads it a dozen times, and each build makes a scaled UIFont).
@MainActor private final class ThemeCache {
    struct Key: Equatable {
        var preset: ThemePreset
        var background: String
        var text: String
        var font: NoteFont
        var size: Double
        var dynamicType: DynamicTypeSize
    }
    private var key: Key?
    private var value: PaperTheme?

    func theme(_ next: Key) -> PaperTheme {
        if let value, key == next { return value }
        let built = PaperTheme(preset: next.preset, background: next.background, text: next.text,
                               font: next.font, size: next.size)
        key = next
        value = built
        return built
    }
}
