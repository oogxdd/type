// A stand-in for GPT-Live (/v1/live/sessions), written from OpenAI's docs of
// December 2026: checks each message's shape and order, greets, and does what
// PLAN says at each thing the caller says. Prints every event except audio.
//   PLAN="search,voice:Cedar,talk,bye" node mocks/openai.mjs 8811
// Steps: search, voice:NAME, manner:TEXT, bye (tools), talk (a long answer),
// say (a short one), long (20,000 characters), slow (a brain that takes 10 s), drop (the connection breaks), fail (the backend fails).
// EXPIRES=40: a session's seconds. REFUSE=key|credit|model|voice|eagerness|validation.
// BADVOICE=cedar: that voice cannot start. AHEAD=0: audio in real time.
import { createRequire } from "node:module"
import { createServer } from "node:http"
const require = createRequire(import.meta.url)
const { WebSocketServer } = require("ws")
const port = Number(process.argv[2] ?? 8811)
const env = process.env
const plan = (env.PLAN ?? "search").split(",")
const voices = ("aabha alloy ash bailin ballad beacon bossa brise calandria cedar cinder compas coral delta destello echo flitz gleam halo "
  + "harema hornero juni lino luciernaga marin meridian nader nira noeul nuri orkun pearl quartz ripple sage sandeul senda shida shimmer "
  + "sillage stone tanyang tempo verse vesper willow yaz yomna").split(" ")
const settings = ["model", "instructions", "input", "audio", "speech_eagerness", "delegation", "store"]
const tone = (seconds, hz) => Buffer.from(Int16Array.from({ length: seconds * 24000 }, (_, i) => 6000 * Math.sin(2 * Math.PI * hz * i / 24000)).buffer)
const started = Date.now()
const print = (...text) => console.log(((Date.now() - started) / 1000).toFixed(2).padStart(7), ...text)
let said = 0, sessions = 0

const http = createServer(async (request, response) => {
  print(request.method, request.url)
  const json = (status, body) => response.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(body))
  if (request.url === "/v1/audio/voices") {
    return json(200, { data: [{ object: "audio.voice", id: "voice_123", name: "Тихий", type: "prompt", prompt: "Спокойный низкий голос" }] })
  }
  if (request.url !== "/v1/responses") return json(404, { error: { message: "Not found" } })
  // The brain on the ChatGPT plan: the current step's tool, then its result as the answer.
  let body = ""
  for await (const part of request) body += part
  const { input } = JSON.parse(body)
  const result = input.find(item => item.type === "function_call_output")
  const step = plan[Math.min(said, plan.length) - 1] ?? "say"
  const item = result ? { type: "message", content: [{ type: "output_text", text: "Нашёл: " + result.output.slice(0, 60) }] }
    : { type: "function_call", call_id: "b1", ...tool(step) }
  if (step === "slow") await new Promise(done => setTimeout(done, 5000))
  response.writeHead(200, { "content-type": "text/event-stream" })
  response.end(`data: ${JSON.stringify({ type: "response.output_item.done", item })}\n\ndata: ${JSON.stringify({ type: "response.completed", response: { output: [] } })}\n\n`)
})

function tool(step) {
  const [name, ...rest] = step.split(":"), value = rest.join(":")
  if (name === "voice") return { name: "change_voice", arguments: JSON.stringify({ voice: value }) }
  if (name === "manner") return { name: "change_voice", arguments: JSON.stringify({ style: value }) }
  if (name === "bye") return { name: "end_call", arguments: "{}" }
  return { name: "search_notes", arguments: '{"query":"хлеб"}' }
}

new WebSocketServer({ server: http, path: "/v1/live/sessions", verifyClient: ({ req }, done) => {
  if (env.REFUSE === "key" || !req.headers.authorization?.startsWith("Bearer ")) return done(false, 401)
  done(true)
} }).on("connection", ws => {
  const id = ++sessions
  let session, begun, received = 0, talking = false, quiet = 0, work, spoken = 0, closed = false, first = true
  const send = event => { if (ws.readyState === 1) ws.send(JSON.stringify({ event_id: "e", ...event })) }
  const refuse = (code, message, param, event) =>
    (print(`#${id} REFUSED`, code, message), send({ type: "error", error: { type: "invalid_request_error", code, message, param, client_event_id: event?.event_id } }))
  const clock = () => Math.round(received / 48)
  const say = (text, seconds = 1) => {
    print(`#${id} says`, text.slice(0, 100))
    send({ type: "session.output_transcript.delta", delta: text + " ", start_ms: clock(), end_ms: clock() + seconds * 1000 })
    const pcm = tone(seconds, 200 + 150 * id)
    for (let at = 0; at < pcm.length; at += 9600) {
      const part = { type: "session.output_audio.delta", delta: pcm.subarray(at, at + 9600).toString("base64") }
      if (env.AHEAD === "0") setTimeout(() => send(part), at / 48)
      else send(part)
    }
  }
  const nested = (event, delegation = work.id) => send({ type: "response.event", delegation_id: delegation, event })
  const respond = calls => {
    work.calls = Object.fromEntries(calls.map(call => [call.call_id, null]))
    for (const call of calls) nested({ type: "response.output_item.done", item: { type: "function_call", ...call } })
    nested({ type: "response.completed", response: { output: [] } })
  }
  const heard = step => {
    send({ type: "session.input_transcript.delta", delta: `(${step}) `, start_ms: clock() - 400, end_ms: clock() })
    if (step === "drop") return ws.terminate()
    if (step === "talk") return say("Длинный рассказ.", 8)
    if (step === "say") return say("Понимаю.")
    if (step === "long") return say("Долгая история. ".repeat(1250))
    const target = session.delegation?.type ?? "client"
    work = { id: `item_${id}_${said}`, step }
    send({ type: "session.delegation.created", offset_ms: clock(), delegation: { id: work.id, type: "delegation", target, response_id: "r" } })
    if (target === "client") return
    if (step === "fail") return nested({ type: "response.failed", response: { error: { message: "backend is down" } } })
    respond([{ call_id: "1", ...tool(step) }, ...(step === "search" ? [{ call_id: "2", name: "read_profile", arguments: '{"size":"short"}' }] : [])])
  }
  const start = event => {
    const config = event.session ?? {}
    for (const field of Object.keys(config)) if (!settings.includes(field)) return refuse("unknown_parameter", `Unknown parameter: 'session.${field}'.`, `session.${field}`, event)
    const voice = config.audio?.output?.voice ?? "marin"
    if (typeof voice === "string" ? !voices.includes(voice) || voice === env.BADVOICE : !voice.id) return refuse("invalid_value", "Voice not found.", "session.audio.output.voice", event)
    if (env.REFUSE === "credit") return refuse("credit_balance_exhausted", "Out of credit.", null, event)
    if (env.REFUSE === "model" || !/^gpt-live-1\.[12]$/.test(config.model)) return refuse("model_not_found", "No such model.", "session.model", event)
    if (env.REFUSE === "eagerness" && config.speech_eagerness) return refuse("unknown_parameter", "Unknown parameter.", "session.speech_eagerness", event)
    if (config.speech_eagerness && !["low", "medium", "high"].includes(config.speech_eagerness)) return refuse("invalid_value", "Bad eagerness.", "session.speech_eagerness", event)
    const input = config.input ?? []
    if (input.length > 128 || JSON.stringify(input.map(m => m.content[0].text)).length > 8192 * 2.2) return refuse("invalid_value", "Too much input.", "session.input", event)
    for (const message of input) {
      const types = message.role === "assistant" ? ["text", "output_text"] : ["input_text"]
      if (message.type !== "message" || !["developer", "user", "assistant"].includes(message.role) || message.content.length !== 1 || !types.includes(message.content[0].type)) return refuse("invalid_value", "Bad message.", "session.input", event)
    }
    if (config.delegation?.type === "responses" && !config.delegation.responses?.model) return refuse("missing_required_parameter", "No backend model.", "session.delegation.responses.model", event)
    session = config
    print(`#${id} voice`, JSON.stringify(voice), "eagerness", config.speech_eagerness ?? "-", "store", config.store, "delegation", config.delegation?.type, "\n        input:", input.map(m => `${m.role}: ${m.content[0].text.slice(0, 70)}`).join(" | "))
    print(`#${id} instructions end:`, config.instructions.slice(-160).replaceAll("\n", " "))
    setTimeout(() => {
      begun = true
      const expires_at = Math.round(Date.now() / 1000 + Number(env.EXPIRES ?? 3600))
      send({ type: "session.started", session: { id: `live_${id}`, expires_at, status: "active", ...config, input: undefined } })
      if (env.REFUSE === "validation") refuse("responses_validation_failed", "No access to the backend model.", null)
      setTimeout(() => finish("expired"), Number(env.EXPIRES ?? 3600) * 1000)
    }, 600)
  }
  const finish = reason => {
    if (closed) return
    closed = true
    print(`#${id} closed`, reason, "voice", (received / 48000).toFixed(1), "s")
    send({ type: "session.closed", reason, usage: { seconds: Math.round(received / 48000) }, session: { status: "active" } })
    ws.close()
  }
  ws.on("close", () => print(`#${id} socket closed`))
  ws.on("message", raw => {
    const event = JSON.parse(raw)
    if (event.type === "session.input_audio.append") {
      if (!begun) return refuse("invalid_request", "Audio before session.started.", null, event)
      const pcm = Buffer.from(event.audio, "base64")
      if (pcm.length % 2) return refuse("invalid_value", "Odd audio.", "audio", event)
      received += pcm.length
      if (first) {
        first = false
        const last = session.input?.at(-1)?.content[0].text ?? ""
        if (last.includes("поздоровайся") || last.includes("говоришь новым")) say(last.includes("говоришь новым") ? `Теперь я ${JSON.stringify(session.audio.output.voice)}.` : "Привет, слушаю.")
      }
      let peak = 0
      for (let i = 0; i + 1 < pcm.length; i += 2) peak = Math.max(peak, Math.abs(pcm.readInt16LE(i)))
      if (peak > 500) { if (!talking) print(`#${id} caller speaks`); talking = true; quiet = 0 }
      else if (talking && (quiet += pcm.length / 48) >= 500) { talking = false; heard(plan[said++] ?? "say") }
      return
    }
    print(`#${id} <-`, JSON.stringify(event).slice(0, 260))
    if (event.type === "session.start") return session ? refuse("invalid_request", "Started twice.", null, event) : start(event)
    if (!begun && event.type !== "session.close") return refuse("invalid_request", "Not started.", null, event)
    if (event.type.endsWith(".append")) {
      if (!("delegation_id" in event)) return refuse("missing_required_parameter", "delegation_id is required.", "delegation_id", event)
      if (event.delegation_id !== null && (session.delegation.type !== "client" || event.delegation_id !== work?.id)) return refuse("invalid_value", "Unknown delegation.", "delegation_id", event)
      if (event.content.length > 1700) return refuse("invalid_value", "Over 500 tokens.", "content", event)
      send({ type: event.type + "ed", client_event_id: event.event_id })
      if (event.type === "session.commentary.append") say(event.content.slice(0, 80))
      return
    }
    if (event.type === "response.item.create") {
      if (!work || !(event.item.call_id in work.calls)) return refuse("invalid_value", "Unknown call.", "item.call_id", event)
      work.calls[event.item.call_id] = event.item.output
      return
    }
    if (event.type === "response.create") {
      if (Object.values(work.calls).includes(null)) return refuse("tool_outputs_required", "Missing results.", null, event)
      nested({ type: "response.completed", response: { output: [] } })
      return say("Нашёл: " + Object.values(work.calls)[0].slice(0, 70))
    }
    if (event.type === "session.close") return finish("close_requested")
    refuse("unknown_event", `Unknown event ${event.type}`, null, event)
  })
})
http.listen(port, "127.0.0.1", () => print("mock on", port))
