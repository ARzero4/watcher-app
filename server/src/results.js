// The source check's results (availability.json) as the service holds them: read once, kept in
// memory, and written back off the API's thread. Shared by the checks of titles the apps are
// about to show (sources.js), which change it, and the hidden list (hidden.js), which is told of
// each change at once, in memory, rather than reading the file again.
//
//   current()  the results as known now: the file is read again (on this thread) only when
//              something else wrote it (a full run, availability.js, by its time and size), never
//              after the service's own writes. A file that doesn't read keeps the last one read
//              well; at a start, its newest dated backup that reads (availability.backup-*.json).
//   apply()    results found (or taken away), in memory at once, and written FLUSH_MS later,
//              with whatever else came meanwhile, in one write, in a worker thread
//              (results-writer.js: availability.js's writeResults, its lock, the file read again
//              and the newer result for each title kept). One write at a time.
//   flush()    writes what's waiting now (tests, and a quiet moment).
//
// Results waiting to be written when the service stops (at most FLUSH_MS of them) are lost: those
// titles are simply checked again.
import { readFileSync, readdirSync, statSync, existsSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { Worker } from 'node:worker_threads'

import { readState } from './availability.js'

export const FLUSH_MS = 10 * 1000
const RUNS_KEPT = 30
// The writer is let go of after this long with nothing to write.
const WORKER_IDLE_MS = 2 * 60 * 1000

const markOf = (file) => {
  try {
    const s = statSync(file)
    return `${s.mtimeMs}:${s.size}`
  } catch {
    return 'none'
  }
}

// Dated backups beside the file (availability.backup-YYYYMMDD.json), newest first.
export function backupsOf(path) {
  const dir = dirname(path)
  const stem = basename(path).replace(/\.json$/, '')
  if (!existsSync(dir)) return []
  return readdirSync(dir)
    .filter((n) => n.startsWith(`${stem}.backup-`) && /\.backup-\d{8}\.json$/.test(n))
    .sort()
    .reverse()
    .map((n) => join(dir, n))
}

// makeWorker and idleMs are for tests.
export function resultsState({
  file,
  clock = Date.now,
  log = console.log,
  flushMs = FLUSH_MS,
  idleMs = WORKER_IDLE_MS,
  makeWorker = () => new Worker(new URL('./results-writer.js', import.meta.url)),
}) {
  let state = { version: 1, titles: {}, runs: [], firstPass: null }
  // Where it was last read from (the file or a backup); null until anything was read or found.
  let from = null
  // The file's time and size as last read or written here.
  let mark = null
  // Waiting to be written: slug -> result, or null for one taken away; and runs to add.
  let waiting = new Map()
  let runs = []
  let timer = null
  let writing = null
  let needFallback = false
  const listeners = new Set()
  const tell = (kind, entries) => {
    for (const listener of listeners) {
      try {
        listener(kind, entries)
      } catch (error) {
        log(`results: ${error?.message}`)
      }
    }
  }

  // Read again if something else wrote the file. Never while a write of ours is under way: its
  // answer says whether anything else wrote meanwhile. True when what's known changed.
  function refresh({ force = false } = {}) {
    if (writing && !force) return false
    const now = markOf(file)
    if (!force && now === mark) return false
    mark = now
    if (now === 'none') return false
    let read = null
    let where = file
    try {
      read = readState(file)
    } catch (error) {
      log(`results: ${file} unreadable (${error?.message}); ${from ? 'keeping the last one read well' : 'trying its backups'}`)
      if (from) return false
      for (const backup of backupsOf(file)) {
        try {
          read = readState(backup)
          where = backup
          break
        } catch {
          // The next one back.
        }
      }
      if (!read) return false
    }
    state = read
    from = where
    // What's waiting to be written still stands over what was read.
    for (const [slug, r] of waiting) {
      if (r === null) delete state.titles[slug]
      else state.titles[slug] = r
    }
    if (runs.length) state.runs = [...state.runs, ...runs].slice(-RUNS_KEPT)
    tell('replaced')
    return true
  }

  // ---- the writer ----
  let worker = null
  let idle = null
  let jobs = 0
  // id -> { resolve, reject, w }: each answer waits on the worker it was sent to.
  const answers = new Map()
  function writer() {
    clearTimeout(idle)
    if (worker) return worker
    const w = makeWorker()
    worker = w
    // Only this worker's jobs fail with it, and only it is forgotten: one let go of while idle
    // stops after a new one has started, and must not take that one's jobs or place with it.
    const lost = (error) => {
      for (const [id, a] of answers)
        if (a.w === w) {
          answers.delete(id)
          a.reject(error)
        }
      if (worker === w) worker = null
    }
    w.on('message', ({ id, ok, mark: written, foreign, error, unreadable }) => {
      const a = answers.get(id)
      answers.delete(id)
      if (ok) a?.resolve({ mark: written, foreign })
      else a?.reject(Object.assign(new Error(error), { unreadable }))
    })
    w.on('error', lost)
    w.on('exit', () => lost(new Error('the writer stopped')))
    // Never what keeps the process going (after the listeners, which would hold it again).
    w.unref()
    return w
  }
  const write = (job) =>
    new Promise((resolve, reject) => {
      const id = ++jobs
      const w = writer()
      answers.set(id, { resolve, reject, w })
      w.postMessage({ id, ...job })
    })
  const letGoLater = () => {
    clearTimeout(idle)
    idle = setTimeout(() => {
      if (!writing && worker) {
        const w = worker
        worker = null
        w.terminate().catch(() => {})
      }
    }, idleMs)
    idle.unref?.()
  }

  function flush() {
    clearTimeout(timer)
    timer = null
    if (writing) return writing.then(() => (waiting.size || runs.length ? flush() : undefined))
    if (!waiting.size && !runs.length) return Promise.resolve()
    const entries = [...waiting]
    const adding = runs
    waiting = new Map()
    runs = []
    // Only when the writer found the file unreadable, with nothing of its own to start from: what
    // the service holds (copied to the worker, which costs this thread a little, once).
    const fallback = needFallback ? state : undefined
    writing = write({ file, entries, runs: adding, expect: mark, at: clock(), fallback })
      .then(({ mark: written, foreign }) => {
        writing = null
        needFallback = false
        mark = written
        if (from !== file) from = file
        tell('written', entries)
        // Something else wrote it meanwhile (a full run): read once, to have its results too.
        if (foreign) refresh({ force: true })
      })
      .catch((error) => {
        writing = null
        if (error?.unreadable) needFallback = true
        log(`results: not written (${error?.message}); tried again shortly`)
        // Put back under what came since, which is newer.
        for (const [slug, r] of entries) if (!waiting.has(slug)) waiting.set(slug, r)
        runs = [...adding, ...runs]
        later()
      })
      .finally(letGoLater)
    return writing
  }
  const later = () => {
    if (timer) return
    timer = setTimeout(() => {
      timer = null
      flush()
    }, flushMs)
    timer.unref?.()
  }

  return {
    // The results as known now ({ version, titles, runs, firstPass }).
    current() {
      refresh()
      return state
    },
    // Without looking at the file.
    now: () => state,
    refresh,
    // Whether anything has been read or found yet.
    known: () => from !== null,
    from: () => from,
    // [[slug, { ok, at } or null]] and runs to add: known at once, written shortly.
    apply(entries, added = []) {
      for (const [slug, r] of entries) {
        if (r === null) delete state.titles[slug]
        else state.titles[slug] = r
        waiting.set(slug, r)
      }
      if (added.length) {
        state.runs = [...state.runs, ...added].slice(-RUNS_KEPT)
        runs.push(...added)
      }
      from ??= file
      if (entries.length) tell('changed', entries)
      later()
    },
    flush,
    // Told of every change: (kind, entries): 'replaced' (read again: look at now() whole),
    // 'changed' (these entries, in memory) or 'written' (these entries are in the file now).
    listen(listener) {
      listeners.add(listener)
      return () => listeners.delete(listener)
    },
    close() {
      clearTimeout(timer)
      clearTimeout(idle)
      worker?.terminate().catch(() => {})
      worker = null
    },
  }
}
