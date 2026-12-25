// The player for a page's recording. `PaperPage` owns it, `AudioPlayerRow`
// draws it.

import AVFoundation
import Observation

/// Plays the current page's finished take, Voice Memos style. The workspace
/// reloads it whenever the page, its audio or the recording state changes.
@Observable @MainActor final class AudioPlayback {
    private(set) var url: URL?
    private(set) var playing = false
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// Peak level per slice of the file, 0...1, for a static waveform.
    private(set) var bars: [Float] = []
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Never>?

    var progress: Double { duration > 0 ? min(1, position / duration) : 0 }

    /// Always starts over, because a page's audio keeps the same path.
    func load(_ next: URL?) {
        stop()
        loading?.cancel()
        url = next
        bars = []
        duration = 0
        guard let next else { return }
        loading = Task {
            let result = await Task.detached(priority: .userInitiated) { Self.analyze(next) }.value
            guard !Task.isCancelled, url == next else { return }
            duration = result.duration
            bars = result.bars
        }
    }

    func toggle() {
        if playing {
            player?.pause()
            playing = false
            ticking?.cancel()
            return
        }
        guard let url else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            if player == nil {
                let next = try AVAudioPlayer(contentsOf: url)
                next.prepareToPlay()
                next.currentTime = position
                player = next
                if duration == 0 { duration = next.duration }
            }
            guard let player, player.play() else { return }
            playing = true
            tick()
        } catch {
            playing = false
        }
    }

    func seek(to fraction: Double) {
        guard duration > 0 else { return }
        position = duration * min(1, max(0, fraction))
        player?.currentTime = position
    }

    /// Releases the file and the audio session (Record calls this first).
    func stop() {
        ticking?.cancel()
        ticking = nil
        let active = player != nil
        player?.stop()
        player = nil
        playing = false
        position = 0
        let session = AVAudioSession.sharedInstance()
        if active && session.category == .playback {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func tick() {
        ticking?.cancel()
        ticking = Task {
            while !Task.isCancelled, let player {
                if !player.isPlaying {
                    // Reached the end: rewind, ready to play again.
                    playing = false
                    position = 0
                    player.currentTime = 0
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                    return
                }
                position = player.currentTime
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    /// Reads the file in chunks, so a long take never sits in memory at once.
    nonisolated private static func analyze(_ url: URL) -> (duration: TimeInterval, bars: [Float]) {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return (0, []) }
        let format = file.processingFormat
        let duration = Double(file.length) / format.sampleRate
        let count = 200
        let perBar = max(1, Int(file.length) / count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else { return (duration, []) }
        var bars = [Float](repeating: 0, count: count)
        var sums = [Float](repeating: 0, count: count)
        var frames = [Int](repeating: 0, count: count)
        var index = 0
        while file.framePosition < file.length {
            do { try file.read(into: buffer) } catch { break }
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { break }
            for i in 0..<Int(buffer.frameLength) {
                let bar = min(count - 1, (index + i) / perBar)
                sums[bar] += samples[i] * samples[i]
                frames[bar] += 1
            }
            index += Int(buffer.frameLength)
        }
        for bar in 0..<count where frames[bar] > 0 {
            // Same scale as the live meter: -55 dB ... 0 dB.
            let power = 10 * log10(max(sums[bar] / Float(frames[bar]), 1e-10))
            bars[bar] = min(1, max(0, (power + 55) / 55))
        }
        return (duration, bars)
    }
}
