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
