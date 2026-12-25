// A stand-in for Inworld's Realtime API and its voices (list, copy, delete), written from
// docs.inworld.ai (2026-12-25). node mocks/inworld.mjs PORT
//
// The first part of the key picks what happens, so calls can run side by side:
//   INWORLD_API_KEY=ok:x      greets, answers the first question through a tool
//   …=long:x     the answer is 8 s of speech sent at once (to talk over it)
//   …=slow:x     the answer is still being made when he talks over it
//   …=drop:x     the line breaks after the first answer
//   …=gone:x     the same, and the server is down from then on
//   …=quiet:x    greets and never says anything again
//   …=badkey:x …=nocredit:x   refused at the door (401, 402)
//   …=nomodel:x  refuses the settings    …=failing:x  no answer ever succeeds
//   …=readonly:x a key that may not change voices
//   …=mute:x     an error instead of the greeting, and nothing else
import { createRequire } from "node:module"
import http from "node:http"
const require = createRequire(import.meta.url)
const { WebSocketServer } = require("ws")
const port = Number(process.argv[2] ?? 8817)
const tone = seconds => Buffer.from(Int16Array.from({ length: 24000 * seconds }, (_, i) => 6000 * Math.sin(i / 12)).buffer).toString("base64")
const modeOf = request => {
  const [scheme, value] = (request.headers.authorization ?? "").split(" ")
  return scheme === "Basic" ? Buffer.from(value ?? "", "base64").toString().split(":")[0] : "badkey"
}
const connections = {} // per mode, to see the second one after a drop

// What the documents allow, so a misspelt field shows.
const allowed = {
  session: ["type", "model", "instructions", "output_modalities", "audio", "text_generation_config", "tools", "tool_choice", "providerData"],
  input: ["format", "transcription", "turn_detection"], output: ["model", "voice", "speed", "format"],
  providerData: ["stt", "tts", "memory", "auto_tool_response"],
  stt: ["end_of_turn_confidence_threshold", "vad_threshold", "min_end_of_turn_silence", "max_turn_silence"],
  tts: ["segmenter_strategy", "steering_handling", "language", "delivery_mode"],
  memory: ["enabled", "turn_interval", "max_memory_length", "max_transcript_items", "max_facts", "trim_after_summarize"],
}
function problems(s) {
  const wrong = []
  const check = (name, object) => { for (const k of Object.keys(object ?? {})) if (!allowed[name].includes(k)) wrong.push(`${name}.${k}`) }
  check("session", s); check("input", s.audio?.input); check("output", s.audio?.output); check("providerData", s.providerData)
  for (const k of ["stt", "tts", "memory"]) check(k, s.providerData?.[k])
  const { speed } = s.audio?.output ?? {}
  if (speed !== undefined && (speed < 0.25 || speed > 1.5)) wrong.push("speed " + speed)
  const { min_end_of_turn_silence: min = 480, max_turn_silence: max = 1500 } = s.providerData?.stt ?? {}
  if (min < 20 || max > 5000 || min > max) wrong.push("silence")
  return wrong
}

const voices = [
  { voiceId: "mock__my_voice", displayName: "Мой голос", source: "IVC", gender: "male" },
  ...["Alyona", "Gleb", "Ruslan"].map(v => ({ voiceId: v, displayName: v, source: "SYSTEM", gender: "", languageCode: "ru-RU" })),
  { voiceId: "Zinaida", displayName: "Zinaida", source: "SYSTEM", gender: "female", languageCode: "ru-RU" },
]
// Checks a recording sent for copying as the documents ask: WAV, 3–30 s.
function recording(data) {
  const wav = Buffer.from(data ?? "", "base64")
  if (wav.toString("latin1", 0, 4) !== "RIFF" || wav.toString("latin1", 8, 16) !== "WAVEfmt ") return { error: "not a WAV" }
  const rate = wav.readUInt32LE(24), length = wav.readUInt32LE(40)
  if (length !== wav.length - 44) return { error: "wrong length in the header" }
  let peak = 0
  for (let i = 44; i + 1 < wav.length; i += 2) peak = Math.max(peak, Math.abs(wav.readInt16LE(i)))
  const seconds = length / 2 / rate
  return { rate, seconds, peak, error: seconds < 3 || seconds > 30 ? "length" : null }
}
const server = http.createServer(async (request, response) => {
  const url = new URL(request.url, "http://mock"), mode = modeOf(request)
  let body = ""
  for await (const piece of request) body += piece
  const answer = (status, object) => {
    console.log(request.method, decodeURIComponent(url.pathname + url.search), status)
    response.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(object))
  }
  if (mode === "badkey") return answer(401, { code: 16, message: "refused" })
  if (request.method !== "GET" && mode === "readonly") return answer(403, { code: 7,
    message: "API key has insufficient access level for 'voices' in workspace 'mock'. Current access level in API key: read (r). Required access level: write (rw).", details: [] })
  if (request.method === "POST" && url.pathname === "/voices/v1/voices:clone") {
    const asked = JSON.parse(body), heard = recording(asked.voiceSamples?.[0]?.audioData)
    console.log("recording", heard, "fields", Object.keys(asked).join())
    if (heard.error || !asked.displayName) return answer(400, { code: 3, message: `bad request: ${heard.error}` })
    const voice = { voiceId: `mock__copy_${voices.length}`, displayName: asked.displayName, source: "IVC", gender: "" }
    voices.unshift(voice)
    return answer(200, { voice, audioSamplesValidated: [{ errors: [], warnings: [] }] })
  }
  if (request.method === "DELETE" && url.pathname.startsWith("/voices/v1/voices/")) {
    const at = voices.findIndex(v => v.source !== "SYSTEM" && v.voiceId === decodeURIComponent(url.pathname.split("/").pop()))
    if (at < 0) return answer(404, { code: 5, message: "voice not found" })
    voices.splice(at, 1)
    return answer(200, {})
  }
  if (url.pathname !== "/voices/v1/voices") return answer(404, { code: 5, message: "no such page" })
  const second = url.searchParams.get("pageToken") === "1-3"
  answer(200, { voices: second ? voices.slice(3) : voices.slice(0, 3), totalSize: voices.length, nextPageToken: second ? "" : "1-3" })
})
const sockets = new WebSocketServer({ noServer: true })
server.on("upgrade", (request, socket, head) => {
  const url = new URL(request.url, "http://mock"), mode = modeOf(request)
  const good = url.pathname === "/api/v1/realtime/session" && url.searchParams.get("key") && url.searchParams.get("protocol") === "realtime"
  const refusal = !good ? "404 Not Found" : mode === "gone" && connections.gone ? "503 Service Unavailable" : { badkey: "401 Unauthorized", nocredit: "402 Payment Required" }[mode]
  if (refusal) { console.log(mode, "refused", refusal); return socket.end(`HTTP/1.1 ${refusal}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`) }
  sockets.handleUpgrade(request, socket, head, ws => talk(ws, mode, connections[mode] = (connections[mode] ?? 0) + 1))
})

function talk(ws, mode, nth) {
  const log = (...a) => console.log(`${mode}#${nth}`, ...a)
  const send = e => ws.send(JSON.stringify({ event_id: "e", ...e }))
  const error = (type, code, message, param) => send({ type: "error", error: { type, code, message, param } })
  let voice = "", answers = 0, loud = false, quietFor = 0, turns = 0, toolsOpen = 0, count = 0, making = null
  log("connect")
  send({ type: "session.created", session: { id: "s" } })

  const say = (text, seconds) => {
    const response_id = `resp_${++count}`, item_id = `item_${count}`
    send({ type: "response.created", response: { id: response_id, status: "in_progress" } })
    if (mode === "failing") return send({ type: "response.done", response: { id: response_id, status: "failed", status_details: { error: { message: "upstream timeout" } } } })
    log(`says in ${voice}: ${text}`)
    // A direction split between fragments, as a language model may stream it.
    for (const delta of ["[speak so", "ftly] ", text.slice(0, 5), text.slice(5)])
      send({ type: "response.output_audio_transcript.delta", response_id, item_id, content_index: 0, delta })
    const audio = () => send({ type: "response.output_audio.delta", response_id, item_id, content_index: 0, delta: tone(0.5) })
    if (mode === "slow" && seconds > 1) {
      making = { timer: setInterval(audio, 400), stop() {
        clearInterval(making.timer); making = null
        audio(); audio() // Already on the way.
        send({ type: "response.done", response: { id: response_id, status: "cancelled" } })
      } }
      return
    }
    for (let i = 0; i < seconds * 2; i++) audio()
    send({ type: "response.done", response: { id: response_id, status: "completed" } })
  }
  const call = (...names) => {
    const response_id = `resp_${++count}`
    send({ type: "response.created", response: { id: response_id, status: "in_progress" } })
    names.forEach(([name, args], i) => {
      toolsOpen++
      send({ type: "response.function_call_arguments.done", response_id, item_id: `call_${count}_${i}`, output_index: i, call_id: `${count}_${i}`, name, arguments: args })
    })
    send({ type: "response.done", response: { id: response_id, status: "completed" } })
  }
  const respond = () => {
    if (voice.startsWith("mock__") && !voices.some(v => v.voiceId === voice)) {
      send({ type: "response.created", response: { id: `resp_${++count}` } })
      return send({ type: "response.done", response: { id: `resp_${count}`, status: "failed", status_details: { error: { message: `voice ${voice} not found` } } } })
    }
    if (toolsOpen) log("PROBLEM: asked to answer before all the tools were back")
    if (mode === "mute") return error("server_error", "insufficient_credit", "No credit left")
    if (nth > 1) say("Продолжаем. ", 1)
    else if (!answers++) say("Привет, слушаю. ", 1)
    else { say("Хлеб поднялся. ", mode === "long" ? 8 : 2); if (["drop", "gone"].includes(mode)) setTimeout(() => ws.terminate(), 300) }
  }

  ws.on("close", code => { clearInterval(making?.timer); log("closed", code) })
  ws.on("message", raw => {
    const e = JSON.parse(raw)
    if (e.type === "input_audio_buffer.append") {
      const pcm = Buffer.from(e.audio, "base64")
      let peak = 0
      for (let i = 0; i + 1 < pcm.length; i += 2) peak = Math.max(peak, Math.abs(pcm.readInt16LE(i)))
      quietFor = peak > 500 ? 0 : quietFor + pcm.length / 48
      if (peak > 500 && !loud) { loud = true; send({ type: "input_audio_buffer.speech_started", audio_start_ms: 0 }); making?.stop() }
      if (loud && quietFor > 480) {
        loud = false
        send({ type: "input_audio_buffer.speech_stopped", audio_end_ms: 0 })
        if (mode === "quiet") return
        send({ type: "conversation.item.input_audio_transcription.completed", item_id: "u", transcript: `Вопрос ${++turns}.` })
        // Two tools at once: one answer must follow, not two.
        if (turns === 1 && nth === 1) call(["search_notes", '{"query":"хлеб"}'], ["recent_notes", ""])
        else if (turns === 2 && nth === 1) call(["change_voice", '{"voice":"Алёна","speed":0.8,"style":"тише и медленнее"}'])
        else respond()
      }
      return
    }
    log(JSON.stringify(e).replace(/"instructions":"(.*?[^\\])"/, (_, t) => `"instructions":"(${t.length}) …${t.slice(-150)}"`)
      .replace(/"tools":\[.*?\],"/, '"tools":[…],"').slice(0, 1500))
    if (e.type === "session.update") {
      const wrong = problems(e.session)
      if (wrong.length) log("PROBLEM: not in the documents:", wrong.join(", "))
      if (mode === "nomodel") return error("invalid_request_error", "invalid_value", "Unknown model", "session.model")
      voice = e.session.audio?.output?.voice ?? voice
      send({ type: "session.updated", session: e.session })
      if (nth === 1 && mode === "drop" && e.session.model)
        send({ type: "session.updated", session: { ...e.session, providerData: { memory: { state: { version: 1, facts: ["Печёт хлеб."], summary: "Говорили о хлебе." } } } } })
    }
    if (e.type === "conversation.item.create" && e.item.type === "function_call_output") toolsOpen--
    if (e.type === "response.create") respond()
  })
}
server.listen(port, "127.0.0.1", () => console.log("mock on", port))
