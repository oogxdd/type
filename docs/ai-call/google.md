# AI call: Google Gemini Live

`GeminiLiveCall.swift`, models `gemini-3.8-live` and `gemini-4-live`. Facts below are from Google's documentation,
read on 2026-12-25. **No real call has been made yet: there was no key.**

## Use a key from a project with billing

| | Free tier | Paid (billing on) |
|---|---|---|
| Used to improve Google's products and models | **Yes**; people may read it | No |
| Kept for abuse checks | | 55 days: prompts, context, answers |

The call sends the profile, the weekly review and whatever the tools read, so a free key does not suit private notes.
Sources: [terms](https://ai.google.dev/gemini-api/terms), [abuse monitoring](https://ai.google.dev/gemini-api/docs/usage-policies),
[zero data retention](https://ai.google.dev/gemini-api/docs/zdr). The API has no switch for the 55 days. We do not use session resumption, which
would keep the conversation, audio included, for up to 24 more hours. Gemini 4 may also cache prompt beginnings on disk for up to 12 hours.

## Protocol

[Reference](https://ai.google.dev/api/live), [capabilities](https://ai.google.dev/gemini-api/docs/live-api/capabilities),
[sessions](https://ai.google.dev/gemini-api/docs/live-api/session-management), [tools](https://ai.google.dev/gemini-api/docs/live-api/tools).

- `BidiGenerateContent` WebSocket (v1beta): `setup` → `setupComplete` → greeting through `realtimeInput.text`. 16 kHz in, 24 kHz out.
- Barge-in: `interrupted` drops the queued speech. The server needs no report of how much was heard.
- Tools are `BLOCKING`. A result whose connection is gone goes to the next one with the conversation.
- **Limits:** a connection lasts about 10 minutes on 3.8 and 60 on 4, with `goAway` before the end; 15 minutes in all without context
  compression (we turn it on); 120 s without any message closes it (the microphone's stream prevents that).
- **Moving to a new connection** (`goAway`, a new voice, a dropped line): in a quiet moment, at the latest 5 s before the cut. The new session gets
  the conversation as text (`historyConfig.initialHistoryInClientContent` + `clientContent`), then up to 10 s of held microphone audio. The model
  loses the sound of what was said, not the words. After a drop: 6 attempts, about 16 s of waiting in all.
- **Free conversation** (`patient`): `silenceDurationMs` 2000 (Google's default is about 800 and it advises against more than 2000), low end-of-speech
  sensitivity, and an instruction to let pauses be. "Proactive audio" is always on in both models: they may leave a turn unanswered.
- Affective dialog was removed from both models; `thinkingLevel` is refused by 3.8 and left at the fast default on 4.

## Voices

- 30 voices in both models, all multilingual; default Sulafat (warm, female). Character from Google's
  [list](https://ai.google.dev/gemini-api/docs/speech-generation#voices), gender from [Cloud TTS](https://docs.cloud.google.com/text-to-speech/docs/chirp3-hd).
- Gemini 4 also takes the extended library (2,000+) and the account's copied voices (below). `loadVoices` lists the copies and
  the Russian ones (`GET /v1beta/voices`).
- `languageCode: ru-RU` is set: without it the voices are conditioned for American English.
- **During a call:** voice and manner, by moving to a new connection. No speed setting; "slower" is a manner, sent as an instruction.
- A voice the server refuses: the call goes on with the last one that worked, or the default.

## A voice copied from a recording

[Voice replication](https://ai.google.dev/gemini-api/docs/voice-replication) works in the Live API on an AI Studio key, without an allowlist, but
two conditions keep it out of the app (`controls.cloning` is nil):

- **Tier 3:** copies speak in a live call only on Gemini 4 Live and Live 1, and only in a Tier 3 project:
  [$1,000 added to the Prepay balance, or $1,000 paid plus 30 days](https://ai.google.dev/gemini-api/docs/rate-limits#usage-tiers).
  Tier 1 is enough for Google's separate text-to-speech, not for a call. Gemini 3.8 Live takes no copies.
- **A second recording:** the same adult reads a consent phrase, in Russian: «Я являюсь владельцем этого голоса и даю согласие Google на
  использование этого голоса для создания модели синтетического голоса.» Google compares the speakers. A file of somebody's voice alone is not
  enough, and synthetic speech is refused (so `say` cannot test it).

The reference is 10–30 s of clean speech, best as 24 kHz mono WAV. Google does not say how close the copy is, nor name a price for making one, nor
promise Russian for a copy in a call (the live models speak it, and the consent phrase exists in it). It keeps the voice's features, not the whole
consent recording, until deletion or a year without use.

With a Tier 3 project a copy can be made in [AI Studio](https://aistudio.google.com/generate-speech): the app then lists it for Gemini 4, uses it in the call
and can delete it (`deleteVoice`). A copy that Google refuses in a call falls back to the default voice, and the log says so.

## Price

Both models, paid: audio in $3 per 1M tokens (listed as $0.005/min), audio out $12 ($0.018/min), text $0.75 / $4.50; transcripts are billed as text out.
[Every turn pays again for the whole context](https://ai.google.dev/gemini-api/docs/live-api/best-practices#pricing-billing), 25 tokens per second of audio, so
a long call costs more per minute than the list says: at our ceiling of 40,000 tokens (then cut to 20,000) one answer costs up to about $0.12.
The log's last line, "Tokens, all turns together", gives the real figure.

## Checked

- **Real server, invalid key:** the connection opens, the refusal reads "Google did not accept the key"; the same for the voice list.
- **Mock** (`mocks/gemini.mjs`), both models between them: greeting, tool call, barge-in, voice change by the model and from outside, `goAway` in
  silence and in the middle of a sentence, a dropped line (also while a tool runs), a connection that never opens, a server that stays away, hang-up
  while reconnecting, a refused voice, a copied voice (listed, used, refused, deleted), no quota, a 1.5 s pause with and without `patient`. No microphone audio was lost in the planned moves.
- Every message sent in those runs fits Google's machine-readable v1beta schema.

**Not verified:** anything that needs a real model: Russian by ear, how the models take a conversation handed over as text and whether they stay
silent after it, the length of the gap (0.2–0.3 s on the mock), which language tags the voice list uses, real `goAway` timing, cost.

Google now recommends `gemini-live-1` (same price, cached input 95% cheaper). It refuses `historyConfig` and turns with the role `model`, so the handover
would have to send the conversation as one user message.
