import AVFoundation

/// A take is written as linear PCM in CAF beside its destination while it
/// records. CAF leaves the data chunk's size open until close, so a file cut
/// off by a crash, a force quit or a dead battery stays readable up to the
/// last written buffer. Stop (or the next launch) encodes it into the AAC
/// `.m4a` the rest of the app expects and only then removes the journal.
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

public enum RecordingJournal {
    static func url(for destination: URL) -> URL { destination.appendingPathExtension("caf") }

    static func pcm(_ quality: RecordingQuality) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: quality.sampleRate, AVNumberOfChannelsKey: 1,
         AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    }

    static func aac(_ format: AVAudioFormat) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
         AVNumberOfChannelsKey: format.channelCount,
         AVEncoderBitRateKey: RecordingQuality.bitRate(for: format.sampleRate)]
    }

    /// True while a take's journal is still waiting to be encoded.
    public static func pending(for destination: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(for: destination).path)
    }

    /// Encodes a take left behind by an interrupted run into `destination`.
    /// A journal that cannot be read is moved aside (Application Support /
    /// Unreadable recordings) so it never blocks the next take.
    @discardableResult public static func recover(at destination: URL) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            let journal = url(for: destination)
            guard FileManager.default.fileExists(atPath: journal.path) else { return false }
            do { return try finalize(journal, into: destination) } catch {
                let aside = URL.applicationSupportDirectory.appendingPathComponent("Unreadable recordings")
                try? FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
                let name = "\(Int(Date().timeIntervalSince1970))-\(destination.deletingPathExtension().lastPathComponent).caf"
                try? FileManager.default.moveItem(at: journal, to: aside.appendingPathComponent(name))
                return false
            }
        }.value
    }

    /// The outbox retains the source on failure, including when protected data
    /// is temporarily unavailable. The caller owns retry and diagnostics.
    public static func finalizePending(at destination: URL) async throws -> Bool {
        try await Task.detached(priority: .userInitiated) {
            let journal = url(for: destination)
            do {
                _ = try FileManager.default.attributesOfItem(atPath: journal.path)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                do {
                    _ = try FileManager.default.attributesOfItem(atPath: destination.path)
                    return try AVAudioFile(forReading: destination).length > 0
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    return false
                }
            }
            return try finalize(journal, into: destination)
        }.value
    }

    /// True when `destination` holds a non-empty take afterwards. The journal
    /// is removed only once the encoded file is in place.
    static func finalize(_ journal: URL, into destination: URL) throws -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: journal.path) else { return readable(destination) }
        // A crash between the move and the removal below.
        if readable(destination) { try? files.removeItem(at: journal); return true }
        let input = try AVAudioFile(forReading: journal)
        guard input.length > 0 else { try files.removeItem(at: journal); return false }
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).encoding.m4a")
        defer { try? files.removeItem(at: temp) }
        try encode(input, to: temp)
        if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
        try files.moveItem(at: temp, to: destination)
        try files.removeItem(at: journal)
        return true
    }

    private static func readable(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return ((try? AVAudioFile(forReading: url))?.length ?? 0) > 0
    }

    /// The output closes (and its moov atom is written) when it goes out of scope.
    private static func encode(_ input: AVAudioFile, to url: URL) throws {
        let format = input.processingFormat
        let output = try AVAudioFile(forWriting: url, settings: aac(format),
                                     commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 15) else {
            throw CaptureFailure.message("Could not prepare the recording.")
        }
        while input.framePosition < input.length {
            try input.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
        }
    }
}
