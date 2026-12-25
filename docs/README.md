# Documents

Start with [the architecture overview](architecture/README.md) and
[build and test](MAC_BUILD_AND_TEST.md). «RU» marks documents in Russian.
Research and plans describe what was considered, not what the code does.

## Desktop (GPUI)

- [Features and keys](../apps/gpui/README.md)
- [Current status and work log](GPUI_MIGRATION_STATUS.md)
- [Releasing](RELEASING.md): signing, notarization, updates; what each version
  changed is in [releases/](releases/)
- [Vim keys](VIM_MODE.md) and [the idea behind keyboard navigation](KEYBOARD_NAVIGATION_EXPERIENCE.md)
- [Links in the editor](GPUI_EDITOR_LINKS.md)
- [Stream day cutoffs](STREAM_DAY_CUTOFFS.md): notes written after midnight
- [Search](SEARCH.md) (RU)
- [Transcription screen: what to revisit](GPUI_TRANSCRIPTION_HANDOFF.md) (RU)

## Swift app for iOS

- [App guide](../apps/ios/README.md) and [session journal](IOS_JOURNAL.md) (RU)
- [Transcription](IOS_TRANSCRIPTION.md)
- [Recording from a locked phone](IOS_LOCK_SCREEN_RECORDING.md); not built:
  [a control that turns into Stop](IOS_LOCK_SCREEN_CONTROL_STATE.md)
- [Research: sync](IOS_SYNC_RESEARCH.md)
- [Research and result: sending audio in the background](IOS_RELAY_BACKGROUND_RESEARCH.md) (RU)

AI voice call:

- [How it works](IOS_AI_CALL.md) and [the talking face](IOS_AI_CALL_AVATAR.md)
- Research on voice: [speech-to-text → model → speech](IOS_AI_CALL_CASCADE.md) (RU),
  [ElevenLabs](IOS_AI_CALL_ELEVENLABS.md) (RU),
  [open models](IOS_AI_CALL_OPEN_MODELS.md) (RU)
- Research on the face: [2D](IOS_AI_CALL_AVATAR_2D.md),
  [3D scene](IOS_AI_CALL_AVATAR_SCENE.md),
  [expression](IOS_AI_CALL_AVATAR_EXPRESSION.md)

## React Native app

- [App guide](../apps/mobile/README.md)
- [Drafts, saving and responsiveness](MOBILE_RUNTIME.md)
- [Ad-hoc iOS builds in GitHub Actions](MOBILE_AD_HOC_GITHUB_ACTIONS.md)
- [Performance ideas, desktop and mobile](PERFORMANCE_IDEAS_GPUI_RN.md) (RU)
- Not built: [using a folder outside the app](MOBILE_EXTERNAL_WORKING_FOLDERS.md)

## Sync

- [Phone and computer on one network](LOCAL_SYNC.md)
- [How Iroh, SSH and Git fit together](IROH_SYNC_MENTAL_MODEL.md), then
  [the Iroh transport in detail](IROH_SYNC_EXPERIMENT.md)
- [Encrypted relay on a server](ENCRYPTED_SYNC_PEER.md); not built:
  [deleting old data from it](ENCRYPTED_SYNC_PEER_RETENTION_PLAN.md)
- [When the phone syncs](SYNC_TIMING.md); the earlier
  [survey of automatic sync](AUTO_SYNC.md)
- [Which recordings stay on the phone](ATTACHMENT_RETENTION.md)
- [Syncing through your own SSH server](ssh-sync-setup.md)

## Notes: format, tags, privacy

- [Tags in note bodies](SELECTION_TAGS.md)
- [Tags, properties and flags](NOTE_TAGS_PROPERTIES_FLAGS.md) (RU)
- Not built: hiding chosen notes behind a password,
  [common design](BIOMETRIC_PANIC_UNLOCK.md),
  [Mac](BIOMETRIC_PANIC_MACOS.md), [iPhone](BIOMETRIC_PANIC_IOS.md) (all RU)

## AI agents and notes

- [Quick start](AI_NOTES_QUICKSTART.md) (RU) and
  [what the notes server shows and hides](AI_NOTES_MCP.md) (RU)
- Personal agent: [the product](PERSONAL_AGENT.md) (RU),
  [its tools](OBSERVER_MCP.md),
  [implementation journal](PERSONAL_AGENT_IMPLEMENTATION.md)
- Not built: [an "AI has read this" flag](AI_REVIEWED_FLAG_ALTERNATIVE.md) (RU)

## Importing and migrating data

- [Apple Notes](APPLE_NOTES_IMPORT.md) and [Voice Memos](VOICE_MEMOS_IMPORT.md)
- [Moving an old notes folder to the `_system` layout](FOLDER_STRUCTURE_MIGRATION.md)
- [Removing old audio from Git history](AUDIO_HISTORY_MIGRATION.md)

## Architecture

- [Overview](architecture/README.md)
- [Splitting the core into small crates](architecture/12-modular-core.md) and
  [its journal](architecture/12-modular-core-journal.md);
  to continue the work, [start here](architecture/12-modular-core-handoff.md)
- Research: [a server that cannot read notes](architecture/10-zero-knowledge-sync-peer.md),
  [sync without Git](architecture/11-filesystem-sync-without-git.md)

## History

- [archive/](archive/): finished handoffs, superseded instructions and old plans.
  Paths and commands in them may no longer exist.
- [Shelved branches](ARCHIVED_WORK.md): how `archive/*` Git tags work and what
  they hold
