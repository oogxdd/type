// A stand-in for Grok Voice: greets, answers the first question through a
// tool, prints every event it gets except audio. node mocks/grok.mjs PORT
import { createRequire } from "node:module"
const require = createRequire(import.meta.url)
const { WebSocketServer } = require("ws")
const port = Number(process.argv[2] ?? 8801)
const tone = Buffer.from(Int16Array.from({ length: 12000 }, (_, i) => 6000 * Math.sin(i / 12)).buffer).toString("base64")
new WebSocketServer({ port }).on("connection", (ws, request) => {
  console.log("connect", request.url, Object.keys(request.headers).filter(h => h.startsWith("auth")))
  const send = e => ws.send(JSON.stringify(e))
  let audio = 0, asked = false
  const say = text => {
    send({ type: "response.output_audio_transcript.delta", delta: text })
    send({ type: "response.output_audio.delta", delta: tone })
    send({ type: "response.done", response: { status: "completed" } })
  }
  ws.on("message", raw => {
    const e = JSON.parse(raw)
    if (e.type === "input_audio_buffer.append") {
      const pcm = Buffer.from(e.audio, "base64")
      let peak = 0
      for (let i = 0; i + 1 < pcm.length; i += 2) peak = Math.max(peak, Math.abs(pcm.readInt16LE(i)))
      if (peak > 500 && !audio) { audio = 1; send({ type: "input_audio_buffer.speech_started" }) }
      if (peak < 50 && audio && !asked) {
        asked = true
        send({ type: "conversation.item.input_audio_transcription.completed", transcript: "вопрос" })
        send({ type: "response.function_call_arguments.done", call_id: "1", name: "search_notes", arguments: '{"query":"хлеб"}' })
        send({ type: "response.done", response: { status: "completed" } })
      }
      return
    }
    console.log(JSON.stringify(e).slice(0, 400))
    if (e.type === "session.update") send({ type: "session.updated", session: e.session })
    if (e.type === "response.create") say(asked ? "Хлеб поднялся. " : "Привет. ")
  })
}).on("listening", () => console.log("mock on", port))
