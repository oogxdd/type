import AVFoundation
import Observation
import UIKit

/// Session activation, AAC finalization and audio-route changes can all block.
private actor RecordingDevice {
    private var recorder: AVAudioRecorder?
    private var destination: URL?

    func start(at url: URL, quality: RecordingQuality, inBackground: Bool) throws {
        let journal = RecordingJournal.url(for: url)
        let files = FileManager.default
        guard recorder == nil, !files.fileExists(atPath: url.path), !files.fileExists(atPath: journal.path) else {
            throw CaptureFailure.message("Save the previous recording before starting another.")
        }
        let session = AVAudioSession.sharedInstance()
        // With the `audio` background mode, an active record session keeps
        // the take going in the background and on the Lock Screen.
        if inBackground {
            // From the background iOS refuses a session that would interrupt
            // other audio ('!int'); a mixable one may start. Other audio
            // keeps playing, so the microphone may pick it up.
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers])
        } else {
            try session.setCategory(.record, mode: .default)
        }
        try session.setActive(true)
        do {
            let device = try AVAudioRecorder(url: journal, settings: RecordingJournal.pcm(quality))
            device.isMeteringEnabled = true
            guard device.record() else {
                device.deleteRecording()
                throw CaptureFailure.message("Could not start recording.")
            }
            recorder = device
            destination = url
        } catch {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }

    func sample() -> (duration: TimeInterval, power: Float)? {
        guard let recorder else { return nil }
        recorder.updateMeters()
        return (recorder.currentTime, recorder.averagePower(forChannel: 0))
    }

    /// True when a recording was closed and encoded into a non-empty file.
    /// A journal that fails to encode stays for `RecordingJournal.recover`.
    func stop(encode: Bool) -> Bool {
        guard let recorder, let destination else { return false }
        recorder.stop()
        self.recorder = nil
        self.destination = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard encode else { return false }
        return (try? RecordingJournal.finalize(recorder.url, into: destination)) ?? false
    }
}

/// Background time for work that must finish after the audio session ends
/// (a Lock Screen Stop or an interruption leaves the app in the background).
@MainActor public final class BackgroundGrace {
    private var token = UIBackgroundTaskIdentifier.invalid
    public init(_ name: String, onExpiration: @escaping @MainActor () -> Void = {}) {
        token = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                self?.end()
                onExpiration()
            }
        }
    }
    public func end() {
        guard token != .invalid else { return }
        UIApplication.shared.endBackgroundTask(token)
        token = .invalid
    }
}

@Observable @MainActor public final class CaptureMicrophone {
    public init() {}
    public private(set) var recording = false
    private(set) var elapsed: TimeInterval = 0
    private(set) var levels: [Float] = []
    /// Increments each time a take is closed into a non-empty file.
    private(set) var savedTakes = 0
    private let device = RecordingDevice()
    @ObservationIgnored private var sampling: Task<Void, Never>?
    @ObservationIgnored private var finishing: Task<Void, Never>?
    @ObservationIgnored private var request: UUID?

    nonisolated public static func interruptionBegan(_ notification: Notification) -> Bool {
        (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
            == AVAudioSession.InterruptionType.began.rawValue
    }

    /// `inBackground` is for an `AudioRecordingIntent` (Lock Screen, Control
    /// Center): iOS lets only such an intent start the microphone while the
    /// app is in the background. Elsewhere a start that lands there is dropped.
    public func start(inBackground: Bool = false, destination: () throws -> URL) async throws {
        guard request == nil else { return }
        let token = UUID()
        request = token
        defer { if !recording && request == token { request = nil } }
        await finishing?.value
        guard request == token else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw CaptureFailure.message("Allow microphone access in iOS Settings to record.")
        }
        guard request == token, inBackground || UIApplication.shared.applicationState != .background else { return }
        let url = try destination()
        let background = UIApplication.shared.applicationState == .background
        try await device.start(at: url, quality: RecordingQuality.current, inBackground: background)
        guard request == token else { return } // stop() already queued the close.
        elapsed = 0
        levels = []
        recording = true
        sampling = Task {
            while !Task.isCancelled, let sample = await device.sample(), request == token {
                elapsed = sample.duration
                // ~12 s at 75 ms: enough to fill a full-width meter.
                if levels.count >= 160 { levels.removeFirst() }
                levels.append(min(1, max(0, (sample.power + 55) / 55)))
                try? await Task.sleep(for: .milliseconds(75))
            }
        }
    }

    /// Changes the button in the tap handler. File consumers and subsequent
    /// starts await the same close before reading or moving the AAC file.
    @discardableResult public func stop(encode: Bool = true) -> Task<Void, Never>? {
        guard request != nil else { return finishing }
        request = nil
        recording = false
        sampling?.cancel()
        sampling = nil
        let previous = finishing
        let grace = BackgroundGrace("Save recording")
        finishing = Task { [device] in
            defer { grace.end() }
            await previous?.value
            if await device.stop(encode: encode) { savedTakes += 1 }
        }
        return finishing
    }
}
