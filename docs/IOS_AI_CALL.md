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
speech today; Ultravox is the closest).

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
- Notes and the profile are sent to the chosen vendor during a call.
- Cost: GPT-Live $0.05/min + backend; Grok $0.05–0.08/min; Gemini by tokens
  (third-party estimates ~$0.02/min). The call ends after 30 minutes.

## Debugging

Settings → AI call → Log (Copy). Lines: `Call pressed`, `Live Activity started,
calling …`, `Audio on <route>, mode …`, `Context: …`, `Session started`,
`Tool <name> <args>`, `Hang up (<why>)`, `Session closed: <reason>, N s`,
`Transcript filed into Stream`, or `Call failed: … (close <code>: <reason>)
[HTTP <status>]`. Also `os.Logger` subsystem `com.digital.type.swift`,
category `AICall`.
