# Inworld (Realtime API)

Checked against the documentation on 2026-12-25. **No real call has been made**: there was no key.
Code: `InworldCall.swift`, mock: `Tools/ai-call/mocks/inworld.mjs`.

## Protocol

- `wss://api.inworld.ai/api/v1/realtime/session?key=<any ID of ours>&protocol=realtime`, `Authorization: Basic <key>`
  ([WebSocket](https://docs.inworld.ai/realtime/connect/websocket.md)). The Portal's key is already Base64; do not
  encode it again. It works directly, with no expiry. Inworld tells apps to use short-lived tokens from a backend: that
  protects a key shipped to strangers, not the owner's own in the Keychain. Create a **Standard** key with **Voice API
  write** on (Portal → API Keys): without the write permission it cannot copy or delete voices, and a Realtime-only key
  can call but, by its description, not list them.
- A cascade behind OpenAI Realtime events: `inworld-stt-1` → language model → `inworld-tts-2`. Inworld's own settings are
  in [`providerData`](https://docs.inworld.ai/realtime/provider-data.md). Flow: `session.created` → `session.update` →
  `session.updated`.
- Tools: `auto_tool_response: false`, so one `response.create` follows all the results.
- Barge-in: the server cancels the answer being made; `conversation.item.truncate` says how much of a finished one played.
- Russian: [recognition](https://docs.inworld.ai/stt/languages.md) has it among 30 languages (the hint `ru` may write English
  words in Cyrillic); [speech](https://docs.inworld.ai/tts/capabilities/multilingual.md) has it in the best-tested tier of 15.
- Language model: any of [the catalogue](https://inworld.ai/models) (also OpenAI, Google, Anthropic at cost; some need a card).
  Chosen: `inworld/models/gemma-4-31b-it` (`InworldCall.brain`), the one Inworld's own Realtime guide uses: calls functions,
  under 0.23 s to the first token, runs at Inworld. Its Russian here is untested. Next to try: `inworld/models/mimo-v2.6-pro`.

## Voice

| What | How | During a call |
|---|---|---|
| Voice | 21 Russian ones ([list](https://inworld.ai/voices)), default Gleb (calm); Ruslan is described as "perky" | yes, from the next answer |
| Copies and own | from a file, below; listed first | yes |
| Speed | `audio.output.speed`, 0.5–1.5 (above 0.8 recommended) | yes |
| Manner | no field: the model is told to start with an English [direction in brackets](https://docs.inworld.ai/tts/capabilities/steering.md), which TTS-2 performs | yes, if the model complies |

Only `providerData.tts.conversational` and `user_turn_mode` are fixed when a session opens; we use neither. Genders in our
list are read from the names: the site does not state them.

## A voice from a file

- **It works in the live call, by the documentation:** "Your realtime agents can use cloned or designed voices. Configure
  them with a `session.update` event" ([migration guide](https://docs.inworld.ai/realtime/openai-migration.md)); the
  [product page](https://inworld.ai/speech-to-speech) says the same. A copy is a voice ID like any other.
- **Russian** is in the best-tested tier for the same TTS-2 the session uses. No page shows a Russian copy in a live call,
  that is our inference. Likeness is "always highest in the voice's native tongue": record in Russian. A recording in
  another language speaks Russian on a best-effort basis, maybe with an accent.
- [`POST /voices/v1/voices:clone`](https://docs.inworld.ai/api-reference/voiceAPI/voiceservice/clone-voice.md), ready in seconds.
  From 3 s of audio, best 10–30 s ([advice](https://docs.inworld.ai/tts/best-practices/voice-cloning.md)). It takes WAV and MP3
  and cuts at 30 s; the app opens m4a and others itself and sends a WAV of at most 30 s, ending in a quiet moment. The copy
  repeats the recording's mood: a flat one gives a flat voice. Noise removal is left off (it harms clean recordings).
- Self-serve on every plan, copying itself has no listed price; speech costs the same. Free accounts: 5 custom voices, 2 requests
  a minute. The closer "professional" copy (beta, 10+ min of audio, card on file) is made in the Portal and then listed here.
- Consent: the API asks for nothing; the Portal has a box confirming the right to the voice. The app's own note asks for it.
- Deleting: `DELETE /voices/v1/voices/{id}`. The recording is kept to make the voice, also under zero retention. The privacy
  notice allows using voice biometrics to "improve our Services (unless you opt out)", for up to three years after the
  account was last used; it does not say that deleting the voice deletes them. Opt-out and erasure: privacy@inworld.ai.

## Pauses and long calls

- Normally `semantic_vad`, eagerness `low` (ends a turn after 0.48–1.5 s of silence). `patient`: checks after 1.5 s, needs
  confidence 0.85, always ends at 5 s, which is Inworld's maximum. Nothing speaks up by itself when he is silent.
- No session limit is documented; the guide speaks of 90-minute conversations. Server-side `memory` summarizes what leaves
  the last 80 items.
- After a drop: up to 7 tries over about 30 s, a new session, the last 60 lines and the summary replayed, no second
  greeting. Results of tools are not replayed. What he says while there is no connection is lost.

## Price

[On-Demand](https://inworld.ai/pricing), no monthly fee: speech $20 per 1M characters, recognition $0.10 an hour (silence
counts too), model $0.13 / $0.38 per 1M tokens. **About $0.01–0.025 a minute** (our estimate: it speaks half the time, two
answers a minute, 10–15 thousand tokens each). Free at first: up to 70 min of speech and 400 min of recognition.

## Retention

- [Zero data retention](https://docs.inworld.ai/portal/zero-data-retention.md) is a setting of the account, not of a call, and only
  from the Developer plan ($300 a month). Below it Inworld may keep prompts (so the profile and notes read), transcripts and
  answers. **No period is stated.**
- The [terms](https://inworld.ai/terms) say private material does not train generally available models, except feedback and safety
  reviews; the [privacy notice](https://inworld.ai/privacy) says information is used "to train our artificial intelligence models"
  and voice biometrics may be kept up to three years. The two do not agree.
- We send no user ID, name or metadata. A third-party model would add its vendor to those who see the notes.

## Tested, on the mock only

Greeting; two tools at once with one answer; voice, speed and manner changed in mid-call; talking over an answer finished and
unfinished; drop and resume; server gone, hang-up while reconnecting; 78 s of silence; refused key, no credit, no model,
failing answers; voice list with pages; patient settings.
Copying (synthetic speech): m4a, aiff, flac, wav of 16 and 24 bits; a 48 s file sent as 26.6 s; too short, silent and
unreadable files; a key without the permission; a call in the copy, a change to another copy in mid-call, deleting, and a call
with a deleted copy.

## Not verified

That a copy sounds like its owner, in a call and in Russian; that Inworld accepts these settings together; Russian by ear; whether the model writes directions reliably and in English; the
wording of real errors (credit above all); real delays; calls over 78 s; whether echo from the speaker interrupts it.
