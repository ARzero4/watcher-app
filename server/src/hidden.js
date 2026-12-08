// Titles the apps leave out because they have nothing to play, told to the apps at once rather
// than with the next daily catalogue. Two sources, put together:
//
//   the source check (availability.js): released titles its latest trusted run found no source
//   for, read from its file (/data/availability.json) as tool/build-db.mjs reads it for the
//   catalogue's `unplayable` page: only results marked { ok: false } (a run the guard held marks
//   none), and a file that doesn't parse leaves the last good list in place (or, at a start, its
//   newest dated backup). The file is looked at every 30 seconds, so a run's results reach the
//   apps within a minute of it finishing.
//
//   the admin (admin.js, the VPS Dashboard): "Hide (no source)" for a title the check hasn't
//   caught, and "Show anyway" for one it marked wrongly. Kept in hidden_titles.
//
// The apps get the result (GET /v1/hidden): { version, slugs, shown, checked }. slugs are hidden
// (the check's, plus the admin's, less those shown anyway); shown are the admin's "Show anyway",
// which win over the catalogue's own page too; checked says the check's file was read, so the
// apps use slugs in place of the catalogue's page rather than beside it. version changes with any
// of it, and goes down every live stream (together.js) as a `hidden` event, so the apps fetch it
// within seconds. Hidden titles behave as the catalogue's `unplayable` ones: left out wherever
// titles are offered, kept in My list, Continue watching, history and downloads.
import { createHash } from 'node:crypto'
import { createReadStream, createWriteStream, existsSync, promises as fs, readdirSync, readFileSync, statSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pipeline } from 'node:stream/promises'
import { createGunzip } from 'node:zlib'

import { AccountError } from './accounts.js'
import { plainName } from './requests.js'

export const CHECK_EVERY_MS = 30 * 1000
const SLUG = /^[a-z0-9][a-z0-9-]{0,150}$/
const REASON = 200
const BY = 60
const FOUND = 20
const PAGE = 50
const KINDS = ['movie', 'series', 'anime']

const bad = (message) => new AccountError(400, 'BAD_REQUEST', message)
const iso = (ms) => (ms ? new Date(ms).toISOString() : null)
const text = (value, most) =>
  typeof value === 'string' ? value.replace(/[\u0000-\u001f\u007f]+/g, ' ').trim().slice(0, most) : ''

// The check's "no source" titles from its file, or null when the file can't be read as one.
export function readCheck(path) {
  const state = JSON.parse(readFileSync(path, 'utf8'))
  if (state?.version !== 1 || !state.titles || typeof state.titles !== 'object' || Array.isArray(state.titles))
    throw new Error('not a source check file')
  const slugs = new Set()
  for (const [slug, result] of Object.entries(state.titles))
    if (result?.ok === false && SLUG.test(slug)) slugs.add(slug)
  const runs = Array.isArray(state.runs) ? state.runs : []
  const last = runs.at(-1)
  return {
    slugs,
    at: new Map(Object.entries(state.titles).filter(([, r]) => r?.ok === false).map(([slug, r]) => [slug, r.at ?? null])),
    run: last ? { finished: last.finished ?? null, held: last.held === true, reasons: Array.isArray(last.reasons) ? last.reasons : [] } : null,
  }
}

// Its dated backups beside it (availability.backup-YYYYMMDD.json), newest first.
function backupsOf(path) {
  const dir = dirname(path)
  const stem = basename(path).replace(/\.json$/, '')
  if (!existsSync(dir)) return []
  return readdirSync(dir)
    .filter((n) => n.startsWith(`${stem}.backup-`) && /\.backup-\d{8}\.json$/.test(n))
    .sort()
    .reverse()
    .map((n) => join(dir, n))
}

export function hiddenTitles({ db, config, clock = Date.now, live = null, log = console.log }) {
  const file = config.availability ?? join(config.work ?? '.', 'availability.json')
  // The check's list as last read well: null until then.
  let check = null
  let seen = null
  let version = null
  let served = null

  const rows = () => db.prepare('SELECT * FROM hidden_titles ORDER BY added_at DESC').all()
  const record = (type, detail) =>
    db
      .prepare('INSERT INTO activity (at, type, person_id, username, detail) VALUES (?,?,NULL,NULL,?)')
      .run(clock(), type, detail)

  // Works out what the apps get, and tells them when it changed.
  function settle() {
    const admin = rows()
    const shown = admin.filter((r) => r.mode === 'show').map((r) => r.slug).sort()
    const away = new Set(shown)
    const slugs = [...new Set([...(check?.slugs ?? []), ...admin.filter((r) => r.mode === 'hide').map((r) => r.slug)])]
      .filter((slug) => !away.has(slug))
      .sort()
    const checked = check !== null
    const next = createHash('sha256')
      .update(JSON.stringify([slugs, shown, checked]))
      .digest('hex')
      .slice(0, 16)
    served = { version: next, slugs, shown, checked }
    if (next !== version) {
      const before = version
      version = next
      if (before !== null) live?.everyone('hidden', { version })
    }
    return served
  }

  // Reads the check's file again if it changed. A file that can't be read keeps the last good
  // list; with none yet (a start), its newest dated backup that reads is used. True when what
  // the apps get changed. Never throws: it runs on a timer.
  function refreshCheck() {
    try {
      return readAgain()
    } catch (error) {
      log(`hidden: source check list not read (${error?.message})`)
      return false
    }
  }

  function readAgain() {
    let stat = null
    try {
      stat = statSync(file)
    } catch {
      // No file yet: nothing from the check.
    }
    const mark = stat ? `${stat.mtimeMs}:${stat.size}` : 'none'
    if (mark === seen) return false
    seen = mark
    const before = check
    if (stat) {
      try {
        check = { ...readCheck(file), from: file }
      } catch (error) {
        log(`hidden: ${file} unreadable (${error?.message}); ${check ? 'keeping the last good list' : 'trying its backups'}`)
        if (!check) {
          for (const backup of backupsOf(file)) {
            try {
              check = { ...readCheck(backup), from: backup }
              break
            } catch {
              // The next one back.
            }
          }
        }
      }
    }
    if (check !== before && check) log(`hidden: source check list read from ${check.from}: ${check.slugs.size} titles with no source`)
    const was = version
    settle()
    return version !== was
  }

  // ---- the catalogue's titles by name, for the admin to pick from ----

  let names = null
  async function catalogueTitles() {
    const info = await fs.readFile(join(config.catalogue, 'watcher.db.json'), 'utf8').catch(() => null)
    let at = null
    try {
      at = JSON.parse(info)?.version ?? null
    } catch {
      at = null
    }
    if (!at) return []
    if (names?.version === at) return names.list
    const temp = join(config.work ?? '.', '.hidden-catalogue.db')
    try {
      await pipeline(createReadStream(join(config.catalogue, 'watcher.db.gz')), createGunzip(), createWriteStream(temp))
      const cat = new DatabaseSync(temp, { readOnly: true })
      try {
        const list = cat
          .prepare('SELECT at, slug, title, year, type, episodes FROM titles ORDER BY at')
          .all()
          .map((r) => ({
            slug: r.slug,
            name: r.title,
            year: r.year ?? null,
            kind: KINDS[r.type] ?? (r.episodes === null ? 'movie' : 'series'),
            plain: plainName(r.title),
          }))
        names = { version: at, list, bySlug: new Map(list.map((t) => [t.slug, t])) }
        return list
      } finally {
        cat.close()
      }
    } catch (error) {
      log(`hidden: catalogue titles unreadable (${error?.message})`)
      return names?.list ?? []
    } finally {
      await fs.rm(temp, { force: true })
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

  return {
    refreshCheck,
    // What the apps get.
    served: () => served ?? settle(),
    version: () => (served ?? settle()).version,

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
        served: served.slugs.length,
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
      settle()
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
      settle()
      return { ok: true }
    },
  }
}
