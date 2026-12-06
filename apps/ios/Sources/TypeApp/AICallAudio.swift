import AVFoundation
import MobileWorkspace
import os

/// The microphone and the loudspeaker of an `AICall`: 16-bit mono PCM at the
/// model's rates both ways. Voice processing cancels the echo, so the model
/// does not hear itself on the speaker and interrupt its own answer.
///
/// Not on the main actor: the tap runs on an audio thread, and the model's
/// speech arrives on the socket's.
final class AICallAudio: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    /// What the model takes: 16-bit mono PCM.
    private let sent: AVAudioFormat
    /// What the player takes: the model's speech as floats.
    private let played: AVAudioFormat
    private let log: @Sendable (String) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var converter: AVAudioConverter?
    private var configurationChanges: NSObjectProtocol?
    /// Restarts after a configuration change, away from the engine's thread.
    private let restarts = DispatchQueue(label: "com.digital.type.swift.ai-call-audio")

    private struct State {
        var running = false
        /// Buffers scheduled on the player and not played yet.
        var queued = 0
        var lastSpeech = Date.distantPast
        /// The face reading the model's speech, while its screen is open.
        var face: AvatarFace?
        /// From the player's position to what is heard: output latency, in samples.
        var latency: Int64 = 0
        /// The model's first speech of the call has been logged.
        var heard = false
        /// The model's speech so far: chunks received and played out,
        /// samples, loudest sample (0…1).
        var chunks = 0
        var played = 0
        var samples = 0
        var peak: Float = 0
    }

    /// Microphone audio for the model, on the tap's thread.
    var onCapture: (@Sendable (Data) -> Void)?

    init(inputRate: Double, outputRate: Double, log: @escaping @Sendable (String) -> Void) {
        sent = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: inputRate, channels: 1, interleaved: true)!
        played = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1)!
        self.log = log
    }

    func start(inBackground: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP]
        // From the background iOS refuses a session that would interrupt
        // other audio ('!int'), as for a Lock Screen take.
        if inBackground { options.insert(.mixWithOthers) }
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
            try session.setActive(true)
        } catch {
            log("Voice chat session refused (\(QuickRecordingLog.describe(error))), trying the default mode")
            try session.setCategory(.playAndRecord, mode: .default, options: options)
            try session.setActive(true)
        }
        do {
            try engine.inputNode.setVoiceProcessingEnabled(true)
        } catch {
            log("No echo cancellation: \(QuickRecordingLog.describe(error))")
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: played)
        try tapMicrophone()
        engine.prepare()
        try engine.start()
        player.play()
        let latency = Int64((session.outputLatency + session.ioBufferDuration) * played.sampleRate)
        state.withLock {
            $0.running = true
            $0.latency = latency
        }
        // A route change (AirPods, a car) stops the engine and may change
        // the microphone's format. Voice processing also causes one right
        // after the start. The notification comes on the engine's own
        // thread: restarting from there hung on an iPhone XR (iOS 18.7),
        // after removing the tap, and the call stayed silent both ways.
        configurationChanges = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.restarts.async { [weak self] in self?.restart() }
        }
        log("Audio on \(session.currentRoute.outputs.first?.portName ?? "?"), mode \(session.mode.rawValue), "
            + "volume \(Int(session.outputVolume * 100))%")
        // After the restart the start causes (same queue): a short chime, so
        // the speaker can be told apart from the model's speech.
        restarts.asyncAfter(deadline: .now() + 1) { [weak self] in self?.chime() }
    }

    /// Two soft tones through the same player as the model's speech.
    private func chime() {
        guard state.withLock({ $0.running }) else { return }
        let rate = played.sampleRate
        let length = Int(rate * 0.36)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: played, frameCapacity: AVAudioFrameCount(length)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(length)
        for index in 0..<length {
            let t = Double(index) / rate
            let frequency = t < 0.18 ? 660.0 : 880.0
            let local = t.truncatingRemainder(dividingBy: 0.18)
            let envelope = min(1, local / 0.01) * min(1, (0.18 - local) / 0.04)
            channel[index] = Float(sin(2 * .pi * frequency * t) * 0.25 * envelope)
        }
        let running = engine.isRunning, playing = player.isPlaying
        player.scheduleBuffer(buffer) { [weak self] in self?.log("Chime played") }
        log("Chime queued; audio engine \(running ? "running" : "STOPPED"), player \(playing ? "playing" : "STOPPED")")
    }

    private func tapMicrophone() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CaptureFailure.message("The microphone is not available.")
        }
        converter = AVAudioConverter(from: format, to: sent)
        // Voice processing may hand over more than one channel.
        converter?.downmix = true
        // About 100 ms per message to the model.
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 10), format: format) {
            [weak self] buffer, _ in self?.captured(buffer)
        }
    }

    /// On `restarts`. The microphone may report no format for a moment
    /// after a change: a few more tries.
    private func restart(attempt: Int = 1) {
        guard state.withLock({ $0.running }) else { return }
        if attempt == 1 { log("Audio route changed") }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        // The output's format may have changed with the route (voice
        // processing changes it at the start): connect it again.
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        engine.connect(player, to: engine.mainMixerNode, format: played)
        do {
            try tapMicrophone()
            guard state.withLock({ $0.running }) else { return } // Hung up meanwhile.
            engine.prepare()
            try engine.start()
            player.play()
            let session = AVAudioSession.sharedInstance()
            let latency = Int64((session.outputLatency + session.ioBufferDuration) * played.sampleRate)
            state.withLock { $0.latency = latency }
            log("Audio restarted on \(session.currentRoute.outputs.first?.portName ?? "?")")
        } catch where attempt < 4 {
            restarts.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.restart(attempt: attempt + 1) }
        } catch {
            log("Could not restart audio: \(QuickRecordingLog.describe(error))")
        }
    }

    private func captured(_ buffer: AVAudioPCMBuffer) {
        guard let converter, let onCapture, buffer.frameLength > 0 else { return }
        let ratio = sent.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: sent, frameCapacity: capacity) else { return }
        final class Once: @unchecked Sendable { var given = false }
        let once = Once()
        nonisolated(unsafe) let input = buffer
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if once.given {
                status.pointee = .noDataNow
                return nil
            }
            once.given = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData else { return }
        onCapture(Data(bytes: samples[0], count: Int(output.frameLength) * 2))
    }

    /// The model's speech: 16-bit little-endian mono PCM at its output rate.
    func play(_ pcm: Data) {
        let frames = pcm.count / 2
        guard frames > 0, state.withLock({ $0.running }),
              let buffer = AVAudioPCMBuffer(pcmFormat: played, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        var peak: Float = 0
        pcm.withUnsafeBytes { raw in
            for index in 0..<frames {
                let value = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)))
                    / 32768
                channel[index] = value
                peak = max(peak, abs(value))
            }
        }
        let loudest = peak
        let (face, first) = state.withLock { state -> (AvatarFace?, Bool) in
            state.queued += 1
            state.lastSpeech = .now
            state.chunks += 1
            state.samples += frames
            state.peak = max(state.peak, loudest)
            defer { state.heard = true }
            return (state.face, !state.heard)
        }
        if first {
            log("Model speaking (\(pcm.count) bytes, peak \(String(format: "%.2f", loudest))); audio engine "
                + "\(engine.isRunning ? "running" : "STOPPED"), player \(player.isPlaying ? "playing" : "STOPPED")")
        }
        face?.speak(pcm, now: player.currentSample)
        player.scheduleBuffer(buffer) { [weak self] in
            self?.state.withLock {
                $0.queued = max(0, $0.queued - 1)
                $0.played += 1
            }
        }
    }

    /// The caller started talking over the model: what it had queued goes.
    func flush() {
        guard state.withLock({ $0.running }) else { return }
        player.stop()
        player.play()
        state.withLock { state -> AvatarFace? in
            state.queued = 0
            return state.face
        }?.flush()
    }

    /// The face to move with the model's speech, or nil to stop.
    func attach(_ face: AvatarFace?) {
        let old = state.withLock { state -> AvatarFace? in
            defer { state.face = face }
            return state.face
        }
        if let old, old !== face { old.detach() }
        face?.attach(rate: played.sampleRate) { [weak self] in self?.audibleSample() }
    }

    /// The sample of the model's speech now coming out of the speaker.
    private func audibleSample() -> Int64? {
        guard let sample = player.currentSample else { return nil }
        return sample - state.withLock { $0.latency }
    }

    /// Until the model's queued speech has played (a goodbye), at most `limit`.
    func waitUntilQuiet(limit: Duration) async {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while clock.now < deadline {
            let (queued, last) = state.withLock { ($0.queued, $0.lastSpeech) }
            if queued == 0, Date.now.timeIntervalSince(last) > 1.2 { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    func stop() {
        let wasRunning = state.withLock { state in
            defer { state.running = false }
            return state.running
        }
        guard wasRunning else { return }
        let summary = state.withLock { state in
            String(format: "Model speech: %d chunks, %d played out, %.1f s, peak %.2f", state.chunks, state.played,
                   Double(state.samples) / played.sampleRate, state.peak)
        }
        log(summary)
        state.withLock { state -> AvatarFace? in
            defer { state.face = nil }
            return state.face
        }?.detach()
        if let configurationChanges { NotificationCenter.default.removeObserver(configurationChanges) }
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
