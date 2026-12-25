// The player's row: under the date of a saved audio note, or beside the Record
// button on the page being written.

import SwiftUI

/// Play/Pause, the take's waveform (tap to seek) and its time.
struct AudioPlayerRow: View {
    let playback: AudioPlayback

    private func clock(_ time: TimeInterval) -> String {
        let seconds = Int(time.rounded(.down))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { playback.toggle() } label: {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 15))
                    .frame(width: 36, height: 36)
                    .background(Color(uiColor: .secondarySystemBackground), in: Circle())
                    .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.playing ? "Pause recording" : "Play recording")
            VStack(alignment: .leading, spacing: 6) {
                Canvas { context, size in
                    let step: CGFloat = 4
                    let bars = playback.bars
                    let slots = max(1, Int(size.width / step))
                    let played = playback.progress
                    for slot in 0..<slots {
                        let level: Float
                        if bars.isEmpty { level = 0 } else {
                            let low = slot * bars.count / slots
                            let high = max(low + 1, (slot + 1) * bars.count / slots)
                            level = bars[low..<min(high, bars.count)].max() ?? 0
                        }
                        let height = max(2, CGFloat(level) * size.height)
                        let x = CGFloat(slot) * step
                        let rect = CGRect(x: x, y: (size.height - height) / 2, width: 2, height: height)
                        let heard = played > 0 && (x + 1) / size.width <= played
                        context.fill(Path(roundedRect: rect, cornerRadius: 1),
                                     with: .color(heard ? Color(uiColor: .label) : Color(uiColor: .tertiaryLabel)))
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 32)
                .overlay {
                    GeometryReader { geometry in
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { location in
                                playback.seek(to: location.x / max(1, geometry.size.width))
                            }
                    }
                }
                .accessibilityHidden(true)
                Text(playback.position > 0 || playback.playing
                     ? "\(clock(playback.position)) / \(clock(playback.duration))"
                     : clock(playback.duration))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Recording length")
            }
        }
    }

}
