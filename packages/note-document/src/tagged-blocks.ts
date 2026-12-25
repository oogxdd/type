// The ProseMirror schema for tags in a note body: `::: #tag` containers become
// TagBlock nodes and `[text]{#tag}` spans become TagSpan marks. The notes MCP
// loads both to decide what a reader may see (apps/notes-mcp/src/projection.ts).

import { Node, Mark } from "@tiptap/core";
import { emptyTagAttrs, parseTagAttrs, formatTagAttrs, mergeTagAttrs } from "@typenotes/shared/tags";

const attributes = () => ({
  tags: { default: [], rendered: false },
  flags: { default: {}, rendered: false },
  unterminated: { default: false, rendered: false },
});
const read = (element: HTMLElement) => ({
  ...(parseTagAttrs(element.getAttribute("data-tag-attrs") ?? "") ?? emptyTagAttrs()),
  unterminated: element.hasAttribute("data-tag-unterminated"),
});
const render = (attrs: ReturnType<typeof read>) => ({
  "data-tag-attrs": formatTagAttrs(attrs),
  ...(attrs.unterminated ? { "data-tag-unterminated": "true" } : {}),
});

export const TagBlock = Node.create({
  name: "tagBlock", group: "block", content: "block+", defining: true,
  addAttributes: attributes,
  parseHTML: () => [{ tag: "div[data-tag-attrs]", getAttrs: read }],
  renderHTML: ({ node }) => ["div", render(node.attrs as ReturnType<typeof read>), 0],
});
export const TagSpan = Mark.create({
  name: "tagSpan", inclusive: false,
  addAttributes: attributes,
  parseHTML: () => [{ tag: "span[data-tag-attrs]", getAttrs: (element) => {
    let attrs = read(element);
    for (let parent = element.parentElement; parent; parent = parent.parentElement) {
      if (parent.matches("span[data-tag-attrs]")) attrs = { ...attrs, ...mergeTagAttrs(read(parent), attrs) };
    }
    return attrs;
  } }],
  renderHTML: ({ mark }) => ["span", render(mark.attrs as ReturnType<typeof read>), 0],
});
