# AI call: xAI Grok Voice

`GrokCall.swift`, model `grok-voice-latest` (Grok Voice 3.0 today). Checked against
xAI's documentation on 2026-12-25. **No real call has been made yet: there was no key.**

Sources: [guide](https://docs.grok.com/developers/model-capabilities/audio/speech-to-speech),
[event reference](https://docs.grok.com/developers/rest-api-reference/inference/voice#realtime)
([schema](https://docs.grok.com/voice-realtime.ws.json)),
[voices](https://docs.grok.com/developers/model-capabilities/audio/text-to-speech#voices),
[limits](https://docs.grok.com/developers/models/speech-to-speech),
[prices](https://docs.grok.com/developers/pricing), [retention](https://docs.grok.com/developers/faq/security),
xAI's [iOS sample](https://github.com/xai-org/xai-cookbook/tree/main/examples/voice-agent-mobile/swift).
docs.x.ai now redirects to docs.grok.com and the API is documented at `api.grok.com`; `api.x.ai` answered the same.

## Protocol

- `wss://api.grok.com/v1/realtime?model=…`, Bearer key, close to OpenAI Realtime. `session.update` →
  `session.updated` → `response.create` for the greeting. PCM 24 kHz both ways, `language_hint: "ru"`.
- Tools: one `response.create` after **all** results of an answer; none while he is talking.
- Barge-in: with `server_vad` xAI stops its answer itself. We flush, drop what still arrives of that answer and
  send `conversation.item.truncate` with the time that had sounded (by the clock). `response.cancel` is not sent:
  Pipecat saw it [kill the next answer](https://github.com/pipecat-ai/pipecat/pull/6393).
- Patient mode: `silence_duration_ms: 2500`. The July 2026 guide allowed 0–10,000; **the current one no longer
  lists it**, while Pipecat still has it. The log's `Session started … silence …` shows what xAI echoed. If it is
  refused, the call goes on with xAI's own. `idle_timeout_ms` (makes the model prompt him) stays unset.
- Limits: 120 minutes a session. On `max_duration`, `timeout` or a lost connection the call reconnects (six tries,
  about 30 s of waiting) with the last 12,000 characters of transcript in the instructions, does not greet again,
  and says his unfinished turn again (up to 30 s of audio). What the tools returned earlier is not carried over.
- xAI's own `resumption` is not used: it keeps the turns on their side, and
  [Pydantic AI](https://pydantic.dev/docs/ai/api/realtime/xai/) reports that it leaves things out. That source
  also calls truncation unreliable.

## Voice

| What | When |
|---|---|
| 28 built-in voices, any language; own cloned voices (`GET /v1/custom-voices`) | start and mid-call |
| Speed 0.7–1.5 | start and mid-call |
| Manner | no: xAI says the prompt decides the words, not the sound |

- The documentation does not say whether the voice is locked during a session. xAI's iOS sample changes it with
  `session.update` in mid-call, so we do too. If `session.updated` names another voice, or there is an error about
  the voice, the call reconnects with the new one; if xAI refuses it there too, the old voice returns and says so.
  If xAI echoed the new voice but kept the old sound, we would not notice.
- Character is xAI's wording; gender was judged from the pitch of its samples. No voice is described as Russian;
  Eve and Leo have a British accent, Rigel Australian, Naksh Indian (in English at least).

### A copy of a voice from a file: closed

- **The API** (`POST /v1/custom-voices`, a file of up to 120 s) needs an
  [Enterprise contract](https://docs.grok.com/developers/model-capabilities/audio/custom-voices); others get 403.
  So `controls.cloning` is nil.
- **The console** (console.x.ai → Voice Library) is free, up to 30 voices, but the speaker reads a passphrase aloud and
  is compared with the recording. xAI: "You can't clone a voice from a pre-existing recording, and you can't clone
  someone else's voice" ([news, 30 April 2026](https://grok.com/news/grok-custom-voices)). Only his own voice, live.
- **Region:** the United States without Illinois. How that is enforced, and whether a copy made there can be used
  from elsewhere, is not stated.
- **In the live call:** yes. The guide shows a copy's ID as `voice` in the realtime `session.update`, "exactly like a
  built-in voice", at no extra charge. Russian: the live call lists it and copies are promised "multilingual output",
  but nothing names Russian for copies.
- Quality: "about a minute" of speech is enough for them; 90–120 s is advised, under 30 s "may lack detail".
- A copy made in the console appears in Settings after the voices are loaded (or by its ID). `DELETE
  /v1/custom-voices/{id}` removes the voice and its audio (`ai-call --delete-voice ID`). Until then xAI keeps the
  recording; its terms could not be opened from here (HTTP 403), so what else it may do with it is unchecked.

## Price, retention

- $0.08 a minute of **session**, silence included: $2.40 for 30 minutes, $4.80 an hour. Text items cost $0.004
  each; we send none.
- Requests are kept 30 days for abuse checks, not used for training. No per-call switch: only Zero Data Retention
  for the whole team (Console → Team Settings), where offered.

## Tested

`mocks/grok.mjs` (port 8812; its header lists the faults): greeting, two tools at once, barge-in, patient pause,
voice and speed in mid-call with and without a locked voice, refused voice, refused silence, dropped connection,
outage, `max_duration`, a server that never answers, no credit, voice list, a copied voice's ID in the call and its
deletion. This shows that the code follows the
documentation as read, not that xAI accepts it. From the real servers only the refusal of a wrong key was seen
(HTTP 400).

To check with a key: Russian, the voice change by ear, the silence setting, truncation errors in the log, whether
no-credit really arrives as 403.
