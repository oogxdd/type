# Modular core — journal

Running log for [12-modular-core.md](12-modular-core.md). Newest last.
Branch `refactor/modular-core`, worktree `.worktrees/modular-core`, based on
`c3d9a17`.

## 2026-12-04 — Step 0: ground rules

- Plan written to `12-modular-core.md` after measuring the repo at `c3d9a17`.
- `AGENTS.md`: added "Module rules".
- `scripts/check-layers.py`: reads `cargo metadata` and fails on upward
  dependencies or shells importing anything but `type-core`; unknown crates fail
  until registered.
- Decision: no `cargo public-api` yet. It needs a nightly toolchain and a
  tool install, which the maintainer has not approved. Until then the
  explicit re-export list in each `lib.rs` serves as the reviewed interface.
- Baseline at `c3d9a17`: core 128 tests, GPUI 124 (51 + 73), all green.
- Removed `apps/desktop/src-tauri` from the workspace (moved it to
  `exclude`). The lockfile drops 152 packages, and no remaining package
  changes version. CI's Rust job now runs `check-layers.py`.
- Disk note: the Mac had about 4 GB free. A separate `target/` for the
  worktree filled the disk, so builds use the shared
  `CARGO_TARGET_DIR=~/Projects/type/target`.

Commit `a352b94`.

## 2026-12-04 — Step 1: close the core root

- `adapters` is now a private module. The crate root no longer does
  `pub use adapters::*`, `pub use domain::notes::*` or re-export
  `std`/`base64`; those are `pub(crate)` for internal `crate::…` paths.
- `lib.rs` carries an explicit, grouped interface: 112 re-exports plus 5
  items defined in `lib.rs` (`AppEnv`, `app_data_dir`, `now_ms`,
  `note_parent_folder_path`, `decode_audio_base64`). It was about 590.
  Every name is used by GPUI, FFI, a core example or a core test. Return
  types of exported functions are included so that callers can name them.
- Lib-only helpers that no shell uses became `pub(crate)`:
  `RECORDING_STATUS_*`, `time_to_ms`, `decode_base64_payload`,
  `decode_image_base64`, `response_error`.
- GPUI now depends on `base64` directly instead of borrowing it through
  core. FFI imports `FilesystemTagRegistry` from the root.
- Method: the glob imports `use type_core::*` in GPUI (`backend.rs`,
  `commands.rs`, `jobs.rs`, `tests.rs`) hide what is used, so the list was
  found by scanning identifiers, then by compiler errors.
- **Found, not removed (maintainer decision):** core functions that no
  shell calls, only tests (only the Tauri shell did):
  `issue_desktop_audio_receipts`, `shutdown_iroh_sync_client`,
  `set_local_sync_push_listener`, `transcribe_audio_bytes_with_assembly`,
  `queue_recordings_for_local_transcription`,
  `retrigger_single_transcription`, `save_word_level_json`,
  `DEFAULT_WHISPER_MODEL`. Note: nothing calls `shutdown_iroh_sync_client`
  at all. Check whether iOS should.
- Tests: core 128, GPUI 124, FFI green; `check-layers` ok. FFI exports are
  unchanged, so Swift bindings need no regeneration.

Commit `1a434f8`.

## 2026-12-04 — Step 2: `type-note`

- New bottom-layer crate `crates/type-note` (layer 10, deps: serde,
  serde_json, regex; no I/O, no other Type crate). Modules, moved with
  `git mv`:
  - `notes`, `note_preview`, `tag_registry`, from `type-core/src/domain`;
  - `properties`, from `adapters/notes`;
  - `front_matter`: only `parse_note_front_matter` and
    `render_note_with_front_matter` with their tests. The writes
    (`write_note_with_front_matter`, `write_note_metadata`) stay in core's
    `adapters/notes/front_matter.rs`, which re-exports the two functions.
- `type_core::domain::{notes, note_preview, tag_registry}` remain as
  re-exports, so no shell or FFI code changed.
- Deferred to step 3: `naming`. Its id and slug functions are pure, but
  filename allocation probes the folder (`Path::exists`). The plan is to
  split it into a pure candidate generator (`type-note`) and the probing
  loop (store).
- Tests: type-note 8 + core 120 = 128 as before; GPUI 124; FFI green;
  `check-layers`: 4 crates ok.

Commit `78b7d32`.

## 2026-12-04 — Step 3: analysis, paused for an interface decision

Moving `security.rs` wholesale into `type-crypto` is not possible. It forms
a cycle with the store:

- store → crypto: every note write and read calls
  `encrypt_note_body_for_write` / `decrypt_note_body_for_read`, which read a
  process-global runtime key (`SECURITY_RUNTIME`);
- crypto → store: `enable_security_impl` re-encrypts every note
  (`collect_markdown_note_files`, front matter), and the panic path of
  `unlock_security_impl` wipes profiles and notes (`ensure_profiles_state`,
  `write_profiles_state`, `ensure_system_folders`, …).

Proposed cut (needs maintainer approval, because this is a security
interface):

- `type-crypto` (low): `SecurityConfigFile` read/write in app data,
  password hashing, key derivation, `encrypt/decrypt_note_body_*`,
  `is_encrypted_note_body`, the runtime key with `lock`,
  `try_unlock(password) -> Unlocked | Panic | Wrong`, `set_preferences`,
  `state`, `ensure_unlocked`, and `begin_enable(passwords) -> key`,
  `commit_enable`. Nothing here knows about notes or profiles.
- The security service (above the store, in core): enable = `begin_enable`
  → re-encrypt notes through the store → `commit_enable`; unlock = on
  `Panic`, run the panic reset through the store and profiles.
- `AppEnv` and `app_data_dir` move to a tiny `type-env` crate below both.

Also noticed: `ports/security.rs` defines two traits for the same thing.
`SecurityService` with its own `SecurityState`/`UnlockResult` looks unused
next to `SecurityGateway`. To verify and remove in this step.

## 2026-12-25 — Clean-up resumed, then scoped down

Branch `refactor/clean-core`, worktree `.worktrees/clean-core`, based on
`feat/ios-ai-call` at `976f7fe`. `refactor/modular-core` is merged into it, so
continue here and not on the old branch.

**Maintainer decisions**

- Clean up the Rust core, the GPUI app and the Swift app. The Tauri app is no
  longer supported. React Native keeps working but is not refactored.
- All steps of the plan are approved, including the store/crypto cut
  proposed in step 3 above.
- Leave comments that help a human find their way in the code.
- Later the same day: finish what is already running (Tauri removal, Swift),
  then pause. The Rust core and GPUI wait for a later session.

**Merge**

- Conflicts were small: `Cargo.lock`, core's `Cargo.toml`, `domain/mod.rs`.
- The relay work had landed since. `type-sync-peer` is registered in
  `check-layers.py` as a low layer (20). The core root now also exports
  `MailboxAdapter`, `mailbox_configured` and `mailbox_enabled`, because GPUI
  and FFI used them through the now private `adapters` module.
- `scripts/test-rust.sh` runs all Rust test binaries at the same time.
- Tests after the merge, all green: core 127, note 8, sync-peer 4 + 1, FFI 1,
  GPUI 51 + 73.

**Tauri app removed**

- Deleted `apps/desktop` with its npm aliases, Linux build packages and
  `release.yml` (the `desktop-v*` release workflow). The Mac icon now lives in
  `apps/gpui/assets`. History is in git before `7961d2f`.
- Also deleted: `experiments/gpui-demo` (the prototype GPUI grew out of),
  `output/architecture` (a generated audit of the Tauri app),
  `sweep.timestamp`, the unused root `tsconfig.json`.
- `packages/shared` and `packages/note-document` keep only what the mobile app
  and the notes MCP use.
- `docs/README.md` indexes every document by topic; finished ones moved to
  `docs/archive`.
- Checked: typecheck, 348 npm tests, 19 release-script tests, workflows parse.
  Not run: CI itself on GitHub.

**Swift: TypeApp and TypeDomain**

- `Sources/TypeApp` is grouped by feature: Account, App, Avatar, Library,
  Recording, Settings, Sync, Transcription. Mixed files were split
  (`LibrarySync`, `LibraryHome`, `ChatGPTAccount`, `BackgroundSync`).
- `AICall*.swift` stay at the top and were not touched: `feat/ai-call-voices`
  is rewriting them. That branch merges with this one without conflicts
  (checked at `b2aa3ca`). Group them into a folder after it lands.

**Found, not fixed**

- `LibrarySync.load()` never sets `relayStatusKnown = true`; only switching
  between P2P and relay does. Until then, `discardLocalRecordingDeliveries()`
  returns early in P2P mode, so filed quick recordings stay in the outbox.
  Probably a one-line fix; it needs a check on a device.
- GPUI has no screen to tag selected text or to edit `.type/tags.json`; only
  the Tauri app had them. `tag_menu` and `tag_selection` in
  `apps/gpui/src/main.rs` are the unused start of one. Listed in `TODO.md`.
- `scripts/generate-brand-assets.mjs` draws a different iOS icon from the
  committed one. Do not run it before a release without looking.
- Keep GitHub's Latest release at `desktop-v0.8.1`: installed Tauri copies
  read their update feed from it.

**`NotesModel` for step 5 (`type-session`)**

The rules core must reproduce are documented at the top of
`apps/ios/Sources/TypeDomain/NotesModel.swift`; its tests are the contract.
In short: save 400 ms after the last keystroke, recovery file at most every
300 ms, one flush at a time that loops until clean, no writes while a sync
holds the note, and a changed file on disk becomes `incoming`, never lost.

**Swift: MobileWorkspace and TypeCapture**

- `PaperWorkspace.swift` (1436 lines) is now 374: the app's inputs, which
  panel is open and the swipe between panels. The rest is in `Page`, `Menu`,
  `Panels`, `Sync`, `Recording` and `Settings`. The folder map is in
  `apps/ios/README.md`.
- Fixed `b62d33e`: after swiping back from a folder page, the menu ignored
  taps until the next sideways swipe. The bug is older than the split; a UI
  test reproduced it on the original code and passes after the fix.
- Checked on the merged branch: Type and TypeCapture build for the simulator,
  61 Swift tests and all Rust tests pass. TypeCapture was driven by a
  throwaway UI test. Not checked: Type itself was never launched; recording,
  pairing, widgets, VoiceOver, iPad and animation feel need a real device.

## 2026-12-25 — Paused here

Continue on `refactor/clean-core`. Nothing is pushed or merged elsewhere. How to
start, where to cut each large file and what to watch for:
[hand-over](12-modular-core-handoff.md).

**Open branches.** `feat/ai-call-voices` merges cleanly. `feat/gpui-chat`
conflicts only in `docs/GPUI_MIGRATION_STATUS.md`, but it had uncommitted
work. `feat/relay-trusted-transcription` conflicts in about 30 files, most of
them already before the clean-up: merge it before touching sync or recordings.

**Next, in this order**

1. Step 3: `type-env`, `type-crypto`, `type-store` (the cut above is approved).
2. Files over 1000 lines. Core: `git/mod.rs`, `iroh_sync.rs`,
   `recordings/mod.rs`, `ssh_server.rs`. GPUI: `tests.rs`, `commands.rs`,
   `settings.rs`, `workspace.rs`, `folder_workspace.rs`, `convert.rs`, `ui.rs`.
3. Dead core code the compiler now reports (the list in step 1 above), then
   the comments that still mention Tauri in `type-core`, `type-ffi` and
   `packages/mobile-core`.
4. Steps 4-8. For step 7, compare the Rust privacy filter with the TypeScript
   one on many inputs before switching: it must never reveal more.

**Rules for the agents doing it**

- One worktree and one build directory each, with files split between them so
  that no two agents edit the same one. At most three or four Rust agents on
  this Mac; a first build takes about 15 minutes, so copy a finished build
  directory with `cp -Rc`.
- Behaviour stays the same; delete only with proof that nothing calls it.
- Each file starts with 2-6 plain lines: what it does and why it exists.
  Comments explain why, never repeat the code. About 200-500 lines per file.
- Commit after every step that compiles.
