# ElevenLabs для голосового звонка в Type Swift

Дата исследования: **2026-12-05**. Вопрос: может ли ElevenLabs обслуживать звонок целиком или частично, и как именно это встроить.

Метки:
- **[перв.]** официальная документация, прайс, changelog, OpenAPI/AsyncAPI или репозиторий SDK. Если дата не указана, источник прочитан 2026-12-05.
- **[3-я сторона]** независимые статьи и бенчмарки.
- **[оценка]** мой расчёт.
- **[не проверено]** подтвердить источником не удалось.

Основа: `docs/IOS_AI_CALL.md` и `docs/IOS_AI_CALL_CASCADE.md` из ветки `feat/ios-ai-call`, а также `AICallProviders.swift`, `AICallAudio.swift`, `AICallBrain.swift` и `AICallNotes.swift`. Репозиторий я читал только через `git show`, ничего в нём не менял. То, что уже есть в отчёте о каскаде, здесь не повторяю, а дополняю.

---

## 0. Главное

1. **ElevenLabs может вести весь звонок, и инструменты заметок при этом остаются на телефоне.** Для этого есть client tools: сервер присылает `client_tool_call`, телефон выполняет поиск локально и отвечает `client_tool_result`. Механизм работает и в Swift SDK, и на сыром WebSocket [перв.].
2. **Встраивать через сырой WebSocket, а не через Swift SDK.** Swift SDK v4.0.0 (2026-11-18) передаёт голос только через LiveKit WebRTC. Он сам владеет микрофоном и динамиком, а LiveKit по умолчанию настраивает `AVAudioSession` без `.mixWithOthers`. Это конфликтует со стартом звонка в фоне на заблокированном телефоне и с собственным `AICallAudio` приложения. Сырой WS `wss://api.elevenlabs.io/v1/convai/conversation` ложится на `AICallProvider` так же, как Grok и GPT-Live [перв. + оценка].
3. **Важная находка: у ElevenLabs есть Realtime API, совместимый с протоколом OpenAI Realtime.** Адрес `wss://api.elevenlabs.io/v1/convai/realtime`, модели Eleven Realtime v1 Mini и Max (вышли 2026-10-20). Функции исполняет клиент, звук PCM16 24 кГц [перв.]. Провайдер `ElevenRealtimeCall` получается почти копией `GrokCall` (~150 строк), и это самый дешёвый по объёму кода способ попробовать ElevenLabs. Минусы: доступ раскатывают постепенно, а русский язык независимо не проверен.
4. **По цене ElevenLabs дороже текущего гибрида GPT-Live.**
   - Agents: $0.08 за минуту подключения на любом тарифе, LLM оплачивается сверху по цене провайдера.
   - Realtime v1: $0.08/мин плюс токены. По оценке самого ElevenLabs это ≈ $0.084/мин для Mini и ≈ $0.10/мин для Max.
   - GPT-Live: $0.05/мин.
   - При 30 мин в день (~900 мин в месяц) выходит **~$75–110 у ElevenLabs против ~$45 у GPT-Live**. Расход плана ChatGPT добавляется в обоих случаях, если план используется.
5. **Гибрид «агент ElevenLabs + мозг на плане через `ask_notes`» выполним.** Для этого есть `expects_response`, `response_timeout_secs` (до 120 с или −1, то есть без лимита), `pre_tool_speech` и звук «печатания» во время ожидания. Но он повторяет то, что уже делает гибрид GPT-Live, и стоит дороже: ~$0.085–0.09/мин плюс план против $0.05/мин плюс план. Делать его имеет смысл, только если голос и русская речь ElevenLabs на слух заметно лучше.
6. **Как компоненты каскада B1 ElevenLabs сильный и дешёвый вариант.** Scribe v3 Live с `turn_prediction` стоит $0.22/ч (≈ $0.0037/мин). TTS — Flash v2.5 через `multi-stream-input` или v4 Turbo через Text-to-Dialogue WS, $0.04 за 1 000 символов. Вместе выходит **~$0.016–0.028/мин плюс план**. Это самый дешёвый путь, но и самый трудоёмкий по коду.
7. **Приватность.**
   - Всё, что инструменты возвращают модели (куски заметок), уходит в ElevenLabs и дальше к поставщику LLM. Исключение — LLM, которые хостит сам ElevenLabs.
   - Аудио и транскрипты по умолчанию хранятся: документация пишет «2 года», OpenAPI — «без лимита».
   - ZRM (Zero Retention Mode) есть только у Enterprise.
   - Хранение отключается на агенте (`record_voice=false`, `retention_days`), а после звонка разговор можно удалить через API.

**Рекомендация.** Если цель — понять, лучше ли ElevenLabs звучит по-русски, начать с одного нового `AICallProvider` без SDK. Это либо `ElevenRealtimeCall` (если Realtime открыт для аккаунта), либо `ElevenAgentCall` на сыром WS с client tools. Гибрид с `ask_notes` строить, только если голос ElevenLabs явно выиграет. Если цель — экономия, развивать каскад B1 со Scribe v3 Live и TTS ElevenLabs. Подробности в разделе E.

---

## 1. Какие продукты ElevenLabs подходят под задачу

| Продукт | Что это | Транспорт | Инструменты на телефоне | Цена на 2026-12-05 | Годится? |
|---|---|---|---|---|---|
| **ElevenAgents, Custom mode** | ASR (Scribe) + LLM на выбор + TTS (по умолчанию v4 Turbo) + turn-taking от ElevenLabs | WS `/v1/convai/conversation` или WebRTC (LiveKit, Swift SDK) | client tools | $0.08/мин + LLM | **да** |
| **ElevenAgents, Realtime mode** | то же, но LLM, TTS и ASR берёт на себя Eleven Realtime v1 | те же | client tools | $0.08/мин + токены | да, если открыт для аккаунта |
| **Realtime API (совместим с OpenAI)** | Eleven Realtime v1 Mini/Max по протоколу OpenAI Realtime | WS `/v1/convai/realtime`, PCM16 24 кГц | function tools у клиента | $0.08/мин + токены | **да, ближе всего к текущему коду** |
| Speech Engine | голосовой слой (STT, TTS, turn) поверх вашего LLM. ElevenLabs сам подключается к вашему публичному `ws_url` | ElevenLabs выступает WS-клиентом вашего сервера | ваши | $0.08/мин | **нет**: нужен публичный сервер |
| Custom LLM | Agents вызывают ваш OpenAI-совместимый endpoint (Chat Completions или Responses, SSE) | — | — | $0.08/мин + ваш LLM | **нет**: нужен сервер, а токен плана на сервере держать нельзя |
| Scribe v3 Live / v2 Realtime | потоковый STT | WS `/v1/speech-to-text/realtime` | — | $0.22/ч | да, для каскада |
| TTS WS / Text-to-Dialogue WS | потоковый синтез речи | WS `stream-input`, `multi-stream-input`, `/v1/text-to-dialogue/stream-input` | — | $0.04 за 1K символов (Flash, v4 Turbo) | да, для каскада |

Все строки таблицы [перв.]: прайсы pricing/agents и pricing/api, документация Agents и API.

---

## A. ElevenLabs Agents как весь звонок

### A1. Client tools

**Протокол на сыром WS** [перв., AsyncAPI ElevenAgents]:

```json
// сервер → клиент
{"type":"client_tool_call",
 "client_tool_call":{"tool_name":"search_notes","tool_call_id":"…",
                     "parameters":{"query":"…"},"event_id":42,"expects_response":true}}
// клиент → сервер
{"type":"client_tool_result","tool_call_id":"…","result":"<строка>","is_error":false}
```

- `result` — это строка; JSON сериализуется в строку. Поле `error_type` принимает значения `user_rejected`, `external_server`, `external_client`, `customer_auth`, `client_timeout`, `unknown`. Если оно задано, ответ считается ошибкой. `user_rejected` означает «инструмент не вызывался» [перв.].
- **Конфигурация инструмента** (`type: "client"`, `ToolRequestModel` в OpenAPI) [перв.]:
  - `name` по шаблону `^[a-zA-Z0-9_-]{1,64}$`, `description`, `parameters` (JSON Schema);
  - `expects_response` по умолчанию false (в UI это галочка «Wait for response»). Для всех наших инструментов, которые возвращают данные, нужно true;
  - `response_timeout_secs` по умолчанию **20**, диапазон **1–120**, а **−1 значит «без лимита»** (только вместе с `expects_response`) [перв., OpenAPI и changelog];
  - `interruption_mode`: `allow` (по умолчанию), `disable_during_tool`, `disable_during_tool_and_turn`. При параллельных вызовах действует самый строгий режим;
  - `pre_tool_speech`: `auto` (решает по недавней задержке инструмента), `force`, `off`. Агент говорит короткую фразу до вызова;
  - `tool_call_sound`: typing, elevator music 1–4 или `off`; `tool_call_sound_behavior`: `auto` или `always`. Звук играет, пока ждём результат;
  - `execution_mode`: `immediate`, `post_tool_speech` или `async`. Про `async` сказано: «runs the tool in the background without blocking – best for long-running operations». Как результат асинхронного вызова потом попадает в разговор, **не описано** [не проверено];
  - `tool_error_handling_mode`: `auto`, `summarized`, `passthrough`, `hide`;
  - `assignments` записывают поля результата в dynamic variables.
- **Параллельные вызовы**: `agent.prompt.enable_parallel_tool_calls`, по умолчанию true [перв., changelog]. Телефон должен уметь обрабатывать несколько `client_tool_call` одновременно и отвечать каждому по своему `tool_call_id`. В `GrokCall` это уже сделано через массив `Task`.
- **Инструменты на 5–20 с**: `expects_response: true`, `response_timeout_secs: 60–90`, `pre_tool_speech: force`, `tool_call_sound: typing`.
  - Soft timeout (`turn.soft_timeout_config`: `timeout_seconds` 0.5–8, по умолчанию −1, рекомендовано 3; фраза 1–200 символов или сгенерированная LLM; срабатывает раз за ход) задуман для медленной LLM.
  - Срабатывает ли он во время ожидания инструмента, не указано [не проверено].
- **Размер результата**: явного лимита на `client_tool_result` в документации нет [не проверено]. Известно другое: клиентское событие `agent_tool_response_full_payload` обрезается после 64 КБ, а системный промпт ограничен 2 МБ. На практике результат стоит ограничивать так же, как сейчас (≤ 8–16 тыс. символов), иначе растут цена LLM и задержка [оценка].
- **Где объявляются инструменты.** Client tools создаются на сервере ElevenLabs (`POST /v1/convai/tools`) и подключаются к агенту через `agent.prompt.tool_ids`.
  - Передать описание инструмента с телефона в начале разговора нельзя. Overrides позволяют только выбрать `tool_ids` из уже созданных.
  - Имена чувствительны к регистру и должны совпадать с обработчиками в коде [перв.].
- Документация рекомендует для инструментов «high intelligence models like GPT 6 or Claude Sonnet 5.5» [перв.]. На дешёвых моделях цепочка `search_notes → read_note → ответ` может работать хуже [оценка].
- **`contextual_update {text, context_id}`** добавляет контекст в разговор без перебивания. Более новое обновление с тем же `context_id` вытесняет старое [перв.]. Так удобно подсовывать фоновые находки. Для сравнения, `user_message` обрабатывается как реплика пользователя и запускает ответ агента [перв.].

### A2. Swift SDK или сырой WebSocket

**Swift SDK** (`github.com/elevenlabs/elevenlabs-swift-sdk`) [перв.]:
- Последний релиз **v4.0.0 от 2026-11-18**, предыдущий v3.4.0 от 2026-09-29. Страница документации всё ещё описывает API версии 2.x.
- `Package.swift`: **iOS 13+**, swift-tools 5.9, зависимость `livekit/client-sdk-swift` от 2.10.0 (последний LiveKit 2.20.1 от 2026-11-25). Swift 6 mode. В README прямо сказано: «Built on top of LiveKit WebRTC».
- **Голос идёт только через WebRTC.** `startVoiceConversation` принимает публичный agent ID или conversation token. По WebSocket работает только `startTextOnlyConversation`.
- Client tools в SDK:
  - регистрация `callbacks.clientTools["name"] = { call in .result(...) / .result(json:) / .pending }`;
  - обработчик `onUnhandledClientToolCall` и отправка `sendToolResult(...)`;
  - хендлеры выполняются на main actor, а выброшенная ошибка становится error-результатом.
- **Аудио.**
  - SDK сам `AVAudioSession` не трогает, только запрашивает разрешение на микрофон.
  - Но LiveKit `AudioManager.shared` по умолчанию **настраивает сессию автоматически**: при записи ставит `.playAndRecord` и **не добавляет `.mixWithOthers`** [перв., LiveKit `Docs/audio.md`].
  - Отключается это через `AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false`. Для этого придётся импортировать LiveKit напрямую: v4 больше не реэкспортирует его типы.
- **Свой звук на вход.**
  - В SDK есть только `ConversationAudioObserver`, и он умеет лишь читать PCM.
  - В LiveKit есть manual rendering mode: `setManualRenderingMode(true)` и `mixer.capture(appAudio:)`. Но тогда и удалённый звук придётся воспроизводить самим.
- Открытые проблемы:
  - #144 (открыта с 2025-12-13): таймаут подключения LiveKit в корпоративных Wi-Fi;
  - #134 (закрыта): звук шёл в разговорный динамик, потому что не было `.defaultToSpeaker`.
- Info.plist: `NSMicrophoneUsageDescription`, возможно `NSLocalNetworkUsageDescription` (или режим `.relayOnly`).

**Сырой WS** `wss://api.elevenlabs.io/v1/convai/conversation?agent_id=…` или signed URL [перв., AsyncAPI ElevenAgents]:
- **Клиент → сервер:**
  - `user_audio_chunk` (base64-PCM, без поля `type`);
  - `pong {event_id}`;
  - `client_tool_result`, `contextual_update`, `user_message`;
  - `user_activity` (сбрасывает turn timeout);
  - `conversation_initiation_client_data` (overrides, `dynamic_variables`, `user_id`, `branch_id`, `environment`…);
  - `feedback`, `multimodal_message`, `mcp_tool_approval_result`.
- **Сервер → клиент:**
  - `conversation_initiation_metadata` (conversation_id, форматы аудио);
  - `audio {audio_base_64, event_id, alignment}`;
  - `user_transcript`, `agent_response`;
  - `agent_response_correction` (текст ответа, усечённый после перебивания);
  - `interruption {event_id}`, `client_tool_call`, `agent_tool_request` / `agent_tool_response`;
  - `ping {event_id, ping_ms}`, `vad_score`, `error`, `queue_status`, `context_usage`, `agent_speaker`, `mcp_*`.
  - Часть событий приходит, только если включить её в `client_events` агента: `agent_chat_response_part`, `agent_response_metadata`, `agent_response_complete`, `guardrail_triggered`, `agent_tool_response_full_payload`.
- **Форматы:** `pcm_8000/16000/22050/24000/44100/48000`, `ulaw_8000`. Вход по умолчанию `pcm_16000`, выход задаётся в агенте полем `tts.agent_output_audio_format`.
- **Overrides** (`conversation_config_override` внутри `conversation_initiation_client_data`):
  - `agent`: `first_message`, `language`, `prompt.prompt`, `prompt.llm`, `reasoning_effort`, `tool_ids`;
  - `tts`: `voice_id`, `model_id`, `speed` 0.7–1.2, `stability` и другие параметры голоса;
  - `asr.keywords` (до 50 на разговор);
  - `conversation.max_duration_seconds`, `turn.soft_timeout_config.message`.
  - **Каждое поле нужно отдельно разрешить** во вкладке Security агента (`platform_settings.overrides`), иначе разговор завершится ошибкой. Вместо overrides документация советует dynamic variables (`{{name}}` в промпте) [перв.].
- **Перебивание:** при `interruption{event_id}` вызвать `hooks.flush()` и выбросить приходящее `audio` с `event_id ≤ N`. В транскрипт заметки брать текст из `agent_response_correction` [перв. + оценка].
- **Ping:** на каждый `ping` нужно ответить `pong` с тем же `event_id`. Что сервер делает без ответа, не проверено.

| | Swift SDK v4 (WebRTC) | Сырой WS |
|---|---|---|
| Вписывается в `AICallProvider` | **нет**: SDK сам владеет микрофоном и динамиком | **да**: `send(audio:)` и `hooks.play`, как у Grok |
| Старт в фоне на заблокированном телефоне | риск: LiveKit ставит сессию без `.mixWithOthers` и получает `'!int'`. Автонастройку нужно выключать и проверять отдельно | как у текущих провайдеров, этот путь уже работает |
| Эхоподавление | VPIO внутри LiveKit | своё VPIO (`setVoiceProcessingEnabled`) |
| Сеть | Opus (~3–4 КБ/с), джиттер-буфер, лучше на плохой связи | base64-PCM: ~43 КБ/с вверх при 16 кГц, ~0.1 ГБ за 30 мин [оценка]. Так же, как у текущих провайдеров |
| Зависимости | LiveKit + бинарный WebRTC xcframework | нет |
| Объём кода | протокол проще, интеграция со звуком сложнее | ~200–250 строк [оценка] |

**Вывод: сырой WS.** SDK оправдан, только если приложение готово отдать звук LiveKit целиком.

### A3. Авторизация

- **Публичный агент**: достаточно `agent_id`, ключ не нужен. Но тогда любой, кто знает ID, может звонить за ваш счёт. Для личного агента это не подходит [перв. + оценка].
- **Приватный агент**: запрос `GET /v1/convai/conversation/get-signed-url?agent_id=…` с заголовком `xi-api-key` возвращает `signed_url` с токеном внутри. Его нужно использовать **в течение 15 минут**, а сам разговор может длиться дольше. Для WebRTC есть аналог `GET /v1/convai/conversation/token` [перв.].
- Документация говорит «never expose API key client-side». Но для личного приложения ключ в Keychain и запрос signed URL прямо с телефона — это обычный HTTP GET. Это та же модель, по которой приложение уже хранит ключи OpenAI, xAI и Google [оценка].
- **Как снизить риск утечки ключа.**
  - У ключей service account есть `permissions`, `character_limit`, `allowed_ips` и `expires_at_unix` [перв., OpenAPI].
  - Какие ограничения доступны обычным ключам в UI, я не проверял [не проверено].
  - Плюс лимиты расходов в аккаунте.

### A4. Создание агента через API

- Эндпоинты [перв.]:
  - `POST /v1/convai/agents/create`, `PATCH`/`GET`/`DELETE /v1/convai/agents/{id}`;
  - `POST /v1/convai/tools`, `GET /v1/convai/llm/list`;
  - `POST /v1/convai/agent/{id}/llm-usage/calculate` (оценка расхода LLM);
  - CLI «agents as code» (`elevenlabs agents pull/push`).
- Значит, приложение может само создать агента кнопкой в настройках: шесть client tools (`search_notes`, `read_note`, `recent_notes`, `read_review`, `read_profile`, `end_call`) и агент с языком `ru`, LLM, голосом и настройками приватности. Конфиг агента стоит хранить в коде и отправлять `PATCH`, когда меняется его версия. Другой вариант — один раз настроить агента с Mac через CLI [оценка].
- **Обязательные для нашего сценария настройки** [перв., conversation flow]:
  - `conversation.max_duration_seconds` ≥ **1800**: по умолчанию 600 (60–7200), иначе звонок оборвётся на 10-й минуте;
  - `turn.turn_timeout` 15–30 с: при значении по умолчанию 7 с агент начнёт переспрашивать, если вы задумались;
  - `silence_end_call_timeout` = −1 (это и так значение по умолчанию);
  - `interruption_ignore_terms`: «ага», «угу», «да-да»;
  - `turn_eagerness` = patient или normal;
  - приватность: `record_voice=false`, минимальный `retention_days`, выключенная `user_memory`.

### A5. LLM, стоимость, Custom LLM

- **Какие LLM доступны в Agents** (документация на 2026-12-05) [перв.]:
  - **hosted by ElevenLabs**: Nemotron 3.5 Super VL, DeepSeek Flash 4.1, GLM 5.2, Qwen3.6-35B-A3B, Qwen3.5-397B-A17B;
  - **Google**: Gemini 4 Argon, 3.8/3.7/3.6/3.5 Flash, 3.5 Flash-Lite, 3.1 Pro Preview и другие (2.5 Flash сняли 2026-11-30);
  - **OpenAI**: GPT-6.1 Sol/Terra, GPT-6 Astra/Sol/Luna, GPT-5.6, GPT-5.5, GPT-5.4 (mini/nano), 4.1, 4o;
  - **Anthropic**: Opus 5.5/5/4.x, Sonnet 5.5/5/4.x, Haiku 4.5.
- **Цена LLM** — pass-through по прайсу провайдера, без наценки. Исключение: некоторые Gemini и Claude по региональным ценам Vertex (+10%). Есть резервные LLM (cascading) и настройка reasoning effort [перв.]. Цену LLM за минуту ElevenLabs не публикует, но есть API-калькулятор. Stork пересказывает ориентиры Retell: ~$0.008/мин для маленькой модели и ~$0.04 для большой [3-я сторона, 2026-11-11].
- **Моя оценка расхода LLM в минуту** [оценка].
  - Допущения: 4–5 вызовов LLM в минуту, включая раунды с инструментами; средний контекст 10–20 тыс. токенов (промпт, история, тексты заметок). Это 40–100 тыс. входных и ~300–400 выходных токенов в минуту.
  - Gemini 3.5 Flash-Lite ($0.30 / $2.50 за 1M [3-я сторона, агрегаторы цен]): **~$0.005–0.03/мин**, нижняя граница — с кешем префикса;
  - GPT-5.4 mini ($0.75 / $4.50 за 1M [перв., страница модели OpenAI через поиск]): **~$0.01–0.08/мин**;
  - модели уровня Sonnet или GPT-6: в разы дороже; их цены я не проверял [не проверено].
  - В гибриде с `ask_notes` контекст маленький: ответы мозга до 1 200 символов, без текстов заметок. Это примерно 12–24 тыс. токенов в минуту, ~$0.003–0.01/мин на дешёвой модели.
  - Передаёт ли ElevenLabs скидку за кешированные токены, не проверено. Само понятие cached tokens в документации есть.
- **Custom LLM.** Agents обращаются к вашему endpoint (Chat Completions или Responses, SSE), а это публичный сервер. Токен плана ChatGPT на сервере держать нельзя по условию задачи, поэтому вариант «Custom LLM = мозг на плане» отпадает. К тому же Custom LLM нельзя совмещать с Realtime model [перв.].
- **Speech Engine.** ElevenLabs сам подключается к вашему публичному `ws_url` (JWT HS256), так что тоже нужен сервер или туннель. Можно представить ретранслятор, который только пересылает текст на телефон, а вызовы LLM делает телефон. Но это инфраструктура, которой проект сознательно избегает [оценка].

### A6. Русский язык

- **ASR.**
  - В Agents по умолчанию `scribe_v3_live`; можно выбрать `scribe_realtime`, `scribe_v2_turbo` и другие [перв., OpenAPI и changelog].
  - Русский язык в тире Scribe «Excellent (≤5% WER)» [перв.].
  - Страница Russian STT приводит FLEURS: Scribe v1 **3.1%** WER против Deepgram Nova 2 4.8%, Gemini Flash 2 3.9% и Whisper v3 5.7%. Данные старые, вендорские и для пакетной модели [перв.].
  - Scribe v3 Live: −43% semantic WER и −31% WER относительно v2 Realtime **в среднем по 102 языкам** (FLEURS, данные вендора). Отдельно по русскому цифр нет [перв., блог от 2026-11-10].
  - Soniox утверждает, что на русском точнее Scribe v2 Realtime, но это конкурент, и русских цифр он не приводит [3-я сторона].
- `asr.keywords` (до 50 через override): можно передавать имена людей и названия проектов из заметок [перв.].
- **TTS.**
  - Новые агенты по умолчанию используют **Eleven v4 Turbo**: 90+ языков, включая русский [перв., help center]. Также доступны Flash v2.5 (32 языка, русский есть), Multilingual v2, v3 Conversational и v4. **Цена Agents от модели TTS не зависит** [перв.].
  - Страница «Language» в документации пишет, что для неанглийских языков нужны модели v2.5. Это устарело и противоречит help center [перв., противоречие].
- **Ударения и числа.** Независимых оценок ударений в русском у v4 Turbo и Flash не нашёл [не проверено]. Русскоязычные обзоры называют ElevenLabs лидером по русскому голосу, но это обзоры для массового пользователя [3-я сторона, Хабр 2026-04-03]. Для чисел в агентах есть `text_normalisation_type`; Flash v2.5 вне агентов по умолчанию числа не нормализует [перв.].
- **Turn-taking** [перв.]: по умолчанию `turn_v3`; настройки `turn_eagerness` (patient/normal/eager), `speculative_turn` (LLM стартует раньше, дороже), `interruption_ignore_terms`, `spelling_patience`. По словам вендора, turn detection в Scribe v3 Live учитывает контекст разговора. Для русского качество нигде не измерено [не проверено].
- **Язык**: `agent.language = "ru"`. Системный инструмент language detection и языковые пресеты для звонка только на русском не нужны.

### A7. Задержка

- **Компоненты, серверные медианы вендора** (страница latency обновлена 2026-10-29) [перв.]:
  - Scribe v2 Realtime ~150 мс;
  - Flash ~75 мс по прайсу, ~100 мс по документации;
  - v4 Turbo ~100 мс инференс, ~150 мс до первой речи;
  - v3 Conversational ~165–280 мс.
- **Полный ход у Agents по независимым замерам на телефонных звонках** [3-я сторона, сводка Telnyx — это конкурент]:
  - Openbenchmarks: медиана **1 424 мс**, p95 **1 768 мс**. Это лучший p95 из пяти платформ; звонки шли до 2026-08-01;
  - Cekura v1: среднее **1.27 с**, лучшее среди восьми платформ (обновлено 2026-09-29).
  - В приложении по WS нет телефонного плеча, зато есть мобильная сеть. Ожидаю примерно те же 1.2–1.8 с [оценка].
- **Ход с инструментом.** Независимых замеров нет. Моя оценка [оценка]:
  - лишний раунд LLM 0.4–1.0 с, плюс RTT до телефона 0.1–0.3 с, плюс локальный поиск <0.1 с;
  - итого ~2–3 с, а цепочка `search_notes → read_note` займёт ~3–4.5 с;
  - паузу закрывает `pre_tool_speech`.
- **Eleven Realtime v1**: TTFA 0.62 с у Mini и **0.57 с у Max** по Artificial Analysis (октябрь 2026). У GPT-Live-1 в том же сравнении **1.24 с** [3-я сторона, ORCA Router 2026-10-21; эти же цифры есть на прайсе ElevenLabs].
- Ориентиры из прошлого отчёта: S2S ~1.0–1.3 с, типичные каскады 2.2–4.3 с, у B1 цель ~1.2 с при диапазоне 0.9–2.0 с.

### A8. Цены на 2026-12-05

**Agents** [перв., elevenlabs.io/pricing/agents; help center]:

| Тариф | $/мес | Включено минут | Одновременных звонков |
|---|---|---|---|
| Free | 0 | 15 | 4 |
| Starter | 6 | 75 | 6 |
| Creator | 22 | 275 | 10 |
| Pro | 99 | 1 238 | 20 |
| Scale | 299 | 3 738 | 30 |
| Business | 990 | 12 375 | 40 |

- Сверх включённого **$0.08/мин на любом платном тарифе**. Burst до трёхкратного лимита одновременных звонков стоит $0.16/мин. LLM оплачивается отдельно.
- Текстовое сообщение — $0.01 по прайсу; Stork пишет $0.003, источники расходятся [перв. + 3-я сторона].
- Оплачивается длительность соединения. **Паузы тишины дольше 10 с идут со скидкой 95%** [перв., help center «How much does ElevenAgents cost?»]. Время в очереди бесплатно.
  - `retranscribe_on_turn_timeout` отключает скидку за тишину [перв.].
  - Считается ли тишиной ожидание инструмента под звук «печатания», неизвестно [не проверено].
- Максимальная длина разговора 7 200 с [перв.]. Для одного пользователя лимит одновременных звонков не важен.
- **Realtime v1** (API и Realtime mode): $0.08 за минуту подключения плюс токены [перв., pricing/api]:
  - Mini: $0.20 за 1M входных и $6.00 за 1M выходных токенов;
  - Max: $1.80 и $9.00.
  - ElevenLabs сам оценивает, сколько минут входит в тариф: Creator за $22 даёт ≈ 262 мин Mini или ≈ 216 мин Max. Значит, при «типичном» расходе токенов минута стоит **≈ $0.084 (Mini) и ≈ $0.10 (Max)** со всем включённым [перв. + оценка].
- **Месяц при 30 мин/день (~900 мин)** [оценка]:
  - **Agents**: 900 × $0.08 = **$72**. На Starter это $6 + 825 минут сверх × $0.08 ≈ $72; Pro за $99 покрывает 1 238 мин. Плюс LLM $5–70, итого **~$80–140**; с дешёвой LLM **~$80–100**;
  - **Realtime Mini** ≈ $76, **Max** ≈ $90–110. С длинными заметками в контексте будет больше;
  - **гибрид GPT-Live**: 900 × $0.05 = **$45** плюс план;
  - **каскад на Scribe и TTS ElevenLabs**: **~$15–25** плюс план.
- Бесплатных 15 минут Agents хватит на первую проверку с телефона.

### A9. Приватность

- **Что уходит наружу**:
  - голос (распознавание в ElevenLabs), транскрипт, системный промпт (с профилем);
  - **все результаты инструментов, то есть фрагменты заметок**. Они идут в ElevenLabs и дальше к поставщику выбранной LLM.
  - Если выбрать LLM, которую хостит ElevenLabs (Qwen, GLM, DeepSeek, Nemotron), исходный вендор модели этих данных не видит [перв.].
  - Страница «Disclosure requirement» прямо говорит, что разговоры записываются и могут передаваться ElevenLabs и сторонним LLM-провайдерам [перв.].
- **Хранение** [перв.]:
  - по умолчанию хранится история разговоров с аудио и транскриптом;
  - документация называет срок «2 года», а в OpenAPI `retention_days` по умолчанию −1, то есть «без лимита». Это противоречие;
  - настраивается: `retention_days` (0 — удаление по расписанию), `record_voice=false`, `delete_transcript_and_pii`, `delete_audio`, редактирование PII в истории;
  - есть `DELETE /v1/convai/conversations/{id}`: приложение может удалять разговор сразу после того, как сохранило транскрипт у себя.
- **ZRM** (`platform_settings.privacy.zero_retention_mode`).
  - Страница ZRM помечена «Enterprise» и говорит о доступности для отдельных enterprise-клиентов. Тогда данные отдаются только в post-call webhook.
  - Включится ли флаг на самостоятельном тарифе, не проверено [перв. + не проверено].
  - Realtime Mini под ZRM недоступна вообще, Max — только в US и EU [перв.].
- **Обучение моделей**.
  - В аккаунте есть переключатель «Improve the models for everyone» (Terms and privacy → Data use), его нужно выключить. У Enterprise обучение по умолчанию выключено [перв., help center].
  - Договоры с LLM-провайдерами запрещают им обучаться на данных клиентов [перв.].
- **Сравнение вариантов.**
  - Сейчас, в гибриде GPT-Live, голос и найденное уходят только в OpenAI. ElevenLabs добавляет второго обработчика, а вендор LLM становится третьим.
  - В гибриде с `ask_notes` в ElevenLabs и к LLM уходят только короткие ответы мозга (до 1 200 символов), а не целые заметки. Это заметно лучше, чем давать агенту инструменты напрямую [оценка].

### A10. Knowledge base и RAG

ElevenLabs умеет загружать документы (файлы, URL, текст) и искать по ним векторно (RAG) [перв.]. Для этого приложения это противоречит принципу «заметки не копируются на сервер» и требует синхронизировать 7 500 заметок. **Не рекомендую**: локальный индекс плюс client tools лучше.

---

## A′. Eleven Realtime v1 через OpenAI-совместимый WebSocket

- **Endpoint** `wss://api.elevenlabs.io/v1/convai/realtime`. Протокол OpenAI Realtime с теми же client и server events, **только WebSocket**, PCM16 24 кГц [перв.].
- **Авторизация** [перв.].
  - Эфемерный ключ выдаёт `POST /v1/convai/realtime/client_secrets`: его может вызвать сервер или телефон с ключом из Keychain.
  - В запросе передаётся сессия: `model`, `instructions`, формат входного и выходного аудио, `turn_detection` (`semantic_vad` или `server_vad`), `voice`, `tools` с `type: "function"`, `tool_choice`, `parallel_tool_calls`, `truncation`, `max_duration_seconds` (60–7200, по умолчанию 600) и `expires_after`.
  - В ответ приходят `value` и `expires_at`.
- **Ограничение документации.** Описано только подключение из браузера через `@openai/agents-realtime` с client secret вместо ключа OpenAI. Про серверные SDK сказано: «Documentation for connecting from server-side OpenAI Realtime SDKs isn't published yet» [перв.].
  - В браузере этот SDK обычно передаёт ключ через WebSocket subprotocol (`openai-insecure-api-key.<key>`). Это можно повторить из `URLSessionWebSocketTask`, указав `Sec-WebSocket-Protocol` [оценка].
  - Принимает ли endpoint заголовок `Authorization: Bearer`, **не проверено**.
- **Для кода.** `GrokCall` уже говорит на этом протоколе: `session.update`, `input_audio_buffer.append`, `response.output_audio.delta`, `response.function_call_arguments.done` → `conversation.item.create(function_call_output)` → `response.create`.
  - Новый провайдер — это другой URL и авторизация, получение client secret и имя модели (`eleven_realtime_v1_max`). Примерно 150 строк [оценка].
  - Какие поля `session.update` принимаются после подключения, а какие задаются только при создании client secret, нужно проверить [не проверено].
- **Качество** по Artificial Analysis (октябрь 2026) [3-я сторона, ORCA Router и The New Stack; часть цифр на прайсе ElevenLabs]:

  | | Mini | Max |
  |---|---|---|
  | Big Bench Audio | 75.9% | 98.8% |
  | Full-Duplex-Bench | 95.8 | 94.1 |
  | Tool use / task success | 60.3% | 87.1% |
  | TTFA | 0.62 с | 0.57 с |

  - **Max против GPT-Live-1**: рассуждение 98.8 против 89, TTFA 0.57 против 1.24 с, conversational dynamics 94.1 против 97.3, task success 87.1 против 90.9, arena 997 против 1047. Оценки на τ-Voice у Max нет, то есть **агентное поведение на сложных сценариях не измерено** [3-я сторона, ORCA 2026-10-21].
  - Цены в пересчёте на час аудио у ORCA: Max $4.80, GPT-Live-1 $4.47, Grok Voice 3.0 $4.80, Gemini 3.8 Live $0.84.
- **Устройство модели.** The New Stack пишет, что внутри каскад (ASR + LLM + TTS) под управлением ElevenLabs, причём отдельные модели выбрать нельзя. ORCA пишет «single network». Источники расходятся [3-я сторона]. Тарификация «входные и выходные токены» больше похожа на каскад [оценка].
- **Mini для инструментов заметно слабее** (60% tool use). Для цепочек по заметкам нужна Max [3-я сторона + оценка].
- **Русский**: заявлено 90+ языков из списка v4, включая русский [перв.]. Независимых тестов русского нет [не проверено].
- **Раскатка постепенная.** Если для workspace модель не включена, приходит ошибка «Realtime models are not available for this workspace» [перв.].
- Realtime можно включить и внутри Agents: `conversation_config.realtime_model = "eleven_realtime_v1_max"`. Тогда остаются сырой WS Agents и client tools из раздела A2 [перв.].

---

## B. Гибрид: агент ElevenLabs и мозг на плане через `ask_notes`

**Схема.** Агент ElevenLabs работает на дешёвой LLM, говорит голосом v4 Turbo и слушает через Scribe v3 Live. Ему доступны только client tools `ask_notes(question)` и `end_call`. Получив `client_tool_call`, телефон вызывает существующий `ChatGPTBrain.answer(task)`: Responses API по плану, инструменты заметок выполняются на телефоне. Короткий ответ мозга уходит обратно как `client_tool_result`.

**Выполнимость** [перв. + оценка]:
- **Таймаут.** `response_timeout_secs` допускает до 120 с или −1 при `expects_response: true`, так что 5–20 с работы мозга укладываются. Ставить 90 с.
- **Заполнитель.** `pre_tool_speech: force` («Сейчас посмотрю в заметках…») плюс `tool_call_sound: typing`, пока ждём ответ. Soft timeout для этого не нужен.
- **Перебивания.** При `interruption_mode: allow` пользователь может говорить, пока мозг работает. Что станет с ожидающим вызовом и примет ли агент результат, пришедший после перебивания, не документировано [не проверено]. `disable_during_tool` надёжнее, но тогда агента нельзя перебить, пока идёт поиск.
- **Асинхронный вариант.**
  - Связка `execution_mode: async` плюс `contextual_update` не блокирует разговор: инструмент сразу отвечает «ищу», а находки досылаются через `contextual_update`.
  - Но `contextual_update` сам ответ не запускает: агент скажет о находках, только когда пользователь что-то произнесёт. Запустить ответ можно через `user_message`, но в транскрипте это будет выглядеть как реплика пользователя.
  - Это аналог `session.commentary.append` в GPT-Live, только слабее [перв. + оценка].
- **Промпт агента**: «На любые вопросы о заметках, людях, планах и прошлом всегда вызывай `ask_notes`, ничего не выдумывай».
  - Риск: дешёвая LLM начнёт отвечать сама или будет передавать в `question` слишком мало контекста.
  - Защита: телефон и так знает последние реплики из `user_transcript` и `agent_response`. Можно добавлять их в задачу мозга, как делает `AICallPrompt.clientTask(conversation:found:)` [оценка].
- **Стоимость.** $0.08 плюс LLM агента ~$0.003–0.01 — это **≈ $0.085–0.09/мин** плюс расход плана. Примерно **на 70–80% дороже** гибрида GPT-Live ($0.05 плюс план) [оценка].

**Если давать агенту инструменты напрямую:**

| | `ask_notes` → мозг на плане | инструменты заметок напрямую |
|---|---|---|
| Кто думает над заметками | сильная модель на плане, до 6 раундов (`ChatGPTBrain`) | LLM агента; для качества нужна дорогая модель |
| Задержка ответа по заметкам | 5–20 с, закрывается фразой и звуком | ~2–4.5 с [оценка] |
| Цена LLM у ElevenLabs | минимальная | заметная, от $0.01 до $0.08/мин и выше |
| Что видят ElevenLabs и вендор LLM | только выжимки (≤1 200 символов) | тексты заметок |
| Код | `ElevenAgentCall` плюс адаптер к готовому `ChatGPTBrain` | `ElevenAgentCall` плюс 6 инструментов в конфиге агента |
| Риск | LLM агента не вызовет `ask_notes` | дешёвая LLM путается в цепочке инструментов |

**Вывод.** Это «тот же гибрид с другим голосом». По цене и задержке он не лучше гибрида GPT-Live. Выиграть можно только качеством голоса, русской речью и turn-taking, а это проверяется на слух за вечер.

---

## C. ElevenLabs как компоненты каскада

### C1. Scribe Realtime STT

- **Endpoint** `wss://api.elevenlabs.io/v1/speech-to-text/realtime`; `model_id`: `scribe_v2_realtime` (по умолчанию) или `scribe_v3_live` [перв.].
- **Авторизация**: single-use токен (`POST /v1/single-use-token/realtime_scribe`, живёт 15 мин) или API-ключ [перв.].
- **Основные параметры** [перв.]:
  - `audio_format`, `language_code=ru`;
  - `commit_strategy`:
    - `manual` (по умолчанию; авто-коммит примерно через 36 с);
    - `vad`: `vad_silence_threshold_secs` 0.192–3.0, `vad_threshold`, минимальные длины речи и тишины;
    - **`turn_prediction`** (только v3 Live): коммит, когда вероятность конца хода по partial ≥ 0.9, VAD при этом тоже работает;
  - `keyterms`: до 100 в realtime, до 1 000 символов; в v3 Live есть keyterm library до 10 тыс. терминов;
  - `include_timestamps`, `include_language_detection`;
  - `previous_text`: только в первом чанке и короче 50 символов;
  - `diarize`, `filter_background_audio`, `no_verbatim`, `keepalive_interval_ms`, `enable_logging`.
- **События**: `session_started`, `partial_transcript`, `committed_transcript`, `committed_transcript_with_timestamps` и другие. Ошибки: `session_time_limit_exceeded`, `insufficient_audio_activity`, `commit_throttled` [перв.].
- **Задержка**: у v2 Realtime медиана ~150 мс до committed transcript (на сервере). Для v3 Live цифра не опубликована. Официальные SDK пока не поддерживают turn prediction, так что подключаться через сырой WS, что нам и нужно [перв.].
- **Цена**: **$0.22/ч ≈ $0.0037/мин**; keyterms +$0.05/ч, transcript editing +$0.066/ч [перв., pricing/api]. Soniox на своей странице указывает для Scribe v2 Realtime $0.39/ч («обновлено в октябре 2026»), видимо, по другому тарифу. Ориентируюсь на прайс ElevenLabs [3-я сторона, расхождение].

### C2. TTS по WebSocket

- **Endpoints** `wss://api.elevenlabs.io/v1/text-to-speech/{voice_id}/stream-input` и `/multi-stream-input` [перв.]. Параметры в query:
  - `model_id`, `language_code`;
  - `output_format`: `pcm_16000/22050/24000/44100` и другие;
  - `inactivity_timeout`: по умолчанию 20 с, максимум 180;
  - `sync_alignment`, `auto_mode`, `apply_text_normalization`, `enable_logging`.
- **На TTS WS работают только Flash v2.5 и Multilingual v2** (плюс старые Turbo). **v3 и v4 там нет.** Turbo v2.5 помечен как «outclassed», вместо него предлагается Flash v2.5 [перв.].
- **Multi-context** [перв.]:
  - до 5 контекстов на одно соединение;
  - при перебивании закрыть текущий контекст (`close_context`) и следующий ответ вести в новом `context_id`;
  - `flush` выталкивает буфер, пустой текст служит keep_alive.
  - Это ровно то, что нужно для barge-in.
- **v4 Turbo доступен только через Text-to-Dialogue WS** `wss://api.elevenlabs.io/v1/text-to-dialogue/stream-input` [перв.]:
  - модель должна начинаться с `eleven_v3` или `eleven_v4`; v4 Turbo говорит одним голосом;
  - без `flush` копит ~40 символов или 8 слов;
  - таймаут простоя фиксированный, 20 с, если не слать keep_alive;
  - сессии берутся из отдельного пула;
  - multi-context TTD поддерживает только v3, но не v4.
  - Значит, перебивание в v4 Turbo — это закрыть соединение и открыть новое, с лишним временем на рукопожатие [оценка].
- Вне агентов Flash v2.5 по умолчанию не нормализует числа. Нужно `apply_text_normalization=on` или просить мозг писать числа словами [перв.].
- **Задержка**: Flash ~75–100 мс, v4 Turbo ~100–150 мс (серверные медианы) [перв.]. По Coval у Flash в среднем 198 мс до первого аудио [3-я сторона, из прошлого отчёта].
- **Цена**: Flash, Turbo, v4 Turbo и v3 Conversational — **$0.04 за 1K символов**; v4, v3 и Multilingual v2 — $0.08 [перв.]. При 300–600 символах ответа в минуту это ≈ **$0.012–0.024/мин** [оценка]. Цену TTD-WS для v4 Turbo я считаю такой же, как у TTS [не проверено].

### C3. Сравнение с альтернативами из прошлого отчёта

| STT | Русский | Конец хода | Цена/мин |
|---|---|---|---|
| **Scribe v3 Live** | тир «Excellent» по русскому; −43% semantic WER к v2 RT, данные вендора | контекстный `turn_prediction`, VAD | **$0.0037** |
| Deepgram Flux multi | есть (ru среди 10 языков) | EndOfTurn и EagerEndOfTurn (можно спекулятивно запускать LLM) | $0.0078 |
| Soniox stt-rt-v6 | есть; по словам самого Soniox, точнее Scribe | семантический `<end>` | ~$0.002 |
| Yandex SpeechKit v3 | родной | серверный endpointing | ~0.16 ₽ за 15 с; на iOS нужен gRPC |

| TTS | Русский | Задержка | Цена |
|---|---|---|---|
| **ElevenLabs Flash v2.5** | есть; качество проверить | ~75–100 мс (Coval 198 мс) | $0.04/1K; multi-context есть |
| **ElevenLabs v4 Turbo** | есть, 90+ языков, звучит выразительнее | ~100–150 мс | $0.04/1K; только TTD WS, без multi-context |
| Cartesia Sonic-3.6 | есть | ~166 мс по замеру Vapi | ~$37–50 за 1M символов |
| Yandex SpeechKit v3 | родной; лучшие ударения [оценка] | не опубликовано | ~0.16 ₽ за 250 символов; gRPC |

Цифры по альтернативам взяты из `IOS_AI_CALL_CASCADE.md`, там же их источники.

**Вывод для B1.**
- Scribe v3 Live — хорошая замена Flux: вдвое дешевле, есть контекстный конец хода и большие словари терминов. Зато у Flux есть EagerEndOfTurn для раннего старта LLM.
- TTS от ElevenLabs остаётся главным кандидатом: Flash v2.5 с multi-context для перебиваний или v4 Turbo, если звук того стоит.
- **Каскад целиком на ElevenLabs** (Scribe v3 Live → мозг на плане → Flash v2.5 multi-context) стоит ≈ $0.004 + $0.012–0.024 ≈ **$0.016–0.028/мин** плюс план. Это один ключ и один счёт [оценка].

---

## D. iOS

1. **Фон и заблокированный экран.**
   - Текущий путь не зависит от провайдера, если провайдер работает через сырой WS: Back Tap → Shortcut → App Intent → Live Activity → `AICallAudio.start(inBackground:)` с `.mixWithOthers`. Для `ElevenAgentCall` и `ElevenRealtimeCall` здесь ничего не меняется [оценка].
   - С SDK и LiveKit иначе. LiveKit по умолчанию сам ставит `.playAndRecord` без `.mixWithOthers`, а активация несмешиваемой сессии из фона падает с ошибкой `'!int'` (`cannotInterruptOthers`). Это та же ошибка, из-за которой приложение уже добавило `.mixWithOthers` [перв. LiveKit + оценка].
   - Значит, понадобится `isAutomaticConfigurationEnabled = false` и своя настройка сессии. При этом два движка (ADM LiveKit и `AICallAudio`) одновременно держать нельзя, и `AICallAudio` для этого провайдера придётся отключить.
   - Официальных указаний LiveKit о старте комнаты из фона я не нашёл [не проверено].
2. **AVAudioSession**: в пути через SDK два владельца сессии конфликтуют; в пути через WS конфликта нет.
3. **Эхоподавление.**
   - В пути через WS остаётся VPIO в `AICallAudio`. На сервере эхо не вычитается, поэтому без VPIO агент на громкой связи будет перебивать сам себя.
   - Noisy environment detection в Agents доступна только на Enterprise [перв.].
   - Ложных перебиваний станет меньше с `interruption_ignore_terms` и `turn_eagerness: patient`.
4. **Риски WebRTC SDK.**
   - Плюсы: Opus и устойчивость к плохой сети.
   - Минусы: тяжёлый бинарь, новые зависимости, issue #144 (Wi-Fi), нет контроля над сессией, хуже видно, что происходит, в логах.
   - Для одного пользователя на LTE или Wi-Fi сырого WS достаточно, текущие провайдеры работают так же [оценка].
5. **iPhone XR** (A12, iOS 18): base64-PCM на 16–24 кГц и разбор JSON почти не нагружают процессор, а VPIO уже работает. WebRTC XR тоже потянет, но ADM и Opus добавят нагрузку на CPU и память [оценка].
   - Трафик WS: ~43 КБ/с вверх на 16 кГц и ~64 КБ/с вниз на 24 кГц, пока говорит агент. Это **~80–120 МБ за 30 минут**, примерно как у текущих провайдеров [оценка].
   - `ulaw_8000` снизит трафик, но звук станет хуже.
6. **Ping/pong**: на каждый `ping {event_id}` отвечать `pong`. В фоне `URLSessionWebSocketTask` живёт, пока активен аудиорежим, как и сейчас.
7. **Перебивание**: при `interruption{event_id}` вызывать `hooks.flush()` и отбрасывать `audio` с `event_id ≤ N`.
8. **Длительность**: `max_duration_seconds` агента должна быть не меньше 1800, это совпадает с 30-минутным лимитом приложения.

---

## E. Сравнение и рекомендация

| Вариант | Цена/мин (месяц при 900 мин) | Задержка: обычный ход / ход с заметками | Русский | Инструменты на телефоне | План ChatGPT | Новый Swift-код | Главные риски |
|---|---|---|---|---|---|---|---|
| **1. Гибрид GPT-Live (сейчас)** | $0.05 + план (**~$45**) | TTFA GPT-Live-1 ~1.24 с [3-я сторона] / 5–20 с, пока работает мозг | уже работает (S2S) | да | да | 0 | цена и лимиты GPT-Live; правила использования плана |
| **2. Агент ElevenLabs, инструменты заметок на телефоне** (client tools, сырой WS) | $0.08 + LLM ≈ **$0.09–0.15** (~$80–140) | ~1.3–1.8 с / ~2–4.5 с [3-я сторона + оценка] | Scribe v3 Live + v4 Turbo: сильно на бумаге, ударения не проверены | да | нет | `ElevenAgentCall: AICallProvider` ~200–250 строк + создание агента и инструментов через API ~100 строк | тексты заметок у ElevenLabs и вендора LLM; хранение по умолчанию; дешёвые LLM путаются в цепочках инструментов; настройка overrides в Security |
| **3. Агент ElevenLabs + мозг на плане через `ask_notes`** | ≈ **$0.085–0.09** + план (~$77–81) | ~1.3–1.8 с / 5–20 с с фразой и звуком | как в варианте 2 | да, через мозг | да | `ElevenAgentCall` + адаптер к `ChatGPTBrain` (~50 строк, логика есть в `GPTLiveCall`) | дороже GPT-Live при той же функции; LLM агента может не вызвать `ask_notes`; поведение при перебивании во время ожидания |
| **4. Eleven Realtime v1 Max, OpenAI-совместимый WS** | ≈ **$0.10** по оценке ElevenLabs, $0.12+ с длинным контекстом (~$90–110) | TTFA ~0.6 с [3-я сторона] / ~2–4 с [оценка] | заявлено 90+ языков, русский не проверен | да | можно через делегирующий инструмент, как в гибриде GPT-Live | `ElevenRealtimeCall` ~150 строк (клон `GrokCall`) + получение client secret | постепенная раскатка; модель вышла в октябре 2026; авторизация для нативных клиентов не описана; Mini без ZRM |
| **5. Каскад: Scribe v3 Live + мозг на плане + TTS ElevenLabs** | ≈ **$0.016–0.028** + план (~$15–25) | цель ~1.2–2 с / плюс 0.6–1.5 с на каждый раунд инструмента и заполнитель [оценка] | Scribe ru «Excellent»; Flash v2.5 средний, v4 Turbo лучше; проверить | да | да, целиком | самый большой объём: свой turn-taking, barge-in, стриминг фраз, два сокета (~600–900 строк) | лимиты плана на длинных звонках; задержка первого токена мозга; сложность |

### Рекомендация

1. **Переводить звонок целиком на ElevenLabs стоит только ради голоса и русской речи.** По цене и архитектуре текущий гибрид GPT-Live выгоднее: $0.05 против $0.08+ за минуту, а инструменты и мозг уже работают.
2. **Первый шаг — дешёвый эксперимент на 1–2 вечера** с одним новым `AICallProvider` без SDK:
   - если для аккаунта открыт Realtime, сделать **`ElevenRealtimeCall` (Max)** с теми же шестью инструментами. По сути это ещё один «Grok», и его можно сравнить на слух с GPT-Live и Grok;
   - иначе **`ElevenAgentCall` на сыром WS**: приватный агент, signed URL с телефона, те же client tools, `max_duration_seconds` 1800 и настройки приватности.
3. Если голос ElevenLabs **заметно** лучше, построить **вариант 3 (`ask_notes`)**: мозг и заметки остаются на плане и телефоне, а наружу уходят только выжимки.
4. **Для экономии** в каскаде B1 заменить Flux на **Scribe v3 Live** и оставить TTS ElevenLabs: Flash v2.5 с multi-context ради перебиваний или v4 Turbo через TTD, если звук стоит потери multi-context.
5. **Swift SDK (LiveKit) не брать.** Он ломает модель «приложение само владеет звуком» и старт звонка из фона.

### Что проверить на телефоне в первую очередь

1. **Доступ.**
   - Для Agents: `GET /v1/convai/conversation/get-signed-url` с телефона и подключение по WS.
   - Для Realtime: `POST /v1/convai/realtime/client_secrets` и подключение из `URLSessionWebSocketTask` двумя способами — через subprotocol и через Bearer.
   - Проверить, не возвращается ли «Realtime models are not available for this workspace».
2. **Старт из фона на заблокированном экране** (Back Tap) с текущим `AICallAudio`, 10 повторов подряд.
3. **Русский на слух**: v4 Turbo против Flash v2.5 на фразах с числами, датами, именами из заметок и трудными ударениями; 2–3 голоса.
4. **Распознавание**: Scribe v3 Live с `asr.keywords` (имена, проекты) на быстрой разговорной речи.
5. **Turn-taking**: паузы с «эээ», реплики «ага» во время ответа агента, ложные перебивания от эха на громкой связи, разные `turn_eagerness` и `turn_timeout`.
6. **Задержка**: логировать время от `user_transcript` до первого `audio`. Отдельно замерить ход с цепочкой `search_notes → read_note` и ход с `ask_notes` (5–20 с) вместе с `pre_tool_speech` и звуком.
7. **Перебивание во время ожидания инструмента и таймаут инструмента**: что при этом слышит пользователь и что попадает в транскрипт.
8. **Звонок на 30 минут**: `max_duration_seconds`, ping/pong, переключение Wi-Fi ↔ LTE, трафик и расход батареи на XR.
9. **Биллинг**: сколько минут и LLM списали за 30-минутный звонок с паузами (работает ли скидка за тишину дольше 10 с).
10. **Приватность**: после звонка вызвать `DELETE /v1/convai/conversations/{id}` и убедиться, что в истории пусто; выключить Data use в аккаунте.

---

## Что не удалось проверить

- Точная семантика `execution_mode: async` для client tools и судьба ожидающего вызова, если пользователь перебил агента.
- Работает ли soft timeout во время ожидания client tool.
- Есть ли предел размера `client_tool_result`.
- Принимает ли `/v1/convai/realtime` client secret в заголовке `Authorization: Bearer` от нативного клиента; какие поля `session.update` поддерживаются.
- Качество русского у v4 Turbo, Flash v2.5 и Eleven Realtime (ударения, числа, имена): независимых тестов нет.
- Задержка полного хода с client tool у Agents и задержка Scribe v3 Live: независимых замеров нет.
- Доступен ли ZRM на самостоятельных тарифах; какой на самом деле срок хранения по умолчанию (2 года по документации или без лимита по OpenAPI).
- Цены LLM в Agents для Gemini 3.x Flash, GPT-6 Luna и Sonnet 5.5; передаётся ли скидка за кешированные токены.
- Как тарифицируется ожидание инструмента со звуком (считается ли тишиной); стоимость Text-to-Dialogue WS для v4 Turbo.
- Устройство Eleven Realtime: каскад (The New Stack) или единая сеть (ORCA).

---

## Источники

**Официальные материалы ElevenLabs** (прочитаны 2026-12-05, если не указано иное):
- Client tools — https://elevenlabs.io/docs/eleven-agents/customization/tools/client-tools
- Tool call sounds — https://elevenlabs.io/docs/eleven-agents/customization/tools/tool-configuration/tool-call-sounds
- Client events — https://elevenlabs.io/docs/eleven-agents/customization/events/client-events
- Client-to-server events — https://elevenlabs.io/docs/eleven-agents/customization/events/client-to-server-events
- AsyncAPI ElevenAgents — https://elevenlabs.io/docs/asyncapi/elevenagents.json
- OpenAPI (схемы инструментов, агента, приватности, ключей) — https://elevenlabs.io/docs/openapi/api-reference.json и https://elevenlabs.io/docs/openapi/api-reference-2.json
- Conversation flow — https://elevenlabs.io/docs/eleven-agents/customization/conversation-flow
- Overrides — https://elevenlabs.io/docs/eleven-agents/customization/personalization/overrides
- Dynamic variables — https://elevenlabs.io/docs/eleven-agents/customization/personalization/dynamic-variables
- Authentication — https://elevenlabs.io/docs/eleven-agents/customization/authentication
- Get signed URL — https://elevenlabs.io/docs/eleven-agents/api-reference/conversations/get-signed-url
- Get WebRTC token — https://elevenlabs.io/docs/eleven-agents/api-reference/conversations/get-webrtc-token
- Create agent — https://elevenlabs.io/docs/eleven-agents/api-reference/agents/create
- LLM — https://elevenlabs.io/docs/eleven-agents/customization/llm
- LLM cascading — https://elevenlabs.io/docs/eleven-agents/customization/llm/llm-cascading
- Optimizing LLM costs — https://elevenlabs.io/docs/eleven-agents/customization/llm/optimizing-costs
- Custom LLM — https://elevenlabs.io/docs/eleven-agents/customization/llm/custom-llm
- Realtime models — https://elevenlabs.io/docs/eleven-agents/customization/realtime-models
- OpenAI Realtime compatibility — https://elevenlabs.io/docs/eleven-agents/guides/openai-realtime-compatibility
- Create client secret — https://elevenlabs.io/docs/eleven-agents/api-reference/conversations/create-client-secret
- Eleven Realtime — https://elevenlabs.io/docs/overview/capabilities/eleven-realtime
- Speech Engine — https://elevenlabs.io/docs/overview/capabilities/speech-engine и https://elevenlabs.io/docs/eleven-api/guides/cookbooks/speech-engine
- Language — https://elevenlabs.io/docs/eleven-agents/customization/voice/customization/language
- Language detection — https://elevenlabs.io/docs/eleven-agents/customization/tools/system-tools/language-detection
- Knowledge base и RAG — https://elevenlabs.io/docs/eleven-agents/customization/knowledge-base и https://elevenlabs.io/docs/eleven-agents/customization/knowledge-base/rag
- Privacy, Retention, Audio saving, ZRM, History redaction — https://elevenlabs.io/docs/eleven-agents/customization/privacy , …/privacy/retention , …/privacy/audio-saving , …/privacy/zrm , …/privacy/conversation-history-redaction
- Zero retention mode в API — https://elevenlabs.io/docs/eleven-api/resources/zero-retention-mode
- Disclosure requirement — https://elevenlabs.io/docs/eleven-agents/legal/disclosure-requirement
- Help center: «How much does ElevenAgents cost?», «Which languages can I use with ElevenAgents?», «How many ElevenAgents requests can I make…» — https://elevenlabs.io/docs/help-center/product/eleven-agents/llms.txt (раздел)
- Help center: «Is my data used to improve ElevenLabs AI models?» — https://elevenlabs.io/docs/help-center/legal/is-my-data-used-to-improve-eleven-labs-ai-models.md
- Прайс Agents — https://elevenlabs.io/pricing/agents
- Прайс API (TTS, STT, Realtime v1 с токенами и включёнными минутами) — https://elevenlabs.io/pricing/api
- Models — https://elevenlabs.io/docs/overview/models
- Latency (обновлено 2026-10-29) — https://elevenlabs.io/docs/eleven-api/concepts/latency
- Realtime STT: commit strategies, event reference, client-side streaming — https://elevenlabs.io/docs/eleven-api/guides/how-to/speech-to-text/realtime/transcripts-and-commit-strategies , …/event-reference , …/client-side-streaming
- Multi-context WebSocket — https://elevenlabs.io/docs/eleven-api/guides/how-to/websockets/multi-context-web-socket
- TTS vs TTD WebSockets, Realtime TTD — https://elevenlabs.io/docs/eleven-api/guides/how-to/websockets/tts-vs-ttd-websockets , …/realtime-tdd
- Блог «Introducing Scribe v3 and v3 Live» (2026-11-10, обновлён 2026-11-30) — https://elevenlabs.io/blog/scribe-v3
- Блог «Eleven v4» (2026-09-28, обновлён 2026-11-23) — https://elevenlabs.io/blog/eleven-v4
- Russian Speech to Text — https://elevenlabs.io/speech-to-text/russian
- Changelog (еженедельные записи 2026-05 … 2026-12-02: `enable_parallel_tool_calls`, `response_timeout_secs: -1`, `tool_call_sound: "off"`, Scribe v3 Live по умолчанию и др.) — https://elevenlabs.io/docs/changelog

**SDK и репозитории:**
- ElevenLabs Swift SDK, README, `Package.swift`, релизы (v4.0.0 от 2026-11-18, v3.4.0 от 2026-09-29), issues #144 (2025-12-13), #134, #15 — https://github.com/elevenlabs/elevenlabs-swift-sdk
- LiveKit Swift SDK, `Docs/audio.md`, релиз 2.20.1 (2026-11-25) — https://github.com/livekit/client-sdk-swift

**Третьи стороны:**
- ORCA Router, «Eleven Realtime v1 Max vs GPT-Live-1» (2026-10-21) — https://www.orcarouter.ai/blog/eleven-realtime-max-vs-gpt-live-1
- ORCA Router, «Eleven Realtime Max and Mini» (2026-10-21) — https://www.orcarouter.ai/blog/eleven-realtime-max-and-mini-speech-to-speech
- The New Stack, «ElevenLabs wants to run your voice agent» (2026-10-20) — https://thenewstack.io/elevenlabs-voice-agent-tradeoffs/
- The Decoder, о выходе Eleven Realtime (2026-10-20) — https://the-decoder.com/elevenlabs-releases-two-new-speech-to-speech-models-designed-for-real-time-ai-conversations/
- Artificial Analysis, Speech to Speech leaderboard (октябрь 2026) — https://artificialanalysis.ai/speech-to-speech
- Stork.AI, «ElevenLabs Agents Pricing 2026» (2026-11-11, цены сверены 2026-11-10) — https://www.stork.ai/blog/elevenlabs-agents-pricing-2026
- Telnyx, «Voice AI Latency Benchmarks: 6 Platforms Compared (2026)» (сводка Openbenchmarks с звонками до 2026-08-01 и Cekura v1 от 2026-09-29; автор — конкурент) — https://telnyx.com/resources/voice-ai-agents-compared-latency
- Openbenchmarks voice-agent-latency — https://github.com/openbenchmarks-labs/voice-agent-latency
- Cekura voice agent benchmarks — https://benchmarks.cekura.ai/voice-agent-workflows
- Soniox vs ElevenLabs (Russian), страница конкурента (обновлена июнь/октябрь 2026) — https://soniox.com/compare-stt/soniox-vs-elevenlabs/russian
- Хабр, обзор нейросетей для озвучки (2026-04-03) — https://habr.com/ru/companies/tehrevizor/articles/1018962/
- Цены Gemini 3.5 Flash-Lite (агрегаторы, релиз 2026-07-21) — https://artificialanalysis.ai/models/gemini-3-5-flash-lite , https://llm-stats.com/models/gemini-3.5-flash-lite
- GPT-5.4 mini и nano, страницы моделей OpenAI — https://developers.openai.com/api/docs/models/gpt-5.4-mini , https://developers.openai.com/api/docs/models/gpt-5.4-nano

**Репозиторий проекта** (только чтение, ветка `feat/ios-ai-call`): `docs/IOS_AI_CALL.md`, `docs/IOS_AI_CALL_CASCADE.md`, `apps/ios/Sources/TypeApp/AICallProviders.swift`, `AICallAudio.swift`, `AICallBrain.swift`, `AICallNotes.swift`.
