# Type Relay — доверенный сервер с серверной транскрибацией: хендофф

**Статус:** реализовано и запушено в ветку `feat/relay-trusted-transcription`
(worktree `.worktrees/relay-trusted`, ответвлена от `74318da`
`feat/ios-ai-call`). В `main` и `feat/ios-ai-call` не слито.

- Объясняющий документ: [RELAY_MODES.md](RELAY_MODES.md).
- Установка и граница доверия:
  [ENCRYPTED_SYNC_PEER.md](ENCRYPTED_SYNC_PEER.md#trusted-relay-with-server-transcription).
- Журнал сессии: [RELAY_TRUSTED_JOURNAL.md](RELAY_TRUSTED_JOURNAL.md).

## Коммиты

- `bc44942` — снимок незакоммиченного E2EE-релея из `feat/ios-ai-call` плюс
  исправление повторного `#[derive(Clone)]`. В основном дереве этот derive
  всё ещё сломан.
- `0cb5c88` — доверенный режим сервера, клиент `mailbox_sync`,
  `ServerTranscriber`, режим `server`.
- `0bf0c47` — `type-relay-worker`, systemd, GPUI, Swift, TS.
- Следующий коммит — отдельные пути для доверенного режима и документы.

## Где код

- Сервер: `crates/type-sync-peer/src/{lib,main}.rs` (`PeerConfig`,
  `TrustedVault`, `init --trusted`, `Store::with_trusted_vault`,
  `Client::status`).
- Клиент: `crates/type-core/src/adapters/mailbox_sync/mod.rs` (`Pairing.trusted`,
  `checked_head`, `FetchAudio`, `for_root`, `trusted()`).
- Транскрибация: `crates/type-core/src/adapters/recordings/server.rs` и
  `server/tests.rs`.
- Воркер: `crates/type-relay-worker/src/main.rs`, ручная проверка —
  `examples/smoke_device.rs`.
- Деплой: `deploy/type-sync-peer-trusted.service`,
  `deploy/type-relay-worker.service`.
- UI: `apps/gpui/src/{settings,commands,jobs}.rs`,
  `apps/ios/Sources/TypeApp/{LibrarySync,TranscriptionSettings}.swift`,
  `apps/ios/Sources/MobileWorkspace/{SyncStatus,SyncSetupView}.swift`,
  `apps/ios/Sources/TypeDomain/Transcription.swift`.

## Что осталось

1. Развернуть на VPS. Сборка воркера на Linux и systemd-юниты ещё не
   проверялись. Проверить настоящий вызов AssemblyAI.
2. Собрать Swift Type (`apps/ios/scripts/prepare.sh` и Xcode; сначала
   освободить место на диске). Пройти сценарий на iPhone: выбрать режим
   `server`, при выключенном Mac сделать Double Tap → Stop, закрыть Type,
   потом открыть Mac и телефон и убедиться, что текст в заметке ровно один раз.
3. Решить, сливать ли в `feat/ios-ai-call`. Там тот же E2EE-релей
   незакоммичен, а фоновая HTTPS-загрузка для iOS
   ([исследование](IOS_RELAY_BACKGROUND_RESEARCH.md)) не доделана.
4. Возможные улучшения:
   - long-poll головы вместо опроса раз в 15 секунд;
   - публиковать статус `processing` для индикатора «сервер работает»;
   - кнопка Retry для режима `server` в клиентах (сейчас повтор — это
     вернуть запись в `pending`);
   - отключение и смена ключа в UI (их нет и для E2EE).
