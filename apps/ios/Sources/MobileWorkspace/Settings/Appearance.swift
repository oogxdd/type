// The note's theme, font and size. `AppearanceSettingsView` edits them and
// `NoteTheme` reads them for the paper and the panels.

import CoreText
import SwiftUI
import UIKit

/// Device-local note appearance (Settings → Appearance): a theme preset or
/// custom colors, the note font and its size. Like React Native's
/// `appearance.ts`, none of it is synced with the notes.
enum AppearanceKey {
    static let preset = "themePreset"
    static let background = "themeBackground"
    static let text = "themeText"
    static let font = "noteFont"
    static let fontSize = "noteFontSize"
}

enum ThemePreset: String, CaseIterable, Identifiable {
    case system, light, paper, sepia, slate, black, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .paper: "Paper"
        case .sepia: "Sepia"
        case .slate: "Slate"
        case .black: "Black"
        case .custom: "Custom"
        }
    }
    /// Background and text, as hex; nil follows the system light/dark look.
    var colors: (background: String, text: String)? {
        switch self {
        case .system, .custom: nil
        case .light: ("#FFFFFF", "#18181B")
        case .paper: ("#FAF7F0", "#2B2620")
        case .sepia: ("#F4ECD8", "#5B4636")
        case .slate: ("#2B2F36", "#E4E4E7")
        case .black: ("#000000", "#F4F4F5")
        }
    }
}

enum NoteFont: String, CaseIterable, Identifiable {
    case system, serif, rounded, monospaced, intelOneMono
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "System"
        case .serif: "Serif"
        case .rounded: "Rounded"
        case .monospaced: "Monospaced"
        case .intelOneMono: "Intel One Mono"
        }
    }
    var detail: String {
        switch self {
        case .system: "Native and quiet"
        case .serif: "New York, a reading serif"
        case .rounded: "Soft geometric sans"
        case .monospaced: "SF Mono"
        case .intelOneMono: "Clear, legible monospace"
        }
    }

    /// The font at `size` points, scaled further by Dynamic Type.
    func uiFont(size: CGFloat) -> UIFont {
        let base: UIFont
        switch self {
        case .system: base = .systemFont(ofSize: size)
        case .serif, .rounded, .monospaced:
            let design: UIFontDescriptor.SystemDesign = self == .serif ? .serif : self == .rounded ? .rounded : .monospaced
            let descriptor = UIFont.systemFont(ofSize: size).fontDescriptor.withDesign(design)
            base = descriptor.map { UIFont(descriptor: $0, size: size) } ?? .systemFont(ofSize: size)
        case .intelOneMono:
            BundledFonts.register()
            base = UIFont(name: "IntelOneMono-Regular", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        }
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base)
    }
}

/// Fonts shipped in this framework (Intel One Mono, SIL OFL 1.1).
enum BundledFonts {
    private final class Marker {}
    private static let once: Void = {
        let bundle = Bundle(for: Marker.self)
        for url in bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()
    static func register() { _ = once }
}

/// What the paper, editor and panels draw with.
struct PaperTheme {
    var background: Color
    var text: UIColor
    var scheme: ColorScheme?
    var font: UIFont

    static let defaultFontSize = 17.0
    static let fontSizes = 13.0...28.0

    init(preset: ThemePreset, background: String, text: String, font: NoteFont, size: Double) {
        self.font = font.uiFont(size: size)
        let colors = preset == .custom ? (background, text) : preset.colors
        if let colors, let back = UIColor(hex: colors.0), let fore = UIColor(hex: colors.1) {
            self.background = Color(uiColor: back)
            self.text = fore
            scheme = back.isDark ? .dark : .light
        } else {
            self.background = Color(uiColor: .systemBackground)
            self.text = .label
            scheme = nil
        }
    }
}

extension UIColor {
    convenience init?(hex: String) {
        let digits = hex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var hex: String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        resolvedColor(with: .current).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// Relative luminance below the midpoint reads as a dark background.
    var isDark: Bool {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue < 0.5
    }
}
