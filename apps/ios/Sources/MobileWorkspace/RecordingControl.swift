import SwiftUI

struct RecordingControl: View {
    let microphone: CaptureMicrophone
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A quieter red than `.red`, so the control does not shout on the paper.
    private let tint = Color(uiColor: .systemRed).opacity(0.78)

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
                .padding(.trailing, 62 + 16)
                .transition(.opacity)
            }
            Button(action: action) {
                ZStack {
                    Circle().fill(.background)
                    Circle().strokeBorder(.secondary.opacity(0.45), lineWidth: 2)
                    RoundedRectangle(cornerRadius: microphone.recording ? 5 : 22)
                        .fill(tint)
                        .frame(width: microphone.recording ? 22 : 44, height: microphone.recording ? 22 : 44)
                }.frame(width: 62, height: 62).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(microphone.recording ? "Stop recording" : "Record")
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: microphone.recording)
    }
}
