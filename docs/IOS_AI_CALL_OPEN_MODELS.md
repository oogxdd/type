# Голосовые модели с открытыми весами для «звонка» с iPhone (русский язык, tools, hosted API) — состояние на 2026-12-05

Задача: Back Tap на заблокированном iPhone запускает голосовой «звонок» с ИИ. Разговор на русском, у модели есть tools (поиск по заметкам, чтение заметки, недельные и месячные обзоры, профиль). Клиент на Swift, соединение по WebSocket, ключ хранится на устройстве. Ориентиры для сравнения: GPT-Live-1.1 ($0.05/мин) и Grok Voice.

## Коротко

**Готовой замены GPT-Live с открытыми весами нет.** Мы искали hosted-модель, которая сразу (а) native speech-to-speech и full duplex, (б) говорит по-русски, (в) поддерживает function calling в realtime API. Такой модели нет. Все открытые full-duplex модели с tools работают только на английском и только на своих GPU (NVIDIA Nemotron VoiceChat, PersonaPlex, Moshi, Raon). Сильные hosted-модели с русским и tools (Qwen3.5/3.8-Omni Realtime, Qwen-Audio 3.x Realtime, StepAudio 3) закрыты.

### Рейтинг для этого сценария

1. **Ultravox Realtime (теперь принадлежит Inworld), модель `ultravox-v0.7`, веса открыты (MIT).** На сегодня это единственный практичный вариант. Модель слушает речь напрямую, без ASR, и генерирует текст. Голос синтезирует отдельный проприетарный TTS (Inworld, ElevenLabs, Cartesia и др.), поэтому это не native S2S и не full duplex: обычные ходы по очереди с VAD и перебиванием. Что есть:
   - русский язык в официальном списке из 26 языков;
   - **client tools**: tool исполняет само приложение, что удобно для заметок на устройстве;
   - Swift SDK (WebRTC через LiveKit), также есть режим `serverWebSocket`;
   - цена $0.05/мин, как у GPT-Live.

   Протокол свой, не совместим с OpenAI Realtime, клиент придётся писать отдельно. Есть риск вендора: Inworld купил Ultravox 30.09–01.10.2026.
2. **Qwen3-Omni-30B-A3B-Instruct (Apache 2.0) на своём арендованном GPU через vLLM-Omni.** Единственный вариант, где сходятся настоящий native S2S (Thinker–Talker), **русский на входе и выходе** и function calling, причём по **OpenAI-Realtime-совместимому** `/v1/realtime`: можно переиспользовать клиентский код GPT-Live и Grok. Минусы:
   - нужно держать свой GPU (cold start на serverless длится минуты, для Back Tap это плохо);
   - режим turn-based, а не duplex;
   - рассуждает слабо: Big Bench Audio около 57–59% против около 90% у GPT-Live;
   - поддержка tools в realtime-пути совсем свежая.

   Годится как эксперимент, а не как основной путь.
3. **Хостинг Qwen3-Omni у Alibaba (`qwen3-omni-flash-realtime`) не подходит.** Русский там есть, WebSocket есть, но **function calling для Qwen3-Omni realtime не поддерживается**. Кроме того, текущий snapshot (2025-12-01) отдаётся только через API.

Остальное в «наблюдение». Ни один из этих вариантов сейчас не проходит одновременно по русскому языку, tools и hosted API:
- NVIDIA Nemotron VoiceChat: появится смысл, если выйдет мультиязычная версия;
- Haru-4B: если выйдет instruct-версия;
- Salesforce SOV-Omni-1-Mini: если кто-то начнёт её хостить;
- StepFun: если в realtime появится русский.

Вывод для продукта: если открытые веса — принцип, берите Ultravox и договоритесь, что «open» относится к понимающей модели, а не к голосу. Если важнее качество разговора на русском с tools, GPT-Live и Grok сильнее. Ближайшая сильная закрытая альтернатива — Alibaba Qwen-Audio 3.1 / Qwen3.8-Omni Realtime: русский, tools, WebSocket, но веса закрыты.

## Сравнительная таблица

| Модель | Что это | Лицензия / дата | Где hosted, endpoint | Tools в hosted API | Русский | Качество и латентность (источник) | Пригодность для iPhone по WS |
|---|---|---|---|---|---|---|---|
| **Ultravox v0.7** (GLM-4.6 + Whisper-v3-turbo encoder) | Речь на входе сразу в LLM, на выходе текст, голос делает внешний TTS. Ходы по очереди, барж-ин | MIT; v0.7 вышла 12.2025, по умолчанию с 22.12.2025 | ultravox.ai (Inworld): REST create-call, дальше WebRTC (Swift SDK на LiveKit) или `serverWebSocket`. Протокол свой | **Да**: server tools (HTTP) и **client tools** | **Да** (26 языков; CoVoST2 ru→en BLEU 50.3 в model card) | BBA 91.8 (97.0 с reasoning), самоотчёт. AIEWF (опубликовано вендором): медиана 0.864 с, tools 293/300. В AA S2S не входит | **Высокая.** Ключ `X-API-Key` на устройстве создаёт звонок. Для mobile рекомендуют SDK, а не WS |
| **Qwen3-Omni-30B-A3B-Instruct** (self-host, vLLM-Omni) | Native S2S (Thinker–Talker), стриминг. В vLLM-Omni режим turn-based с server/semantic VAD | Apache 2.0; 22.09.2025 | Только свой GPU: vLLM-Omni `/v1/realtime`, подмножество OpenAI Realtime GA, PCM16 24 kHz. Hosted-провайдеров с realtime не нашёл | **Да**, в vLLM-Omni (`--enable-auto-tool-choice --tool-call-parser hermes`), фича свежая | **Да**: вход и выход (выход 10 языков, ru среди них; WER русского TTS 3.99 в tech report) | Первый пакет теоретически 234 мс (paper). Hosted Qwen3-Omni Flash/Realtime в AA: BBA 58.7/56.8, TTFA 0.88 с у Realtime | Средняя: протокол как у OpenAI, но нужен свой сервер на GPU ≥80 GB |
| **Qwen3-Omni Flash Realtime** (Alibaba Model Studio) | Native S2S, WebSocket/WebRTC | API-модель, родственная открытой; snapshot 2025-12-01 только через API | `wss://…maas.aliyuncs.com/api-ws/v1/realtime`, Bearer-ключ | **Нет** (по таблице QwenCloud) | Да | AA: BBA 56.8, TTFA 0.88 с | Технически легко, но без tools задача не решается |
| **NVIDIA NemotronLabs VoiceChat 11B** | Full-duplex S2S, отдельный поток под tool calls | OpenMDW-1.1; карточка от 03.08.2026, paper 18.09.2026 | Только self-host: NVIDIA-контейнер (vLLM/Triton) с WebSocket, тест на H100. Nemotron 3 VoiceChat 12B — early access на build.nvidia.com и у Crusoe (REST, цена через sales) | Да (в self-host) | **Нет**, только английский | Turn-taking около 450 мс. FDB v3: выбор tool 82.5%, аргументы 42.2%, pass@1 33%. AA: BBA 27.0 | Низкая: нет русского и нет hosted |
| **NVIDIA PersonaPlex-7B** (на базе Moshi) | Full-duplex S2S, персоны | NVIDIA Open Model License; начало 2026 | Только self-host (плагин LiveKit к своему серверу) | Нет | Нет (en) | AA: FDB 91.0, BBA 19.1 | Нет |
| **Kyutai Moshi** (+ MoshiRAG, 04.2026) | Full-duplex S2S | CC-BY 4.0; 2024 | Нет hosted (у fal есть пример self-deploy на H100) | Нет | Нет | AA: FDB 61.0, BBA 4.4 | Нет |
| **StepFun Step-Audio 2 mini / R1.1 / R1.5** | S2S или аудио-reasoning | Apache 2.0 (2 mini 29.08.2025; R1.1 14.01.2026) | Realtime на `api.stepfun.ai` есть только для **закрытых** stepaudio-2.5/3, языки zh/en. На китайском `api.stepfun.com` realtime есть и для step-audio-2(-mini). R1.1 доступна только через chat completions | Да (в realtime) | **Нет** (realtime: только китайский и английский) | AA: Step-Audio R1.1 BBA 97.6; StepAudio 3 Realtime BBA 99.7, но TTFA 8.8 с | Нет из-за языка |
| **Salesforce SOV-Omni-1-Mini** (31B, Gemma-4) | Речь на входе, на выходе текст, плюс tools. TTS свой | Apache 2.0; 03.12.2026 | Нет hosted (свой H100/H200) | Да (в модели) | Не заявлен | BBA 97.0; τ-Voice 44.9 | Пока нет |
| **Haru-4B** (higurashi) | Full-duplex S2S, базовая модель | Apache 2.0; 12–13.11.2026 | Нет hosted | Нет | Заявлен | Независимых замеров нет | Нет |
| **MiniCPM-o 4.5** | Full-duplex omni | Apache 2.0; 02.2026 | Есть свой API (с 17.05.2026), не проверял | — | Нет (речь только en/zh) | — | Нет |
| **Liquid LFM2.5-Audio / LFM3-Audio-2B** | Мелкие S2S с чередованием текста и речи | LFM Open License | console.liquid.ai | LFM3: да | Нет (в списке LFM3 из 18 языков русского нет; voice chat только en) | LFM3 VoiceBench 73.1 | Нет |
| **Kimi-Audio, GLM-4-Voice, Fun-Audio-Chat-8B, Ming-3.0-audio-flash** | S2S или audio-LLM | Открытые (MIT/Apache 2.0 и т. п.) | Hosted realtime на открытых весах нет. GLM-Realtime и Qwen-Audio realtime закрыты | Fun-Audio-Chat и Ming: в модели | Нет (в основном zh/en) | Ming: BBA 99.8 (AA), но 4×80 GB | Нет |
| **Mistral Voxtral Small/Mini (2025)** | Только речь на входе, на выходе текст, function calling из голоса | Apache 2.0; 15.07.2025 | Mistral API (chat, не realtime) | Да | В заявленном списке нет | — | Нет (не S2S) |
| *Для сравнения, закрытые:* Qwen-Audio 3.1 / Qwen3.8-Omni Realtime (Alibaba) | Realtime S2S | Закрытые | WebSocket/WebRTC/AOQ, Singapore | Да | Да (у Qwen-Audio 3.x) | AA: Qwen Audio 3.0 RT Plus, индекс 75.7, BBA 99.2, FDB 98.4 | Высокая, но веса закрыты |
| *Для сравнения:* GPT-Live-1 (OpenAI) | Full-duplex S2S | Закрытая | — | Да | Да | AA: индекс 83.3 (Astra medium), BBA 90.1, FDB 94.9, τ-Voice 74.5 | Уже в плане |

AA = Artificial Analysis Speech-to-Speech leaderboard (страница на 2026-12-05; цифры получены через автоматическую выжимку страницы, перед использованием сверить вручную). BBA = Big Bench Audio, FDB = Full-Duplex-Bench.

## Подробности по главным кандидатам

### 1. Ultravox Realtime (Inworld)
- **Что это.** Speech-LLM: аудио-энкодер Whisper large-v3-turbo «вклеивается» в LLM. В v0.7 это GLM-4.6, веса `fixie-ai/ultravox-v0_7-glm-4_6` под MIT. На выходе только текст, голос даёт TTS платформы: ElevenLabs, Cartesia, LMNT, Google, Inworld, Respeecher или generic. Поэтому это не S2S и не full duplex. Ходы с VAD (UltraVAD) и перебиванием.
- **Hosted API.** `POST /api/calls` с заголовком `X-API-Key`, в ответ приходит `joinUrl`. Medium по умолчанию `webRtc`, для него нужен клиентский SDK. Swift-пакет `ultravox-client-sdk-ios` (0.0.x) работает на LiveKit/WebRTC. Есть `serverWebSocket`: PCM s16le, обязателен `inputSampleRate`. В документации он описан как «не рекомендуется для браузеров и mobile», но с iPhone через `URLSessionWebSocketTask` технически работает.
- **Tools.** Server tools (HTTP) и **client tools** (`temporaryTool` с `client: {}`; сообщения `ClientToolInvocation` и `ClientToolResult` есть и в WebSocket, и в SDK). Для заметок на устройстве это идеально: сервер к заметкам не нужен.
- **Русский.** Есть в официальном списке из 26 языков. `languageHint: "ru"` подсказывает и распознаванию, и синтезу. В model card CoVoST2 ru→en BLEU 50.3. Русский голос можно взять у Inworld (ru в Tier 1) или ElevenLabs через `externalVoice`, для этого нужен свой ключ провайдера. Встроенные русские голоса Ultravox я не проверял: смотрите List Voices API.
- **Цена и лимиты.** Pay-as-you-go: 30 бесплатных минут, дальше $0.05/мин, до 5 одновременных звонков. `maxDuration` по умолчанию 3600 с, `joinTimeout` 30 с.
- **Качество.** BBA 91.8 без reasoning и 97.0 с ним, VoiceBench 87.05 и 90.75: всё это самоотчёт. В AIEWF-eval, опубликованном Ultravox, медиана ответа 0.864 с, максимум 1.888 с, успешных tools 293/300; источник вендорский. В AA модели нет.
- **Риски.** Inworld купил Ultravox (анонс 30.09–01.10.2026). Платформа продолжает работать, встроенные голоса перевели на Inworld TTS-2. Протокол не OpenAI-совместимый.

### 2. Qwen3-Omni-30B-A3B на своём GPU (vLLM-Omni)
- **Модель.** Apache 2.0. Речь на входе на 19 языках, на выходе на 10, **русский в обоих списках**. В tech report на мультиязычном TTS-наборе MiniMax для русского WER 3.986 (ElevenLabs 3.878), сходство голоса 0.759. Теоретическая задержка первого пакета 234 мс при одном потоке; при 4–6 потоках вырастает до 0.7–1.2 с. BFCL-v3 65.0.
- **Сервер.** vLLM-Omni `/v1/realtime` (`duplex=0`) реализует подмножество OpenAI Realtime GA: потоковое аудио, `server_vad` и `semantic_vad`, ответ текстом и аудио, **function calling**. Ограничения:
  - только Qwen3-Omni;
  - только PCM16 24 kHz;
  - нет транскрипции входа;
  - нет remote MCP;
  - уже отправленное аудио нельзя отозвать, когда модель решила вызвать tool.

  Ещё в 07.2026 в issue #5522 tools в realtime не было, а ранний PR #3344 закрыли без merge (в ревью упоминали порчу не-ASCII аргументов tools, а это касается русского). Проверяйте конкретную версию.
- **Железо.** В примерах 1–3 GPU по 80 GB (A100/H100). Для «звонка по Back Tap» нужен всегда тёплый инстанс, это ориентировочно $2–4/ч за 80 GB GPU (оценка, в этом исследовании не проверялась). Serverless с остановкой в ноль даёт cold start в минуты.
- **Качество.** Hosted Qwen3 Omni Realtime в AA: BBA 56.8. То есть на заметно лёгкой модели tools по заметкам будут работать хуже, чем у GPT-Live.
- **Hosted у Alibaba.** `qwen3-omni-flash-realtime` есть в Singapore, работает по WebSocket с Bearer-ключом, но в таблице QwenCloud function calling у него **не поддерживается**. У `qwen3-omni-flash` (chat) в Singapore tools тоже нет; цена audio in $3.81 и audio out $15.11 за 1M токенов. Novita хостит Qwen3-Omni-30B-A3B как chat completions с аудиовыходом (цена около $0.25/$0.97 за 1M токенов по агрегатору), но это HTTP, а не realtime.

### 3. Остальные (почему не подходят)
- **NVIDIA NemotronLabs VoiceChat 11B.** Первая открытая full-duplex модель с tool calling: отдельный канал для `<TOOLCALL>`, «on-hold» фразы на время вызова. Но только английский, системный промпт и ответы tools только в ASCII, только self-host на H100-классе. Nemotron 3 VoiceChat 12B выдаётся по evaluation-лицензии в early access; у Crusoe есть serverless (REST, цена по договорённости).
- **PersonaPlex, Moshi, Raon-SpeechChat-9B.** Только английский, только self-host, без tools. У Moshi и PersonaPlex отличный turn-taking и слабые «мозги» (AA BBA 4–19%).
- **StepFun.** Открытые веса (Step-Audio 2 mini, R1.1, R1.5) есть, но международный realtime поддерживает только закрытые stepaudio-2.5/3 и только китайский и английский. StepAudio 3 Realtime стоит $0.125/мин. Сессия на китайской платформе ограничена 30 минутами.
- **Haru-4B.** Русский заявлен, full duplex, Apache 2.0, но это базовая модель без instruct и tools, хостинга нет.
- **SOV-Omni-1-Mini.** Сильные BBA и τ-Voice, tools есть, но речь на входе и текст на выходе, хостинга нет, русский не заявлен. Это потенциальный «self-hosted Ultravox».
- **Mistral.** Voxtral 2025 открыт, но это только речь на входе, русского в списке нет. Voxtral 3 (20.10.2026) под Premier-лицензией, voice agent API — **каскад** (Realtime Transcribe 3, затем Mistral Small 4, затем Voxtral TTS) по WebRTC/SIP, $0.04/мин, русский поддерживает. Это не открытые веса и не native.
- **Meta.** Открытой S2S в 2026 нет. Muse Voice Transcribe (09.2026) закрыта, Spirit LM (2024) только для некоммерческого использования. **Sesame CSM-1B** — только TTS.
- **Платформы.**
  - Together: realtime STT и TTS по WebSocket (каскад).
  - Fireworks: только streaming ASR.
  - Baseten: Realtime Voice в private preview, каскад; native S2S у них в «future work».
  - fal: пример self-deploy Moshi.
  - Crusoe: Nemotron 3 VoiceChat.
  - Hugging Face Inference Providers: ни одну из этих моделей не обслуживают.

  У OpenRouter, Groq, Cerebras, DeepInfra, Modal и Replicate realtime-S2S на открытых весах я не нашёл. Это отсутствие свидетельств, а не доказательство.
- **Каскады («не то, что нужно»).** Kyutai Unmute (en/fr), HF `speech-to-speech` (OpenAI-Realtime-совместимый каскад из открытых компонентов), Mistral Voxtral 3 voice agent. Для русского каскад GigaAM-v4 (ASR от Сбера, открыт), затем LLM, затем TTS тоже возможен, но это ровно то, чего хотели избежать.

## Практические заметки для iOS
- У Ultravox и у self-hosted Qwen протоколы разные. Абстракцию `VoiceProvider` лучше спроектировать заранее. Для Qwen через vLLM-Omni можно взять OpenAI-Realtime клиент от GPT-Live, но на подмножестве: PCM16 24 kHz, без input transcription.
- Ключ на устройстве. У Ultravox `X-API-Key` нужен только для создания звонка, дальше используется краткоживущий `joinUrl`. У Alibaba Bearer-ключ передаётся в заголовке WebSocket (`URLSessionWebSocketTask` это позволяет). У self-hosted сервера авторизация ваша.
- Client tools у Ultravox позволяют вообще не выносить заметки на сервер. В варианте с vLLM-Omni tools тоже исполняет клиент по OpenAI-событиям.

## Sources
- NemotronLabs VoiceChat paper: https://arxiv.org/abs/2609.21967v1
- NemotronLabs VoiceChat 11B model card: https://huggingface.co/nvidia/NVIDIA-NemotronLabs-VoiceChat-11B
- Nemotron 3 VoiceChat early access: https://developer.nvidia.com/nemotron-voicechat-early-access ; https://build.nvidia.com/nvidia/nemotron-voicechat
- Crusoe Nemotron 3 VoiceChat: https://www.crusoe.ai/models/nemotron-3-voicechat
- AA, Nemotron 3 VoiceChat: https://artificialanalysis.ai/articles/nemotron-3-voicechat-leader-speech-pareto
- AA S2S leaderboard: https://artificialanalysis.ai/speech-to-speech
- AA S2S Index announcement: https://artificialanalysis.ai/articles/announcing-the-artificial-analysis-speech-to-speech-index
- Qwen3-Omni model card: https://huggingface.co/Qwen/Qwen3-Omni-30B-A3B-Instruct
- Qwen3-Omni GitHub: https://github.com/QwenLM/Qwen3-Omni
- Qwen3-Omni technical report: https://arxiv.org/html/2509.17765v1
- Alibaba Model Studio, Qwen-Omni-Realtime: https://www.alibabacloud.com/help/en/model-studio/realtime
- QwenCloud S2S models (таблица function calling): https://docs.qwencloud.com/developer-guides/speech/s2s-models
- Alibaba qwen3-omni-flash (цены, tools): https://www.alibabacloud.com/help/en/model-studio/qwen3-omni-flash
- Alibaba Qwen-Audio realtime (языки, tools, лимиты): https://www.alibabacloud.com/help/model-studio/fun-audiochat-realtime
- Qwen3.5-Omni closed: https://winbuzzer.com/2026/03/31/alibaba-qwen35-omni-closed-source-multimodal-ai-xcxwbn/ ; https://www.aipotluck.org/product/qwen-omni
- Qwen3.8-Omni (API-only): https://www.marktechpost.com/2026/09/18/alibaba-qwen-releases-qwen3-8-omni-flash/ ; https://efsora.com/insights/qwen3-8-omni-flash-and-the-gap-between-open-weights-and-hosted-capabilities
- vLLM-Omni Realtime (OpenAI-compatible, tools): https://docs.vllm.ai/projects/vllm-omni/en/latest/serving/realtime_openai_duplex_api/
- vLLM-Omni PR #3344: https://github.com/vllm-project/vllm-omni/pull/3344 ; issue #5522: https://goodfirstissue.org/vllm-project/vllm-omni/issues/5522
- vLLM Qwen3-Omni serving blog: https://vllm.ai/blog/2026-07-01-qwen3-omni-optimization
- Novita Qwen3-Omni (цена по агрегатору): https://www.getmaxim.ai/bifrost/llm-cost-calculator/provider/novita/model/qwen3-omni-30b-a3b-instruct
- Ultravox overview (26 языков): https://docs.ultravox.ai/overview
- Ultravox How it works: https://docs.ultravox.ai/gettingstarted/how-ultravox-works
- Ultravox Create Call API: https://docs.ultravox.ai/api-reference/calls/calls-post
- Ultravox WebSocket integration: https://docs.ultravox.ai/apps/websockets ; data messages: https://docs.ultravox.ai/apps/datamessages
- Ultravox SDKs: https://docs.ultravox.ai/essentials/sdk ; iOS SDK: https://swiftpackageindex.com/fixie-ai/ultravox-client-sdk-ios
- Ultravox pricing: https://www.ultravox.ai/pricing
- Ultravox changelog (v0.7): https://docs.ultravox.ai/changelog/news
- Ultravox v0.7 model card: https://huggingface.co/fixie-ai/ultravox-v0_7-glm-4_6
- Ultravox AIEWF eval (вендорский): https://www.ultravox.ai/blog/why-speech-to-speech-is-the-future-for-ai-voice-agents-unpacking-the-aiewf-eval
- Inworld купил Ultravox: https://inworld.ai/blog/inworld-acquires-ultravox ; https://www.geekwire.com/2026/seattle-voice-ai-startup-ultravox-formerly-known-as-fixie-acquired-by-inworld/
- Inworld TTS, языки: https://docs.inworld.ai/tts/capabilities/multilingual
- StepFun realtime (CN): https://platform.stepfun.com/docs/zh/guides/developer/realtime ; https://platform.stepfun.com/docs/zh/api-reference/realtime/chat
- StepFun realtime (EN): https://platform.stepfun.ai/docs/en/api-reference/realtime/chat ; модели: https://platform.stepfun.ai/docs/en/guides/models/realtime ; цены: https://platform.stepfun.ai/docs/en/pricing/details
- Step-Audio R1.1: https://huggingface.co/stepfun-ai/Step-Audio-R1.1 ; GitHub Step-Audio: https://github.com/stepfun-ai/Step-Audio
- Salesforce SOV-Omni-1-Mini: https://huggingface.co/blog/salesforce-sovereign-intelligence/sov-omni-1-mini
- PersonaPlex: https://huggingface.co/nvidia/personaplex-7b-v1 ; https://research.nvidia.com/labs/adlr/personaplex
- Kyutai MoshiRAG: https://kyutai.org/blog/2026-04-30-moshi-rag/
- Raon-SpeechChat: https://huggingface.co/KRAFTON/Raon-SpeechChat-9B
- Haru-4B: https://www.higurashi.ai/haru4b/ ; https://www.mindstudio.ai/blog/haru-4b-open-voice-model
- MiniCPM-o 4.5: https://huggingface.co/openbmb/MiniCPM-o-4_5
- LFM3-Audio-2B: https://huggingface.co/LiquidAI/LFM3-Audio-2B ; LFM2.5-Audio: https://huggingface.co/LiquidAI/LFM2.5-Audio-1.5B
- Ming-3.0-audio-flash: https://huggingface.co/inclusionAI/Ming-3.0-audio-flash
- Fun-Audio-Chat: https://raw.githubusercontent.com/FunAudioLLM/Fun-Audio-Chat/main/README.md
- Kimi-Audio: https://www.github.com/MoonshotAI/Kimi-Audio
- Boson Higgs Realtime (закрыта): https://audioxpress.com/news/boson-ai-previews-higgs-realtime-duplex-for-conversational-voice-and-video-agents
- Mistral Voxtral (2025): https://mistral.ai/news/voxtral/ ; Voxtral 3: https://mistral.ai/news/voxtral-3/
- Meta Muse Voice Transcribe (закрыта): https://thenewstack.io/meta-muse-voice-transcribe/
- Gradium (спин-офф Kyutai): https://techcrunch.com/2025/12/02/paris-based-ai-voice-startup-gradium-nabs-70m-seed
- Together realtime STT/TTS: https://docs.together.ai/docs/inference/text-to-speech/websocket
- Fireworks streaming ASR: https://docs.fireworks.ai/api-reference/audio-realtime-transcriptions
- Baseten Realtime Voice (каскад, preview): https://unite.ai/baseten-opens-voice-agent-stack-and-realtime-voice-in-private-preview
- fal Moshi deploy: https://fal.ai/docs/examples/audio-speech/deploy-realtime-voice-chat
- HF speech-to-speech (каскад, OpenAI Realtime protocol): https://github.com/huggingface/speech-to-speech
- GigaAM-v4: https://vibecoding.ru/news/2026/11/27/sber-gigaam-v4-multilingual-v2

Качество источников. Основные факты взяты из первичных источников: model cards, документации вендоров, arXiv. Из вторичных источников (блоги и агрегаторы): даты сделки Inworld/Ultravox, цена Novita, сведения о Haru-4B, Baseten и о закрытости Qwen3.5/3.8. Цифры AA получены через автоматическую выжимку страницы.
