import AVFoundation
import Observation
import UIKit

/// Session activation, AAC finalization and audio-route changes can all block.
private actor RecordingDevice {
    private var recorder: AVAudioRecorder?

    func start(at url: URL) throws {
        guard recorder == nil, !FileManager.default.fileExists(atPath: url.path) else {
            throw CaptureFailure.message("Save the previous recording before starting another.")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record)
        try session.setActive(true)
        do {
            let device = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000
            ])
            device.isMeteringEnabled = true
            guard device.record() else {
                device.deleteRecording()
                throw CaptureFailure.message("Could not start recording.")
            }
            recorder = device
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

    /// True when a recording was closed into a non-empty file.
    func stop() -> Bool {
        guard let recorder else { return false }
        let url = recorder.url
        recorder.stop()
        self.recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 ?? 0) > 0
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

    public static func interruptionBegan(_ notification: Notification) -> Bool {
        (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
            == AVAudioSession.InterruptionType.began.rawValue
    }

    public func start(destination: () throws -> URL) async throws {
        guard request == nil else { return }
        let token = UUID()
        request = token
        defer { if !recording && request == token { request = nil } }
        await finishing?.value
        guard request == token else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw CaptureFailure.message("Allow microphone access in iOS Settings to record.")
        }
        guard request == token, UIApplication.shared.applicationState != .background else { return }
        let url = try destination()
        try await device.start(at: url)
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
    @discardableResult public func stop() -> Task<Void, Never>? {
        guard request != nil else { return finishing }
        request = nil
        recording = false
        sampling?.cancel()
        sampling = nil
        let previous = finishing
        finishing = Task { [device] in
            await previous?.value
            if await device.stop() { savedTakes += 1 }
        }
        return finishing
    }
}
