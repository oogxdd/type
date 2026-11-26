import SwiftUI
import UIKit

/// Experimental idle looks for the record button, chosen from the menu.
/// Recording (red stop square) and the saved check are shared by all.
enum RecordButtonStyle: String, CaseIterable, Identifiable {
    case redDot, grayDot, mic, outline
    static let storageKey = "recordButtonStyle"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .redDot: "Red dot"
        case .grayDot: "Gray dot"
        case .mic: "Mic"
        case .outline: "Outline"
        }
    }
    var glyph: Bool { self == .mic || self == .outline }
}

/// Experimental mic glyph sizes for the Mic and Outline looks.
enum MicIconSize: String, CaseIterable, Identifiable {
    case large, medium, small
    static let storageKey = "micIconSize"
    var id: String { rawValue }
    var title: String { self == .large ? "Large" : self == .medium ? "Medium" : "Small" }
    var points: CGFloat { self == .large ? 24 : self == .medium ? 20 : 17 }
}

/// Experimental ways the mic returns after Stop (start stays as it is).
enum StopTransition: String, CaseIterable, Identifiable {
    /// The reverse of start: the square shrinks while the mic fades in.
    case mirror
    /// The square shrinks first; the mic fades in after a beat.
    /// Beat / fade: 0.16 / 0.18 s, 0.13 / 0.165 s (medium), 0.10 / 0.15 s (fast).
    case sequential, sequentialMedium, sequentialFast
    /// The mic grows in from slightly smaller while the square shrinks.
    case grow
    /// Nothing changes size: the square fades out as the mic fades in.
    case crossfade
    static let storageKey = "stopTransition"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mirror: "Mirror"
        case .sequential: "Sequential"
        case .sequentialMedium: "Seq. medium"
        case .sequentialFast: "Seq. fast"
        case .grow: "Grow"
        case .crossfade: "Crossfade"
        }
    }

    /// When, after Stop, the mic (and "Recording saved") start to appear,
    /// and how long they take to fade in.
    var beat: Double {
        switch self {
        case .sequential: 0.16
        case .sequentialMedium: 0.13
        case .sequentialFast: 0.10
        case .mirror, .grow, .crossfade: 0
        }
    }
    var fade: Double {
        switch self {
        case .sequential: 0.18
        case .sequentialMedium: 0.165
        case .sequentialFast: 0.15
        case .mirror, .grow, .crossfade: 0.2
        }
    }

    /// Insertion of the mic glyph after Stop; removal at start stays a fade.
    var micTransition: AnyTransition {
        let appear: AnyTransition
        switch self {
        case .mirror, .crossfade:
            return .opacity
        case .grow:
            appear = .scale(scale: 0.6).combined(with: .opacity)
        case .sequential, .sequentialMedium, .sequentialFast:
            appear = .opacity.animation(.easeOut(duration: fade).delay(beat))
        }
        return .asymmetric(insertion: appear, removal: .opacity)
    }

    /// The stop square grows in at start in every variant; at Stop it
    /// shrinks away, or fades in place in Crossfade.
    var squareTransition: AnyTransition {
        .asymmetric(insertion: .scale(scale: 0.01),
                    removal: self == .crossfade ? .opacity : .scale(scale: 0.01))
    }
}

/// How Stop confirms that the take was written.
enum SavedFeedback: String, CaseIterable, Identifiable {
    /// The button turns green with a check, then returns.
    case check
    /// The button keeps two states; "Recording saved" shows to its left.
    case label
    static let storageKey = "savedFeedback"
    var id: String { rawValue }
    var title: String { self == .check ? "Check" : "Label" }
}

struct RecordingControl: View {
    let microphone: CaptureMicrophone
    /// The page's finished take, played in the meter's slot.
    var playback: AudioPlayback? = nil
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Stop → green (closing) → check once the file is written → back to red.
    private enum Confirmation { case idle, closing, saved }
    @State private var confirmation = Confirmation.idle
    @State private var confirmationID = 0
    @State private var stoppedAt: ContinuousClock.Instant?
    @State private var labelDelay = 0.0
    @AppStorage(RecordButtonStyle.storageKey) private var style = RecordButtonStyle.mic
    @AppStorage(SavedFeedback.storageKey) private var feedback = SavedFeedback.label
    @AppStorage(MicIconSize.storageKey) private var micSize = MicIconSize.medium
    @AppStorage(StopTransition.storageKey) private var stopTransition = StopTransition.sequentialFast
    private let diameter: CGFloat = 62

    /// Quieter than `.red` / `.green`, so the control does not shout on the paper.
    private let tint = Color(uiColor: .systemRed).opacity(0.78)
    private let done = Color(uiColor: .systemGreen).opacity(0.85)
    private let gray = Color(uiColor: .systemGray3)

    var body: some View {
        // The button never moves: the meter is a separate layer that fades in
        // to its left, rather than a sibling that resizes the row.
        ZStack(alignment: .trailing) {
            if microphone.recording {
                VStack(alignment: .leading, spacing: 6) {
                    Canvas { context, size in
                        let step: CGFloat = 4
                        let samples = microphone.levels.suffix(Int(size.width / step))
                        for (offset, power) in samples.enumerated() {
                            let height = max(2, CGFloat(power) * size.height)
                            let x = size.width - CGFloat(samples.count - offset) * step
                            let rect = CGRect(x: x, y: (size.height - height) / 2, width: 2, height: height)
                            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(tint))
                        }
                    }
                    .frame(maxWidth: .infinity).frame(height: 32)
                    .accessibilityHidden(true)
                    let seconds = Int(microphone.elapsed)
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Recording duration")
                        .accessibilityValue(Duration.seconds(seconds).formatted())
                }
                .padding(.trailing, max(44, diameter) + 16)
                .transition(.opacity)
            } else if feedback == .label && confirmation == .saved {
                // Same slot as the timer: under where the meter was, left-aligned.
                VStack(alignment: .leading, spacing: 6) {
                    Color.clear.frame(height: 32)
                    Label("Recording saved", systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, max(44, diameter) + 16)
                // Appears in step with the mic, or as soon as the save lands
                // if that is later.
                .transition(.asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: stopTransition.fade).delay(labelDelay)),
                    removal: .opacity))
                .accessibilityHidden(true) // Announced separately.
            } else if let playback, playback.url != nil {
                AudioPlayerRow(playback: playback)
                    .padding(.trailing, max(44, diameter) + 16)
                    .transition(.opacity)
            }
            Button(action: action) {
                ZStack {
                    face
                    RoundedRectangle(cornerRadius: innerSize / (microphone.recording ? 4.4 : 2))
                        .fill(showsCheck ? done : idle && style == .grayDot ? gray : tint)
                        .frame(width: innerSize, height: innerSize)
                    if style.glyph && microphone.recording {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(tint)
                            .frame(width: (diameter * 0.355).rounded(), height: (diameter * 0.355).rounded())
                            .transition(stopTransition.squareTransition)
                    }
                    if style.glyph && idle {
                        Image(systemName: "mic")
                            .font(.system(size: micSize.points))
                            .foregroundStyle(style == .outline ? .secondary : .primary)
                            .transition(stopTransition.micTransition)
                    }
                    if showsCheck && confirmation == .saved {
                        Image(systemName: "checkmark")
                            .font(.system(size: (diameter * 0.32).rounded(), weight: .bold))
                            .foregroundStyle(.white)
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
                    }
                }
                .frame(width: diameter, height: diameter)
                .frame(width: max(44, diameter), height: max(44, diameter))
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(microphone.recording ? "Stop recording" : "Record")
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.15), value: microphone.recording)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.15), value: confirmation)
        .onChange(of: microphone.recording) { was, now in
            guard was, !now else { return }
            stoppedAt = .now
            confirmation = .closing
            settle(after: 2) // Give up quietly if the file never closes.
        }
        .onChange(of: microphone.savedTakes) {
            let elapsed = stoppedAt.map { (ContinuousClock.now - $0) / .seconds(1) } ?? .infinity
            labelDelay = max(0, stopTransition.beat - elapsed)
            confirmation = .saved
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            AccessibilityNotification.Announcement("Recording saved").post()
            settle(after: feedback == .check ? 0.9 : 1.6)
        }
    }

    private var showsCheck: Bool { feedback == .check && confirmation != .idle }
    private var idle: Bool { !microphone.recording && !showsCheck }

    /// Stop square while recording, a filled circle while confirming, and
    /// the style's own mark when idle (zero size where a glyph stands in).
    private var innerSize: CGFloat {
        let full = (diameter * 0.71).rounded()
        if microphone.recording { return style.glyph ? 0 : (diameter * 0.355).rounded() }
        if showsCheck { return full }
        switch style {
        case .redDot, .grayDot: return full
        case .mic, .outline: return 0
        }
    }

    @ViewBuilder private var face: some View {
        switch style {
        case .redDot, .grayDot:
            Circle().fill(.background)
            Circle().strokeBorder(.secondary.opacity(0.45), lineWidth: 2)
        case .outline:
            Circle().fill(.background)
            Circle().strokeBorder(.secondary.opacity(0.35), lineWidth: 1.5)
        case .mic:
            // Same chrome as the menu button.
            Circle().fill(Color(uiColor: .secondarySystemBackground))
            Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
        }
    }

    private func settle(after seconds: Double) {
        confirmationID += 1
        let id = confirmationID
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if id == confirmationID, !microphone.recording { confirmation = .idle }
        }
    }
}
