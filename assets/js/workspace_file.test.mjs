// node --test assets/js/workspace_file.test.mjs
import {test} from "node:test"
import assert from "node:assert/strict"
import {EditorState} from "../vendor/codemirror.mjs"
import {lineEndings} from "./workspace_file.mjs"

test("simultaneous edits preserve untouched mixed separators and use the first style for a new line", () => {
  const doc = "first\r\nsecond\nthird\rfourth\n"
  const endings = lineEndings(doc)
  const before = EditorState.create({doc})
  const edit = before.update({changes: [
    {from: before.doc.line(1).to, insert: "\nnew"},
    {from: before.doc.line(3).from, to: before.doc.line(3).to, insert: "changed"},
  ]})
  endings.update(edit)
  assert.equal(endings.serialize(edit.state.doc), "first\r\nnew\r\nsecond\nchanged\rfourth\n")
  const remove = edit.state.update({changes: {from: 0, to: edit.state.doc.line(3).from}})
  endings.update(remove)
  assert.equal(endings.serialize(remove.state.doc), "second\nchanged\rfourth\n")
})

test("saving a Windows file preserves its missing final newline and CRLF after a paste", () => {
  const doc = "one\r\ntwo"
  const endings = lineEndings(doc)
  const before = EditorState.create({doc})
  const edit = before.update({changes: {from: 0, insert: "zero\n"}})
  endings.update(edit)
  assert.equal(endings.serialize(edit.state.doc), "zero\r\none\r\ntwo")
})

test("undoing a removed CRLF in a mixed file restores the original bytes", () => {
  const doc = "a\nb\r\nc"
  const endings = lineEndings(doc)
  const before = EditorState.create({doc})
  const remove = before.update({changes: {from: 3, to: 4}})
  endings.update(remove)
  const undo = remove.state.update({changes: remove.changes.invert(before.doc)})
  endings.update(undo)
  assert.equal(endings.serialize(undo.state.doc), doc)
})
