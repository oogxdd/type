import SwiftUI

struct RecordingControl: View {
    let microphone: CaptureMicrophone
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            if microphone.recording {
                VStack(alignment: .trailing, spacing: 4) {
                    Canvas { context, size in
                        let samples = microphone.levels
                        for (index, power) in samples.enumerated() {
                            let height = max(2, CGFloat(power) * size.height)
                            let rect = CGRect(x: size.width - CGFloat(samples.count - index) * 3,
                                              y: (size.height - height) / 2, width: 2, height: height)
                            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(.red))
                        }
                    }
                    .frame(width: 84, height: 20).accessibilityHidden(true)
                    let seconds = Int(microphone.elapsed)
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                        .font(.footnote.monospacedDigit())
                        .accessibilityLabel("Recording duration")
                        .accessibilityValue(Duration.seconds(seconds).formatted())
                }
            }
            Button(action: action) {
                ZStack {
                    Circle().fill(.background)
                    Circle().strokeBorder(.secondary, lineWidth: 2)
                    RoundedRectangle(cornerRadius: microphone.recording ? 5 : 25)
                        .fill(.red)
                        .frame(width: microphone.recording ? 24 : 50, height: microphone.recording ? 24 : 50)
                }.frame(width: 62, height: 62).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(microphone.recording ? "Stop recording" : "Record")
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: microphone.recording)
    }
}
