# ai-call: the phone's AI call on a Mac

Compiles the app's own provider files (`Sources/TypeApp/*Call.swift`,
`AICall*.swift`) with stand-ins for the core and the phone's sign-in, so a
protocol can be checked in seconds without a phone. It reads made-up notes
(`notes/`), never the owner's, unless `AI_CALL_NOTES` names a folder.

```sh
./build.sh                                   # ~10 s → build/ai-call
say -v Milena -o build/q.aiff "Что я писал про ржаной хлеб?"
./ai-call --model grok-voice-latest --say build/q.aiff --seconds 25 --out build/reply.wav
./ai-call --model gemini-4-live --voices     # the account's voices
./ai-call --model elevenlabs --clone Мой=voice.m4a   # a voice from a recording; prints its ID
./ai-call --model elevenlabs --mic           # talk (headphones, or --echo-cancellation)
```

`--say` repeats; each question waits `--gap` seconds (6). `--change 12=NAME`
asks for another voice 12 s into the call. `--voice`, `--speed`, `--style` set
it from the start. `--patient` waits out long pauses, as a free conversation does. Output: a timed log, how long each answer took, the
transcript, and the speech as a WAV file.

Keys: `OPENAI_API_KEY`, `XAI_API_KEY`, `GOOGLE_API_KEY`, `ELEVENLABS_API_KEY`,
`MISTRAL_API_KEY`, `ASSEMBLYAI_API_KEY`, `INWORLD_API_KEY` in the environment or
in `~/.config/type-ai-call/keys.env` (`NAME=value` lines, mode 600). Never in
this repository.

Without a key: `AI_CALL_MOCK_PORT=8801 ./ai-call …` sends every request to a
server on this computer. `mocks/*.mjs` are such servers, one per vendor
(`node mocks/grok.mjs 8801`; they use the repository's `ws` package).

`./test.sh` (~25 s) checks the free conversation, its memory and the privacy marks:
[docs/ai-call/talks.md](../../../../docs/ai-call/talks.md).
