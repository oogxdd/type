# Transcription in the iOS library app (Type)

Type (the Swift library app, `com.digital.type.swift.dev`) can transcribe a
recording on the phone through AssemblyAI, or leave it for the desktop.
TypeCapture is unchanged. Written 2026-11-28.

## Decisions

- **Apple on-device recognition is deferred.** The owner's phone is an
  iPhone XR, which stops at iOS 18. `SpeechTranscriber`/`SpeechAnalyzer`
  need iOS 26 (and are reportedly missing on some older iOS 26 hardware).
  On iOS 18, `SFSpeechRecognizer` is a poor fit: on-device Russian is
  unconfirmed (on-device follows the keyboard dictation locales), the server
  path has historically capped requests at about a minute, a request takes
  one locale (the owner mixes Russian and English), and recognition started
  in the background is reported to fail (error 1700). Revisit on an iOS 26
  device.
- **AssemblyAI on the phone** fits the owner's habit (open, record a few
  seconds, stop, close at once). After Stop the app holds about 30 s of
  background time (`beginBackgroundTask`). A minute of voice is about
  0.5 MB, so the upload and the job submission fit; the transcription itself
  runs on AssemblyAI's servers. The phone fetches the result in that window
  when it is ready, otherwise later (launch, foreground, a background refresh,
  around a sync).
- **On the desktop after sync** stays a choice, as in the React Native app.

## The setting

Settings → Transcription. The mode belongs to the working folder (core's
`transcription_mode` in `.type/settings.json`, which syncs, so the desktop
sees the same choice). Core and React Native have no per-subfolder override.

| Option | `transcription_mode` | On this phone |
| --- | --- | --- |
| On the desktop after sync | `desktop` | recordings stay `pending` |
| On this phone (AssemblyAI) | `assemblyai` | sent at Stop (needs a key) |
| On the trusted relay server | `server` | recordings stay `pending`; the relay transcribes ([setup](ENCRYPTED_SYNC_PEER.md#trusted-relay-with-server-transcription)) |
| Off | `off` | nothing |
| (hidden) | `native` | like `desktop`: stays `pending` |
| not chosen | absent | like `desktop`: stays `pending` |

Unset mode: core's `effective_transcription_mode` falls back to the legacy
`mobile_auto_transcription_enabled` flag, which defaults to `true` →
AssemblyAI. The phone never uploads on that fallback (no silent cloud
upload): it uploads only when the folder says `assemblyai` explicitly and the
device has a key. Settings shows such a folder as “not chosen” and checks no
option, because the desktop reads the same fallback as AssemblyAI and so does
not transcribe it either; picking an option saves it for both devices.
`native` folders are shown the same way, with a note.

**The key** lives in core's device app config: `config.json` in the app's
data folder (Application Support/TypeSwift), written through
`update_app_config`, read by core when it queues (`assembly_method`). It is
never in the notes folder or any synced file. Like other app data it is
part of the phone's backup. A folder set to the phone without a key leaves
recordings `pending`; Settings says a key is needed, without an alert.

## Flow

1. **Stop.** The take is saved as its recording note (`pending`).
   `LibraryTranscription.recordingSaved` takes background time first, reads
   the mode and key, and calls `queue_recording_transcriptions` with
   `{"resumable": true, "note_path": …}`.
2. **Core** marks the note `queued`, then `processing`, uploads, submits
   (`language_detection`, universal models) and writes the transcript id
   (`transcription_id`) into the note at once. It polls every 2 s (up to
   6 min while the app runs). On `completed` it saves the provider JSON next
   to the audio and replaces the note body with the transcript.
3. **Swift** follows each queued note's frontmatter (`get_note_meta`, every
   2 s) while it holds background time. When a note settles it refreshes it
   (`NotesModel.reloaded`: list summary; a clean open note takes the text, an
   edited one gets Keep mine / Take theirs) and schedules a sync with the
   `action` timing. If the app is already in the background it runs the owed
   sync in the remaining time (`AutoSync.syncBeforeSuspend`).
4. **Interrupted.** When the time runs out, iOS freezes the app with the job
   wherever it was. Network trouble afterwards (a request frozen mid-flight,
   no connection) does not fail a phone job: before submission it goes back
   to `pending` with the error; after submission it stays `processing` with
   its id and the error. A killed app leaves the statuses on disk. Swiping
   the app away in the app switcher kills it at once, without background
   time: the job then starts on the next launch.
5. **Resume.** `resumeTranscriptions()` runs at launch and on return to the
   foreground. The first call of a run queues every waiting recording (a
   full scan, the same as React Native's queue); later calls only those left
   to resume. A recording that has a transcript id is polled, not uploaded
   again (an id the key cannot read, e.g. another account, is uploaded again
   once). Choosing the phone or saving a key also picks up waiting recordings.

Refused keys, refused audio and AssemblyAI's own `error` status fail the job
(`failed`); Settings lists it with **Retry** (queues that one recording again).

## Statuses

| Status | Meaning | Phone shows |
| --- | --- | --- |
| `pending` | nobody is working on it | waiting for the desktop / to transcribe / needs a key |
| `pending` + error | phone job stopped before submission | paused, resumes later |
| `queued`, `processing` | a queue is working on it | Transcribing… |
| `processing` + id + error | submitted; result not fetched yet | paused, resumes later |
| `completed` | transcript in the body | the transcript |
| `failed` | refused | Transcription failed (Retry) |

The Stream list shows these words as a recording's second line until it has
a transcript; Settings → Transcription lists up to 20 recordings that are not
transcribed yet.

## Desktop coordination

- The desktop transcribes automatically only in `desktop` mode; the phone
  only in `assemblyai` mode. With the folder's synced setting, they never both
  work on a recording.
- The existing "stale" rule (checked): an automatic scan recovers `queued` /
  `processing` recordings that are not in **this process's** in-memory queue
  (`should_auto_queue_recording`). There was no time threshold. It is
  unchanged for everything except phone jobs.
- New rule: while in flight, a `transcription_id` means a phone submitted the
  job and has not fetched the result (every other queued job forgets an old
  id). Queues other than the phone's leave such a recording alone for
  `CLOUD_RESULT_GRACE_MS` (30 min) after its `transcription_updated_ms`, then
  recover it as before. This matters only after a mode switch.
- Narrow gap: during the seconds before submission (no id yet), a desktop
  that is already in `desktop` mode would treat `queued`/`processing` as stale,
  as before.
- Desktop queues are otherwise unchanged: they do not keep ids while waiting,
  and network errors still fail their jobs. The only visible difference is
  that queueing a recording forgets its previous `transcription_id`.

## Entry point for the background refresh handler

`LibraryTranscription.resumeTranscriptions()` (Sources/TypeApp), created in
`Library.open()` next to `LibrarySync`. The `BGAppRefreshTask` wake
(`SyncWake.run` in `BackgroundSync.swift`) calls it first, for at most 10 s,
so a finished transcript goes out with the same sync; the sync gets the rest
of the 25 s budget. It does nothing unless the folder is `assemblyai` and a
key exists, returns when the queue is idle, and may be abandoned at
expiration: the work freezes and continues on the next launch or foreground.
This change adds no background task of its own.

## Core / FFI contract

No new exports and no binding regeneration. `queue_recording_transcriptions`
takes `{assembly_api_key?, resumable?, note_path?}` in its JSON (older
callers send only the key and keep the previous behavior) and returns
`queued_paths`. Core: `TranscriptionMethod::AssemblyAi { resumable }`,
`RecordingsAdapter::queue_cloud_with` / `queue_one_cloud`, and the
`AssemblySession` submit/poll split in `adapters/recordings/assembly.rs`.
The XCFramework must be rebuilt (`apps/ios/scripts/prepare.sh`) for the app
to use the new core behavior.

## Not verified

- No real AssemblyAI call (tests use a loopback mock server), no phone, no
  simulator run (CoreSimulator was unavailable; disk was nearly full).
- The Swift build that was checked linked the main checkout's prebuilt core,
  which does not have this core change yet; the Rust side was checked by its
  own tests.
- How iOS actually freezes and wakes the Rust worker's blocking HTTP calls,
  and how much of the 30 s window is left after Stop on a real phone.
- The background sync after a late transcript, and the background refresh
  handler (another change).
- Not built here: TypeCapture, the device build, `cargo check -p type-gpui`
  (the GPUI code is not touched), the mobile-core `npm test`.
