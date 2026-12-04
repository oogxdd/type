# Option: the Lock Screen control turns into Stop while recording

Status: **not implemented**, documented 2026-12-04 for later. Context and
what has been tried: [IOS_LOCK_SCREEN_RECORDING.md](IOS_LOCK_SCREEN_RECORDING.md).

Today the **Record audio note** control (bottom of the Lock Screen, Control
Center) always shows a microphone, and holding it toggles: start, then stop.
The option: while a take records, the control shows a stop square (and its
"on" tint), and back to the microphone when it stops.

What it gives: you see the state on the control itself. What it does not give:
stopping is still a press and hold, because every Lock Screen control needs a
hold. It does not solve "stop without unlocking with one tap".

## Why it is not a one-line change

The control is drawn by the **widget extension**, a separate process. On
every reload it asks the extension for the current value. The extension
cannot see that the app is recording: the microphone, `QuickRecording.take`
and the app's files are in the app's process and sandbox. So the two need
shared state:

- **App Group** (standard way): a shared container / `UserDefaults(suiteName:)`
  both can read. Needs the `com.apple.security.application-groups`
  entitlement on the app (`com.digital.type.swift.dev`) and the extension
  (`com.digital.type.swift.dev.recording`), a group (e.g.
  `group.com.digital.type.swift.dev`) registered in the Apple Developer
  account and enabled on both App IDs, and provisioning profiles that include
  it.
- `Activity<RecordingActivityAttributes>.activities` read from the
  extension: unverified; likely empty outside the app. Do not rely on it.

## Sketch

1. **State.** The app writes `quickRecordingActive: Bool` (and a timestamp)
   to the group's `UserDefaults` when a take starts and when it stops
   (`QuickRecording.start` / `stop`), then calls
   `ControlCenter.shared.reloadControls(ofKind: "TypeRecordControl")`.
   At launch, the app writes `false` unless a take is recording, so a crash
   does not leave the control stuck on Stop. The extension can also treat a
   very old "active" timestamp as stale.
2. **Control.** `RecordControl` becomes
   `StaticControlConfiguration(kind:provider:)` with a
   `ControlValueProvider` (`previewValue: false`,
   `currentValue()` reads the group default) and a
   `ControlWidgetToggle(isOn:action:)`. Its value label shows
   `mic.fill` / "Record" when off and `stop.fill` / "Stop" when on.
3. **Intent.** A toggle's action must be a `SetValueIntent` with
   `@Parameter var value: Bool`. Make the recording intent
   `SetValueIntent, AudioRecordingIntent, LiveActivityIntent` (the WWDC24
   control sample combines `SetValueIntent` with `LiveActivityIntent`):
   `value == true` starts, `false` stops (`QuickRecording`). The extension's
   copy stays a stub. The round widget and Shortcuts can keep the current
   button intent.
4. **Build and release.** Add the entitlements files to both targets in
   `apps/ios/project.yml`. The OTA release archives with
   `CODE_SIGNING_ALLOWED=NO`, so the archive may carry no entitlements and the
   export might drop the group. Plan on changing the archive step to sign
   (Apple Development is enough; `-allowProvisioningUpdates` with the App
   Store Connect key, as for export, so Xcode registers the group and updates
   the profiles). Then check that the exported IPA has the group in both
   signatures (`codesign -d --entitlements - Payload/Type.app` and the
   `.appex`) and in both embedded profiles before deploying.

## Risks

- The first release with a new entitlement can fail at export or install
  ("unable to install"). Budget a couple of OTA iterations.
- A toggle flips optimistically when pressed. If the intent fails (no
  microphone permission, session refused), the control must be reloaded so
  it goes back. Developer Forums
  [766780](https://developer.apple.com/forums/thread/766780) shows toggles
  getting stuck when an intent does not run.
- The control only updates when iOS reloads it, so it may lag a moment
  behind the Live Activity.

Effort estimate: a small amount of Swift (state, provider, toggle, intent
parameter), most of the risk in signing and provisioning.
