// A stand-in for Mistral: realtime transcription with turn detection,
// streamed chat with tools, realtime speech, the voice list. Written from
// docs.mistral.ai as of 2026-12-25 and strict about what those pages forbid.
//   node mocks/mistral.mjs PORT "first turn|second turn|…"
// The turns are what it "hears", one per stretch of sound. Faults, by
// environment: STATUS=401 (refuse everything), CHAT=429 (refuse the first two
// answers), CHAT=402 (refuse every answer after the greeting), DROP=8 (cut the
// hearing once, 8 s in), MUTE=1 (cut the voice after its first sentence),
// NOFLUSH=1 (never confirm a flush). HISTORY=1 prints the messages. A turn
// with "запрет" gets an answer whose second sentence the voice refuses.
// Copied voices live as long as the server; SAMPLE=file keeps the recording.
import { createRequire } from "node:module"
import { writeFileSync } from "node:fs"
import http from "node:http"
const require = createRequire(import.meta.url)
const { WebSocketServer } = require("ws")
const port = Number(process.argv[2] ?? 8815)
const turns = (process.argv[3] ?? "Что я писал про хлеб?").split("|")
const { STATUS, CHAT, DROP, MUTE, NOFLUSH } = process.env
const started = Date.now()
const log = (...a) => console.log(((Date.now() - started) / 1000).toFixed(2), ...a)
const sleep = ms => new Promise(r => setTimeout(r, ms))
let busy = CHAT === "429" ? 2 : 0, dropped = false, muted = false, turn = 0

const voices = new Map([["voice_3132", "Tatiana"], ["voice_3156", "Dmitri"], ["voice_447", "Margaret"]])
const only = (o, keys) => Object.keys(o).filter(k => !keys.includes(k))

function hear(ws) {
  const send = e => ws.readyState === 1 && ws.send(JSON.stringify(e))
  let options = null, audio = false, time = 0, state = "waiting", silent = 0, left = [], due = []
  send({ type: "session.created", session: { audio_format: { encoding: "pcm_s16le", sample_rate: 16000 } } })
  const timer = DROP && !dropped && setTimeout(() => { dropped = true; log("dropping the hearing"); ws.terminate() }, DROP * 1000)
  ws.on("close", () => clearTimeout(timer))
  const deliver = all => {
    while (due.length && (all || due[0].at <= time)) send({ type: "transcription.text.delta", text: due.shift().text })
  }
  ws.on("message", raw => {
    const e = JSON.parse(raw)
    if (e.type === "session.update") {
      log("hearing", JSON.stringify(e.session))
      const extra = only(e.session, ["audio_format", "target_streaming_delay_ms", "language", "languages", "context_bias", "diarize", "turn_detection"])
      const t = { start_threshold: .5, eager_end_threshold: .5, end_threshold: .33, min_silence_ms: 500, end_timeout_ms: 3000, ...e.session.turn_detection }
      const error = audio ? "Session fields cannot be changed after audio has started."
        : extra.length ? "Extra inputs are not permitted: " + extra
        : e.session.language && e.session.languages ? "language and languages are mutually exclusive"
        : !(t.start_threshold >= t.eager_end_threshold && t.eager_end_threshold > t.end_threshold && t.end_timeout_ms >= t.min_silence_ms) ? "bad thresholds" : null
      if (error) return send({ type: "error", error: { message: error, code: 3000 } })
      options = t
      return send({ type: "session.updated", session: { ...e.session, turn_detection: t } })
    }
    if (e.type === "input_audio.flush_now") {
      deliver(true)
      if (!NOFLUSH) send({ type: "transcription.flush_done" })
      return
    }
    if (e.type !== "input_audio.append") return log("hearing: unknown", e.type)
    if (!options) log("AUDIO BEFORE session.updated")
    audio = true
    const pcm = Buffer.from(e.audio, "base64")
    for (let at = 0; at + 1 < pcm.length; at += 2560) { // 80 ms
      const piece = pcm.subarray(at, at + 2560)
      let peak = 0
      for (let i = 0; i + 1 < piece.length; i += 2) peak = Math.max(peak, Math.abs(piece.readInt16LE(i)))
      time += piece.length / 32000
      const loud = peak > 500
      silent = loud ? 0 : silent + piece.length / 32
      if (state === "waiting" && loud) {
        state = "speaking"
        send({ type: "turn.start", time_s: time })
        const text = turns[turn] ?? ""
        log("turn", turn, text)
        turn++
        // In pieces shorter than words, as a tokenizer gives them.
        left = text.match(/\s?\S{1,4}/g) ?? []
      } else if (state === "speaking" && silent >= 240) {
        state = "eager"
        send({ type: "turn.eager_end", time_s: time })
      } else if (state === "eager" && loud) {
        state = "speaking"
        send({ type: "turn.resume", time_s: time })
      } else if (state === "eager" && silent >= options.min_silence_ms) {
        due.push(...left.splice(0).map(text => ({ text, at: time + .2 })))
        state = "waiting"
        send({ type: "turn.end", time_s: time, end_reason: "threshold" })
      }
      if (state === "speaking" && loud && left.length) due.push({ text: left.shift(), at: time + .48 })
      deliver(false)
    }
  })
}

function speak(ws) {
  const send = e => ws.readyState === 1 && ws.send(JSON.stringify(e))
  let text = "", running = 0, session = { voice: "voice_447", response_format: "wav" }
  send({ type: "session.created", session })
  ws.on("close", () => log("voice closed", running ? "in a generation" : ""))
  ws.on("message", async raw => {
    const e = JSON.parse(raw)
    if (e.type === "session.update") {
      log("voice", JSON.stringify(e.session))
      const extra = only(e.session, ["voice", "ref_audio", "language", "voice_locale", "streaming_mode", "response_format", "expressiveness", "phoneme_hints"])
      if (running || text || extra.length) return send({ type: "error", error: { message: running || text ? "update during a generation" : "Extra inputs: " + extra, code: 3000 } })
      if (!voices.has(e.session.voice)) return send({ type: "error", error: { message: `Voice '${e.session.voice}' not found`, code: 404 } })
      Object.assign(session, e.session)
      return send({ type: "session.updated", session })
    }
    if (e.type === "input_text.append") return void (text += e.text)
    if (e.type !== "input_text.flush") return log("voice: unknown", e.type)
    const say = text
    text = ""
    if (say.includes("запрещённое")) {
      log("refuses", say)
      send({ type: "error", error: { message: "Content refused by moderation", code: 403 } })
      return ws.close(1011)
    }
    running++
    log("says", session.voice, session.language, say)
    if (session.response_format !== "pcm") log("NOT PCM")
    await sleep(150)
    // 14 letters a second; float32, cut where it does not suit samples.
    const sound = Buffer.from(Float32Array.from({ length: Math.round(say.length / 14 * 24000) }, (_, i) => .3 * Math.sin(i / 12)).buffer)
    for (let at = 0; at < sound.length; at += 19202) {
      send({ type: "speech.audio.delta", audio_data: sound.subarray(at, at + 19202).toString("base64") })
      await sleep(20)
    }
    running--
    send({ type: "speech.audio.done", usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 } })
    if (MUTE && !muted) { muted = true; log("cutting the voice"); ws.terminate() }
  })
}

/// What the API refuses in a history.
function refused(body) {
  const m = body.messages
  for (let i = 1; i < m.length; i++) {
    const [a, b] = [m[i - 1], m[i]]
    if (b.role === "user" && !["system", "assistant"].includes(a.role)) return `Unexpected role 'user' after role '${a.role}'`
    if (b.role === "tool" && !["assistant", "tool"].includes(a.role)) return "Unexpected role 'tool'"
    if (a.tool_calls && (b.role !== "tool" || m.slice(i, i + a.tool_calls.length).some((r, n) => r.tool_call_id !== a.tool_calls[n].id))) return "Not the same number of function calls and responses"
    if (b.role === "assistant" && !b.content && !b.tool_calls) return "Assistant message must have either content or tool_calls"
  }
  return ["user", "tool"].includes(m.at(-1).role) ? null : "Expected last role User or Tool"
}

function reply(body) {
  const last = body.messages.at(-1)
  const call = (name, args, id = "a1b2c3d4e") => ({ index: 0, id, function: { name, arguments: JSON.stringify(args) } })
  if (last.role === "tool") {
    if (last.name === "search_notes") return { text: "Двадцать второго декабря ты писал про ржаной хлеб. **Закваска** ожила. Рассказать подробнее?" }
    if (last.name === "change_voice") return { text: "Вот так я звучу теперь." }
    return { text: "" }
  }
  const said = last.content.toLowerCase()
  if (said.includes("звонок начался") && !said.includes("хлеб")) return { text: "Привет! Я слушаю." }
  if (said.includes("хлеб")) return { text: "Сейчас посмотрю.", calls: [call("search_notes", { query: "хлеб закваск" })] }
  if (said.includes("голос")) return { calls: [call("change_voice", { voice: "Dmitri" })] }
  if (said.includes("пока")) return { text: "Пока, хорошего вечера!", calls: [call("end_call", {})] }
  if (said.includes("запрет")) return { text: "Первое предложение вполне обычное, длиннее пятидесяти знаков. Вот второе, запрещённое, тоже длиннее пятидесяти знаков. А третье снова звучит." }
  if (said.includes("подробно")) return { text: "Начнём с муки. " + "Это длинное предложение номер один, в котором много слов про тесто. ".repeat(6) }
  return { text: `Понял тебя, ты сказал: ${said.slice(0, 60)}. Что дальше?` }
}

const server = http.createServer(async (request, response) => {
  let raw = ""
  for await (const piece of request) raw += piece
  const end = (status, body) => { response.writeHead(status, { "content-type": "application/json" }); response.end(JSON.stringify(body)) }
  if (STATUS) return end(Number(STATUS), STATUS === "401" ? { detail: "Invalid API Key" } : { message: "Out of credits. Top up your balance to restore access.", code: "2308" })
  if (!request.headers.authorization?.startsWith("Bearer ")) return end(401, { detail: "Invalid API Key" })
  const url = new URL(request.url, "http://x")
  if (url.pathname === "/v2/audio/voices") {
    const second = url.searchParams.get("page_token")
    const voice = (id, name, slug, languages, gender, type) => ({ id, name, slug, languages, gender, type, created_at: "2026-01-01T00:00:00Z", user_id: null })
    return end(200, second
      ? { data: [voice("u2", "Tatiana", "voice_3132", ["ru"], "female", "preset"), ...[...voices].filter(([id]) => id.includes("-")).map(([id, name]) => voice(id, name, null, [], null, "custom"))], next_page_token: null }
      : { data: [voice("u1", "Margaret", "voice_447", ["en-US"], "female", "preset")], next_page_token: "2" })
  }
  if (url.pathname === "/v1/audio/voices" && request.method === "POST") {
    const v = JSON.parse(raw)
    const wav = Buffer.from(v.sample_audio ?? "", "base64")
    const seconds = (wav.length - 44) / wav.readUInt32LE(28)
    log("copies", JSON.stringify({ ...v, sample_audio: undefined }), wav.toString("latin1", 0, 4), wav.readUInt32LE(24), "Hz", seconds.toFixed(2), "s")
    const extra = only(v, ["name", "languages", "gender", "age", "tags", "color", "description", "retention_notice", "sample_audio", "sample_filename"])
    if (extra.length || !v.name || v.name.length > 128) return end(422, { detail: [{ msg: "Extra inputs are not permitted" }] })
    if (wav.toString("latin1", 0, 4) !== "RIFF" || seconds > 30) return end(400, { message: "Failed to load audio file. Verify that the given file is valid mp3 or wav" })
    if (process.env.SAMPLE) writeFileSync(process.env.SAMPLE, wav)
    const id = "0b7e1c1e-0000-4000-8000-00000000000" + voices.size
    voices.set(id, v.name)
    return end(200, { id, name: v.name, slug: null, languages: [], gender: null, type: "custom", kind: "ivc", created_at: "2026-12-25T00:00:00Z", user_id: "u", retention_notice: v.retention_notice ?? 30 })
  }
  if (request.method === "DELETE") {
    const id = url.pathname.split("/").at(-1)
    log("deletes", id, voices.has(id))
    return voices.delete(id) ? end(200, { id }) : end(404, { detail: "Voice not found" })
  }
  const body = JSON.parse(raw)
  const problem = refused(body)
  log("chat", body.model, body.messages.length, "messages, last:", JSON.stringify(body.messages.at(-1)).slice(0, 160), problem ?? "")
  if (process.env.HISTORY) log("history", JSON.stringify(body.messages.slice(1).map(m => m.role + ": " + (m.content ?? "").slice(0, 300))))
  if (busy-- > 0) return end(429, { message: "Rate limit exceeded", code: "1300" })
  if (CHAT === "402" && body.messages.length > 2) return end(402, { message: "Out of credits. Top up your balance to restore access.", code: "2308" })
  if (problem) return end(400, { message: problem, code: 3230 })
  await sleep(300)
  response.writeHead(200, { "content-type": "text/event-stream" })
  const send = delta => response.write("data: " + JSON.stringify({ id: "1", object: "chat.completion.chunk", choices: [{ index: 0, delta }] }) + "\n\n")
  const { text = "", calls } = reply(body)
  send({ role: "assistant", content: "" })
  for (const piece of text.match(/[\s\S]{1,5}/g) ?? []) { send({ content: piece }); await sleep(10) }
  if (calls) send({ content: "", tool_calls: calls })
  response.end("data: [DONE]\n\n")
})
const sockets = new WebSocketServer({ noServer: true })
server.on("upgrade", (request, socket, head) => {
  log("connect", request.url)
  if (STATUS) return socket.end(`HTTP/1.1 ${STATUS} Refused\r\nContent-Length: 0\r\n\r\n`)
  sockets.handleUpgrade(request, socket, head, ws =>
    request.url.startsWith("/v1/audio/transcriptions/realtime?model=") ? hear(ws)
      : request.url.startsWith("/v1/audio/speech/realtime?model=") ? speak(ws) : ws.close(1008, "no such path"))
})
server.listen(port, "127.0.0.1", () => log("mock on", port))
