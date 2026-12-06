import AVFoundation
import MobileWorkspace
import os
import SwiftUI
import UniformTypeIdentifiers

/// The call with a face: the head talks with the model's voice while this
/// screen is open (iOS draws nothing for an app in the background, so the
/// voice goes on without it). Without a call, Test the Face speaks a phrase
/// in the system voice through the same path.
struct AICallScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var face: AvatarFace?
    @State private var rehearsal: AvatarRehearsal?
    @State private var problem: String?
    @State private var failure: String?
    @State private var importing = false
    @State private var head: URL? = FileManager.default.fileExists(atPath: AvatarStage.customHead.path)
        ? AvatarStage.customHead : nil
    private let status = AICallStatus.shared

    #if DEBUG
    /// For the Simulator: `-AICallFace` opens this screen at launch,
    /// `-AICallFaceTest` also runs Test the Face.
    static let openedAtLaunch = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-AICallFace") }
    private static let testAtLaunch = ProcessInfo.processInfo.arguments.contains("-AICallFaceTest")
    #else
    static let openedAtLaunch = false
    private static let testAtLaunch = false
    #endif

    private static let phrase = "Привет! Я посмотрела твои заметки за неделю. В понедельник ты хотел закончить "
        + "приложение, а в среду записал мысль про аватар. Рассказать подробнее?"

    var body: some View {
        ZStack(alignment: .bottom) {
            AvatarView(face: face, head: head) { problem = $0 }
                .ignoresSafeArea()
            // A shade at the bottom: the buttons stay readable and the bust's
            // cut edge fades out.
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.7), location: 0.45),
                                   .init(color: .black.opacity(0.92), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 330)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            VStack(spacing: 14) {
                if let message = failure ?? problem {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
                HStack(spacing: 14) {
                    if status.active {
                        Button(role: .destructive) { AICall.hangUp("the face screen") } label: {
                            Label("Hang Up", systemImage: "phone.down.fill").frame(maxWidth: .infinity)
                        }
                        .tint(.red)
                    } else {
                        Button { call() } label: {
                            Label("Call", systemImage: "phone.fill").frame(maxWidth: .infinity)
                        }
                        .tint(.green)
                        Button { rehearsal?.say(Self.phrase) } label: {
                            Label("Test the Face", systemImage: "face.smiling").frame(maxWidth: .infinity)
                        }
                        .tint(.gray)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding()
        }
        .overlay(alignment: .top) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.title3.weight(.semibold)).padding(12)
                }
                Spacer()
                Menu {
                    Button("Choose a Face (USDZ)…") { importing = true }
                    if head != nil { Button("Use the Built-in Face") { useBuiltIn() } }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).padding(12)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
        }
        .onAppear(perform: appear)
        .onDisappear(perform: disappear)
        .onChange(of: phase) { _, phase in
            // No drawing and no GPU work in the background.
            AICall.face = phase == .active ? face : nil
            if phase != .active { rehearsal?.stop() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.usdz]) { choose($0) }
        .statusBarHidden()
    }

    private func appear() {
        let face = face ?? AvatarFace { message in Task { @MainActor in AICallLog.add(message) } }
        self.face = face
        let rehearsal = rehearsal ?? AvatarRehearsal(face: face)
        self.rehearsal = rehearsal
        AICall.face = face
        if Self.testAtLaunch {
            Task {
                try? await Task.sleep(for: .seconds(3))
                rehearsal.say(Self.phrase)
            }
        }
    }

    private func disappear() {
        rehearsal?.stop()
        AICall.face = nil
        face?.detach()
    }

    private func call() {
        failure = nil
        rehearsal?.stop()
        Task {
            do { try await AICall.start() } catch { failure = error.localizedDescription }
        }
    }

    private func choose(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let target = AvatarStage.customHead
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: url, to: target)
            // A new URL each time, so the view loads the file again.
            head = nil
            Task { @MainActor in head = target }
        } catch {
            failure = "Could not use that file: \(error.localizedDescription)"
        }
    }

    private func useBuiltIn() {
        try? FileManager.default.removeItem(at: AvatarStage.customHead)
        head = nil
    }
}

/// Test the Face: a phrase in the system's Russian voice, played and read by
/// the face like a call's voice, with no call and no API.
final class AvatarRehearsal: @unchecked Sendable {
    private let face: AvatarFace
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let synthesizer = AVSpeechSynthesizer()
    private let state = OSAllocatedUnfairLock(initialState: (format: AVAudioFormat?.none, speaking: false))

    init(face: AvatarFace) {
        self.face = face
        engine.attach(player)
    }

    func say(_ text: String) {
        stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            Task { @MainActor in AICallLog.add("Face test: no audio session: \(error.localizedDescription)") }
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "ru-RU")
        state.withLock { $0.speaking = true }
        synthesizer.write(utterance) { [weak self] buffer in
            guard let self, let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else { return }
            self.play(pcm)
        }
    }

    private func play(_ buffer: AVAudioPCMBuffer) {
        guard state.withLock({ $0.speaking }), let mono = Self.floats(buffer) else { return }
        let format = mono.format
        let started = state.withLock { state -> Bool in
            defer { state.format = format }
            return state.format?.sampleRate == format.sampleRate
        }
        if !started {
            engine.connect(player, to: engine.mainMixerNode, format: format)
            do { try engine.start() } catch { return }
            player.play()
            face.attach(rate: format.sampleRate) { [weak self] in self?.player.currentSample }
        }
        let samples = Int(mono.frameLength)
        var pcm = Data(count: samples * 2)
        pcm.withUnsafeMutableBytes { raw in
            let channel = mono.floatChannelData![0]
            for index in 0..<samples {
                let value = Int16(max(-1, min(1, channel[index])) * 32767)
                raw.storeBytes(of: value.littleEndian, toByteOffset: index * 2, as: Int16.self)
            }
        }
        face.speak(pcm, now: player.currentSample)
        player.scheduleBuffer(mono)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        let wasSpeaking = state.withLock { state in
            defer { state = (nil, false) }
            return state.speaking
        }
        guard wasSpeaking else { return }
        player.stop()
        engine.stop()
        face.detach()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The synthesizer's buffer as standard float mono at its own rate.
    private static func floats(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let rate = buffer.format.sampleRate
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let target = out.floatChannelData?[0] else { return nil }
        out.frameLength = buffer.frameLength
        let count = Int(buffer.frameLength)
        if let source = buffer.floatChannelData?[0] {
            target.update(from: source, count: count)
        } else if let source = buffer.int16ChannelData?[0] {
            let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
            for index in 0..<count { target[index] = Float(source[index * stride]) / 32768 }
        } else {
            return nil
        }
        return out
    }
}

extension AVAudioPlayerNode {
    /// The sample the player is at since it last started playing; nil when
    /// it is not rendering.
    var currentSample: Int64? {
        guard let render = lastRenderTime, render.isSampleTimeValid,
              let time = playerTime(forNodeTime: render) else { return nil }
        return time.sampleTime
    }
}
