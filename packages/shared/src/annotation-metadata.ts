// Removes metadata that old Type versions stored inside note bodies: inline
// annotation lines and a trailing "lens" comment. Previews and the notes MCP
// must never show either, so both strip them here before reading a body.

const INLINE_ANNOTATION_LINE_RE = /^type_annotations_b64:\s*[A-Za-z0-9+/=]{16,}\s*$/;
const LENS_BLOCK_RE = /(?:\n{1,2})?<!--\s*type:lens:v1\s*\n[\s\S]*?\n-->\s*$/;

const removeInlineAnnotationLine = (markdown: string) =>
  markdown
    .split("\n")
    .filter((line) => !INLINE_ANNOTATION_LINE_RE.test(line.trim()))
    .join("\n");

/** Drops the lens comment that ends a note, with the blank space before it. */
const stripLensBlock = (markdown: string) => {
  const match = markdown.match(LENS_BLOCK_RE);
  return match?.index === undefined
    ? markdown
    : markdown.slice(0, match.index).replace(/\s+$/g, "");
};

/** The note text as its author wrote it, with LF line endings. */
export const stripInlineAnnotationMetadata = (markdown: string) =>
  removeInlineAnnotationLine(stripLensBlock(markdown.replace(/\r\n/g, "\n")));
