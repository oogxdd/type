# AI call: ElevenLabs

Checked 2026-12-25. Code: `ElevenLabsCall.swift`. Mock: `node mocks/elevenlabs.mjs 8814`.
**No real call has been made**: there was no key. Everything below is from the documents or the mock.

**Choice.** ElevenAgents in Custom mode over a raw WebSocket, not Eleven Realtime Max. Both take any voice of the
account ([Realtime](https://elevenlabs.io/docs/eleven-agents/customization/realtime-models)), but Custom lets us
name the speaking model: v4 Turbo, documented for instant copies and for Russian. Realtime chooses the model
itself, is still being rolled out workspace by workspace, and is missing from the public OpenAPI file.

**A voice from a recording** ([instant cloning](https://elevenlabs.io/docs/eleven-creative/voices/voice-cloning/instant-voice-cloning),
[API](https://elevenlabs.io/docs/api-reference/voices/ivc/create)).
- *Plan:* Starter, $6 a month (first month $1), 10 voice slots. No separate price for a copy was found.
- *Recording:* 1–2 minutes of one clear voice; more than 2–3 adds little. ElevenLabs has seen excellent results from
  30 s; its website wants at least 10 s. MP3 at 192 kbps is advised, WAV "can cause problems". No size limit is
  documented; 25 MB is ours. The copy keeps the manner of the recording, noise included.
- *In the call, in Russian:* `POST /v1/voices/add` returns an ordinary voice ID, sent as `tts.voice_id`. v4 Turbo
  ["supports high-fidelity voice cloning"](https://elevenlabs.io/docs/overview/models) and
  [speaks any voice in 90+ languages](https://elevenlabs.io/docs/overview/capabilities/text-to-speech/eleven-v4).
  No page says "instant copy, in an agent, in Russian" in one sentence; it follows from these.
- *Consent:* the API has no consent field, so the app sends none. The website asks to confirm the right to the voice,
  and the [policy](https://elevenlabs.io/use-policy) demands the person's explicit consent and bans voices of
  anyone under 18. If the API answers `requires_verification`, the app says to verify on the website. Voices like a
  protected one can be refused.
- *Deleting:* `DELETE /v1/voices/{id}`, in Settings. A copy cannot be exported: keep the recording.
- *What ElevenLabs may do with it:* the [terms](https://elevenlabs.io/terms-of-use) take a perpetual, irrevocable licence to
  use recordings and voice models to provide and improve the services, but not to sell the voice on its own. Data it
  derives from a voice is kept up to 3 years after the last contact
  ([privacy](https://elevenlabs.io/privacy-policy)). Training can be switched off under "Data use", for later data only:
  do it before uploading.
- *Professional cloning* (Creator, $22 a month; 30 min to 3 h of audio; 3–6 h to train; a spoken check that the voice is
  yours) is closer to the original. It is made on the website; the app then lists it like any voice.

**Protocol** ([WebSocket](https://elevenlabs.io/docs/eleven-agents/api-reference/eleven-agents/websocket),
[agents](https://elevenlabs.io/docs/api-reference/agents/create), [overrides](https://elevenlabs.io/docs/eleven-agents/customization/personalization/overrides)).
`GET /v1/convai/conversation/get-signed-url` with the key gives a `wss` address, good for 15 minutes. PCM16
goes in at 16 kHz and out at 24 kHz. Tools run on the phone (`client_tool_call` → `client_tool_result`). On
`interruption` the app drops audio up to its `event_id`; the server knows what was heard and sends the
shortened reply.

**In the account.** The app makes one private agent, "Type Swift: AI call", and seven tools whose
descriptions end in "[Type Swift]". It finds them again by those names and updates them only when their
settings change. The prompt with the profile is sent with each call and is not stored in the agent. The key
needs ElevenAgents (write) and Voices (write).

**Models.** Scribe v3 Live, GPT-6 Luna (one constant, `llm`), Eleven v4 Turbo with expressive tags.

**Voice.**

| | When | How |
|---|---|---|
| Voice | mid-call | new connection with the conversation in its prompt |
| Speed 0.7–1.2 | mid-call | the same; v4 has no speed, so any speed but 1 uses Flash v2.5, without tags |
| Manner | mid-call | a note to the model, which uses words and tags such as [whispers] |

The list has 12 Russian library voices, then 6 of ElevenLabs' permanent "Infinity" voices; `loadVoices` adds the
account's own (copies first) and more Russian ones. The old default voices expire on 2026-12-31 and are left out. Free
accounts cannot use library voices through the API: a refused voice falls back to Talia, and the greeting says so.

**Price.** $0.08 a minute beyond the plan's minutes, plus the LLM at cost: about $0.08–0.09 (estimate).
Long silence is discounted. Double-price bursting is off. [Pricing](https://elevenlabs.io/pricing/agents)

**Limits.** A conversation lasts at most 2 hours (set; the default is 10 minutes). The agent speaks up after at
most 30 s of silence. In a free conversation the app sends `user_activity` after 15 s of quiet to prevent
that, turn-taking is "patient", and the model may call `skip_turn`. A lost connection is retried for 90 s
with the last 30 000 characters of conversation, no second greeting, and an unanswered question asked again.
What he says while a dead connection goes unnoticed (about 15 s) is lost.

**Retention.** Audio is not recorded, retention is 0 days, and the app deletes each conversation 2 s after it
ends, or at the next call. Left over: the LLM vendor sees the text; zero retention mode is for Enterprise
only; training use is turned off by hand in the account's data settings.

**Tested on the mock:** agent made once and reused (also after wiping the app's settings), greeting, tools,
barge-in, voice, speed and manner changes, a refused voice, lost and silent connections, a 45 s silence,
hanging up, deletion, errors 401, 402 and 403; copying a synthetic recording (m4a, WAV), calling with the copy,
deleting it, calling with the deleted one, and refusals by plan, protection, verification and key rights. Request bodies for creating the agent and tools were checked
against ElevenLabs' OpenAPI file.

**Unverified:** that the live service accepts all this; how like the original a copy sounds in a live Russian
call; whether m4a is taken (the formats are not listed); Russian recognition and sound; delay; whether
`user_activity` really keeps the agent quiet; how often it pings; deletion right after a call; how it
takes 5 s of buffered audio at once; the close reason for a refused voice; whether Luna uses tags with taste.
