// Which titles have something to play: the daily source check. Run inside the service's container
// (so the add-on fetching is the service's own, with its host checks, size and time limits) by
// MoviePedia's scripts/daily-vps/daily.sh before the catalogue build, or by hand:
//   docker exec watcher-api node src/availability.js
// It reads the catalogue being served (/data/catalogue/watcher.db.gz) and the shared add-ons
// (watcher:addons in the service's database; never anyone's own list), asks the add-ons for each
// released title (a film by its IMDb id; a series by the first episode of each season that has
// aired, stopping at the first with a source) and writes the result to /data/availability.json:
//   { version: 1, titles: { <slug>: { ok, at } }, runs: [ the last 30 runs' counts ] }
// ok: false means every add-on asked answered and none had a copy the apps play, by the rule a
// viewer's look uses (addons.js playableIn: a web file, HLS or DASH, or a torrent the admin
// approved or trusts that add-on for; links to open elsewhere don't count). An error, a timeout or
// an add-on that stays busy never counts as "no source": that title keeps its last result. A title
// not checked yet, one not released yet and a film that comes with Watcher have no entry, and the
// apps show them. tool/build-db.mjs turns the file into the catalogue's `unplayable` page.
//
// It never writes the service's database (it opens it read-only) and caches nothing there. It
// reads an answer a viewer's look left in the cache, rather than asking again.
//
// The add-ons are asked in turn, the likeliest first: by their share of answers with a source in
// the last run that had enough of them (none known yet: the admin's order, after those known to
// find some and before those known to find none). Not asked at all: an add-on that can't give an
// answer that counts, by the rule above (it says it serves torrents, the admin trusts it with none
// and has approved no torrent, and it found nothing last time), and, from the point it's seen, one
// that has found nothing in AVAILABILITY_DEAD_AFTER answers this run and nothing in its last run
// either (links only, say). Neither can give a source, so a title still counts "no source" when
// every other add-on that could answered without one.
//
// Settings, from the environment:
//   AVAILABILITY_PER_HOST      requests in flight to one add-on host at once (6). A 429 or 503
//                              halves it for that host and waits (Retry-After when given, else 5,
//                              10, 20 s...); it creeps back up after 20 good answers
//   AVAILABILITY_MINUTES       the run's time budget (120). Titles not reached keep their result
//   AVAILABILITY_MAX_SEASONS   seasons asked about for one series at most (20)
//   AVAILABILITY_RETRIES       a busy answer is asked again this many times (3)
//   AVAILABILITY_DEAD_AFTER    answers with no source after which an add-on that found none last
//                              time either isn't asked again this run (200; 0: always asked)
//   The guard: a run that looks wrong marks nothing "no source" (it still records sources found),
//   and says why (daily.sh warns and alerts):
//   AVAILABILITY_HOLD_ERRORS   an add-on's errors and timeouts over this share of its asks (0.2)
//   AVAILABILITY_HOLD_FLIPS    of titles that had a source last time, over this share with none
//                              now (0.3)
//   AVAILABILITY_HOLD_DROP     an add-on's share of answers with a source down by more than this
//                              against its last run (0.5: under half), when it's asked no later
//                              in turn than then (a later turn leaves it the harder titles)
//   AVAILABILITY_MIN_PLAYABLE  films, or series, with a source under this share of those checked
//                              (0.02)
// Exit: 0 done (held or not), 1 failed (nothing written), 75 another check is running.
import { closeSync, copyFileSync, createReadStream, createWriteStream, existsSync, fsyncSync, openSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync, writeSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pipeline } from 'node:stream/promises'
import { createGunzip, inflateSync } from 'node:zlib'

import { askStreams, addonName, cachedStreams, hostOf, playableIn, readAddons, supports } from './addons.js'

const DAY = /^\d{4}-\d{2}-\d{2}$/
const RUNS_KEPT = 30
const BACKUPS_KEPT = 7
const MOST_WAIT_SECONDS = 300 // a Retry-After longer than this is taken as this
const GROW_AFTER = 20 // good answers from a host before it gets one more request in flight
const OVERTIME_MS = 60 * 1000 // titles already started have this long past the budget
const SAMPLE = 20 // the least asks or answers a guard's share is judged on
const PROGRESS_MS = 60 * 1000

export function settingsFrom(env = {}) {
  const number = (name, fallback, min, max) => {
    const n = Number(env[name])
    return env[name] !== undefined && env[name] !== '' && Number.isFinite(n) ? Math.min(max, Math.max(min, n)) : fallback
  }
  return {
    perHost: Math.round(number('AVAILABILITY_PER_HOST', 6, 1, 32)),
    minutes: number('AVAILABILITY_MINUTES', 120, 0.01, 24 * 60),
    maxSeasons: Math.round(number('AVAILABILITY_MAX_SEASONS', 20, 1, 200)),
    retries: Math.round(number('AVAILABILITY_RETRIES', 3, 0, 10)),
    deadAfter: Math.round(number('AVAILABILITY_DEAD_AFTER', 200, 0, 1e9)),
    holdErrors: number('AVAILABILITY_HOLD_ERRORS', 0.2, 0, 1),
    holdFlips: number('AVAILABILITY_HOLD_FLIPS', 0.3, 0, 1),
    holdDrop: number('AVAILABILITY_HOLD_DROP', 0.5, 0, 1),
    minPlayable: number('AVAILABILITY_MIN_PLAYABLE', 0.02, 0, 1),
  }
}

// ---- the titles to check, from the catalogue file ----

// Each title of a catalogue (an unpacked watcher.db, format 1 or 2) to ask about, with what's left
// out and why. `today` is "YYYY-MM-DD" (UTC). A film is released once its release date (the first
// anywhere) has passed, or, with no date, once its year has; a series' season once its first
// episode's air date has, or with no date its year, or for the first season the series' own date.
// A series with no season out yet is unreleased. A film that comes with Watcher (play) is left out:
// it plays from its own copy.
export function titlesIn(file, today, maxSeasons = 20) {
  const thisYear = Number(today.slice(0, 4))
  const cat = new DatabaseSync(file, { readOnly: true })
  try {
    const has = (table, column) => cat.prepare(`SELECT 1 FROM pragma_table_info('${table}') WHERE name = ?`).get(column)
    const packed = Boolean(has('details', 'packed'))
    const words = packed ? cat.prepare("SELECT value FROM meta WHERE key = 'words'").get()?.value : null
    const dictionary = words ? Buffer.from(words, 'utf8') : undefined
    const text = (v, withWords) => (packed ? inflateSync(v, withWords && dictionary ? { dictionary } : {}).toString('utf8') : v)
    const detail = cat.prepare(`SELECT ${packed ? 'packed' : 'record'} AS d FROM details WHERE slug = ?`)
    const episodes = cat.prepare(`SELECT ${packed ? 'packed' : 'seasons'} AS s FROM episodes WHERE slug = ?`)
    const play = has('titles', 'play') ? 'play' : '0 AS play'
    const titles = []
    const skipped = { unreleased: 0, own: 0, noId: 0, unreadable: 0 }
    const out = (date) => DAY.test(date) && date <= today
    const pastYear = (y) => Number.isInteger(y) && y > 0 && y < thisYear
    for (const row of cat.prepare(`SELECT at, slug, year, episodes, ${play} FROM titles ORDER BY at`).iterate()) {
      if (row.play) {
        skipped.own++
        continue
      }
      let record
      try {
        const d = detail.get(row.slug)
        record = d ? JSON.parse(text(d.d, true)) : null
      } catch {
        record = null
      }
      if (!record) {
        skipped.unreadable++
        continue
      }
      const tconst = typeof record.tconst === 'string' && /^tt\d+$/.test(record.tconst) ? record.tconst : null
      if (!tconst) {
        skipped.noId++
        continue
      }
      const released = typeof record.released === 'string' ? record.released : ''
      if (row.episodes === null || row.episodes === undefined) {
        if (DAY.test(released) ? out(released) : pastYear(row.year ?? record.year)) {
          titles.push({ slug: row.slug, at: row.at, type: 'movie', ids: [tconst] })
        } else skipped.unreleased++
        continue
      }
      let seasons = []
      try {
        const e = episodes.get(row.slug)
        seasons = e ? JSON.parse(text(e.s, false)) : []
      } catch {
        seasons = []
      }
      const ids = []
      const numbered = (Array.isArray(seasons) ? seasons : [])
        .filter((s) => Array.isArray(s) && Number.isInteger(s[0]) && s[0] > 0 && Array.isArray(s[1]))
        .sort((a, b) => a[0] - b[0])
      numbered.forEach(([season, list], i) => {
        if (ids.length >= maxSeasons) return
        const first = list
          .filter((e) => Array.isArray(e) && Number.isInteger(e[0]) && e[0] > 0)
          .sort((a, b) => a[0] - b[0])[0]
        if (!first) return
        const aired = typeof first[5] === 'string' && DAY.test(first[5])
          ? out(first[5])
          : pastYear(first[2]) || (i === 0 && out(released))
        if (aired) ids.push(`${tconst}:${season}:${first[0]}`)
      })
      if (ids.length) titles.push({ slug: row.slug, at: row.at, type: 'series', ids })
      else skipped.unreleased++
    }
    const version = cat.prepare("SELECT value FROM meta WHERE key = 'version'").get()?.value ?? null
    return { titles, skipped, version }
  } finally {
    cat.close()
  }
}

// The served catalogue, unpacked beside the database (the container's /tmp is memory), read, and
// gone again.
async function readCatalogue(folder, work, today, maxSeasons) {
  const temp = join(work, '.availability-catalogue.db')
  try {
    await pipeline(createReadStream(join(folder, 'watcher.db.gz')), createGunzip(), createWriteStream(temp))
    return titlesIn(temp, today, maxSeasons)
  } finally {
    rmSync(temp, { force: true })
  }
}

// Unchecked titles first (in the catalogue's order, the most popular first), then the oldest
// result first.
export function inOrder(titles, known) {
  const when = (t) => known[t.slug]?.at ?? ''
  return [...titles].sort((a, b) => {
    const x = when(a)
    const y = when(b)
    if (x !== y) return x < y ? -1 : 1
    return a.at - b.at
  })
}

// ---- asking the add-ons ----

// Requests in flight to each host, at most `perHost`; a busy answer halves that host's share and
// pauses it, and good answers bring it back one at a time.
export function hostLimiter(perHost, { now = Date.now, sleep = (ms) => new Promise((r) => setTimeout(r, ms)) } = {}) {
  const hosts = new Map()
  const of = (host) => {
    let h = hosts.get(host)
    if (!h) hosts.set(host, (h = { limit: perHost, busy: 0, until: 0, waiting: [], streak: 0, peak: 0 }))
    return h
  }
  return {
    async acquire(host) {
      const h = of(host)
      for (;;) {
        const wait = h.until - now()
        if (wait > 0) {
          await sleep(wait)
          continue
        }
        if (h.busy < h.limit) {
          h.busy++
          h.peak = Math.max(h.peak, h.busy)
          return h
        }
        await new Promise((r) => h.waiting.push(r))
      }
    },
    release(h, busy) {
      h.busy--
      if (busy) {
        h.limit = Math.max(1, Math.floor(h.limit / 2))
        h.streak = 0
      } else if (++h.streak >= GROW_AFTER && h.limit < perHost) {
        h.limit++
        h.streak = 0
        h.waiting.shift()?.()
      }
      h.waiting.shift()?.()
    },
    pause(host, ms) {
      const h = of(host)
      h.until = Math.max(h.until, now() + ms)
    },
    peak: (host) => of(host).peak,
  }
}

// What the past runs (oldest first) say of an add-on: `rate`, its share of answers with a source
// in the latest run with at least SAMPLE answers (null: none), and `found`, whether the latest
// run it answered in found it a source.
export function pastOf(key, runs = []) {
  let rate = null
  let found = null
  for (let i = runs.length - 1; i >= 0 && (rate === null || found === null); i--) {
    const a = runs[i]?.addons?.find((x) => x?.key === key)
    const answers = (a?.answered ?? 0) + (a?.cached ?? 0)
    if (!answers) continue
    if (found === null) found = (a.playable ?? 0) > 0
    if (rate === null && answers >= SAMPLE) rate = (a.playable ?? 0) / answers
  }
  return { rate, found: found === true }
}

// Why an add-on can't give an answer that counts for this check (playableIn's rule), or null.
// One that says it serves torrents can only count with a torrent the admin approved, or trusts
// it with; with neither, and no source from it last time, it isn't asked.
export function cannotPlay(addon, torrents, past) {
  if (!addon.manifest?.behaviorHints?.p2p || past.found) return null
  if (!torrents) return 'serves torrents, and torrents aren’t counted here'
  if (torrents.trustOf(addon.key) || typeof torrents.anyApproved !== 'function' || torrents.anyApproved()) return null
  return 'serves torrents, and the admin trusts it with none and has approved none'
}

// The add-ons in the order they're asked: those that found a source last time, the likeliest
// first; then those with too few answers to tell, in the admin's order; then those that found
// none. Each with its `rank` (its turn, from 0) and `skipped` (why it isn't asked, or null; those
// go last, with no rank).
export function askingOrder(addons, runs, torrents) {
  const all = addons.map((addon, index) => {
    const past = pastOf(addon.key, runs)
    return { addon, index, ...past, skipped: cannotPlay(addon, torrents, past) }
  })
  const group = (a) => (a.rate === null ? 1 : a.rate > 0 ? 0 : 2)
  const asked = all
    .filter((a) => !a.skipped)
    .sort((a, b) => group(a) - group(b) || (group(a) === 0 ? b.rate - a.rate : 0) || a.index - b.index)
  return [...asked.map((a, rank) => ({ ...a, rank })), ...all.filter((a) => a.skipped).map((a) => ({ ...a, rank: null }))]
}

// Every title asked about, `perHost` at a time for each add-on host, until the budget runs out.
// deps: { addons (shared, enabled), net, store (the cache, read only), torrents (decisionOf,
// trustOf, anyApproved), history (the past runs, oldest first), settings, now, sleep, deadline,
// log }. Gives each title's result ('ok', 'none' or 'unknown'), each add-on's counts (in the
// order asked) and how many titles weren't reached.
export async function checkTitles(titles, deps) {
  const { addons, settings, now = Date.now } = deps
  const sleep = deps.sleep ?? ((ms) => new Promise((r) => setTimeout(r, ms)))
  const limiter = hostLimiter(settings.perHost, { now, sleep })
  const stopAt = deps.deadline + OVERTIME_MS
  const order = askingOrder(addons, deps.history ?? [], deps.torrents)
  deps.onOrder?.(order)
  const counts = new Map(
    order.map(({ addon: a, rank, rate, found, skipped }) => [
      a.key,
      { key: a.key, name: addonName(a), host: hostOf(a.url), rank, rateBefore: rate, foundBefore: found, skipped, skips: 0, asked: 0, requests: 0, answered: 0, playable: 0, errors: 0, busy: 0, cached: 0 },
    ])
  )
  const ask = deps.ask ?? askStreams
  // Found nothing in this many answers, and nothing last time: not asked again this run.
  const dead = (count) =>
    settings.deadAfter > 0 && !count.skipped && !count.foundBefore && count.playable === 0 && count.answered + count.cached >= settings.deadAfter

  async function askAddon(addon, type, id, count) {
    const host = hostOf(addon.url)
    for (let attempt = 0; ; attempt++) {
      if (now() >= stopAt) return { error: 'out of time' }
      const slot = await limiter.acquire(host)
      let answer
      try {
        count.requests++
        answer = await ask(addon, type, id, deps.net, now)
      } finally {
        limiter.release(slot, Boolean(answer?.busy))
      }
      if (!answer.busy) return answer
      count.busy++
      if (attempt >= settings.retries) return { error: 'kept answering busy' }
      const wait = answer.retryAfter !== null && answer.retryAfter !== undefined
        ? Math.min(answer.retryAfter, MOST_WAIT_SECONDS) * 1000
        : Math.min(5000 * 2 ** attempt, 120000)
      if (now() + wait >= stopAt) return { error: 'out of time' }
      limiter.pause(host, wait)
    }
  }

  // One id (a film, or a series' episode), each add-on in turn until one has a copy. One that
  // can't give a source is passed over; "none" needs every other to have answered without one.
  const seen = new Map()
  const idResult = (type, id) => {
    const key = `${type}|${id}`
    if (!seen.has(key)) seen.set(key, askAll(type, id))
    return seen.get(key)
  }
  async function askAll(type, id) {
    let unknown = false
    for (const { addon } of order) {
      if (!supports(addon.manifest, 'stream', type, id)) continue
      const count = counts.get(addon.key)
      if (count.skipped) {
        count.skips++
        continue
      }
      count.asked++
      let streams = deps.store ? await cachedStreams(deps.store, addon, type, id).catch(() => null) : null
      if (streams) count.cached++
      else {
        const answer = await askAddon(addon, type, id, count)
        if (answer.error) {
          count.errors++
          unknown = true
          continue
        }
        count.answered++
        streams = answer.streams
      }
      if (playableIn(streams, addon, deps)) {
        count.playable++
        return 'ok'
      }
      if (dead(count)) {
        count.skipped = `no source in ${count.answered + count.cached} answers, nor last run`
        deps.log?.(`  ${count.name}: ${count.skipped}; not asked again this run`)
      }
    }
    return unknown ? 'unknown' : 'none'
  }

  async function titleResult(t) {
    let unknown = false
    for (const id of t.ids) {
      if (now() >= stopAt) return 'unknown'
      const r = await idResult(t.type, id)
      if (r === 'ok') return 'ok'
      if (r === 'unknown') unknown = true
    }
    return unknown ? 'unknown' : 'none'
  }

  const results = new Map()
  let next = 0
  const hosts = new Set(addons.map((a) => hostOf(a.url)))
  const workers = Math.min(64, Math.max(1, settings.perHost * hosts.size))
  const tally = () => {
    const n = { ok: 0, none: 0, unknown: 0 }
    for (const r of results.values()) n[r]++
    return n
  }
  const progress = deps.log
    ? setInterval(() => {
        const n = tally()
        const requests = [...counts.values()].reduce((s, c) => s + c.requests, 0)
        deps.log(`  ${results.size} of ${titles.length} checked: ${n.ok} with a source, ${n.none} without, ${n.unknown} unknown; ${requests} requests`)
      }, PROGRESS_MS)
    : null
  progress?.unref()
  try {
    await Promise.all(
      Array.from({ length: workers }, async () => {
        while (next < titles.length && now() < deps.deadline) {
          const t = titles[next++]
          results.set(t.slug, await titleResult(t))
        }
      })
    )
  } finally {
    if (progress) clearInterval(progress)
  }
  return {
    results,
    addons: [...counts.values()].map((c) => ({ ...c, peak: limiter.peak(c.host) })),
    left: titles.length - next,
    ...tally(),
  }
}

// ---- the guard ----

// Whether this run's "no source" results can be trusted: reasons not to, or none. `before` is the
// last run's record; `known` the titles' results before this run; `types` each checked title's
// type. An add-on's share with a source is held against last run's only when it was asked no later
// in turn than then: a later turn leaves it only the titles the ones before had nothing for. (A
// run from before turns were kept asked in the order its add-ons are listed.)
export function guard(found, before, known, types, settings) {
  const reasons = []
  const share = (a, b) => (b ? a / b : 0)
  const pct = (x) => `${Math.round(x * 100)}%`
  const rankIn = (list, a) => (a && 'rank' in a ? a.rank : (list?.indexOf(a) ?? -1))
  for (const a of found.addons) {
    if (a.asked - a.cached >= SAMPLE && share(a.errors, a.asked - a.cached) > settings.holdErrors)
      reasons.push(`${a.name} failed or timed out on ${a.errors} of ${a.asked - a.cached} asks (${pct(share(a.errors, a.asked - a.cached))})`)
    const last = before?.addons?.find((b) => b.key === a.key)
    const answers = a.answered + a.cached
    const lastAnswers = (last?.answered ?? 0) + (last?.cached ?? 0)
    const rank = rankIn(found.addons, a)
    const lastRank = rankIn(before?.addons, last)
    const sameTurn = Number.isInteger(rank) && Number.isInteger(lastRank) && rank >= 0 && rank <= lastRank
    if (last && sameTurn && answers >= SAMPLE && lastAnswers >= SAMPLE) {
      const now = share(a.playable, answers)
      const then = share(last.playable, lastAnswers)
      if (then > 0 && now < then * (1 - settings.holdDrop))
        reasons.push(`${a.name} had a source in ${pct(now)} of its answers, against ${pct(then)} last time`)
    }
  }
  let had = 0
  let lost = 0
  for (const [slug, r] of found.results) {
    if (known[slug]?.ok !== true || r === 'unknown') continue
    had++
    if (r === 'none') lost++
  }
  if (had >= SAMPLE && share(lost, had) > settings.holdFlips)
    reasons.push(`${lost} of ${had} titles that had a source last time have none now`)
  for (const type of ['movie', 'series']) {
    let ok = 0
    let checked = 0
    for (const [slug, r] of found.results) {
      if (types.get(slug) !== type || r === 'unknown') continue
      checked++
      if (r === 'ok') ok++
    }
    if (checked >= SAMPLE && share(ok, checked) < settings.minPlayable)
      reasons.push(`only ${ok} of ${checked} ${type === 'movie' ? 'films' : 'series'} checked had a source`)
  }
  return reasons
}

// The titles' results after this run: a source found always counts; "no source" only when the
// guard let it; an unknown result keeps the last one. Titles no longer to be checked (gone from
// the catalogue, not released, Watcher's own) lose theirs, so the apps show them.
export function merge(known, found, held, checkable, at) {
  const titles = {}
  for (const [slug, r] of Object.entries(known)) if (checkable.has(slug)) titles[slug] = r
  for (const [slug, r] of found.results) {
    if (r === 'ok') titles[slug] = { ok: true, at }
    else if (r === 'none' && !held) titles[slug] = { ok: false, at }
  }
  return titles
}

// ---- the state file ----

export function readState(path) {
  if (!existsSync(path)) return { version: 1, titles: {}, runs: [] }
  const state = JSON.parse(readFileSync(path, 'utf8'))
  if (state?.version !== 1 || typeof state.titles !== 'object' || state.titles === null || Array.isArray(state.titles))
    throw new Error(`${path} isn't a source check file`)
  return { version: 1, titles: state.titles, runs: Array.isArray(state.runs) ? state.runs : [] }
}

// As MoviePedia's src/state-file.js: the file being replaced goes to a dated backup beside it
// (availability.backup-YYYYMMDD.json, the last 7 kept) when it still parses, and the new one is
// written to a temporary file, flushed and renamed over it.
export function saveState(path, state, now = new Date()) {
  const dir = dirname(path)
  const stem = basename(path).replace(/\.json$/, '')
  if (existsSync(path)) {
    let good = true
    try {
      JSON.parse(readFileSync(path, 'utf8'))
    } catch {
      good = false
    }
    if (good) {
      const backup = join(dir, `${stem}.backup-${now.toISOString().slice(0, 10).replace(/-/g, '')}.json`)
      copyFileSync(path, `${backup}.tmp-${process.pid}`)
      renameSync(`${backup}.tmp-${process.pid}`, backup)
      const pattern = new RegExp(`^${stem.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\.backup-\\d{8}\\.json$`)
      const backups = readdirSync(dir).filter((n) => pattern.test(n)).sort()
      for (const old of backups.slice(0, -BACKUPS_KEPT)) rmSync(join(dir, old), { force: true })
    }
  }
  const temp = `${path}.tmp-${process.pid}`
  const fd = openSync(temp, 'w')
  try {
    writeSync(fd, JSON.stringify(state))
    fsyncSync(fd)
  } finally {
    closeSync(fd)
  }
  try {
    renameSync(temp, path)
  } catch (error) {
    rmSync(temp, { force: true })
    throw error
  }
}

// One check at a time, whoever starts it: a lock file beside the state, with its process id.
// One left by a check that died (its process gone, or older than a day) is taken over.
function takeLock(path, now) {
  const lock = `${path}.lock`
  for (let tries = 0; tries < 2; tries++) {
    try {
      writeFileSync(lock, `${process.pid} ${new Date(now()).toISOString()}\n`, { flag: 'wx' })
      return () => rmSync(lock, { force: true })
    } catch (error) {
      if (error.code !== 'EEXIST') throw error
      const [pid] = readFileSync(lock, 'utf8').split(' ')
      let alive = false
      try {
        process.kill(Number(pid), 0)
        alive = Number(pid) !== process.pid
      } catch {
        alive = false
      }
      const old = now() - statSync(lock).mtimeMs > 24 * 60 * 60 * 1000
      if (alive && !old) return null
      rmSync(lock, { force: true })
    }
  }
  return null
}

// ---- a run ----

export async function runCheck(env = process.env, { net, now = Date.now, sleep, log = console.log } = {}) {
  const dbPath = env.WATCHER_DB ?? '/data/watcher-server.db'
  const work = dirname(dbPath)
  const statePath = env.WATCHER_AVAILABILITY ?? join(work, 'availability.json')
  const catalogue = env.WATCHER_CATALOGUE ?? '/data/catalogue'
  const settings = settingsFrom(env)
  const release = takeLock(statePath, now)
  if (!release) {
    log('Another source check is running; this one stopped.')
    return 75
  }
  let db
  try {
    const state = readState(statePath)
    const started = new Date(now()).toISOString()
    const today = started.slice(0, 10)
    db = new DatabaseSync(dbPath, { readOnly: true })
    db.exec('PRAGMA busy_timeout = 5000')
    const kv = db.prepare('SELECT value, expires_at FROM kv WHERE key = ?')
    const store = {
      read: async (key) => {
        const row = kv.get(key)
        return !row || (row.expires_at && row.expires_at <= now()) ? null : JSON.parse(row.value)
      },
    }
    const decision = db.prepare('SELECT decision FROM torrents WHERE hash = ?')
    const trust = db.prepare('SELECT licence FROM trusted_addons WHERE addon_key = ?')
    const approved = db.prepare("SELECT 1 FROM torrents WHERE decision = 'approved' LIMIT 1")
    const torrents = {
      decisionOf: (hash) => ({ decision: decision.get(String(hash).toLowerCase())?.decision ?? null }),
      trustOf: (key) => trust.get(key) ?? null,
      anyApproved: () => Boolean(approved.get()),
    }
    const addons = (await readAddons(store)).filter(
      (a) => a.enabled && (supports(a.manifest, 'stream', 'movie', 'tt1') || supports(a.manifest, 'stream', 'series', 'tt1'))
    )
    const plan = await readCatalogue(catalogue, work, today, settings.maxSeasons)
    const checkable = new Set(plan.titles.map((t) => t.slug))
    const types = new Map(plan.titles.map((t) => [t.slug, t.type]))
    const ordered = inOrder(plan.titles, state.titles)
    const unchecked = plan.titles.filter((t) => !state.titles[t.slug]).length
    log(`Source check: ${plan.titles.length} released titles in catalogue ${plan.version ?? '?'} (${unchecked} never checked); left out: ${plan.skipped.unreleased} not released yet, ${plan.skipped.own} Watcher's own, ${plan.skipped.noId + plan.skipped.unreadable} with no IMDb id or unreadable`)
    log(`  ${addons.length} shared add-on(s) with streams: ${addons.map((a) => `${addonName(a)} (${hostOf(a.url)})`).join(', ') || 'none'}; ${settings.perHost} at a time per host, ${settings.minutes} minutes at most`)

    let found = { results: new Map(), addons: [], left: ordered.length, ok: 0, none: 0, unknown: 0 }
    let reasons = []
    if (!addons.length) reasons.push('no shared add-on offers streams, so nothing was checked')
    else {
      found = await checkTitles(ordered, {
        addons,
        net,
        store,
        torrents,
        history: state.runs,
        settings,
        now,
        sleep,
        log,
        deadline: now() + settings.minutes * 60 * 1000,
        onOrder: (order) => {
          const pct = (r) => (r === null ? 'new' : `${Math.round(r * 100)}%`)
          const asked = order.filter((o) => !o.skipped)
          const left = order.filter((o) => o.skipped)
          log(`  Asked in turn (share of answers with a source last run): ${asked.map((o) => `${addonName(o.addon)} ${pct(o.rate)}`).join(', ') || 'none'}`)
          for (const o of left) log(`  Not asked: ${addonName(o.addon)} (${o.skipped})`)
        },
      })
      reasons = guard(found, state.runs.at(-1), state.titles, types, settings)
    }
    const held = reasons.length > 0
    const titles = merge(state.titles, found, held, checkable, new Date(now()).toISOString())
    const marked = Object.values(titles).filter((r) => r.ok === false).length
    const run = {
      started,
      finished: new Date(now()).toISOString(),
      catalogue: plan.version,
      titles: plan.titles.length,
      skipped: plan.skipped,
      checked: found.results.size,
      playable: found.ok,
      none: found.none,
      unknown: found.unknown,
      left: found.left,
      held,
      reasons,
      marked,
      known: Object.keys(titles).length,
      settings,
      addons: found.addons,
    }
    saveState(statePath, { version: 1, titles, runs: [...state.runs, run].slice(-RUNS_KEPT) })
    log(`Checked ${run.checked} titles: ${run.playable} with a source, ${run.none} without, ${run.unknown} unknown (kept as they were); ${run.left} not reached (kept as they were)`)
    for (const a of found.addons) {
      const turn = a.rank === null ? 'not asked' : `turn ${a.rank + 1}`
      const why = a.skipped ? `; skipped: ${a.skipped} (${a.skips} asks saved)` : ''
      log(`  ${a.name} (${turn}): ${a.asked} asks, ${a.requests} requests, ${a.answered} answers (${a.playable} with a source), ${a.cached} from the cache, ${a.errors} errors, ${a.busy} busy, at most ${a.peak} at once${why}`)
    }
    for (const r of reasons) log(`WARNING: ${r}`)
    if (held) log('So no title was marked "no source" this time; the last results stay.')
    log(`Now ${marked} titles marked "no source" of ${run.known} with a result (${statePath})`)
    return 0
  } catch (error) {
    log(`The source check failed: ${error?.stack ?? error}`)
    return 1
  } finally {
    db?.close()
    release()
  }
}

if (process.argv[1]?.endsWith('availability.js')) {
  process.exitCode = await runCheck(process.env)
}
