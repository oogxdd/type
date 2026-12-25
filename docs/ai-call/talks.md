# Free conversation ("Разговор")

A second way to call, next to the assistant: he calls when he feels like
talking, stops when he likes and comes back a day or a month later. Written
2026-12-25; no real model has been called with these prompts yet.

## Using it

- Settings → AI call → **Conversation**; **Begin with** picks an opening for
  the next call only.
- Shortcuts → **Talk to AI** → Kind: Assistant or Conversation. Shortcuts made
  earlier have no value there and get the default, Assistant. The Shortcut does
  not follow the choice in Settings.
- «Предложи что-нибудь»: an opening. «Не записывай это»: that part is kept
  nowhere. «Забудь тему …»: it leaves the memory.

## Files

| File | Role |
|---|---|
| `AICallTalk.swift` | The two modes, openings, what a conversation starts with, its prompts. |
| `AICallTalkRecord.swift` | The call on disk while it lasts; filing it, also after a crash. |
| `AICallTalkMemory.swift` | The memory note, line by line. |
| `AICallTranscript.swift` | The turns and what of them is left out. |
| `AICallTalkPrivacy.swift` | What of a note may leave the phone (both modes). |
| `AICallTalkSettings.swift` | The section in Settings. |

`context.patient` is true and `context.talk` is set; `AICallPrompt` then
returns the conversation's prompts, so a provider needs nothing special. The
weekly review is not in the context: it would steer him to last week.

## Openings

`_system/agent/interview*.md`. Exactly two sections reach the model, by name:
the block quote under `## Общий промпт` and, under `## Заходы`, each paragraph
that begins with a **bold name** (one paragraph per opening). Everything else,
including sections added later, is cut wherever the file is read: the context,
`read_note`, search. Of several files the last by name gives the prompt; openings
come from all. Without a file the conversation works, without openings.

## Memory

`_system/agent/talks.md` (`generated_by: ai`): topics, openings (коснулись /
поговорили), the last 12 conversations with where they stopped and the
transcript's path. The model adds to it with `remember`. The changes wait in the
call's record and are written once, when the call is filed: nothing left out can
reach the synced note, or Git's history of it, in between. The write goes
through `writeNoteChecked`: if the note changed, it is read again and the change
made again. A topic's line edited by someone during the call stays, with the new
text under it. Only the first, empty note is made by the app itself (the core
picks its own file names), never over an existing file.

A conversation starts with this memory (up to 6,000 characters) and the last
1,500 characters of the last transcript, which covers a call that broke off.

## «Не записывай»

The model calls `do_not_record` (what he just told, what he is about to tell,
from some words on, the last minutes, everything, a pause). In case it does not,
or the transcript comes late, the phone also looks for such words in his turns
(`AICallPrivateRequest`). When unclear, more is left out: his whole last turn,
and the one before if the last is only the request. That text leaves the call's
file at once, `remember` made meanwhile is dropped, and one that repeats words
said only there is refused. The transcript says «Часть разговора не записана»,
the memory only that there was such a part. The vendor has still heard it, and
while the call lasts the model still knows it.

## Nothing is lost

`Application Support/TypeSwift/AI calls/<id>.json`, written within 1.5 s of new
words, not backed up, not synced, readable after the first unlock. It is deleted
once the call is filed. What a crash or a dead battery leaves is filed at the next
launch or before the next call, into the working folder it belongs to, dated by
its start. A flag set before the note is created, and the start time, keep it from
being filed twice.

## Length

60 minutes (assistant: 30). At 53 the model hears of it once: through
`AICallTellable.tell` if the provider has it, else with its next tool result
(`app_note`), so without `tell` and without a tool call it does not know.

## Privacy marks

All tools, the index, fragments and the start context read notes through
`AICallNotes.projected` → `AICallPrivacy`, which follows
`apps/notes-mcp/src/projection.ts`. The Rust core has no such function. It is a
line reader, not a Markdown parser: where a line does not settle it (tags in
unclosed or indented code, HTML near a fence, a tag alone on its line), it hides
more. Differences from the MCP:

- `nontake` hides the same span, block or note; anywhere else in the text
  `#nontake` withholds the whole note, as in the MCP.
- The text stays Markdown; link targets, comments and tag names are gone.
- A note with something hidden is shown under a neutral name: Stream files are
  named after their first words. `read_note` takes that name.
- Also out: dot files, links, files that are not notes, the agent's
  `observer-state`, `memory-updates`, `history`, `state`.

`Tools/ai-call/tests/privacy-cases.json` holds 500 random notes with the MCP's
answer to each; `privacy-cases.mjs` remakes them after a change of the rules.

## Checks

```sh
cd apps/ios/Tools/ai-call
./test.sh                                      # ~25 s, no key, mock on port 8818
./ai-call --talk --mic                         # talk; needs a key and headphones
./ai-call --opening "Старая дача" --say q.aiff
```

The tool works on a copy of the notes in `build/scratch`, kept between runs so
that a second conversation knows of the first; `--fresh` starts over,
`AI_CALL_SCRATCH` puts it elsewhere. For other notes (`AI_CALL_NOTES`) the copy is
in the temporary folder.
