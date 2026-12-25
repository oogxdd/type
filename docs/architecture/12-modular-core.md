# 12. Modular core (after Wirth)

Status, 2026-12-25: approved by the maintainer. Steps 0-2 are done on
`refactor/clean-core`; steps 3-8 are paused. Progress and decisions are in
[12-modular-core-journal.md](12-modular-core-journal.md).

## Why

Type is almost entirely agent-written and the maintainer has not reviewed
the code. Wirth built Modula-2 and Oberon so that one person could hold a
whole system in their head. Modules with small, compiler-checked interfaces
achieve that. Applied here, the split is:

- **The maintainer reads and owns interfaces**: each crate's public API,
  which stays small.
- **Agents own implementations**: behind the interface, a bad
  implementation stays local and can be rewritten without touching callers.

## Wirth, in brief

| Idea | Source | Rust equivalent |
|---|---|---|
| Interface separate from implementation | Modula-2 `DEFINITION`/`IMPLEMENTATION MODULE` (1978) | crate `lib.rs` = declarations and re-exports only |
| Hidden by default, explicit export | Oberon export mark `*` (1987) | `pub` only at the crate root, `pub(crate)` inside |
| Explicit, acyclic imports | `IMPORT` list; cycles forbidden | Cargo dependencies (crate cycles are impossible) |
| Interface checked across separate compilation | symbol files and fingerprints | `cargo public-api` snapshot committed and diffed in CI |
| Lower modules never import higher ones; they call up through installed procedures | Oberon handlers and upcalls (Project Oberon) | trait objects or closures passed in from above, or event channels |
| Commands = exported procedures, invocable from any text | Oberon `M.P` commands | one command registry used by palette, keys, Vim, MCP and agents |
| Smallness as a goal | "A Plea for Lean Software" (IEEE Computer, 1995) | line budgets per crate and file; experimental features in their own crates |
| Information hiding as the criterion for splitting | Parnas, CACM 1972 | split by "what decision does this hide", not by layer name |

## Current state (measured 2026-12-04, `c3d9a17`)

Sizes: `type-core` is about 22.8k lines, `apps/gpui` about 20.3k (4.6k of
it in `tests.rs`), `apps/ios` about 12.5k (2.3k of it generated),
`type-ffi` 1.4k, TS `packages` 7.8k, and `notes-mcp` (Node) 1.8k.

Findings, worst first:

1. **`type-core` has no interface.** `lib.rs` does `pub use adapters::*`,
   which brings roughly 590 `pub` items to the crate root, and also
   re-exports `std::fs`, `HashMap` and `base64`. The ports/adapters
   diagram in `README.md` is not enforced. GPUI calls adapter functions
   directly (`load_pinned_folders`, `local_sync_server_status`,
   `encrypt_note_body_for_write`, …) and bypasses `application`.
2. **One crate holds everything.** Its dependencies include git2+OpenSSL,
   iroh+iroh-blobs, russh, mdns, reqwest, argon2/chacha20, zip and tokio.
   Every change recompiles all of it, and any part can call any other.
3. **Cycles between modules.** `local_sync → iroh_sync`
   (`start_iroh_sync_server`), while `iroh_sync → local_sync`
   (`request_local_sync_audio_maintenance`). `recordings` reaches into
   notes, security, profiles, whisper_env and config.
4. **Logic is duplicated across shells.** Draft, autosave debounce, flush,
   conflict and "incoming" handling exist in both GPUI (`workspace.rs`) and
   Swift (`NotesModel.swift`, 485 lines). Search lives in GPUI
   (`search.rs`, which reads files itself) and is not in core. Nine GPUI
   files touch `std::fs` directly.
5. **Format rules exist three times.** Tags, `skip-ai` and Markdown schema
   rules are implemented in Rust core, in `packages/shared` and
   `packages/note-document`, and in `notes-mcp/projection.ts` (privacy).
   The privacy rule is the one that must never drift.
6. **Oversized modules**: `git/mod.rs` 2951, `iroh_sync.rs` 2389,
   `recordings/mod.rs` 2185, `commands.rs` 1978, `settings.rs` 1655,
   `ssh_server.rs` 1277.
7. **Dead shell.** `apps/desktop/src-tauri` is still a workspace member.

## Target

```text
 shells   apps/gpui         apps/ios (Swift)      [apps/mobile RN, later]
            │                    │ UniFFI               │ uniffi-bindgen-react-native
            └──────────┬─────────┴──────────────────────┘
 facade            type-core   ← the only crate shells may import
            ┌──────────┼───────────────────────────────┐
 services   type-commands  type-session  type-index  type-projection
            │          │          │           │
 workers    type-sync-git  type-sync-iroh  type-sync-lan  type-transcribe  type-ocr  type-import
            │          │
 storage    type-store (files, tree, order, attachments, profiles, settings)
            │          type-crypto
 base       type-note (frontmatter, naming, properties, tags, preview; no I/O)
```

Rules:

- **Imports point downward only.** A lower crate reaches a higher one only
  through a trait or closure it is given (the Oberon handler pattern). This
  is how the `local_sync ↔ iroh_sync` cycle gets broken.
- **Shells import `type-core` only.** It exposes a small facade:
  `Library` (open profile, tree, read and write), `Session` (draft,
  autosave, conflicts), `Commands`, `Search` and an event stream. All
  values are plain data, FFI-friendly by construction. React Native later
  needs only a new binding, with no core changes.
- **`type-session` owns editing state**: debounce, flush points, conflict
  and incoming handling. GPUI and Swift render it and do not reimplement it.
- **`type-commands`**: `{ id, title, args, run }`. The palette, keyboard,
  Vim ex-commands and MCP tools are views of this one registry.
- **`type-projection`** is the single privacy filter (`skip-ai`, tags,
  containers). MCP moves to Rust on top of it, or calls it through a small
  CLI, and the TS copy is deleted.
- **Interface budget**: each crate's `lib.rs` contains only re-exports and
  doc comments, and its public API snapshot fits on a screen or two.
  Budgets are about 3k lines per crate and about 600 per file; past that,
  split.
- **Agents do not change a committed `public-api.txt`** without the
  maintainer's approval. Implementation changes are free.

## Plan

Each step is a behavior-preserving, mergeable PR with the existing tests
green (`cargo test -p type-core --lib`, `cargo test -p type-gpui --
--test-threads=1`, Swift tests).

0. **Ground rules (½ day).** Remove `apps/desktop/src-tauri` from the
   workspace. Add this doc's rules to `AGENTS.md`. Add a
   `scripts/check-layers` that fails on forbidden crate dependencies, and
   commit `cargo public-api` snapshots that CI diffs.
1. **Close the root (1–2 days).** Replace `pub use adapters::*` and the
   `std`/`base64` re-exports with an explicit list of what GPUI and FFI
   actually use (roughly 60–100 names today). Everything else becomes
   `pub(crate)`. This is the first readable "definition module".
2. **Extract `type-note` (1–2 days).** Move domain, frontmatter, naming,
   properties, tag registry and preview, all pure with no I/O. Most of the
   existing tests move with it.
3. **Extract `type-store` and `type-crypto` (2–3 days).** Notes FS, tree,
   order, attachments, profiles, settings; security and encryption. Remove
   `std::fs` from GPUI by routing it through the store.
4. **Split the workers (about 1 week).** `type-sync-git`, `type-sync-iroh`,
   `type-sync-lan` (ssh server, mdns, devices), `type-transcribe` (whisper,
   AssemblyAI), `type-ocr`, `type-import`. Break the sync cycle with a
   `SyncHooks` trait passed down. Split the 2–3k-line files on the way.
5. **`type-session` (about 1 week, the biggest payoff).** Move autosave,
   flush and conflict logic out of GPUI `workspace.rs` and Swift
   `NotesModel.swift` into core. Both shells become renderers of `Session`
   state.
6. **`type-index` and `type-commands` (about 1 week).** Move search from
   GPUI into core, which gives Swift search too. Introduce the command
   registry and point the GPUI palette and `keyboard.rs` at it.
7. **`type-projection` and Rust MCP (3–5 days).** One privacy filter.
   Delete `notes-mcp/projection.ts` and the duplicated TS tag rules.
8. **Facade freeze.** Shrink `type-ffi` to wrapping the `type-core`
   facade. RN returns later through the same facade.

Steps 1–4 are mechanical and suit agents well. Steps 5–7 change behavior
boundaries; for those, the maintainer reviews the interfaces before
implementation starts.

## Open questions

- GPUI `tests.rs` (4.6k lines) mixes UI and logic tests. As logic moves
  into crates, should those tests move with it or stay as end-to-end tests?
- MCP: should it be a Rust stdio binary, or a Node wrapper over the
  `type-core` CLI?
- Should encryption live in `type-store` (transparent) or stay a separate
  layer that the session calls explicitly?
