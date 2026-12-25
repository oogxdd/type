// A stand-in for Gemini Live, written from Google's documentation (see
// docs/ai-call/google.md). Hears by loudness, waits for silenceDurationMs,
// answers through a tool, refuses what the documentation says is refused, and
// prints every event it gets except audio.
//
//   node mocks/gemini.mjs PORT [SCENARIO…]
//   voice=NAME   the second question calls change_voice
//   goaway=S:L   the first connection says goAway after S seconds, L left
//   drop=S       the first connection breaks after S seconds
//   droptool     the first connection breaks while a tool runs
//   refuse=NAME  that voice is refused (a copied one: "permission denied")
//   stall        the second connection is never set up
//   quota        the session ends with "quota exceeded"
//   record=FILE  writes what it gets (one JSON per line, audio cut)
import { appendFileSync, writeFileSync } from "node:fs"
import { createServer } from "node:http"
import { createRequire } from "node:module"
const { WebSocketServer } = createRequire(import.meta.url)("ws")
const port = Number(process.argv[2] ?? 8813)
const options = Object.fromEntries(process.argv.slice(3).map(a => { const [k, v = "1"] = a.split("="); return [k, v] }))
if (options.record) writeFileSync(options.record, "")
const started = Date.now()
const log = (...text) => console.log(((Date.now() - started) / 1000).toFixed(2).padStart(6), ...text)
const studio = ["Zephyr", "Puck", "Charon", "Kore", "Fenrir", "Leda", "Orus", "Aoede", "Callirrhoe", "Autonoe",
  "Enceladus", "Iapetus", "Umbriel", "Algieba", "Despina", "Erinome", "Algenib", "Rasalgethi", "Laomedeia", "Achernar",
  "Alnilam", "Schedar", "Gacrux", "Pulcherrima", "Achird", "Zubenelgenubi", "Vindemiatrix", "Sadachbia", "Sadaltager",
  "Sulafat"]
const listed = [
  { id: "voice_mine", type: "replicated", display_name: "Мой голос" },
  { id: "Galina", type: "prebuilt", display_name: "Galina", language_code: "ru-RU", gender: "female", pitch: "low", persona: "Warm" },
  { id: "Kore", type: "prebuilt", display_name: "Kore", language_code: "ru-RU", gender: "female" },
  { id: "Boris", type: "prebuilt", display_name: "Boris", language_code: "ru-RU", gender: "male", pitch: "low" },
]
const seconds = s => Buffer.from(Int16Array.from({ length: 24000 * s }, (_, i) => 6000 * Math.sin(i / 12)).buffer)
let connections = 0, questions = 0, audioBytes = 0, firstAudio = 0

const http = createServer((request, response) => {
  const url = new URL(request.url, "http://mock")
  log(request.method, request.url)
  if (request.method === "DELETE") {
    const at = listed.findIndex(v => v.type === "replicated" && url.pathname === `/v1beta/voices/${v.id}`)
    if (at < 0) response.writeHead(404)
    else listed.splice(at, 1)
    return response.end(at < 0 ? '{"error":{"message":"Voice not found."}}' : "{}")
  }
  const types = url.searchParams.getAll("type"), languages = url.searchParams.getAll("language_code")
  const found = listed.filter(v => types.includes(v.type) && (!languages.length || languages.includes(v.language_code)))
  const at = Number(url.searchParams.get("page_token") ?? 0) // Two to a page.
  response.end(JSON.stringify({ voices: found.slice(at, at + 2), next_page_token: found.length > at + 2 ? `${at + 2}` : "" }))
})

new WebSocketServer({ server: http }).on("connection", (ws, request) => {
  const number = ++connections, tag = `#${number}`
  log(tag, "connect", request.url.split(".").pop(), "key:", Boolean(request.headers["x-goog-api-key"]))
  const send = e => ws.readyState === 1 && ws.send(JSON.stringify(e))
  const refuse = why => { log(tag, "REFUSED", why); ws.close(1007, why) }
  let setup, history = false, silence = 800, loud = false, quietMs = 0, playing, pendingCall
  const content = c => send({ serverContent: c })

  // An answer arrives at once; its turn is complete when it has been played.
  const say = (text, length = 1) => {
    clearTimeout(playing)
    const words = text.split(" ")
    content({ modelTurn: { role: "model", parts: [{ inlineData: { mimeType: "audio/pcm;rate=24000", data: seconds(length).toString("base64") } }] },
              outputTranscription: { text: words[0] } })
    for (const word of words.slice(1)) content({ outputTranscription: { text: " " + word } })
    content({ generationComplete: true })
    playing = setTimeout(() => {
      playing = undefined
      content({ turnComplete: true, interactionStatus: "IDLE" })
      send({ usageMetadata: { promptTokenCount: 9000, responseTokenCount: 25 * length, totalTokenCount: 9000 + 25 * length } })
    }, length * 1000)
  }
  const call = (name, args) => {
    pendingCall = `call-${number}-${questions}`
    send({ toolCall: { functionCalls: [{ id: pendingCall, name, args }] } })
    if (options.droptool && number === 1) { log(tag, "DROP while the tool runs"); ws.terminate() }
  }
  const answer = () => {
    questions++
    content({ inputTranscription: { text: ` вопрос ${questions}.` } })
    if (options.voice && questions === 2) return call("change_voice", { voice: options.voice })
    if (questions === 1) return call("search_notes", { query: "хлеб" })
    say(`Ответ номер ${questions}.`, 4)
  }
  const hear = pcm => {
    let peak = 0
    for (let i = 0; i + 1 < pcm.length; i += 2) peak = Math.max(peak, Math.abs(pcm.readInt16LE(i)))
    if (peak > 500) {
      if (!loud) {
        loud = true
        log(tag, "speech begins", playing ? "(over the answer)" : "")
        if (playing) { clearTimeout(playing); playing = undefined; content({ interrupted: true }); content({ turnComplete: true }) }
        content({ inputTranscription: { text: " Мой" } })
      }
      quietMs = 0
    } else if (loud && (quietMs += pcm.length / 32) >= silence) { loud = false; log(tag, `speech over after ${quietMs} ms of silence`); answer() }
  }

  ws.on("close", code => { clearTimeout(playing); log(tag, "closed", code, `audio so far ${(audioBytes / 32000).toFixed(1)} s in ${((Date.now() - firstAudio) / 1000).toFixed(1)} s`) })
  ws.on("message", raw => {
    const e = JSON.parse(raw), [kind, ...more] = Object.keys(e)
    const audio = e.realtimeInput?.audio
    if (options.record && !(audio && audioBytes)) appendFileSync(options.record, JSON.stringify(e, (k, v) => audio && k === "data" ? "" : v) + "\n")
    if (more.length) return refuse("exactly one field per message")
    if (audio) {
      if (!setup || history) return refuse("audio before the session was ready")
      if (audio.mimeType !== "audio/pcm;rate=16000") return refuse("mimeType")
      firstAudio ||= Date.now()
      const pcm = Buffer.from(audio.data, "base64")
      audioBytes += pcm.length
      for (let i = 0; i < pcm.length; i += 3200) hear(pcm.subarray(i, i + 3200))
      return
    }
    if (kind === "setup") {
      const s = e.setup, voice = s.generationConfig?.speechConfig?.voiceConfig ?? {}
      const name = voice.voice ?? voice.prebuiltVoiceConfig?.voiceName
      log(tag, "setup", s.model, name, s.generationConfig.speechConfig.languageCode, JSON.stringify(s.realtimeInputConfig ?? {}),
        JSON.stringify(s.contextWindowCompression), "history:", JSON.stringify(s.historyConfig), "resumption:", JSON.stringify(s.sessionResumption))
      s.systemInstruction.parts.slice(1).forEach(p => log(tag, "  instruction:", p.text))
      if (options.quota) return ws.close(1011, "You exceeded your current quota, please check your plan and billing details.")
      if (!["models/gemini-3.8-live", "models/gemini-4-live"].includes(s.model)) return ws.close(1008, `${s.model} is not found for API version v1beta`)
      if (s.model.includes("3.8") && !studio.includes(name)) return refuse(`voice ${name} is not available for this model`)
      if (name === options.refuse && voice.voice) return ws.close(1008, "Permission denied: voice replication needs Tier 3")
      if (name === options.refuse) return refuse(`voice ${name} is not available`)
      if (s.proactivity || s.enableAffectiveDialog || s.generationConfig.thinkingConfig) return refuse("unsupported setting")
      setup = s
      history = s.historyConfig?.initialHistoryInClientContent === true
      silence = s.realtimeInputConfig?.automaticActivityDetection?.silenceDurationMs ?? 800
      if (options.stall && number === 2) return log(tag, "STALL")
      setTimeout(() => send({ setupComplete: {} }), 200)
      if (number === 1 && options.goaway) {
        const [after, left] = options.goaway.split(":").map(Number)
        setTimeout(() => { log(tag, "goAway"); send({ goAway: { timeLeft: `${left}s` } }) }, after * 1000)
        setTimeout(() => ws.close(1011, "deadline"), (after + left) * 1000)
      }
      if (number === 1 && options.drop) setTimeout(() => { log(tag, "DROP"); ws.terminate() }, options.drop * 1000)
      return
    }
    log(tag, JSON.stringify(e).slice(0, 700))
    if (kind === "clientContent") {
      const turns = e.clientContent.turns
      if (turns[0].role !== "user" || turns.some(t => !["user", "model"].includes(t.role) || !t.parts[0].text)) return refuse("turns")
      if (history && e.clientContent.turnComplete) history = false // Does not start an answer.
    } else if (e.realtimeInput?.text) {
      if (history) return refuse("text before the history was complete")
      say(number === 1 ? "Привет, слушаю." : "Продолжаю разговор.")
    } else if (kind === "toolResponse") {
      const [response] = e.toolResponse.functionResponses
      if (response.id !== pendingCall) return refuse(`unknown call ${response.id}`)
      say(`Ответ номер ${questions}.`, 4)
    }
  })
})
http.listen(port, "127.0.0.1", () => log("mock on", port, JSON.stringify(options)))
