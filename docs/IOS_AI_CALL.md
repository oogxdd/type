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
ChatGPT subscription and pi, the cascade (speech-to-text → LLM →
text-to-speech) and ElevenLabs: [Other routes](#other-routes-researched-2026-12-05).
A talking face (avatar) for the call: [IOS_AI_CALL_AVATAR.md](IOS_AI_CALL_AVATAR.md).
GPT-Live's thinking can run on the owner's ChatGPT plan instead of the API
key: [GPT-Live brain on the ChatGPT plan](#gpt-live-brain-on-the-chatgpt-plan).

## Setup on the phone

1. Settings → AI call: pick the model, paste the vendor's API key (OpenAI,
   xAI or Google AI Studio). Keys live in the Keychain
   (`AfterFirstUnlockThisDeviceOnly`: readable on a locked phone once it has
   been unlocked since boot), never synced, never in the IPA.
2. Optional, GPT-Live only: **Who thinks → ChatGPT subscription**, then
   **Continue with ChatGPT** (sign in, allow plan usage), then pick the
   model. The OpenAI API key is still needed for the voice.
3. **Call Now** there checks the setup with the app open.
4. Shortcuts → new shortcut → **Talk to AI** action. Settings →
   Accessibility → Touch → Back Tap → Triple Tap → that shortcut.
5. Triple tap again (or say goodbye) to hang up. Tapping the card also hangs
   up, but iOS asks to unlock first, as for recordings.
6. Optional: **Show the Face** there opens a head that talks with the
   model's voice while the app is open ([IOS_AI_CALL_AVATAR.md](IOS_AI_CALL_AVATAR.md));
   **Test the Face** tries it without a call.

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
| `AICallSettings.swift` | Keychain keys, the log (`ai-call.log`), Settings screen (model, who thinks, ChatGPT account). |
| `AICallBrain.swift` | `GPTLiveBackend` (API key or ChatGPT plan) and `ChatGPTBrain`: Responses API on the plan, tool loop on the phone. |
| `ChatGPTAccount.swift` | Sign in with ChatGPT: loopback callback, PKCE, ID-token check, Keychain, token refresh, model catalog, sign-out. |
| `AvatarFace.swift`, `AvatarView.swift`, `AICallScreen.swift` | The talking face: [IOS_AI_CALL_AVATAR.md](IOS_AI_CALL_AVATAR.md). |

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
plus the backend model's tokens. With the ChatGPT-plan brain the session
uses `delegation: {type: "client"}` instead (next section). Schemas checked against the OpenAI Python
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

## GPT-Live brain on the ChatGPT plan

Implemented 2026-12-05. GPT-Live is two models: the voice (talks, listens,
always on the API key, $0.05/min) and the brain it hands work to. With
**Who thinks → ChatGPT subscription** the app runs the brain itself, and
the owner's Plus/Pro plan pays for it through OpenAI's
[Sign in with ChatGPT](https://developers.openai.com/siwc) (plan usage only
covers the Responses API: the voice cannot move to the plan).

```
phone ⇄ GPT-Live voice (API key)
          │ session.delegation.created {delegation.id}   (no task text)
          ▼
   app: transcript so far + earlier findings → POST /v1/responses
        (ChatGPT access token, store:false, stream:true,
         tools in namespace "notes")
          ⇄ function_call → AICallTools on the phone → function_call_output
          ▼ answer
   session.commentary.append {delegation_id, content ≤ 500 tokens}
          ▼
   GPT-Live says it in its own words
```

- **Session:** `delegation: {type: "client"}`. GPT-Live still says a short
  acknowledgement while the brain works (no `acknowledgement_delay_ms`).
- **Task:** the event carries no text, so the brain gets the transcript (the
  app keeps `session.input/output_transcript.delta`, last ~12,000
  characters, after a 300 ms wait for the last words) and up to four earlier
  answers of this call. Prompt: `AICallPrompt.backend(_, client: true)` and
  `clientTask`.
- **Responses request** (`ChatGPTBrain`): `model` = the slug chosen in
  Settings (from `GET /v1/models`, `visibility: "list"`; default `gpt-6-luna`
  if the plan lists it, else the first), `instructions`, `input` (the whole
  exchange each time: plan usage has no stored responses), `tools` = one
  `namespace` named `notes` with the function tools (required on this
  route), `reasoning.effort: "low"`, `include: ["reasoning.encrypted_content"]`.
  Returned items go back without `id`; reasoning only if encrypted. Up to 6
  tool rounds; tools in one round run in parallel. A 400 whose `param` is
  `reasoning`, `include` or `parallel_tool_calls` drops that field for the
  rest of the call and retries; a 401 renews the token once and retries.
- **Failures are spoken:** usage limit, not eligible, signed out, expired →
  `commentary.append` "Заглянуть в заметки не получилось: …", and the log has
  the code and `x-request-id`.
- **Sign in** (`ChatGPTAccount`, OpenAI's open-source/local flow): the app
  listens on `http://127.0.0.1:1455/auth/callback` (any free port if 1455 is
  taken; only the port may vary), opens
  `https://auth.openai.com/api/accounts/authorize` in
  `ASWebAuthenticationSession` with `client_id=dynamic_agent_client` (first
  time) or the issued `oaiapp_…` ID, `agent_name_hint=Type Swift`, a stable
  per-phone `ext_agent_host_id` (`urn:uuid:…`), scopes `openid profile
  email offline_access resource.invoke chatgpt.tokens.use.direct`,
  `resource=https://api.openai.com/v1`, PKCE S256, state, nonce. The callback
  returns `code` and the issued `client_id`; the code is exchanged at
  `/api/accounts/oauth/token` (no secret). The ID token is checked (RS256
  against the published JWKS, issuer, audience, expiry, nonce); plan usage
  needs the granted `chatgpt.tokens.use.direct` scope.
- **Tokens:** Keychain (`com.digital.type.swift.chatgpt`,
  `AfterFirstUnlockThisDeviceOnly`), access token 1 hour, refresh token 30
  days and rotating (each refresh returns a new one), refreshes serialized.
  An unusable refresh token clears the sign-in (sign in again). Sign Out
  revokes the refresh token at `/api/accounts/oauth/revoke` and keeps the
  issued client ID and host ID for the next sign-in.
- **Limits:** the share of the plan Type Swift may use is set per app in
  ChatGPT → Settings → Usage. On Plus, the five-hour limit is shared with
  ChatGPT and every other app; Pro has no five-hour limit.
- **Checked on the Mac (2026-12-05):** the authorize request is accepted
  (302 to the log-in page, not an error); OpenAI's four published RSA keys
  load through the DER code, a locally signed JWT verifies and a tampered one
  does not; against a mock server the brain drops a refused field and
  retries, strips IDs, drops unencrypted reasoning, runs two tool calls and
  returns the text from a chunked SSE stream; the loopback listener answers
  404 to other paths and returns the callback's query. Not checked: a real
  sign-in, a real plan request, a real client delegation.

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
- **Sign in with ChatGPT on the phone.** OpenAI documents the loopback
  callback for desktop and self-hosted apps, not for iOS: the sign-in sheet
  must load `http://127.0.0.1:<port>` from the app's own listener while the
  sheet is up. If it fails, the fallback is OpenAI's VM path: sign in on the
  Mac with the same app identity and move the credential record into the
  phone's Keychain under the phone's own host ID.
- **Plan route details:** which models the plan lists, whether it accepts
  `reasoning` and `include` (dropped automatically if refused), namespace
  tool calls coming back with `namespace: "notes"`.
- **Client delegation timing:** whether 300 ms is enough for the last words'
  transcript to arrive before the brain reads it; how long the voice talks
  over the wait.

## Risks and decisions

- **Privacy on a locked phone:** anyone holding the phone can triple-tap and
  ask about the notes, and answers play on the speaker. Accepted for now; an
  option is to drop the note tools when the phone is locked.
- With the ChatGPT-plan brain, the transcript and what the tools return also
  go to OpenAI under the owner's ChatGPT account (`store: false`).
- Notes and the profile are sent to the chosen vendor during a call, but
  only what the context and the tools return: the notes stay on the phone,
  there is no copy on a server. The model runs in the cloud; each function
  call comes back over the call's WebSocket, the app runs it on the phone's
  files and sends back the result (a list of fragments, one note's text).
- Cost: GPT-Live $0.05/min + backend; Grok $0.05–0.08/min; Gemini by tokens
  (third-party estimates ~$0.02/min). The call ends after 30 minutes.

## Other routes (researched 2026-12-05)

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
- **What could:** the brain, now implemented (see
  [GPT-Live brain on the ChatGPT plan](#gpt-live-brain-on-the-chatgpt-plan)).
  GPT-Live has a second mode, client delegation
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
  the docs describe for self-hosted VMs. The app does the first.

### Cascade (speech-to-text → LLM → text-to-speech)

Researched 2026-12-05, not implemented; full report in Russian:
[IOS_AI_CALL_CASCADE.md](IOS_AI_CALL_CASCADE.md). Latencies for cascades there
are estimates, not measurements.

- **Best fit: a cascade run from the phone, no server.** Streaming STT over
  WebSocket straight from the phone (Deepgram Flux Multilingual, Russian, end
  of turn built in, ~$0.008/min; or Soniox) → the existing `ChatGPTBrain` on
  the ChatGPT plan with the note tools on the phone → streaming TTS
  (ElevenLabs Flash v2.5 / v4 Turbo, Russian; or Cartesia, Yandex). About
  $0.01–0.03/min on API keys plus plan usage. The only stack where the plan
  can pay: the token stays on the phone.
- **New code it needs:** STT and TTS clients, a turn/barge-in state machine
  (local Silero VAD, cancel the LLM and TTS streams when the caller talks),
  and text streaming in the brain (it now waits for the whole answer, which
  would add the full generation time to every turn). No ready Swift
  orchestrator runs on iOS 18 / A12.
- **Pipecat and LiveKit** can run tools on the phone (RTVI
  `llm-function-call-result` / `registerFunctionCallHandler`; LiveKit RPC
  `registerRpcMethod`, 15 KiB and 10 s default limits), but need a deployed
  Python agent, token server and a WebRTC SDK that wants the audio session,
  and plan usage is not meant for a hosted agent.
- **Managed agents with client tools and Russian:** ElevenLabs Agents
  (~$0.08/min + LLM; see [ElevenLabs](#elevenlabs) below), Deepgram Voice
  Agent (raw WebSocket, $0.056/min + a Russian TTS), Yandex Realtime API.
  Hume EVI shut down 2026-11-13.
- **Against the GPT-Live hybrid:** one model per turn instead of voice +
  brain, no paraphrase, cheaper on the API key; but every turn, even "ага",
  spends plan quota (Plus has the shared five-hour limit), and small talk is
  slower. Vendor benchmarks (Coval, EVA-Bench, Sep–Nov 2026): plain turns
  ~1.0–1.3 s speech-to-speech vs 2.2–4.3 s cascades; turns with a tool call
  about even (2.31 s best cascade vs 2.40 s GPT-Realtime-1.5).
- Suggested: keep both, the hybrid for conversation and a cascade mode for
  work on the notes.

### ElevenLabs

Researched 2026-12-05, not implemented; full report in Russian:
[IOS_AI_CALL_ELEVENLABS.md](IOS_AI_CALL_ELEVENLABS.md). From the docs,
pricing pages and third-party reviews; nothing was run, and nobody has
independently tested its Russian or the latency of turns with a tool call.

- **ElevenLabs Agents can run the whole call with the note tools on the
  phone:** client tools (`client_tool_call` → `client_tool_result`), a wait
  of up to 120 s or unlimited, `pre_tool_speech` and a typing sound while
  the phone works.
- **Raw WebSocket, not the Swift SDK.** SDK v4.0.0 (2026-11-18) carries the
  audio only over LiveKit WebRTC and sets up `AVAudioSession` itself without
  `.mixWithOthers`, which conflicts with starting on a locked phone and with
  `AICallAudio`. `wss://api.elevenlabs.io/v1/convai/conversation` fits
  `AICallProvider` like Grok and GPT-Live (an `ElevenAgentCall`); a private
  agent's signed URL comes from `GET /v1/convai/conversation/get-signed-url`
  with the key from the Keychain (use within 15 minutes).
- **Eleven Realtime v1 (Mini, Max; out 2026-10-20)** speaks the OpenAI
  Realtime protocol at `wss://api.elevenlabs.io/v1/convai/realtime`, PCM16
  24 kHz, function tools run by the client; ephemeral key from
  `POST /v1/convai/realtime/client_secrets`. An `ElevenRealtimeCall` would be
  close to a copy of `GrokCall` (~150 lines). But it is rolled out gradually
  ("Realtime models are not available for this workspace"), only a browser
  connection is documented, Russian is untested, and Mini is weak with tools
  (60.3% vs Max 87.1% on Artificial Analysis): use Max.
- **Price at 30 min a day (~900 min a month):**

  | Route | Per minute | Per month |
  |---|---|---|
  | GPT-Live hybrid (now) | $0.05 + plan | ~$45 |
  | ElevenLabs Agent, note tools on the phone | $0.08 + LLM | ~$80–140 |
  | Eleven Realtime Max (ElevenLabs' estimate) | ≈ $0.10 | ~$90–110 |
  | ElevenLabs Agent + plan brain via `ask_notes` | ≈ $0.085–0.09 + plan | ~$77–81 |
  | Cascade: Scribe v3 Live + plan brain + ElevenLabs TTS | ≈ $0.016–0.028 + plan | ~$15–25 |

- **Agent + plan brain via a client tool `ask_notes(question)`** (the phone
  runs `ChatGPTBrain` and returns its answer) is feasible, but it is the
  GPT-Live hybrid with another voice, ~70–80% dearer. Its one extra upside:
  only the brain's short answers leave the phone, not the note text.
- **As cascade parts:** Scribe v3 Live ($0.22/h, Russian in the "Excellent"
  tier, `turn_prediction`) instead of Deepgram Flux; TTS Flash v2.5 over
  `multi-stream-input` (contexts for barge-in) or v4 Turbo over the
  Text-to-Dialogue WebSocket, $0.04 per 1,000 characters.
- **Privacy:** whatever the tools return goes to ElevenLabs and on to the LLM
  vendor (unless ElevenLabs hosts the LLM). Audio and transcripts are kept by
  default (docs: 2 years; OpenAPI: no limit); zero retention only on
  Enterprise. Turn off `record_voice`, set `retention_days`, delete the
  conversation (`DELETE /v1/convai/conversations/{id}`) after the call.
- **Agent defaults to change:** `conversation.max_duration_seconds` is 600
  (the call drops at 10 minutes; set 1800); `turn.turn_timeout` is 7 s (the
  agent starts prompting when the caller pauses; set 15–30 s).
- **Suggested:** switch only if the voice and Russian are clearly better by
  ear. First one evening's experiment with one new provider without the SDK:
  `ElevenRealtimeCall` (Max) if Realtime is open for the account, else
  `ElevenAgentCall` with the note tools as client tools; compare with
  GPT-Live and Grok. Build `ask_notes` only if the voice wins. For a cheaper
  cascade, take Scribe v3 Live and ElevenLabs TTS.

## Debugging

Settings → AI call → Log (Copy). Lines: `Call pressed`, `Live Activity started,
calling …`, `Audio on <route>, mode …`, `Context: …`, `Session started`,
`Tool <name> <args>`, `Hang up (<why>)`, `Session closed: <reason>, N s`,
`Transcript filed into Stream`, or `Call failed: … (close <code>: <reason>)
[HTTP <status>]`. With the ChatGPT-plan brain: `… brain <model> on the
ChatGPT plan` in the start line, `Asked the brain (<model>)`, `Brain tool
<name> <args>`, `Brain answered in N s, N characters`, `Brain failed: …`,
`Brain HTTP <status> (<request id>): <code> <message> <param>`, `Brain:
retrying without <field>`; in Settings `Signed in with ChatGPT` or `ChatGPT
sign-in failed: …`. The face: `Face: <file>, N blend shapes, N of 52 ARKit`,
`Face: lip model loaded in N s`, `Face: a 1 s window takes N ms`, `Face: no
lip model in this build…`. Also `os.Logger` subsystem `com.digital.type.swift`,
category `AICall`.
