# Recording from a locked iPhone (Type Swift): what was tried

Goal: start and stop an audio note on a locked iPhone, without Face ID or the
passcode, in as few touches as possible, like Obsidian 1.16's Lock Screen
voice capture. Owner's phone: iPhone XR, iOS 18 (no Dynamic Island, no Action
Button). App: Type Swift (`com.digital.type.swift.dev`), `apps/ios`.
Written 2026-12-04 after builds 9–14 on the OTA page.

## Where it stands

| | Works on a locked phone? | How |
|---|---|---|
| Start | **Yes** | Hold the **Record audio note** control at the bottom of the Lock Screen (in place of the flashlight or camera). |
| Stop by holding the same control again | **Yes** | Same control; it toggles (build 12). |
| Stop by tapping the recording card (Live Activity) | **No**: iOS asks to unlock, then stops | Builds 13–14 tried to fix it; see below. |
| Round Lock Screen widget under the clock | Not tested by the owner | Same intent as the control; expected to ask to unlock like the card. |
| Back Tap (double tap the back of the phone) | **Yes**, start and stop (owner, 2026-12-04) | A Shortcut with the **Record audio note** action, assigned in Accessibility → Touch → Back Tap. No code. The most convenient way so far. |

The take is filed into Stream as its own recording note when it stops
(transcription follows the folder's setting, then a sync within the background
time). Code: `RecordAudioNoteIntent` (intent), `QuickRecording` (take
lifecycle and filing), `RecordLockScreen.swift` (control and widget),
`QuickRecordingLog` (on-device log). The user-facing summary is in
`apps/ios/README.md`.

## What the API says

- Opening an app from the Lock Screen always asks to unlock. The old Home
  Screen widget (`StartRecordingIntent`) has `openAppWhenRun = true` (and
  `.requiresLocalDeviceAuthentication`), so it can never work locked.
- `AppIntent.authenticationPolicy` (iOS 16+) defaults to `.alwaysAllowed`:
  "allows the intent to run without authentication, including when the
  device is locked". That is necessary but **not sufficient** (see Stop).
- `AudioRecordingIntent` (iOS 18+): lets an intent start recording from the
  background; "you must start a Live Activity when you begin the audio
  recording ... If you don't start a Live Activity, the audio recording
  stops."
- `LiveActivityIntent`: runs in the app's process (not the widget
  extension), launching the app in the background, and may start a Live
  Activity there. The intent source is compiled into the app and the widget
  extension; the extension's copy is a stub (`TYPE_WIDGET_EXTENSION`).
- iOS 18 controls (`ControlWidgetButton`) can sit at the bottom of the Lock
  Screen, in Control Center, or on the Action Button. On the Lock Screen they
  need a press and hold, like the flashlight. Apps cannot change that.

## Journey

**Build 9** (`c3d9a17`): intent `AudioRecordingIntent + LiveActivityIntent`,
`openAppWhenRun = false`, `.alwaysAllowed`; control and round widget;
`QuickRecording` with its own file per take; the page's microphone shared so
an opened app shows the take as Stop. The intent metadata in the IPA was
checked (`Metadata.appintents/extract.actionsdata`: auth 0, openApp false,
AudioRecording + SessionStarting protocols). **Result:** the control lit up for
about a second and went back; nothing recorded. Debugging without a cable
failed: no crash log on the phone (`devicectl device info files
--domain-type systemCrashLogs`), `idevicesyslog -n` found no network device,
and `devicectl device sysdiagnose` stopped with `DiagnoseError 0` (it needs
on-device consent).

**Build 10** (`46468df`): the Live Activity is requested *before* the
microphone (guess: background recording needs the card first), and every
step is logged on the phone (Settings → Lock Screen recording, with Copy).
**Result:** the log said `Live Activity started`, then
`Session activation failed [NSOSStatusErrorDomain 560557684]`. 560557684 is
`'!int'`, `AVAudioSessionErrorCodeCannotInterruptOthers`: from the background
iOS refuses to activate a **non-mixable** session. So build 9 most likely
failed the same way; whether the card-first order matters is unknown (kept).

**Build 11** (`0cfae3c`): a take started in the background uses
`.playAndRecord` with `.mixWithOthers` (the page's own takes keep `.record`).
**Result: recording starts on a locked phone.** Trade-off: other audio
(music, podcasts) keeps playing and may be recorded.

**Stop asked to unlock.** The card's Stop button (`StopRecordingIntent`, a
`LiveActivityIntent`, `.alwaysAllowed` in the metadata) asked for the
passcode before it ran.

**Build 12** (`c83014b`): pressing the control again stops and files the take
(a page take is stopped as by the card's Stop). The log got milliseconds.
**Result:** works locked, but every press is a hold. Measured latency from
the log (cold launch, the usual case: iOS terminates the background process
between presses): app launched → intent running 0.17 s → Live Activity
0.11 s → session activated and recording 0.38 s, so about 0.65 s after
launch, plus the hold and iOS launching the app. Stop → note in Stream
0.27 s.

**Build 13** (`bf15edc`): the whole Lock Screen card is a Stop button
("Tap to stop"; the red square drawn the same). Guess: the owner missed the
small square, and a tap beside a button opens the app. **Result:** still
asks to unlock.

**Build 14** (`999938e`): `StopRecordingIntent` also conforms to
`AudioRecordingIntent` (which covers stopping a recording), because the
start, which is an audio recording intent, runs locked. **Result:** still asks
to unlock. Kept (harmless): after unlocking, the tap stops the take instead
of opening the app.

**Conclusion:** on iOS 18, a `Button(intent:)` in a Lock Screen Live Activity
asks to unlock before `perform()` runs, whatever the authentication policy
or intent kind. Developer Forums reports agree for widgets and Live
Activities on the Lock Screen
([766780](https://developer.apple.com/forums/thread/766780): the intent "does
not run until unlock"; [738252](https://developer.apple.com/forums/thread/738252):
`.alwaysAllowed` set, still asks). The difference that matters is the
surface: controls run locked, card and widget buttons do not. Shortcuts
started by the system (Back Tap) also run locked: Back Tap starts and stops
a take on the locked XR, which is the best way found. The round widget
was not tested; expect the same as the card.

## Not tried yet (ideas, 2026-12-04)

Discussed after Back Tap worked; the owner parked them for now. Each one
starts `RecordAudioNoteIntent` through the system, which does not ask to
unlock (like Back Tap), unless marked otherwise.

No code needed (set up on the phone, untested):

- **Back Tap triple tap:** a second action next to double tap, e.g. open the
  last note or start a text note (a separate destination folder needs the
  intent parameter below).
- **Control Center:** the same control, reached by swiping down on the Lock
  Screen, is a single tap there rather than a hold. Should run locked if
  Settings → Face ID & Passcode → Allow Access When Locked → Control Center
  is on.
- **NFC tag automation** (Shortcuts → Automation → NFC): touch a sticker on
  the desk, bed or car to start, again to stop. The XR reads tags in the
  background; whether the automation runs with the phone locked is
  unverified.
- **Other automations:** connecting to the car's or headphones' Bluetooth,
  arriving home, a time, a Focus turning on. Some ask for confirmation unless
  "Ask Before Running" can be turned off.

Small amounts of code:

- **Siri / App Shortcuts phrase** ("Record in Type", "Stop recording in
  Type"): an `AppShortcutsProvider`; Siri runs `.alwaysAllowed` intents on a
  locked phone and through AirPods. The suggested next step, with the haptics
  below.
- **Haptic or sound cue on start and stop**, for a Back Tap in a pocket.
  iOS mutes haptics and system sounds while recording unless
  `AVAudioSession.setAllowHapticsAndSystemSoundsDuringRecording(true)`.
- **Intent parameters:** a destination folder or "append to today's note",
  so double and triple tap can record into different places.
- **Auto-stop on silence:** stop and file after N seconds below a level
  (5–8 s). No touch to stop; a long pause mid-thought ends the note.

Not worth it or not available:

- **Now Playing controls / AirPods presses:** media play/pause on the Lock
  Screen and headphone clicks work locked, but a mixable session (needed to
  start in the background) cannot be the Now Playing app. Fragile.
- **Control icon that turns into Stop while recording:** see
  [IOS_LOCK_SCREEN_CONTROL_STATE.md](IOS_LOCK_SCREEN_CONTROL_STATE.md). It
  shows state only; stopping would still be a hold.
- Not available on the XR: Action Button, Dynamic Island.

## Debugging next time

- On the phone: Settings → Lock Screen recording → Copy. Lines: `Type launched
  (in background)`, `Record pressed`, `Live Activity started`, `Recording`,
  `Stop`, `Filed into Stream`, or `Could not start: ... [domain code]`. No
  `Record pressed` after a press means the intent never reached the app.
- Audio session codes are four-character codes: print the code in hex and
  read it as ASCII (560557684 → `0x21696e74` → `!int`).
- With a cable: `idevicesyslog -u <UDID>` streams the system log;
  `QuickRecordingLog` also writes to `os.Logger` (subsystem
  `com.digital.type.swift`, category `QuickRecording`).
- Release steps: `apps/ios/README.md` → Publish Type Swift for ad-hoc OTA
  installation. Build numbers 9–14 were used on 2026-12-04; the Swift bindings
  were regenerated for build 9 because core had changed.
