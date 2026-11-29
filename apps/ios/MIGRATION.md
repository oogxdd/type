# Native iOS migration journal

## 2026-11-29 — the list shows at once and reads only changed notes

On the owner's XR (≈7.7k notes) the lists filled seconds after launch: each
launch read every note's summary (39 requests of 200).
- `NotesModel.restoreList()` shows the list as last read
  (`LibrarySnapshot`: tree, summaries and each file's `NoteStamp`, taken
  before its summary was read). `FileLibrarySnapshots` keeps it in Caches
  and keeps none when encryption is enabled (no plaintext previews).
- `refresh()` then `stat`s every note (`RustNotesRepository.stamps`, the
  active profile's root from `get_profiles`) and reads only summaries whose
  stamp changed or that are new. A summary re-read after a save or sync
  drops its stamp, so the next launch reads it again. A full read that
  started earlier and lands later is dropped.
- Until the first read of the run, a save or sync reads the library rather
  than patching the stored list.
- Bug fixed: `updateTouched()` asked core for all changed summaries at once;
  over 200 (core's cap) it failed and the list stayed stale until relaunch.
  Summaries are now read in batches of 200 everywhere.

Verified: `swift test` (60; the 200 test fails without the fix), simulator
build with 3000 synthetic notes (snapshot holds 3000 summaries and stamps).
Not checked on the phone yet.

## 2026-11-28 — no locked page at launch, during sync or while pairing

First ad-hoc build on the owner's iPhone XR showed three freezes:
- **Launch:** the page and the menu button stayed disabled until the whole
  library was read. Now `NotesModel.restore()` brings the draft back at once
  and `refresh()` fills the lists after ("Loading notes…" in Stream). A save
  meanwhile stays touched instead of starting a second full read.
- **Opening a note during a sync:** `flush()` waited for the cycle even with
  nothing to save. Now only an unsaved draft waits.
- **Pairing:** the first pairing fetches the desktop's notes (minutes) behind
  a spinner with the back button hidden. Now the screen shows the sync steps
  (core's fetch progress) and can be left; pairing goes on, its steps show
  under Sync, and a failure stays there as "Pairing did not finish: …".

Verified: `swift test` (49), Release device archive. Not checked on the
phone yet.

## 2026-11-28 — readable sync steps, background refresh, Sync now continues

Sync shows steps instead of Git object counts: Connecting → Getting
changes → Sending changes → Recordings, then *Synced · just now · N notes
updated* (`SyncProgress` in TypeDomain, no core change). Core marks a fetch
`receiving` before the tunnel and SSH are up, so a fetch counts as
Connecting until objects, bytes or the desktop's progress text arrive. Each
step is held 0.4 s; steps passed too fast still show briefly as done. The
menu has a thin bar and the step; the Sync panel lists the steps and says
*direct* / *via relay* from `irohClientStatus.connection` (hidden when
unknown).

Background: `BGAppRefreshTask` (`<bundle>.sync`, `fetch` mode) is asked for
on leaving while a sync is owed and cancelled after a successful one. Its
handler is registered in an app delegate rather than with SwiftUI's
`.backgroundTask`, which on iOS 18.4 registered too late and crashed some
launches (fixed in 18.5, per Apple's forum). The wake joins a running sync,
skips recordings, arms no timers, skips a locked library and asks again
while still owed; the window and the wake share one `Library`. An unstarted
`NotesModel` (wake without a window) no longer reads the library after a
cycle. Each recordings pass holds a `beginBackgroundTask`; on iOS 26 Sync
now also submits a `BGContinuedProcessingTask` (`<bundle>.sync-now.*`, one
identifier per request, `.fail` strategy, `processing` mode) whose progress
follows the steps. The recordings step is indeterminate: core reports audio
only at the end.

Verified: `swift test` (43 tests: steps and holds, connecting until the
desktop answers, monotonic bars, recordings, owed state, cold and warm
wakes, no timers while suspended); Type builds for the simulator, the
built Info.plist has the expanded identifiers and `fetch`/`processing`.
Not run: TypeCapture and device builds (disk space), `scripts/test-core.sh`,
the app on a simulator or device. Not verified: the look of the steps, a
real wake (needs a device and the debugger command in the README), the iOS
26 continued task and its system UI, and whether iOS stops it for showing
no progress during long recordings.

## 2026-11-28 — transcription on the phone (AssemblyAI) or on the desktop

Settings → Transcription picks the working folder's `transcription_mode`:
on the desktop after sync, on this phone through AssemblyAI, or off (React
Native's on-device mode is hidden and leaves recordings pending, as does an
unset mode). The AssemblyAI key goes to core's device app config. Stop
queues the new recording at once inside background time; core now keeps the
transcript id in the note after submission and polls it on resume instead
of uploading again, and network trouble leaves phone jobs to resume instead
of failing them. Launch and return to the foreground resume what is owed
(`LibraryTranscription.resumeTranscriptions()`, also the entry point for a
background refresh). A landed transcript refreshes the note and schedules a
sync. Other devices leave a phone's submitted job alone for 30 minutes,
then recover it as before. Apple recognition is deferred (iOS 18 phone).
Details: `docs/IOS_TRANSCRIPTION.md`.

Verified: `cargo test -p type-core --lib` (125, including a loopback mock of
the AssemblyAI protocol: id kept and polled on resume, no second upload,
pending/processing after network trouble, refusals still fail, unknown id
uploaded again, the 30-minute grace and recovery), `cargo check -p type-ffi`,
`swift test` (36), and the Type scheme for the simulator, linked against the
main checkout's prebuilt core (disk space; no `prepare.sh`). Not run:
TypeCapture and device builds, `cargo check -p type-gpui`, mobile-core
`npm test`, any simulator or phone run, a real AssemblyAI request.

## 2026-11-28 — deployment target lowered to iOS 18

Taken from `feat/ios-15` (`9b377bf`, 2026-11-21) so the app installs on an
iPhone XR (iOS 18). `netdev 0.45` (iroh → netwatch) imported
`nw_path_is_ultra_constrained` directly, so dyld would refuse to launch on
iOS < 26. The workspace patches it to resolve the symbol with `dlsym`
(`vendor/README.md`).

That commit set iOS 17, but the menu's `MenuPan` (added since) is a
`UIGestureRecognizerRepresentable`, which needs iOS 18; at 17 the workspace
body fails as "unable to type-check in reasonable time". The app target and
`prepare.sh` are 18.0; the domain package stays at iOS 17.

Verified: `prepare.sh`; Type and TypeCapture build for the simulator, Type
for an unsigned device (`minos 18.0`); neither Rust slice nor the device
binary imports `nw_path_is_ultra_constrained`; `swift test` (32). On the
branch, the patch was also checked with `-Wunguarded-availability` against
the Rust-linked framework's C imports. Not run on an iOS 18 device or
simulator: CoreSimulator could not start in this session.

## 2026-11-27 — auto-sync for Type

Type syncs without Sync now, following React Native's policy (`SyncPolicy`,
`AutoSync` in TypeDomain; README → Pair and sync). Notes are reported synced
after the Git cycle; recordings move afterwards and never fail a note sync;
the phone's audio cache is pruned after each audio pass. Failures explain the
Iroh connection's own error and a hint (`SyncHint`, the shared
`getSyncHint`). The menu and the Sync panel show the state, progress, last
sync time and recordings. A cycle's `changed_paths`/`entries`/`tree_patch`
patch the list (`Folder.applying`) instead of re-reading the library; the menu
no longer refreshes the whole library on open (it reads only notes this phone
saved since). Saves wait during a cycle, and a sync that changed a dirty open
note offers Keep mine / Take theirs / Export. The pairing lives in the working
folder's settings; `desktop.json` is TypeCapture's only. A desktop that
refuses audio pairing no longer fails Type's pairing.

Verified: `swift test` (32 tests: schedule, retries, states, joins,
pre-suspend, tree patch, conflicts), `scripts/test-core.sh` with a real
`gitSyncCycle` against a local bare repository, and both schemes build for the
simulator. Not verified here: pairing and syncing with a real desktop over
Iroh, the background window on a device, the status lines' look, and the
conflict choice in the menu.

## 2026-11-26 — QR pairing and paper gestures

The shared workspace checkpoint is `a45f146`. Both apps now scan the desktop
pairing QR through VisionKit. System Camera can open Type with `type2://sync`
and TypeCapture with `typecapture://sync`. System links show the destination for
confirmation. Manual paste uses the same pairing operation. The desktop shows
the Capture-specific code in a disclosure under Settings → Sync.

The menu leaves a tappable edge of the current page visible. An upward pull
reveals the incoming sheet, and release carries it over the old editor before
filing. The keyboard stays available for the next page. Full Type defers the
library listing until navigation when filing successive pages.

Simulator verification used disposable copies of the two apps and a temporary
desktop Iroh/SSH host. Tests covered a swipe from active typing, returning
through the exposed page, keeping the draft, bottom-pull filing, typing on the
fresh page, camera-unavailable fallback, both system URL schemes, confirmation,
pairing and manual sync. The desktop received both synthetic pages exactly
once. Both simulator and unsigned device builds compiled. Live optical QR
capture, haptics and physical keyboard feel still need an iPhone.

## 2026-11-26 — shared paper and manual sync

Both schemes mount `MobileWorkspace.PaperWorkspace`. The module owns the
editor, bottom pull, menu, microphone and desktop pairing sheet. Type supplies
a Library row and its Rust Git/audio sync action. TypeCapture sends its outbox
and removes each queued page after the desktop acknowledges it.
The menu button stays available while typing. Full Type flushes before a
manual sync and refreshes the open note after the Git operation, including
when a pull succeeds but a push fails.

Both simulator schemes built. On the iPhone 17 Pro simulator, tapping Menu,
opening Sync settings, closing the sheet, returning to the editor and swiping
the menu open and closed passed in both apps. A disposable Capture container
also verified typing, opening the menu with the keyboard active, first-use
Sync now opening setup, draft retention, pull-to-file and typing directly
into the next page. Ten Swift tests and 119 core
tests passed, including proxy binding when another app owns the preferred port.
In a temporary desktop/phone integration run on Mac, the Swift adapters paired
independently, delivered a Capture page, pulled it into Type, pushed a Type
note, and synced again after restarting the library client. The test host
used a separate port and synthetic roots. Physical phone keyboard, microphone
and network behavior remain device checks.

## 2026-11-25 — capture-only scheme

Added TypeCapture alongside the Type library scheme. CaptureDomain owns the
durable editor page and queue. The capture shell adds a native bottom-pull
editor, AVFoundation recording and the direct desktop delivery adapter. It has
a separate app container and restores only its unfinished page.

The paired Rust Iroh receiver accepts a bounded header and streams optional
audio to disk. Under the workspace write lock it installs the audio and Stream
note, commits just that note, and records a persistent receipt before it replies.
The mobile sender deletes each acknowledged payload individually. Desktop audio
lives outside Git. See the TypeCapture section in README.md for pairing.

Both schemes use the same native text editor. New sealed captures record the
expected audio length. Delivery retains incomplete recordings and continues
with intact pages. Older queued pages have no recorded length.

Checks on synthetic data: 9 Swift tests, 119 core tests (including loopback
Iroh delivery, refusal before pairing, scoped Git history and retry after moving
a delivered note), workspace TypeScript typecheck, and 10 mobile bridge tests.
Prepared the Swift XCFramework and regenerated the React Native bindings on Mac.
TypeCapture builds for the arm64 iOS simulator and unsigned generic iOS device.
Physical microphone, keyboard/gesture feel and phone-to-Mac networking remain
device checks. The library scheme remains the earlier migration slice.

## 2026-10-28 — first working slice (uncommitted)

Added the independent `apps/ios` shell, Swift package for editor state, direct
UniFFI adapter, reproducible XcodeGen project and Rust XCFramework preparation.
The prior React Native reorganization is retained in the working tree.

Scope: browse Stream/folders; create/open/edit notes; serial checked autosave;
recover drafts; retain/export/discard conflicts; delete dirty empty notes only
when leaving; flush on inactive/background transitions. New bundle/container.
No changes to the native exports, TS facade, Rust storage or security behavior.

Verified:

- `swift test --package-path apps/ios`: 6 tests passed, including concurrent
  edits during create, conflict retention/discard, checked empty-note removal,
  missing reads and restored baselines.
- `apps/ios/scripts/test-core.sh`: real Swift → UniFFI → Rust integration passed
  on a temporary profile (Unicode, summaries, tree, unknown frontmatter,
  stale-baseline rejection, checked deletion and missing reads).
- `apps/ios/scripts/prepare.sh`: arm64 device + simulator XCFramework generated.
- Xcode Debug builds passed for generic iOS Simulator and generic iOS device,
  with signing disabled. No physical-device installation was performed.
- Installed and launched in a separate temporary iPhone 17 Pro / iOS 26.5
  simulator. Screenshot confirmed the empty Stream screen without startup error.
  Interactive editor/keyboard/gesture checks remain for the user on a phone.
- `git diff --check` passed. No commits or changes to personal notes.

Build compatibility: generated UniFFI 0.31 callbacks compile in a separate
Swift 5 module; all authored Swift remains in Swift 6 mode. The app currently
requires iOS 26 because `netdev 0.45` directly imports the iOS 26 symbol
`nw_path_is_ultra_constrained`. Older iOS support needs a dependency fix.

Recovery limitation: a process crash between Rust create success and persisting
its returned path can produce a duplicate capture on recovery. Exactly-once
creation requires a core idempotency contract.

Deferred: physical device interaction, React Native gesture parity, large-library
performance (summaries currently load in sequential batches of 200), search,
move/rename/trash UI, profiles/import, sync, recording, transcription, encryption,
lock/panic mode and release packaging. This first slice is not feature parity.
