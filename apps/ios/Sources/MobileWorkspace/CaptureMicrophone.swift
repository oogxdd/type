import AVFoundation
import Observation
import UIKit

@Observable @MainActor public final class CaptureMicrophone {
    public init() {}
    private var recorder: AVAudioRecorder?
    public var recording: Bool { recorder != nil }

    public func start(at url: URL) async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw CaptureFailure.message("Allow microphone access in iOS Settings to record.")
        }
        guard UIApplication.shared.applicationState == .active else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record)
        try session.setActive(true)
        do {
            let device = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000
            ])
            guard device.record() else {
                device.deleteRecording()
                throw CaptureFailure.message("Could not start recording.")
            }
            recorder = device
        } catch {
            try? session.setActive(false)
            throw error
        }
    }

    public func stop() {
        guard let recorder else { return }
        recorder.stop()
        self.recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false)
    }
}
