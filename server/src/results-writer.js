// The worker thread results.js writes the source check's file with, so reading the whole file,
// putting the service's results in and writing it out never holds up the API. Each job is one
// write through availability.js's writeResults (its short lock, the file read again, the newer
// result for each title kept). A file that doesn't read is replaced from its newest dated backup
// that reads, else from what the service holds (sent only once this has said the file doesn't
// read: `fallback`), never from nothing. Nothing is kept here between writes.
import { statSync } from 'node:fs'
import { parentPort } from 'node:worker_threads'

import { readState, writeResults } from './availability.js'
import { backupsOf } from './results.js'

const RUNS_KEPT = 30
const markOf = (file) => {
  try {
    const s = statSync(file)
    return `${s.mtimeMs}:${s.size}`
  } catch {
    return 'none'
  }
}

// Its newest dated backup that reads, or null.
function backup(file) {
  for (const path of backupsOf(file)) {
    try {
      return readState(path)
    } catch {
      // The next one back.
    }
  }
  return null
}
const unreadable = (error) => /isn't a source check file|JSON|Unexpected/.test(error?.message ?? '')

parentPort.on('message', async ({ id, file, entries, runs, expect, fallback, at }) => {
  let foreign = false
  const change = (now) => {
    // Under the lock: anything other than this service's last write in the file now?
    foreign = expect !== markOf(file)
    const titles = { ...now.titles }
    for (const [slug, r] of entries) {
      if (r === null) delete titles[slug]
      else if (!titles[slug] || String(r.at ?? '') > String(titles[slug].at ?? '')) titles[slug] = r
    }
    return { ...now, titles, runs: runs.length ? [...now.runs, ...runs].slice(-RUNS_KEPT) : now.runs }
  }
  const write = (from) => writeResults(file, change, { now: () => at ?? Date.now(), fallback: from, daily: true })
  try {
    try {
      await write(fallback ?? null)
    } catch (error) {
      // The file doesn't read: from its newest backup that does, if there's one.
      const from = !fallback && unreadable(error) ? backup(file) : null
      if (!from) throw error
      await write(from)
    }
    parentPort.postMessage({ id, ok: true, mark: markOf(file), foreign })
  } catch (error) {
    parentPort.postMessage({ id, ok: false, error: error?.message ?? String(error), unreadable: unreadable(error) })
  }
})
