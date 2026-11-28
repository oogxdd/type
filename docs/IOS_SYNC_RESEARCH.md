# iOS (Swift) sync: research and directions

Status: **research notes** (2026-11-28). Scope is the full Type app
(`apps/ios`, `com.digital.type.swift.dev`), not TypeCapture. What is already
built is in `apps/ios/MIGRATION.md`; timing policy is in
[SYNC_TIMING.md](SYNC_TIMING.md); the transport is in
[IROH_SYNC_MENTAL_MODEL.md](IROH_SYNC_MENTAL_MODEL.md).

## Goal (minimum)

Open the phone → it reaches the desktop over Iroh from any network (no shared
Wi-Fi needed; the desktop must be awake with Type running) → sync starts on
its own → the menu's Sync rows and the Sync page show progress the owner can
read at a glance.

## Current state

- Built in `588b35d`: sync at launch and on return to the foreground, timed
  auto-sync while open, a sync before suspension (~25 s), status under the
  menu's Sync rows and on the Sync page.
- Built after: readable steps in the menu and on the Sync page,
  direct / via relay, `BGAppRefreshTask`, `BGContinuedProcessingTask` for
  Sync now on iOS 26 (merge `c879fa1`).
- First checks with the real desktop on the iPhone XR are under way.

## Progress display

Findings:
- The status is text: "Syncing… Receiving 3 of 9" (`LibrarySync.readProgress`,
  `SyncStatusLines`). The numbers are Git objects, not notes.
- Core phases (`getGitSyncProgress`): `idle`, `receiving`, `indexing`,
  `pushing`. There is no connecting phase, so the usually longest part (Iroh
  connect + SSH handshake) shows only "Syncing…".
- Small text syncs pass the transfer phases in milliseconds; counts flash.

Direction: stages plus a bar, derived in Swift without core changes.

```
Menu:
  Sync now
  Sync settings
  ━━━━━━━━░░░░  Getting changes from MacBook

Sync page:
  MacBook · via internet
  ✓ Connected
  ● Getting changes      ━━━━━░░░
  ○ Sending changes
  ○ Recordings
  ── at the end: Synced · just now · 3 notes updated
```

- "Connecting" = a cycle is running and no transfer phase has been seen yet.
- Bars are determinate when `objects_total > 0`, otherwise indeterminate; keep
  a stage visible for a minimum time so quick syncs do not flash.
- "N notes updated" from the cycle's `changed_paths` / `removed_paths`.
- "via internet / direct" from `getIrohClientStatus` (`relay` / `direct`).
- Recordings: "Sending recording 2 of 5" from the audio pass.

## iPhone XR (iOS 18) support

- The owner tests on an **iPhone XR**; its last iOS is 18. The app's
  deployment target is iOS 26 only because `iroh → netwatch → netdev 0.45`
  imports `nw_path_is_ultra_constrained`, which stops dyld on iOS < 26.
- Branch `feat/ios-15` (worktree `.worktrees/ios-15`, 2026-11-21, not merged):
  - `9b377bf` vendors `netdev 0.45.0` with that symbol resolved via `dlsym`
    and lowers the target to iOS 17. Applies cleanly to `feat/gpui-search`
    except for `apps/ios/README.md` and `apps/ios/MIGRATION.md`.
  - `6ad76e0` lowers further to iOS 15 (iPhone 6s): `ObservableObject`,
    `NavigationView`, stand-ins. Conflicts with most of the current UI and is
    not needed for the XR.
- Done 2026-11-28: `9b377bf` cherry-picked onto `feat/gpui-search` and the
  target set to iOS 18 (`MenuPan` uses the iOS 18 `UIGestureRecognizerRepresentable`).
  Builds; not yet launched on an iOS 18 device. Gate any later iOS 26 feature
  with `#available(iOS 26, *)` plus a fallback.

## Syncing while the app is not open

iOS gives a suspended app no CPU and no network; only the system can wake it,
on specific events. React Native rejected background tasks mostly because they
needed a headless JS runtime; the Swift shell calls the Rust core
(`gitSyncCycle`) directly, so that objection no longer applies.

| Option | iOS | Wakes on | Verdict |
| --- | --- | --- | --- |
| `BGAppRefreshTask` | 13+ | system's choice, ~30 s | Next after the minimum: safety net |
| `BGContinuedProcessingTask` | 26+ | user action, continues after leaving | Recordings only; fallback on iOS 18 |
| Local Push Connectivity (Wi-Fi) | 14+ | joining listed Wi-Fi SSIDs | Possible; entitlement by request |
| Bluetooth LE from the desktop | 13+ | desktop in BLE range | Deferred (owner prefers not to now) |
| Silent push (APNs) | any | server-sent push | Rejected: needs a server |

Things that do **not** work: Bonjour/`NWBrowser` (and the desktop's
`_typenotes-sync._tcp` mDNS advert) does not run while the app is suspended;
there is no public "wake on Wi-Fi join" API; `NEHotspotHelper` is restricted to
hotspot operators. With Iroh there is no discovery event: the phone learns the
desktop is online only by trying to connect, which needs the app awake.

Common limits: a user force-quit (swipe up in the app switcher) disables all
background wakes until the next manual launch. A sleeping desktop cannot sync,
whatever wakes the phone.

### BGAppRefreshTask

- Register one identifier in `BGTaskSchedulerPermittedIdentifiers` and the
  `fetch` background mode. Submit a request only while a sync is owed (or the
  last one failed); cancel it after a successful sync.
- The handler starts the Iroh client, runs the same sync path as auto-sync, and
  honours `expirationHandler` by cancelling the cycle. Audio is skipped.
- iOS decides when it runs (often hours, less for rarely used apps). Not a
  guarantee, just fewer stale "Waiting for computer" cases.
- Test in the debugger: `e -l objc -- (void)[[BGTaskScheduler sharedScheduler]
  _simulateLaunchForTaskWithIdentifier:@"<id>"]`.

### BGContinuedProcessingTask (iOS 26+)

For a long recordings transfer started by **Sync now**: the transfer keeps going
after the user leaves, with system progress UI. Must be submitted from the
foreground in response to a user action. On iOS 18 (iPhone XR) fall back to
`beginBackgroundTask` (~30 s); unfinished recordings stay on the phone and go
with the next sync, as they do today.

Built in `8d29a98`. Known issue: during the recordings step the task's
progress stays at 75%, because core reports the audio pass only when it ends;
iOS may stop a continued task whose progress does not move. Fix: per-recording
progress from core (`archiveMobileAudioWithIroh`). See `apps/ios/README.md`.

### Wi-Fi: Local Push Connectivity (`NEAppPushProvider`)

The only Wi-Fi-triggered mechanism. A Network Extension provider is started by
the system whenever the phone is on one of the configured SSIDs
(`NEAppPushManager.matchSSIDs`, e.g. home Wi-Fi saved at pairing), keeps a
connection to the desktop, and can post a local notification when the desktop
appears and the app (via an App Group flag) has unsynced notes.

Caveats to settle before building:
- Requires the `app-push-provider` Network Extension entitlement, **granted on
  request** by Apple (reported turnaround: days), for both app and extension.
- Designed for restricted networks without APNs (VoIP/messaging); approval for
  a notes app is not certain.
- Wi-Fi SSIDs only (no cellular). Triggers a Local Network prompt. Forum
  reports of unreliable connections and `stop` not being called.
- The desktop needs a small listener the provider can connect to (or the
  provider polls the existing Iroh/SSH endpoint).
- Running `gitSyncCycle` inside the extension is possible in principle but
  competes with the app over the notes store and extension memory limits; the
  first version should only notify.

Sources: [Local Push Connectivity](https://developer.apple.com/documentation/networkextension/local-push-connectivity),
[NEAppPushManager](https://developer.apple.com/documentation/networkextension/neapppushmanager),
[entitlement inquiry](https://developer.apple.com/forums/thread/819261),
[unreliable connection](https://developer.apple.com/forums/thread/783777).

### Bluetooth LE wake (deferred)

Idea: the desktop advertises a Type BLE service while it is awake and Type is
running, which is exactly when sync can succeed. The phone, scanning for that
service in the background, is woken by iOS when the desktop comes into range.

Desktop (GPUI, Rust):
- `CBPeripheralManager` advertising one fixed Type service UUID (optionally a
  per-pairing characteristic so two Type users nearby do not wake each other).
  Bindings via `objc2-core-bluetooth`, or a small Swift helper.
- `NSBluetoothAlwaysUsageDescription`; advertise only while a phone is paired.

Phone:
- `bluetooth-central` background mode; `CBCentralManager` with
  `CBCentralManagerOptionRestoreIdentifierKey` so iOS relaunches the app after
  a system termination; `scanForPeripherals(withServices: [typeUUID])`, only
  while a sync is owed.
- Alternative to test: a pending `connect` to the known desktop peripheral
  (never times out, wakes on reconnection); depends on the Mac's BLE identifier
  staying stable.

Flow on wake (~10 s, extend with `beginBackgroundTask`):
1. Desktop seen and a sync is owed → run the normal sync.
2. Success → clear the owed state, stop scanning, no notification.
3. Failure or out of time → local notification "N notes not synced with
   <desktop>", with a **Sync** action without `.foreground`, so tapping it runs
   the sync in the background without opening the app. Rate-limit (e.g. once
   per desktop appearance).

Limits: physical proximity only (~10 m); background scans are slower (seconds
to minutes, duplicates coalesced); Bluetooth permission on both devices; the
desktop side is new native code.

### Silent push

`content-available` pushes need APNs credentials on a server and are throttled.
Contradicts the no-server local sync model. Rejected.

## Proposed order

1. iOS 18 support (`9b377bf` + target 18), so the owner can test on the XR. Done.
2. Readable progress (stages + bar) in the menu and on the Sync page. Done.
3. Owner checks launch sync over Iroh with the real desktop, on and off the
   same Wi-Fi.
4. `BGAppRefreshTask`; `BGContinuedProcessingTask` for recordings on
   iOS 26. Done.
5. Not now: Local Push Connectivity, Bluetooth LE, silent push.
