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
