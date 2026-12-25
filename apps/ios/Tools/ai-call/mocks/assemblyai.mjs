// A stand-in for AssemblyAI's three services on one port: streaming
// speech-to-text (/v3/ws), text-to-speech (/v1/ws), LLM Gateway
// (/v1/chat/completions). Strict where the documentation is: what the real
// server would refuse is printed as BAD and refused.
// node mocks/assemblyai.mjs PORT [SCENARIO]. Scenarios:
//   talk        one question, a tool, an answer
//   barge       talks over a long answer with real words
//   nod         says «угу» under a long answer
//   early       the turn ends too early, he goes on before the answer
//   tool-barge  talks over what the model says while it uses the tools
//   ear-drop | ear-silent | mouth-drop   a connection breaks or goes quiet
//   bad-key | no-money | no-model | no-selena   refusals
//   llm-503     the first two requests to the model fail
//   whole       the stream says nothing, the answer comes in one piece
//   no-terms    a copied voice, the account has not accepted the terms for it
//   quiet-tools the model uses the tools without a word before
//   voice       he asks for another voice, the model uses change_voice
//   bye         he says goodbye, the model hangs up
import { createRequire } from "node:module"
import http from "node:http"
const require = createRequire(import.meta.url)
const { WebSocketServer } = require("ws")
const port = Number(process.argv[2] ?? 8816)
const scenario = process.argv[3] ?? "talk"
const began = Date.now()
const print = (...a) => console.log(((Date.now() - began) / 1000).toFixed(2).padStart(6), ...a)
const wait = ms => new Promise(r => setTimeout(r, ms))
let ears = 0, mouths = 0, thoughts = 0

const refuse = (ws, code, error, extra = {}) => {
  ws.send(JSON.stringify({ type: "Error", error_code: code, error, ...extra }))
  ws.close(code, "See Error message for details")
}
const badKey = request => scenario === "bad-key" || !request.headers.authorization || request.headers.authorization.startsWith("Bearer")

// MARK: speech-to-text
const said = {
  talk: ["Что я писал про хлеб?"], barge: ["Расскажи подробно.", "Подожди, я не про это."], nod: ["Расскажи подробно.", "Угу."],
  early: ["Я тут подумал", "что надо печь чаще."], "tool-barge": ["Что я писал про хлеб?", "Стой, лучше скажи иначе."], bye: ["Ладно, пока."], voice: ["Говори голосом Селены."],
}[scenario] ?? ["Что я писал про хлеб?", "А ещё?"]
let turn = 0
function ear(ws, request, query) {
  const id = ++ears
  print(`ear ${id}`, request.url)
  if (badKey(request)) return refuse(ws, 1008, "Unauthorized Connection: Invalid API key")
  if (scenario === "no-money") return refuse(ws, 1008, "Unauthorized Connection: Insufficient funds")
  if (query.get("speech_model") !== "assemblyai-stt-3-7-realtime-agent") print("BAD model")
  if (JSON.parse(query.get("language_codes"))[0] !== "ru") print("BAD language")
  const send = e => ws.readyState === 1 && ws.send(JSON.stringify(e))
  const opened = Date.now()
  let voiced = 0, audio = 0, speaking = false, quiet = 0, silent = false
  setTimeout(() => send({ type: "Begin", id: "mock", expires_at: 0, configuration: { model: query.get("speech_model") } }), 50)
  const beat = setInterval(() => silent || send({ type: "Heartbeat", total_audio_received_ms: audio / 32 }), 5000)
  if (scenario === "ear-drop" && id === 1) setTimeout(() => refuse(ws, 3005, "Session Cancelled: An error occurred"), 7000)
  if (scenario === "ear-silent" && id === 1) setTimeout(() => { silent = true; print("ear 1 goes silent") }, 3000)
  const min = Number(query.get("min_turn_silence"))
  ws.on("message", (raw, binary) => {
    if (!binary) {
      const e = JSON.parse(raw)
      print(`ear ${id} <-`, JSON.stringify(e).slice(0, 200))
      if (e.type === "Terminate") {
        send({ type: "Termination", audio_duration_seconds: Math.round(audio / 32000), session_duration_seconds: Math.round((Date.now() - opened) / 1000) })
        ws.close(1000)
      } else if (e.type !== "UpdateConfiguration") refuse(ws, 3006, "Invalid Message Type: " + e.type)
      return
    }
    const ms = raw.length / 32
    if (ms < 20 || ms > 1000) { print("BAD audio frame of", ms, "ms"); return refuse(ws, 3007, `Input duration violation: ${ms} ms. Expected between 20 and 1000 ms`) }
    audio += raw.length
    if (silent) return
    let peak = 0
    for (let i = 0; i + 1 < raw.length; i += 2) peak = Math.max(peak, Math.abs(raw.readInt16LE(i)))
    const text = said[Math.min(turn, said.length - 1)]
    if (peak > 500) {
      quiet = 0
      voiced = audio / 32
      if (!speaking) {
        speaking = true
        send({ type: "SpeechStarted", timestamp: audio / 32, confidence: 0.98 })
        send({ type: "Turn", turn_order: turn, end_of_turn: false, turn_is_formatted: true, transcript: text.split(" ")[0] })
      }
    } else if (speaking && (quiet += ms) >= min) {
      speaking = false
      send({ type: "Turn", turn_order: turn, end_of_turn: true, turn_is_formatted: true, transcript: text, words: [{ text, start: 0, end: voiced }] })
      print(`ear ${id} -> final «${text}»`)
      turn++
    }
  })
  ws.on("close", code => { clearInterval(beat); print(`ear ${id} closed`, code, `${(audio / 32000).toFixed(1)} s of audio`) })
}

// MARK: text-to-speech
function mouth(ws, request, query) {
  const id = ++mouths
  print(`mouth ${id}`, request.url)
  if (badKey(request)) return refuse(ws, 1008, "Unauthorized: Invalid API key", { error_type: "unauthorized", retryable: false, param: null })
  const voice = query.get("voice_id")
  if (voice === "aai-nobody" || (scenario === "no-selena" && voice === "aai-selena")) return refuse(ws, 3012, "The requested voice was not found.", { error_type: "voice_not_found", param: "voice_id" })
  if (scenario === "no-terms" && voice === "my-copy") return refuse(ws, 3006, "This account has not accepted the biometric data terms.", { error_type: "biometric_terms_not_accepted", param: "voice_id" })
  if (query.get("language") !== "russian") print("BAD language")
  const send = e => ws.readyState === 1 && ws.send(JSON.stringify(e))
  let buffer = "", flush = 0, epoch = 0, broken = false
  let work = Promise.resolve()
  setTimeout(() => send({ type: "Begin", id: "mock", expires_at: 0, configuration: { voice_id: voice, sample_rate: 24000, voice_expires_at: voice.startsWith("aai-") ? null : 1798761600 } }), 80)
  // Three times faster than it plays, 14 characters a second.
  const speak = async (text, number, at) => {
    const seconds = text.length / 14
    await wait(90)
    for (let t = 0; t < seconds; t += 0.08) {
      if (epoch !== at || broken) return
      const pitch = voice === "aai-kliment" ? 12 : 7
      const pcm = Int16Array.from({ length: 1920 }, (_, i) => 6000 * Math.sin((i + t * 24000) / pitch))
      send({ type: "Audio", audio: Buffer.from(pcm.buffer).toString("base64"), flush_id: number })
      if (scenario === "mouth-drop" && id === 1 && number === 1 && t > 0.4) { broken = true; print("mouth 1 drops"); return ws.terminate() }
      await wait(27)
    }
    if (epoch === at) send({ type: "FlushDone", flush_id: number, audio_duration_ms: Math.round(seconds * 1000) })
  }
  ws.on("message", (raw, binary) => {
    if (binary) return refuse(ws, 3006, "binary frame", { error_type: "invalid_message" })
    const e = JSON.parse(raw)
    print(`mouth ${id} <-`, JSON.stringify(e).slice(0, 200))
    if (e.type === "Generate") {
      if ([...e.text].length > 2000) return refuse(ws, 3006, "Generate text is over the 2000-character limit.", { param: "Generate.text" })
      buffer += e.text
    } else if (e.type === "Flush") {
      const [text, number, at] = [buffer, flush++, epoch]
      buffer = ""
      work = work.then(() => epoch === at ? speak(text, number, at) : undefined)
    } else if (e.type === "Cancel") {
      // A tail of the old speech still comes, as documented.
      send({ type: "Audio", audio: Buffer.alloc(3840).toString("base64"), flush_id: flush })
      epoch++; flush++; buffer = ""
      setTimeout(() => send({ type: "Cancelled", audio_duration_seconds: 1, total_input_char_length: 1 }), 60)
    } else if (e.type !== "KeepAlive" && e.type !== "Terminate") refuse(ws, 3006, "Unknown type " + e.type)
  })
  ws.on("close", code => { epoch++; print(`mouth ${id} closed`, code) })
}

// MARK: the language model
const long = Array.from({ length: 8 }, (_, i) => `Это ${["первое", "второе", "третье", "четвёртое", "пятое", "шестое", "седьмое", "восьмое"][i]} предложение длинного рассказа.`).join(" ")
function check(messages) {
  if (messages[0]?.role !== "system" || messages[1]?.role !== "user") print("BAD start of the conversation")
  if (messages.at(-1).role === "assistant") print("BAD the last message is the assistant's")
  let owed = []
  for (const m of messages) {
    if (m.role === "tool") { if (owed.shift() !== m.tool_call_id) print("BAD tool result out of place", m.tool_call_id) }
    else if (owed.length) { print("BAD tool call without a result", owed); owed = [] }
    if (m.role === "assistant" && !m.content && !m.tool_calls) print("BAD empty assistant message")
    for (const c of m.tool_calls ?? []) {
      JSON.parse(c.function.arguments)
      if (c.extra_content?.signature !== "signed " + c.id) print("BAD tool call changed", JSON.stringify(c))
      owed.push(c.id)
    }
  }
}
async function think(request, response) {
  let raw = ""
  for await (const piece of request) raw += piece
  const number = ++thoughts
  const fail = (status, message, more = {}) => { response.writeHead(status, { "Content-Type": "application/json" }); response.end(JSON.stringify({ code: status, message, request_id: "mock", ...more })) }
  if (badKey(request)) { response.writeHead(401); return response.end(JSON.stringify({ error: "Authentication error, API token missing/invalid", status: "error" })) }
  if (scenario === "no-model") return fail(400, "invalid request body", { metadata: { errors: ["model gemini-3.5-flash-lite is not supported"] } })
  if (scenario === "llm-503" && number <= 2) { print("think", number, "503"); return fail(503, "upstream unavailable") }
  const body = JSON.parse(raw), messages = body.messages
  check(messages)
  print(`think ${number} ${body.model} stream=${body.stream} tools=${body.tools.length}`)
  for (const m of messages.slice(1)) print("    ", m.role, JSON.stringify(m.content).slice(0, 170), m.tool_calls ? "+ " + m.tool_calls.map(c => c.function.name) : "")
  const last = messages.at(-1)
  let text = "", calls = []
  if (messages.length === 2) text = "Привет, слушаю."
  else if (last.role === "tool" && scenario === "voice") text = "Теперь я говорю так."
  else if (last.role === "tool") text = "Двадцать второго декабря ты писал про ржаной хлеб. Он поднялся."
  else if (last.content.includes("пока")) { text = "Пока, до связи!"; calls = [["end_call", "{}"]] }
  else if (last.content.includes("Говори голосом")) calls = [["change_voice", '{"voice":"Selena"}']]
  else if (last.content.includes("подробно")) text = long
  else if (last.content.includes("хлеб")) { text = scenario === "quiet-tools" ? "" : "Сейчас посмотрю."; calls = [["search_notes", '{"query":"хлеб"}'], ["recent_notes", '{"days":3}']] }
  else text = "Понял тебя, продолжай."
  const tools = calls.map(([name, args], index) => ({ index, id: `call_${number}_${index}`, type: "function", function: { name, arguments: args }, extra_content: { signature: `signed call_${number}_${index}` } }))
  if (!body.stream) {
    response.writeHead(200, { "Content-Type": "application/json" })
    return response.end(JSON.stringify({ choices: [{ message: { role: "assistant", content: text, tool_calls: tools }, finish_reason: "stop" }] }))
  }
  response.writeHead(200, { "Content-Type": "text/event-stream" })
  const chunk = delta => response.write(`data: ${JSON.stringify({ choices: [{ index: 0, delta }] })}\n\n`)
  await wait(number > 1 && scenario === "early" ? 2500 : 400)
  if (scenario !== "whole") {
    for (const piece of text.match(/.{1,9}/gs) ?? []) { chunk({ content: piece }); await wait(15) }
    for (const tool of tools) {
      const half = tool.function.arguments.length >> 1
      chunk({ tool_calls: [{ ...tool, function: { name: tool.function.name, arguments: tool.function.arguments.slice(0, half) } }] })
      chunk({ tool_calls: [{ index: tool.index, function: { arguments: tool.function.arguments.slice(half) } }] })
    }
  }
  response.end("data: [DONE]\n\n")
}

const sockets = new WebSocketServer({ noServer: true })
http.createServer((request, response) => request.method === "DELETE" ? (print("DELETE", request.url), badKey(request) ? response.writeHead(401) : response.writeHead(request.url === "/v1/voices/my-copy" ? 204 : 404), response.end()) : request.url === "/v1/chat/completions" ? think(request, response) : (response.writeHead(404), response.end()))
  .on("upgrade", (request, socket, head) => {
    const url = new URL(request.url, "http://mock")
    const serve = { "/v3/ws": ear, "/v1/ws": mouth }[url.pathname]
    if (!serve) return socket.end("HTTP/1.1 404 Not Found\r\n\r\n")
    sockets.handleUpgrade(request, socket, head, ws => serve(ws, request, url.searchParams))
  }).listen(port, "127.0.0.1", () => print("mock on", port, scenario))
