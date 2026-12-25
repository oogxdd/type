// Two free conversations over the Grok protocol, for test.sh: the first is
// told a secret and asked not to record it, remembers a topic, and stays on
// the line until the caller is killed; the second says goodbye. Prints the
// instructions each session got. node mocks/talk.mjs PORT
import { createRequire } from "node:module"
const require = createRequire(import.meta.url)
const { WebSocketServer } = require("ws")
const port = Number(process.argv[2] ?? 8818)
const wait = ms => new Promise(done => setTimeout(done, ms))
let sessions = 0
new WebSocketServer({ port }).on("connection", ws => {
  const session = ++sessions
  const send = event => ws.readyState === 1 && ws.send(JSON.stringify(event))
  const caller = text => send({ type: "conversation.item.input_audio_transcription.completed", transcript: text })
  const model = text => send({ type: "response.output_audio_transcript.delta", delta: text })
  const answers = new Map()
  const tool = (name, args) => {
    const id = `${session}-${name}-${Math.random()}`
    send({ type: "response.function_call_arguments.done", call_id: id, name, arguments: JSON.stringify(args) })
    send({ type: "response.done", response: { status: "completed" } })
    return new Promise(done => answers.set(id, done))
  }
  const talk = [
    async () => {
      model("Привет, слушаю.")
      caller("Смотрел помещение на Садовой, просят девяносто тысяч.")
      model("И что ты решил?")
      await tool("remember", { topic: "Пекарня", text: "Смотрел помещение на Садовой.", opening: "Закваска Борис", opening_done: true })
      caller("Хозяйка по секрету сказала, что КАНАРЕЙКА продаёт дом.")
      await tool("remember", { topic: "Хозяйка", text: "КАНАРЕЙКА продаёт дом" })
      model("Вот это новость.")
      caller("Не записывай это, пожалуйста.")
      console.log("TOOL", await tool("do_not_record", { what: "last" }))
      model("Хорошо.")
      caller("А хлеб сегодня поднялся.")
      await wait(2500)
      console.log("READY")
    },
    async () => {
      model("Привет.")
      caller("Всё, пойду спать. Пока!")
      await tool("remember", { stopped: "пошёл спать" })
      model("Пока.")
      await tool("end_call", {})
    },
  ]
  ws.on("message", raw => {
    const event = JSON.parse(raw)
    if (event.type === "session.update") {
      console.log(`SESSION ${session}\n${event.session.instructions}\nTOOLS ${event.session.tools.map(t => t.name)}\nEND`)
      send({ type: "session.updated", session: {} })
      talk[session - 1]?.()
    }
    if (event.item?.type === "function_call_output") answers.get(event.item.call_id)?.(event.item.output)
  })
}).on("listening", () => console.log("mock on", port))
