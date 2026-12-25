// A stand-in for Grok Voice, after docs/ai-call/xai.md: greets, answers the
// first question through two tools at once and the later ones at length,
// hears speech by loudness, stops when talked over. Each voice is a tone of
// its own pitch. Prints every event it gets except audio.
//
//   node mocks/grok.mjs 8812
//   XAI_API_KEY=mock-locked AI_CALL_MOCK_PORT=8812 ./ai-call --model grok-voice-latest …
//
// The key picks what goes wrong (several at once: mock-tool-locked), so one
// server serves several tests:
//   mock          nothing                 mock-tool     2nd answer calls change_voice
//   mock-locked   the voice never changes in a connection
//   mock-novoice  refuses all but Lux     mock-nosilence no silence_duration_ms
//   mock-cut      drops the 1st connection after 9 s, in mid-answer
//   mock-max      ends the 1st session with max_duration
//   mock-silent   the 1st connection never confirms the session
//   mock-lost     an answer talked over never gets its response.done
//   mock-resume   he goes on after the pause: the same turn, its transcript again
//   mock-credit   403 to the call only    mock-badkey   400 to everything
import http from "node:http"
import { createRequire } from "node:module"
const { WebSocketServer } = createRequire(import.meta.url)("ws")
const port = Number(process.argv[2] ?? 8812)
const RATE = 24000, CHUNK = RATE / 10
const voices = ["nlbqfwie", "lux", "luna", "liora", "sal", "ara", "eve", "leo", "rex", "nova-new"]
const pitch = id => 200 + 40 * Math.max(0, voices.indexOf(id))
const connections = {}
const has = (key, flag) => key.split("-").includes(flag)
const keyOf = request => (request.headers.authorization ?? "").replace("Bearer ", "")

const server = http.createServer((request, response) => {
  const reply = (status, body) => response.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(body))
  const key = keyOf(request)
  console.log(key, request.method, request.url)
  if (has(key, "badkey")) return reply(400, { code: "invalid-argument", error: "Incorrect API key provided." })
  if (request.url.startsWith("/v1/tts/voices")) {
    return reply(200, { voices: voices.slice(1).map(id => ({ voice_id: id, name: id[0].toUpperCase() + id.slice(1), language: "en" })) })
  }
  if (request.method === "DELETE") {
    if (request.url === "/v1/custom-voices/nlbqfwie") return reply(200, { deleted: true })
    return reply(404, { code: "not-found", error: "Voice not found" })
  }
  if (request.url.startsWith("/v1/custom-voices")) {
    if (has(key, "novoice")) return reply(403, { code: "forbidden", error: "Not available in your region." })
    return reply(200, { voices: [{ voice_id: "nlbqfwie", name: "Мой голос", gender: "male" }], pagination_token: null })
  }
  reply(404, { error: "not found" })
})
const sockets = new WebSocketServer({ noServer: true })
server.on("upgrade", (request, socket, head) => {
  const key = keyOf(request)
  const refused = { "mock-badkey": "400 Bad Request", "mock-credit": "403 Forbidden" }[key]
  if (refused) return socket.end(`HTTP/1.1 ${refused}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n`)
  if (!request.url.startsWith("/v1/realtime?model=grok-voice")) return socket.end("HTTP/1.1 404 Not Found\r\n\r\n")
  sockets.handleUpgrade(request, socket, head, ws => talk(ws, key))
})

function talk(ws, key) {
  const n = connections[key] = (connections[key] ?? 0) + 1
  const tag = `${key}#${n}`
  const log = (...parts) => console.log(tag, ...parts)
  const send = event => { if (ws.readyState === 1) ws.send(JSON.stringify(event)) }
  const error = (code, message) => { log("ERROR", code, message); send({ type: "error", error: { type: "invalid_request_error", code, message } }) }
  let session = { voice: "eve", turn_detection: { type: "server_vad" } }
  let ids = 0, turns = 0, answered = false
  let answer = null          // { id, item, timer, sent } while one is being spoken
  let ended = new Set()      // items whose answer is over
  let speech = null          // { item, quiet, stopped }
  const open = new Set()     // tool calls without a result
  log("connect")
  send({ type: "session.created", session: { id: tag, model: "grok-voice-latest" } })
  send({ type: "conversation.created", conversation: { id: "conv_" + tag } })
  send({ type: "ping", ping_timestamp: 7 })
  if (n === 1 && has(key, "cut")) setTimeout(() => { log("cut"); ws.terminate() }, 9000)
  // Flat, as xAI's own iOS sample reads it.
  if (n === 1 && has(key, "max")) setTimeout(() => { send({ type: "error", code: "max_duration", message: "Max duration" }); ws.close() }, 7700)

  function done(status) {
    const { id, item, timer } = answer
    clearInterval(timer)
    answer = null
    ended.add(item)
    send({ type: "response.done", response: { id, status } })
  }
  function begin() {
    answer = { id: `resp_${++ids}`, item: `msg_${ids}`, sent: 0 }
    send({ type: "response.created", response: { id: answer.id, status: "in_progress" } })
    return answer
  }
  // Speech comes four times faster than it sounds.
  function say(text, seconds, calls = []) {
    const { id, item } = begin()
    const words = text.split(/(?<= )/), chunks = Math.round(seconds * 10 / (session.audio?.output?.speed ?? 1))
    const step = 2 * Math.PI * pitch(session.voice) / RATE
    answer.timer = setInterval(() => {
      if (words.length) send({ type: "response.output_audio_transcript.delta", response_id: id, item_id: item, delta: words.shift() })
      const from = answer.sent++ * CHUNK
      const pcm = Int16Array.from({ length: CHUNK }, (_, i) => 6000 * Math.sin((from + i) * step))
      send({ type: "response.output_audio.delta", response_id: id, item_id: item, delta: Buffer.from(pcm.buffer).toString("base64") })
      if (answer.sent < chunks) return
      if (words.length) send({ type: "response.output_audio_transcript.delta", response_id: id, item_id: item, delta: words.join("") })
      for (const [name, args] of calls) {
        const call_id = `call_${++ids}`
        open.add(call_id)
        send({ type: "response.function_call_arguments.done", response_id: id, call_id, name, arguments: JSON.stringify(args) })
      }
      done("completed")
    }, 25)
  }
  function reply() {
    if (turns === 1 && n === 1) say("Сейчас посмотрю. ", 0.5, [["search_notes", { query: "хлеб" }], ["recent_notes", { days: 3 }]])
    else if (turns === 2 && has(key, "tool")) say("Меняю. ", 0.3, [["change_voice", { voice: "Luna", speed: 0.8 }]])
    else say(`Ответ ${turns}: длинный рассказ про хлеб, закваску и старую печь. `, 6)
  }
  function hear(pcm) {
    let peak = 0
    for (let i = 0; i + 1 < pcm.length; i += 2) peak = Math.max(peak, Math.abs(pcm.readInt16LE(i)))
    if (peak > 500) {
      if (!speech) speech = { item: `user_${++ids}`, quiet: 0, stopped: true }
      if (speech.stopped) {
        clearTimeout(speech.commit)
        speech.stopped = false
        log("speech started")
        send({ type: "input_audio_buffer.speech_started", item_id: speech.item })
        if (answer && has(key, "lost")) { clearInterval(answer.timer); ended.add(answer.item); answer = null }
        else if (answer) {
          // One more piece was on its way already.
          send({ type: "response.output_audio.delta", response_id: answer.id, item_id: answer.item, delta: Buffer.alloc(CHUNK * 2, 1).toString("base64") })
          done("cancelled")
        }
      }
      speech.quiet = 0
      return
    }
    if (!speech || speech.stopped) return
    speech.quiet += pcm.length / 2 / RATE * 1000
    const patience = session.turn_detection.silence_duration_ms ?? 700
    if (speech.quiet < patience) return
    speech.stopped = true
    log(`speech stopped after ${Math.round(speech.quiet)} ms of silence`)
    const { item } = speech
    send({ type: "input_audio_buffer.speech_stopped", item_id: item })
    const heard = text => send({ type: "conversation.item.input_audio_transcription.completed", item_id: item, status: "completed", transcript: text })
    if (has(key, "resume") && turns === 0) heard("Вопрос.")
    turns++
    setTimeout(() => { if (speech?.stopped) reply() }, 50)
    speech.commit = setTimeout(() => {
      send({ type: "input_audio_buffer.committed", item_id: item })
      speech = null
      // Later than the answer's first words.
      setTimeout(() => heard(has(key, "resume") ? "Вопрос, и ещё вот что." : `Вопрос ${turns}.`), 300)
    }, has(key, "resume") ? 3000 : 300)
  }
  ws.on("message", raw => {
    const e = JSON.parse(raw)
    if (e.type === "input_audio_buffer.append") return hear(Buffer.from(e.audio, "base64"))
    if (e.type === "session.update") {
      const { instructions, tools, ...rest } = e.session
      log("session.update", JSON.stringify(rest), `${instructions.length} characters, ${tools.length} tools`)
      const before = instructions.split("Расшифровка его начала")[1]
      if (before) log("resumed with:", JSON.stringify(before))
      if (n === 1 && has(key, "silent")) return
      if (has(key, "nosilence") && rest.turn_detection.silence_duration_ms) return error("unknown_parameter", "Unknown parameter: session.turn_detection.silence_duration_ms")
      if (has(key, "novoice") && rest.voice !== "lux") return error("invalid_value", `Voice ${rest.voice} not found`)
      const voice = has(key, "locked") && answered ? session.voice : rest.voice
      session = { ...rest, voice }
      send({ type: "session.updated", session })
      return
    }
    log(JSON.stringify(e).slice(0, 300))
    if (e.type === "response.create") {
      if (e.response?.instructions) log("asked with:", JSON.stringify(e.response.instructions.slice(-330)))
      if (answer) return error("conversation_already_has_active_response", "A response is in progress")
      if (open.size) error("mock", "response.create before all tool results")
      say(answered || n > 1 ? `Ответ ${turns}, голос ${session.voice}. ` : "Привет, слушаю. ", 2)
      answered = true
    }
    if (e.type === "conversation.item.create" && e.item.type === "function_call_output" && !open.delete(e.item.call_id)) error("mock", "Unknown call_id")
    if (e.type === "conversation.item.truncate") {
      if (!ended.has(e.item_id)) return error("mock", "Truncated an answer that has not ended")
      send({ type: "conversation.item.truncated", item_id: e.item_id, content_index: 0, audio_end_ms: e.audio_end_ms })
    }
  })
  ws.on("close", code => { clearInterval(answer?.timer); log("closed", code) })
}
server.listen(port, "127.0.0.1", () => console.log("mock on", port))
