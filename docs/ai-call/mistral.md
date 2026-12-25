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
Settings loads all presets and the account's own voices (`GET /v2/audio/voices`). The voice changes in mid-call, from the next sentence.
Speed and manner are off: pace and emotion [tags](https://docs.mistral.ai/studio/audio/text-to-speech/emotion-tags) are listed for
English and six other languages, not Russian; free style instructions are "not available at launch".

## A voice copied from a file

- **In a live call**: yes. The copy is [saved in the account](https://docs.mistral.ai/studio/audio/text-to-speech/voice-cloning)
  (`POST /v1/audio/voices`) and the call's own speech socket takes its ID like a preset's. (`ref_audio` can instead send the recording
  with each session; not used: it would upload it again on every reconnect.)
- **In Russian**: yes by the documents, with Voxtral TTS 3 and 3.1: Russian is among their
  [languages](https://docs.mistral.ai/studio/audio/specs-and-limits/languages), and a copy is not tied to the recording's language, but
  a recording in another language may bring its accent. The first Voxtral TTS (2603) speaks 9 languages, Russian not among them.
- **Recording**: one speaker, quiet, lively: the copy takes over mood, pace, noise and microphone. Mistral takes WAV or MP3 up to 30 s
  (an older page advises 3–25 s), so the phone takes any usual file, skips silence at the start and sends the first 25 s as WAV.
- **Consent**: the API asks for no statement. The [terms](https://legal.mistral.ai/terms/additional-terms) (11) forbid copying a voice
  without its owner's explicit consent.
- **Deleting**: `DELETE /v1/audio/voices/{id}`; erased after `retention_notice` days (default 30, here 1).
- **Training**: see Retention. Professional copies (30 min–3 h of sound) are made in Mistral Studio and then appear in the list.

## Price

$0.008/min of call (hearing) + $13 per 1M characters (≈ $0.011 per minute the model speaks) + $0.15/$0.60 per 1M tokens
(≈ $0.002–0.003 an answer). About **$0.02 a minute** (estimate).
No separate price for copying a voice or for speaking with it is listed.

## Limits

- One hearing session has a 64K-token context; no time limit is documented. The app opens a new one after 25 minutes, right
  after a turn, and after any drop (10 tries), keeping up to 20 s of sound meanwhile. The conversation is on the phone, so nothing is lost and
  there is no second greeting. A voice connection idle for 30 s is replaced when he starts speaking.
- In Free mode the main chat models have a limit of 0 (429): pay-as-you-go is needed.

## Retention

No request field controls it. Mistral keeps API input and output for 30 days
([privacy policy](https://legal.mistral.ai/terms/privacy-policy)). Both Voxtral 3.1 models, like 3.0, are **Public Preview**:
[zero data retention and the training opt-out do not apply](https://docs.mistral.ai/inference/model-lifecycle), and the
[terms](https://legal.mistral.ai/terms/commercial-terms-of-service) (4.3) let Mistral train on what they get and restrict them to
professional use. That covers the call's sound and every sentence spoken, notes included, and by the wording probably the recording of a
copied voice. No Mistral voice that speaks Russian is out of preview. Mistral Small 4 is, so the opt-out in the account covers the chat.

## Tested, on the mock

Greeting, tool call, voice change in mid-call, goodbye; interruption; "ага" over a long answer; a turn continued before the answer;
hearing cut mid-sentence; voice cut; no flush confirmation; 429, 401, 402 at the start and mid-call; patient mode; renewal
(with 3 s instead of 25 min); voice list; a voice copied from M4A, FLAC, CAF, WAV and AIFF, a call with it, its deletion, a call with a
deleted voice; a sentence the voice refuses (skipped, the call goes on). The log shows each answer's stages: pause, last words, model, voice.

## Not verified

Whether Mistral accepts these requests; how the Russian voices and a copy sound; real latency; whether `languages` works together with
`turn_detection`; float32; echo on the phone's speaker; how often real pauses are taken for the end of a turn; trimming
of old tool results in a very long call (never exercised).
