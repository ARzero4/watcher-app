// Titles the apps leave out because they have nothing to play, told to the apps at once rather
// than with the next daily catalogue. Two sources, put together:
//
//   the source check (availability.js, and the checks of titles the apps are about to show,
//   sources.js): released titles last found with no source, from its results (results.js, shared
//   with sources.js, /data/availability.json) as tool/build-db.mjs reads them for the catalogue's
//   `unplayable` page: only results marked { ok: false } (a run the guard held marks none). The
//   service's own checks are told here in memory the moment they're found; the file is looked at
//   every 30 seconds for what a run wrote, so a run's results reach the apps within a minute of it
//   finishing. A file that doesn't parse leaves the last good list in place (or, at a start, its
//   newest dated backup). As build-db.mjs does, a title the check can't check again is left out:
//   one not in the catalogue being served, one that comes with Watcher (its own copy plays), and
//   one whose release date is still to come. What the catalogue says of each marked title is read
//   a few hundred at a time when a new catalogue is opened, between requests.
//
//   the admin (admin.js, the VPS Dashboard): "Hide (no source)" for a title the check hasn't
//   caught, and "Show anyway" for one it marked wrongly. Kept in hidden_titles.
//
// The apps get the result (GET /v1/hidden): { version, slugs, shown, checked }. slugs are hidden
// (the check's, plus the admin's, less those shown anyway); shown are the admin's "Show anyway",
// which win over the catalogue's own page too; checked says the check's results are in slugs, so
// the apps use slugs in place of the catalogue's page rather than beside it. Until the served
// catalogue is open (a start) the check's titles can't be told apart, so they're left out and
// checked is false: the apps keep to their catalogue's page. At a start, the list last served
// before (kept in .hidden-served.json beside the database) is served meanwhile, for up to
// BOOT_MS, so a restart changes nothing the apps see and they fetch nothing again.
// version changes with any of it, and goes down every live stream (together.js) as a `hidden`
// event, only the version (the apps fetch the list, with its tag): at once for the admin's
// changes, and for the check's at most every PUSH_MS, so a run of checks is one fetch. Hidden
// titles behave as the catalogue's `unplayable` ones: left out wherever titles are offered, kept
// in My list, Continue watching, history and downloads.
import { createHash } from 'node:crypto'
import { readFileSync, renameSync, writeFileSync } from 'node:fs'
import { basename, join } from 'node:path'

import { AccountError } from './accounts.js'
import { plainName } from './requests.js'
import { resultsState } from './results.js'
import { servedCatalogue } from './served.js'

export const CHECK_EVERY_MS = 30 * 1000
export const PUSH_MS = 10 * 1000
export const BOOT_MS = 10 * 60 * 1000
const FACTS_AT_ONCE = 250
const SERVED_FILE = '.hidden-served.json'
const SLUG = /^[a-z0-9][a-z0-9-]{0,150}$/
const REASON = 200
const BY = 60
const FOUND = 20
const PAGE = 50
const KINDS = ['movie', 'series', 'anime']
const DAY = /^\d{4}-\d{2}-\d{2}$/

const bad = (message) => new AccountError(400, 'BAD_REQUEST', message)
const iso = (ms) => (ms ? new Date(ms).toISOString() : null)
const text = (value, most) =>
  typeof value === 'string' ? value.replace(/[\u0000-\u001f\u007f]+/g, ' ').trim().slice(0, most) : ''
const isList = (v) => Array.isArray(v) && v.every((s) => typeof s === 'string' && SLUG.test(s))

// The check's "no source" titles from its results.
export function checkOf(state, from) {
  const slugs = new Set()
  const at = new Map()
  for (const [slug, result] of Object.entries(state.titles)) {
    if (result?.ok === false && SLUG.test(slug)) {
      slugs.add(slug)
      at.set(slug, result.at ?? null)
    }
  }
  const last = state.runs.at(-1)
  return {
    slugs,
    at,
    run: last ? { finished: last.finished ?? null, held: last.held === true, reasons: Array.isArray(last.reasons) ? last.reasons : [] } : null,
    from,
  }
}

export function hiddenTitles({ db, config, clock = Date.now, live = null, log = console.log, catalogue = null, results = null }) {
  const file = config.availability ?? join(config.work ?? '.', 'availability.json')
  const keptAt = join(config.work ?? '.', SERVED_FILE)
  // The catalogue being served (served.js), shared with sources.js.
  const onDisk = catalogue ?? servedCatalogue({ config, clock, log })
  // The source check's results (results.js), shared with sources.js.
  const known = results ?? resultsState({ file, clock, log })
  // The check's list: null until its results have been read (or found).
  let check = null
  let version = null
  let served = null
  let today = null
  // What the served catalogue says of each title the check marked (play, released), for the
  // version it was read from; null until a catalogue has been open and read.
  let facts = null
  let preparing = null
  let looking = null
  let again = false
  // The list served before the last restart, served until the catalogue is open, for BOOT_MS.
  let boot = readBoot()
  const bootUntil = clock() + BOOT_MS
  // The version the apps were last told of, and a push waiting.
  let told = null
  let pushTimer = null
  let kept = boot?.version ?? null

  const rows = () => db.prepare('SELECT * FROM hidden_titles ORDER BY added_at DESC').all()
  const record = (type, detail) =>
    db
      .prepare('INSERT INTO activity (at, type, person_id, username, detail) VALUES (?,?,NULL,NULL,?)')
      .run(clock(), type, detail)

  function readBoot() {
    try {
      const b = JSON.parse(readFileSync(keptAt, 'utf8'))
      if (typeof b?.version === 'string' && isList(b.slugs) && isList(b.shown) && b.checked === true)
        return { version: b.version, slugs: b.slugs, shown: b.shown, checked: true }
    } catch {
      // None kept, or unreadable: worked out once the catalogue is open.
    }
    return null
  }
  function keep(list) {
    if (kept === list.version) return
    kept = list.version
    try {
      writeFileSync(`${keptAt}.tmp`, JSON.stringify(list))
      renameSync(`${keptAt}.tmp`, keptAt)
    } catch (error) {
      log(`hidden: the list served couldn't be kept for a restart (${error?.message})`)
    }
  }

  const factsOf = (reader, slug) => {
    try {
      return reader.titles.facts(slug)
    } catch {
      return { play: false, released: null }
    }
  }
  // Whether a title the check marked is one it can check again, as build-db.mjs's `unplayable`
  // page has it: in the catalogue served, not Watcher's own, and out. Only once facts are read.
  function checkable(slug) {
    if (!facts.bySlug.has(slug)) {
      const reader = onDisk.now()
      if (!reader) return false
      facts.bySlug.set(slug, factsOf(reader, slug))
    }
    const f = facts.bySlug.get(slug)
    if (!f || f.play) return false
    return !(typeof f.released === 'string' && DAY.test(f.released) && f.released > today)
  }

  // A new catalogue open: what it says of every marked title, a few hundred at a time between
  // requests, then what the apps get worked out again. Until then the last catalogue's stand.
  function prepare(reader) {
    const next = { version: reader.version, bySlug: new Map() }
    const run = (async () => {
      const slugs = [...(check?.slugs ?? [])]
      for (let i = 0; i < slugs.length; i++) {
        if (onDisk.now() !== reader) return
        next.bySlug.set(slugs[i], factsOf(reader, slugs[i]))
        if (i % FACTS_AT_ONCE === FACTS_AT_ONCE - 1) await new Promise((r) => setImmediate(r))
      }
      if (onDisk.now() !== reader) return
      facts = next
      settle()
    })()
      .catch((error) => log(`hidden: the served catalogue's titles not read (${error?.message})`))
      .finally(() => {
        if (preparing === run) preparing = null
      })
    preparing = run
    return run
  }

  // Tells every app of a new version: at once, or at most every PUSH_MS.
  function announce(now) {
    if (told === null) {
      told = version
      return
    }
    const go = () => {
      clearTimeout(pushTimer)
      pushTimer = null
      if (version !== told) {
        told = version
        live?.everyone('hidden', { version })
      }
    }
    if (now) return go()
    if (!pushTimer) {
      pushTimer = setTimeout(go, PUSH_MS)
      pushTimer.unref?.()
    }
  }

  // Works out what the apps get, and tells them when it changed: at once (`now`, the admin's
  // changes) or with the next push.
  function settle({ now = false } = {}) {
    today = new Date(clock()).toISOString().slice(0, 10)
    const ready = facts !== null
    if (!ready && boot && clock() < bootUntil) {
      served = boot
    } else {
      boot = null
      const admin = rows()
      const shown = admin.filter((r) => r.mode === 'show').map((r) => r.slug).sort()
      const away = new Set(shown)
      const fromCheck = ready ? [...(check?.slugs ?? [])].filter(checkable) : []
      const slugs = [...new Set([...fromCheck, ...admin.filter((r) => r.mode === 'hide').map((r) => r.slug)])]
        .filter((slug) => !away.has(slug))
        .sort()
      const checked = ready && check !== null
      const next = createHash('sha256')
        .update(JSON.stringify([slugs, shown, checked]))
        .digest('hex')
        .slice(0, 16)
      served = { version: next, slugs, shown, checked }
      if (checked) keep(served)
    }
    if (served.version !== version) {
      version = served.version
      announce(now)
    }
    return served
  }

  // The check's results as known now, whole (a start, or a run wrote them) or a few at a time
  // (the service's own checks, in memory).
  known.listen((kind, entries) => {
    if (kind === 'replaced') {
      const before = check
      check = checkOf(known.now(), known.from())
      if (before?.from !== check.from || !before)
        log(`hidden: source check list read from ${check.from}: ${check.slugs.size} titles with no source`)
    } else if (kind === 'changed') {
      check ??= checkOf(known.now(), known.from() ?? file)
      for (const [slug, r] of entries) {
        if (r?.ok === false && SLUG.test(slug)) {
          check.slugs.add(slug)
          check.at.set(slug, r.at ?? null)
        } else {
          check.slugs.delete(slug)
          check.at.delete(slug)
        }
      }
      const last = known.now().runs.at(-1)
      if (last) check.run = { finished: last.finished ?? null, held: last.held === true, reasons: Array.isArray(last.reasons) ? last.reasons : [] }
    } else return
    settle()
  })
  if (known.known()) check = checkOf(known.now(), known.from())

  // Reads the check's file again if something else wrote it. A file that can't be read keeps the
  // last good list; with none yet (a start), its newest dated backup that reads is used. True
  // when what the apps get changed. Never throws: it runs on a timer. { force: true } reads it
  // whatever its time and size say.
  function refreshCheck({ force = false } = {}) {
    look()
    try {
      const was = version
      known.refresh({ force })
      // A new day: titles whose release date has come are hidden now if marked.
      if (version === was && today !== new Date(clock()).toISOString().slice(0, 10)) settle()
      // The list kept from before a restart, past its time.
      if (boot && clock() >= bootUntil) settle()
      return version !== was
    } catch (error) {
      log(`hidden: source check list not read (${error?.message})`)
      return false
    }
  }

  // The served catalogue, looked at again (only its note's version is read unless it changed);
  // once a new one is open, its titles are read and what the apps get worked out again. In the
  // background, one look at a time.
  function look() {
    if (looking) {
      // Asked while a look is going, which may have read the note before it changed: once more.
      again = true
      return looking
    }
    looking = (async () => {
      do {
        again = false
        await onDisk.current().catch((error) => log(`hidden: the served catalogue not read (${error?.message})`))
      } while (again)
    })().finally(() => {
      looking = null
    })
    return looking
  }
  onDisk.onChange((reader) => prepare(reader))
  // Shared with sources.js, it may be open already.
  if (onDisk.now()) prepare(onDisk.now())

  // ---- the catalogue's titles by name, for the admin to pick from ----

  let names = null
  async function catalogueTitles() {
    const reader = await onDisk.current().catch(() => null)
    if (!reader) return names?.list ?? []
    if (names?.version === reader.version) return names.list
    try {
      const list = reader.db
        .prepare('SELECT at, slug, title, year, type, episodes FROM titles ORDER BY at')
        .all()
        .map((r) => ({
          slug: r.slug,
          name: r.title,
          year: r.year ?? null,
          kind: KINDS[r.type] ?? (r.episodes === null ? 'movie' : 'series'),
          plain: plainName(r.title),
        }))
      names = { version: reader.version, list, bySlug: new Map(list.map((t) => [t.slug, t])) }
      return list
    } catch (error) {
      log(`hidden: catalogue titles unreadable (${error?.message})`)
      return names?.list ?? []
    }
  }
  const titleOf = (slug) => names?.bySlug.get(slug) ?? null
  const whereIs = (slug) => {
    const own = db.prepare('SELECT mode FROM hidden_titles WHERE slug = ?').get(slug)?.mode ?? null
    return { checkSaysNone: Boolean(check?.slugs.has(slug)), admin: own }
  }
  const shape = (t) => ({ slug: t.slug, name: t.name, year: t.year, kind: t.kind, ...whereIs(t.slug) })
  const entry = (r) => ({
    slug: r.slug,
    name: r.name ?? titleOf(r.slug)?.name ?? null,
    year: titleOf(r.slug)?.year ?? null,
    reason: r.reason,
    by: r.added_by,
    at: iso(r.added_at),
    checkSaysNone: Boolean(check?.slugs.has(r.slug)),
  })

  function checkSlug(slug) {
    if (typeof slug !== 'string' || !SLUG.test(slug)) throw bad('Give the title’s slug, as the catalogue has it.')
    return slug
  }

  settle()

  const now = () => {
    if (boot && clock() >= bootUntil) settle()
    return served ?? settle()
  }
  return {
    refreshCheck,
    // For tests: done once the served catalogue has been looked at, its titles read and what the
    // apps get settled.
    settled: async () => {
      await look()
      while (preparing) await preparing
      return now()
    },
    // What the apps get.
    served: now,
    version: () => now().version,

    // For the admin: the version, what the admin hid and showed anyway, and the check's state.
    async overview() {
      await catalogueTitles()
      const admin = rows()
      return {
        version: version,
        hidden: admin.filter((r) => r.mode === 'hide').map(entry),
        shown: admin.filter((r) => r.mode === 'show').map(entry),
        check: check
          ? { read: true, from: basename(check.from), count: check.slugs.size, lastRun: check.run }
          : { read: false, from: null, count: 0, lastRun: null },
        served: now().slugs.length,
      }
    },
    // The check's "no source" titles, by name, a page at a time, each saying whether it's shown
    // anyway. `q` filters by name.
    async checkList(q, cursor = 0) {
      await catalogueTitles()
      const want = plainName(q ?? '')
      const shown = new Set(rows().filter((r) => r.mode === 'show').map((r) => r.slug))
      const all = [...(check?.slugs ?? [])]
        .map((slug) => {
          const t = titleOf(slug)
          return { slug, name: t?.name ?? null, year: t?.year ?? null, kind: t?.kind ?? null, plain: t?.plain ?? slug, checkedAt: check.at.get(slug) ?? null, shownAnyway: shown.has(slug) }
        })
        .filter((t) => !want || t.plain.includes(want) || t.slug.includes(want.replace(/ /g, '-')))
        .sort((a, b) => (a.name ?? a.slug).localeCompare(b.name ?? b.slug))
      return {
        items: all.slice(cursor, cursor + PAGE).map(({ plain: _, ...t }) => t),
        next: all.length > cursor + PAGE ? String(cursor + PAGE) : null,
        total: all.length,
      }
    },
    // Titles in the served catalogue whose name has the words asked, the best known first.
    async search(q) {
      const want = plainName(q ?? '')
      if (!want) return { items: [] }
      const slugLike = /^[a-z0-9-]+$/.test(String(q).trim()) ? String(q).trim() : null
      const list = await catalogueTitles()
      const words = want.split(' ')
      const found = []
      for (const t of list) {
        if (t.slug === slugLike || words.every((w) => t.plain.includes(w))) found.push(t)
        if (found.length >= FOUND * 5) break
      }
      found.sort((a, b) => Number(b.plain === want || b.slug === slugLike) - Number(a.plain === want || a.slug === slugLike))
      return { items: found.slice(0, FOUND).map(shape) }
    },

    // "Hide (no source)", or "Show anyway" (mode 'show'): one or the other a title, the newer
    // replacing the older.
    async set(body, mode) {
      const slug = checkSlug(body?.slug)
      if (body.reason != null && typeof body.reason !== 'string') throw bad('The reason must be text.')
      await catalogueTitles()
      const reason = text(body.reason, REASON) || null
      const by = text(body.by, BY) || 'admin'
      const name = text(body.name, 200) || titleOf(slug)?.name || null
      db.prepare(
        `INSERT INTO hidden_titles (slug, mode, name, reason, added_by, added_at) VALUES (?,?,?,?,?,?)
         ON CONFLICT (slug) DO UPDATE SET mode = excluded.mode, name = excluded.name,
           reason = excluded.reason, added_by = excluded.added_by, added_at = excluded.added_at`
      ).run(slug, mode, name, reason, by, clock())
      const what = `${name ?? slug} (${slug})${reason ? `: ${reason}` : ''}`
      record(mode === 'hide' ? 'title_hidden' : 'title_shown_anyway', what)
      log(`hidden: ${by} ${mode === 'hide' ? 'hid' : 'showed anyway'} ${what}`)
      boot = null
      settle({ now: true })
      return entry(db.prepare('SELECT * FROM hidden_titles WHERE slug = ?').get(slug))
    },
    // "Show again" for a title the admin hid, or the check's word again for one shown anyway.
    remove(slug, by = 'admin') {
      checkSlug(slug)
      const row = db.prepare('SELECT * FROM hidden_titles WHERE slug = ?').get(slug)
      if (!row) throw new AccountError(404, 'NOT_FOUND', 'That title isn’t hidden or shown by hand.')
      db.prepare('DELETE FROM hidden_titles WHERE slug = ?').run(slug)
      const what = `${row.name ?? slug} (${slug})`
      record(row.mode === 'hide' ? 'title_unhidden' : 'title_show_anyway_undone', what)
      log(`hidden: ${by} ${row.mode === 'hide' ? 'showed again' : 'undid show anyway for'} ${what}`)
      boot = null
      settle({ now: true })
      return { ok: true }
    },
  }
}
