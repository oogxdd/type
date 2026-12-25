# Type

Local-first Markdown notes: files on disk, working folders, optional Git/phone
sync, voice transcription and handwriting OCR.

There is one Rust core and three apps on top of it: a native desktop app (Rust +
GPUI Kit), a React Native mobile app and a newer native Swift app for iOS.

## Where things are

| Path | What it is |
| --- | --- |
| `apps/gpui` | Desktop app ([features and keys](apps/gpui/README.md)) |
| `apps/mobile` | Mobile app, React Native/Expo ([guide](apps/mobile/README.md)) |
| `apps/ios` | Type and TypeCapture for iOS, native Swift ([guide](apps/ios/README.md)) |
| `apps/notes-mcp` | Server that gives AI agents a privacy-filtered view of notes ([guide](docs/AI_NOTES_MCP.md)) |
| `crates/type-core` | What the apps share: notes, sync, transcription, security |
| `crates/type-note` | The note file format, without any I/O |
| `crates/type-ffi`, `packages/mobile-core` | Bridge from the core to the mobile apps |
| `crates/type-sync-peer` | Encrypted relay for a server ([setup](docs/ENCRYPTED_SYNC_PEER.md)) |
| `packages/shared`, `packages/note-document` | TypeScript shared by mobile and the MCP: note types, tags, Markdown |
| `docs` | [Index of all documents](docs/README.md) |
| `scripts` | Repository checks and one-off data tools; each file starts with what it does |

New here? Read [the architecture overview](docs/architecture/README.md), then
the README of the app you want to change. Conventions are in
[AGENTS.md](AGENTS.md).

## Desktop

```sh
npm run desktop:app          # native macOS dev app, isolated notes
npm run desktop:build        # Rust build
npm run desktop:test         # native unit + headless functional tests
npm run desktop:bundle       # unsigned macOS .app
npm run desktop:release      # unsigned release .app; does not publish
```

Rust is pinned by `rust-toolchain.toml`. The dev launcher needs Python 3.11+.
Native desktop does not need Node dependencies; npm only provides command aliases.
Use `--data-dir /absolute/path` with `desktop:app` for a fixture. The default dev
identity is `com.digital.type2.gpui.dev`; `desktop:app:prod-data` deliberately opens
existing production data. Runtime verification currently covers macOS.

More: [build and test](docs/MAC_BUILD_AND_TEST.md) ·
[signed releases and updates](docs/RELEASING.md) ·
[current status](docs/GPUI_MIGRATION_STATUS.md)

## Mobile and TypeScript

`npm install`, then `npm run mobile:start` (mock core) or `npm run mobile:ios`
(native). `npm test` and `npm run typecheck` cover the TypeScript workspaces.
