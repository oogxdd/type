// @vitest-environment jsdom
import { describe, it, expect } from "vitest";
import { getSchema } from "@tiptap/core";
import StarterKit from "@tiptap/starter-kit";
import { DOMParser } from "@tiptap/pm/model";
import { TagBlock, TagSpan } from "./tagged-blocks";
import { markdownToHtml } from "./markdown";

const schema = getSchema([StarterKit, TagBlock, TagSpan]);

/** Every piece of text with the tags that apply to it, outermost first. */
function taggedText(markdown: string): Array<[text: string, tags: string]> {
  const element = document.createElement("div");
  element.innerHTML = markdownToHtml(markdown);
  const pieces: Array<[string, string]> = [];
  const doc = DOMParser.fromSchema(schema).parse(element);
  doc.descendants((node, pos) => {
    if (!node.isText) return;
    const names: string[] = [];
    const $pos = doc.resolve(pos);
    for (let depth = 1; depth <= $pos.depth; depth++) {
      if ($pos.node(depth).type.name === "tagBlock") names.push(...$pos.node(depth).attrs.tags);
    }
    for (const mark of node.marks) if (mark.type.name === "tagSpan") names.push(...mark.attrs.tags);
    pieces.push([node.text ?? "", names.join(" ")]);
  });
  return pieces;
}

describe("plain-text spacing", () => {
  it("turns every blank source line into one empty paragraph", () => {
    const blanks = (markdown: string) => (markdownToHtml(markdown).match(/<p><\/p>/g) ?? []).length;
    expect(blanks("first\nsecond")).toBe(0);
    expect(blanks("first\n\n\nsecond")).toBe(2);
    expect(blanks("\n\nfirst")).toBe(2);
    expect(blanks("first\n\n")).toBe(2);
    expect(blanks("first\n\nsecond\n\n\nthird\n\n\nfourth\n\n\n\nfifth")).toBe(8);
  });
  it("treats whitespace-only lines and Windows line endings as blank lines", () => {
    expect(markdownToHtml("first\r\n  \r\n\t\r\nsecond")).toBe(markdownToHtml("first\n\n\nsecond"));
  });
  it("keeps trailing blank lines inside an unfinished code fence literal", () => {
    expect(markdownToHtml("```\nfirst\n\n\n")).toBe("<pre><code>first\n\n</code></pre>\n");
  });
  for (const source of ["```\nfirst\n\n\nsecond\n```", "~~~\nfirst\n\n\n\nsecond\n~~~", "    first\n\n\n    second", "::: #code\n```\nfirst\n\n\nsecond\n```\n:::"]) {
    it(`does not insert spacing markers in code: ${source}`, () => {
      const html = markdownToHtml(source);
      expect(html).not.toContain("NV_EMPTY_LINE_TOKEN");
      expect(html).toContain("first\n\n\n");
    });
  }
});

describe("body tags", () => {
  it("limits a leading tag to its own paragraph", () => {
    expect(taggedText("#skip-ai private\n\npublic")).toEqual([["private", "skip-ai"], ["public", ""]]);
  });
  it("covers everything inside a container, and nothing after it", () => {
    expect(taggedText("::: #skip-ai\none\n\ntwo\n:::\npublic"))
      .toEqual([["one", "skip-ai"], ["two", "skip-ai"], ["public", ""]]);
  });
  it("nests containers by fence length", () => {
    expect(taggedText(":::: #a\n::: #b\nfirst\n\nsecond\n:::\nthird\n::::"))
      .toEqual([["first", "a b"], ["second", "a b"], ["third", "a"]]);
  });
  it("extends an unterminated container to the end of the note", () => {
    expect(taggedText("::: #skip-ai\nsecret\n\nlast")).toEqual([["secret", "skip-ai"], ["last", "skip-ai"]]);
    expect(markdownToHtml("::: #skip-ai\nsecret")).toContain("data-tag-unterminated");
  });
  it("does not close a container on a fence inside code", () => {
    expect(taggedText("::: #a\n```\n:::\n```\nstill\n:::").map(([, tags]) => tags)).toEqual(["a", "a"]);
  });
  it("gives nested spans the tags of the spans around them", () => {
    expect(taggedText("[outer [inner]{#b}]{#a}")).toEqual([["outer ", "a"], ["inner", "a b"]]);
  });
  it("keeps a brace inside a quoted flag", () => {
    expect(taggedText('[text]{#a who="a}b"} after')).toEqual([["text", "a"], [" after", ""]]);
  });
  it("leaves mid-line hashtags and headings as prose", () => {
    expect(taggedText("цвет #fff в середине строки")).toEqual([["цвет #fff в середине строки", ""]]);
    expect(taggedText("# обычный заголовок")).toEqual([["обычный заголовок", ""]]);
  });
  it("keeps code literal", () => { expect(markdownToHtml("```\n#skip-ai code\n``` ")).not.toContain("data-tag-attrs"); });
  it("flags malformed openers", () => { expect(markdownToHtml("::: #bad!!\nsecret")).toContain("data-tag-invalid"); });
});
