import Foundation
import Testing
@testable import TypeDomain

@Test func onlyAnExplicitAssemblyAIFolderWithAKeyUploads() {
    #expect(TranscriptionSetup(settingsMode: "assemblyai", hasKey: true).transcribesHere)
    #expect(!TranscriptionSetup(settingsMode: "assemblyai", hasKey: false).transcribesHere)
    #expect(TranscriptionSetup(settingsMode: "assemblyai", hasKey: false).needsKey)
    // Not chosen (core's legacy fallback would say AssemblyAI), native, desktop, off.
    for mode in [nil, "native", "desktop", "off", "server", "unknown"] {
        let setup = TranscriptionSetup(settingsMode: mode, hasKey: true)
        #expect(!setup.transcribesHere)
        #expect(!setup.needsKey)
    }
    #expect(TranscriptionSetup(settingsMode: "unknown", hasKey: true).mode == nil)
}

@Test func statusLinesStayQuietAndFollowTheMode() {
    let phone = TranscriptionSetup(mode: .assemblyai, hasKey: true)
    #expect(phone.statusLine(status: "completed", error: nil) == nil)
    #expect(phone.statusLine(status: "processing", error: nil) == "Transcribing…")
    #expect(phone.statusLine(status: "queued", error: nil) == "Transcribing…")
    #expect(phone.statusLine(status: "processing", error: "offline") == "Transcription paused, resumes later")
    #expect(phone.statusLine(status: "pending", error: "offline") == "Transcription paused, resumes later")
    #expect(phone.statusLine(status: "pending", error: nil) == "Waiting to transcribe")
    #expect(phone.statusLine(status: nil, error: nil) == "Waiting to transcribe")
    #expect(phone.statusLine(status: "failed", error: "Invalid API key") == "Transcription failed")
    #expect(TranscriptionSetup(mode: .assemblyai, hasKey: false).statusLine(status: "pending", error: nil)
        == "Needs an AssemblyAI key")
    #expect(TranscriptionSetup(mode: .desktop, hasKey: true).statusLine(status: "pending", error: nil)
        == "Waiting for the desktop")
    // The relay transcribes; a key on this phone changes nothing.
    #expect(TranscriptionSetup(settingsMode: "server", hasKey: true).statusLine(status: "pending", error: nil)
        == "Waiting for the server")
    #expect(TranscriptionSetup(mode: .server, hasKey: false).statusLine(status: "failed", error: "Relay: refused")
        == "Transcription failed")
    #expect(TranscriptionSetup(mode: .off, hasKey: false).statusLine(status: "pending", error: nil) == "Not transcribed")
    #expect(TranscriptionSetup(mode: .native, hasKey: false).statusLine(status: "pending", error: nil)
        == "Not transcribed yet")
    #expect(TranscriptionSetup(mode: nil, hasKey: false).statusLine(status: "pending", error: nil)
        == "Not transcribed yet")
}

@Test func onlyARunningJobIsUnsettled() {
    #expect(!TranscriptionSetup.settled(status: "queued", error: nil))
    #expect(!TranscriptionSetup.settled(status: "processing", error: nil))
    // Left by core to resume later.
    #expect(TranscriptionSetup.settled(status: "processing", error: "offline"))
    #expect(TranscriptionSetup.settled(status: "pending", error: "offline"))
    for status in ["completed", "failed", "pending", nil] as [String?] {
        #expect(TranscriptionSetup.settled(status: status, error: nil))
    }
}
