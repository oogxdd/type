# AI call from a locked iPhone (Type Swift)

Status: **implemented on `feat/ios-ai-call`, not yet tested on a phone**
(2026-12-05). No API key was available on the Mac, so no model was called
during development: the first run on the phone is the first real test.

Goal: triple Back Tap on the locked iPhone XR → a voice "call" with an AI
that knows the owner and can read the notes (agent's profile, weekly and
monthly reviews, the stream). Speech-to-speech models only, not
speech-to-text → LLM → text-to-speech. Open-weights alternatives were
researched separately: [IOS_AI_CALL_OPEN_MODELS.md](IOS_AI_CALL_OPEN_MODELS.md)
(in Russian; short version: no hosted open model has Russian + tools + native
speech today; Ultravox is the closest). Open models split like GPT-Live, the
ChatGPT subscription and pi: [Other routes](#other-routes-researched-2026-12-05-not-implemented).

## Setup on the phone

1. Settings → AI call: pick the model, paste the vendor's API key (OpenAI,
   xAI or Google AI Studio). Keys live in the Keychain
   (`AfterFirstUnlockThisDeviceOnly`: readable on a locked phone once it has
   been unlocked since boot), never synced, never in the IPA.
2. **Call Now** there checks the setup with the app open.
3. Shortcuts → new shortcut → **Talk to AI** action. Settings →
   Accessibility → Touch → Back Tap → Triple Tap → that shortcut.
4. Triple tap again (or say goodbye) to hang up. Tapping the card also hangs
   up, but iOS asks to unlock first, as for recordings.

The conversation is filed into `_system/stream` as a note ("Разговор с ИИ
(model), date, N мин", then `Я:` / `ИИ:` turns) and synced.

## How it works

Same path as Lock Screen recording ([IOS_LOCK_SCREEN_RECORDING.md](IOS_LOCK_SCREEN_RECORDING.md)):
`TalkToAIIntent` is `AudioRecordingIntent + LiveActivityIntent`,
`.alwaysAllowed`, `openAppWhenRun = false` (the IPA metadata matches
`RecordAudioNoteIntent`). It starts the recording Live Activity (worded "Talking
to AI"), then the audio, then connects in a task and returns.

| File | Role |
|---|---|
| `TalkToAIIntent.swift` | The Shortcuts action; toggles. |
| `AICall.swift` | Start, hang up, 30-minute limit, interruption, card, transcript → Stream note. |
| `AICallAudio.swift` | `AVAudioEngine` with voice processing (echo cancellation), `.playAndRecord` + `.voiceChat` + speaker + Bluetooth HFP, `.mixWithOthers` when started in the background. Mic → 16-bit mono at the model's rate; model PCM → player; flush on barge-in. |
| `AICallProviders.swift` | One WebSocket client per protocol (below). |
| `AICallNotes.swift` | Context at start, the tools, an in-memory index for search, the prompts (Russian). |
| `AICallSettings.swift` | Keychain keys, the log (`ai-call.log`), Settings screen. |

Context sent at the start: current time and time zone,
`_system/me/summaries/short.md`, the newest `_system/reviews/weekly/*`.
Tools (run on the phone, read-only except `end_call`): `search_notes`,
`read_note`, `recent_notes`, `read_review` (week/month, by date),
`read_profile` (short/medium/large), `end_call`. Search loads all notes'
text into memory when the call starts (about 7.6 MB, 7,500 notes: ~1.8 s on
the Mac, more on the XR), then answers in 10–30 ms; short words match only at
a word start, long ones by stem (last two letters dropped).

## The three protocols

**OpenAI GPT-Live 1.1** — `wss://api.openai.com/v1/live/sessions`,
`Authorization: Bearer`. First message `session.start` with `model`,
`instructions` (≤ 16,384 tokens), `input` (a developer greeting message),
`audio.format` PCM 24 kHz, voice `marin`, and `delegation: {type: "responses",
responses: {model: "gpt-6-luna", instructions, tools, tool_choice: "auto"}}`.
Wait for `session.started`. Audio in: `session.input_audio.append`; out:
`session.output_audio.delta`. Transcripts: `session.input_transcript.delta`,
`session.output_transcript.delta`. The voice model never calls tools: it
delegates; backend events arrive as `response.event` envelopes. Function calls
are read from nested `response.output_item.done` (`function_call`); after the
nested `response.completed`, send `response.item.create` with a
`function_call_output` per call, then one `response.create`. Hang up with
`session.close` and wait for `session.closed` (5 s fallback). $0.05/min active
plus the backend model's tokens. Schemas checked against the OpenAI Python
SDK 3.65 (`openai/types/live`). Docs: developers.openai.com/api/docs/guides/live,
live-delegation, live-conversations, voice-websockets.

**xAI Grok Voice** — `wss://api.x.ai/v1/realtime?model=grok-voice-latest`
(Grok Voice 3.0), `Authorization: Bearer`, OpenAI Realtime protocol.
`session.update` with instructions, voice `eve`, `server_vad`, PCM 24 kHz in
and out, `language_hint: "ru"`, function tools. On `session.updated`, a
`response.create` for the greeting. Audio: `input_audio_buffer.append` /
`response.output_audio.delta`; `input_audio_buffer.speech_started` flushes
playback. Tools: `response.function_call_arguments.done` → after
`response.done`, `conversation.item.create` (`function_call_output`) per call,
then `response.create`. Docs: docs.grok.com/developers/model-capabilities/audio/speech-to-speech.

**Google Gemini 3.8 Live / 4 Live** —
`wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent`,
`x-goog-api-key`. First message `setup` (`models/gemini-3.8-live` or
`models/gemini-4-live`, `responseModalities: ["AUDIO"]`, `systemInstruction`,
`functionDeclarations` with `behavior: "BLOCKING"` and upper-case schema types,
input/output transcription, sliding-window compression, session resumption).
Wait for `setupComplete`, greet with `realtimeInput.text`. Audio in: 16 kHz
`realtimeInput.audio`; out: 24 kHz `serverContent.modelTurn.parts[].inlineData`,
sent faster than real time, so `serverContent.interrupted` flushes playback.
Tools: `toolCall.functionCalls` → `toolResponse.functionResponses` (with `id`).
A connection lasts ~10 minutes: with the last `sessionResumptionUpdate`
handle, the call reconnects (up to 5 times). Docs: ai.google.dev/gemini-api/docs/live
and /api/live.

## Not verified yet (check first on the phone)

- **Audio from the background.** `.voiceChat` + voice processing +
  `.mixWithOthers` activated from a locked phone is new; recording needed
  `.mixWithOthers` because of `'!int'`. If `.voiceChat` is refused, the log
  says "Voice chat session refused" and the call falls back to the default
  mode (then without echo cancellation the model may hear itself: use
  AirPods). Fallback idea: CallKit (a real system call screen whose End button
  works locked).
- **GPT-Live backend model** `gpt-6-luna` (OpenAI's suggested start): if the
  account has no access, the log shows the error; change `GPTLiveCall.backend`.
- **GPT-Live barge-in:** the WebSocket has no "interrupted" event; if the
  model's audio arrives ahead of playback, its queued speech plays out after
  the caller interrupts.
- Exact event names were taken from the docs and the SDK, not from a live
  session; unknown events are ignored, errors are logged.
- Russian quality of each model; voices (`marin`, `eve`, Gemini default)
  are not Russian-specific.

## Risks and decisions

- **Privacy on a locked phone:** anyone holding the phone can triple-tap and
  ask about the notes, and answers play on the speaker. Accepted for now; an
  option is to drop the note tools when the phone is locked.
- Notes and the profile are sent to the chosen vendor during a call, but
  only what the context and the tools return: the notes stay on the phone,
  there is no copy on a server. The model runs in the cloud; each function
  call comes back over the call's WebSocket, the app runs it on the phone's
  files and sends back the result (a list of fragments, one note's text).
- Cost: GPT-Live $0.05/min + backend; Grok $0.05–0.08/min; Gemini by tokens
  (third-party estimates ~$0.02/min). The call ends after 30 minutes.

## Other routes (researched 2026-12-05, not implemented)

### Open models built like GPT-Live

GPT-Live is a small full-duplex voice model that hands real work to a
separate text model (the "brain"). Open models with the same split, as of
2026-12-05; **none speaks Russian, none is hosted** (own GPU needed, nothing
runs on the XR itself):

| Model | Split | Weights / code | Languages |
|---|---|---|---|
| Kyutai **MoshiRAG** (2026-04, ICML 2026) | Moshi 7B full duplex; asynchronous text-in/text-out backend at any OpenAI-compatible URL (`LLM_BASE_URL`, `LLM_MODEL_NAME`; README examples: local Gemma 3 27B, Groq gpt-oss-20b). Retrieval slower than 3 s hurts. | Yes: weights CC-BY 4.0 (`kyutai/moshika-rag-*`), code MIT/Apache. 24 GB GPU for the front, more for a local LLM. | English |
| NVIDIA **frontend-backend** (arXiv 2609.19334) | Exactly GPT-Live's design: a duplex speech-to-text front (Parakeet 600M + Nemotron-Nano-9B) emits a delegation token, a LangGraph backend (Qwen2.5-7B … Qwen3-235B) calls tools, results are prefilled back and spoken by streaming TTS. Turn latency 2.8–3.1 s (not optimized). | No release (demo only) | English |
| **Duopra** (arXiv 2611.25773) | 9B full-duplex model; the backend is a `query(task)` tool (Qwen3-8B or DeepSeek, swap barely matters). | Links to GitHub and Hugging Face; licence not checked | Chinese, English |
| **Gander** (arXiv 2609.08977) | MiniCPM-o 4.5 "Cerebellum" (streaming thinker-talker) + "Brain" through tool calls. | Claims models, code and data released; not verified | Not stated |

Closest runnable today: MoshiRAG. For Russian, the same behaviour needs a
modular stack (streaming Russian STT such as GigaAM, a small fast LLM that
talks and delegates to a big one, streaming TTS): a cascade. The broader
open-weights survey is in [IOS_AI_CALL_OPEN_MODELS.md](IOS_AI_CALL_OPEN_MODELS.md).

### pi SDK on the phone

Not embeddable: pi (`@earendil-works/pi-ai`, formerly `badlogic/pi-mono`) is
TypeScript, and its subscription login flows are Node-only; a Swift app has
no Node. Nothing in it is needed here: the agent loop with tools is
`AICallTools`, and pi itself moved from the unofficial Codex login
(`openai-codex`, now "legacy") to OpenAI's official Sign in with ChatGPT.

### Paying with the ChatGPT subscription (Sign in with ChatGPT)

Announced at DevDay 2026-09-29: an app can use a Plus/Pro subscriber's plan
allowance, capped per app per week in ChatGPT settings. For open-source and
locally hosted apps it is self-serve (dynamic client registration, PKCE,
`ext_agent_host_id` per host); paid or hosted apps must apply. Docs:
developers.openai.com/siwc (`token-sharing-open-source`, `preview-limitations`,
`sign-in`, `self-hosted-vms`).

- **Only the Responses API** (`POST https://api.openai.com/v1/responses`,
  `stream: true`, `store: false`, history sent each time, function tools grouped
  in namespaces; no hosted file search, MCP or audio input). So **GPT-Live
  cannot run on the subscription**: it is `/v1/live`, and audio is excluded.
  Grok and Gemini keep their own keys.
- **What could:** the brain. GPT-Live has a second mode, client delegation
  (`delegation: {type: "client"}`): instead of OpenAI running the backend model
  (`gpt-6-luna`, billed to the API key), GPT-Live tells the app "task needed"
  (`session.delegation.created`, metadata only); the app reads the transcript,
  calls the Responses API with the subscription token and the note tools,
  and gives the answer back to GPT-Live to say (`session.commentary.append`,
  ≤ 500 tokens per append; `session.thinking.append` for silent context).
  Voice minutes stay on the API key ($0.05/min); the brain's tokens come from
  the plan.
- **Signing in on the phone:** the open-source flow redirects to an HTTP
  loopback (`http://127.0.0.1:<port>/auth/callback`). Either the app listens
  on 127.0.0.1 while `ASWebAuthenticationSession` shows the sign-in
  (plausible, not described by OpenAI for phones), or sign in on the Mac and
  transfer the credentials to the phone's Keychain as another host, the way
  the docs describe for self-hosted VMs. Neither tried.

### Cascade (speech-to-text → LLM → text-to-speech)

Being researched (Pipecat, LiveKit Agents, managed voice agents, an all-on-
phone pipeline, Russian components): see the next update of this document.

## Debugging

Settings → AI call → Log (Copy). Lines: `Call pressed`, `Live Activity started,
calling …`, `Audio on <route>, mode …`, `Context: …`, `Session started`,
`Tool <name> <args>`, `Hang up (<why>)`, `Session closed: <reason>, N s`,
`Transcript filed into Stream`, or `Call failed: … (close <code>: <reason>)
[HTTP <status>]`. Also `os.Logger` subsystem `com.digital.type.swift`,
category `AICall`.
