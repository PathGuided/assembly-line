import assert from "node:assert/strict"
import test from "node:test"
import {Y, StarterKit, getSchema, prosemirrorToYXmlFragment} from "../vendor/tiptap.mjs"

test("concurrent Yjs edits share one seeded Markdown block and converge", () => {
  const schema = getSchema([StarterKit])
  const markdown = {type: "doc", content: [{type: "paragraph", content: [{type: "text", text: "Original"}]}]}

  function seed() {
    const initial = new Y.Doc()
    initial.clientID = 101
    prosemirrorToYXmlFragment(schema.nodeFromJSON(markdown), initial.getXmlFragment("default"))
    const update = Y.encodeStateAsUpdate(initial)
    initial.destroy()
    return update
  }

  const left = new Y.Doc()
  const right = new Y.Doc()

  Y.applyUpdate(left, seed())
  Y.applyUpdate(right, seed())

  left.getXmlFragment("default").get(0).get(0).insert(0, "Left ")
  right.getXmlFragment("default").get(0).get(0).insert(8, " right")

  const leftChanges = Y.encodeStateAsUpdate(left)
  const rightChanges = Y.encodeStateAsUpdate(right)
  Y.applyUpdate(left, rightChanges)
  Y.applyUpdate(right, leftChanges)
  Y.applyUpdate(right, leftChanges)

  assert.equal(left.getXmlFragment("default").length, 1)
  assert.equal(right.getXmlFragment("default").length, 1)
  assert.equal(left.getXmlFragment("default").get(0).get(0).toString(), "Left Original right")
  assert.equal(right.getXmlFragment("default").toString(), left.getXmlFragment("default").toString())

  left.destroy()
  right.destroy()
})
