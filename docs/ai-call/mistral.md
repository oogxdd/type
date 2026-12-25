# AI call: Mistral (Voxtral)

Checked 2026-12-25 against docs.mistral.ai. **No real call was made** (no key):
everything below ran only against `mocks/mistral.mjs`, written from the same pages.

## Why a cascade

Mistral has no speech-to-speech model. Its
[Voice Agents](https://docs.mistral.ai/studio/audio/voice-agents) are the same cascade on their servers, but the
audio goes over LiveKit (WebRTC), which would need a third-party package. So `MistralCall.swift` runs it from the phone:

| Stage | Model | Protocol |
|---|---|---|
| Hearing | `voxtral-mini-transcribe-realtime-3-1` | [WebSocket](https://docs.mistral.ai/studio/audio/speech-to-text/transcribe-in-realtime), PCM16 16 kHz, `languages: ["ru","en"]`, delay 480 ms |
| End of turn | the same | [`turn_detection`](https://docs.mistral.ai/studio/audio/speech-to-text/turn-detection), by meaning and silence; on `turn.end` → `input_audio.flush_now` → last words |
| Answer, tools | `mistral-small-2603` | [chat completions](https://docs.mistral.ai/inference/conversations/function-calling), SSE, `reasoning_effort: "none"`, `prompt_cache_key` |
| Speech | `voxtral-mini-tts-3-1` | [WebSocket](https://docs.mistral.ai/studio/audio/text-to-speech/speak-in-realtime), one generation per sentence, PCM 24 kHz |

- Large 4 cannot switch reasoning off ([docs](https://docs.mistral.ai/inference/conversations/reasoning)); Mistral 5 reportedly
  cannot either. To try another model: `MistralAPI.thinking`.
- `pcm` speech is **float32**: an older Mistral page says so, and the LiveKit and Pipecat plugins convert from it. The current pages do not say.
- **Patient**: pause ≥ 1.8 s, end threshold 0.2, at most 10 s. Otherwise Mistral's defaults (0.5 s, 3 s). Nothing prompts him when he is quiet.
- **Interrupting** takes words, not sound: "ага", "да, так" and the model's own words (echo) do not stop it; "стоп" does.
  That costs about the 480 ms delay. The history keeps what was heard, estimated from playback time.
- If he goes on before the answer sounds, the answer is dropped and both parts are answered as one.

## Voices

Russian presets: **Tatiana** (`voice_3132`, default) and **Dmitri** (`voice_3156`). The others would read Russian with an accent.
Settings loads all presets and the account's own voices (`GET /v2/audio/voices`). A voice can be cloned from up to 30 s of
sound in Mistral Studio; tag it `ru` there to list it first. The voice changes in mid-call, from the next sentence.
Speed and manner are off: pace and emotion [tags](https://docs.mistral.ai/studio/audio/text-to-speech/emotion-tags) are listed for
English and six other languages, not Russian; free style instructions are "not available at launch".

## Price

$0.008/min of call (hearing) + $13 per 1M characters (≈ $0.011 per minute the model speaks) + $0.15/$0.60 per 1M tokens
(≈ $0.002–0.003 an answer). About **$0.02 a minute** (estimate).

## Limits

- One hearing session has a 64K-token context; no time limit is documented. The app opens a new one after 25 minutes, right
  after a turn, and after any drop (10 tries), keeping up to 20 s of sound meanwhile. The conversation is on the phone, so nothing is lost and
  there is no second greeting. A voice connection idle for 30 s is replaced when he starts speaking.
- In Free mode the main chat models have a limit of 0 (429): pay-as-you-go is needed.

## Retention

No request field controls it. [Zero data retention](https://docs.mistral.ai/admin/monitor-comply/zero-data-retention) is granted on request, and
does **not** cover Public Preview models, which both Voxtral 3.1 models are. Third parties report 30 days for abuse monitoring.
Training opt-out is a setting of the account: check it there.

## Tested, on the mock

Greeting, tool call, voice change in mid-call, goodbye; interruption; "ага" over a long answer; a turn continued before the answer;
hearing cut mid-sentence; voice cut; no flush confirmation; 429, 401, 402 at the start and mid-call; patient mode; renewal
(with 3 s instead of 25 min); voice list. The log shows each answer's stages: pause, last words, model, voice.

## Not verified

Whether Mistral accepts these requests; how the Russian voices sound; real latency; whether `languages` works together with
`turn_detection`; float32; echo on the phone's speaker; how often real pauses are taken for the end of a turn; trimming
of old tool results in a very long call (never exercised).
