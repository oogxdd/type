# GPUI migration — handoff / live status

## Trusted relay with server transcription (2026-12-20, branch `feat/relay-trusted-transcription`)

- Worktree `.worktrees/relay-trusted`. `bc44942` snapshots the uncommitted E2EE
  relay from `feat/ios-ai-call`. It also removes a duplicated `Clone` derive
  that stopped `type-sync-peer` from compiling. The trusted mode follows it.
- `type-sync-peer init --trusted` generates the vault key on the server and
  prints a `type-peer-trusted-v1:` code for all devices. The peer reports its
  mode and accepts only its own vault. Clients refuse mismatched modes. An
  encrypted peer is never converted.
- New crate `type-relay-worker` and `deploy/type-relay-worker.service`. The
  worker uses core's `MailboxAdapter::for_root` and new `FetchAudio` action,
  plus `recordings::server::ServerTranscriber`. A durable journal keyed by
  note UUID and audio hash survives restarts and re-applies kept transcripts.
- Folder mode `server` (`TranscriptionMode::Server`, TS union, Swift enum).
  GPUI Settings → Transcription offers it when this Mac uses a trusted relay.
  It also appears while chosen. The relay card and messages say
  "Trusted relay · not end-to-end encrypted". iPhone Transcription offers
  "On the trusted relay server", shows "Waiting for the server" and accepts
  trusted codes. [Setup and trust boundary](ENCRYPTED_SYNC_PEER.md#trusted-relay-with-server-transcription),
  [modes explained](RELAY_MODES.md), [journal](RELAY_TRUSTED_JOURNAL.md).
  Trusted units use `/var/lib/type-sync-peer-trusted`, beside an E2EE peer.
- Passed 8 peer tests, 142 core tests (incl. a loopback round trip: phone →
  trusted relay → worker → desktop that was off → phone, conflict and
  self-heal, mode mismatch both ways), 125 GPUI tests serially, 61 Swift
  tests, and the TypeScript typecheck for shared/mobile-core/mobile. Also
  10 mobile-core and 77 shared tests. A real-process smoke test ran
  `init --trusted` + `serve` + `type-relay-worker` + a synthetic device over
  real Iroh. The worker fetched only the pending audio, attempted AssemblyAI
  (blocked by a dead local proxy) and backed off. It stopped cleanly on SIGTERM.
- Not verified: a real AssemblyAI call from the worker, a Linux VPS build and
  systemd units, the Swift app/MobileWorkspace build (no disk space for the
  iOS XCFramework; touched files only parse-checked), a physical iPhone.

## Encrypted relay for GPUI and Swift Type (2026-12-20, uncommitted)

- Adapted the Iroh store and encrypted Git/audio exchange from
  `origin/feat/encrypted-sync-peer` (`5b10919`, retention proposal `e094c40`).
  [Setup and limits](ENCRYPTED_SYNC_PEER.md). GPUI Settings → Sync and the
  command palette support clipboard setup, secret device code export and
  manual sync. The unlocked desktop polls every 30 seconds when available.
- Core uses the current workspace write transaction and `_system/_recordings`.
  The Swift shortcut schedules an immediate exchange, with background uploads,
  deferred archive downloads, OS refresh requests and retries on foreground.
  Settings → Sync selects P2P or Relay independently on each device.
  P2P pauses the mailbox and starts desktop hosting. Relay stops hosting.
  The sidebar dot triggers a manual sync in Relay mode. A restart test checks
  that switching preserves the vault and blocks paused uploads.
- Passed 4 server tests, 133 core tests including loopback Iroh with independent
  profiles, 124 GPUI tests serially, 61 Swift tests, the Swift host smoke test,
  mobile-core typecheck and 10 mobile-core tests. Regenerated local Swift and
  React Native bindings. Built the arm64 device and simulator XCFramework
  and the unsigned Type simulator app. No user notes were used.
- Remaining checks include a VPS deployment and a physical iPhone shortcut
  under suspension, loss of connectivity and foreground recovery. The server
  retains ciphertext history and orphan uploads. Server transcription is deferred.

## Published GPUI 0.4.16 Apple Silicon (2026-12-04)

- [Type 0.4.16](https://github.com/oogxdd/type/releases/tag/gpui-v0.4.16) ships
  Settings and transcription work plus stale-route recovery and sync
  diagnostics. The release tag points to `55b38a5` on `main`. Independent
  Swift UI, widget, and OTA work stayed in the local feature branch.
- Local arm64 packaging passed 124 GPUI, 127 core, and 19 release-script
  tests. A transient upload failure occurred before Apple assigned an ID.
  Retrying the same signed app succeeded. Apple accepted app submission
  `13ff7872-52c1-4751-8090-72517773fc5b` and DMG submission
  `bd88b01a-0954-4457-b967-4b719e98a612`. The candidate workflow was
  restored immediately after the tag and draft upload.
- The downloaded DMG passed the manifest and SHA-256 checks, Sparkle feed
  and archive signature verification, Developer ID, both notarization
  staples, Gatekeeper, and the arm64 executable check. SHA-256
  `14622c7d5701f0ff9d68d59cd31391d6cbf5ba329dd438a1803d592e0218eef9`.
  The signed app launched, quit, and reopened with a synthetic Unicode
  fixture. This session lacked keyboard event access for interactive
  typing in the downloaded app. Native tests exercised editing and save.
- [Promotion](https://github.com/oogxdd/type/actions/runs/47223072905)
  succeeded with rollout interval `0`. The signed public feed matches the
  GitHub asset and lists 0.4.16 first with the arm64 requirement. Intel
  retains the compatible 0.4.14 item. The public DMG responds to a range
  request, and legacy GitHub Latest remains `desktop-v0.8.1`.

## Settings and processing queues (2026-12-03)

- Settings uses grouped navigation, a consistent content width and inline
  controls. A back arrow sits above the Settings heading, and Trash opens
  from the navigation footer. General previews each filename format. Phone
  pairing sits above Git, with Git credentials under a disclosure. Profiles
  show the active folder inline, and Keyboard pairs actions with shortcuts.
- New note and Settings remain visible whenever the notes sidebar is shown.
  Older appearance files can still contain the retired `rail` value. The
  writing timer is now in New note's context menu.
- Transcription opens on its Queue tab beside Single recording. The queue
  shows active work first and can filter to failed recordings from its failure
  count. Failed rows show short reasons with full details on selection. Both
  tabs use a searchable, paginated list in the main settings scroll area. The
  desktop settings offer only the Mac's automatic processing switch and its
  provider. Microphone capture remains in the command palette.
- Recording transcription and handwriting OCR have independent actions in
  Settings and the command palette. Configured cloud providers show missing
  key guidance next to their controls. Running OCR leaves recording scheduling
  to its own action and the existing automatic routing.
- New cloud jobs in the shared AssemblyAI adapter request
  `assemblyai-stt-3-7` with `universal-2` fallback. Automatic language
  detection supports native code switching on 3.7 and the request enables it
  explicitly for Universal-2. The request preserves the previous clean-text
  default by setting `disfluencies: false`.
- Synthetic GPUI coverage checks independent provider credentials, the
  failure filter and selection, shared vertical scrolling, legacy sidebar
  preferences, and the timer context menu. The cloud request test uses a
  loopback AssemblyAI mock. All 127 core tests and 124 GPUI tests passed on
  macOS. The updated Type GPUI Dev bundle was signed locally and opened with
  synthetic fixtures, then relaunched at the user's request with
  `--dev --production` after checking for another running desktop shell.
  [The transcription handoff](GPUI_TRANSCRIPTION_HANDOFF.md) records design
  decisions and open questions for the next iteration.

## Iroh reconnect and sync diagnostics (2026-12-03)

- Desktop Settings → Sync and native Swift Sync settings can copy recent local
  transport events. The reports retain outcomes after successful retries and
  do not contain note names, paths, network addresses, or pairing credentials.
- Core starts refreshing routes for the paired endpoint two seconds into a
  stalled dial. The regression uses a synthetic desktop and a stale port,
  publishes the fresh address, and asserts that the phone reconnects to the
  same Iroh identity without changing the supplied pairing.
- Checks passed on macOS: 127 core tests, 121 GPUI tests (including the
  Settings clipboard action), 60 Swift tests, a Swift simulator build, and
  `type-ffi` compilation checks for `aarch64-apple-ios`.
- Testing recovery across real Wi-Fi and relay transitions with updated
  builds on a physical iPhone and Mac remains open.

## Published GPUI 0.4.15 Apple Silicon (2026-11-28)

- Published [0.4.15](https://github.com/oogxdd/type/releases/tag/gpui-v0.4.15)
  at user request, shipping all of `feat/gpui-search` (fast-forwarded into
  `main` at `3407763`) plus release commit `b7ef230`: grep note search, sidebar
  click focus, click-to-Insert, sidebar Ctrl+D/U paging, Type Capture QR and
  shared core changes. iOS-only commits do not affect the desktop bundle.
- Built locally for arm64 with `desktop:release:local` (warm arm64 cache);
  Intel clients stay on 0.4.14 through the feed's arm64 hardware requirement.
  The wrapper's checks passed: GPUI 51 library + 70 binary, core 125 and the
  release-script tests. Apple accepted the app (`c9463fae-035a-4c1c-ad8d-e769aa6b1054`)
  and DMG (`0fea1ed2-885e-4251-bc7f-4bd0500a39df`). Notary profile restored by
  the maintainer from the existing team API key (see RELEASING.md).
- Tag and draft were pushed together; the duplicate candidate run `46185626930`
  stopped at "Release already exists" as designed.
- Downloaded draft verified: manifest version/arch/commit/bundle ID, DMG
  SHA-256 `10c4f3aee7c58b3f9544701fcc4ea7bb579dd9948517635afea6c97229092e60`,
  previous-feed baseline equal to the live 0.4.14 feed, DMG and app Developer ID
  signatures, staples, Gatekeeper (Notarized Developer ID), arm64 executable,
  Info.plist version/feed URL, Sparkle feed and enclosure signatures. The
  downloaded app launched on a synthetic `--data-dir` profile and stopped
  cleanly; no Unicode typing/quit/reopen automation was run this time.
- Promotion `46185780803` succeeded with rollout interval `0`. Live feed via
  `gh` and the public URL is identical, signed, lists 0.4.15 first (arm64) and
  retains earlier items; the DMG URL returns 200. Legacy Latest stays
  `desktop-v0.8.1`. The user's running production app was not restarted;
  update via Settings → Updates → Check for updates. UI/feel is for the user.

## Sidebar focus, click-to-Insert and sidebar paging (2026-11-28)

- Committed on `feat/gpui-search` (GPUI files only; concurrent iOS work in the
  tree was left unstaged). Clicking a note row (profile Stream/Folders and
  Open Folder tabs) opens it but keeps the sidebar focused, so j/k continue
  there; Enter or Ctrl+W moves into the editor as before.
- With Vim on, a plain left click in the editor enters Insert at the clicked
  caret; a drag or double/triple click becomes Visual over exactly that text.
  Cmd/Ctrl-clicks (links) and Alt-clicks keep the mode; preview is unaffected.
- Ctrl+D / Ctrl+U in a focused sidebar: **Half page** (default; the list scrolls
  with the selection, as in the editor) or **Day / folder**, chosen under
  Settings → Keyboard → Sidebar paging and stored in app-data
  `gpui-appearance.json` as `sidebar_paging`. Day / folder stops at Stream day
  groups (expanded months/weeks/sections are skipped, collapsed ones stop), at
  every folder in Folders and at directories in Open Folder tabs. Neither mode
  wraps; Ctrl+U first returns to the start of the current group.
- Folder-tab rows now have stable test ids (`folder-row-<entry id>`).
- Checks: `cargo test -p type-gpui -- --test-threads=1` passed (51 library + 70
  binary tests), including new synthetic-profile tests for row clicks, editor
  click/drag modes, both paging modes in Stream and Folder tabs.
  `git diff --check` passed. UI/feel is left for the user; not run on non-macOS.

## Native iOS camera pairing (2026-11-26)

Desktop Settings → Sync keeps the ordinary phone code and adds a collapsed
**Type Capture QR** disclosure while the server has an Iroh ticket. Both codes
carry the same server credentials. Their URL schemes select the library or
capture app in the iPhone Camera. The sidebar continues to show the ordinary
phone code. The mobile workspace baseline is `a45f146`.

Checked with synthetic profiles: 47 GPUI library and 67 binary tests, including
collapsed/expanded QR rendering. iOS simulator pairing and delivery checks are
recorded in [the native iOS journal](../apps/ios/MIGRATION.md). A physical
iPhone scan remains to verify live camera recognition.

## Grep-style note search (2026-11-11)

- Commit `797ebe9`, branch `feat/gpui-search`, based on current `origin/main`
  `8c7d3cb` (published GPUI 0.4.14 plus release documentation). Prior six
  unpushed feature-branch commits were pushed before starting, as requested.
- User chose direct file search after discussing memory and SQLite indexes.
  No index or corpus loading at startup/open: query scans Markdown through
  core reads on the background executor, with 180ms debounce, cooperative
  cancellation and generation guards. Literal Unicode case-insensitive words
  match body/path; all terms required. No external grep executable needed.
- Search icon beside Stream/Folders filter, Cmd/Ctrl+Shift+F and palette command;
  arrows/Enter/Esc, bounded 100 results and six rendered rows, title/path/snippet,
  total and unreadable-file counts. Flush drafts before search; outside click
  consumes the full click. Stream/user folders included; Trash, internal content,
  dot entries, root AGENTS.md and symlinks excluded. Lock/profile switch clears
  results and cancels work. Encrypted bodies use existing unlocked core access;
  no plaintext search cache or network calls.
- Synthetic 3000 files (~54MB): six complete scans took 208–216ms in debug/test
  build on this Mac, with OS cache warmed by fixture creation; debounce adds
  180ms. Not a cold-cache or production-data measurement. Literal regex matchers
  replaced a slower per-file lowercase copy (578–762ms).
- Validation: full `cargo test -p type-gpui -- --test-threads=1` passed outside
  sandbox (47 library + 66 binary tests, including audio). Synthetic disk tests
  cover full bodies, Unicode, scope, edits/moves/deletes, limits and cancellation;
  UI tests cover debounce, replacing queries, result opening, draft flush and
  closing/backdrop consumption. `git diff --check` passed. Existing unused helper,
  test-variable and upstream `block` warnings remain.
- Design and future path: [SEARCH.md](SEARCH.md), including measured baseline,
  persistent FTS only if needed, optional multilingual embeddings/chunks/hybrid
  ranking, local storage, encryption and MCP privacy boundaries.
- Remaining: user review of UI/feel, cold-cache/real-corpus latency, non-macOS
  execution; no mobile/Open Folder search, phrase/regex/fuzzy syntax, match
  highlighting or jump to matching offset yet. App not restarted or released.


## Published GPUI 0.4.14 universal (2026-11-09)

Release/handoff details: [HANDOFF_GPUI_0.4.14.md](HANDOFF_GPUI_0.4.14.md).

- Published [0.4.14](https://github.com/oogxdd/type/releases/tag/gpui-v0.4.14),
  immutable source `cedc84e`, feature commit `ea95979`. Includes writing practice
  timer, Cmd+/ palette, line-number command and accumulated Markdown/folder
  preview improvements. Existing mobile/iOS source commits were explicitly
  approved for main; this release distributes only macOS desktop.
- Ordinary CI `42541204658` passed TypeScript, Linux workspace and native GPUI.
  Local and candidate release checks passed: GPUI 45 library + 64 binary tests,
  core 118 tests, release scripts 19 tests. The earlier sandbox audio failure
  passed outside the sandbox; no audio code changes or skipped tests.
- First local arm64 build compiled in 6m18s and signed, then failed notarization
  because the saved password profile was absent. The user asked for a wider
  search: found an existing team App Store Connect API key documented in mobile's
  local TestFlight guide; validated it against Apple's desktop history, restored
  `type-gpui-notary`, and reran local preflight successfully. No new secret was
  entered, printed or rotated. RELEASING.md documents this recovery route.
- Kept the already-running CI build as the sole universal candidate producer.
  Candidate run `42541710814` succeeded; its functional checks took 16m38s and
  packaging ran 01:00–01:21 UTC. Apple accepted app submission
  `3655f263-48a5-4ce2-84ea-79e63c1ffb8a` and DMG submission
  `a767cc89-7d07-4ae8-bb42-7b364ed57581`.
- Actual downloaded candidate passed source/manifest/SHA-256, Sparkle signatures,
  Developer ID, app/DMG staples, Gatekeeper, arm64 + x86_64 slices and updater
  configuration checks. A synthetic-profile Unicode/save/Cmd+Q/reopen smoke
  passed for both the local arm64 and downloaded universal builds. CoreGraphics
  events targeted exact test PIDs; AppleScript Unicode/quit/AX were unreliable.
- Promotion `42586170786` succeeded at 08:28–08:29 UTC with rollout interval `0`.
  GitHub-download and public-URL live feeds passed signature/version/URL checks.
  Legacy GitHub latest stays `desktop-v0.8.1`.
- DMG SHA-256:
  `248b4e783e64873613032ba8c57d7bd21fb9c1e7dd128d3febdbdf1afd561ee3`.
- Disk filled during candidate copying; removed only obsolete generated test
  executables and temporary bundles created in this session. Release caches
  preserved; about 400 MiB free remains. No personal notes used or user apps
  restarted. UI/feel, production updater installation and physical Intel
  execution remain for user review. Release publication is complete.

## Writing practice timer and command shortcuts (2026-11-09)

- Working-tree implementation: timer icon to the right of New note, duration
  modal (15 minutes by default, whole minutes 1–180), and Start creates a normal
  Stream note in Insert mode with Markdown preview off. The sidebar and folder
  tabs are hidden for the session, without changing the saved sidebar preference.
- A small countdown and Finish action remain above the editor. At zero it shows
  “Time is up” without stealing focus or blocking further writing. Finish restores
  the usual layout; navigation away, locking, settings or profile changes end the
  session. Timers are session-only and do not resume after restarting the app.
  Existing autosave and draft/conflict guards apply to the new note.
- Cmd+/ (Ctrl+/ off macOS) aliases Cmd+K in the single keyboard owner. The palette
  includes Toggle line numbers for profile notes and ordinary folder tabs, using
  the existing persisted preference, plus Start / End writing commands.
- Checks: full GPUI suite: 45 library + 63 binary tests passed; the existing audio
  player test failed because audio output could not start (same documented
  environment failure as before). Both new writing/shortcut tests passed again
  after extending coverage for a custom duration, navigation and preservation of
  a hidden-sidebar preference. Fixtures use synthetic notes only.
- UI/feel, real-time waiting through sleep/backgrounding and non-macOS runtime
  remain for manual review. No commit, publication or app restart performed.
- Dev bundle built successfully with `desktop.py bundle --test-support` at
  `target/bundle/Type GPUI Dev.app`; the running app was left open.

## Link previews moved to an experiment (2026-11-09)

- User requested removing listing hover previews while retaining Cmd-click.
  Preserved the full implementation at `5570bf5` on
  `experiment/gpui-link-previews`. The working branch removes preview fetching,
  popup/cache modules, the settings toggle, and direct `wry`/`reqwest`
  dependencies. Existing cached files/preferences are harmless and ignored.
- Link colors, Cmd-hover underlines and Cmd-click remain, including links below
  the first viewport. The scroll regression uses a synthetic fixture.
- Previous preview milestones below describe the experimental branch only.
- Verification after removal: 45 library and 61 binary tests passed, including
  Cmd-click after scrolling. The same recording-player test still cannot start
  audio output; this failure was present before removing previews.

## Commit and dev launch checkpoint (2026-11-09)

- User requested committing and pushing all pending work on
  `feat/gpui-markdown-preview`, then launching the isolated desktop dev app.
  This checkpoint includes editor links/optional listing previews, the React
  Native domain/application/platform reorganization, and the first native Swift
  iOS shell with its opt-in UniFFI binding generator.
- Checks: mobile Vitest 30 files / 206 tests passed; mobile TypeScript check
  passed; Swift domain tests 6 passed; `git diff --check` passed. GPUI tests:
  49 library tests and 65 binary tests passed; the remaining recording-player
  test failed twice because audio output could not start. Audio playback needs
  checking with an available output device. No unrelated audio changes made.
- Fresh native dev build with `gpui-kit/test-support` passed. Build profiles
  used debug info disabled and incremental compilation disabled to limit disk
  use. Existing dead-code and upstream `block` warnings remain.
- Launch target is the separate `Type GPUI Dev.app` bundle with `--dev` and
  its default isolated data. The running production `Type GPUI.app` is left
  open. UI/feel, physical iOS/Android workflows, and audio output remain for
  user testing; native iOS scope/limitations are in `apps/ios/MIGRATION.md`.

Updated: 2026-10-28. This is an unfinished migration; update this file after each milestone.

## Where to continue

- Current branch: `main`; latest published release GPUI 0.4.13 (2026-10-19,
  Apple Silicon). Feature work continues on `feat/gpui-image-attachments`;
  merge `main` into it before more work to pick up the release commits.
- Current checkout: `/Volumes/KINGSTON/Projects/type/app`; historical worktrees
  remain under `.worktrees/`.
- Base: `081cc4cb`; core shell: `5ff01346`; handoff: `6bb5378a`; UI/keys/tests: `f1efa117`; launcher/CI: `e88e3635`; nested Stream calendar: `6997f7be`; Earlier click fix: `9f39b292`.
- New shell: `apps/gpui` (`type-gpui`). Existing `experiments/gpui-demo` is untouched.
- User wants progress committed along the way. On 2026-10-01 the user requested
  setup and release work for the native updater. The user will test UI and feel;
  agents verify functionality. Production notes are not used for release tests.
- Everyday text notes and the nested Stream remain the production-trial baseline.
  On 2026-10-06 the user also requested audio playback, recovery of local Whisper
  after moving its model, and optional per-recording AssemblyAI transcription.
  OCR and multi-note viewing remain outside this audio milestone.

## User requirements

- Native GPUI desktop over existing framework-free `type-core`; mobile unchanged.
- Simple Markdown editor from the experiment is sufficient; full Tiptap parity unnecessary.
- Prioritize hotkeys and keyboard focus.
- Match the original Tauri screenshot: dark, spare two-pane screen, New note / mic / handwriting in sidebar header; tabs below; Settings and small status dot at bottom; no global top toolbar or duplicate title above editor.
- Tab names: **Stream / Folders**. **Ctrl+W** toggles nav/editor even on macOS. Tab toggles the two views only when navigation has focus.
- Insert: native thin blinking caret; Normal: translucent character block; Visual: blue block and selection, like original CSS.
- Cmd+K sections (original: Selection / Create / Navigate / View); outside click closes and must never activate the underlying button/row/editor.
- Restore line numbers.
- Investigate larger H1/H2/H3 only; do not implement yet.

## Implemented

### Markdown preview (2026-10-28, branch `feat/gpui-markdown-preview`)

- Cmd/Ctrl+E or Cmd+K “Toggle Markdown preview” replaces the profile-note
  editor with gpui-base `TextView::markdown`: GFM tables (including `<br>` in
  cells), lists, quotes, code blocks, links and images. Attachment targets
  resolve through core `resolve_note_attachment`; other URIs load as-is.
- The toggle persists across note switches for the session. The pane holds app
  focus, so chords and Ctrl+W still work; plain Esc or `i` returns to the
  editor, and every other plain key is swallowed so Vim cannot edit the hidden
  buffer.
- Ordinary folder tabs (Open Folder) have their own toggle, focus handle and
  attachment resolution relative to the folder root. Cmd+K there now opens the
  palette with folder-safe commands only (preview, theme); previously it was
  swallowed, and profile commands still never act on an ordinary folder.
- Folder-tab previews of other formats (`convert.rs`, pure and read-only):
  CSV/TSV (RFC 4180 quoting; `,`/`;`/tab detected from the header) and
  top-level JSON arrays of objects open in gpui-component `DataTable`
  (`grid.rs`): virtualized rows (no row cap), resizable columns, click-to-sort
  (numeric-aware, display order only), cell selection with arrows or hjkl;
  multiline cells show on one row. Other JSON renders as a Markdown outline
  (nested record arrays as GFM tables, 1000 rows / 5000 nodes cap; invalid
  JSON shows the error and source). Both keep their editor; ⌘E toggles, and
  the conversion is cached while the text is unchanged. Tables inside Markdown
  and DOCX stay in `TextView` because they flow with the document.
- `.docx` opens without an editor, always rendered: zip + quick-xml read
  `word/document.xml` with styles (headings by name/outline level), numbering
  (bullet vs ordered, nesting), bold/italic/strike, external hyperlinks, tables
  (nested ones flattened), embedded raster/SVG images served from memory
  (`docx:` URIs). Deleted revisions, field codes and fallbacks are skipped;
  footnotes, comments, headers/footers, EMF/WMF images and legacy `.doc` are
  not shown. Refresh re-reads the file; nothing is ever written back.
- Ctrl+W from the preview pane now moves to the folder tree.
- Markdown/DOCX tables in the preview (profile notes and folder tabs): the
  `TextView` style mirrors the component theme's rich-text style plus
  `overflow-x: scroll`, so wide tables keep measured column widths and scroll
  sideways while cells still wrap `<br>`/lists. Each table has an
  "Open as table" action (`table_actions`) that opens its plain-text cells in
  the same `DataTable` over the document; Esc or "Back to document" returns,
  hjkl/arrows move the selection. The opened table is session-only and tied to
  its note/file.
- Not done: a preference to remember the mode, scroll sync with the editor
  cursor. Real Word-authored files were not available here (only textutil
  output, which has no semantic styles); rendering feel needs user testing.
- Checks: `cargo test -p type-gpui -- --test-threads=1` (44 + 60).

### Clickable links in editors (2026-11-01)

- `http(s)://` links in notes and Open Folder text tabs are coloured with the
  theme link colour and open in the default browser on Cmd+click (Cmd-hover
  underlines them). `document::link_ranges` finds bare URLs, `<autolinks>` and
  `[label](url)` targets, trimming trailing punctuation and unbalanced brackets.
- Wiring: `editor::link_support` installs a Kit `DefinitionProvider`
  (`LinkTargets`, non-ASCII paths percent-encoded) plus a `TextDecorationCollection`
  refreshed by `editor::color_links` (notes: with the 120ms tag refresh; folder
  tabs: on every change). Kit finds the link only on pointer movement, so the
  editor pane replays the pointer when Cmd goes down on a still mouse.
- Not done: rendered Markdown preview links (not touched), `[[wiki]]`/relative
  note links, non-http schemes such as `mailto:`. Real-browser opening and feel
  are untested here (tests assert `open_url`).
- Checks: `cargo test -p type-gpui -- --test-threads=1` (45 + 61).

### Hover preview for list.am links (2026-11-02)

- Hovering a `list.am/.../item/<id>` link in notes or Open Folder text tabs
  shows a popup with the listing title and a photo slider (arrows, wrap-around,
  `n / total`). Other links get no preview and cause no network traffic.
- Why a web view: list.am answers plain HTTP with a Cloudflare challenge
  (`403`, `cf-mitigated: challenge`). A hidden `wry` WKWebView child of the main
  window (parked off-screen, created on the first hover) passes it by itself in
  about 3s with no captcha; no fingerprint spoofing. The rendered DOM is polled
  until the URL contains `/item/<id>` and the gallery script
  (`po127.init('#po127', {img:[...]})`, fallback `og:image`) is present. Photos
  (only `*.list.am` https) are then downloaded with plain `reqwest` and need no
  browser.
- Code: `link_preview.rs` (lib, pure: `previewable`, `parse`, cache key, 7-day
  disk cache under `<app data>/link-previews/<fnv>/{meta.json,N.jpg}`,
  `download`), `link_hover.rs` (bin: global hub, one-at-a-time fetch queue,
  Kit `HoverProvider` that always returns `None` so the engine draws nothing,
  popup in `EditorAppearance::render`). The popup closes after a 250ms grace
  when the pointer is on neither link nor popup, when the pane is left, or on
  any text change (`color_links`).
- Checked: 4 parser/cache unit tests, a UI test (hover opens the popup, arrow
  clicks cycle 1/2/0, leaving closes it, other links ignored) using a seeded
  cache, and a manual run of the real app against the real listing
  (`--data-dir` temp profile): title plus 7 photos cached. Totals: 49 + 62.
- Untested: how the popup looks and feels with real JPEGs, behaviour when
  Cloudflare shows an interactive captcha, other windows/profile switches (the
  web view belongs to the window it was created in), non-macOS. Failed loads
  show "Preview unavailable" and are retried after 30s. Other sites would need
  their own `previewable`/`parse`.

### Published GPUI 0.4.13 Apple Silicon (2026-10-19)

- Release commit `040557ee` (merge `7893d912` of the drag hit-test and `mv`
  ranking fixes), built locally from `.worktrees/gpui-release-0.4.13` with
  `--architecture arm64` in 6m31s; app and DMG notarized (DMG submission
  `110bbd42-9930-44d3-b35e-0d87340fbad3`), DMG SHA-256
  `fd5beaab31b764786004517d2ab67cfeca135570ef118ff63b900f3509839bf4`.
- Draft uploaded, promoted by run `39170617043` with rollout interval `0`;
  the live feed lists 0.4.13. Speed-up ideas: RELEASING.md "Faster releases".

### Folder drag targets and `mv` ranking (2026-10-19, branch `feat/gpui-image-attachments`)

- `2943d261`: Folders drag hit testing assumed 36px rows while rows render at
  32px, so the target drifted above the pointer and row drops were ignored
  (root reorder, nesting, and sibling reorder inside a folder). Rendering,
  layout and hit testing share `tree_moves::ROW_HEIGHT`; a UI test checks row
  bounds against `row_at` and the three moves persist through refresh.
- `2401788d`: `mv` suggestions rank exact, prefix, word-start, substring, then
  letter-order folder-name matches, shallower first, instead of alphabetical.
- Checks: `cargo test -p type-gpui -- --test-threads=1` (40 + 56). Pointer drag
  feel is untested by automation; the user reported the drag visuals still feel
  hard to read. Candidate polish: depth-indented insertion line, larger Inside
  zone, compact drag ghost, shorter auto-expand delay.

### Published GPUI 0.4.12 Apple Silicon (2026-10-18)

- Release commit `031fef67` (features fast-forwarded from
  `feat/gpui-image-attachments`), built locally from clean worktree
  `.worktrees/gpui-release-0.4.12` with `--architecture arm64`; app and DMG
  notarized (DMG submission `d704ec9a-60ae-4b86-a120-3b1bd4c458e1`), DMG SHA-256
  `5c2c4c801fa01e179d729494d8adf1eb781d7ed6853001ec1d555512eb5368e7`.
- Tag pushed without disabling `gpui-release.yml`; its duplicate run
  `39157992574` failed. Draft uploaded, then promoted by run `39160335108`
  with rollout interval `0`. The live feed lists 0.4.12. Pre-promotion DMG
  testing skipped; the user updates through the in-app updater.

### Manual Stream day cutoffs (2026-10-18, branch `feat/gpui-image-attachments`)

- Cmd+K / note context menu “Move to previous day” groups the selected note and
  every earlier note of its calendar date under the day before; “Move back to
  its day” undoes from a note onward. Files are untouched; storage is synced
  `.type/day-cutoffs.json`. Design, rule and rejected options:
  [STREAM_DAY_CUTOFFS.md](STREAM_DAY_CUTOFFS.md).
- Not done: mobile and MCP still group by calendar date.

### Pinned folders, note flags/tags and compact Stream week (2026-10-18, branch `feat/gpui-image-attachments`)

- Pinned folders: `p` on a folder in Folders, Cmd+K “Pin folder …”, or the
  folder context menu. Pins render first (badge “Pinned”) and stay in the tree.
  Pinned copies use `pin:`-prefixed row ids (`navigation::PIN_PREFIX`); every
  file action strips it (`navigation::path`, `workspace::file_id`). Pinned rows
  are not drag sources or targets. Storage is the synced
  `.type/pinned-folders.json` (`{"folders": [...]}`, other keys preserved) via
  core `load/save/remap_pinned_folders`; folder rename/move remaps pins.
- Root `AGENTS.md` (an agent pointer to `_system/agent`) is hidden from Folders.
- Note properties in core: plain `key: value` frontmatter lines exposed as
  `NoteMeta.properties` and written by `Notes::set_note_property`. A flag is a
  property with value `true`. Reasoning and next steps:
  [NOTE_TAGS_PROPERTIES_FLAGS.md](NOTE_TAGS_PROPERTIES_FLAGS.md).
- Cmd+K: `fl <name>` toggles a flag on the selected notes, `tag <name>` toggles
  a frontmatter tag (`Tab` after `fl`/`tag` enters the mode). Mixed selections
  converge on set. Rows show flags and frontmatter tags as a badge.
- Active now hides archived **and** `reflection: true`; new Reflections filter.
- Stream's current week hides empty days; Today always stays.
- Not done: enum property commands (`set status done`) and value lists, a
  configurable Active-hidden list instead of the hard-coded `reflection`,
  mobile/MCP awareness of properties and pins.
- Checks: `cargo test -p type-gpui -- --test-threads=1` (53 + 39),
  `cargo test -p type-core --lib` (117; the AssemblyAI local-socket test flaked
  once and passed on rerun), `cargo check -p type-ffi`, `npm run typecheck`.

### Image attachments in profile notes (2026-10-18, branch `feat/gpui-image-attachments`)

- Dropping image files on the editor pane, or Cmd/Ctrl+V with image data or
  copied image files on the clipboard, copies the bytes into
  `_system/_attachments/<UTC yyyymmdd-hhmmss>-<6 hex>.<ext>` through core
  `save_note_attachment` (create-new, never overwrites, 50 MB cap) and inserts
  `![](/_system/_attachments/…)` on its own line. A leading `/` means
  notes-root relative, so links survive note moves; `resolve_note_attachment`
  also accepts note-relative targets and rejects URLs and root escapes.
- png/jpg/webp/gif are stored as-is; TIFF/BMP (macOS screenshots, Safari) are
  re-encoded as PNG so mobile can display them later. Other dropped files are
  rejected with an error. Drops insert after the line under the pointer.
- Image-only lines outside fenced code render as a one-row thumbnail painted
  over their source (`EditorAppearance::render_images`). The cursor line,
  loading images and unreadable links show the Markdown source instead.
- Not done: ordinary folder tabs, mobile, larger-than-one-row previews (gpui-kit
  0.7 has no block decorations), orphan cleanup after a link is deleted, HEIC.
  Attachment bytes are not covered by note-body encryption (same as handwriting
  and recordings). GPUI's macOS pasteboard prefers plain text over image data,
  so a browser copy that also carries text pastes the text; needs user testing.
- Checks: `cargo test -p type-gpui -- --test-threads=1`, `cargo test -p
  type-core --lib`.

### Published GPUI 0.4.11 Apple Silicon (2026-10-17)

- Release commit `24c60d69` (merge `5bd287b4`), built locally from clean worktree
  `.worktrees/gpui-release-0.4.11` with `--architecture arm64`; app and DMG
  notarized (DMG submission `c69fd949-575a-4cdc-b349-071084cbe5a2`), DMG SHA-256
  `790e8883932044b29942ee533243d34b329963f46a6846909b8c4040685a0ca8`.
- The first attempt hit a `notarytool` SIGBUS during DMG upload; later attempts
  failed preflight on intermittent GitHub connectivity and passed on retry.
- Tag pushed without disabling `gpui-release.yml`; its duplicate run stops on the
  existing-release guard. Draft uploaded, then promoted by run `39059914009`
  with rollout interval `0`. The live feed lists 0.4.11. The user skipped
  pre-promotion DMG testing; install/update feel remains for user review.

### Audio branch merged into main (2026-10-17)

- Merged `wip/gpui-audio-20261006` (audio playback, per-recording transcription,
  iOS 0.4.6 fixes) into main for the next desktop release. Reconciled with the
  push-driven refresh: note refresh still never scans the processing queue.
  Automatic queuing of synced recordings moved from refresh into
  `refresh_processing`, triggered by a `transcribe_pending` flag set on local
  sync pushes and after jobs (Git sync, imports); dirty drafts still defer it.
  Settings → Transcription loads recordings through the same throttled scan,
  replacing `refresh_recording_settings`. Recordings that were pending before
  launch are queued after the next push/job or via the explicit Queue action.

### Manual AssemblyAI transcription for one recording (2026-10-06)

- Milestone commit: `095c2ea0` — `feat(gpui): add audio playback and per-recording transcription`.
- Settings → Voice transcription now includes a searchable recording picker,
  selection/status/audio availability, existing Whisper/AssemblyAI JSON markers,
  an Open recording note action and explicit Transcribe with AssemblyAI button.
  The device-local API key is editable even while Whisper is the desktop default.
  Manual dispatch selects AssemblyAI only for that job and never changes the
  configured default. Queued/running recordings cannot be submitted twice.
- Replace note text is enabled by default and persisted as a device-local GPUI
  preference. Disabling it saves AssemblyAI JSON without changing the note body.
  Queue/processing/failure updates now retain existing text and unknown
  frontmatter. Successful replacement happens only after artifact persistence.
- Full provider results are stored beside the audio as
  `<stem>.whisper.transcription.json` and `<stem>.assemblyai.transcription.json`.
  Existing `<stem>.transcription.json` remains the Whisper compatibility artifact;
  AssemblyAI never overwrites it. JSON writes use atomic replacement; enabled
  note encryption stores ciphertext in a JSON envelope instead of plaintext.
  Locked retry requests are rejected. Existing plaintext artifacts are not
  migrated automatically.
- AssemblyAI retains the full completed response, including word timestamps,
  confidence and detected language. Requests use language detection with the
  official ordered `universal-3-pro` / `universal-2` model fallback. Primary API
  source: https://www.assemblyai.com/docs/coding-agent-prompts.
- Recordings also refresh in Settings while an ordinary folder tab is active,
  without switching back to profile notes. UI/feel remains user review.
- Sidebar note rows show a small microphone at the right edge for recording
  metadata (`audio_recording` or a nonempty recording audio path), independently
  of transcription status/audio availability, in both Stream and Folders.
- Validation: all **108 core tests** and **83 GPUI functional tests** passed
  (36 library + 47 native), plus GPUI doc checks. Core includes synthetic
  upload/create/poll HTTP coverage that preserves all AssemblyAI response fields,
  independent artifacts, default/backward-compatible replacement, edits during
  processing, failure retention, unknown frontmatter and artifact write failures.
  GPUI verifies real selection/checkbox interaction, persisted replacement,
  explicit per-job provider with unchanged Whisper default, missing key/audio,
  active jobs, profile-selection reset, the right-edge microphone marker and
  Settings refresh with an ordinary folder open. Loopback HTTP/SSH and native audio checks used sandbox escalation;
  no actual recording or API key was sent to AssemblyAI. A final focused core
  regression also verifies clearing a stale AssemblyAI ID on Whisper completion.
  Formatting and diff checks passed. Cloud quality, microphone capture and
  Linux/Windows runtime remain untested; see the remaining-work list below.
- Built the final Dev binary in the isolated cache, refreshed
  `experiments/gpui-demo/target/bundle/Type GPUI Dev.app` using the launcher's
  atomic executable replacement, and verified its refreshed ad-hoc signature
  with `codesign --verify --deep --strict`. The running shell remains on its
  original executable until the user relaunches. No app restart, installed
  production app replacement, live cloud upload, push or publication.

### Recording playback and local Whisper recovery (2026-10-06)

- Added a compact recording panel above the Markdown editor: lazy native macOS
  playback, pause/resume, elapsed/duration display, ±10-second seek, transcription
  status/queue position/progress, Transcribe/Retranscribe and external opening.
  Missing audio explains phone sync; failed transcription has a short error and
  expandable details. Playback stops on note/profile/workspace/settings changes,
  locking or disappearing audio. Validates recording storage through core and
  checks the security gate; no copied audio or plaintext preview files.
- GPUI now automatically queues available nonterminal recordings in Desktop
  routing mode during its existing background refresh, including capture and
  later audio arrival from sync. Off/Native/AssemblyAI routing and the legacy
  fallback are respected. Unknown desktop providers use local Whisper. Dirty
  buffers defer automatic queuing; completed and terminal failures are not
  silently reprocessed. Existing failures use the explicit per-note retry.
- Added local-model folder selection and Check / set up model in Voice
  transcription settings. Both embedded Whisper scripts first resolve a complete
  cached snapshot read-only and load it directly. Uncached model names retain
  first-download support; missing explicit paths produce an actionable error.
  This avoids unnecessary Hub/ref writes when existing weights have moved or
  their cache is read-only. Primary API source:
  https://github.com/SYSTRAN/faster-whisper/blob/master/faster_whisper/utils.py.
- Read-only diagnosis of the active production profile found 248 stored failures
  referring to the former `/Volumes/KINGSTON/DevStorage/huggingface` cache with
  `Permission denied`, plus unrelated malformed-audio failures. The current
  cache symlink points to `/Volumes/KINGSTON/Development/AI/huggingface`; all
  large-v3 snapshot files exist. The managed Python imports and offline model
  loading passed. Updated only the device-local production `whisper_model` to
  that verified snapshot directory, preserving all other config fields. No
  production recording bodies/statuses changed or failed backlog retried.
- Validation: all **81 GPUI functional tests passed** (36 library + 45 native),
  including silent native WAV play/pause, seek bounds, lazy loading, navigation,
  Settings/lock cleanup, absent audio and automatic routing/worker completion
  with a fake interpreter. Six synthetic model-loader checks and all **104 core
  tests passed**. Core loopback and native playback checks used sandbox
  escalation; fixtures never use maintainer notes. GPUI doc checks passed after
  restoring a missing shared-cache core artifact. Targeted formatting and diff
  checks passed. The real managed large-v3 engine transcribed a synthetic
  3.184-second macOS-generated speech file with the expected text and word
  timestamps using the new local path. The final Dev binary was built in an
  isolated cloned cache after the shared cache reused an older native build
  script. Refreshed `experiments/gpui-demo/target/bundle/Type GPUI Dev.app` from
  that binary; verified the native audio symbols and initial matching executable
  SHA-256, then refreshed the development bundle’s ad-hoc signature and verified
  it with `codesign --verify --deep --strict`. The running production app remains on its original binary.
- Included in the audio/transcription milestone commit. No publication,
  installed production app replacement or restart. UI/feel remains user review. Inline playback currently
  uses macOS AVAudioPlayer; unsupported codecs use the external-player action;
  Linux/Windows use external playback and were not runtime-tested.

### Local iOS release 0.4.5 (2026-10-06)

- At the user's request, merged mobile recording commit `433b8814` into the
  integrated main as `a8a984ad`, then committed 0.4.5 / build `2026100601` as
  `55ee28f8`. Built and exported locally with optimized native core/bindings and
  Xcode 26.6; published the OTA install site. Separate GPUI audio/Whisper work
  in the primary checkout is outside this mobile release.
- Passed 202 mobile, 10 bridge and 77 shared tests, mobile/generated bridge
  typechecks and the Swift interrupted-WAV recovery suite. Core and FFI trees
  match the previously verified integration exactly (108 core tests and FFI
  end-to-end), so those unchanged suites were not repeated.
- Distribution signature, matching app/widget versions, all three existing
  devices and disabled debugging are verified. Production page/manifest/IPA
  return HTTP 200; downloaded IPA SHA-256 matches `f3d86086eb2ea6efa2dfee6e3a8fcecc3b81bd9c0616f0528cbc7454b95ed580`.
- See `MOBILE_AD_HOC_GITHUB_ACTIONS.md` for build evidence and local artifacts.
  Physical phone installation, recording shutdown/background limits, real sync
  timing and UI feel remain for user testing; Android was not built. No CI
  build or mobile tag was started.

### Mobile and desktop sync integration (2026-10-06)

- At the user's request, committed the half-page cursor-follow adjustment and
  the desktop handoff plan as `1c36d67a`, then integrated
  `feat/desktop-sync-performance` (`6f616b83`, `f1ec5b95`) with mobile/core
  `ff6d162c` in an isolated checkout.
- Kept the desktop's reentrant canonical-root write transactions, nonblocking
  writes, revisions and active-Git tracking, preserving the mobile sync cycle,
  changed-note publication, conditional saves/recovery and media exports.
  Retained both branches' write-serialization regressions and the newer
  Ctrl D / Ctrl U cursor-follow behavior. Updated handoff status from the
  implemented desktop branch rather than retaining the original plan alone.
- `codex/gpui-release-status` has only an obsolete in-progress release journal;
  main already records the actual outcome. It is intentionally not merged.
- Integration validation passed: **108 core tests**, **82 GPUI tests**
  (36 library + 46 native), the **FFI end-to-end flow** and GPUI doctest build.
  Fixed an automatically duplicated `pub mod workspace` during integration.
  Fixtures run outside any Git checkout: nesting them below this worktree had
  incorrectly shared its enclosing Git-root lease across unrelated tests.
  Shared Cargo artifacts briefly reused the concurrent audio build script;
  rebuilding the isolated GPUI script resolved the build/doc-check failures.
  GPUI/new-core-file formatting and `git diff --check` passed. Full-core fmt
  still reports pre-existing formatting in frontmatter/tree and unrelated files;
  those baseline-only formatting changes are outside this integration.
- Cleanup requested by the user: remove 14 integrated local branch refs and
  10 remote branch refs; `entire/*` and other unmerged work remain untouched.
  Existing worktrees, including their dirty files, are kept detached. Only
  registrations for already missing temporary release worktrees are pruned.
- Remaining: phone/Android and Linux/Windows runtime verification; user UI/feel
  checks. No release or running-app restart is part of this integration.

### Desktop incoming sync, short apply transactions and background receipts (2026-10-06)

- Implemented the mandatory desktop work from
  `DESKTOP_SYNC_PERFORMANCE_HANDOFF.md` in an isolated branch. GPUI subscribes
  through a root-scoped, lifetime-managed event channel; callbacks never touch
  UI. Successful incoming HEAD changes enqueue a refresh before SSH close or
  receipts. Empty and rejected pushes do not produce refresh events. A cheap
  200 ms event drain coalesces updates; busy/locked shells retain pending work.
  Profile generations and shared root revisions reject stale background results.
  Refresh also covers the home profile while a folder workspace is active,
  retaining dirty drafts, disk baselines and navigation state.
- Removed processing queue scans from note refresh and cache invalidation from
  unrelated jobs. File-version checks preserve unchanged previews. External-file
  reconciliation walks metadata every 15 seconds; cheap host status remains at
  3 seconds. Processing scans run separately, only when the relevant settings
  view is visible, with a 10-second throttle and one task at a time.
- Server preparation asks relevant windows to flush before taking the write
  lease. Canonical-root, reentrant transactions cover note/settings/order,
  transcription/OCR and Git apply writers. UI writes use a nonblocking attempt
  and retry, retaining drafts. Git network transfer does not hold this lease.
  Kept Git `updateInstead`: ephemeral child-only hooks coordinate checkout and
  ref update inside the transaction, releasing before custom post-receive hooks
  or subsequent maintenance. Original hooks/configuration are preserved.
  Tracked edits made after pre-commit reject checkout; pull/merge/retry keeps
  both histories. Pre-commit errors are reported to the client. Git completion
  releases service coordination independently of SSH channel backpressure.
- Receipts use one coalescing worker per host lifetime, after host readiness.
  Scanning/hashing happens outside write transactions; publication revalidates
  revision, source manifest and file fingerprints, and waits for active Git
  services. Session caches avoid rereading unchanged notes/audio. Synced receipts
  alone never authorize eviction: actual local hashes, replacement detection
  and missing-file revocation remain required. Audio arriving over Iroh schedules
  maintenance too. No plaintext note-body cache was introduced.
- Validation: `cargo test -p type-core --lib --offline` passed **105 tests**;
  `cargo test -p type-gpui --offline -- --test-threads=1` passed **82 tests**
  (36 library + 46 native). Loopback tests ran with socket access. Regressions
  cover events across roots/windows, stale refresh, busy/locked/folder states,
  draft preservation, serialized/reentrant writers and receipt integrity.
  The real OpenSSH integration test uses 6,600 synthetic Markdown files, checks
  daily edits/deletion/rename/settings/order, empty push, failed preparation,
  late desktop edits and successful retry. A stalled actual receipt worker does
  not block host readiness, Git or notification; a stalled custom post-receive
  hook does not retain the root write lease. Only synthetic profiles were used.
- Mac loopback profiling on the already populated fixture: daily delta push
  **1.593 s**, empty push **0.386 s**; daily preparation **33 ms**, Git child
  **1.219 s**, guarded apply **512 ms**, channel close **0 ms**. These nested
  phase timings must not be added together. Cold receipt preparation/publication
  with 6,601 synthetic notes and one audio file took **256 ms** (6,601 body
  reads, one hash); warm preparation took **83 ms**, with **zero additional
  body/hash reads**. This is a local Mac test, not a phone/Iroh speed estimate.
  Ignored logs: `.tmp/{core-tests-final,gpui-tests-final,dev-build,ssh-benchmark,
  receipt-benchmark}.log` in this worktree.
- Native dev build passed with `gpui-kit/test-support`; private bundle is
  `.tmp/desktop-bundle/bundle/Type GPUI Dev.app`, identity
  `com.digital.type2.gpui.dev`. Existing unused-method/dependency warnings remain.
  No live-app restart, production-note access, mobile install, push or release.
  Local implementation commit: `6f616b83` —
  `perf(sync): refresh desktop on push and decouple audio maintenance`.
- Remaining: real phone/native desktop end-to-end timing and user UI checks.
  Reconciliation still enumerates/stat-checks the tree; changed-path events and
  optional desktop-to-phone Iroh revision hints are future work requiring mobile
  agreement. Linux/Windows checkout-hook runtime is unverified; the bridge uses
  Bash `/dev/tcp`. Arbitrary external editors do not participate in the Rust
  write lease; Git dirty checks, buffer baselines and fallback reconciliation
  provide protection without claiming OS-wide atomicity.
- Integration with the mobile agent: no mobile, FFI or TS files/exports changed.
  Both branches touch core writers/Git. Keep the new **reentrant**
  `application/workspace.rs` implementation, including `try_workspace_write`,
  root revision and active-Git tracking. Its `with_workspace_write` API is
  compatible with the parallel mobile work; substituting a nonreentrant lock
  would deadlock nested guarded helpers. Merge the concurrent changes explicitly
  instead of replacing shared core files wholesale.

### Sync latency investigation and Git work reduction (2026-10-05)

- Investigated the paired-phone log above using synthetic repositories only.
  Reproduced a persistent stale-index stat cache: `git_has_changes` did not
  request libgit2's `update_index`, so unchanged tracked files were re-hashed
  on every reopened status command. The regression failed on the original
  code, then passed with stat refresh enabled. Refresh updates only verified
  unchanged metadata; edits remain unstaged, and index-lock contention falls
  back to a status read without a cache write.
- Removed duplicate change scans before `commit_all_changes` in pull,
  manual checkpoint and the desktop SSH server. Staying on the current
  branch now skips full worktree checkout; branch creation at the current
  commit also avoids checkout. Real branch switches install the target tree
  before changing HEAD, preserving the correct safe-checkout baseline.
  Regression coverage includes staged/unstaged edits, deletions, same-length
  edits, unborn/detached HEAD, real switches and rejected switches with edits,
  index-lock contention and missing skip-worktree recordings.
- Reproducible synthetic benchmark:
  `cargo run -p type-core --example git_status_perf`. With 2,000 notes and
  128 MiB of legacy tracked audio, stale status scans took 473/432/432 ms;
  cache refresh took 525 ms initially, then 11/11 ms. Same-branch checkout
  took 466 ms before the shortcut, versus below 1 ms with it. These desktop
  measurements verify avoided work, not the phone's end-to-end speedup.
- Added native phase timings for status scans, local commits, branch
  preparation, merge/checkout and pull/push totals, plus desktop Git child,
  SSH channel close and receipt maintenance timings. They contain counts and
  durations rather than note content or additional credentials. Existing
  phone Sync log still reports aggregate native calls; detailed new Rust
  phase lines require native console capture.
- Validation: the first full core run passed 94 tests but six loopback tests
  were blocked by sandbox socket restrictions. Rerun with loopback enabled
  passed all 100 tests; GPUI passed all 79 tests (36 library + 43 native).
  Final core run passed all 101 tests, including additional skip-worktree
  and rejected-switch checks. Targeted Rust formatting and diff checks passed.
  Dev bundle build passed; refreshed
  `experiments/gpui-demo/target/bundle/Type GPUI Dev.app` for the next launch.
  Only synthetic test data used. Committed at the user's request as
  `fix(sync): avoid repeated Git worktree scans and checkouts`.
  No release, mobile install, or restart of the live sync app.
- Remaining: rebuild the phone's native Rust core and compare a real sync;
  the observed 9-second phone notes refresh and desktop receipt maintenance
  are separate costs, and the supplied aggregate log cannot attribute all
  remaining native pull/push time. No FFI exports or TS contracts changed.

### Live paired-phone sync observation (2026-10-05)

- At the user's request, rebuilt the current GPUI dev bundle with
  `desktop.py bundle --test-support` (passed; existing unused-method and
  dependency future-compatibility warnings). Confirmed no Type shell was
  running, then launched the dev bundle with `--dev --production` after the
  user explicitly selected the existing paired notes profile. One Type shell
  confirmed; the app remains running for the user's session.
- Timestamped stdout/stderr are captured in the ignored
  `.tmp/gpui-sync-live-2026-10-05.log`. Hosting startup took 3.740 seconds;
  the relay became reachable. The paired phone authenticated successfully.
- Three upload-pack operations exited 0 in 2.387, 0.187 and 0.336 seconds.
  Two connection timeouts/reconnections occurred. The user reported the phone
  was still syncing. Audio-transfer authorization appeared later; receive-pack
  finally exited 0 in 11.403 seconds. The last pull-to-push gap was 81.965
  seconds; first phone connection to push completion was 184.772 seconds.
  The push refresh notification followed 10.690 seconds after Git completion.
- Result: desktop pull/push succeeded, but this run was slow. These timings
  measure receipt of desktop log lines, not all phone-side phases. Phone sync
  log export subsequently confirmed final success at 19:04:19:
  `ahead=0 behind=0 dirty=false push=false`. Its automatic sync took 129.626
  seconds (84.968-second pull and 44.621-second push), preceded by an
  18.504-second status refresh. Pull included a 13.655-second status call,
  62.042-second core Git pull and 9.011-second note refresh; history calls
  took only 50–65 ms. The 184.772-second desktop observation includes earlier
  connections, rather than measuring that single phone sync workflow.
- Current code performs repeated full working-tree status scans during pull,
  commit and push; these are a likely contributor to phone-side local work,
  but the supplied log does not time fetch/commit/merge/status separately.
  Desktop receipt maintenance hashes all local recordings after each push
  before emitting its refresh notification; the observed 10.690-second gap
  also includes SSH channel close calls. These remain profiling candidates,
  not proven individual causes. UI freshness remains user verification.
  No sync code changes,
  automated real-notes tests, app restart during syncing, commit or publication.

### Half-page cursor-follow adjustment (2026-10-05)

- Per user feedback, Ctrl D / Ctrl U now move the cursor by half a viewport
  (or the explicit row count) and scroll only when it leaves the visible area.
  Removed the forced matching viewport shift that put the destination at the
  top when starting from the first row. Applies to profile notes and ordinary
  folder files; native wrapped-row movement and inclusive Visual heads remain.
- Validation: all **79 GPUI tests passed** (36 library + 43 native), including
  no scrolling for visible destinations, scrolling with the cursor visible near
  the bottom after repeated paging, Ctrl U return, wrapped Unicode Visual motion
  and counted ordinary-file paging. Formatting and diff checks passed.
- Dev bundle refreshed at `experiments/gpui-demo/target/bundle/Type GPUI Dev.app`.
  Committed at the user's request on 2026-10-06 as
  `fix(gpui): scroll half-page motions only when the cursor leaves the viewport`.
  Remaining: user UI/feel review; Linux/Windows runtime unverified.
  Running apps were not restarted.

### Native release 0.4.10 — published (2026-10-05)

- User requested a local macOS Apple Silicon build and GitHub/updater publication.
  Release checkout: `/private/tmp/type-gpui-release-0.4.10`. Includes main
  `74c8b76b` and all open-folders commits through `dcb2b29b`. Merge preserves
  current Vim undo/redo and half-page movement in both workspace editors,
  the full icon catalog and newer navigation/sidebar functionality.
- Added optional `--architecture arm64` to local packaging, arm64 DMG provenance
  and promotion support, and a signed Sparkle hardware requirement. Universal
  remains supported for existing releases/CI. Local signing/notarization,
  GitHub authentication and the existing production Sparkle key passed preflight.
- Version/lock: 0.4.10. Checks passed: 78 GPUI tests (36 library + 42 native),
  an additional folder Vim history/half-page regression, 96 core tests and
  19 release-tool/native-bridge tests. Formatting and diff checks passed.
- Source merge: `3af61e8f`; packaging argument correction/source tag commit:
  `61c78792` (`gpui-v0.4.10`). Local optimized arm64 build succeeded, then
  app notarization `a4c4a008-5f4a-41ba-bc17-6af07ab931e8` and DMG notarization
  `e739c9ee-df41-47d8-a9f6-cc2728e19eb4` were accepted. App/DMG signatures,
  staples and Gatekeeper passed. Uploaded candidate was downloaded again and
  checked for manifest hash, feed/archive signatures, unchanged feed baseline,
  bundle/version/updater configuration and exact arm64 installer executable.
  The DMG requires a local temporary mountpoint; macOS rejected one on KINGSTON.
- Signed app launch/normal quit/reopen passed with a new synthetic data root;
  synthetic Unicode note bytes survived. Existing installed apps/notes were
  untouched. Main push was explicitly approved after automatic review requested
  approval. All release-source CI jobs passed:
  https://github.com/oogxdd/type/actions/runs/37237969636.
- Local-only candidate uploaded with the candidate workflow temporarily disabled
  and restored to active. Promotion succeeded with immediate rollout (interval 0):
  https://github.com/oogxdd/type/actions/runs/37238156395. Public release:
  https://github.com/oogxdd/type/releases/tag/gpui-v0.4.10. Artifact:
  `Type-0.4.10-arm64.dmg` (SHA-256
  `044975cf418980c120d4b71c27789d3ae8012aa07d81b9fac1c000964ed9369b`).
  Live feed signature, archive signature, checksum, arm64 hardware requirement
  and immediate rollout passed post-publication inspection. Feed retains
  0.4.9/0.4.8/0.4.7; legacy Latest remains `desktop-v0.8.1`.
- Remaining: user UI/feel and installation via the existing production app;
  no production updater replacement/relaunch, real phone pairing, microphone,
  sync or Intel/Linux/Windows runtime test was performed for this release.


### Sidebar actions, phone sync hover and filter control (2026-10-05)

- The gray/green dot starts/stops phone sync directly. Server job completion
  no longer forces Settings open; jobs retain their existing flush/security
  guards and the dot is disabled during an operation. Hover shows sync state,
  with the existing phone pairing link encoded as a QR while hosting and a
  short scanning hint. Settings and hover share the QR renderer/quiet zone.
- New note and Settings use full-width text rows (Settings leaves room for
  the independent sync dot), aligned with Stream and in the same sidebar font.
  Both hover targets are 32px tall. The Settings footer remains 48px tall with
  no extra bottom padding, retaining the original text position and leaving
  8px below its hover target. Removed the separate sidebar capture icons;
  recording/handwriting commands remain in Cmd+K. Right-clicking New note
  offers “Start a voice note”; activating it only dismisses the menu.
- Stream filters use a 24px icon button with the sidebar background. All has
  no border or label; specific filters add an 11px label left of the 14px icon
  and a border at 65% normal opacity. Existing status/date options, persistence,
  defaults and the date caption are retained.
- The missing icon was an asset-registration error: Kit's default component
  bundle omits ListFilter and Mic. Startup now registers `AllAssets`. A new
  regression reproduced the missing-resource failure, then passed by loading
  and rasterizing both SVGs at 14px with nontransparent pixels.
- Validation: the initial full GPUI suite passed **65 tests** (29 library +
  36 native). The final native suite passed **37 tests**, including the SVG
  regression, actual menu actions, icon containment, restored Settings center
  position, 32px action heights and 8px bottom spacing. The final border-only
  change passed formatting, diff checks and dev bundling. Synthetic profiles
  only; no real notes, microphone or phone were used.
- Dev bundle refreshed at `experiments/gpui-demo/target/bundle/Type GPUI Dev.app`
  and reopened normally on the same `.tmp/gpui-nav-playground` for user review.
  Included at the user's request in `feat(gpui): refine sidebar controls and phone sync`.
  No push/publication, production data or installed-app replacement used.
  Remaining: user UI/feel review and live phone pairing; Linux/Windows runtime
  remains unverified.

### Immediate rename, palette entry and deletion (2026-10-05)

- Rename now remaps cached previews/editor paths, reads fresh folder metadata,
  rebuilds the tree and selects the new path synchronously. Expanded renamed
  folders/descendants stay expanded; note titles and cached editor identities
  remain intact. It works even while an older background refresh is pending;
  the revision guard rejects that stale result.
- Navigation `m` opens the same empty command palette as Cmd+K. Typing `mv`
  then Tab inserts a space and shows root destinations. Further Tab/right
  completion drills into folders; the root action no longer inserts `/`.
  Empty move queries list root folders, with nested paths reachable by drill
  or fuzzy search. Keyboard documentation reflects the revised flow.
- Permanent deletion skips confirmation only when every target is an empty
  user folder. Fresh disk inspection counts nested folders and hidden/unknown
  files; only the internal `.notes-order.json` file is ignored as metadata.
  Other targets get an OK/Cancel dialog with Cancel initially focused. Tab or
  Shift Tab switches buttons, Enter/Space activates the focused button, and Esc
  cancels. The typed `delete` requirement and input field were removed. Folder
  context menus now include permanent deletion.
- Both deletion paths immediately rebuild navigation and remove affected caches.
  Background refresh no longer creates a Stream capture while viewing Folders
  when the last note was deleted. Empty-folder groups delete together; groups
  containing content require confirmation for the whole group.
- Validation: **62 GPUI tests passed** (29 library + 33 native), including the
  concurrent Vim work and new synchronous rename assertions while refresh is
  unavailable, real `m` / `mv` / Tab root-and-child completion, immediate empty
  folder/group deletion, metadata-only empty folders, non-Markdown content,
  focused Cancel/Enter, Tab/Shift Tab, keyboard confirmation and mouse OK.
  Formatting and diff checks passed. No core API changes or real notes used.
- Included at the user’s request in `fix(gpui): update navigation immediately
  and simplify palette and deletion flows`. Concurrent Vim work is separately
  committed as `c002f0e0`. Earlier navigation/release/import work was pushed to
  `origin/main` through `83be0d32`.
  Dev bundle build passed; the test Dev instance was quit normally and relaunched
  on the same `.tmp/gpui-nav-playground` app-data directory. The production instance
  remained open. User UI/feel review and Linux/Windows runtime remain outstanding.


### Vim half-page movement and working history (2026-10-05)

- Added Ctrl D / Ctrl U in Normal and Visual modes, using half the editor's
  viewport height in rendered rows. Numeric prefixes choose a row count;
  viewport scrolling accompanies the cursor, with native wrapping/folding
  navigation and an inclusive Visual head. Insert retains native input.
- Fixed `u` / Ctrl R: Kit registers undo/redo listeners only in editable
  rendered frames, so temporarily changing the state before deferred dispatch
  did nothing in Normal mode. History replay now rebuilds those listeners,
  dispatches synchronously through the editor focus handle, and restores the
  read-only frame in the same callback. Uses the native history, including
  Unicode, atomic edits, counted steps and redo-branch invalidation. Replaying
  history returns to Normal, collapses restored selections and updates Vim head.
- Non-macOS Ctrl R in the editor now belongs to redo rather than app refresh.
  Settings → Keyboard includes paging. No core API changes.
- Regression first reproduced the broken undo on the prior code. New synthetic
  native tests cover Insert Unicode → undo/redo, deletion, counts, branching,
  save/dirty tracking, Visual undo, rejected Normal IME/paste, viewport-sized
  movement, scrolling, document edges, and soft-wrapped Unicode selection.
- Validation: full GPUI suite passed **60 tests** (29 library + 31 native),
  including all new Vim tests; the concurrently added
  `rename_updates_tree_and_previews_before_background_refresh` test failed on
  retaining `Work` in navigation. That test/navigation implementation is outside
  this Vim task and remains under concurrent development. Formatting and diff
  checks passed. Dev bundle build (`desktop.py bundle --test-support`) passed;
  output is `experiments/gpui-demo/target/bundle/Type GPUI Dev.app`.
  Committed at the user's request as
  `fix(gpui): restore Vim history and add half-page movement`.
  No publication, installed-app replacement or restart for this task.
  Remaining: user UI/feel review; Linux/Windows runtime remains unverified.

### Contextual palette and blank Folders area (2026-10-04)

User feedback follow-up to navigation organization:

- Cmd+K offers `New folder inside “current/path”…` first when the tree cursor
  is on a folder, with root creation kept separately. This uses navigation
  context, so an unrelated editor note does not supply the destination.
- Move/Rename/Trash/Delete labels identify the exact folder or whole note,
  or count folders/notes in a group. The palette and `mv` prompt describe the
  same filesystem targets that execution uses; selected text is not a move target.
  Modal open/close and requested editor focus explicitly retain the owning pane.
- Removed the added + Folder / Move / Trash action strip, selection count and
  sidebar keyboard/drop hints as requested. Keyboard and Cmd+K actions remain.
- The Folders tree uses its content height for short lists and shrinks to a
  scroll viewport for long lists. The entire remaining blank area has the root
  folder context menu and root drop behavior, with an always-accessible minimum
  24px blank area. Existing item-specific context menus keep their behavior.
- Validation: **55 GPUI tests passed** (28 library + 27 native), including actual
  Cmd+K search/Enter to create a child and move its parent, explicit folder/note
  and mixed-group target labels, unrelated editor text-selection isolation,
  empty/short-list blank-area geometry and item menus, and an 80-folder list with
  a reachable blank context target below the last rendered row. Formatting and
  diff checks passed. No core API changes; synthetic profiles only.
- Included at the user’s request in `feat(gpui): improve navigation organization
  and contextual commands`. User UI/feel review is next; Linux/Windows runtime
  remains unverified. Dev bundle build passed; only the test Dev instance was
  quit normally and relaunched with `--dev --data-dir .tmp/gpui-nav-playground`
  (absolute path supplied). New Dev process confirmed; production remained open.

### Navigation organization workflow (2026-10-04)

Audit: Shift navigation and modifier-click explicitly excluded folders from
multi-selection. Keyboard ranges only accumulated, and clicking selected notes
seeded selection from the open editor rather than the tree cursor. Root folder
creation was hidden in menus; the existing `mv` palette already supported new
destinations. The new workflow applies to both Folders and Stream.

- Shift J/K or Shift arrows selects visible rows from a stable anchor, shrinking
  when reversing. Stream calendar headers are excluded. Space toggles individual
  notes/folders; these marks survive ordinary j/k movement. Esc clears selection.
  Modifier-click now includes folders without opening/collapsing them or adding
  an unrelated editor note. Selection survives collapsed ancestors and polling.
- The initial navigation action strip was removed in the user feedback follow-up
  above; root creation and organization remain available through Cmd+K and menus.
  `m` opens `mv`; type an existing folder or a new relative path, then Enter.
  `n` creates inside the current folder in Folders, or at root in Stream;
  Shift N always creates at root. Folder creation retains marked items and cursor.
  Cmd+K, existing Trash/delete chords and context menus remain available.
- Targets are deterministic and omit descendants already carried by a selected
  folder. Move suggestions exclude selected folders and their descendants;
  backend collision/self-move guards remain authoritative. Rename rejects multiple
  independent targets. Navigation action buttons/context menus restore tree focus
  so modal confirmation operates on navigation selection, not an unrelated editor.
- Validation: **53 GPUI tests passed** (28 library + 25 native), including new
  synthetic flows for folder range contraction, modifier-click, create root folder
  without losing selection, moving three folders with bodies preserved, selecting
  a folder plus child, creating a destination via `mv`, Stream ranges and disjoint
  Space selection, moving notes and Trash. Formatting and diff checks passed.
  Dev bundle build (`desktop.py bundle --test-support`) also passed.
  No core API changes; no production notes accessed or app restarted.
- Included with the contextual palette follow-up in the user-requested commit.
  User review of UI/feel is next;
  mouse Shift-click currently toggles rows (keyboard Shift movement owns ranges).
  Linux/Windows runtime and destructive permanent-delete UI were not newly tested.


### Phone sync restoration and live diagnosis (2026-10-03)

Follow-up: the sidebar dot now follows the phone sync server's `running` status:
green while hosting, muted gray otherwise, matching Tauri. A code comment
documents that saves, recording, jobs and errors do not control its color.
Formatting, diff checks and the dev bundle build passed; the running app was
not restarted. Committed at the user's request as
`fix(gpui): show sync server state in sidebar dot`. No new tests for this color-only
change; UI/feel verification remains with the user.

GPUI omitted Tauri's `direct-sync-enabled` startup restoration and called the
explicit Stop operation on window close / Cmd+Q / app quit, clearing that
preference. It now starts hosting in the background when previously enabled,
after launch or security unlock, and uses preference-preserving shutdown on all
exit paths. Explicit Settings → Stop server still disables restoration. Startup
failure is logged and shown without forcing Settings open; startup is serialized
with other jobs and normal close/quit.

Validation: all **51 GPUI tests** passed (28 library + 23 native), including new
synthetic tests for disabled/locked restoration, unavailable-root startup errors
without network binding, and preserving the preference on Cmd+Q. Formatting,
diff checks and the dev bundle build passed. Committed at the user's request as
`fix(gpui): restore phone sync hosting across app launches`.

At the user's request, launched the existing dev bundle with `--dev --production`
after confirming no Type shell was running; stdout/stderr are captured in ignored
`.tmp/gpui-sync-debug.log`. After manual Start server, the previously paired phone
authenticated over Iroh; both upload-pack and receive-pack exited 0 and the push
notification was logged. The user confirmed eventual `0/0`, but reports slow
overall connection/pull/push. Phone Sync log export was requested to distinguish
transport, Git, note refresh and history durations; elapsed desktop phase timings
are absent from the existing bundle's logs. The refreshed dev bundle contains the
fix; the running instance was deliberately not restarted during phone testing.
No installed app replacement, mobile changes, release or publication performed.

### Native release 0.4.9 (2026-10-02, local packaging in progress)

The user requested a new release built locally. Main includes folder creation,
Cmd+K/mv improvements and daily Stream review (`4636402b`); ordinary-folder
preview remains excluded. GPUI manifest/lock version is 0.4.9 and release notes
are in `docs/releases/gpui-v0.4.9.md`. Local preflight passed: Developer ID,
notarization profile, production Sparkle key match, GitHub and both Rust targets.
Packaging will use a clean detached worktree and the existing universal build
cache; unrelated Voice Memos changes stay outside the release. No release tag or
publication exists yet; package verification precedes upload/promotion.

### Stream review and folder organization (2026-10-02)

Transferred to the primary checkout on `main` at the user’s request. The
checkout was fast-forwarded from `081cc4cb` to existing `origin/main` (`22013349`)
to bring in the already-integrated GPUI shell. Only this task’s changes were
transferred; `codex/gpui-open-folders` and its preview were not merged. The local
voice-memos script and untracked import work are preserved.

- Folder context menus create empty child folders or root folders. The root
  drop area also has a creation menu. Uses the existing core empty `move_items`
  destination behavior; no new core/Tauri/FFI endpoint or placeholder note.
  Names, protected destinations and existing-name collisions are checked.
- Cmd+K no longer enumerates/previews/titles every note to build Open commands.
  Its few Stream/Folders/Trash navigation commands remain. `mv` reads only folder
  metadata, supports fuzzy names/relative paths, Tab/right completion and
  creation of missing destinations. Completed empty folders remain selectable.
- Stream view menu and palette offer status filters plus an exact local-calendar
  day (`YYYY-MM-DD`). Both persist device-locally. Active hides archived;
  Unreviewed hides archived and reviewed. Cmd+N resets to active/all dates.
- Archive/Reviewed are existing frontmatter markers, distinct from Trash. The
  focused editor takes precedence over stale sidebar selections. Applying a
  marker or filing via `mv` opens/focuses the next visible Stream note, skipping
  date headers; at the end it falls back to the preceding visible note. A fully
  processed view clears the editor rather than creating an unexpected capture.
  Changed previews update immediately and obsolete refreshes are invalidated.
- Functional coverage includes actual Cmd+K/Tab/Enter, daily filtering, marker
  persistence, empty-list focus, root/child context menus, and preserving moved
  note bodies. Only synthetic temporary profiles are used.
- Transferred implementation: **49 GPUI tests passed** (28 library + 21
  native/binary), including Cmd+K/mv, daily review, root/child right-click menus,
  marker persistence and next-note focus. Formatting and diff checks passed.
  The count excludes the separate ordinary-folder preview tests.
  The local dev bundle was rebuilt from this primary checkout successfully.
- The transferred feature edits were removed from `gpui-open-folders`; its prior
  preview changes remain there, along with a small existing test compatibility
  repair (`Background::as_solid()`). No preview merge, production data access,
  installed app replacement, launch/restart, push or release was performed.

### Ordinary folder workspaces — preview (2026-10-02)

Implementation in `.worktrees/gpui-open-folders`, branch
`codex/gpui-open-folders`, based on `codex/gpui-release-0.4.8` (`22013349`).
Type → Open Folder opens a session-only filesystem workspace without profile,
system-folder or Git setup. Content-based UTF-8/UTF-16 text detection includes
hidden/config files; binary files show an unsupported message. Existing files
autosave, preserving encoding/BOM/CRLF and checking the disk baseline before
replacement; conflicting drafts retain their tabs. Creation/move/delete remain
outside this workspace.

Workspace tabs use the original compact row below the native titlebar: Type
followed immediately by folder tabs with rounded active backgrounds and close
buttons. Both top rows span the window without a vertical divider. Resizing
the sidebar does not move these tabs. With Type alone the tabs disappear.
Pane widths are shared across workspaces. Both editors share gutter, highlight
and modal-cursor rendering. Following the user's preview feedback, there is no status bar or Vim
mode/toggle label: folder name and unified tree/file refresh are at the top of
the sidebar, and a quiet Saved indicator occupies the editor's bottom right.
The user explicitly chose the original tab layout from their screenshot after
trying titlebar tabs and pane-aligned Dock tabs.

All 59 GPUI tests pass (35 library, 24 native), including real input/Vim/autosave,
text/encoding preservation, conflict retention, tab mouse clicks, matching
gutter geometry, unified refresh, full-height panes and stable compact tabs after
resizing/switching.
macOS dev preview only; other platforms and production/release are untested.
Leave running dev windows open for the user's inspection.

Initial feature commit: `83efd5da`. The 2026-10-03 follow-up restores the compact
tab layout from the user's screenshot and verifies both top rows cover the pane
divider. Dev build and all 59 tests pass; no production app changes or merge.
Tab-layout correction: `97c1d19a`. The folder heading is restored to the first
preview's `text_sm` / Semibold (600); the size is unchanged. This typography-only
follow-up is verified by a dev rebuild and formatting/diff checks.

### Native release 0.4.8 (2026-10-02)

The user requested a locally built GPUI release. Release branch
`codex/gpui-release-0.4.8` starts at current `origin/main` (`aa02e879`) and
includes the tested capture/navigation correction from `d4e22991` as `200e4a48`.
GPUI manifest/lock version is 0.4.8; release notes are in
`docs/releases/gpui-v0.4.8.md`. Local release-script tests passed (9 tests). This Mac has the Developer ID
identity and Sparkle key, but Apple notarization credentials/profile are absent;
the signed universal candidate will be built by the configured GitHub workflow.
All 47 GPUI tests and all CI checks passed. The CI candidate was cancelled at
six hours after DMG submission stalled; the same tag was packaged locally.
Published 0.4.8 via promotion `37019377691`; signatures, app/DMG notarization,
Gatekeeper, both binary architectures, installer contents, checksum and live
Sparkle feed/archive signatures passed. Live versions: 0.4.8/0.4.7/0.4.6;
legacy Latest remains desktop-v0.8.1. Local Apple credentials are configured in
Keychain. New preflight/profile support and bounded notarization/CI safeguards are
integrated for subsequent releases (17 release-script tests pass).
See docs/RELEASING.md for local/CI recovery and exact integration status.


### Preserve manually scrolled navigation during polling (2026-10-02)

Background refresh no longer calls `select_row` after reconciliation. That
helper reveals the selected row; polling every three seconds therefore pulled
navigation back to a distant selected folder. `rebuild_navigation` already
preserves selection without scrolling. Explicit creation, view switching and
navigation retain their reveal behavior.

A native regression creates 80 synthetic folders, selects the last one, scrolls
back to the top, and checks selection/scroll position across three refreshes.
It also verifies an explicit reveal still scrolls. Before the fix the test
reproduced a jump from 0 to -1988 pixels on the first refresh.
After the fix all 47 GPUI tests pass (28 library, 19 native); formatting and
diff checks pass. The local Dev preview is rebuilt; installed apps are unchanged.


### Cmd+N capture and stable gutter (2026-10-02)

Implemented in the `gpui-line-sync` worktree (`codex/gpui-release-0.4.7`).
Cmd+N now persists an empty Stream note immediately, selects it under expanded
Today and focuses its editor in Insert mode. Empty notes show `New note`; live
sidebar titles use up to five words from the first nonempty prose/heading line,
skipping tag-only lines. Saving keeps the same path/editor identity. Creation
and edits invalidate obsolete background snapshots; tree repaints with unchanged
selection no longer reopen a previously selected note. Untouched empty captures
remain real notes; the existing dirty-empty-on-leave cleanup remains in place.
The number gutter reserves two digits for 1–99 lines, growing at 100/1000/etc.

Validation: 46 GPUI tests pass (28 library, 18 native), including real Cmd+N from
Folders during an in-flight refresh, native text input, immediate title changes,
flush/refresh focus stability, repeated Cmd+N and digit-width boundaries.
Formatting and diff checks passed. Tests use synthetic temporary profiles.
No production app replacement, relaunch, release or publication performed.


### Current-line geometry synchronization (2026-10-01)

The user reported that Insert-mode Enter moves the caret before the current-line
fill follows. The earlier anti-flicker fallback retained old geometry; Kit only
publishes fresh cursor/range geometry during editor paint. The editor now paints
before the highlight reads geometry, within two reserved paint layers so the
later-painted highlight still appears behind text, selection and native caret.
The custom Normal/Visual cursor retains its own foreground layer. Removed the
stale-caret fallback. No editor text/layout engine is duplicated or double-painted.

The synthetic typing regression now checks exact first-frame row position in
Insert mode, real Enter insertion, Unicode, soft wrapping and enough newlines
to scroll, with line numbers both on/off. It also checks the visible native caret
stays above the highlight. Position checks fail on the previous renderer and
pass with the paint-order correction. All 43 GPUI tests pass locally; formatting
and diff checks passed. Remote CI and the corrective release are pending.
This change is committed separately from updater/release preparation, as the
user requested. No installed app or real notes were used for these tests.

### Native update channel live (2026-10-01)

- Published `gpui-v0.4.6`: https://github.com/oogxdd/type/releases/tag/gpui-v0.4.6
  Candidate run `36879405095` and promotion `36909822428` succeeded. Source is
  immutable merge `73f32c03`; PRs #12/#14 passed all CI before merging.
- Dedicated signed feed is live under `gpui-updates/appcast.xml`. Its signature,
  version, enclosure URL and bundled public key/feed URL were independently
  verified after publication. Legacy latest remains `desktop-v0.8.1`.
- Downloaded the real 45,063,112-byte DMG and verified manifest commit/SHA-256,
  Sparkle archive/feed signatures, nested codesign, app/DMG staples, Gatekeeper
  acceptance and arm64/x86_64 slices. SHA-256 is
  `6d1012ef3052f58bf7e7d5aca46fa50eede163339d893d52f6f72d61a06955c1`.
- Fixture PR #15 / run `36880471771` produced two Developer ID signed/notarized
  isolated apps. Real UI update 0.0.1 → 0.0.2 completed: replacement, relaunch,
  exact Unicode text preservation, new plist version and valid post-update
  signature/staple confirmed. Test prerelease is clearly TEST ONLY and never
  latest; production key/feed and real notes were not used by these fixtures.
- User clarified that general app testing is unnecessary; priority is being
  able to install now and receive subsequent updates. The actual candidate was
  inspected as an artifact, without opening production notes or restarting the
  user's app. Comprehensive editor/UI smoke and Intel runtime execution were
  not claimed; Intel remains a runtime verification limitation.
- First installation from GPUI Dev or legacy Tauri is manual using the 0.4.6
  DMG. Subsequent signed GPUI releases use Settings → Updates. Dev bundles
  intentionally have no updater. Current-line typing flicker was fixed before
  PR #12 merged; the installed Dev bundle contains it, but the already-running
  process needs a normal restart. Local build + manual artifact upload remains
  documented in `docs/RELEASING.md`.

### Isolated updater fixtures (2026-10-01)

PR #14 was merged as `73f32c03`; all macOS/Rust/TypeScript checks passed.
Immutable `gpui-v0.4.6` points to that commit; candidate run `36879405095` is
building. The old 0.4.5 tag has no draft or public feed change.

Added an explicitly dispatched, main-only fixture workflow. It produces two
universal signed/notarized Cocoa apps using the real production bridge with
only the bundle-identity guard changed, a disposable fixture signing key,
separate HTTPS feed and clearly labelled TEST ONLY prerelease (never latest).
The fixture saves only synthetic text under `/private/tmp`; it does not link
the core or discover production roots. This avoids relying on CLI overrides
surviving Sparkle relaunch. Fixture compilation is included in native release
tests; actual replacement/relaunch and candidate notarization remain pending.

### First-candidate packaging correction (2026-10-01)

The `gpui-v0.4.5` candidate run `36874580320` passed functional checks and
Developer ID import, then stopped before building because macOS Bash 3.2
rejects an empty argument array under `set -u`. No draft or public update was
created. CI and the documented local-build alternative now use positional
arguments, including when there is no previous feed. The tag stays immutable;
the corrected candidate is version 0.4.6. A regression executes the actual
packaging step with the system Bash for both absent and existing feeds.
All 43 GPUI tests, 94 core tests and 9 release/native tests pass locally. The
packaging regression fails on the original workflow and passes after the fix.
The installed `Type GPUI Dev.app` contains the highlight correction; the already
running process was left alone and needs a restart to load it. Original dirty
checkouts were left untouched. Signing/notarization and isolated old→new update
verification remain pending.

### Current-line typing flicker (2026-10-01)

Before merging PR #12, the user reported that Highlight current line blinks
while typing. The underlay paints before Kit publishes the new editor geometry;
appending beyond the previous line or adding a newline can make the new cursor
range unresolvable for one frame. It now retains the last laid-out caret row
until fresh range geometry is available, with the proper scroll offset and
viewport clipping. Visual selections keep their explicit inclusive Vim head.
The fill remains behind text and does not depend on the native caret blink.

A headless regression checks the first painted frame after each typed character,
including Unicode, soft wraps and newlines, with line numbers enabled/disabled.
It fails on the original renderer and passes after the fix. All 43 GPUI tests passed locally, including the regression. PR #12 was merged as `e7911fb6` after all CI checks passed.

### First native release setup (2026-10-01, in progress)

- User authorized carrying out the updater setup and release instructions.
- Created the dedicated Sparkle `type-gpui` signing key in macOS Keychain;
  uploaded `SPARKLE_PRIVATE_KEY` and `SPARKLE_PUBLIC_KEY` to `oogxdd/type`.
  The temporary private-key export was removed and no private value was logged.
- Created `gpui-release` / `gpui-production` environments, restricted to
  `gpui-v*` tags / `main` respectively. Existing Apple signing/notary secret
  names are present; the local Developer ID identity is available.
- Integration worktree `.worktrees/gpui-release` merges GPUI head `0a51b9c1`
  with current remote main `33cd8bb2`; no conflicts. Original dirty worktree
  and installed/running apps remain untouched.
- Local validation after integration: all 42 native tests, 94 core tests and
  8 release/native bridge tests passed. Core network tests used loopback access.
- Integration commit `3763ad34` is pushed as `codex/gpui-release`; PR #12
  runs CI. TypeScript checks passed; Rust/macOS jobs are still running.
- Local Apple notarization credential services are absent; release signing and
  notarization will use existing GitHub secrets. Candidate and real isolated
  update verification are pending. No app was launched/restarted and no
  production notes were accessed during this setup.

### Native updater and release pipeline (2026-10-01)

- Local milestone commit: `feat(gpui): add Sparkle updater and staged native releases`.
  No push, merge or publication.

- Added a macOS Sparkle 2.10.0 bridge with Settings → Updates (manual check and
  device-local automatic-check toggle). Debug/dev launches and unconfigured
  bundles never start it. Release bundles embed a pinned/checksummed framework,
  HTTPS feed, public key, pre-extraction archive verification and signed-feed
  verification. Automatic installation is disabled; the user confirms updates.
- The shell flushes notes before checks/relaunch and pauses relaunch for a disk
  conflict, busy job, active capture or pending recording. The native delegate
  retains the postponed install handler; checking again after resolving the
  issue resumes it. Existing GPUI quit/recovery hooks remain in effect.
- Added universal Apple Silicon/Intel packaging, inside-out Developer ID signing
  of Sparkle helpers/framework/app, mandatory accepted notarization and stapling
  of app/DMG, `/Applications` installer link, signed archives/appcast and public
  release provenance. Local packaging never publishes anything.
- New `gpui-v*` candidate workflow tests and creates a draft; separate manual
  promotion verifies the candidate/baseline and publishes the dedicated
  `gpui-updates/appcast.xml` feed with seven daily rollout groups. The clock
  starts at promotion. Withdrawal removes/re-signs only the selected feed item;
  installed versions require a higher corrective release. Legacy Tauri tags
  and latest.json stay separate; the first GPUI install is manual.
- Checks: **41 GPUI tests** (27 library + 14 binary) passed, including a new
  synthetic save/conflict/recording barrier flow. **8 release/native tests**
  passed: configuration rejection, bundle symlinks/stale-code removal,
  promotion date/history, withdrawal, candidate checksum/feed drift, committed
  version validation, notarization rejection and native postponed-handler retry.
  Debug executable build passed. Actual GPUI+Sparkle bundle passed inside-out
  ad-hoc signing and `codesign --verify --deep --strict` in an isolated output.
  Real Sparkle tools passed archive signing, embedded release notes, signed-feed
  verification, tamper rejection and promotion re-signing using a synthetic app
  and ephemeral key. Framework SHA-256 extraction check, format and diff checks
  passed. Existing unused helper/variant and upstream `block` warnings remain.
- Read only repository metadata: public `oogxdd/type` already has the Apple
  signing/notary secret names, including the certificate password. Missing:
  `SPARKLE_PRIVATE_KEY` secret and `SPARKLE_PUBLIC_KEY` variable; key creation
  and configuration steps are in `docs/RELEASING.md`. No real signing key was
  generated, secret written, remote workflow run, app launched/restarted,
  production data accessed, tag pushed or release published.
- Remaining: configure Sparkle keys/environments, run the first signed and
  notarized candidate on CI, test Intel/runtime/Gatekeeper and real old→new
  installation/relaunch with isolated profiles before promotion. Production
  signing/notarization and live updater replacement cannot be claimed from
  ad-hoc/headless checks. Linux/Windows native updater support is not implemented.

- `gpui-kit = 0.7.0` (its engine dependency is `gpui-pre = 0.3.7`: different version lines).
- Real profiles / filesystem notes / metadata / security gates through core application services, not Tauri IPC.
- Lazy editors; 400ms autosave, flush on navigation/profile switch/close; external-body conflict check preserves draft; encrypted recovery on unavoidable quit.
- Stream date/week grouping, filters, Folders and Trash, hidden system folders, tree keyboard selection and DnD with path/collision preflight.
- Native Command component with search, note opening and `mv ` folder drill / create.
- Unicode-aware modal editing, Normal/Visual readonly to prevent native paste and IME mutation; native wrapped-row motion; clipboard/history/search.
- Core workflows exposed in commands/settings: Git connect/pull/push/checkpoint/history/SSH key, phone server/QR, backup/export, Apple Notes import, handwriting, queues, security enable/unlock/lock, per-folder and app configuration.
- CPAL microphone capture to WAV because core native recorder adapter is unsupported on desktop. Actual microphone/network flows have not been exercised.
- Debug identity `com.digital.type2.gpui.dev`; `--data-dir /absolute/path` supports isolated fixtures. `--production` opts into existing Type app data.
- Latest changes (headless flows passed; visual/feel review belongs to the user): minimal sidebar/layout, explicit Ctrl+W, preserve mode across pane focus changes, line numbers, palette sections + occluding backdrop, custom cursor overlay. Added native GUI tests.

## Settings sections (2026-10-01, implemented)

- Replaced the long settings page with the pre-migration two-pane structure: section navigation on the left, the selected section on the right. Uses existing Kit/component controls; no new UI dependency.
- Sections: General, Working folders, Appearance & editor, Sync, Voice transcription, Handwriting, Import & backup, Security, Keyboard. Each has grouped cards, readable labels, current values and help text; secrets stay masked. Provider-specific fields appear only for the selected provider. Filename format and provider/routing choices use preset buttons.
- Restored profile rename with the current name prefilled, Open Trash, font size/reset controls and background auto-lock preference. Preserved existing Git, phone pairing/QR, import/export/backup and processing actions. Transcription routing displays the legacy effective fallback; unknown desktop providers display local Whisper. Automatic queue processing remains unfinished and is identified as manual in settings.
- Settings keyboard navigation: j/k or arrows select sections, Enter/l/right enters the detail pane, Ctrl W switches panes, Escape or Back to notes returns to the open note. Modals restore the correct settings pane rather than focusing the hidden editor. Vim toggles persist even without an open note.
- Added two synthetic headless UI tests covering section/focus navigation, clicked theme/font/provider controls, API-key persistence outside synced settings, profile rename/modal dismissal, invalid-provider rejection and return to the original note. `cargo test -p type-gpui --offline -- --test-threads=1` passed: **35 tests** (26 library + 9 binary, including 4 headless UI flows). `cargo fmt -p type-gpui` and `git diff --check` passed. No UI/feel review or real microphone/network test performed; the user reviews appearance.
- `python3 apps/gpui/scripts/desktop.py bundle --test-support` passed; refreshed the existing `target/bundle/Type GPUI Dev.app` in the shared cache without restarting the running app. It picks up the new settings on the next launch. Existing unused-helper and upstream `block` warnings remain.
- Included with the editor appearance work in the user-requested commit `feat(gpui): refine settings and editor appearance`. No push performed. Remaining parity: tag registry settings, profile forget/delete, automatic queue processing, and native updater/release UI. Do not expose the previous shell updater in GPUI.

## Verification / current issue

### Nested Stream calendar (2026-10-01)

- Matched the user's Tauri nested navigation mode: `This week` contains every elapsed day (including empty days); `Earlier` contains month → ISO week → day → note. Weeks crossing months belong to the month containing Thursday. Notes stay inside the left navigation pane.
- Stream section labels are muted; note rows include archived/reviewed markers. Expansion is now retained independently when switching Stream and Folders. The old simpler date grouping remains in Trash.
- Follow-up after the user tried the installed app: `Earlier` appeared empty because it was collapsed and its section-row click was disabled. The user prefers it collapsed initially. It now shows a chevron and expands on click, revealing the months; `This week` remains an always-open label. The regression test simulates a real mouse click on `Earlier` with an older synthetic note.
- `cargo test -p type-gpui --offline -- --test-threads=1` passed: 27 library + 12 binary tests, including calendar boundary/filter tests and a headless UI test for expansion across tab switches. `cargo fmt -p type-gpui` and `git diff --check` passed.
- Normal debug build and separate `Type GPUI Dev.app` bundle succeeded. Bundle identifier is `com.digital.type2.gpui.dev`; its executable hash matches the freshly built binary. The Tauri production app was untouched. Agents have not launched GPUI against or modified the user's production data.
- Installed at `/Applications/Type GPUI Dev.app`; then atomically replaced that copy with the `Earlier` fix. Its executable SHA-256 matches the latest build (`b5dad621b04986f33ec277c37da15f97f5e766f7c26eab966feb49352d36828b`); `/Applications/Type.app` remains in place. The update did not restart GPUI or access notes; any already-running GPUI process still has the previous code until relaunched.
- After the `Earlier` fix, the full GPUI suite passed 27 library + 13 binary tests (40 total). The subsequent test refinement using an actual UI click passed as a focused headless test. Normal debug bundling, formatting, and diff checks passed.
- Remaining: user review of Stream appearance/feel; real-data smoke test for opening, editing, restarting, and sync if used. Native release signing/updater remain unfinished.

### Production-data trial

After the user makes their own backup, quit Tauri before editing the same notes root in GPUI. A normal double-click on the installed dev app uses its isolated dev data. To open the existing Type app data and configured notes root instead, launch:

```sh
open -n "/Applications/Type GPUI Dev.app" --args --dev --production
```

The `--production` argument switches the app-data path to `com.digital.type2`; it does not install over Tauri or change GPUI's separate bundle identifier. This launch has not been exercised on the user's data. Verify opening, editing, quitting/relaunching and any sync workflow used before relying on it exclusively.

### Editor / window appearance (2026-10-01, implemented and launched for review)

- Implemented in the working tree: editor fills the right pane without the previous 40px side / 30px top / 24px bottom wrapper padding; the split layout spans the window height, including the top strip. Right pane has no 1800px maximum width.
- Replaced the custom drag strip with Kit TitleBar and its matching window options, including app-owned dragging and the native macOS titlebar double-click action (honors the system zoom/minimize preference).
- Added device-local Appearance & editor preferences for Line numbers, Collapse headings, and Highlight current line. Existing preference files retain their values and get enabled defaults for the new options. Folding changes update all cached editors and disabling expands folded text.
- Line numbers use smaller monospace text (72% of editor size, clamped to 10–14px), muted at 60% opacity. A shell gutter follows native editor geometry. Current-line fill is independent of number visibility.
- Fixed gutter geometry for wrapped and folded lines: Kit's IME hit-testing does not accumulate logical-line heights and hidden offsets can resolve to the next visible line. Number placement uses logical starts from the native visible-row range and deduplicates shared rendered positions; scrolling does not scan the entire document. Offscreen cursor rows do not highlight an unrelated visible line.
- Checks: `cargo test -p type-gpui --offline -- --test-threads=1` passed **38 tests** (27 library + 11 binary). New headless coverage verifies full-height pane geometry, a 3000px-wide window without the old width cap, Unicode wrapping, folding/unfolding, scroll alignment, reclaimed gutter width when numbers are disabled, and actual current-line fill with numbers hidden / highlight disabled / focus moved away. Extended settings persistence and backward-compatible defaults pass. `cargo fmt -p type-gpui` and `git diff --check` passed.
- Bundle refresh passed: `python3 apps/gpui/scripts/desktop.py bundle --test-support`. At the user's explicit launch request, the previous dev instance was quit normally, its exit confirmed, and the updated `Type GPUI Dev.app` launched with `dev --no-build --data-dir "$PWD/.tmp/gpui-playground"`. One running dev process confirmed on this isolated profile; production data was not used.
- Remaining for the user's review: UI/feel and native macOS double-click behavior (headless tests do not emulate the system zoom/minimize preference). All requested code changes, functional checks, bundling and launch are finished. Existing unused-helper / unused-variant and upstream `block` warnings remain. Included with settings in the user-requested commit `feat(gpui): refine settings and editor appearance`; no push performed.
- Follow-up: added 12px of left wrapper padding when Line numbers are disabled, per the user's request for more space before the text. Numbered layout retains its gutter width. Removed navigation's duplicate right border, which began below the 28px title strip; Kit's full-height resizable separator now owns the pane boundary. Both existing editor geometry tests passed after these changes, as did formatting and diff checks. Dev bundle refreshed and reopened normally on the same isolated playground for user review.
- Sidebar-hidden follow-up: added a 250px left inset (approximately ¾ of the default 330px sidebar). The editor's number/folding gutters move together into this inset while its right edge and height keep filling the window. Both editor geometry tests passed, including hidden-sidebar bounds; formatting and diff checks passed. Dev bundle refreshed and reopened normally on the same isolated playground for user review.

- Earlier `cargo check -p type-gpui --offline`, native build, and **26 library tests** passed.
- Latest `cargo test -p type-gpui --offline -- --test-threads=1`: **33 passed** (26 library + 7 binary, including two real headless GUI flows). Test harness macro import issue fixed. Tab interception regression exposed/fixed: Kit bindings dispatch before raw key listeners; a single window-scoped `App::intercept_keystrokes` now owns shortcuts/Vim/navigation before native actions. Backdrop click over New note closes palette without creating a note; filtered group Enter executes the correct action.
- User will verify appearance/feel. Do not automate visual review unless asked again. Add functional geometry coverage if extending cursors (soft wrap, scroll, empty lines, Visual inclusive endpoint).
- `cargo build -p type-gpui --features gpui-kit/test-support --offline` passed. `cargo fmt -p type-gpui` and `git diff --check` passed. Unused helper/variant warnings remain (removed tag toolbar / palette button); there is also an upstream `block` future-compatibility warning.
- Full core/workspace test suite and remote CI were not run for this last milestone.

## Commands

Run from this worktree. Reuse the already-built cache on the external disk:

```sh
export TMPDIR="$PWD/.tmp"
export CARGO_TARGET_DIR=/Volumes/KINGSTON/Projects/type/app/experiments/gpui-demo/target
cargo check -p type-gpui --offline
cargo test -p type-gpui --offline -- --test-threads=1
cargo build -p type-gpui --features gpui-kit/test-support --offline
"$CARGO_TARGET_DIR/debug/type-gpui" --data-dir "$PWD/.tmp/gpui-playground"
```

`test-support` on the build reuses artifacts produced by tests. Logs are ignored `.cargo-*.log` files. GUI launch may require sandbox escalation on macOS. Do not kill production Type.

Synthetic playground exists at `.tmp/gpui-playground` (five Markdown notes, own profiles/root). The updated native app was bundled and launched via:

```sh
CARGO_TARGET_DIR=/Volumes/KINGSTON/Projects/type/app/experiments/gpui-demo/target \
  python3 apps/gpui/scripts/desktop.py dev --no-build --data-dir "$PWD/.tmp/gpui-playground"
```

Current bundle: `/Volumes/KINGSTON/Projects/type/app/experiments/gpui-demo/target/bundle/Type GPUI Dev.app`; the same build is installed at `/Applications/Type GPUI Dev.app`. Both include the clickable, collapsed-by-default `Earlier` fix, but the app was not relaunched after replacement. An older GPUI process may still be open; do not restart/close it unnecessarily while the user is testing. `.tmp/Type GPUI Dev.app` is obsolete.

## Next / remaining

1. Continue functional coverage: editor-only Tab, Normal/Visual paste/IME guards, move/rename after autosave, multi-selection, profile-switch flush, close/quit conflicts. Existing tests cover Ctrl+W, nav Tab, Unicode insert/save, Visual inclusive selection and mode preservation, grouped palette confirmation, backdrop click, filesystem conflicts/collisions, date groups and pure DnD.
2. Stream/Folders expansion now survives switching views. Confirm the nested Stream presentation with the user; headless tests do not judge appearance.
3. Recording playback and automatic Desktop transcription are now implemented (2026-10-06). Remaining: retain failed capture bytes + retry (`pending_recording` is not populated on stop), automatic OCR, microphone/permission checks, legacy codec playback review and Linux/Windows inline playback. Validate filename format / OCR provider settings when revisiting these workflows.
4. Review profile rename/forget and standalone folder creation. Profile rename is now available under Settings → Working folders; profile deletion and standalone folder creation now have GPUI UI. Security panic reset clears profiles via reload, but needs a functional isolated-fixture test. Optional extension policy needs review before production use.
5. Root app/dev/build scripts target GPUI; explicit `desktop:tauri:*` aliases and `desktop:dmg:dev` retain Tauri. Local `desktop:release` emits an unsigned `.app`; `desktop:release:package` and the native candidate workflow build universal signed/notarized DMGs with Sparkle. Python >=3.12 is configured in release/CI (launcher alone needs >=3.11). Real Developer ID/notary and installer validation await the first candidate; isolated ad-hoc bundle verification passed.
6. CI adds native macOS tests/bundle; Linux Rust job excludes type-gpui so Tauri/core checks keep their existing dependencies. Remote CI and Linux/Windows runtime remain unverified.
7. Native updater, signing/notarization, universal installer and draft → promote/withdraw pipelines are implemented; see the updater milestone and `docs/RELEASING.md`. Configure Sparkle keys and complete a real signed/notarized old→new smoke test before production promotion. `desktop-v*` remains the legacy Tauri channel; GPUI uses `gpui-v*` plus its dedicated feed. No publication is authorized by implementation alone.
8. Keep this note current and commit progress in this branch. No merge, PR or release requested.

## H1/H2/H3 feasibility (investigation only)

GPUI rendering can support mixed-size text in principle, but stock Kit Editor 0.7 is a source editor with uniform font size and line height. `HighlightStyle`/text decorations expose color, weight, italic, underline, etc., not per-range font size. Proper large headings require editor layout extensions (variable row heights, wrapping, hit-testing, selection and cursor/scroll geometry), or a different document renderer. No heading-size feature implemented. Reference: https://gpui-kit.com/component/editor/ and local cached `gpui-pre-0.3.7/src/style.rs`, `gpui-component-0.7.0/src/input/editor.rs`.


## Folder-based profiles (2026-10-01)

GPUI now has one folder selection surface: Settings → Profiles. Removed the
General → Notes location card and the command that moved the active notes root.
The native picker and a typed absolute/`~/` path both register a folder in place;
new paths create that exact folder. There is no extra `notes/` nesting. Legacy
managed profiles need their `profiles/<id>/notes` child; selecting a recognizable
parent returns a hint rather than accidentally opening backups as notes.

`.type/profile.json` carries portable identity/name, while the existing
app-local registry stores registered paths and active selection. Existing Git,
settings and Markdown stay in place. Rename persists the folder name metadata;
remove forgets registration only (one entry must remain). Show in Finder reveals
the folder for manual relocation. Opening a moved folder restores its identity
and replaces the unavailable old registration. Core registry reads no longer
recreate missing registered folders, and legacy auto-discovery happens only at
bootstrap so forgotten managed profiles do not reappear on every launch.

Checks use synthetic fixtures: existing repository preservation, exact new path,
canonical-path deduplication, forget/reopen, Finder relocation, portable rename,
invalid input/legacy-parent rejection, and native modal switch with draft flush.
The production `123fresh` layout was inspected read-only; its notes root is
`/Users/digital/Library/Application Support/com.digital.type2/profiles/123fresh/notes`.
Legacy Tauri/mobile management UI and move APIs are retained during cutover.

Validation: all 94 core tests and all 42 GPUI tests passed. Core network tests
ran outside the sandbox to permit loopback sockets. Native build with
`gpui-kit/test-support` and `git diff --check` passed. Rebuilt the dev bundle and
atomically updated `/Applications/Type GPUI Dev.app` (binary hash verified);
the running app was left open. Restart it to use the new Profiles controls.

## Link clicks and previews (2026-11-03)

Cmd-click on an `http(s)` link opens the browser; the listing preview popup is a
separate hover provider. Two blockers made links below the first viewport
unreachable. The popup occludes the text under the pointer, so with it open the
links below it could not be hovered or Cmd-clicked — in the maintainer's note
the third listing link was unreachable because an earlier preview covered it.

Hover previews now sit behind `Preferences::link_previews` (default off, and
absent in older `gpui-appearance.json` files, so the popup stays off after
upgrade). Settings → Appearance → Editor has a "Link previews" toggle that
adds or removes the hover provider on every open note and folder buffer and
dismisses an open popup. Cmd-click is unaffected by the flag. Pressing Cmd also
dismisses an open popup, so a link under it stays clickable when previews are
enabled.

Cmd-click still failed for links below the first viewport. The engine's
`on_mouse_move` rejects any pointer outside `last_bounds`, and that rect is the
paint bounds shifted by the scroll offset, so after scrolling only the top
`height - scroll` strip of the editor can arm a hover definition. The preview
popup was a second, independent blocker. The app now owns Cmd-link handling:
the editor pane hit-tests links against their per-row glyph geometry (wrapped
links included), underlines the hovered link with its own decoration
collection, and opens the URI from `capture_any_mouse_down` before the engine
sees the press. The engine's definition provider stays installed as a fallback
for the unscrolled case. Hover previews still rely on the engine path, so they
only appear for links in the initial viewport; previews are off by default.

Validation: `cargo test -p type-gpui -- --test-threads=1` (66 passed), including
`cmd_click_opens_the_link_under_an_open_preview` (fails with the popup left
open), `cmd_click_opens_a_link_below_the_first_viewport` (fails with the engine
path alone), `link_previews_are_off_by_default_and_cmd_click_still_opens_links`
and `toggling_link_previews_in_settings_arms_open_editors`. UI feel is untested.

Measured bounds, upstream line references, the reproduction recipe and the
remaining preview limitation: `docs/GPUI_EDITOR_LINKS.md`.
