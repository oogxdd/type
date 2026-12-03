# Type 0.4.16

Native GPUI desktop release for macOS 12 or newer on Apple Silicon Macs.

- Settings has grouped navigation, file name examples in General, and a Trash shortcut at the bottom of the sidebar.
- Transcription opens on Queue. Filter failed recordings and select an entry to read the original error. The Single recording tab lets you send one saved recording to AssemblyAI and choose whether to replace the note text.
- Audio transcription and handwriting OCR have independent queues. Each action uses its own provider and credentials.
- New AssemblyAI transcriptions use STT 3.7 with automatic language detection and code switching, including Russian and English in the same recording. Universal-2 is available as a fallback for additional languages.
- New note and Settings are always available when the notes sidebar is open. Right-click New note to start a writing timer.
- Phone sync can recover from stale Iroh addresses. Settings → Sync can copy recent connection diagnostics.

Intel Macs continue to receive 0.4.14.
