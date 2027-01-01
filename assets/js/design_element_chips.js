// A frame can describe a pending edit, never commit or send it.
export function frameMessage(event, frame, digest, generation) {
  const data = event.data
  if (event.source !== frame || !frame || event.origin !== "null" || !generation ||
      data?.generation !== generation || data.version !== 1 || data.digest !== digest ||
      !/^[a-f0-9]{64}$/.test(digest) || !data.payload || typeof data.payload !== "object") return null
  try { if (JSON.stringify(data).length > 32768) return null } catch { return null }
  if (data.kind === "escape") return data
  if (data.kind === "play") {
    const target = data.payload.screen
    return typeof target === "string" && /^[A-Za-z0-9._-]{1,160}$/.test(target) && !target.includes("..") ? data : null
  }
  if (data.kind === "surface") {
    const surface = data.payload.surface
    const seam = data.payload.seam
    const seamOk = seam === undefined || seam === "" || ["in_app", "cross_repo_seam", "external_seam", "branch_or_exit"].includes(seam)
    return typeof surface === "string" && /^SCRN-[0-9]{3,27}$/.test(surface) && seamOk ? data : null
  }
  if (!["select", "copy"].includes(data.kind)) return null
  const target = data.payload.target
  if (typeof target?.tag !== "string" || !Array.isArray(target.body_path) || !target.body_path.length ||
      target.body_path.length > 32 || !target.body_path.every(n => Number.isInteger(n) && n >= 0 && n <= 65535) ||
      !Array.isArray(target.box) || target.box.length !== 4 ||
      !target.box.every(n => Number.isInteger(n) && n >= 0 && n <= 10000)) return null
  return data
}
