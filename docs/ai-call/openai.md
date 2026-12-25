# OpenAI GPT-Live 1.1 in the AI call

Checked 2026-12-25 against OpenAI's documentation and Python SDK 3.76.1. **No real call was made: there was no key.**
Code: `GPTLiveCall.swift`, `AICallBrain.swift` (the ChatGPT-plan brain). Mock: `Tools/ai-call/mocks/openai.mjs`.

## The voice

| What | Can it change in a call? |
|---|---|
| Voice | Not within a session: "Start a new session to change it" ([configuration](https://developers.openai.com/api/docs/guides/live-conversations.md#configuration-fields)). The app starts a second session with the conversation so far, and it takes over once it is ready. |
| Manner, pace, loudness | Yes, in words: `session.instructions.append` ([prompting](https://developers.openai.com/api/docs/guides/live-prompting.md#personality)). An instruction, not a setting: the model may drift from it. |
| Speed as a number | No such setting in GPT-Live. |

- 48 built-in voices ([table](https://developers.openai.com/api/docs/guides/live-conversations.md#voice-options)), none Russian by origin.
  The descriptions of the ten older ones (Marin to Ballad) are not from the docs; judge by ear.
- **Copying a voice from a recording is closed** to an ordinary account: "Only eligible customers can create custom
  voices from recordings. Contact Sales"
  ([guide](https://developers.openai.com/api/docs/guides/custom-voices.md#create-a-voice-from-a-recording)). So `controls.cloning` is
  nil. `/v1/live` itself accepts such a voice, as `{"id": "voice_…"}`, but for GPT-Live 1.1 the guide documents English
  accents only. With access it takes a recording of the speaker reading OpenAI's consent phrase (there is a Russian one)
  and a sample of the same person, 10–60 s, under 10 MiB; at most 20 voices.
- **A voice from a text description** is open to every API customer, free to make, up to 100, GPT-Live only. `script_hint`
  may be Russian text, so it is the likeliest way to a voice without an accent; it is not a copy of anyone, and the guide
  forbids asking for a named person. To make one, then add the returned `voice_…` ID in Settings → AI call:

  ```sh
  curl https://api.openai.com/v1/audio/voices -H "Authorization: Bearer $OPENAI_API_KEY" -H "Content-Type: application/json" \
    -d '{"type":"prompt","name":"Тихий","prompt":"A calm adult male voice, native Russian speaker, low pitch, unhurried.","script_hint":"Русский текст на несколько предложений…"}'
  ```

  OpenAI documents no way to list voices; `loadVoices` tries `GET /v1/audio/voices` and falls back to the built-in list.
  `DELETE /v1/audio/voices/{id}` deletes one.

## The call

- **One session after another** (`takeOver`). The new session gets the last 15,000 characters of the conversation in
  `session.input` (limit: 128 messages, 8,192 tokens). Microphone audio is held meanwhile and handed over. The same
  step serves a change of voice, a lost connection (six tries, about 30 s) and the session's end. Tone of voice and what
  the backend had read are not carried over, only the words.
- **Length.** The docs give no number, only `expires_at`; the app moves on in a quiet moment in the last two minutes.
- **Pauses.** `context.patient` sets `speech_eagerness: "low"` and asks for silence in the prompt. If the model refuses the
  field, the call goes on without it. The WebSocket has no idle timeout setting.
- **Barge-in.** GPT-Live stops by itself; there is no event, and nothing to report back. If over 0.5 s of speech is
  still queued when the caller's words (not "угу") are transcribed, the app drops it. It therefore reacts only as fast as
  the transcript arrives. OpenAI does not say how far ahead of playback the audio comes.
- **Errors** in words: bad key, no credit, spending limit, no access. A refused voice falls back to Marin.

## Price and data

- $0.05 a minute, silence included, plus the backend (`gpt-6-luna`: $0.10 / $0.50 per million tokens in / out) or the
  ChatGPT plan. [Pricing](https://developers.openai.com/api/docs/pricing.md#live-session-duration). Two sessions overlap for a moment at a change.
- `store: false`: no recording. Abuse-monitoring logs stay up to 30 days; not used for training
  ([data](https://developers.openai.com/api/docs/guides/your-data.md)). The delegation settings have no `store`, so how long the
  backend's responses are kept on the API key is not documented.

## Checked

Against the mock: greeting, tools, voice and manner in both brain modes, two changes at once, a refused voice, expiry, a
dropped and a dead connection, barge-in, patience, error texts, hang-up while connecting. The messages the app sends pass the
SDK's types; the code type-checks for iOS 18.

**Only a real call can show:** the sound and the accent in Russian, how long a change takes (0.6 s is the mock's own delay),
whether the new voice speaks first and a resumed one stays silent, whether 1.1 takes `speech_eagerness`, how well manner holds,
a real sign-in with the ChatGPT plan.

GPT-Live 1.2 costs the same and adds video, over WebRTC only. `gpt-realtime-2.1` has a numeric speed (0.25–1.5, between
turns), but its voice is also fixed once it has spoken.
