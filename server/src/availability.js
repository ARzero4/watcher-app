// Which titles have something to play: the full source check. Run from the service's image (so the
// add-on fetching is the service's own, with its host checks, size and time limits), in a
// container of its own with its own memory limit, by MoviePedia's scripts/daily-vps/daily.sh
// before the catalogue build (see docs/vps-daily.md there), or by hand inside the service's:
//   docker exec watcher-api node src/availability.js
// daily.sh runs it each day only until the first full pass is done (firstPass in the file: a run
// that asked about every released title never checked before). From then on nothing is checked
// on its own: the service checks titles as the apps are about to show them (sources.js), and
// this is for running by hand (daily.sh --check-sources).
// It reads the catalogue being served (/data/catalogue/watcher.db.gz) and the shared add-ons
// (watcher:addons in the service's database; never anyone's own list), asks the add-ons for each
// released title (a film by its IMDb id; a series by the first episode of each season that has
// aired, stopping at the first with a source) and writes the result to /data/availability.json:
//   { version: 1, titles: { <slug>: { ok, at } }, runs: [ the last 30 runs' counts ], firstPass }
// A run's kind is 'full'; the service's checks keep each day's counts as one of kind 'queue'.
// Both write the file through writeResults (a short lock, the file read again, the newer result
// for each title kept), so neither overwrites the other's.
// ok: false means every add-on asked answered and none offered a stream (offersSource, the owner's
// rule of 9 Dec 2026: any stream counts, whether it works or not and whether Watcher would show it
// or not: a web address of any kind, http too, a torrent approved or not, a download; only a link
// that leaves the app for another service, such as "watch on Netflix", doesn't). An error, a timeout or
// an add-on that stays busy never counts as "no source": that title keeps its last result. A title
// not checked yet, one not released yet and a film that comes with Watcher have no entry, and the
// apps show them. tool/build-db.mjs turns the file into the catalogue's `unplayable` page.
//
// It never writes the service's database (it opens it read-only) and caches nothing there. It
// reads an answer a viewer's look left in the cache, rather than asking again.
//
// The titles are spread over the add-ons, so no one host takes them all: each title is given one
// add-on to ask first (spreader: the useful ones in turn, weighted by their share of first answers
// with a source last run; one that found none last run gets no titles of its own), and the others
// are asked only if that one offers nothing or fails, the likeliest first (by their share with a
// source in the last run that had enough answers; none known yet: the admin's order, after those
// known to find some and before those known to find none). Not asked again this run, from the
// point it's seen: one that has found nothing in AVAILABILITY_DEAD_AFTER answers this run and
// nothing in its last run either (links only, say). It can't give a source, so a title still
// counts "no source" when every other add-on answered without one.
//
// Settings, from the environment:
//   AVAILABILITY_PER_HOST      requests in flight to one add-on host at once (2). A 429 or 503
//                              halves it for that host (never under 1) and pauses the host
//                              (Retry-After when given, at most 120 s, else 5, 10, 20 s... up to
//                              120 s); it creeps back up after 20 good answers, or a good answer a
//                              minute after the last change.
//   AVAILABILITY_GAP_MS        the least time between two requests started to one host (750). A
//                              429 or 503 doubles it for that host (up to 10 s); each 20 good
//                              answers in a row halve it again, back to this at least. A host
//                              that's congested (asked to wait, its gap 3 s or more, or more
//                              titles waiting than twice what it takes at once) isn't waited for:
//                              a title it was given goes to the least busy useful host instead,
//                              and one that needs it, or that it answered busy or too slowly, is
//                              tried again once the rest are done, a few at a time, waiting then. The same add-ons answer the apps'
//                              viewers through the service, so the check must never get the VPS
//                              limited or blocked: it also waits while the service has asked a
//                              host for a viewer in the last USER_QUIET_MS (3 s; the service
//                              notes its asks in /data/.addon-asks.json, addons.js), and the
//                              service's own checks (sources.js) keep to 1 at a time and 1.5 s
//                              apart. A host that answers busy round after
//                              round (6, with no answer between) isn't asked again this run:
//                              titles that needed it are unknown. Every request, title and wait
//                              has an end (LIMITS); a minute's log line says what each host has
//                              in flight, and a check with no title finished in 10 minutes stops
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
import { randomBytes } from 'node:crypto'
import { closeSync, copyFileSync, createReadStream, createWriteStream, existsSync, fsyncSync, linkSync, openSync, readdirSync, readFileSync, renameSync, rmSync, statSync, utimesSync, writeFileSync, writeSync } from 'node:fs'
import { hostname } from 'node:os'
import { basename, dirname, join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pipeline } from 'node:stream/promises'
import { createGunzip, inflateSync } from 'node:zlib'

import { askStreams, addonName, cachedStreams, hostOf, readAddons, supports } from './addons.js'

const DAY = /^\d{4}-\d{2}-\d{2}$/
const RUNS_KEPT = 30
const BACKUPS_KEPT = 7
const MOST_WAIT_SECONDS = 120 // a Retry-After longer than this is taken as this
const GROW_AFTER = 20 // good answers from a host before it gets one more request in flight
const GROW_MS = 60 * 1000 // or a good answer this long after its share last changed
const OVERTIME_MS = 60 * 1000 // titles already started have this long past the budget
const SAMPLE = 20 // the least asks or answers a guard's share is judged on
const PROGRESS_MS = 60 * 1000
const MOST_GAP_MS = 10 * 1000 // a host's gap between requests is doubled on busy answers up to this
const EASE_AFTER = 20 // good answers in a row after which a raised gap is halved (never under the first)
const CONGESTED_GAP_MS = 3000 // a host this far apart, paused, or with a long queue: titles go elsewhere
export const USER_QUIET_MS = 3 * 1000 // a host the service asked for a viewer this recently is let be
// Every wait has an end, so one host, request or title can't hold the check up. Each can be
// given otherwise in checkTitles' deps.limits (tests).
const LIMITS = {
  requestMs: 30 * 1000, // one request, whatever happens to it (addons.js gives up at 10 s itself)
  idMs: 90 * 1000, // one id (a film, or one season of a series): every add-on asked, waits included
  titleMs: 8 * 60 * 1000, // one title, all its ids
  stallMs: 10 * 60 * 1000, // no title finished in this long: the check stops, the rest unknown
  benchRounds: 6, // rounds of busy answers in a row (no answer between) before a host is benched
}

export function settingsFrom(env = {}) {
  const number = (name, fallback, min, max) => {
    const n = Number(env[name])
    return env[name] !== undefined && env[name] !== '' && Number.isFinite(n) ? Math.min(max, Math.max(min, n)) : fallback
  }
  return {
    perHost: Math.round(number('AVAILABILITY_PER_HOST', 2, 1, 32)),
    gapMs: Math.round(number('AVAILABILITY_GAP_MS', 750, 0, MOST_GAP_MS)),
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
  const cat = openTitles(file, maxSeasons)
  try {
    return cat.all(today)
  } finally {
    cat.close()
  }
}

// A catalogue opened to read titles to ask about: all of them (titlesIn), or one by its slug
// (the service's checks of titles the apps are about to show, sources.js). `one` gives
// { title } or { skipped: 'unreleased' | 'own' | 'noId' | 'unreadable' | 'unknown' }.
export function openTitles(file, maxSeasons = 20) {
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
    const columns = `at, slug, year, episodes, ${play}`
    const version = cat.prepare("SELECT value FROM meta WHERE key = 'version'").get()?.value ?? null
    let bySlug = null
    let byAt = null
    // A title's row by its slug. Each slug's place is read once: the catalogue's titles have no
    // index by slug.
    function rowOf(slug) {
      if (!bySlug) {
        bySlug = new Map()
        for (const r of cat.prepare('SELECT at, slug FROM titles').iterate()) bySlug.set(r.slug, r.at)
        byAt = cat.prepare(`SELECT ${columns} FROM titles WHERE at = ?`)
      }
      const at = bySlug.get(slug)
      return at === undefined ? null : byAt.get(at) ?? null
    }

    // A title's row as the catalogue has it: what to ask about, or why nothing.
    function read(row, today) {
      const thisYear = Number(today.slice(0, 4))
      const out = (date) => DAY.test(date) && date <= today
      const pastYear = (y) => Number.isInteger(y) && y > 0 && y < thisYear
      if (row.play) return { skipped: 'own' }
      let record
      try {
        const d = detail.get(row.slug)
        record = d ? JSON.parse(text(d.d, true)) : null
      } catch {
        record = null
      }
      if (!record) return { skipped: 'unreadable' }
      const tconst = typeof record.tconst === 'string' && /^tt\d+$/.test(record.tconst) ? record.tconst : null
      if (!tconst) return { skipped: 'noId' }
      const released = typeof record.released === 'string' ? record.released : ''
      if (row.episodes === null || row.episodes === undefined) {
        return (DAY.test(released) ? out(released) : pastYear(row.year ?? record.year))
          ? { title: { slug: row.slug, at: row.at, type: 'movie', ids: [tconst] } }
          : { skipped: 'unreleased' }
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
      return ids.length ? { title: { slug: row.slug, at: row.at, type: 'series', ids } } : { skipped: 'unreleased' }
    }

    return {
      version,
      all(today) {
        const titles = []
        const skipped = { unreleased: 0, own: 0, noId: 0, unreadable: 0 }
        for (const row of cat.prepare(`SELECT ${columns} FROM titles ORDER BY at`).iterate()) {
          const r = read(row, today)
          if (r.title) titles.push(r.title)
          else skipped[r.skipped]++
        }
        return { titles, skipped, version }
      },
      one(slug, today) {
        const row = rowOf(slug)
        return row ? read(row, today) : { skipped: 'unknown' }
      },
      // What tool/build-db.mjs's `unplayable` page goes by (hidden.js does as it does): whether the
      // title is in this catalogue (null when not), comes with Watcher (play), and its release
      // date ("YYYY-MM-DD", or null).
      facts(slug) {
        const row = rowOf(slug)
        if (!row) return null
        let released = null
        try {
          const d = detail.get(slug)
          const record = d ? JSON.parse(text(d.d, true)) : null
          released = typeof record?.released === 'string' ? record.released : null
        } catch {
          released = null
        }
        return { play: Boolean(row.play), released }
      },
      close: () => cat.close(),
    }
  } catch (error) {
    cat.close()
    throw error
  }
}

// The served catalogue, unpacked beside the database (the container's /tmp is memory), read, and
// gone again.
const UNPACKED = '.availability-catalogue.db'
async function readCatalogue(folder, work, today, maxSeasons) {
  const temp = join(work, UNPACKED)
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

// A timer that `signal` can end early (it then resolves at once, and the timer is cleared).
// checkTitles' deps.sleep has this shape; one that ignores the signal still works.
export const wait = (ms, signal) =>
  new Promise((resolve) => {
    if (signal?.aborted) return resolve()
    const done = () => {
      clearTimeout(timer)
      signal?.removeEventListener('abort', done)
      resolve()
    }
    const timer = setTimeout(done, ms)
    signal?.addEventListener('abort', done, { once: true })
  })

// `promise`'s value; or `fallback` once `ms` pass or `signal` aborts, whichever is first; or
// `failed` if it rejects. Never rejects, and never waits on `promise` past its end.
export function settle(promise, { ms = Infinity, signal = null, fallback, failed = fallback, sleep = wait }) {
  return new Promise((resolve) => {
    const timer = new AbortController()
    let done = false
    const finish = (value) => {
      if (done) return
      done = true
      timer.abort()
      signal?.removeEventListener('abort', cut)
      resolve(value)
    }
    const cut = () => finish(fallback)
    if (signal?.aborted) return finish(fallback)
    signal?.addEventListener('abort', cut, { once: true })
    if (Number.isFinite(ms)) Promise.resolve(sleep(Math.max(0, ms), timer.signal)).then(cut, cut)
    Promise.resolve(promise).then(finish, () => finish(failed))
  })
}

// Requests in flight to each host, at most `perHost`, and started at least `gap` ms apart; a busy
// answer halves that host's share (never under 1), doubles its gap (up to MOST_GAP_MS; one
// doubling for each round of requests sent after the last) and pauses it, and good answers bring
// the share back one at a time, and the gap back down by half after each EASE_AFTER in a row. `users(host)` (optional) gives when the service last asked
// that host for a viewer (by `now`'s clock): a request waits until USER_QUIET_MS after it, so
// viewers come first. Every wait for a slot has an end: `by` (a time, by `now`) or `signal`, after
// which acquire gives null. A slot is given back once however often it's released.
export function hostLimiter(perHost, { now = Date.now, sleep = wait, gap = 0, users = null } = {}) {
  const most = Math.max(1, Math.round(perHost) || 1)
  const firstGap = Math.max(0, Math.min(MOST_GAP_MS, Number(gap) || 0))
  const hosts = new Map()
  const of = (host) => {
    let h = hosts.get(host)
    if (!h) hosts.set(host, (h = { limit: most, busy: 0, until: 0, waiting: new Set(), streak: 0, peak: 0, changed: now(), gap: firstGap, next: 0, lastStart: -Infinity, gapRaised: -Infinity, good: 0 }))
    return h
  }
  // When a viewer's ask lets this host be asked again (0: now). One from the future (another
  // clock) or long ago doesn't count.
  const viewerQuietAt = (host, t) => {
    let last = null
    try {
      last = users?.(host) ?? null
    } catch {
      last = null
    }
    const at = Number(last) + USER_QUIET_MS
    return Number.isFinite(at) && last <= t && at > t ? at : 0
  }
  // Everyone waiting looks again (in the order they came): a slot is free, or the pause is over.
  const wake = (h) => {
    const all = [...h.waiting]
    h.waiting.clear()
    for (const w of all) w()
  }
  // Until woken, `ms` pass (null: no limit) or `signal` aborts.
  async function nap(h, ms, signal) {
    const timer = new AbortController()
    let woke
    const woken = new Promise((r) => (woke = r))
    h.waiting.add(woke)
    signal?.addEventListener('abort', woke, { once: true })
    if (ms !== null) Promise.resolve(sleep(Math.max(0, ms), timer.signal)).then(woke, woke)
    await woken
    h.waiting.delete(woke)
    signal?.removeEventListener('abort', woke)
    timer.abort()
  }
  return {
    async acquire(host, { by = Infinity, signal = null } = {}) {
      const h = of(host)
      for (;;) {
        if (signal?.aborted) return null
        const t = now()
        if (t >= by) return null
        if (h.until > t) {
          await nap(h, Math.min(h.until, by) - t, signal)
          continue
        }
        // The gap since the last request started, and a viewer's ask just now.
        const ready = Math.max(h.next, viewerQuietAt(host, t))
        if (ready > t) {
          await nap(h, Math.min(ready, by) - t, signal)
          continue
        }
        if (h.busy < h.limit) {
          h.busy++
          h.peak = Math.max(h.peak, h.busy)
          h.next = t + h.gap
          h.lastStart = t
          return { h, host, released: false, started: t }
        }
        await nap(h, by === Infinity ? null : by - t, signal)
      }
    },
    release(slot, busy) {
      if (!slot || slot.released) return
      slot.released = true
      const h = slot.h
      h.busy = Math.max(0, h.busy - 1)
      if (busy) {
        h.limit = Math.max(1, Math.floor(h.limit / 2))
        h.streak = 0
        h.good = 0
        h.changed = now()
        // Requests already sent together answer busy together: one doubling for them all.
        if (slot.started > h.gapRaised) {
          h.gap = Math.min(MOST_GAP_MS, h.gap * 2)
          h.gapRaised = h.lastStart
          h.next = Math.max(h.next, now() + h.gap)
        }
      } else if (h.gap > firstGap && ++h.good >= EASE_AFTER) {
        h.gap = Math.max(firstGap, Math.round(h.gap / 2))
        h.good = 0
      }
      if (!busy && h.limit < most && (++h.streak >= GROW_AFTER || now() - h.changed >= GROW_MS)) {
        h.limit++
        h.streak = 0
        h.changed = now()
      }
      wake(h)
    },
    pause(host, ms) {
      const h = of(host)
      h.until = Math.max(h.until, now() + ms)
    },
    peak: (host) => of(host).peak,
    // How a host stands now: requests in flight, its share, those waiting, the pause left (ms).
    state(host) {
      const h = of(host)
      return { busy: h.busy, limit: h.limit, waiting: h.waiting.size, paused: Math.max(0, h.until - now()), gap: h.gap }
    },
  }
}

// What the past runs (oldest first) say of an add-on: `rate`, its share of answers with a source
// in the latest run with at least SAMPLE answers (null: none), and `found`, whether the latest
// run it answered in found it a source. Where a run kept the answers to titles it was asked
// first (firstAnswers), those are its share: the ones it was asked after another had nothing
// are harder, and would make it look worse than it is.
export const shareOf = (a) => {
  const first = a?.firstAnswers ?? 0
  if (first >= SAMPLE) return { answers: first, playable: a.firstPlayable ?? 0 }
  return { answers: (a?.answered ?? 0) + (a?.cached ?? 0), playable: a?.playable ?? 0 }
}
export function pastOf(key, runs = []) {
  let rate = null
  let found = null
  for (let i = runs.length - 1; i >= 0 && (rate === null || found === null); i--) {
    const a = runs[i]?.addons?.find((x) => x?.key === key)
    const answers = (a?.answered ?? 0) + (a?.cached ?? 0)
    if (!answers) continue
    if (found === null) found = (a.playable ?? 0) > 0
    const share = shareOf(a)
    if (rate === null && share.answers >= SAMPLE) rate = share.playable / share.answers
  }
  return { rate, found: found === true, heard: found !== null }
}

// Gives each title in turn the add-on to ask first: the useful ones (not skipped, and not known
// to find nothing), smoothly in turn by weight, their share with a source last run (one not known
// yet: the known ones' average). One skipped or benched since is passed over (skip(key)). Null
// when none is useful: then the order alone.
export function spreader(order, skip = () => false) {
  // Not one that found nothing last run (rate 0, or too few answers to tell, all without).
  const useful = order.filter((o) => !o.skipped && o.rate !== 0 && !(o.heard && !o.found))
  const known = useful.filter((o) => o.rate !== null).map((o) => o.rate)
  const usual = known.length ? known.reduce((a, b) => a + b, 0) / known.length : 1
  const items = useful.map((o) => ({ key: o.addon.key, weight: Math.max(0.05, o.rate ?? usual), current: 0 }))
  return () => {
    const live = items.filter((i) => !skip(i.key))
    if (!live.length) return null
    const total = live.reduce((sum, i) => sum + i.weight, 0)
    let best = live[0]
    for (const i of live) {
      i.current += i.weight
      if (i.current > best.current) best = i
    }
    best.current -= total
    return best.key
  }
}

// Whether an add-on's answer offers a source, by the owner's rule for this check (9 Dec 2026):
// any stream it offers counts, whether it plays or not and whether Watcher would show it or not
// (a web address of any kind, http included, with or without headers; a torrent, approved or
// not; a download). Only a link that leaves the app for another service (externalUrl, "watch on
// Netflix"; a YouTube id) or an entry with nothing to play doesn't.
const ARCHIVES = ['nzbUrl', 'rarUrls', 'zipUrls', '7zipUrls', 'tgzUrls', 'tarUrls']
export function offersSource(streams) {
  if (!Array.isArray(streams)) return false
  return streams.some((s) => {
    if (!s || typeof s !== 'object') return false
    if (typeof s.url === 'string' && s.url.trim() !== '') return true
    if (typeof s.infoHash === 'string' && /^[0-9a-f]{40}$/i.test(s.infoHash.trim())) return true
    return ARCHIVES.some((k) => (typeof s[k] === 'string' && s[k].trim() !== '') || (Array.isArray(s[k]) && s[k].length > 0))
  })
}

// The add-ons in the order they're asked after a title's own: those that found a source last
// time, the likeliest first; then those with too few answers to tell, in the admin's order; then
// those that found none. Each with its `rank` (its turn, from 0) and `skipped` (null: every
// add-on can give a source by the rule above).
export function askingOrder(addons, runs) {
  const all = addons.map((addon, index) => {
    const past = pastOf(addon.key, runs)
    return { addon, index, ...past, skipped: null }
  })
  const group = (a) => (a.rate === null ? 1 : a.rate > 0 ? 0 : 2)
  const asked = all
    .filter((a) => !a.skipped)
    .sort((a, b) => group(a) - group(b) || (group(a) === 0 ? b.rate - a.rate : 0) || a.index - b.index)
  return [...asked.map((a, rank) => ({ ...a, rank })), ...all.filter((a) => a.skipped).map((a) => ({ ...a, rank: null }))]
}

// Every title asked about, `perHost` at a time for each add-on host, until the budget runs out.
// deps: { addons (shared, enabled), net, store (the cache, read only), history (the past runs,
// oldest first), settings (perHost, gapMs...), now, sleep (ms, signal), deadline, log, users (host:
// when a viewer last asked it, hostLimiter) }, and for the service's checks (sources.js): limiter
// (one kept from call to call, so a host's pause and gap carry over) and skip (add-on key: why it
// isn't asked, for one found dead earlier). Tests may give ask, every (fn, ms: a repeating timer, giving its stop) and limits
// (LIMITS' own). Gives each title's result ('ok', 'none' or 'unknown') and when it was found
// (when), each add-on's counts (in the order asked), how many titles weren't reached, and whether
// the check stopped for finishing nothing (stalled).
//
// Nothing waits without an end: a request is given up after limits.requestMs (its connection
// ended too), an id after limits.idMs and a title after limits.titleMs (then unknown), a wait for a
// host only as long as the id has left. A host that keeps answering busy is benched for the call
// (its titles unknown). Every minute (with log) a line says how far it got and what each host has
// in flight; if no title has finished in limits.stallMs, the check stops: titles in hand are
// unknown, the rest not reached.
export async function checkTitles(titles, deps) {
  const { addons, settings, now = Date.now } = deps
  const sleep = deps.sleep ?? wait
  const limits = { ...LIMITS, ...deps.limits }
  const limiter = deps.limiter ?? hostLimiter(settings.perHost, { now, sleep, gap: settings.gapMs, users: deps.users })
  const stopAt = deps.deadline + OVERTIME_MS
  const halt = new AbortController()
  const order = askingOrder(addons, deps.history ?? [])
  deps.onOrder?.(order)
  const counts = new Map(
    order.map(({ addon: a, rank, rate, found, skipped }) => [
      a.key,
      { key: a.key, name: addonName(a), host: hostOf(a.url), rank, rateBefore: rate, foundBefore: found, skipped: skipped ?? deps.skip?.get(a.key) ?? null, skips: 0, asked: 0, requests: 0, answered: 0, playable: 0, errors: 0, busy: 0, cached: 0, benched: null, benchSkips: 0, given: 0, firstAnswers: 0, firstPlayable: 0, stolen: 0, deferred: 0, newAnswers: 0, newPlayable: 0 },
    ])
  )
  const ask = deps.ask ?? askStreams
  // Found nothing in this many answers, and nothing last time: not asked again this run. Answers
  // about titles already marked "no source" (deps.uncounted) don't count.
  const dead = (count) =>
    settings.deadAfter > 0 && !count.skipped && !count.foundBefore && count.playable === 0 && count.newAnswers >= settings.deadAfter

  // Each host's refusals this call: rounds of busy answers in a row (a burst of requests in flight
  // together answered busy is one round), and whether it's benched. Benching ends every wait for
  // it at once (stop).
  const hostStates = new Map()
  const hostState = (host) => {
    let s = hostStates.get(host)
    if (!s) hostStates.set(host, (s = { rounds: 0, lastBusy: -Infinity, benched: null, stop: new AbortController() }))
    return s
  }
  function bench(host, why) {
    const s = hostState(host)
    if (s.benched) return
    s.benched = why
    s.stop.abort()
    for (const c of counts.values()) if (c.host === host) c.benched = why
    deps.log?.(`  ${host}: ${why}; not asked again this run (titles that need it are unknown)`)
  }
  const BENCHED = { error: 'benched', benched: true }

  async function askAddon(addon, type, id, count, by) {
    const host = hostOf(addon.url)
    const hs = hostState(host)
    for (let attempt = 0; ; attempt++) {
      if (hs.benched) return BENCHED
      const end = Math.min(by, stopAt)
      if (halt.signal.aborted || now() >= end) return { error: 'out of time' }
      // Paused past what this id has left: not waited for.
      if (now() + limiter.state(host).paused >= end) return { error: 'out of time (the host asked to wait)' }
      // Ends this attempt's waits, and its request, when the check stops or the host is benched;
      // and the request once it's given up on.
      const cut = new AbortController()
      const stop = () => cut.abort()
      halt.signal.addEventListener('abort', stop, { once: true })
      hs.stop.signal.addEventListener('abort', stop, { once: true })
      let slot = null
      let answer
      let sent
      try {
        slot = await limiter.acquire(host, { by: end, signal: cut.signal })
        if (!slot) return hs.benched ? BENCHED : { error: 'out of time' }
        sent = now()
        count.requests++
        answer = await settle(
          (async () => ask(addon, type, id, deps.net, now, cut.signal))(),
          { ms: Math.min(limits.requestMs, Math.max(0, end - now())), signal: cut.signal, fallback: { error: 'no answer in time' }, failed: { error: 'no answer' }, sleep }
        )
        if (!answer || typeof answer !== 'object') answer = { error: 'no answer' }
      } finally {
        cut.abort()
        halt.signal.removeEventListener('abort', stop)
        hs.stop.signal.removeEventListener('abort', stop)
        limiter.release(slot, Boolean(answer?.busy))
      }
      // Cut short because the host was benched meanwhile: not the add-on's failure.
      if (hs.benched && answer.error) return BENCHED
      if (!answer.busy) {
        if (!answer.error) hs.rounds = 0
        return answer
      }
      count.busy++
      // A new round only for a request sent after the last busy answer came.
      if (sent >= hs.lastBusy) hs.rounds++
      hs.lastBusy = now()
      if (hs.rounds >= limits.benchRounds) {
        bench(host, `answered busy ${hs.rounds} times in a row`)
        return BENCHED
      }
      const retryAfter = Number(answer.retryAfter)
      const pause = answer.retryAfter !== null && answer.retryAfter !== undefined && Number.isFinite(retryAfter)
        ? Math.min(Math.max(0, retryAfter), MOST_WAIT_SECONDS) * 1000
        : Math.min(5000 * 2 ** (hs.rounds - 1), MOST_WAIT_SECONDS * 1000)
      limiter.pause(host, pause)
      if (attempt >= settings.retries) return { error: 'kept answering busy' }
      if (now() + pause >= end) return { error: 'out of time' }
    }
  }

  // One id (a film, or a series' episode), each add-on in turn until one has a copy, by `by`. One
  // that can't give a source is passed over; "none" needs every other to have answered without one.
  const seen = new Map()
  const idResult = (type, id, by, first, patient, counted) => {
    const key = `${type}|${id}`
    if (!seen.has(key)) seen.set(key, askAll(type, id, by, first, patient, counted))
    return seen.get(key)
  }
  // A host not worth waiting for now: asked to wait, its gap raised past CONGESTED_GAP_MS, or more
  // titles waiting for it than twice what it takes at once. Titles go to another meanwhile.
  const congested = (addon) => {
    const s = limiter.state(hostOf(addon.url))
    return s.paused > 0 || s.gap >= CONGESTED_GAP_MS || s.waiting > 2 * s.limit
  }
  const useful = new Set(order.filter((o) => !o.skipped && o.rate !== 0 && !(o.heard && !o.found)).map((o) => o.addon.key))
  // The useful add-on with the least waiting on its host, for a title whose own is congested.
  function stealFor(type, id) {
    let best = null
    let least = Infinity
    for (const o of order) {
      const c = counts.get(o.addon.key)
      if (!useful.has(o.addon.key) || c.skipped || c.benched || !supports(o.addon.manifest, 'stream', type, id) || congested(o.addon)) continue
      const st = limiter.state(hostOf(o.addon.url))
      const load = (st.busy + st.waiting) / st.limit
      if (load < least) {
        least = load
        best = o
      }
    }
    return best
  }
  // Each title's add-on to ask first (spreader).
  const pick = spreader(order, (key) => Boolean(counts.get(key)?.skipped || counts.get(key)?.benched))
  // "none" needs at least one add-on to have answered: when none was asked (each skipped, benched
  // or not serving this kind of id), nothing is known. `first`: the add-on asked first, then the
  // others in order, each only while none has offered a source.
  // Not `patient` (a title's first go), a congested host isn't waited for: the title's own add-on
  // is then the least busy useful one instead (stealing), and a congested one it would need is
  // left for the title's second go, at the end ('later'). Patient, congested ones are asked last.
  // `counted`: its answers count in newAnswers and newPlayable (deps.uncounted, the service's
  // checks: titles already marked "no source" don't, sources.js).
  async function askAll(type, id, by, first, patient, counted = true) {
    let unknown = false
    let later = false
    let heard = false
    let own = first ? order.find((o) => o.addon.key === first) ?? null : null
    if (own && congested(own.addon) && !patient) {
      const instead = stealFor(type, id)
      if (instead) counts.get(instead.addon.key).stolen++
      own = instead
    }
    let turns = own ? [own, ...order.filter((o) => o !== own)] : order
    if (patient) turns = [...turns.filter((o) => !congested(o.addon)), ...turns.filter((o) => congested(o.addon))]
    for (const { addon } of turns) {
      if (!supports(addon.manifest, 'stream', type, id)) continue
      const count = counts.get(addon.key)
      if (count.skipped) {
        count.skips++
        continue
      }
      if (count.benched) {
        count.benchSkips++
        unknown = true
        continue
      }
      if (!patient && congested(addon)) {
        count.deferred++
        later = true
        continue
      }
      count.asked++
      let streams = deps.store ? await cachedStreams(deps.store, addon, type, id).catch(() => null) : null
      if (streams) count.cached++
      else {
        // The title's own add-on has a third of the id's time, so the others still have some.
        const until = !patient && own && addon === own.addon && order.length > 1 ? Math.min(by, now() + limits.idMs / 3) : by
        const answer = await askAddon(addon, type, id, count, until)
        if (answer.error) {
          if (answer.benched) {
            count.asked--
            count.benchSkips++
          } else count.errors++
          // Busy or out of time on a first go: tried again at the end, when the host may be freer.
          if (!patient && !answer.benched && /^(out of time|no answer in time|kept answering busy)/.test(answer.error)) later = true
          else unknown = true
          continue
        }
        count.answered++
        streams = answer.streams
      }
      const firstTurn = !heard && own !== null && addon === own.addon
      heard = true
      if (firstTurn) count.firstAnswers++
      if (counted) count.newAnswers++
      if (offersSource(streams)) {
        count.playable++
        if (firstTurn) count.firstPlayable++
        if (counted) count.newPlayable++
        return 'ok'
      }
      if (dead(count)) {
        count.skipped = `no source in ${count.newAnswers} answers, nor last run`
        deps.log?.(`  ${count.name}: ${count.skipped}; not asked again this run`)
      }
    }
    if (later) return 'later'
    return unknown || !heard ? 'unknown' : 'none'
  }

  // 'later': it needs a host that was congested; it's tried again at the end, waiting for it.
  async function titleResult(t, patient) {
    let unknown = false
    let later = false
    const last = Math.min(now() + limits.titleMs, stopAt)
    const first = t.first ?? pick()
    if (!t.first && first) counts.get(first).given++
    t.first = first
    for (const id of t.ids) {
      if (halt.signal.aborted || now() >= last) return 'unknown'
      if (patient) seen.delete(`${t.type}|${id}`)
      const r = await idResult(t.type, id, Math.min(now() + limits.idMs, last), first, patient, !deps.uncounted?.has(t.slug))
      if (r === 'ok') return 'ok'
      if (r === 'unknown') unknown = true
      if (r === 'later') later = true
    }
    return later ? 'later' : unknown ? 'unknown' : 'none'
  }

  const results = new Map()
  const when = new Map()
  let next = 0
  let lastDone = now()
  let stalled = false
  const hosts = [...new Set(addons.map((a) => hostOf(a.url)))]
  // Enough titles in hand to keep every host's share busy when they're spread unevenly, and few
  // enough that none waits out its time in a host's queue.
  const workers = Math.min(64, Math.max(1, settings.perHost * hosts.length * 2))
  const tally = () => {
    const n = { ok: 0, none: 0, unknown: 0 }
    for (const r of results.values()) n[r]++
    return n
  }
  const every = deps.every ?? ((fn, ms) => {
    const timer = setInterval(fn, ms)
    timer.unref()
    return () => clearInterval(timer)
  })
  // The minute's line, and the watchdog.
  const stopTicking = every(() => {
    if (deps.log) {
      const n = tally()
      const requests = [...counts.values()].reduce((s, c) => s + c.requests, 0)
      deps.log(`  ${results.size} of ${titles.length} checked: ${n.ok} with a source, ${n.none} without, ${n.unknown} unknown, ${again.length} to try again at the end; ${requests} requests`)
      const flight = hosts.map((host) => {
        const s = limiter.state(host)
        const hs = hostState(host)
        const more = [s.waiting && `${s.waiting} waiting`, s.paused && `paused ${Math.ceil(s.paused / 1000)} s`, hs.benched && 'benched'].filter(Boolean)
        return `${host} ${s.busy}/${s.limit} every ${(s.gap / 1000).toFixed(2)} s${more.length ? ` (${more.join(', ')})` : ''}`
      })
      deps.log(`  in flight: ${flight.join(', ')}; last title finished ${Math.round((now() - lastDone) / 1000)} s ago`)
    }
    if (!halt.signal.aborted && now() - lastDone >= limits.stallMs) {
      stalled = true
      deps.log?.(`  WARNING: no title finished in ${Math.round(limits.stallMs / 60000)} minutes; the check stops here (titles in hand unknown, the rest not reached)`)
      halt.abort()
    }
  }, PROGRESS_MS)
  // Titles to try again once the list is done (they needed a congested host), and how many are
  // in hand, as one in hand may still add one.
  const again = []
  let inHand = 0
  // Second goes wait on congested hosts: only a few at once, so none waits out its time in a queue.
  let patientInHand = 0
  const patientMost = Math.max(1, settings.perHost * 2)
  // Workers with nothing to take wait for one in hand to finish (it may add one to try again).
  let waiters = []
  const changed = () => {
    const all = waiters
    waiters = []
    for (const w of all) w()
  }
  halt.signal.addEventListener('abort', changed, { once: true })
  try {
    await Promise.all(
      Array.from({ length: workers }, async () => {
        while (!halt.signal.aborted && now() < deps.deadline) {
          let t
          let patient = false
          if (next < titles.length) t = titles[next++]
          else if (again.length && patientInHand < patientMost) {
            t = again.shift()
            patient = true
          } else if (inHand > 0) {
            await new Promise((resolve) => waiters.push(resolve))
            continue
          } else break
          inHand++
          if (patient) patientInHand++
          // Its own ends should do; this is in case something below doesn't keep to them.
          let r = await settle(titleResult(t, patient), { ms: limits.titleMs + limits.requestMs, signal: halt.signal, fallback: 'unknown', sleep })
          inHand--
          if (patient) patientInHand--
          if (r === 'later' && !patient && !halt.signal.aborted) {
            again.push(t)
            changed()
            continue
          }
          changed()
          if (r === 'later') r = 'unknown'
          results.set(t.slug, r)
          when.set(t.slug, new Date(now()).toISOString())
          lastDone = now()
          deps.onDone?.(t, r)
        }
      })
    )
  } finally {
    stopTicking()
    halt.abort()
  }
  return {
    results,
    when,
    addons: [...counts.values()].map((c) => ({ ...c, peak: limiter.peak(c.host), gap: limiter.state(c.host).gap })),
    left: titles.length - next + again.length,
    stalled,
    ...tally(),
  }
}

// ---- the guard ----

// Whether this run's "no source" results can be trusted: reasons not to, or none. `before` is the
// last run's record; `known` the titles' results before this run; `types` each checked title's
// type. An add-on's share with a source is held against last run's only when it was asked no later
// in turn than then: a later turn leaves it only the titles the ones before had nothing for. (A
// run from before turns were kept asked in the order its add-ons are listed.) `options`, for the
// service's checks (sources.js), which judge a batch of a few titles on its own too: `sample`,
// the least asks or titles a share is judged on (SAMPLE), and `only`, the tests to make (errors,
// drop, flips, playable; all when not given).
export function guard(found, before, known, types, settings, { sample = SAMPLE, only = null } = {}) {
  const least = sample
  const reasons = []
  const doing = (test) => !only || only.includes(test)
  const share = (a, b) => (b ? a / b : 0)
  const pct = (x) => `${Math.round(x * 100)}%`
  const rankIn = (list, a) => (a && 'rank' in a ? a.rank : (list?.indexOf(a) ?? -1))
  for (const a of found.addons) {
    if (doing('errors') && a.asked - a.cached >= least && share(a.errors, a.asked - a.cached) > settings.holdErrors)
      reasons.push(`${a.name} failed or timed out on ${a.errors} of ${a.asked - a.cached} asks (${pct(share(a.errors, a.asked - a.cached))})`)
    const last = before?.addons?.find((b) => b.key === a.key)
    // Its first answers when both runs kept them (spread titles: an add-on's own titles), else
    // all its answers, compared only when it was asked no later in turn.
    const both = (a.firstAnswers ?? 0) >= least && (last?.firstAnswers ?? 0) >= least
    const mine = both ? { answers: a.firstAnswers, playable: a.firstPlayable } : { answers: a.answered + a.cached, playable: a.playable }
    const theirs = both ? { answers: last.firstAnswers, playable: last.firstPlayable } : { answers: (last?.answered ?? 0) + (last?.cached ?? 0), playable: last?.playable ?? 0 }
    const answers = mine.answers
    const lastAnswers = theirs.answers
    const rank = rankIn(found.addons, a)
    const lastRank = rankIn(before?.addons, last)
    const sameTurn = both || (Number.isInteger(rank) && Number.isInteger(lastRank) && rank >= 0 && rank <= lastRank)
    if (doing('drop') && last && sameTurn && answers >= least && lastAnswers >= least) {
      const now = share(mine.playable, answers)
      const then = share(theirs.playable, lastAnswers)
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
  if (doing('flips') && had >= least && share(lost, had) > settings.holdFlips)
    reasons.push(`${lost} of ${had} titles that had a source last time have none now`)
  for (const type of doing('playable') ? ['movie', 'series'] : []) {
    let ok = 0
    let checked = 0
    for (const [slug, r] of found.results) {
      if (types.get(slug) !== type || r === 'unknown') continue
      checked++
      if (r === 'ok') ok++
    }
    if (checked >= least && share(ok, checked) < settings.minPlayable)
      reasons.push(`only ${ok} of ${checked} ${type === 'movie' ? 'films' : 'series'} checked had a source`)
  }
  return reasons
}

// The titles' results after this run: a source found always counts; "no source" only when the
// guard let it; an unknown result keeps the last one. Titles no longer to be checked (gone from
// the catalogue, not released, Watcher's own) lose theirs, so the apps show them. Each result is
// dated when it was found (found.when), else `at`.
export function merge(known, found, held, checkable, at) {
  const titles = {}
  for (const [slug, r] of Object.entries(known)) if (checkable.has(slug)) titles[slug] = r
  for (const [slug, r] of found.results) {
    const when = found.when?.get(slug) ?? at
    if (r === 'ok') titles[slug] = { ok: true, at: when }
    else if (r === 'none' && !held) titles[slug] = { ok: false, at: when }
  }
  return titles
}

// Results in `ours` and `theirs` together, title by title: the newer wins. For the run and the
// service's checks (sources.js) writing the same file: neither loses what the other found
// meanwhile. `keep` (optional) says which of theirs may come in at all.
export function newest(ours, theirs, keep = () => true) {
  const titles = { ...ours }
  for (const [slug, r] of Object.entries(theirs ?? {})) {
    if (!keep(slug) || !r || typeof r !== 'object') continue
    const mine = titles[slug]
    if (!mine || String(r.at ?? '') > String(mine.at ?? '')) titles[slug] = r
  }
  return titles
}

// ---- the state file ----

// { version: 1, titles, runs, firstPass }. firstPass: when a run first finished asking about
// every released title never checked before (null until then): from then on the daily run checks
// nothing on its own, and titles are checked as the apps are about to show them (sources.js).
export function readState(path) {
  if (!existsSync(path)) return { version: 1, titles: {}, runs: [], firstPass: null }
  const state = JSON.parse(readFileSync(path, 'utf8'))
  if (state?.version !== 1 || typeof state.titles !== 'object' || state.titles === null || Array.isArray(state.titles))
    throw new Error(`${path} isn't a source check file`)
  return {
    version: 1,
    titles: state.titles,
    runs: Array.isArray(state.runs) ? state.runs : [],
    firstPass: typeof state.firstPass === 'string' ? state.firstPass : null,
  }
}

// As MoviePedia's src/state-file.js: the file being replaced goes to a dated backup beside it
// (availability.backup-YYYYMMDD.json, the last 7 kept) when it still parses, and the new one is
// written to a temporary file, flushed and renamed over it. With { daily: true } (the service's
// checks, which write often) the backup is made only when today's isn't there yet.
export function saveState(path, state, now = new Date(), { daily = false } = {}) {
  const dir = dirname(path)
  const stem = basename(path).replace(/\.json$/, '')
  const today = join(dir, `${stem}.backup-${now.toISOString().slice(0, 10).replace(/-/g, '')}.json`)
  if (existsSync(path) && !(daily && existsSync(today))) {
    let good = true
    try {
      JSON.parse(readFileSync(path, 'utf8'))
    } catch {
      good = false
    }
    if (good) {
      const backup = today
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

// The file is written by a run and by the service's checks (sources.js), in two processes (and,
// from daily.sh, two containers): each takes this short lock, reads the file as it is now, puts
// its results in (the newer result for a title wins, newest) and writes it whole, so neither
// overwrites what the other found. The lock is held only while writing, with nothing awaited, so
// a signal can't stop a writer half way (main.js and a run end on SIGTERM between writes). One
// whose process is gone (in this container), or older than WRITE_STALE_MS, was left by a writer
// that died (a run killed past its time, say); a writer waits longer than that before giving up,
// so it always outlasts one left behind.
const WRITE_STALE_MS = 2 * 60 * 1000
const WRITE_WAIT_MS = 3 * 60 * 1000
// A run's own lock (one run at a time) is kept fresh by the run every minute; one in another
// container (the full check runs in its own, daily.sh) counts as left behind once untouched for
// RUN_FRESH_MS, as its process can't be looked for from here. In the same container, its process.
const RUN_BEAT_MS = 60 * 1000
const RUN_FRESH_MS = 5 * 60 * 1000
const RUN_OLDEST_MS = 24 * 60 * 60 * 1000
const HOST = hostname()

// A lock's text: the holder's process id, when, where (the container's host name) and a token of
// its own, so a holder lets go of its own lock only.
const lockText = (now) => `${process.pid} ${new Date(now()).toISOString()} ${HOST} ${randomBytes(6).toString('hex')}\n`

// Who holds a lock, or null when there's none (it went meanwhile).
function holderOf(lock) {
  try {
    const text = readFileSync(lock, 'utf8')
    const [pid, , host = null] = text.trim().split(' ')
    return { text, pid: /^\d+$/.test(pid ?? '') ? Number(pid) : null, host, touched: statSync(lock).mtimeMs }
  } catch (error) {
    if (error.code === 'ENOENT') return null
    throw error
  }
}

// Whether a lock's holder is still at it: in this container (or a lock that doesn't say where),
// by its process, up to `oldest`; elsewhere, by the lock having been touched in the last `fresh`.
function holderAlive(h, fresh, oldest) {
  const age = Date.now() - h.touched
  if (h.pid !== null && (h.host === HOST || h.host === null)) {
    if (h.pid === process.pid) return false
    try {
      process.kill(h.pid, 0)
    } catch (error) {
      if (error.code !== 'EPERM') return false
    }
    return age < oldest
  }
  return age < fresh
}

// Takes over a lock judged left behind: moved aside in one step (two taking over at once can't
// both get it), and if what was moved isn't the lock judged (someone took it meanwhile) it goes
// back, unless yet another is there by then.
function takeOver(lock, judged) {
  const aside = `${lock}.stale-${process.pid}-${randomBytes(4).toString('hex')}`
  try {
    renameSync(lock, aside)
  } catch (error) {
    if (error.code === 'ENOENT') return
    throw error
  }
  let text = null
  try {
    text = readFileSync(aside, 'utf8')
  } catch {
    text = null
  }
  if (text !== judged.text) {
    try {
      linkSync(aside, lock)
    } catch {
      // Another lock is there now: it stands.
    }
  }
  rmSync(aside, { force: true })
}

// Lets go of a lock only while it's still this holder's.
function letGo(lock, mine) {
  try {
    if (readFileSync(lock, 'utf8') === mine) rmSync(lock, { force: true })
  } catch {
    // Gone already.
  }
}

function takeWriteLock(path, now) {
  const lock = `${path}.write-lock`
  const mine = lockText(now)
  for (let tries = 0; tries < 2; tries++) {
    try {
      writeFileSync(lock, mine, { flag: 'wx' })
      return () => letGo(lock, mine)
    } catch (error) {
      if (error.code !== 'EEXIST') throw error
      const holder = holderOf(lock)
      if (holder && holderAlive(holder, WRITE_STALE_MS, WRITE_STALE_MS)) return null
      if (holder) takeOver(lock, holder)
    }
  }
  return null
}

// Reads the file, gives it to `change` (which returns the state to write) and writes it, under
// the write lock. A file that doesn't read is replaced from `fallback` (the state this writer
// read last), never from nothing. Returns what was written.
export async function writeResults(path, change, { now = Date.now, fallback = null, daily = false, sleep = (ms) => new Promise((r) => setTimeout(r, ms)) } = {}) {
  const started = Date.now()
  for (;;) {
    const release = takeWriteLock(path, now)
    if (release) {
      try {
        let current
        try {
          current = readState(path)
        } catch (error) {
          if (!fallback) throw error
          current = fallback
        }
        const next = change(current)
        saveState(path, next, new Date(now()), { daily })
        return next
      } finally {
        release()
      }
    }
    if (Date.now() - started > WRITE_WAIT_MS) throw new Error(`${path} is being written by something else`)
    await sleep(100)
  }
}

// Whether a run (this file's or `node src/availability.js`, here or in its own container) is
// going now, by its lock.
export function runGoing(path) {
  try {
    const holder = holderOf(`${path}.lock`)
    return holder !== null && holderAlive(holder, RUN_FRESH_MS, RUN_OLDEST_MS)
  } catch {
    return false
  }
}

// One check at a time, whoever starts it and wherever: a lock file beside the state (see
// holderAlive), kept fresh while the run goes (keep). One left by a check that died is taken over.
// Null when another check holds it.
function takeLock(path, now) {
  const lock = `${path}.lock`
  const mine = lockText(now)
  for (let tries = 0; tries < 4; tries++) {
    try {
      writeFileSync(lock, mine, { flag: 'wx' })
      return {
        release: () => letGo(lock, mine),
        keep: () => {
          try {
            if (readFileSync(lock, 'utf8') !== mine) return
            const t = new Date()
            utimesSync(lock, t, t)
          } catch {
            // Gone: nothing to keep fresh.
          }
        },
      }
    } catch (error) {
      if (error.code !== 'EEXIST') throw error
      // Let go of between the two steps: tried again.
      const holder = holderOf(lock)
      if (!holder) continue
      if (holderAlive(holder, RUN_FRESH_MS, RUN_OLDEST_MS)) return null
      takeOver(lock, holder)
    }
  }
  return null
}

// ---- a run ----

// The service's asks of add-on hosts for viewers (addons.js notes them there), read again at
// most once a second: host -> when (ms).
const VIEWER_ASKS = '.addon-asks.json'
function viewerAsks(path) {
  let read = -Infinity
  let asks = {}
  return (host) => {
    if (Date.now() - read >= 1000) {
      read = Date.now()
      try {
        asks = JSON.parse(readFileSync(path, 'utf8')) ?? {}
      } catch {
        asks = {}
      }
    }
    return asks[host] ?? null
  }
}

// `signals` (when run as a program): SIGTERM, SIGINT or SIGHUP end it at once, its lock let go
// and its unpacked catalogue removed, with nothing written; daily.sh's time limit and `docker
// stop` send SIGTERM.
export async function runCheck(env = process.env, { net, now = Date.now, sleep, log = console.log, signals = false } = {}) {
  const dbPath = env.WATCHER_DB ?? '/data/watcher-server.db'
  const work = dirname(dbPath)
  const statePath = env.WATCHER_AVAILABILITY ?? join(work, 'availability.json')
  const catalogue = env.WATCHER_CATALOGUE ?? '/data/catalogue'
  const settings = settingsFrom(env)
  let lock
  try {
    lock = takeLock(statePath, now)
  } catch (error) {
    log(`The source check's lock couldn't be taken: ${error?.message}`)
    return 1
  }
  if (!lock) {
    log('Another source check is running; this one stopped.')
    return 75
  }
  const beat = setInterval(lock.keep, RUN_BEAT_MS)
  beat.unref()
  const stop = (signal) => {
    log(`The source check was stopped (${signal}) before the end: nothing was written, the last results stay.`)
    clearInterval(beat)
    rmSync(join(work, UNPACKED), { force: true })
    lock.release()
    process.exit(signal === 'SIGINT' ? 130 : 143)
  }
  const SIGNALS = ['SIGTERM', 'SIGINT', 'SIGHUP']
  if (signals) for (const signal of SIGNALS) process.on(signal, stop)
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
    const addons = (await readAddons(store)).filter(
      (a) => a.enabled && (supports(a.manifest, 'stream', 'movie', 'tt1') || supports(a.manifest, 'stream', 'series', 'tt1'))
    )
    const plan = await readCatalogue(catalogue, work, today, settings.maxSeasons)
    const checkable = new Set(plan.titles.map((t) => t.slug))
    const types = new Map(plan.titles.map((t) => [t.slug, t.type]))
    const ordered = inOrder(plan.titles, state.titles)
    const unchecked = plan.titles.filter((t) => !state.titles[t.slug]).length
    log(`Source check: ${plan.titles.length} released titles in catalogue ${plan.version ?? '?'} (${unchecked} never checked); left out: ${plan.skipped.unreleased} not released yet, ${plan.skipped.own} Watcher's own, ${plan.skipped.noId + plan.skipped.unreadable} with no IMDb id or unreadable`)
    log(`  ${addons.length} shared add-on(s) with streams: ${addons.map((a) => `${addonName(a)} (${hostOf(a.url)})`).join(', ') || 'none'}; ${settings.perHost} at a time per host, ${settings.gapMs} ms apart at least (doubled on a 429 or 503), waiting while a viewer has just asked one; ${settings.minutes} minutes at most`)

    let found = { results: new Map(), addons: [], left: ordered.length, ok: 0, none: 0, unknown: 0 }
    let reasons = []
    if (!addons.length) reasons.push('no shared add-on offers streams, so nothing was checked')
    else {
      found = await checkTitles(ordered, {
        addons,
        net,
        store,
        history: state.runs,
        settings,
        now,
        sleep,
        log,
        users: viewerAsks(join(work, VIEWER_ASKS)),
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
    const ours = merge(state.titles, found, held, checkable, new Date(now()).toISOString())
    // Never checked before this run, and not reached by it (they go first, so none once it got
    // past them all).
    const uncheckedLeft = Math.max(0, unchecked - (ordered.length - found.left))
    const run = {
      kind: 'full',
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
      stalled: Boolean(found.stalled),
      held,
      reasons,
      unchecked,
      uncheckedLeft,
      settings,
      addons: found.addons,
    }
    // Written with what the service's checks found meanwhile (newer results win).
    const written = await writeResults(
      statePath,
      (current) => {
        const titles = newest(ours, current.titles, (slug) => checkable.has(slug))
        run.marked = Object.values(titles).filter((r) => r.ok === false).length
        run.known = Object.keys(titles).length
        const firstPass = current.firstPass ?? state.firstPass ?? (uncheckedLeft === 0 && addons.length && !held ? run.finished : null)
        return { version: 1, titles, runs: [...current.runs, run].slice(-RUNS_KEPT), firstPass }
      },
      { now, fallback: state, sleep }
    )
    const marked = run.marked
    log(`Checked ${run.checked} titles: ${run.playable} with a source, ${run.none} without, ${run.unknown} unknown (kept as they were); ${run.left} not reached (kept as they were)`)
    for (const a of found.addons) {
      const turn = a.rank === null ? 'not asked' : `turn ${a.rank + 1}`
      const why = (a.skipped ? `; skipped: ${a.skipped} (${a.skips} asks saved)` : '') + (a.benched ? `; benched: ${a.benched} (${a.benchSkips} asks not made, unknown)` : '')
      log(`  ${a.name} (${turn}): ${a.asked} asks, ${a.requests} requests, ${a.answered} answers (${a.playable} with a source), ${a.cached} from the cache, ${a.errors} errors, ${a.busy} busy, at most ${a.peak} at once, ${(a.gap / 1000).toFixed(2)} s apart at the end; ${a.given} titles its own, ${a.stolen} taken from a congested host, ${a.deferred} asks put off while it was congested${why}`)
    }
    if (found.stalled) log('WARNING: the check stopped early: no title finished in 10 minutes (see the "in flight" lines above)')
    for (const r of reasons) log(`WARNING: ${r}`)
    if (held) log('So no title was marked "no source" this time; the last results stay.')
    log(`Now ${marked} titles marked "no source" of ${run.known} with a result (${statePath})`)
    if (written.firstPass && !state.firstPass)
      log(`Every released title has been checked once (${written.firstPass}): from now on titles are checked as the apps are about to show them`)
    return 0
  } catch (error) {
    log(`The source check failed: ${error?.stack ?? error}`)
    return 1
  } finally {
    if (signals) for (const signal of SIGNALS) process.off(signal, stop)
    clearInterval(beat)
    db?.close()
    lock.release()
  }
}

if (process.argv[1]?.endsWith('availability.js')) {
  process.exitCode = await runCheck(process.env, { signals: true })
}
