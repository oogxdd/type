# Open work

Each area keeps its own list of what is next:

- Desktop: [GPUI status](docs/GPUI_MIGRATION_STATUS.md)
- Splitting the core into small crates:
  [journal](docs/architecture/12-modular-core-journal.md)
- Swift iOS app: [journal](docs/IOS_JOURNAL.md), section «Открытые нити» (Russian)
- Performance: [ideas](docs/PERFORMANCE_IDEAS_GPUI_RN.md) (Russian)

What follows belongs to none of them.

## Lost with the old desktop app

The Tauri app was removed in December 2026. The GPUI app has no screen for:

- Assigning a tag to selected text. Type the tag syntax by hand
  ([tags in notes](docs/SELECTION_TAGS.md)).
- Editing the tag registry (`.type/tags.json`): names, colors, descriptions.

## Never confirmed as checked

Carried over from the
[July 2026 React Native list](docs/archive/REACT_NATIVE_MONOREPO_TODO.md),
which has the details:

- The macOS `codegen` job in `.github/workflows/ffi-bindings-check.yml` is still
  marked as a draft that has not run on a real runner.
- React Native app on a phone: a regenerated SSH key against a real `ssh://`
  remote, on-device transcription (`transcription_mode: "native"`), and opening
  the Sync screen from the system camera's `type2://sync` link.
