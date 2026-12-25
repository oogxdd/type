import AVFoundation
import Foundation
import os

// The app's AI call on a Mac, without the app: the same provider files, a
// recorded question (or the microphone) in, a WAV file (or the speakers) out.
// See README.md.

let launched = ContinuousClock.now

func seconds(_ from: ContinuousClock.Instant = launched) -> Double {
    let parts = (ContinuousClock.now - from).components
    return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
}

func note(_ text: String) {
    FileHandle.standardError.write(Data(String(format: "%7.2f  %@\n", seconds(), text).utf8))
}

func fail(_ text: String) -> Never {
    note(text)
    exit(1)
}

struct Options {
    var model = AICallModel.current
    var voice: AICallVoiceChoice?
    var files: [URL] = []
    var gap = 6.0
    var limit = 40.0
    var microphone = false
    var echoCancellation = false
    var output = URL(fileURLWithPath: "reply.wav")
    var change: (at: Double, name: String)?
    var listVoices = false
    var patient = false
    var clone: (name: String, file: URL)?
    var deleteVoice: String?
    var mode = AICallMode.assistant
    var opening: String?
    /// A new scratch copy of the notes, without earlier conversations.
    var fresh = false
}

/// The call writes (transcripts, the memory), so it never gets the notes
/// themselves: a copy, kept between runs, so that one conversation can go on
/// from another. Copies of other folders than the made-up one do not stay in
/// the repository.
func scratchNotes(fresh: Bool) -> URL {
    let files = FileManager.default
    let environment = ProcessInfo.processInfo.environment
    guard let source = environment["AI_CALL_NOTES"] else { fail("AI_CALL_NOTES is not set. Run ./ai-call.") }
    let original = URL(fileURLWithPath: source, isDirectory: true).standardizedFileURL
    let made = original.path.hasSuffix("/Tools/ai-call/notes")
    let scratch = environment["AI_CALL_SCRATCH"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? (made ? original.deletingLastPathComponent().appendingPathComponent("build/scratch")
            : files.temporaryDirectory.appendingPathComponent("ai-call-scratch"))
    let copy = scratch.appendingPathComponent("notes")
    do {
        if fresh || !files.fileExists(atPath: copy.path) {
            try? files.removeItem(at: scratch)
            try files.createDirectory(at: scratch, withIntermediateDirectories: true)
            try files.copyItem(at: original, to: copy)
        }
    } catch { fail("Could not copy the notes: \(error.localizedDescription)") }
    setenv("AI_CALL_NOTES", copy.path, 1)
    setenv("AI_CALL_STATE", scratch.appendingPathComponent("calls").path, 1)
    return copy
}

func options() -> Options {
    var options = Options()
    var arguments = Array(CommandLine.arguments.dropFirst())
    func next(_ flag: String) -> String {
        guard !arguments.isEmpty else { fail("\(flag) needs a value") }
        return arguments.removeFirst()
    }
    var voice: String?, speed: Double?, style: String?
    while !arguments.isEmpty {
        let flag = arguments.removeFirst()
        switch flag {
        case "--model":
            let name = next(flag)
            guard let model = AICallModel(rawValue: name) else {
                fail("No model \(name). One of: " + AICallModel.allCases.map(\.rawValue).joined(separator: ", "))
            }
            options.model = model
        case "--voice": voice = next(flag)
        case "--speed": speed = Double(next(flag))
        case "--style": style = next(flag)
        case "--say": options.files.append(URL(fileURLWithPath: next(flag)))
        case "--gap": options.gap = Double(next(flag)) ?? options.gap
        case "--seconds": options.limit = Double(next(flag)) ?? options.limit
        case "--out": options.output = URL(fileURLWithPath: next(flag))
        case "--mic": options.microphone = true
        case "--echo-cancellation": options.echoCancellation = true
        case "--voices": options.listVoices = true
        case "--patient": options.patient = true
        case "--clone":
            let parts = next(flag).split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { fail("--clone NAME=FILE") }
            options.clone = (parts[0], URL(fileURLWithPath: parts[1]))
        case "--delete-voice": options.deleteVoice = next(flag)
        case "--talk": options.mode = .conversation
        case "--opening":
            options.opening = next(flag)
            options.mode = .conversation
        case "--fresh": options.fresh = true
        case "--change":
            let parts = next(flag).split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, let at = Double(parts[0]) else { fail("--change SECONDS=VOICE") }
            options.change = (at, parts[1])
        default: fail("Unknown option \(flag)")
        }
    }
    var choice = AICallVoiceChoice(voice: options.model.type.voices.first?.id ?? "")
    if let voice { choice.voice = voice }
    if let speed { choice.speed = speed }
    if let style { choice.style = style }
    options.voice = choice
    return options
}

/// `<VENDOR>_API_KEY` from the environment, else from
/// ~/.config/type-ai-call/keys.env (lines NAME=value).
func key(_ vendor: AICallVendor) -> String? {
    let name = vendor.rawValue.uppercased() + "_API_KEY"
    if let value = ProcessInfo.processInfo.environment[name], !value.isEmpty { return value }
    let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/type-ai-call/keys.env")
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
    for line in text.split(separator: "\n") {
        let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, parts[0] == name, !parts[1].isEmpty { return parts[1] }
    }
    return nil
}

/// A sound file as 16-bit mono PCM at `rate`.
func pcm(_ url: URL, rate: Double) throws -> Data {
    let file = try AVAudioFile(forReading: url)
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!
    guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
          let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity:
            AVAudioFrameCount(Double(file.length) * rate / file.processingFormat.sampleRate) + 1024),
          let converter = AVAudioConverter(from: file.processingFormat, to: format) else { return Data() }
    try file.read(into: input)
    nonisolated(unsafe) var given = false
    nonisolated(unsafe) let source = input
    var error: NSError?
    converter.convert(to: output, error: &error) { _, status in
        status.pointee = given ? .endOfStream : .haveData
        defer { given = true }
        return given ? nil : source
    }
    if let error { throw error }
    return Data(bytes: output.int16ChannelData![0], count: Int(output.frameLength) * 2)
}

func wav(_ pcm: Data, rate: Double) -> Data {
    var data = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    data.append(Data("RIFF".utf8)); put(UInt32(36 + pcm.count)); data.append(Data("WAVEfmt ".utf8))
    put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate) * 2); put(UInt16(2)); put(UInt16(16))
    data.append(Data("data".utf8)); put(UInt32(pcm.count)); data.append(pcm)
    return data
}

/// The Mac's microphone and speakers. Use headphones, or --echo-cancellation.
final class Sound: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    init(rate: Double) { format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)! }

    func start(inputRate: Double, echoCancellation: Bool, capture: @escaping @Sendable (Data) -> Void) throws {
        if echoCancellation { try engine.inputNode.setVoiceProcessingEnabled(true) }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let source = engine.inputNode.outputFormat(forBus: 0)
        let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: inputRate, channels: 1, interleaved: true)!
        guard source.sampleRate > 0, let converter = AVAudioConverter(from: source, to: target) else {
            throw AICallFailure(message: "The microphone is not available.")
        }
        if source.channelCount > 1 { converter.channelMap = [0] }
        engine.inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(source.sampleRate / 10), format: source) { buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * inputRate / source.sampleRate) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            nonisolated(unsafe) var given = false
            nonisolated(unsafe) let input = buffer
            converter.convert(to: output, error: nil) { _, status in
                status.pointee = given ? .noDataNow : .haveData
                defer { given = true }
                return given ? nil : input
            }
            if output.frameLength > 0 { capture(Data(bytes: output.int16ChannelData![0], count: Int(output.frameLength) * 2)) }
        }
        try engine.start()
        player.play()
    }

    func play(_ pcm: Data) {
        let frames = pcm.count / 2
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            for index in 0..<frames {
                buffer.floatChannelData![0][index] =
                    Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
            }
        }
        player.scheduleBuffer(buffer, completionHandler: nil)
    }

    func flush() { player.stop(); player.play() }
}

if CommandLine.arguments.dropFirst().first == "--test" { await runTalkTests() }
let chosen = options()
AICallModel.current = chosen.model
let vendor = chosen.model.vendor
let mocked = ProcessInfo.processInfo.environment["AI_CALL_MOCK_PORT"] != nil
guard let secret = key(vendor) ?? (mocked ? "mock-key" : nil) else {
    fail("No \(vendor.rawValue.uppercased())_API_KEY in the environment or ~/.config/type-ai-call/keys.env")
}

if chosen.listVoices {
    do {
        for voice in try await chosen.model.type.loadVoices(key: secret) { print("\(voice.id)\t\(voice.name)\t\(voice.detail)") }
        exit(0)
    } catch { fail(error.localizedDescription) }
}

if let clone = chosen.clone {
    do {
        let voice = try await chosen.model.type.cloneVoice(key: secret, name: clone.name, recording: clone.file)
        print("\(voice.id)\t\(voice.name)")
        exit(0)
    } catch { fail(error.localizedDescription) }
}
if let id = chosen.deleteVoice {
    do { try await chosen.model.type.deleteVoice(key: secret, id: id); exit(0) } catch { fail(error.localizedDescription) }
}

chosen.model.voice = chosen.voice!
let provider = chosen.model.provider(key: secret)
AICall.provider = provider
let sound = chosen.microphone ? Sound(rate: provider.outputRate) : nil
let scratch = scratchNotes(fresh: chosen.fresh)
let left = await AICallFiling.recover()
if !left.log.isEmpty { note("An earlier call: \(left.log.joined(separator: "; "))") }
let record = AICallRecord(mode: chosen.mode, model: chosen.model.title)
let transcript = record.transcript

struct Heard {
    var reply = Data()
    var flushes = 0
    /// When the last recorded question ended; nil once it was answered.
    var asked: ContinuousClock.Instant?
    var begun = false
}
let heard = OSAllocatedUnfairLock(initialState: Heard())

let hooks = AICallHooks(
    play: { data in
        sound?.play(data)
        let answer = heard.withLock { state -> Double? in
            state.reply.append(data)
            defer { state.asked = nil; state.begun = true }
            return state.asked.map { seconds($0) } ?? (state.begun ? nil : -1)
        }
        if let answer { note(answer < 0 ? "First speech" : String(format: "Answers %.2f s after the question", answer)) }
    },
    flush: {
        sound?.flush()
        heard.withLock { $0.flushes += 1 }
        note("Flush (barge-in)")
    },
    heard: { transcript.add($0, $1) },
    tool: { await AICallTools.run($0, $1) },
    log: { note($0) })

AICallIndex.prepare()
let notes = try await AICallNotes.open()
var context = AICallContext.load(chosen.mode, opening: chosen.opening, notes: notes)
if chosen.patient { context.patient = true }
if let name = chosen.opening, context.talk?.chosen == nil {
    fail("No opening \(name). There are: " + AICallInterview.load(notes).openings.map(\.name).joined(separator: ", "))
}
record.begin(profile: notes.profile, memory: AICallMemory(notes.projected(AICallMemory.path)?.text ?? ""),
             opening: context.talk?.chosen?.name)
note("Calling \(chosen.model.title), voice \(chosen.voice!.voice)")

if let sound {
    do {
        try sound.start(inputRate: provider.inputRate, echoCancellation: chosen.echoCancellation) { provider.send(audio: $0) }
    } catch { fail("Sound: \(error.localizedDescription)") }
} else {
    let questions = try chosen.files.map { try pcm($0, rate: provider.inputRate) }
    let chunk = Int(provider.inputRate / 10) * 2
    // Speaks after `gap` seconds of silence, like a caller who waits for an
    // answer; silence in between and after, in real time.
    Task.detached {
        var line = Data()
        var ends: [Int] = []
        for question in questions {
            line.append(Data(count: Int(chosen.gap * 10) * chunk))
            line.append(question)
            line.append(Data(count: (chunk - line.count % chunk) % chunk))
            ends.append(line.count)
        }
        // The clock starts with the session: audio sent before is dropped.
        var offset = 0
        var next = ContinuousClock.now
        while true {
            let piece = offset < line.count ? line.subdata(in: offset..<min(offset + chunk, line.count)) : Data(count: chunk)
            provider.send(audio: piece)
            offset += chunk
            if ends.contains(offset) {
                note("Question asked")
                heard.withLock { $0.asked = .now }
            }
            next += .milliseconds(100)
            try? await Task.sleep(until: next)
        }
    }
}
if let change = chosen.change {
    Task {
        try? await Task.sleep(for: .seconds(change.at))
        note("change_voice → \(AICall.changeVoice(name: change.name, speed: nil, style: nil))")
    }
}
let limit = chosen.microphone && chosen.limit == 40 ? Double(chosen.mode.limit.components.seconds) : chosen.limit
let timeout = Task {
    try await Task.sleep(for: .seconds(limit))
    note("Time is up")
    provider.close()
}
var failed = false
do { try await provider.run(context: context, hooks: hooks) } catch {
    note("Call failed: \(error.localizedDescription)")
    failed = true
}
timeout.cancel()
let (reply, flushes) = heard.withLock { ($0.reply, $0.flushes) }
note(String(format: "Call over: %.1f s of speech, %d flushes", Double(reply.count) / 2 / provider.outputRate, flushes))
if sound == nil {
    try wav(reply, rate: provider.outputRate).write(to: chosen.output)
    note("Speech in \(chosen.output.path)")
}
for turn in transcript.kept {
    print(turn.out ? "(left out)" : "\(turn.speaker == .caller ? "Я" : "ИИ"): \(turn.text)")
}
let filed = await AICallFiling.file(record.close())
note(filed.log.joined(separator: "; "))
for path in filed.paths { note("Filed: \(scratch.appendingPathComponent(path).path)") }
exit(failed ? 1 : 0)
