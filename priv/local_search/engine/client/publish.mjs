import contract from "../contracts/v1/contract.json" with { type: "json" }
import { computeViewDigest } from "../contracts/v1/validate.mjs"

const { model, dimensions, instruction_version } = contract.embedding
const embedding = { model, dimensions, instruction_version }
const { max_mutation_files, max_mutation_chunks, max_request_bytes, max_file_parts } = contract.limits
const encodedSize = data => Buffer.byteLength(JSON.stringify(data))

function* parts(file) {
  const groups = []
  let group = [], size = 0
  for (const chunk of file.chunks) {
    const bytes = encodedSize(chunk) + 1
    if (group.length && (group.length >= max_mutation_chunks || size + bytes > max_request_bytes - 16384)) {
      groups.push(group)
      group = []
      size = 0
    }
    group.push(chunk)
    size += bytes
  }
  groups.push(group)
  if (groups.length > max_file_parts) throw new Error("file-too-large")
  if (groups.length === 1) yield file
  else for (const [index, chunks] of groups.entries()) {
    // Part zero removes the prior committed file. Remaining parts expect absence.
    yield { ...file, chunks, if_content_hash: index ? null : file.if_content_hash, part: { index, count: groups.length } }
  }
}

// Keep typical embedding requests small enough to finish inside the gateway
// deadline. A large file can still take the full single-request allowance.
function* batches(files, keywordOnly) {
  const chunkLimit = keywordOnly ? max_mutation_chunks : 32
  const byteLimit = keywordOnly ? max_request_bytes - 16384 : 128 * 1024
  let batch = [], count = 0, bytes = 0
  for (const file of files) {
    for (const part of parts(file)) {
      const size = encodedSize(part)
      if (batch.length && (part.part || batch.length === max_mutation_files
        || count + part.chunks.length > chunkLimit || bytes + size > byteLimit)) {
        yield batch
        batch = []
        count = bytes = 0
      }
      batch.push(part)
      count += part.chunks.length
      bytes += size
    }
  }
  if (batch.length) yield batch
}

function verify(manifest, desired) {
  if (Object.keys(manifest.incomplete_files ?? {}).length || Object.keys(manifest.files).length !== desired.size) {
    throw new Error("manifest-mismatch")
  }
  for (const [path, row] of desired) {
    const saved = manifest.files[path]
    if (saved?.content_hash !== row.content_hash || saved.chunk_count !== (row.chunks?.length ?? row.chunk_count)
      || saved.size_bytes !== row.size_bytes || saved.mtime_ms !== row.mtime_ms) throw new Error("manifest-mismatch")
  }
}

async function apply(transport, base, view, source, progress, keywordOnly) {
  const upserts = [], deletes = []
  let total = 0
  for (const [path, row] of view) {
    const previous = base.files[path]?.content_hash ?? null
    if (previous === row.content_hash && (keywordOnly || !base.files[path].pending_embedding)) continue
    if (!row.chunks) throw new Error("manifest-mismatch")
    total += row.chunks.length
    upserts.push({ path, if_content_hash: previous, ...row })
  }
  for (const path of Object.keys({ ...base.files, ...base.incomplete_files })) {
    if (!view.has(path)) deletes.push({ path, if_content_hash: base.files[path]?.content_hash ?? null })
  }

  let completed = 0
  if (total && await progress(completed, total) === false) return { yielded: true }
  for (const files of batches(upserts, keywordOnly)) {
    await transport.upsert({ contract_version: 1, embedding, files, ...(keywordOnly ? { keyword_only: true } : {}) })
    for (const file of files) completed += file.chunks.length
    // Leave the last checkpoint searchable on handoff. The next pass
    // reuses complete files from the manifest and repairs partial uploads.
    if (await progress(completed, total) === false) return { yielded: true }
  }
  for (let i = 0; i < deletes.length; i += max_mutation_files) {
    await transport.remove({ contract_version: 1, files: deletes.slice(i, i + max_mutation_files) })
  }

  const saved = await transport.readManifest()
  verify(saved, view)
  const digest = computeViewDigest(saved.files)
  const revision = source ?? { kind: "digest", value: digest }
  const { state } = await transport.checkpoint({
    contract_version: 1, embedding, if_index_revision: saved.state.index_revision,
    source_revision: revision, view_digest: { algorithm: "view_digest_v1", value: digest },
  })
  if (state.status !== "ready" || state.source_revision?.value !== revision.value ||
    state.source_revision.kind !== revision.kind || (!keywordOnly && state.keyword_only)) {
    throw new Error("checkpoint-failed")
  }
  return {
    source_revision: revision, upsert_files: upserts.length,
    delete_files: deletes.length, keyword_only: state.keyword_only === true,
  }
}

export async function publish(transport, manifest, view, source, progress = () => {}, phase = "semantic") {
  for (let attempt = 0; ; attempt++) {
    try {
      return await apply(transport, manifest, view, source, progress, phase === "keyword")
    } catch (error) {
      // After a lost acknowledgment, re-observe before retrying. A restart
      // follows the same path and reuses already committed files.
      if (attempt >= 2 || !/^(transport-failed|gateway-(409|429|50[234]))$/.test(error.message)) throw error
      await Bun.sleep(250 * (attempt + 1))
      manifest = await transport.readManifest()
    }
  }
}
