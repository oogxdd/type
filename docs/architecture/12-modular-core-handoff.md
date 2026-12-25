# Clean-up: hand-over

Written 2026-12-25 for whoever continues. The plan is in
[12-modular-core.md](12-modular-core.md), what was done and decided is in
[the journal](12-modular-core-journal.md). This page says how to start, how to
cut each large file, and what can go wrong. Line numbers are for `5af30a5`.

## Where things stand

| Part | State |
|---|---|
| Tauri app | Removed |
| Swift app | Split and grouped by feature; `AICall*.swift` left alone |
| Core, steps 0-2 | Done: explicit interface in `type-core/src/lib.rs`, `type-note`, `scripts/check-layers.py` |
| Core, steps 3-8 | Not started |
| Large files in core and GPUI | Not started |
| React Native | Out of scope; must keep working through `type-ffi` |

Work happens on `refactor/clean-core` in `.worktrees/clean-core`. Not pushed,
not merged anywhere. The old `refactor/modular-core` is fully contained in it.

The maintainer has approved every step of the plan, the store/crypto cut
included, and asked for: behaviour unchanged, files a human can navigate,
comments that help a newcomer, a journal, and documentation kept in step.

## Start here

1. Look at what landed since: `git log --oneline refactor/clean-core..feat/ios-ai-call`
   and the open branches below. Merge finished ones first.
2. `scripts/test-rust.sh` must be green before any change. The first build takes
   about 15 minutes on this Mac (the build directory was deleted to free disk).
   Expected: core 127, note 8, sync-peer 4 + 1, FFI 1, GPUI 51 + 73.
3. `python3 scripts/check-layers.py` must pass; register each new crate there.
4. For Swift, `apps/ios/README.md` explains the setup. `Frameworks/` and
   `Generated/` are not in git: run `scripts/prepare.sh` or copy them from the
   main checkout. Expected: `swift test` 61, schemes `Type` and `TypeCapture` build.

### Before merging into `feat/ios-ai-call`

The main checkout holds an untracked, older copy of
`docs/architecture/12-modular-core.md`. Git refuses the merge while it is
there. The branch has the newer version, so that copy can go; ask first.

## Open branches

| Branch | Merging it here | Note |
|---|---|---|
| `feat/ai-call-voices` | clean at `b2aa3ca` | Active. After it lands, move `AICall*.swift` and the provider files into a folder. |
| `feat/gpui-chat` | only `GPUI_MIGRATION_STATUS.md` | Had uncommitted work in `commands.rs` and `tests.rs`. Land it before splitting those. |
| `feat/relay-trusted-transcription` | about 30 files | 26 conflicts predate the clean-up: it and `feat/ios-ai-call` each added the relay separately. Land it before touching `mailbox_sync`, `recordings` or `type-sync-peer`. |
| `feat/gpui-ai-suggestions`, `feat/ios-15`, `proto/avatar-*` | not checked | Ask whether they are still wanted. |

## Step 3: storage and encryption

The cut and the reason for it are in the journal, "Step 3: analysis". Order that
keeps every commit compiling:

1. `type-env`: `AppEnv`, `app_data_dir`, `now_ms`, `time_to_ms`.
2. `type-crypto`: from `adapters/security.rs`, everything that knows nothing
   about notes or profiles.
3. `type-store`: `adapters/notes/`, `note_attachments`, `tag_registry`,
   `profiles/`, and the pure half of `notes/naming.rs` to `type-note`.
4. What remains of `security.rs` is the service above both: enabling encryption
   (re-encrypts every note) and the panic reset (wipes profiles and notes).

In core, `pub(crate) use type_store::*` keeps the existing `crate::...` paths
working, so other modules need no edits in the same commit.

Watch for: the encryption key is one process-wide value (`SECURITY_RUNTIME`);
it must stay in exactly one crate. Enabling encryption has to stay "encrypt all
notes, then commit the config": the other order can lose data. Add tests for
unlock, wrong password, panic and an interrupted enable before moving code.

`ports/security.rs` also declares a `SecurityService` trait. Nothing implements
or calls it; `SecurityGateway` is the real one. Its long closing comment
describes behaviour worth keeping: move that to `type-crypto`, delete the trait.

## Large files in core

Split inside `type-core` first, move to worker crates (step 4) second. Doing
both at once makes the diff unreadable.

**`adapters/git/mod.rs` (2951)** already has section banners:

| New file | What it holds | Lines now |
|---|---|---|
| `git/types.rs` | arguments, status, history DTOs | 28-165 |
| `git/adapter.rs` | `GitSyncAdapter`, the sync cycle and gateway | 165-720 |
| `git/push.rs` | push and changed-path helpers | 720-860 |
| `git/bootstrap.rs` | first-sync detection and clean-up | 975-1064 |
| `git/status.rs` | ahead/behind, status, history | 1064-1220 |
| `git/repo.rs` | set-up, exclusions, branches, commits | 1220-1613 |
| `git/remote_probe.rs` | host keys, URL parsing, network probe | 1613-1852 |
| `git/progress.rs` | transfer progress for the UI | 1852-1899 |
| `git/merge.rs` | fetch, fast-forward, conflict copies | 1899-2204 |
| `git/tests.rs` | tests | 2204- |

**`adapters/iroh_sync.rs` (2389)**: `server.rs` (desktop side, 155-686),
`client.rs` (dialer, proxy, client handle, 686-1317), `audio_archive.rs`
(phone uploads, 1317-1486 and 1571-1656), `keys.rs` (secrets and allowed
endpoints, 1695-1768), `tests.rs` (1799-). `capture.rs` and `diagnostics.rs`
exist already.

**`adapters/recordings/mod.rs` (2313)**: `types.rs` (51-230), `adapter.rs`
(233-650), `queue.rs` (state, worker, cloud jobs, queueing: 673-737 and
1000-1477), `audio.rs` (formats and allowed paths, 737-876), `notes.rs`
(scanning and status, 876-1000, and allocation, 2029-2149), `import.rs`
(2149-), `tests.rs` (1477-2029, which sit in the middle of the file today).

**`local_sync/ssh_server.rs` (1277)**: pairing tokens (130-210), the SSH handler
(210-496), Git process piping and command parsing (496-677), tests (677-).

**The sync cycle.** `iroh_sync` calls `request_local_sync_audio_maintenance` in
two places (lines 628 and 682), while `local_sync` starts the iroh server. Pass
that call into `start_iroh_sync_server` as a closure and the cycle is gone.

## Large files in GPUI

All of these are `impl TypeApp` blocks, so methods move to new files without
changing. `src/commands/`, `src/settings/` and so on as folders.

| File | Cut into |
|---|---|
| `commands.rs` (1993) | modal state and showing/closing (169-281); palette entries (281-688); key handling (688-1116); settings and modal submit (1116-1373); profiles and lock (1373-1470); `execute` (1470-1849); deletion and review (1849-) |
| `settings.rs` (1724) | recordings list (9-417); navigation and cards (417-704); transcription page (704-904); the 800-line `render_settings`, one function per section |
| `ui.rs` (1034) | modal rendering (92-384); sidebar (424-733); window layout (733-) |
| `main.rs` (973) | keep `main`, `TypeApp` and module list; move Vim keys and history (159-401), tags (401-508), and the drag-and-drop tree (508-870, 891-908) |
| `workspace.rs` (1384) | start-up and `new` (4-283); sync events and processing (283-403); refresh and tree building (440-697); open, save, flush (704-930); create, move, remap (930-1285); pins and day shift (1292-) |
| `folder_workspace.rs` (1207) | open/save/recover; keys and Vim (572-922); rendering (922-) |
| `convert.rs` (1036) | CSV (9-204), JSON (204-373), DOCX (373-901): three unrelated parsers |
| `tests.rs` (4584) | shared fixture (120-216) in `tests/support.rs`, then one file per area: vim, editor, palette, settings, navigation, folders, sync, preview, links, search |

`main.rs::vim_key`/`replay_vim_history` and the same functions in
`folder_workspace.rs` are near-copies: `vim_key` is about 150 lines and a diff
shows 15. Check whether those differences are intentional before sharing code.

`tag_selection` and `tag_menu` in `main.rs` have no caller, but they are the only
start of tagging in GPUI (see `TODO.md`). Ask before deleting them.

## Dead code to confirm

The compiler reports these unused in core now that its interface is closed:
`issue_desktop_audio_receipts`, `queue_recordings_for_local_transcription`,
`retrigger_single_transcription`, `transcribe_audio_bytes_with_assembly`,
`save_word_level_json`, `DEFAULT_WHISPER_MODEL`, `set_local_sync_push_listener`,
`shutdown_iroh_sync_client`. Some have tests that must go or move with them.

Check `shutdown_iroh_sync_client` first: perhaps iOS should be calling it.

## Steps 5-8: what to be careful about

- **5, `type-session`.** Two implementations exist: Swift `NotesModel.swift`
  (documented at its top, covered by tests) and GPUI `workspace.rs`
  (`schedule_save`, `flush`, `try_flush`, `recover_drafts`). List the differences
  before writing one. Save delay 400 ms in both; conflicts keep the draft; an
  emptied note is deleted only on leaving. Switch GPUI first, Swift second.
- **6, search and commands.** `apps/gpui/src/search.rs` reads files itself, skips
  `_system` except Stream, never follows symlinks, and holds at most 100 hits.
  Keep all of that when it moves to core.
- **7, privacy filter.** `apps/notes-mcp/src/projection.ts` parses Markdown through
  the editor's own schema (jsdom and ProseMirror), so a Rust version will differ
  in odd cases. Run both on the existing tests and on many random documents.
  Rule: Rust may hide more than TypeScript, never less, and must refuse a
  malformed note. Until that holds, keep the TypeScript one.
- **8, facade.** FFI exports used by React Native cannot change without
  `packages/mobile-core/src/raw-core.ts` and new bindings, built on a Mac.

Eight GPUI files use `std::fs` directly: `preferences`, `backend`,
`folder_workspace`, `search`, `workspace`, `attachments`, `jobs`, `tests`.
`folder_workspace` edits ordinary folders outside a profile, so it may keep it.

## Open findings

Listed with details in the journal, none fixed: the iOS recording outbox in
desktop sync mode (`relayStatusKnown`), tagging missing from GPUI, the brand
asset script, and comments that still mention Tauri.

Never tried after the split: launching Type for iOS, recording, pairing,
widgets, VoiceOver, iPad, `apps/ios/scripts/prepare.sh` from scratch, a GPUI
`.app` bundle with the moved icon (`npm run desktop:bundle`), and CI on GitHub.

## Working with several agents

- Give each its own worktree, branch and list of files. Good first split:
  storage and encryption; sync (`git`, `iroh_sync`, `local_sync`); recordings
  and imports; GPUI. GPUI's `tests.rs` belongs to one agent only.
- This Mac has 8 cores, 16 GB and little free disk. Three or four Rust agents at
  most, `CARGO_BUILD_JOBS=2` or `3`. Build once, then give each agent a copy of
  the build directory with `cp -Rcp`: on APFS it takes almost no space.
- Ask agents to commit after each step that compiles, so a usage limit loses
  nothing, and to report what they did not test.
- Check a split by comparing code lines before and after without regard to
  file: moved lines cancel out and only real changes remain to review.
