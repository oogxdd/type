import CoreML
import Foundation
import os

/// ARKit's 52 blendshapes in the order wav2arkit outputs them.
enum FaceShapes {
    static let names = [
        "browDownLeft", "browDownRight", "browInnerUp", "browOuterUpLeft", "browOuterUpRight",
        "cheekPuff", "cheekSquintLeft", "cheekSquintRight",
        "eyeBlinkLeft", "eyeBlinkRight", "eyeLookDownLeft", "eyeLookDownRight",
        "eyeLookInLeft", "eyeLookInRight", "eyeLookOutLeft", "eyeLookOutRight",
        "eyeLookUpLeft", "eyeLookUpRight", "eyeSquintLeft", "eyeSquintRight",
        "eyeWideLeft", "eyeWideRight",
        "jawForward", "jawLeft", "jawOpen", "jawRight",
        "mouthClose", "mouthDimpleLeft", "mouthDimpleRight", "mouthFrownLeft", "mouthFrownRight",
        "mouthFunnel", "mouthLeft", "mouthLowerDownLeft", "mouthLowerDownRight",
        "mouthPressLeft", "mouthPressRight", "mouthPucker", "mouthRight",
        "mouthRollLower", "mouthRollUpper", "mouthShrugLower", "mouthShrugUpper",
        "mouthSmileLeft", "mouthSmileRight", "mouthStretchLeft", "mouthStretchRight",
        "mouthUpperUpLeft", "mouthUpperUpRight",
        "noseSneerLeft", "noseSneerRight", "tongueOut",
    ]
    static let count = names.count
    static let index = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
    static func at(_ name: String) -> Int { index[name]! }

    /// The ARKit weight that drives a mesh's blend shape: its own name, or
    /// a half of one ARKit splits no further (browInnerUpLeft → browInnerUp).
    static func driver(of target: String) -> Int? {
        if let exact = index[target] { return exact }
        for side in ["Left", "Right", "_L", "_R"] where target.hasSuffix(side) {
            if let whole = index[String(target.dropLast(side.count))] { return whole }
        }
        return nil
    }
}

/// The face's reading of what the model says. The model's speech is placed
/// on the speaker's timeline as it is queued (`speak`), and `now()` gives the
/// 52 ARKit weights for the moment the speaker is playing.
///
/// wav2arkit (`Wav2ARKit.mlmodelc`, Core ML) reads 1 s windows of 16 kHz
/// audio: half a second already read as context, half a second new, 15
/// frames (30 fps) out. Until a frame exists (the first half second of an
/// answer, or no model in the build) the mouth follows the voice's loudness.
///
/// Thread-safe: the socket's thread queues speech, the main thread reads
/// weights, a serial queue runs the model.
final class AvatarFace: @unchecked Sendable {
    struct Moment {
        var weights: [Float]
        /// Loudness of the voice now, 0…1.
        var loudness: Float
    }

    private static let modelRate = 16_000.0
    private static let window = 16_000
    private static let step = 8_000
    private static let framesPerStep = 15
    /// A pause longer than this starts a new run of speech (fresh context).
    private static let pause = 0.3

    private struct Run {
        let id: Int
        /// Where it starts on the speaker's timeline, in speaker samples.
        let origin: Int64
        /// The speech resampled to 16 kHz.
        var audio: [Float] = []
        var frames: [[Float]] = []
        /// Frames from whole windows; the ones after are from a window padded
        /// with silence (the end of an answer) and get redone if more comes.
        var settled = 0
        var lastAudio = Date.now
    }

    private struct State {
        var rate = 24_000.0
        var clock: (@Sendable () -> Int64?)?
        var runs: [Run] = []
        var nextID = 0
        /// Where the queued speech ends on the speaker's timeline.
        var end: Int64 = 0
        var lastNow: Int64 = 0
        /// Resampling to 16 kHz: where the next output sample falls relative
        /// to the next chunk, and the chunk before's last sample.
        var position = 0.0
        var previous: Float = 0
        var busy = false
        var generation = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "com.digital.type.swift.avatar-face", qos: .userInitiated)
    /// Only on `queue`.
    private var model: MLModel?
    private let log: @Sendable (String) -> Void
    private let timing = OSAllocatedUnfairLock(initialState: (count: 0, total: 0.0))

    /// Whether this build carries the lip model.
    static var bundledModel: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Avatar/Wav2ARKit.mlmodelc", isDirectory: true)
            .existingDirectory
    }

    init(log: @escaping @Sendable (String) -> Void) {
        self.log = log
        queue.async { [weak self] in self?.loadModel() }
    }

    private func loadModel() {
        guard let url = Self.bundledModel else {
            return log("Face: no lip model in this build, the mouth follows loudness")
        }
        let started = Date.now
        do {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .all
            let loaded = try MLModel(contentsOf: url, configuration: configuration)
            model = loaded
            log(String(format: "Face: lip model loaded in %.1f s", Date.now.timeIntervalSince(started)))
            kick()
        } catch {
            log("Face: lip model failed to load: \(error.localizedDescription)")
        }
    }

    /// Starts over on a new speaker: its sample rate and its clock (the
    /// sample now audible).
    func attach(rate: Double, clock: @escaping @Sendable () -> Int64?) {
        state.withLock { state in
            state = State()
            state.rate = rate
            state.clock = clock
        }
    }

    func detach() {
        state.withLock { state in
            state.generation += 1
            state.runs = []
            state.clock = nil
        }
    }

    /// The speaker was cut off (the caller talked over the model): its
    /// timeline restarts at zero.
    func flush() {
        state.withLock { state in
            state.generation += 1
            state.runs = []
            state.end = 0
            state.lastNow = 0
            state.position = 0
            state.previous = 0
        }
    }

    /// Speech just queued on the speaker: 16-bit mono PCM at the attached
    /// rate. `now` is the speaker's current sample (nil when not known).
    func speak(_ pcm: Data, now: Int64?) {
        let count = pcm.count / 2
        guard count > 1 else { return }
        let samples = pcm.withUnsafeBytes { raw in
            (0..<count).map { index in
                Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
            }
        }
        state.withLock { state in
            let rate = state.rate
            if let now, now + Int64(rate / 2) < state.lastNow { // The speaker restarted.
                state.runs = []
                state.end = 0
            }
            if let now { state.lastNow = now }
            let start = max(now ?? state.end, state.end)
            let lastEnd = state.runs.last.map { $0.origin + Int64(Double($0.audio.count) / Self.modelRate * rate) }
            if let lastEnd, Double(start - lastEnd) <= Self.pause * rate, !state.runs.isEmpty {
                let gap = Int(Double(max(0, start - lastEnd)) / rate * Self.modelRate)
                if gap > 0 {
                    state.runs[state.runs.count - 1].audio.append(contentsOf: repeatElement(0, count: gap))
                    state.position = 0
                    state.previous = 0
                }
            } else {
                state.runs.append(Run(id: state.nextID, origin: start))
                state.nextID += 1
                state.position = 0
                state.previous = 0
            }
            // Linear resampling to 16 kHz, continuous across chunks.
            let stride = rate / Self.modelRate
            var position = state.position
            var resampled: [Float] = []
            resampled.reserveCapacity(Int(Double(count) / stride) + 2)
            while position < Double(count - 1) {
                let index = Int(position.rounded(.down))
                let fraction = Float(position - Double(index))
                let a = index < 0 ? state.previous : samples[index]
                let b = samples[index + 1]
                resampled.append(a + (b - a) * fraction)
                position += stride
            }
            state.position = position - Double(count)
            state.previous = samples[count - 1]
            let last = state.runs.count - 1
            state.runs[last].audio.append(contentsOf: resampled)
            state.runs[last].lastAudio = .now
            state.end = start + Int64(count)
            // Keep the last few seconds of runs.
            let horizon = (now ?? start) - Int64(rate * 3)
            let current = state.runs.last?.id
            state.runs.removeAll { run in
                run.id != current && run.origin + Int64(Double(run.audio.count) / Self.modelRate * rate) < horizon
            }
        }
        kick()
        // The end of an answer: read the last part once no more comes.
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.kick() }
    }

    /// The weights for the moment the speaker is playing, or nil in silence.
    func now() -> Moment? {
        // The clock takes the speaker's lock: not under this one.
        guard let clock = state.withLock({ $0.clock }), let sample = clock() else { return nil }
        return state.withLock { state -> Moment? in
            let rate = state.rate
            guard let run = state.runs.last(where: { $0.origin <= sample }) else { return nil }
            let seconds = Double(sample - run.origin) / rate
            let position = seconds * Self.modelRate
            guard position < Double(run.audio.count) else { return nil }
            let loudness = Self.loudness(run.audio, around: Int(position))
            let frame = seconds * 30
            let index = Int(frame)
            if index + 1 < run.frames.count {
                let a = run.frames[index], b = run.frames[index + 1]
                let t = Float(frame - Double(index))
                return Moment(weights: zip(a, b).map { $0 + ($1 - $0) * t }, loudness: loudness)
            }
            if index < run.frames.count { return Moment(weights: run.frames[index], loudness: loudness) }
            return Moment(weights: Self.fallback(loudness), loudness: loudness)
        }
    }

    private static func loudness(_ audio: [Float], around center: Int) -> Float {
        let lo = max(0, center - 400), hi = min(audio.count, center + 400)
        guard hi > lo else { return 0 }
        var sum: Float = 0
        for index in lo..<hi { sum += audio[index] * audio[index] }
        let rms = (sum / Float(hi - lo)).squareRoot()
        return min(1, max(0, (rms - 0.008) * 7))
    }

    /// A mouth that opens with the voice: roughly how wav2arkit moves it.
    private static func fallback(_ loudness: Float) -> [Float] {
        var weights = [Float](repeating: 0, count: FaceShapes.count)
        weights[FaceShapes.at("jawOpen")] = loudness * 0.22
        weights[FaceShapes.at("mouthLowerDownLeft")] = loudness * 0.6
        weights[FaceShapes.at("mouthLowerDownRight")] = loudness * 0.6
        weights[FaceShapes.at("mouthUpperUpLeft")] = loudness * 0.2
        weights[FaceShapes.at("mouthUpperUpRight")] = loudness * 0.2
        return weights
    }

    // MARK: The model

    private struct Job {
        let generation: Int
        let run: Int
        let step: Int
        let window: [Float]
        /// How many of the window's second-half frames carry speech.
        let frames: Int
        let whole: Bool
    }

    private func kick() {
        queue.async { [weak self] in self?.runNext() }
    }

    private func runNext() {
        guard let model else { return }
        guard let job = nextJob() else { return }
        let started = Date.now
        let frames: [[Float]]
        do {
            frames = try predict(model, job.window)
        } catch {
            state.withLock { $0.busy = false }
            return log("Face: the lip model failed: \(error.localizedDescription)")
        }
        record(Date.now.timeIntervalSince(started))
        state.withLock { state in
            state.busy = false
            guard state.generation == job.generation,
                  let index = state.runs.firstIndex(where: { $0.id == job.run }) else { return }
            var run = state.runs[index]
            let first = job.step * Self.framesPerStep
            guard run.settled == first else { return }
            run.frames.removeSubrange(min(first, run.frames.count)...)
            run.frames.append(contentsOf: frames[Self.framesPerStep..<(Self.framesPerStep + job.frames)])
            if job.whole { run.settled = first + Self.framesPerStep }
            state.runs[index] = run
        }
        kick()
    }

    /// The next window to read: the oldest run with a whole new half second,
    /// or with a tail no more audio has come for.
    private func nextJob() -> Job? {
        state.withLock { state -> Job? in
            guard !state.busy else { return nil }
            for run in state.runs {
                let step = run.settled / Self.framesPerStep
                let start = step * Self.step
                let available = run.audio.count - start
                let whole = available >= Self.step
                let quiet = Date.now.timeIntervalSince(run.lastAudio) > 0.15
                let tailFrames = Int((Double(max(0, available)) * 30 / Self.modelRate).rounded(.up))
                let pending = whole || (quiet && available > 0
                    && run.frames.count < run.settled + min(tailFrames, Self.framesPerStep))
                guard pending else { continue }
                var window = [Float](repeating: 0, count: Self.window)
                let from = start - Self.step
                for offset in 0..<Self.window {
                    let index = from + offset
                    if index >= 0, index < run.audio.count { window[offset] = run.audio[index] }
                }
                state.busy = true
                return Job(generation: state.generation, run: run.id, step: step, window: window,
                           frames: whole ? Self.framesPerStep : min(tailFrames, Self.framesPerStep), whole: whole)
            }
            return nil
        }
    }

    private func predict(_ model: MLModel, _ window: [Float]) throws -> [[Float]] {
        let input = try MLMultiArray(shape: [1, NSNumber(value: Self.window)], dataType: .float32)
        window.withUnsafeBufferPointer { source in
            input.withUnsafeMutableBufferPointer(ofType: Float.self) { target, _ in
                _ = target.initialize(from: source)
            }
        }
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": input]))
        guard let array = output.featureValue(for: "blendshapes")?.multiArrayValue else {
            throw FaceFailure.noOutput
        }
        let shaped = MLShapedArray<Float>(converting: array)
        let frames = shaped.shape[1], shapes = shaped.shape[2]
        let scalars = shaped.scalars
        return (0..<frames).map { frame in Array(scalars[(frame * shapes)..<((frame + 1) * shapes)]) }
    }

    private func record(_ seconds: Double) {
        let report = timing.withLock { timing -> Double? in
            timing.count += 1
            timing.total += seconds
            guard timing.count == 4 || timing.count % 100 == 0 else { return nil }
            return timing.total / Double(timing.count)
        }
        if let report { log(String(format: "Face: a 1 s window takes %.0f ms", report * 1000)) }
    }
}

private enum FaceFailure: LocalizedError {
    case noOutput
    var errorDescription: String? { "The lip model gave no blendshapes." }
}

private extension URL {
    var existingDirectory: URL? {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue ? self : nil
    }
}
