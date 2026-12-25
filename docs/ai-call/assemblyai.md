# AI call: AssemblyAI

Checked 2026-12-25. Code: `AssemblyAICall.swift`; mock: `Tools/ai-call/mocks/assemblyai.mjs`.
**No real call has been made** (no key).

## Not the Voice Agent API

It neither hears nor speaks Russian: 18 input and 6 output languages, Russian in neither list nor under
"coming soon" ([languages](https://www.assemblyai.com/docs/voice-agents/voice-agent-api/supported-languages.md)).
It is deprecated and closes on 2027-02-01; until then it runs "for existing customers while they migrate"
([changelog](https://www.assemblyai.com/changelog), 2026-10-28). So the phone joins the three services
AssemblyAI names as its replacement, on one key. This is a cascade, not speech-to-speech: the model reads a
transcript and does not hear tone.

| Part | What | Notes |
|---|---|---|
| Hears | `wss://streaming.eu.assemblyai.com/v3/ws`, `assemblyai-stt-3-7-realtime-agent` | [32 languages](https://www.assemblyai.com/docs/streaming/multilingual-transcription.md) with Russian; `language_codes=["ru"]` is a bias, English still passes. 16 kHz PCM in binary frames of 20–1000 ms. |
| Thinks | `https://llmgw.eu.assemblyai.com/v1/chat/completions`, `gemini-3.5-flash-lite`, fallback `claude-sonnet-4-6` | Any [gateway model](https://llm-gateway.assemblyai.com/v1/models) with `stream` and `tools`: `AssemblyTalk.brain`. See "The model". |
| Speaks | `wss://tts.eu.assemblyai.com/v1/ws`, `assemblyai-tts-1-1` | [25 languages](https://www.assemblyai.com/docs/tts/voices.md) with Russian. One `Generate` + `Flush` per sentence, 24 kHz PCM. |

- **Turns.** The model judges from the words whether a phrase is finished. Pause after a finished / unfinished
  phrase: 0.4 / 1.6 s, in a free conversation 2 / 6 s ([turn detection](https://www.assemblyai.com/docs/streaming/turn-detection.md)).
  If he goes on before the answer, the answer is dropped and both parts become one message.
- **Barge-in.** Any words but «угу», «да», «ага»… stop the speech (`Cancel`). The phone counts what was played,
  so the model's history and the transcript hold only what he heard (the cut sentence is estimated).
- **Limits.** Speech-to-text 3 h, speech 1 h or two silent minutes (`KeepAlive` every 50 s). A lost connection
  is opened again and the conversation, kept on the phone, goes on; up to 5 s of his speech waits meanwhile.
  A 5 s heartbeat shows a dead connection. New sessions per minute: 5 free, 200 paid.

## The model

Median time to the first word by AssemblyAI's own [measurements](https://llm-gateway.assemblyai.com/v1/models)
(two-minute transcripts): `gemini-3.5-flash-lite` 0.51 s at $0.33 / $2.75 per 1M tokens in / out, `claude-sonnet-4-6`
0.87 s at $3.30 / $16.50; quality scores 86 and 88. They cover neither Russian nor tools, so how well it picks notes is
still to be tried. `assemblyai-gemma-4-31b` is faster (0.12 s), but its 32k tokens do not hold a long call with notes.
The log has a line for each answer: end of turn, choosing tools, tools, first word, first sentence, voice.

## Voices

- `aai-kliment` is the only voice recorded in Russian that the documentation names; how it sounds is not
  described. The other six are English voices, which speak Russian "usually of lower quality".
- The [catalog](https://www.assemblyai.com/dashboard/text-to-speech/voices) (sign-in) has thousands of voices by
  language. No request that lists them is documented, so `loadVoices` returns the built-in list.
- A voice changes mid-call: a new speech session, the same conversation. If it is refused, the old one goes on
  and the model is told.
- No speed, emotion, style or SSML exists.

## A voice from a recording

- **It works in the live call**: these calls speak through the same text-to-speech that
  [cloned voices](https://www.assemblyai.com/docs/tts/cloned-voices.md) are made for. **Russian** is one of the
  languages to clone in: choose it in the dialog and speak Russian in the recording. Not heard yet.
- **It is made only in the dashboard**: [voice catalog](https://www.assemblyai.com/dashboard/text-to-speech/voices),
  Create voice clone. No request that creates or lists clones is documented, so `controls.cloning` is nil. The call takes
  the copy by its slug or ID as the voice. It must be created in the **EU** zone; the US zone's are not found here.
- 10–30 s of one person, quiet room, close microphone, best a WAV. Noise and manner are copied too.
- Consent: he attests in the dashboard that the speaker agreed, and accepts the biometric data terms in Data
  Controls. The app does neither for him.
- It lapses after **60 days**, for good, unless consent is renewed (`extend_biometric_consent=true`). That is a
  statement about the speaker, so the app does not send it; the log shows the last day.
- Deleted in the dashboard, or by `deleteVoice` (`ai-call --delete-voice SLUG`); the recording and the voice go from
  storage normally within two days. No plan is named as a condition; speech costs the same as with other voices.

## Price

Speech-to-text $0.45/h of open session ($0.0075/min); speech $15 per 1M characters; the model as above, cached input
a tenth ([pricing](https://www.assemblyai.com/llms/pricing.md)). Estimate, not measured: **about $0.02/min** (two
replies a minute, 300 characters each, 12k tokens of context), a little more if the cache does not work. The free credits do not
cover LLM Gateway.

## Retention

- AssemblyAI says it does not train on files sent to its European servers; that is why all three parts use the
  EU zone. The statement links to the pre-recorded API's page, so that it covers streaming is my reading.
- Streaming and speech keep nothing **if the account opted out of model training**: a switch in
  [Data Controls](https://www.assemblyai.com/docs/data-controls.md), paid accounts only. The API has no setting
  for it. Worth switching on.
- LLM Gateway stores no prompts or answers; Gemini runs on Google's Vertex with zero retention, Claude on Amazon
  Bedrock, which stores none either.
- Usage metadata stays. Every clip carries an inaudible watermark.

## Tested

- **Mock, written from the documentation:** greeting, tools, answer, goodbye; barge-in, also during a tool's answer;
  «угу» ignored; a turn cut too early; each connection dropped, a silent one replaced; 503s; a stream without
  content; voice change by hand and by the model, and a refused one; a copied voice, also without the terms accepted; deleting it;
  a bad key, no credit, no model; a quiet minute.
- **Real servers, with an invalid key:** all three hosts answer and refuse it as documented.

## Unverified

- How well it hears and speaks Russian, and the real delays. Published medians: 0.51 s to the model's first word, about 0.09 s
  to the first sound; add the pause above and the network.
- The shape of tool calls in a stream is not documented; OpenAI's is assumed. Calls go back to the model whole, with any
  extra fields; that the fallback accepts Gemini's is assumed too. If a stream gives neither text nor
  tools, the answer is asked for again in one piece.
- One support page says a key must be "generated for the EU region"; the zone pages do not. If LLM Gateway
  refuses a good key, that is the first suspect.
- An hour-long call, and speech-to-text's 60 s limit on one turn (documented for manual mode).
