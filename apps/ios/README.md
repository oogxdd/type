# Type for iOS — native Swift shell

**TypeCapture** and **Type** open on the same native Markdown editor. Tap the
menu button at the top left or swipe right from anywhere on the page to open the
full-width menu. Swipe left from the page to open Sync (pairing, Sync now and
the queue); on a saved note, swiping left instead shifts it and slides in a
strip of quick actions (Publish, Share, Move, Archive, Delete — placeholders
for now). The menu lists the notes on this phone (**Stream**, newest first;
tap one to open it) and **Folders**; only the list scrolls. In Type both
list the library's notes (Stream by creation time, folders in the core's
order, `_system` hidden); TypeCapture's Folders are still sample data.
The filter button next to Close narrows the notes like the desktop's filter
(Active, All, Reviewed, Unreviewed, Archived, Reflections). In Folders, the
row opens a folder on its own page and the chevron at the right edge expands
it in place (two separate targets). A folder page looks like the menu and
shows the same tree for its subfolders, then its notes; it is pushed from
the right. Archive is pinned below the tree.
**Settings** and **Sync** slide in from the right, like a native stack. **Settings → Appearance**
picks a theme (System, Light, Paper, Sepia, Slate, Black) or custom background
and text colors, the note font (including the bundled Intel One Mono, SIL OFL
1.1) and size. **Settings → Additional appearance** holds the experiments:
page transition, record button looks, pull style and gauge, and note actions. Swipe back or tap the close button to return to your text. The
menu and record buttons hide while you type (and, on a saved note, once the
caret is placed); tap the page to show them again. A saved note's date and the
menu button show only while the note is at its first line. Text scrolled
under the status bar fades out before it.
Pull up past the bottom to file a page and start the next one. Pull down past
the top to open the previous note, and again for the one before it; the
hint takes the header's place, and on the first note it says so. While
browsing back, a short pull up opens the next note and a long pull starts a new
note. In TypeCapture the list is the phone's queue (pages already sent to the
desktop are no longer on the phone); in Type it is the note's folder (Stream is
newest first). Open a saved audio note to play or pause it under the date, tap
its waveform to seek, or check its duration. Type shows a status message when
the recording file is unavailable on the phone. A take on the current writing
page shows its player next to the record button. The menu relists when a library
refresh lands (Type refreshes it each time the menu opens).

Recording works like Voice Memos: the red button turns into Stop, with a live
level meter and timer. Tapping Record again after stopping starts a new take.
Add Type Swift's small **Record** widget to your Home Screen to open the app
and start recording in one tap.

**Recording from a locked phone (no Face ID or passcode).** Customize the
Lock Screen and put **Record audio note** in place of the flashlight or camera
(iOS 18 controls; also in Control Center, on the Action Button and in
Shortcuts), or add the round **Record** widget under the clock. Either one
runs `RecordAudioNoteIntent` (`AudioRecordingIntent` + `LiveActivityIntent`,
`authenticationPolicy = .alwaysAllowed`), which never opens Type: iOS
starts Type in the background, the take records (a mixable session: other
audio keeps playing), and the recording Live Activity shows the timer. Hold
the same control again to stop without unlocking (Lock Screen controls
always need a hold). Tapping the card also stops it, but iOS asks to unlock
first: Lock Screen card and widget buttons do not run locked. Stop files the take into Stream as its own
recording note (transcription follows the folder's setting) and syncs within
the background time. Such a take is not tied to the open page: if Type is
opened meanwhile, the page's button shows it as Stop, and moving between pages
leaves it running (`QuickRecording`). Each take is its own file in
Application Support/TypeSwift/Quick recordings until it is filed; one cut off
by a crash is filed with the next take or when Type opens. Microphone access
must have been granted once in the app: iOS cannot ask for it on a locked
phone. The Home Screen widget still opens Type (and so still unlocks).
Settings → Lock Screen recording shows a step-by-step log of these takes.
What was tried and why: [docs/IOS_LOCK_SCREEN_RECORDING.md](../../docs/IOS_LOCK_SCREEN_RECORDING.md).
Stop files the page and a blank page replaces it at once, without the page
transition. Recording keeps going in the background and with the screen locked
(the `audio` background mode); a phone call or another app taking the audio
stops and saves it. While it records, a Live Activity shows **Recording**, the
timer and Stop on the Lock Screen and in the Dynamic Island (widget extensions
`TypeRecordingWidget` / `CaptureRecordingWidget`, sources in
`Sources/RecordingWidget` + `Sources/RecordingActivity`); its Stop files the
page like the button. A take is written as PCM CAF beside its destination
(`<take>.m4a.caf`), which stays readable if the app is killed or the phone
dies; Stop encodes it to AAC `.m4a`. **Settings → Recording** picks the rate
(High 44.1 kHz ≈ 5.3 MB/min while recording, Standard 24 kHz ≈ 2.9, Voice
16 kHz ≈ 1.9; AAC 64 / 48 / 32 kbit/s after Stop), and the next launch recovers a journal
left behind (an unreadable one is moved to Application Support / Unreadable
recordings). TypeCapture files the take and text as one page. In Type the take
becomes its own recording note (core's transcription replaces a recording
note's body, so the typed text stays a separate note); an empty page is dropped.

**AI call from a locked phone.** The **Talk to AI** Shortcuts action
(`TalkToAIIntent`, the same kind of intent) starts a voice call with a
speech-to-speech model: GPT-Live 1.1, Grok Voice, Gemini 3.8 Live or
Gemini 4 Live, chosen in Settings → AI call with each vendor's key (stored in
this phone's Keychain). The model reads the notes on the phone through
functions (search, recent notes, reviews, the agent's profile); run the action
again or say goodbye to hang up, and the conversation is filed into Stream.
Put the action on Back Tap → Triple Tap. With GPT-Live, the model that reads
the notes can run on the owner's ChatGPT plan (Sign in with ChatGPT in the same
screen) while the voice stays on the API key. **Show the Face** there opens a head
that talks with the model's voice while the app is open (lip model on the phone,
Core ML; RealityKit). Details, protocols and what is still unverified:
[docs/IOS_AI_CALL.md](../../docs/IOS_AI_CALL.md),
[docs/IOS_AI_CALL_AVATAR.md](../../docs/IOS_AI_CALL_AVATAR.md).

**Settings → Transcription** (Type only) chooses where the working folder's
recordings are transcribed: *On the desktop after sync* (they stay pending),
*On this phone (AssemblyAI)* or *Off*. The choice is the folder's
`transcription_mode`, shared with the desktop; a folder with no choice (or
React Native's on-device mode) never uploads from this phone. The AssemblyAI
key is stored in the app's device config, never synced. On the phone, Stop
sends the recording at once within background time, so closing the app right
away is fine; core keeps the AssemblyAI transcript id in the note, and launch
or return to the foreground fetches what is still owed without uploading
again. The transcript replaces the note's body and syncs. The Stream list and
Settings show a recording's state quietly (waiting, transcribing, paused,
failed with Retry). See [docs/IOS_TRANSCRIPTION.md](../../docs/IOS_TRANSCRIPTION.md).

## Pair and sync

Swift Type can also sync through an [encrypted relay](../../docs/ENCRYPTED_SYNC_PEER.md)
while the Mac is offline. Paste a secret device code from GPUI in Sync settings.
Pairing a desktop selects P2P. Connecting a relay selects Relay. With both
saved, use **Sync settings → Sync mode** and choose the same mode in GPUI
**Settings → Sync**. Each device remembers its selection across launches.
In Relay mode the Record audio note shortcut requests an upload on Stop. Opening the app
retries missed uploads. The instructions below cover direct desktop pairing.

1. On the desktop, open **Settings → Sync** and start hosting the intended notes folder.
2. On the iPhone, open **Menu → Sync** and point at the desktop QR.
   You can also scan with the iPhone Camera. For TypeCapture, expand
   **Type Capture QR** on the desktop and aim at that code. Tap the Camera
   banner, then **Pair desktop** to confirm the destination.
3. TypeCapture: tap **Menu → Sync now**; it files the open page and sends its
   queue. Type syncs on its own (below); **Sync now** runs the same sync at once.

Type keeps the pairing in the working folder's settings (`git_remote_url`,
`git_iroh_ticket`, `git_branch`, the pinned host key), as React Native does;
the desktop's name is display-only. A `desktop.json` from earlier builds gives
its name once and is removed. If the desktop refuses audio pairing, notes still
pair and sync; the status says recordings stay on the phone.

Type's auto-sync follows React Native's policy (docs/SYNC_TIMING.md):
typing syncs 45 s after the last save, at most 3 min after the first unsynced
one; a finished change (page filed by pull-up or Stop, note left, recording
saved) syncs after 1.5 s; launch and return to the foreground sync at once.
Failures retry after 2 s, 5 s, 10 s, 30 s, 60 s, then every 5 min. Going to
the background saves the note and, if a sync is owed, runs it inside the time
iOS grants (at most 25 s). Notes count as synced after the Git cycle;
recordings follow over Iroh as a separate best-effort pass, then week-old
recordings the desktop has confirmed are pruned from the phone.

The status sits under the Sync rows of the menu and on the Sync panel:
*Saved on phone*, the sync's steps while it runs, *Waiting for computer*
(with the reason and what to do), *Synced · just now · 3 notes updated*
(the count is the notes the cycle brought or removed, omitted when none),
and a recordings line. The steps are **Connecting → Getting changes →
Sending changes → Recordings** (`SyncProgress` in TypeDomain, derived from
core's transfer phases; a fetch counts as connecting until the desktop
answers). The menu shows a thin bar and the current step; the panel lists
the steps (done ✓, current with its bar, to come). Bars fill from Git's
object counts when known and slide otherwise; each step stays up at least
0.4 s so a quick sync does not flash. The panel also says how the last sync
reached the desktop (*direct* or *via relay*, from `irohClientStatus`).
Auto-sync never raises an alert; **Sync now** does (never for recordings).

Background time:
- Each recordings pass holds the ~30 s iOS grants after leaving.
- On iOS 26, **Sync now** also submits a continued-processing task
  (`<bundle>.sync-now.<id>`): iOS shows it with the step as progress and
  keeps it running after Type leaves, recordings included; the user can stop
  it there. Earlier iOS has only the ~30 s; unfinished recordings stay on
  the phone and go with the next sync.
- Known issue (iOS 26 only): during the recordings step the continued
  task's progress stays at 75%, because core reports the audio pass only
  when it ends (`archiveMobileAudioWithIroh`). iOS may stop a continued task
  whose progress does not move, so a long transfer can stop early; the rest
  goes with the next sync. Fix: per-recording progress from core. iOS 18
  (iPhone XR) never takes this path.
- Leaving with a sync still owed (or failed) after the pre-suspend attempt
  asks iOS for a background refresh (`<bundle>.sync`, not before 15 min). The
  wake syncs notes only (it joins a running sync), skips recordings, arms no
  timers, does nothing while the notes are locked, and asks again if still
  owed. A successful sync with nothing owed cancels the request. iOS picks
  the time (often hours) and never wakes a force-quit app. To trigger it on
  a device, pause in the debugger after leaving Type and run
  `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.digital.type.swift.dev.sync"]`
  (`_simulateExpirationForTaskWithIdentifier:` tests running out of time).
  The simulator refuses background refresh requests.

While a cycle runs, the open note keeps taking text but its saves wait. After
the cycle, the list is patched from the changed paths (only changed summaries
are read again), and the open note is checked: a clean note shows the new
text, an equal one just moves its baseline, a different one keeps your text
and offers **Keep mine / Take theirs / Export** in the menu.

If camera access is unavailable, choose **Copy phone pairing link** on the
desktop and **Paste pairing link** on the phone. Each app pairs independently.
Use the current desktop code when pairing another app. The React Native and
Swift library apps both register `type2://`. When both are installed, scanning
from the desired app selects the library to pair.

## Type (library)

First vertical slice of the React Native → Swift migration. iOS 18+, SwiftUI,
Swift 6, the existing Rust `type-core` through UniFFI. No React Native runtime.

iOS 18 is the floor of the menu's UIKit gesture bridge
(`UIGestureRecognizerRepresentable`) and the iPhone XR's last iOS. Core's
`netdev 0.45` imports an iOS 26-only Network symbol; the workspace patches it
(`vendor/README.md`) so the app launches on older iOS.

Implemented: Stream and folder browsing, bounded list summaries, new notes,
plain Markdown editing with native text input, 400 ms autosave, checked writes,
empty-note cleanup on leaving, conflict handling (retry/export/discard), local
draft recovery, and background save assertions. Core preserves frontmatter and
owns filenames, folder order, tree filtering and all note mutations.

This is a separate development app (`com.digital.type.swift.dev`, “Type Swift”).
It starts with its own empty sandbox and does not import or open the existing
mobile/desktop app's data. Notes use the existing core profile layout under
Application Support/TypeSwift. No profile switching or external folder picker is
exposed yet. Encryption, lock screen and panic mode are deliberately deferred;
do not connect this shell's plaintext recovery to encrypted workspaces.

## TypeCapture (write-only)

TypeCapture has its own bundle ID (`com.digital.type.capture.dev`) and private
Application Support folder. Write a page, optionally attach a microphone
recording, then pull up past the bottom and release. The editor opens a blank
page. Only the current unfinished draft reopens on launch. Filed pages have a
queue count and no browsing UI. Text and recordings in the queue are excluded
from iOS backups. Recording stops when the app backgrounds or audio is interrupted.

The Rust transport uses the desktop's existing paired Iroh connection. Each
upload carries a stable page ID, creation time, text, and optional AAC audio.
The desktop publishes the note in Stream and stores audio in
`_system/_recordings`. It commits the page to the checked-out branch with the
message `Receive iOS capture`, preserving other staged files. The recording
path is included in the note. The binary stays in the desktop recording store.
After the desktop has saved its receipt, the phone removes the acknowledged
page and its audio. Retrying a lost reply uses the same ID. Capture never
fetches the repository or its history. Older desktop builds need updating to
accept this transfer.

## Build and run

On an Apple Silicon Mac with Xcode, the repo's Rust toolchain and XcodeGen:

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
apps/ios/scripts/prepare.sh
open apps/ios/Type.xcodeproj
```

Select **TypeCapture** for the write-only app or **Type** for the library, and an iOS simulator. For a physical device, choose
your signing team on the app and framework targets. Generated bindings, XCFramework and Xcode
project are ignored. `project.yml` is the source of truth. Run `prepare.sh`
again after changing Rust exports, or run XcodeGen after a project-only change.
`apps/ios/scripts/prepare-avatar.sh` (needs uv) builds the AI call's face into
`Resources/Avatar` (ignored, ~106 MB); without it the app builds with no face.
The default preparation uses debug Rust builds. Use the optimized device build
below when publishing.

Command-line build without signing:

```sh
xcodebuild -project apps/ios/Type.xcodeproj -scheme Type \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath apps/ios/DerivedData CODE_SIGNING_ALLOWED=NO build
```

### Publish Type Swift for ad-hoc OTA installation

Use the **Type** scheme and bundle ID `com.digital.type.swift.dev`.
Installation is available on registered devices running iOS 18 or later.
The release uses Apple Developer team `Y377P5XKGJ`, the App Store Connect API key
from the [local ad-hoc prerequisites](../mobile/AD_HOC_DISTRIBUTION.md#local-build-prerequisites),
and the Vercel project `maxim-ignatevs-projects-ef3992aa/type-swift-ota`.
Keep the `.p8` key outside the repo and the deployment folder.

**Prepare the device build.** Run the commands from the repo root. Check the
currently published build number on the [installation page](https://type-swift-ota.vercel.app/)
and choose a higher one. The archive command sets the build number for both
the app and its recording extension. On a clean checkout, run `prepare.sh`
from the build instructions above first to generate the bindings and both
Rust slices.

```sh
swift_build_number=8  # Example. Increase the currently published build number.
mkdir -p apps/ios/DerivedData
swift_release_dir="$(mktemp -d "$PWD/apps/ios/DerivedData/ota-${swift_build_number}.XXXXXX")"

IPHONEOS_DEPLOYMENT_TARGET=18.0 CARGO_PROFILE_DEV_OPT_LEVEL=2 \
  cargo build --locked -p type-ffi --target aarch64-apple-ios &&
xcodebuild -create-xcframework \
  -library "$PWD/target/aarch64-apple-ios-sim/debug/libtype_ffi.a" -headers "$PWD/apps/ios/Generated/Headers" \
  -library "$PWD/target/aarch64-apple-ios/debug/libtype_ffi.a" -headers "$PWD/apps/ios/Generated/Headers" \
  -output "$swift_release_dir/TypeCore.xcframework" &&
  rm -rf apps/ios/Frameworks/TypeCore.xcframework &&
  mv "$swift_release_dir/TypeCore.xcframework" apps/ios/Frameworks/TypeCore.xcframework &&
  xcodegen generate --spec apps/ios/project.yml
```

**Archive and sign.** Supply the API key ID and issuer ID from the ad-hoc guide
as `asc_key_id` and `asc_issuer_id` in the same shell. The archive is unsigned.
Xcode obtains the cloud-managed Apple Distribution certificate during export.
If export reports `PLA Update available`, the account holder must accept the
updated agreement in the [Apple Developer account](https://developer.apple.com/account/)
before retrying.

```sh
xcodebuild -project apps/ios/Type.xcodeproj -scheme Type -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath apps/ios/DerivedData \
  -archivePath "$swift_release_dir/Type.xcarchive" \
  CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM=Y377P5XKGJ \
  CURRENT_PROJECT_VERSION="$swift_build_number" archive

xcodebuild -exportArchive \
  -archivePath "$swift_release_dir/Type.xcarchive" \
  -exportOptionsPlist apps/mobile/ExportOptionsAdHoc.plist \
  -exportPath "$swift_release_dir/export" -allowProvisioningUpdates \
  -authenticationKeyPath "$HOME/.appstoreconnect/private_keys/AuthKey_${asc_key_id}.p8" \
  -authenticationKeyID "$asc_key_id" -authenticationKeyIssuerID "$asc_issuer_id"
```

**Verify the signed IPA.** Unpack `export/Type.ipa` and run
`codesign --verify --deep --strict` on `Payload/Type.app`. Check
`CFBundleIdentifier`, `CFBundleVersion`, and the embedded provisioning profile
for both the app and `PlugIns/TypeRecordingWidget.appex`. Both should carry the
chosen build number and cover the devices that could install the previous
build. [IPA and provisioning profile commands](../mobile/AD_HOC_DISTRIBUTION.md#17-verify-the-ipa)

**Deploy and check the live files.** Generate a site from the signed IPA and
explicitly link the output to `type-swift-ota`. Vercel link may pull a local
`.env.local` file. Discard it from this generated folder before deploying.
The OTA site only needs its page, manifest, IPA, and content-type configuration.

```sh
swift_ota_dir="$swift_release_dir/type-swift-ota"
swift_ota_url=https://type-swift-ota.vercel.app
swift_vercel_scope=maxim-ignatevs-projects-ef3992aa

node apps/mobile/scripts/ota.mjs build "$swift_release_dir/export/Type.ipa" \
  --base-url "$swift_ota_url" --out "$swift_ota_dir" &&
  vercel link --cwd "$swift_ota_dir" --scope "$swift_vercel_scope" --project type-swift-ota --yes &&
  rm -f "$swift_ota_dir/.env.local" &&
  vercel deploy --prod --yes --cwd "$swift_ota_dir" --scope "$swift_vercel_scope"

curl -fsS "$swift_ota_url/" -o "$swift_release_dir/live-index.html" &&
  curl -fsS "$swift_ota_url/manifest.plist" -o "$swift_release_dir/live-manifest.plist" &&
  curl -fsS "$swift_ota_url/Type.ipa" -o "$swift_release_dir/live.ipa" &&
  cmp "$swift_ota_dir/index.html" "$swift_release_dir/live-index.html" &&
  cmp "$swift_ota_dir/manifest.plist" "$swift_release_dir/live-manifest.plist" &&
  cmp "$swift_release_dir/export/Type.ipa" "$swift_release_dir/live.ipa"
```

Open the installation page in Safari on a registered iPhone and tap
**Install**.

## Code map

The shared screen and TypeCapture. Every file starts with a few lines on what it
holds; `Sources/TypeApp`, `TypeDomain` and `TypeCoreAdapter` are under Boundaries.

| Where | What is inside |
| --- | --- |
| `Sources/MobileWorkspace/PaperWorkspace.swift` | Start here: the app's inputs, which panel is open, the swipe between them |
| `MobileWorkspace/Page` | The paper: `PaperPage` (editor, controls, turning the page), the UIKit text view, header, pull hints and gauge |
| `MobileWorkspace/Menu` | The menu: Stream and Folders lists, folder pages, the filter, sample folders |
| `MobileWorkspace/Panels` | The sheet's motion (`SheetDrag`, `SheetGeometry`, `MenuPan`) and a saved note's quick actions |
| `MobileWorkspace/Sync` | The Sync panel and rows, the pairing page, `DesktopConnection` |
| `MobileWorkspace/Recording` | Microphone, crash-safe journal, Record button, player |
| `MobileWorkspace/Settings` | Settings pages, theme and font. Experiments are declared beside the view that uses them; `AdditionalAppearanceView` lists them |
| `Sources/CaptureApp`, `CaptureDomain` | TypeCapture's screen and its queue of pages on disk |
| `Sources/RecordingActivity`, `RecordingWidget` | The recording Live Activity, compiled into the apps and their widget extensions, and the widgets |

## Boundaries

- `Sources/CaptureDomain`: durable current page and upload queue, tested independently of UIKit and the network.
- `Sources/MobileWorkspace` owns the shared paper, Markdown input, menu gestures,
  microphone, pairing UI and desktop connection. The shells supply the actions
  for filing, syncing and additional menu rows.
- `Sources/CaptureApp` connects the shared workspace to the outbox and desktop delivery.
- `Sources/TypeDomain`: Foundation/Observation models, repository protocol,
  editor state and save coordination. A standalone Swift package, tested on Mac.
- `Sources/TypeCoreAdapter`: JSON decoding and direct UniFFI calls. Does not
  implement Markdown parsing or storage rules. The Rust ABI remains unchanged.
- `TypeCoreBindings`: generated UniFFI code in its own module. UniFFI 0.31
  callback helpers require Swift 5 language mode; only this generated target
  uses it. The adapter, domain and UI compile in Swift 6 mode.
- `Sources/TypeApp`: SwiftUI views, composition root, UIKit background assertion
  and device-local draft file. Views never write Markdown files.
- `IntegrationTests`: real Swift → Rust checks using a synthetic temporary root.

One model owns the draft beyond editor-view lifetime. Concurrent flushes share
one writer; a write advances only the baseline of the snapshot it actually
saved, then drains newer edits. A conflict blocks dismissal and preserves the
draft. Empty text is checked and deleted only when leaving. A failed read is
not an empty note. Each edit atomically updates local recovery before debounce.
Recovery is intentionally single-workspace and plaintext with iOS file protection.

Known recovery boundary: process death between a successful Rust create and
recording its returned path can recover an unsaved capture that duplicates the
just-created note. Exactly-once capture needs a core idempotency contract; do
not hide that gap by guessing filenames.

## Checks

```sh
swift test --package-path apps/ios
apps/ios/scripts/test-core.sh
```

Swift tests cover edits during an in-flight create, conflicts, empty-note
lifecycle, missing reads and restored drafts, transcription policy (which
folders upload, status words, a transcript reaching the open note), and sync: schedule policy, retry
backoff, auto-sync states, joining a running sync, the pre-suspend sync, the
tree patch, the open note during a cycle, the sync steps and their holds,
and background wakes (what is owed, cold and warm wakes, no timers). The integration executable tests
real Rust persistence, Unicode, summaries, unknown frontmatter, stale baselines,
checked deletion and missing reads, and runs a real `gitSyncCycle` against a
local bare repository, checking that the decoded changes patch the tree into
what the disk holds. It sets `NOTES_ROOT` to a fresh temporary
fixture before initializing core and removes that fixture on completion.

## Next slices for the library app

1. Validate editor/keyboard/scrolling on a phone; refine navigation and capture
   gestures against the existing app's `GESTURES.md`.
2. Note organization (move/rename/trash), search, profiles and controlled import.
3. Profile-switch lifecycle.
4. Recording playback; on-device transcription once the owner has an iOS 26
   device (AssemblyAI and desktop transcription are in).
5. Encryption, sealed recovery, lock lifecycle and panic-state teardown.

See [MIGRATION.md](MIGRATION.md) for the current verification record.
