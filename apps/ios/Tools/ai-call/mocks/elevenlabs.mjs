// A stand-in for ElevenLabs, written from its OpenAPI and AsyncAPI files
// (2026-12-25): the agent and its tools over HTTP, the conversation over a
// WebSocket. Refuses what the documents say is refused: overrides the agent
// does not allow, an unknown {{variable}}.
// node mocks/elevenlabs.mjs [PORT]
// Trouble to order, from the environment:
//   REFUSE=401|402|403   HTTP requests fail so
//   NO_VOICE=ID          conversations with this voice are closed at once
//   CLONE=free|protected|verify   how copying a voice goes wrong
//   DROP=SECONDS         the first connection breaks; DROP_TOOL=1: before the answer that needs the first tools
//   FINISH=1             the first question is answered by hanging up
//   MUTE=SECONDS         the first connection goes silent without closing
//   TURN_TIMEOUT=SECONDS instead of the agent's, to see it nag sooner
import { createRequire } from "node:module"
import { createServer } from "node:http"
import { createHash } from "node:crypto"
const require = createRequire(import.meta.url)
const { WebSocketServer } = require("ws")
const port = Number(process.argv[2] ?? 8814)
const env = process.env
const log = (...words) => console.log(((performance.now()) / 1000).toFixed(2), ...words)

const agents = new Map(), tools = new Map(), clones = new Map(), conversations = new Set()
let ids = 0, connections = 0

const voice = (voice_id, name, category, extra = {}) => ({ voice_id, name, category, ...extra })
const server = createServer(async (request, response) => {
  const parts = []
  for await (const part of request) parts.push(part)
  const bytes = Buffer.concat(parts)
  const type = request.headers["content-type"] ?? ""
  const raw = type.startsWith("application/json") ? bytes.toString() : ""
  const url = new URL(request.url, "http://mock")
  const body = raw ? JSON.parse(raw) : undefined
  const reply = (status, object) => {
    log(request.method, url.pathname + url.search, status)
    response.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(object))
  }
  const fail = (status, message, code = "mock") => reply(status, { detail: { type: "mock", code, message } })
  if (env.BODIES && body) require("node:fs").appendFileSync(env.BODIES, JSON.stringify({ method: request.method, path: url.pathname, body }) + "\n")
  if (!request.headers["xi-api-key"]) return fail(401, "Neither authorization header nor xi-api-key received, please provide one.")
  if (env.REFUSE) return fail(Number(env.REFUSE), { 401: "Invalid API key", 402: "Insufficient credits", 403: "Missing permission convai_write" }[env.REFUSE])
  const [, , ...path] = url.pathname.split("/")
  const [area, kind, id] = path
  if (area === "convai" && kind === "agents") {
    if (request.method === "GET") {
      const found = [...agents.values()].filter(a => a.name.includes(url.searchParams.get("search") ?? ""))
      return reply(200, { has_more: false, agents: found.map(a => ({ agent_id: a.id, name: a.name, archived: false, created_at_unix_secs: a.made })) })
    }
    const missing = body.conversation_config.agent.prompt.tool_ids.find(t => !tools.has(t))
    if (missing) return fail(404, `No tool ${missing}`)
    if (request.method === "POST" && id === "create") {
      const agent = { id: `agent_${++ids}`, made: ids, ...body }
      agents.set(agent.id, agent)
      return reply(200, { agent_id: agent.id })
    }
    if (request.method === "PATCH" && agents.has(id)) {
      Object.assign(agents.get(id), body)
      return reply(200, { agent_id: id })
    }
  }
  if (area === "convai" && kind === "tools") {
    // Two pages, so that the client has to follow the cursor.
    if (request.method === "GET") {
      const all = [...tools].map(([id, tool_config]) => ({ id, tool_config }))
      const from = Number(url.searchParams.get("cursor") ?? 0)
      return reply(200, { tools: all.slice(from, from + 5), has_more: from + 5 < all.length, next_cursor: String(from + 5) })
    }
    if (request.method === "POST") {
      const tool = `tool_${++ids}`
      tools.set(tool, body.tool_config)
      return reply(200, { id: tool, tool_config: body.tool_config })
    }
    if (request.method === "PATCH" && tools.has(id)) {
      tools.set(id, body.tool_config)
      return reply(200, { id, tool_config: body.tool_config })
    }
  }
  if (url.pathname === "/v1/convai/conversation/get-signed-url") {
    const agent = url.searchParams.get("agent_id")
    if (!agents.has(agent)) return fail(404, `Agent ${agent} not found`)
    return reply(200, { signed_url: `wss://api.elevenlabs.io/v1/convai/conversation?agent_id=${agent}&conversation_signature=signed` })
  }
  if (area === "convai" && kind === "conversations" && request.method === "DELETE") {
    return conversations.delete(id) ? reply(200, {}) : fail(404, "No such conversation")
  }
  if (url.pathname === "/v1/voices/add" && request.method === "POST") {
    // Read with Node's own form parser, so a malformed form fails here.
    let form
    try { form = await new Response(bytes, { headers: { "content-type": type } }).formData() } catch (error) { return fail(422, `Bad form: ${error}`) }
    const [name, file] = [form.get("name"), form.get("files")]
    if (!name || !file?.size) return fail(422, "name and files are required")
    log("recording", JSON.stringify(name), file.name, file.type, file.size, createHash("sha256").update(Buffer.from(await file.arrayBuffer())).digest("hex").slice(0, 16))
    if (env.CLONE === "free") return fail(403, "A paid subscription is required to access this feature.", "subscription_required")
    if (env.CLONE === "protected") return fail(403, "This voice is protected and cannot be cloned.", "voice_protected")
    const voice_id = `clone_${++ids}`
    clones.set(voice_id, voice(voice_id, name, "cloned", { is_owner: true, labels: {}, voice_verification: { requires_verification: env.CLONE === "verify", is_verified: false } }))
    return reply(200, { voice_id, requires_verification: env.CLONE === "verify" })
  }
  if (area === "voices" && request.method === "DELETE") {
    return clones.delete(kind) ? reply(200, { status: "ok" }) : fail(404, "Voice not found", "voice_not_found")
  }
  if (url.pathname === "/v2/voices") {
    return reply(200, { has_more: false, total_count: 2, voices: [...clones.values(),
      voice("CwhRBWXzGAHq8TQ4Fs17", "Roger - Laid-Back", "premade", { labels: { gender: "male" } }),
      voice("own1", "Мой голос", "cloned", { is_owner: true, labels: { gender: "male", descriptive: "calm" } })] })
  }
  if (url.pathname === "/v1/shared-voices") {
    return reply(200, { has_more: false, voices: [
      voice("lib1", "Egor - Calm, Natural and Clear", "professional", { gender: "male", age: "middle_aged", descriptive: "calm" }),
      voice("lib2", "Olga – Soft", "professional", { gender: "female", age: "young", descriptive: "soft" })] })
  }
  fail(404, "Not Found")
})

const tone = (seconds, pitch) => Buffer.from(Int16Array.from({ length: 24_000 * seconds }, (_, i) => 6000 * Math.sin(i / pitch)).buffer).toString("base64")

new WebSocketServer({ server }).on("connection", (ws, request) => {
  const query = new URL(request.url, "http://mock").searchParams
  const agent = agents.get(query.get("agent_id"))
  const nth = ++connections
  log(`connection ${nth}`, request.url)
  if (!agent || (agent.platform_settings.auth.enable_auth && !query.get("conversation_signature"))) return ws.close(3000, "Unauthorized")
  const config = agent.conversation_config
  const timers = []
  let mute = false, started = false, event = 0, voices = 0, speaking = 0, quiet = 0, activity = 0, sounds = 0
  const pitches = {}
  let pitch = 12
  const send = message => { if (!mute && ws.readyState === 1) ws.send(JSON.stringify(message)) }
  let until = 0, waiting, turns = 0, askedTool = false, reply = ""
  const wants = name => config.conversation.client_events.includes(name)
  const timeout = Number(env.TURN_TIMEOUT ?? config.turn.turn_timeout) * 1000
  const listen = () => {
    clearTimeout(waiting)
    waiting = setTimeout(() => { log("turn timeout"); say("Ты ещё здесь?") }, Math.max(0, until - performance.now()) + timeout)
  }
  const say = (text, seconds = 1.5) => {
    event++
    reply = text
    send({ type: "agent_response", agent_response_event: { agent_response: text, event_id: event, response_id: `r${event}` } })
    for (let i = 0; i < seconds * 2; i++) send({ type: "audio", audio_event: { audio_base_64: tone(0.5, pitch), event_id: event } })
    until = Math.max(until, performance.now()) + seconds * 1000
    if (wants("agent_response_complete")) send({ type: "agent_response_complete", agent_response_complete_event: { event_id: event } })
    listen()
  }
  const answer = text => {
    send({ type: "user_transcript", user_transcription_event: { user_transcript: text, event_id: ++event } })
    turns++
    if (askedTool || nth > 1) return say("[warmly] Ответ номер " + turns + ".", 6)
    askedTool = true
    say("Сейчас посмотрю.", 0.5)
    clearTimeout(waiting)
    if (env.FINISH) return send({ type: "client_tool_call", client_tool_call: { tool_name: "finish_call", tool_call_id: "t0", parameters: {}, event_id: event, expects_response: true } })
    if (env.DROP_TOOL) setTimeout(() => { log("drop during the tool"); ws.terminate() }, 50)
    for (const [id, name, parameters] of [["t1", "search_notes", { query: "хлеб" }], ["t2", "read_review", { period: "week" }]]) {
      send({ type: "client_tool_call", client_tool_call: { tool_name: name, tool_call_id: id, parameters, event_id: event, expects_response: true } })
    }
  }
  const results = new Set()

  const begin = data => {
    const override = data.conversation_config_override ?? {}
    const allowed = agent.platform_settings.overrides.conversation_config_override
    const check = (given, may, path) => {
      for (const [key, value] of Object.entries(given)) {
        if (may?.[key] === true) continue
        if (typeof value === "object" && typeof may?.[key] === "object") { check(value, may[key], `${path}${key}.`); continue }
        throw `Override for field '${path}${key}' is not allowed by config.`
      }
    }
    try { check(override, allowed, "") } catch (reason) { return ws.close(1008, reason) }
    const prompt = override.agent?.prompt?.prompt ?? config.agent.prompt.prompt
    if (/\{\{.*?\}\}/.test(prompt)) return ws.close(1008, "Missing required dynamic variables")
    const tts = { ...config.tts, ...override.tts }
    if (tts.voice_id === env.NO_VOICE || (tts.voice_id.startsWith("clone_") && !clones.has(tts.voice_id))) return ws.close(1008, `A voice with voice_id ${tts.voice_id} was not found.`)
    if ((tts.speed ?? 1) !== 1 && tts.model_id.startsWith("eleven_v4")) log("WRONG: v4 has no speed")
    pitch = 8 + [...tts.voice_id].reduce((sum, c) => sum + c.charCodeAt(0), 0) % 20
    log("starts:", JSON.stringify({ ...override, agent: { ...override.agent, prompt: `${prompt.length} characters` } }))
    const past = prompt.split("Расшифровка (последние реплики внизу):")[1]
    if (past) log("history:", past.trim().replaceAll("\n", " | "))
    started = true
    const conversation_id = `conv_${++ids}`
    conversations.add(conversation_id)
    send({ type: "conversation_initiation_metadata", conversation_initiation_metadata_event: {
      conversation_id, agent_output_audio_format: config.tts.agent_output_audio_format, user_input_audio_format: config.asr.user_input_audio_format } })
    const first = override.agent?.first_message ?? config.agent.first_message
    if (first) say(first)
    else listen()
    let ping = 0
    timers.push(setInterval(() => send({ type: "ping", ping_event: { event_id: ++ping, ping_ms: 20 } }), 1000))
    if (nth === 1 && env.DROP) timers.push(setTimeout(() => { log("drop"); ws.terminate() }, env.DROP * 1000))
    if (nth === 1 && env.MUTE) timers.push(setTimeout(() => { log("mute"); mute = true }, env.MUTE * 1000))
  }

  ws.on("message", raw => {
    const message = JSON.parse(raw)
    if (mute) return
    if (message.user_audio_chunk) {
      if (!started) return log("WRONG: audio before the start")
      const pcm = Buffer.from(message.user_audio_chunk, "base64")
      let peak = 0
      for (let i = 0; i + 1 < pcm.length; i += 2) peak = Math.max(peak, Math.abs(pcm.readInt16LE(i)))
      if (wants("vad_score") && ++voices % 3 === 0) send({ type: "vad_score", vad_score_event: { vad_score: peak > 500 ? 0.9 : 0.01 } })
      if (peak > 500) {
        quiet = 0
        clearTimeout(waiting)
        if (++speaking === 3 && performance.now() < until) { // Talked over.
          until = 0
          send({ type: "interruption", interruption_event: { event_id: event } })
          send({ type: "audio", audio_event: { audio_base_64: tone(0.5, 3), event_id: event } }) // Late: must be dropped.
          send({ type: "agent_response_correction", agent_response_correction_event: {
            original_agent_response: reply, corrected_agent_response: reply.slice(0, 14) + "—", event_id: event, response_id: `r${event}` } })
        }
      } else if (speaking && ++quiet === (config.turn.turn_eagerness === "patient" ? 15 : 7)) {
        speaking = 0
        answer(`вопрос ${++sounds} соединения ${nth}`)
      }
      return
    }
    if (message.type === "pong") return
    log(JSON.stringify(message).slice(0, message.type === "conversation_initiation_client_data" ? 60 : 300))
    if (message.type === "conversation_initiation_client_data") return begin(message)
    if (message.type === "user_activity") { activity++; return listen() }
    if (message.type === "user_message") return answer(message.text)
    if (message.type === "client_tool_result") {
      results.add(message.tool_call_id)
      if (results.size === 2 && !env.DROP_TOOL) say("[warmly] Ты писал про ржаной хлеб.", 6)
    }
  })
  ws.on("close", code => { log(`connection ${nth} closed`, code); clearTimeout(waiting); timers.forEach(clearInterval) })
})
server.listen(port, "127.0.0.1", () => log("mock on", port))
process.on("SIGTERM", () => { log("agents", agents.size, "tools", tools.size, "conversations left", [...conversations].join(" ") || "none"); process.exit(0) })
