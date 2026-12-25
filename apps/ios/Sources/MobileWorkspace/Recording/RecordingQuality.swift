// The sample rate of new takes and its page in Settings → Recording.

import SwiftUI

/// How a new take is sampled (Settings → Recording). The journal is 16-bit
/// mono PCM, so its size while recording is set by the rate alone.
public enum RecordingQuality: String, CaseIterable, Identifiable, Sendable {
    case high, standard, voice
    public static let storageKey = "recordingQuality"
    public static var current: RecordingQuality {
        UserDefaults.standard.string(forKey: storageKey).flatMap(RecordingQuality.init) ?? .high
    }
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .high: "High"
        case .standard: "Standard"
        case .voice: "Voice"
        }
    }
    public var sampleRate: Double {
        switch self {
        case .high: 44100
        case .standard: 24000
        case .voice: 16000
        }
    }
    /// What the encoder accepts at the rate (64 kbit/s is refused at 16 kHz).
    static func bitRate(for sampleRate: Double) -> Int {
        sampleRate >= 32000 ? 64000 : sampleRate >= 22050 ? 48000 : 32000
    }
    /// While recording, and after Stop, per minute.
    public var detail: String {
        let journal = sampleRate * 2 * 60 / 1_000_000
        let saved = Double(Self.bitRate(for: sampleRate)) / 8 * 60 / 1_000_000
        return String(format: "%g kHz · %.1f MB/min while recording, %.2f MB/min saved",
                      sampleRate / 1000, journal, saved)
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
