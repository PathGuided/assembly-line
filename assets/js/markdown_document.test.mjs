import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import path from "node:path"
import {fileURLToPath} from "node:url"

import {linkPolicy, openMarkdown} from "./markdown_document.mjs"

function clone(value) {
  return JSON.parse(JSON.stringify(value))
}

function walk(node, visitor) {
  if (!node || typeof node !== "object") return
  if (visitor(node) === false) return
  if (Array.isArray(node.content)) {
    for (const child of node.content) walk(child, visitor)
  }
}

function replaceFirstText(doc, from, to) {
  let changed = false
  walk(doc, node => {
    if (changed) return false
    if (node.type === "text" && typeof node.text === "string" && node.text.includes(from)) {
      node.text = node.text.replace(from, to)
      changed = true
      return false
    }
  })
  assert.equal(changed, true, `expected to find text ${JSON.stringify(from)}`)
  return doc
}

function replaceExactText(doc, from, to) {
  let changed = false
  walk(doc, node => {
    if (changed) return false
    if (node.type === "text" && node.text === from) {
      node.text = to
      changed = true
      return false
    }
  })
  assert.equal(changed, true, `expected exact text node ${JSON.stringify(from)}`)
  return doc
}

function editFirstOccurrence(source, from, to) {
  const model = openMarkdown(source)
  const edited = clone(model.doc)
  replaceFirstText(edited, from, to)
  return {model, edited, original: clone(model.doc)}
}

test("linkPolicy follows the allowed, editable and blocked table", () => {
  const open = [
    "https://example.com",
    "HTTP://example.com",
    "mailto:a@example.com",
    "https://example.com/path?q=1#frag",
  ]
  const edit = [
    "docs/plan.md",
    "../a.md",
    "/a",
    "//example.com/a",
    "docs/a:b.md",
    "#goal",
    "",
  ]
  const blocked = [
    "javascript:alert(1)",
    " JaVaScRiPt:alert(1)",
    "java\tscript:alert(1)",
    "data:text/html,x",
    "file:///etc/passwd",
    "foo:bar",
    "\n\tjavascript:alert(1)",
  ]
  for (const href of open) assert.equal(linkPolicy(href), "open", href)
  for (const href of edit) assert.equal(linkPolicy(href), "edit", href)
  for (const href of blocked) assert.equal(linkPolicy(href), "blocked", href)
})

test("fidelity examples edit only the edited block and undo restores the exact source", () => {
  const cases = [
    {
      name: "heading beside list and table",
      source: "# Alerts\n\n* one\n* two\n\n| a | b |\n|---|:-:|\n| 1 | 2 |\n",
      edit: doc => replaceExactText(doc, "Alerts", "Usage alerts"),
      expected: "# Usage alerts\n\n* one\n* two\n\n| a | b |\n|---|:-:|\n| 1 | 2 |\n",
    },
    {
      name: "table cell",
      source: "| a | b |\n|---|:-:|\n| 1 | 2 |\n",
      edit: doc => replaceExactText(doc, "2", "3"),
      expected: "| a | b |\n| --- | :-: |\n| 1 | 3 |\n",
    },
    {
      name: "front matter stays put",
      source: "---\nverdict: COMPATIBLE\n---\n\n# Proposal\n",
      edit: doc => replaceExactText(doc, "Proposal", "Plan"),
      expected: "---\nverdict: COMPATIBLE\n---\n\n# Plan\n",
    },
    {
      name: "list marks and text",
      source: "- **REQ-1:** Send at 80%.\n- **REQ-2:** Email the owner.\n",
      edit: doc => replaceFirstText(doc, "80%", "90%"),
      expected: "- **REQ-1:** Send at 90%.\n- **REQ-2:** Email the owner.\n",
    },
    {
      name: "protected inline token in list",
      source: "- one <br> two\n- three\n",
      edit: doc => replaceExactText(doc, "three", "four"),
      expected: "- one <br> two\n- four\n",
    },
    {
      name: "user_id is not underscored",
      source: "Check the limit\n",
      edit: doc => replaceFirstText(doc, "Check the limit", "Check the limit in user_id"),
      expected: "Check the limit in user_id\n",
    },
    {
      name: "adjacent blocks without blank line",
      source: "# A\ntext",
      edit: doc => replaceExactText(doc, "A", "B"),
      expected: "# B\ntext",
    },
    {
      name: "heading becomes paragraph",
      source: "# Title\nBody\n",
      edit: doc => {
        const heading = doc.content.find(node => node.type === "heading")
        heading.type = "paragraph"
        delete heading.attrs
      },
      expected: "Title\n\nBody\n",
    },
    {
      name: "delete middle block between lists",
      source: "- a\n\nmid\n\n- b\n",
      edit: doc => {
        doc.content = doc.content.filter(
          node => !(node.type === "paragraph" && node.content?.[0]?.text === "mid")
        )
      },
      expected: "- a\n\n- b\n",
    },
    {
      name: "CRLF edit then undo",
      source: "# A\r\n\r\nb\r\n",
      edit: doc => replaceExactText(doc, "A", "B"),
      expected: "# B\n\nb\n",
    },
    {
      name: "empty file typed into",
      source: "",
      edit: doc => {
        doc.content = [{type: "paragraph", content: [{type: "text", text: "Hello"}]}]
      },
      expected: "Hello\n",
    },
  ]

  for (const item of cases) {
    const model = openMarkdown(item.source)
    const edited = clone(model.doc)
    item.edit(edited)
    assert.equal(model.serialize(edited), item.expected, item.name)
    const undo = clone(model.doc)
    assert.equal(model.serialize(undo), item.source, `${item.name} undo`)
  }
})

test("editing a paragraph to match its neighbor preserves the neighbor's source", () => {
  const {model, edited} = editFirstOccurrence("**Draft**\n\n__Final__\n", "Draft", "Final")
  assert.equal(model.serialize(edited), "**Final**\n\n__Final__\n")
})

test("formatting a selection with edge spaces reopens with the word marked", () => {
  const model = openMarkdown("Say Hello world")
  for (const type of ["bold", "italic", "strike"]) {
    const edited = clone(model.doc)
    const word = {type: "text", text: "Hello", marks: [{type}]}
    edited.content[0].content = [
      {type: "text", text: "Say"},
      {...word, text: " Hello "},
      {type: "text", text: "world"},
    ]
    const reopened = openMarkdown(model.serialize(edited))
    assert.deepEqual(reopened.doc.content[0].content, [
      {type: "text", text: "Say "},
      word,
      {type: "text", text: " world"},
    ])
  }
})

test("pipes in code and links and a hard break stay within one table cell", () => {
  const model = openMarkdown("| X | Y |\n| --- | --- |\n| abc | 2 |\n")
  const edited = clone(model.doc)
  const code = {type: "text", text: "a|b", marks: [{type: "code"}]}
  const link = {type: "text", text: "docs", marks: [{type: "link", attrs: {href: "a|b"}}]}
  const cell = edited.content[0].content[1].content[0].content[0]
  cell.content = [code, {type: "hardBreak"}, link]
  const reopened = openMarkdown(model.serialize(edited))
  cell.content = [code, {type: "text", text: " "}, link]
  assert.deepEqual(reopened.doc, edited)
})

test("editing then restoring a CRLF block returns the original CRLF string", () => {
  const source = "# A\r\n\r\nb\r\n"
  const model = openMarkdown(source)
  const edited = clone(model.doc)
  replaceExactText(edited, "A", "B")
  assert.equal(model.serialize(edited), "# B\n\nb\n")
  replaceExactText(edited, "B", "A")
  assert.equal(model.serialize(edited), source)
})

test("every priv/spec_skills Markdown file round-trips unchanged and edits only one paragraph", () => {
  const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../priv/spec_skills")
  const files = fs.readdirSync(root).filter(name => name.endsWith(".md"))
  assert.ok(files.length > 0)

  for (const name of files) {
    const source = fs.readFileSync(path.join(root, name), "utf8")
    const model = openMarkdown(source)

    assert.ok(model.blocks.length > 0, `${name} has blocks`)
    for (const block of model.blocks) {
      assert.equal(block.editable, true, `${name} protected block (${block.reason}): ${block.source.slice(0, 80)}`)
      assert.equal(block.reason, null, `${name} editable block reason should be null`)
    }
    assert.equal(model.serialize(model.doc), source, `${name} round-trip`)

    const index = model.doc.content.findIndex(
      node => node.type === "paragraph" && (node.content || []).some(child => child.type === "text" && child.text.trim() !== "")
    )
    assert.ok(index >= 0, `${name} has an editable paragraph`)

    const edited = clone(model.doc)
    const paragraph = edited.content[index]
    paragraph.content = [
      {type: "text", text: "Corpus edit "},
      ...paragraph.content.slice(1),
    ]
    const updated = model.serialize(edited)
    assert.notEqual(updated, source, `${name} edit changes content`)
    assert.ok(updated.includes("Corpus edit"), `${name} keeps the edit`)

    for (let i = 0; i < model.blocks.length; i += 1) {
      if (i === index) continue
      const blockSource = model.blocks[i].source
      if (blockSource.trim() === "") continue
      assert.ok(updated.includes(blockSource), `${name} keeps unedited block ${i}`)
    }
  }
})

const editableFixture = `# Heading 1
## Heading 2
### Heading 3
#### Heading 4
##### Heading 5
###### Heading 6

Paragraph with **bold**, *italic*, ~~strike~~, \`inline code\`, [link](https://example.com "Title"), <https://example.com>, and https://example.com/path\\
hard break.

- bullet one
  - nested two
- bullet two

1. numbered one
2. numbered two

- [ ] todo
- [x] done

> quoted **text**

\`\`\`js info string
const x = 1
\`\`\`

---

| Name | Value |
| :--- | :---: |
| alpha | \`beta\` |
`

test("authored fixture has every editable construct and no protected block", () => {
  const model = openMarkdown(editableFixture)
  assert.ok(model.blocks.length >= 14)
  assert.deepEqual(
    model.blocks.filter(block => !block.editable).map(block => [block.reason, block.source]),
    []
  )
  for (const block of model.blocks) {
    assert.equal(block.reason, null)
  }
  assert.equal(model.serialize(model.doc), editableFixture)

  const edits = [
    ["Heading 1", "Heading One", "# Heading One\n"],
    ["Paragraph with", "Text with", null],
    ["bullet one", "bullet 1", "- bullet 1\n"],
    ["numbered one", "numbered 1", "1. numbered 1\n"],
    ["todo", "todo item", "- [ ] todo item\n"],
    ["quoted", "quote", null],
    ["const x = 1", "const x = 2", null],
    ["alpha", "beta", null],
  ]
  for (const [from, to, expected] of edits) {
    const modelCopy = openMarkdown(editableFixture)
    const edited = clone(modelCopy.doc)
    replaceFirstText(edited, from, to)
    const result = modelCopy.serialize(edited)
    assert.ok(result.includes(to), `${from} edit appears`)
    if (expected) assert.ok(result.includes(expected), `${from} expected canonical form`)
  }
})

test("canonical forms for new and edited blocks", () => {
  const cases = [
    ["# One\n", "One", "Two", "# Two\n"],
    ["## Two\n", "Two", "Three", "## Three\n"],
    ["**a**\n", "a", "b", "**b**\n"],
    ["*a*\n", "a", "b", "*b*\n"],
    ["~~a~~\n", "a", "b", "~~b~~\n"],
    ["`a`\n", "a", "b", "`b`\n"],
    ["- a\n", "a", "b", "- b\n"],
    ["- [ ] a\n- [x] b\n", "a", "c", "- [ ] c\n- [x] b\n"],
    ["3. a\n4. b\n", "a", "c", "3. c\n4. b\n"],
    ["> a\n", "a", "b", "> b\n"],
    ["```js title=\"x\"\ncode\n```\n", "code", "cod", "```js title=\"x\"\ncod\n```\n"],
    ["***\n\nbody\n", "body", "next", "***\n\nnext\n"],
    ["[text](https://example.com \"Title\")\n", "text", "new", "[new](https://example.com \"Title\")\n"],
  ]
  for (const [source, from, to, expected] of cases) {
    const model = openMarkdown(source)
    const edited = clone(model.doc)
    replaceFirstText(edited, from, to)
    const result = model.serialize(edited)
    assert.equal(result, expected, source)
  }

  const autolinkModel = openMarkdown("https://example.com\n")
  const editedAutolink = clone(autolinkModel.doc)
  replaceExactText(editedAutolink, "https://example.com", "https://example.org")
  editedAutolink.content[0].content[0].marks = [
    {type: "link", attrs: {href: "https://example.org"}},
  ]
  assert.equal(autolinkModel.serialize(editedAutolink), "<https://example.org>\n")

  const newRule = openMarkdown("body\n")
  const withRule = clone(newRule.doc)
  withRule.content.push({type: "horizontalRule"})
  assert.equal(newRule.serialize(withRule), "body\n\n---\n")

  const hardBreak = openMarkdown("line one\\\nline two\n")
  const editedBreak = clone(hardBreak.doc)
  replaceFirstText(editedBreak, "line one", "line 1")
  assert.equal(hardBreak.serialize(editedBreak), "line 1\\\nline two\n")
})

test("REQ-6 attributes survive a text change in the same block", () => {
  const table = editFirstOccurrence(
    "| left | center | right | plain |\n|:--|:-:|--:|---|\n| 1 | 2 | 3 | 4 |\n",
    "2",
    "9"
  )
  assert.equal(
    table.model.serialize(table.edited),
    "| left | center | right | plain |\n| :-- | :-: | --: | --- |\n| 1 | 9 | 3 | 4 |\n"
  )

  const ordered = editFirstOccurrence("5) first\n6) second\n", "first", "firstx")
  assert.equal(ordered.model.serialize(ordered.edited), "5. firstx\n6. second\n")

  const tasks = editFirstOccurrence("- [ ] a\n- [x] b\n", "b", "bx")
  assert.equal(tasks.model.serialize(tasks.edited), "- [ ] a\n- [x] bx\n")

  const code = editFirstOccurrence("```js title=\"x\"\ncode\n```\n", "code", "cod")
  assert.equal(code.model.serialize(code.edited), "```js title=\"x\"\ncod\n```\n")

  const linkTitle = editFirstOccurrence('[text](https://example.com "Title")\n', "text", "new")
  assert.equal(
    linkTitle.model.serialize(linkTitle.edited),
    '[new](https://example.com "Title")\n'
  )

  const hardBreak = editFirstOccurrence("line one\\\nline two\n", "line one", "line 1")
  assert.equal(hardBreak.model.serialize(hardBreak.edited), "line 1\\\nline two\n")
})

test("inline tokens and protected blocks survive nearby edits verbatim", () => {
  const source = [
    "---",
    "title: Fixture",
    "---",
    "",
    "Before ![alt](https://example.com/a.png) <span>raw</span> <!-- note --> &amp; [ref][id] footnote[^1] [bad](javascript:alert(1)) after",
    "",
    "[ref]: https://example.com \"Ref title\"",
    "",
    "[^1]: footnote definition",
    "",
    "<div>html block</div>",
    "",
    "Tail paragraph.",
    "",
  ].join("\n")

  const model = openMarkdown(source)
  const protectedBlocks = model.blocks.filter(block => !block.editable)
  assert.deepEqual(
    protectedBlocks.map(block => block.reason),
    ["front matter", "link definition", "footnote definition", "HTML block"]
  )
  assert.equal(model.blocks[1].editable, true)

  const edited = clone(model.doc)
  replaceFirstText(edited, "Before", "After")
  const result = model.serialize(edited)

  for (const token of [
    "![alt](https://example.com/a.png)",
    "<span>raw</span>",
    "<!-- note -->",
    "&amp;",
    "[ref][id]",
    "footnote[^1]",
    "[bad](javascript:alert(1))",
  ]) {
    assert.ok(result.includes(token), `keeps inline token ${token}`)
  }
  for (const block of protectedBlocks) {
    assert.ok(result.includes(block.source), `keeps protected block ${block.reason}`)
  }
  assert.ok(result.startsWith("---\ntitle: Fixture\n---\n"))

  const withoutHtml = clone(model.doc)
  const htmlIndex = withoutHtml.content.findIndex(
    node => node.type === "sourceBlock" && node.attrs?.source.includes("<div>html block</div>")
  )
  assert.ok(htmlIndex >= 0)
  withoutHtml.content.splice(htmlIndex, 1)
  const deleted = model.serialize(withoutHtml)
  assert.ok(!deleted.includes("<div>html block</div>"))
  assert.ok(deleted.includes("Tail paragraph."))
})

test("front matter handling", () => {
  const trailing = openMarkdown("---\t\nverdict: OK\n---  \n\nBody\n")
  assert.equal(trailing.blocks[0].editable, false)
  assert.equal(trailing.blocks[0].reason, "front matter")
  const trailingEdited = clone(trailing.doc)
  replaceExactText(trailingEdited, "Body", "New body")
  assert.equal(trailing.serialize(trailingEdited), "---\t\nverdict: OK\n---  \n\nNew body\n")

  const emptyPair = openMarkdown("---\n---\nBody\n")
  assert.equal(emptyPair.blocks[0].editable, false)
  assert.equal(emptyPair.blocks[0].reason, "front matter")
  const emptyEdited = clone(emptyPair.doc)
  replaceExactText(emptyEdited, "Body", "Changed")
  assert.equal(emptyPair.serialize(emptyEdited), "---\n---\nChanged\n")

  const noClose = openMarkdown("---\nverdict: OK\n# A\n")
  assert.ok(noClose.blocks.every(block => block.editable))
  assert.equal(noClose.serialize(noClose.doc), "---\nverdict: OK\n# A\n")
  const noCloseEdited = clone(noClose.doc)
  replaceExactText(noCloseEdited, "A", "B")
  assert.equal(noClose.serialize(noCloseEdited), "---\nverdict: OK\n# B\n")

  const first = openMarkdown("---\nverdict: OK\n---\n\nBody\n")
  const inserted = clone(first.doc)
  inserted.content.unshift({
    type: "paragraph",
    content: [{type: "text", text: "Inserted first"}],
  })
  const withInsert = first.serialize(inserted)
  assert.ok(withInsert.startsWith("---\nverdict: OK\n---\n"))
  assert.ok(withInsert.includes("Inserted first"))
  assert.ok(withInsert.indexOf("Inserted first") > withInsert.indexOf("---\nverdict"))
})

test("empty, whitespace, leading newline and missing final newline inputs", () => {
  for (const source of ["", "   \n\n"]) {
    const model = openMarkdown(source)
    assert.deepEqual(model.blocks, [])
    assert.equal(model.serialize(model.doc), source)
    const typed = clone(model.doc)
    typed.content = [{type: "paragraph", content: [{type: "text", text: "Hello"}]}]
    assert.equal(model.serialize(typed), "Hello\n")
  }

  const leading = openMarkdown("\n# A\n")
  const leadingEdited = clone(leading.doc)
  replaceExactText(leadingEdited, "A", "B")
  assert.equal(leading.serialize(leadingEdited), "\n# B\n")

  const noFinal = openMarkdown("Check the limit")
  const noFinalEdited = clone(noFinal.doc)
  replaceFirstText(noFinalEdited, "Check the limit", "Check the limit in user_id")
  assert.equal(noFinal.serialize(noFinalEdited), "Check the limit in user_id")
})
