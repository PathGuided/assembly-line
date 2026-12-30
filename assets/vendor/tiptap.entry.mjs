/*
 * Tiptap browser bundle entry for the formatted Markdown document editor.
 *
 * Packages and verification (REQ-1, checked against the npm registry):
 *   - @tiptap/core, @tiptap/pm, @tiptap/starter-kit, @tiptap/markdown,
 *     @tiptap/extension-table, @tiptap/extension-task-list,
 *     @tiptap/extension-task-item, @tiptap/extensions: all 3.35.3 (exact),
 *     MIT licensed, no paid or hosted service.
 *   - marked 17.0.6 (exact), MIT licensed, the lexer used by @tiptap/markdown.
 *   - @tiptap/markdown loads and converts Markdown in plain Node without a DOM
 *     (verified with `node --input-type=module`), and exposes the marked lexer
 *     and its raw source tokens through `MarkdownManager`/`marked`, which is
 *     enough source information for per-block preservation (REQ-4 to REQ-8).
 *     Tiptap's own serializer is not used for round trips because it rewrites
 *     hard breaks, tables, entities, images and autolinks; the source-aware
 *     conversion lives in assets/js/markdown_document.mjs.
 *
 * prosemirror_ex 0.5.0 (REQ-2):
 *   Inspected by unpacking https://repo.hex.pm/tarballs/prosemirror_ex-0.5.0.tar
 *   outside the repository. It is a Hex package (not npm), MIT licensed, a
 *   pure-Elixir port of ProseMirror's model, transform, tables, search,
 *   changeset, HTML/HEEx and CommonMark/GFM Markdown, with optional Ecto,
 *   Phoenix PubSub and Authority collaboration integrations. Shipped files:
 *   LICENSE, README.md, CHANGELOG.md, mix.exs, guides/*.md, and the lib
 *   tree of .ex modules (92 entries in contents.tar.gz). It ships no browser or JavaScript editor
 *   code, so it cannot replace the Tiptap bundle or satisfy the browser
 *   editing requirements. Not adopted; left out of mix.exs.
 *
 * Licenses for the bundled packages are listed in tiptap.LICENSES.txt.
 * Update the bundle from the repository root with:
 *   npm ci --ignore-scripts --prefix assets
 *   mix esbuild tiptap_vendor
 */
export {Editor, Node, Mark, Extension, mergeAttributes} from "@tiptap/core"
export {default as StarterKit} from "@tiptap/starter-kit"
export {Table, TableRow, TableCell, TableHeader} from "@tiptap/extension-table"
export {default as TaskList} from "@tiptap/extension-task-list"
export {default as TaskItem} from "@tiptap/extension-task-item"
export {Placeholder} from "@tiptap/extensions"
export {MarkdownManager} from "@tiptap/markdown"
export {marked, Marked} from "marked"
export {getSchema} from "@tiptap/core"
export {Slice} from "@tiptap/pm/model"
export {default as Collaboration} from "@tiptap/extension-collaboration"
export {default as CollaborationCaret} from "@tiptap/extension-collaboration-caret"
export {prosemirrorToYXmlFragment} from "@tiptap/y-tiptap"
export * as Y from "yjs"
export {Awareness, applyAwarenessUpdate, encodeAwarenessUpdate} from "y-protocols/awareness"
