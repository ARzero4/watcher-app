// Titles checked for a source as the apps are about to show them (POST /v1/sources/check), in
// place of a daily check of every title once the first full pass (availability.js) is done. An
// app sends the slugs of titles coming into view (shelves, search, lists, person and franchise
// pages, More like this, the hero), and of titles a list would have offered but that are hidden
// for having no source, so one that has gained a source comes back. Each slug is answered with
// what's known ({ ok, at }; ok null: not known yet), and one never checked, or checked too long
// ago, is queued here:
//   a title with a source is checked again once its result is FRESH.ok (14 days) old, one with
//   none once it's FRESH.none (3 days) old, one never checked at once. Titles not to be checked
//   (not released, Watcher's own, not in the catalogue) are answered { skip: true }, and a result
//   kept for one from before is removed, so the apps show it (hidden.js leaves them out anyway).
// The queue asks the shared add-ons exactly as availability.js does (its checkTitles: the same
// rule, any stream offered counts; titles spread over the add-ons, each asked first of one and of
// the others only if it offers nothing; those found dead skipped; 429 and Retry-After), BATCH
// titles at a time, one batch after another, but more gently than a run: one request at a time
// per host, at least 1.5 s apart (doubled on a 429 or 503), and never while a viewer has just
// asked that host. An error, a timeout or a busy add-on
// leaves a title unknown: it isn't marked, and isn't asked about again for RETRY_UNKNOWN_MS. So
// does a title no add-on was asked about at all (each skipped, or none serving it).
// "No source" is marked only on a second look: a title found with none (that wasn't marked so
// already) is looked at again CONFIRM_MS later (confirmDue, each minute from main.js, and with
// each request), and marked only if it has none then too; one empty answer, from an add-on still
// searching or failing for a while, hides nothing. One not looked at again within CONFIRM_KEPT_MS
// starts over. And "no source" is marked (or a second look started) only when the last WINDOW_MS
// of checks have at least WINDOW_SAMPLE titles answered, one or more of them with a source: in a
// quiet half hour the guard below can't judge, and add-ons that all answer "nothing" for every
// title (a debrid service down, the VPS quietly refused) must not hide titles one by one. Those
// titles stay as they were and are asked about again later; quiet batches aren't a held guard
// (the day's run counts them as `quiet`).
// The guard is availability.js's, judged twice: over the batches of the last WINDOW_MS (at most
// WINDOW of them, so a failure isn't diluted by good batches from long ago), and over each batch
// on its own for what a few titles can show (an add-on failing, titles that had a source losing
// it; BATCH_SAMPLE titles or asks at least). While it holds (an add-on failing a lot, its share
// with a source fallen, titles losing their source, almost none with one), "no source" isn't
// marked, nor a second look started.
// Results are known at once in memory (results.js, shared with hidden.js, which so tells the apps
// within seconds) and go into availability.json shortly after, a few batches in one write, in a
// worker thread through availability.js's writeResults (a short lock, the file read again and the
// newer result for each title kept), so a run and the queue never overwrite each other and the
// API is never held up; build-db.mjs reads the file as before. Each day's checks are kept as a run
// of kind 'queue' in the file's runs (counts, add-ons, the guard's reasons), which the next asking
// order learns from.
// Add-ons found dead for the day (nothing in AVAILABILITY_DEAD_AFTER answers, nor last run) are
// judged only on titles not already marked "no source": looking again at those, which by then
// have none, says nothing of an add-on.
import { join } from 'node:path'

import { lastViewerAsk, readAddons, supports } from './addons.js'
import { checkTitles, guard, hostLimiter, pastOf, runGoing, settingsFrom } from './availability.js'
import { resultsState } from './results.js'
import { servedCatalogue } from './served.js'

const DAY_MS = 24 * 60 * 60 * 1000
export const FRESH = { ok: 14 * DAY_MS, none: 3 * DAY_MS }
// Slugs one request may ask about.
export const MOST_SLUGS = 50
export const SLUG = /^[a-z0-9][a-z0-9-]{0,150}$/
const QUEUE_MOST = 2000
const BATCH = 20
const BATCH_MINUTES = 5
export const RETRY_UNKNOWN_MS = 30 * 60 * 1000
const WINDOW = 10
export const WINDOW_MS = 30 * 60 * 1000
const BATCH_SAMPLE = 10
// The least titles answered (with a source or none) over the last WINDOW_MS for "no source" to be
// marked, one or more of them with a source.
export const WINDOW_SAMPLE = 20
export const CONFIRM_MS = 10 * 60 * 1000
const CONFIRM_KEPT_MS = 6 * 60 * 60 * 1000
// Skipped titles whose kept result goes (sources.check): not released, Watcher's own, gone.
const NOT_CHECKED = new Set(['unreleased', 'own', 'unknown'])

export function sourceChecks({ config, store, db, torrents = null, net, clock = Date.now, env = process.env, log = console.log, ask, sleep, served = null, results = null }) {
  const file = config.availability ?? join(config.work ?? '.', 'availability.json')
  const settings = settingsFrom(env)
  const shown = served ?? servedCatalogue({ config, maxSeasons: settings.maxSeasons, clock, log })
  // Gentler than a run: one request at a time per host (SOURCES_PER_HOST), at least 1.5 s apart
  // (SOURCES_GAP_MS; doubled on a 429 or 503, up to 10 s), never while a viewer has just asked
  // that host. These are the add-ons viewers use through the service: the checks must never get
  // the VPS limited or blocked.
  const perHost = Math.max(1, Math.min(8, Math.round(Number(env.SOURCES_PER_HOST) || 1)))
  const gapGiven = Number(env.SOURCES_GAP_MS)
  const gap = env.SOURCES_GAP_MS !== undefined && env.SOURCES_GAP_MS !== '' && Number.isFinite(gapGiven) ? Math.max(0, Math.min(10000, gapGiven)) : Math.max(1500, settings.gapMs)
  const limiter = hostLimiter(perHost, { now: clock, sleep, gap, users: lastViewerAsk })
  // Beside a run: one request per host, as far apart.
  const besideRun = hostLimiter(1, { now: clock, sleep, gap, users: lastViewerAsk })

  // ---- the results, in memory, the file read again only when something else wrote it ----
  const book = results ?? resultsState({ file, clock, log })
  const current = () => book.current()

  // ---- the catalogue being served (served.js) ----
  const catalogue = async () => (await shown.current())?.titles ?? null

  // ---- the queue ----
  const queue = new Map()
  const working = new Set()
  const tried = new Map()
  // Titles found with no source once, waiting for the second look: slug -> { title, first }.
  const pending = new Map()
  let pumping = null
  // The last WINDOW batches, for the guard; and today's counts, kept as a run.
  const recent = []
  let day = null

  function enqueue(title) {
    if (queue.has(title.slug) || working.has(title.slug)) return true
    const last = tried.get(title.slug)
    if (last !== undefined && clock() - last < RETRY_UNKNOWN_MS) return false
    if (queue.size >= QUEUE_MOST) return false
    queue.set(title.slug, title)
    return true
  }

  async function check(slugs) {
    const titles = await catalogue()
    // Read after the wait, with nothing awaited from here on: what's known, queued and being
    // checked all agree, so two apps asking at once start one check.
    const known = current().titles
    const today = new Date(clock()).toISOString().slice(0, 10)
    const out = {}
    const gone = []
    confirmDue({ start: false })
    for (const slug of slugs) {
      const r = known[slug]
      const answer = { ok: typeof r?.ok === 'boolean' ? r.ok : null, at: typeof r?.at === 'string' ? r.at : null }
      if (!titles) {
        out[slug] = answer
        continue
      }
      let found
      try {
        found = titles.one(slug, today)
      } catch {
        found = { skipped: 'unreadable' }
      }
      if (!found.title) {
        if (r && NOT_CHECKED.has(found.skipped)) gone.push(slug)
        pending.delete(slug)
        out[slug] = { ok: null, at: null, skip: true }
        continue
      }
      if (pending.has(slug) || queue.has(slug) || working.has(slug)) {
        // Being looked at again: answered as known, and said to be under way.
        answer.queued = true
        out[slug] = answer
        continue
      }
      const age = answer.at ? clock() - Date.parse(answer.at) : Infinity
      const stale = answer.ok === null || !(age <= (answer.ok ? FRESH.ok : FRESH.none))
      if (stale && enqueue(found.title)) answer.queued = true
      out[slug] = answer
    }
    if (gone.length) forget(gone)
    if (queue.size) pump()
    return { titles: out }
  }

  // Results kept for titles no longer to be checked (not released any more, Watcher's own now,
  // gone from the catalogue) go, so nothing keeps hiding them: at once in memory (hidden.js is
  // told), in the file with the next write.
  function forget(slugs) {
    book.apply(slugs.map((slug) => [slug, null]))
    log(`sources: ${slugs.length} title(s) no longer to be checked lost their kept result (${slugs.slice(0, 5).join(', ')}${slugs.length > 5 ? ', ...' : ''})`)
  }

  // Titles due their second look go into the queue; those left too long start over.
  function confirmDue({ start = true } = {}) {
    const t = clock()
    for (const [slug, p] of pending) {
      if (t - p.first >= CONFIRM_KEPT_MS) pending.delete(slug)
      else if (t - p.first >= CONFIRM_MS && !queue.has(slug) && !working.has(slug)) enqueue(p.title)
    }
    if (start && queue.size) pump()
  }

  function pump() {
    pumping ??= (async () => {
      try {
        while (queue.size) {
          const batch = [...queue.values()].slice(0, BATCH)
          for (const t of batch) {
            queue.delete(t.slug)
            working.add(t.slug)
          }
          try {
            await checkBatch(batch)
          } catch (error) {
            log(`sources: a batch failed (${error?.message})`)
            for (const t of batch) tried.set(t.slug, clock())
          } finally {
            for (const t of batch) working.delete(t.slug)
          }
        }
      } finally {
        pumping = null
        // Old unknowns forgotten, so the map doesn't grow for ever.
        for (const [slug, at] of tried) if (clock() - at >= RETRY_UNKNOWN_MS) tried.delete(slug)
      }
    })()
    return pumping
  }

  // Add-ons found dead today (nothing in deadAfter answers, nor in the last run they answered
  // in): not asked again today. Only answers about titles not already marked "no source" count
  // (newAnswers): those have none by then whichever add-on is asked.
  function dead(runs) {
    const skip = new Map()
    if (!day || settings.deadAfter <= 0) return skip
    for (const a of day.addons.values()) {
      const answers = a.newAnswers ?? a.answered + a.cached
      if (a.playable === 0 && answers >= settings.deadAfter && !pastOf(a.key, runs).found)
        skip.set(a.key, `no source in ${answers} answers today, nor last run`)
    }
    return skip
  }

  async function checkBatch(batch) {
    const before = current()
    const addons = (await readAddons(store)).filter(
      (a) => a.enabled && (supports(a.manifest, 'stream', 'movie', 'tt1') || supports(a.manifest, 'stream', 'series', 'tt1'))
    )
    if (!addons.length) {
      for (const t of batch) tried.set(t.slug, clock())
      return
    }
    const going = runGoing(file)
    const found = await checkTitles(batch, {
      addons,
      net,
      store,
      history: before.runs,
      settings: { ...settings, perHost: going ? 1 : perHost, gapMs: gap },
      now: clock,
      sleep,
      deadline: clock() + BATCH_MINUTES * 60 * 1000,
      limiter: going ? besideRun : limiter,
      skip: dead(before.runs),
      // Looked at again, already marked "no source": not counted towards an add-on being dead.
      uncounted: new Set(batch.filter((t) => before.titles[t.slug]?.ok === false).map((t) => t.slug)),
      ask,
    })
    // The guard: over this batch on its own, and the recent batches with it.
    const types = new Map(batch.map((t) => [t.slug, t.type]))
    const known = Object.fromEntries(batch.map((t) => [t.slug, before.titles[t.slug]]).filter(([, r]) => r))
    recent.push({ found, types, known, at: clock() })
    while (recent.length > WINDOW || (recent.length && clock() - recent[0].at > WINDOW_MS)) recent.shift()
    const last = before.runs.at(-1)
    const reasons = [
      ...guard(windowOf([recent.at(-1)]), last, known, types, settings, { sample: BATCH_SAMPLE, only: ['errors', 'flips'] }).map((r) => `this batch: ${r}`),
      ...guard(windowOf(recent), last, Object.assign({}, ...recent.map((b) => b.known)), new Map(recent.flatMap((b) => [...b.types])), settings),
    ]
    const held = reasons.length > 0
    if (held) log(`sources: "no source" not marked for now: ${reasons.join('; ')}`)
    // Too few answers lately to judge: not held, but nothing marked "no source" either.
    let answered = 0
    let withSource = 0
    for (const r of windowOf(recent).results.values()) {
      if (r === 'unknown') continue
      answered++
      if (r === 'ok') withSource++
    }
    const quiet = !held && (answered < WINDOW_SAMPLE || withSource === 0)
    if (quiet && found.none > 0)
      log(`sources: "no source" not marked for now: ${answered} titles answered in the last ${WINDOW_MS / 60000} minutes, ${withSource} with a source (at least ${WINDOW_SAMPLE}, and one with a source, are needed)`)
    const marking = !held && !quiet
    const results = {}
    let waiting = 0
    for (const t of batch) {
      const r = found.results.get(t.slug)
      const at = found.when.get(t.slug)
      if (r === 'ok') {
        results[t.slug] = { ok: true, at }
        pending.delete(t.slug)
      } else if (r === 'none' && marking) {
        const first = pending.get(t.slug)?.first
        if (before.titles[t.slug]?.ok === false || (first !== undefined && clock() - first >= CONFIRM_MS)) {
          results[t.slug] = { ok: false, at }
          pending.delete(t.slug)
        } else {
          // The first look: looked at again later.
          if (first === undefined && pending.size < QUEUE_MOST) pending.set(t.slug, { title: t, first: clock() })
          waiting++
        }
      } else tried.set(t.slug, clock())
    }
    const finished = tally(found, held, reasons, waiting, quiet)
    // Known at once (the apps hear of titles hidden or back within seconds, hidden.js), written
    // shortly, off this thread (results.js).
    book.apply(Object.entries(results), finished ? [finished] : [])
    const n = Object.values(results)
    log(`sources: checked ${batch.length}: ${n.filter((r) => r.ok).length} with a source, ${n.filter((r) => !r.ok).length} without, ${waiting} to look at again, ${batch.length - n.length - waiting} unknown${going ? ' (beside a run)' : ''}`)
  }

  // Today's counts, with this batch's; the day before's, once a new day starts, as a run to keep.
  // A "no source" waiting for its second look counts as unknown until then, as does one in a
  // batch held or too quiet to judge.
  function tally(found, held, reasons, waiting = 0, quiet = false) {
    const now = new Date(clock()).toISOString()
    let done = null
    if (day && day.started.slice(0, 10) !== now.slice(0, 10)) {
      done = {
        kind: 'queue',
        started: day.started,
        finished: day.finished,
        titles: day.checked,
        checked: day.checked,
        playable: day.ok,
        none: day.none,
        unknown: day.unknown,
        left: 0,
        held: day.held > 0,
        reasons: day.reasons,
        quiet: day.quiet,
        settings: { ...settings, perHost, gapMs: gap },
        addons: [...day.addons.values()],
      }
      day = null
    }
    day ??= { started: now, finished: now, checked: 0, ok: 0, none: 0, unknown: 0, held: 0, quiet: 0, reasons: [], addons: new Map() }
    day.finished = now
    day.checked += found.results.size
    day.ok += found.ok
    const off = held || quiet
    day.none += off ? 0 : found.none - waiting
    day.unknown += found.unknown + (off ? found.none : waiting)
    if (held) {
      day.held++
      day.reasons = reasons
    } else if (quiet && found.none > 0) day.quiet++
    for (const a of found.addons) {
      const sum = day.addons.get(a.key)
      if (!sum) day.addons.set(a.key, { ...a })
      else {
        for (const k of ['skips', 'asked', 'requests', 'answered', 'playable', 'errors', 'busy', 'cached', 'given', 'firstAnswers', 'firstPlayable', 'stolen', 'deferred', 'newAnswers', 'newPlayable']) sum[k] = (sum[k] ?? 0) + (a[k] ?? 0)
        sum.gap = a.gap
      }
    }
    return done
  }

  return {
    check,
    confirmDue,
    // For tests: done once the queue is empty and its results written.
    idle: async () => {
      while (pumping) await pumping
      await book.flush()
    },
    queued: () => queue.size + working.size,
    // How gently it asks: requests in flight per host, and the least ms between two to a host.
    limits: () => ({ perHost, gap }),
    waiting: () => pending.size,
    close() {
      if (!served) shown.close()
      if (!results) book.close()
    },
  }
}

// The batches' results and add-on counts as one, for the guard: the add-ons in their latest turn.
function windowOf(batches) {
  const results = new Map()
  const addons = new Map()
  for (const { found } of batches) {
    for (const [slug, r] of found.results) results.set(slug, r)
    for (const a of found.addons) {
      const sum = addons.get(a.key)
      if (!sum) addons.set(a.key, { ...a })
      else {
        for (const k of ['asked', 'answered', 'playable', 'errors', 'cached', 'firstAnswers', 'firstPlayable']) sum[k] = (sum[k] ?? 0) + (a[k] ?? 0)
        sum.rank = a.rank
      }
    }
  }
  return { results, addons: [...addons.values()] }
}
