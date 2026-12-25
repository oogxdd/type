# Tags in note bodies

Tags live in the Markdown text itself, so they stay with what they mark. The
desktop app shades tagged paragraphs and containers in the editor. The notes MCP
uses tags to decide what an AI agent may see ([rules](AI_NOTES_MCP.md)).

A whole note is tagged from the desktop palette: Cmd+K, then `tag name`. That
writes frontmatter, not the body (see **Note-wide tags**).

## Storage

```markdown
#todo позвонить в банк

::: #urgent researched=true
## Heading

Several paragraphs, lists, quotes or code blocks.
:::

A [short phrase]{#component number=42} inside a paragraph.
```

The shared attribute grammar lives in `packages/shared/src/tags.ts`, so previews
can use it without depending on DOM code. Names start with a Unicode letter or
number, then accept letters, numbers, `_./-`, up to 80 characters. Escaped `\_`
from notes written by the old desktop editor is accepted. Tags are whitespace separated; flags use
`key=value` or `key="quoted value"` with escaped quotes/backslashes.

A leading run tags the block; a mid-line hashtag is prose. `#fff` and `#123` at
the start of a block are tags when followed by content. `# Heading` remains an
ATX heading. Code fences are parsed before their contents can become tags.

Container fences contain at least three colons, with an exact-length closing
fence alone on its line. Outer fences are longer than nested fences. An
unterminated container covers the rest of the body.

There are no anchors, fingerprints or unresolved tags. Editing text externally
keeps its tag because the delimiters stay with the text.

## Note-wide tags

Note-wide names are separate metadata: `tags: [todo, urgent]` in the actual
frontmatter. `update_note_tags` updates these through Rust, preserving the body
and encryption, rather than prepending frontmatter to the body returned by read_note.

## Registry and colors

`<notes_root>/.type/tags.json` is a synced, version-1 registry:

```json
{"version":1,"tags":[{"name":"skip-ai","color":"#8b5cf6","description":""}]}
```

The registry only supplies colors and descriptions; a name it does not list is
still a tag. Colors are six-digit hex. The core reads and writes the file and
mobile has an API for it, but no app has an editor for it now: the one in the old
desktop app is gone. The desktop editor picks a color from the tag's name instead.

Mobile stores the same Markdown and has Rust/UniFFI registry and note-tag APIs.
It does not yet have tag highlighting or a registry editor. Preserve delimiters
when editing there; deleting a privacy delimiter can change what MCP exposes.

## Verification

`npm test` covers the grammar and which text each tag applies to.
`cargo test --workspace --lib` covers frontmatter and registry persistence.
`npm run mcp:build && npm run mcp:test` and `node scripts/test-notes-mcp.mjs`
exercise the shared privacy projection and real stdio canaries. See
[AI_NOTES_MCP.md](AI_NOTES_MCP.md) for the manual privacy check.
