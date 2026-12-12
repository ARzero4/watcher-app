// Titles people ask for: a film or a series' season the catalogue doesn't have, by IMDb id or
// by name and year, with a note. The same title asked for twice is one request, with everyone
// who asked. The admin approves, declines (with a note) or marks one done; once the catalogue
// has the title (checked each time a new one is served, and hourly), it's Added, and each
// person who asked is told once, by their app.
import { randomUUID } from 'node:crypto'
import { createReadStream, createWriteStream, promises as fs, renameSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pipeline } from 'node:stream/promises'
import { createGunzip, inflateSync } from 'node:zlib'

import { AccountError } from './accounts.js'

export const STATUSES = ['asked', 'approved', 'declined', 'added']
// Open requests are the ones the catalogue is checked for.
const OPEN = ['asked', 'approved']
// Requests one person may make in a day.
export const ASK_LIMIT = { count: 20, seconds: 24 * 60 * 60 }
const IMDB = /^tt\d{7,10}$/
// The file of names linked by hand, beside the database, for the daily build to read.
export const HAND_NAMES = 'hand-names.json'
const NAME = 200
const NOTE = 500
const REPLY = 500
const PAGE = 50
// Rows of the catalogue read between pauses, so the service keeps answering while it checks.
const BATCH = 500

const bad = (message) => new AccountError(400, 'BAD_REQUEST', message)
const iso = (ms) => (ms ? new Date(ms).toISOString() : null)
// A name as requests are matched: case, accents, punctuation and spacing don't count.
export const plainName = (name) =>
  String(name)
    .normalize('NFKD')
    .replace(/[̀-ͯ]/g, '')
    .toLowerCase()
    .replace(/&/g, ' and ')
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim()
const cleanText = (value, most) =>
  typeof value === 'string' ? value.replace(/[\u0000-\u001f\u007f]+/g, ' ').trim().slice(0, most) : ''

// The title an admin links a name to: an IMDb id, a Watcher title's slug, or an address with
// either in it (imdb.com/title/tt…, …/title/<slug>). Null when it's neither.
export function linkTarget(text) {
  const given = typeof text === 'string' ? text.trim() : ''
  const imdb = /\btt\d{7,10}\b/.exec(given)?.[0]
  if (imdb) return imdb
  const slug = /\/title\/([a-z0-9][a-z0-9-]{0,150})(?:[/?#]|$)/.exec(given)?.[1] ?? given
  return /^[a-z0-9][a-z0-9-]{0,150}$/.test(slug) ? slug : null
}

// A request as asked, checked, with the key the same title always has. A string says what's wrong.
export function checkAsk(body, thisYear = new Date().getUTCFullYear()) {
  const kind = body?.kind
  if (kind !== 'movie' && kind !== 'series') return 'Say whether it’s a film or a series.'
  const imdb = typeof body.imdb === 'string' && body.imdb ? body.imdb.trim() : null
  if (imdb !== null && !IMDB.test(imdb)) return 'That isn’t an IMDb id.'
  const name = cleanText(body.name, NAME) || null
  if (!imdb && (!name || !plainName(name))) return 'Give the title’s name or its IMDb id.'
  const year = body.year ?? null
  if (year !== null && !(Number.isInteger(year) && year >= 1870 && year <= thisYear + 5))
    return 'That year can’t be right.'
  const season = body.season ?? null
  if (season !== null && (kind !== 'series' || !Number.isInteger(season) || season < 1 || season > 200))
    return 'Only a series has seasons, from 1.'
  if (body.note != null && typeof body.note !== 'string') return 'The note must be text.'
  const note = cleanText(body.note, NOTE) || null
  const title = imdb ?? `${kind}:${plainName(name)}:${year ?? ''}`
  return { key: season ? `${title}:s${season}` : title, imdb, name, year, kind, season, note }
}

export function titleRequests({ db, store, config, clock = Date.now, log = console.error }) {
  const record = (type, user, detail) =>
    db
      .prepare('INSERT INTO activity (at, type, person_id, username, detail) VALUES (?,?,?,?,?)')
      .run(clock(), type, user?.id ?? null, user?.username ?? null, detail)
  const byId = db.prepare('SELECT * FROM requests WHERE id = ?')
  const askers = db.prepare(
    `SELECT a.note, a.asked_at, u.username FROM request_askers a JOIN users u ON u.id = a.user_id
     WHERE a.request_id = ? ORDER BY a.asked_at`
  )
  const describe = (r) =>
    [r.name ?? r.imdb, r.year ? `(${r.year})` : '', r.season ? `season ${r.season}` : '']
      .filter(Boolean)
      .join(' ')
  const shape = (r) => ({
    id: r.id,
    kind: r.kind,
    imdb: r.imdb,
    name: r.name,
    year: r.year,
    season: r.season,
    status: r.status,
    // The admin's note, shown to everyone who asked (why it was declined, say).
    reply: r.reply,
    askedAt: iso(r.asked_at),
    updatedAt: iso(r.updated_at),
    addedAt: iso(r.added_at),
    askers: r.askers,
  })
  const mineShape = (r) => ({ ...shape(r), note: r.note, told: r.told_at !== null })

  // The status changes, for the admin or the catalogue check. Added is final.
  function setStatus(r, status, reply = undefined) {
    db.prepare(
      `UPDATE requests SET status = ?, reply = coalesce(?, reply), updated_at = ?,
         added_at = CASE WHEN ? = 'added' THEN ? ELSE added_at END WHERE id = ?`
    ).run(status, reply ?? null, clock(), status, clock(), r.id)
  }

  // Whether the catalogue file has each request, by id. It's unpacked beside the database (the
  // container's /tmp is memory) and gone again afterwards.
  async function inCatalogue(open) {
    const temp = join(config.work, '.requests-catalogue.db')
    await pipeline(
      createReadStream(join(config.catalogue, 'watcher.db.gz')),
      createGunzip(),
      createWriteStream(temp)
    )
    const cat = new DatabaseSync(temp, { readOnly: true })
    const pause = () => new Promise((done) => setImmediate(done))
    try {
      const columns = cat.prepare('PRAGMA table_info(details)').all().map((c) => c.name)
      const packed = columns.includes('packed')
      const words = packed ? cat.prepare("SELECT value FROM meta WHERE key = 'words'").get()?.value : null
      const dictionary = words ? Buffer.from(words, 'utf8') : undefined
      // IMDb ids live in each title's details.
      const wanted = new Set(open.map((r) => r.imdb).filter(Boolean))
      const slugsOf = new Map()
      if (wanted.size) {
        let n = 0
        for (const row of cat.prepare(`SELECT slug, ${packed ? 'packed' : 'record'} AS d FROM details`).iterate()) {
          let text
          try {
            text = packed ? inflateSync(row.d, dictionary ? { dictionary } : {}).toString('utf8') : row.d
          } catch {
            continue
          }
          const imdb = /"tconst":"(tt\d+)"/.exec(text)?.[1]
          if (imdb && wanted.has(imdb)) slugsOf.set(imdb, [...(slugsOf.get(imdb) ?? []), row.slug])
          if (++n % BATCH === 0) await pause()
        }
      }
      // A series is a title with episodes, whatever its kind (an anime series too). The titles by
      // their plain name, read once for all the requests by name (and with pauses), rather than
      // every title read again for each.
      const byName = new Map()
      if (open.some((r) => !r.imdb)) {
        let n = 0
        for (const t of cat.prepare('SELECT slug, title, year, episodes FROM titles').iterate()) {
          const plain = plainName(t.title)
          let list = byName.get(plain)
          if (!list) byName.set(plain, (list = []))
          list.push({ slug: t.slug, year: t.year ?? null, series: t.episodes !== null })
          if (++n % BATCH === 0) await pause()
        }
      }
      const episodes = cat.prepare(`SELECT ${packed ? 'packed' : 'seasons'} AS s FROM episodes WHERE slug = ?`)
      const hasSeason = (slug, season) => {
        const row = episodes.get(slug)
        if (!row) return false
        try {
          const text = packed ? inflateSync(row.s).toString('utf8') : row.s
          return JSON.parse(text).some(([number, list]) => number === season && list.length > 0)
        } catch {
          return false
        }
      }
      const found = new Set()
      for (const r of open) {
        let slugs = r.imdb ? (slugsOf.get(r.imdb) ?? []) : []
        if (!r.imdb) {
          slugs = (byName.get(plainName(r.name)) ?? [])
            .filter((t) => (r.year === null || r.year === undefined || t.year === r.year) && t.series === (r.kind === 'series'))
            .map((t) => t.slug)
        }
        if (slugs.length && (!r.season || slugs.some((slug) => hasSeason(slug, r.season)))) found.add(r.id)
        await pause()
      }
      return found
    } finally {
      cat.close()
      await fs.rm(temp, { force: true })
    }
  }

  let checking = null

  // Every name linked by hand, by title, written whole and then renamed so the daily build never
  // reads half of it: { "<IMDb id or slug>": ["name", …] }. A failure is noted, not fatal; the
  // next link writes it again.
  function writeHandNames() {
    const byTitle = {}
    for (const r of db.prepare('SELECT name, target FROM hand_names ORDER BY target, added_at').all())
      (byTitle[r.target] ??= []).push(r.name)
    const path = join(config.work, HAND_NAMES)
    try {
      writeFileSync(`${path}.next`, `${JSON.stringify(byTitle, null, 1)}\n`)
      renameSync(`${path}.next`, path)
    } catch (error) {
      log(`hand names not written: ${error?.message}`)
    }
  }
  if (config.work) writeHandNames()

  const MINE = `SELECT r.*, a.note, a.told_at,
      (SELECT count(*) FROM request_askers WHERE request_id = r.id) askers
    FROM request_askers a JOIN requests r ON r.id = a.request_id WHERE a.user_id = ?`
  function mine(user) {
    return db.prepare(`${MINE} ORDER BY a.asked_at DESC LIMIT 200`).all(user.id).map(mineShape)
  }
  // One of them, by id, wherever it falls in that list.
  function mineOne(user, id) {
    const r = db.prepare(`${MINE} AND r.id = ?`).get(user.id, id)
    return r ? mineShape(r) : null
  }

  // A request as the admin sees it: with who asked, and their notes.
  const forAdmin = (r) => ({
    ...shape(r),
    askedBy: askers.all(r.id).map((a) => ({ username: a.username, note: a.note, askedAt: iso(a.asked_at) })),
  })
  const counted = (id) =>
    db
      .prepare('SELECT *, (SELECT count(*) FROM request_askers WHERE request_id = requests.id) askers FROM requests WHERE id = ?')
      .get(id)

  return {
    // A person asks for a title. The same title asked again is the same request, with this
    // person among those who asked (their newer note replacing their older one).
    ask(user, body) {
      const asked = checkAsk(body)
      if (typeof asked === 'string') throw bad(asked)
      const now = clock()
      db.exec('BEGIN IMMEDIATE')
      try {
        let r = db.prepare('SELECT * FROM requests WHERE key = ?').get(asked.key)
        if (!r) {
          const id = randomUUID()
          db.prepare(
            `INSERT INTO requests (id, key, kind, imdb, name, year, season, status, asked_at, updated_at)
             VALUES (?,?,?,?,?,?,?,'asked',?,?)`
          ).run(id, asked.key, asked.kind, asked.imdb, asked.name, asked.year, asked.season, now, now)
          r = db.prepare('SELECT * FROM requests WHERE id = ?').get(id)
          record('request_made', user, describe(r))
        } else if (!r.name && asked.name) {
          // An id asked for first gets the name someone gives later, for the admin to read.
          db.prepare('UPDATE requests SET name = ?, year = coalesce(year, ?) WHERE id = ?').run(asked.name, asked.year, r.id)
        }
        db.prepare(
          `INSERT INTO request_askers (request_id, user_id, note, asked_at) VALUES (?,?,?,?)
           ON CONFLICT (request_id, user_id) DO UPDATE SET note = coalesce(excluded.note, note)`
        ).run(r.id, user.id, asked.note, now)
        db.exec('COMMIT')
        return mineOne(user, r.id)
      } catch (error) {
        db.exec('ROLLBACK')
        throw error
      }
    },

    // A person's own requests, newest asked first, with how many asked and whether they've
    // been told it was added.
    mine,

    // The app has told the person these were added, so it doesn't again (on any device).
    told(user, ids) {
      if (!Array.isArray(ids) || ids.length > 200 || !ids.every((id) => typeof id === 'string'))
        throw bad('Give the ids of the requests.')
      const mark = db.prepare(
        `UPDATE request_askers SET told_at = ? WHERE user_id = ? AND request_id = ? AND told_at IS NULL
         AND request_id IN (SELECT id FROM requests WHERE status = 'added')`
      )
      for (const id of ids) mark.run(clock(), user.id, id)
    },

    // For the admin: by status ("all" for every one), newest first, with who asked.
    list(status, cursor) {
      if (status !== 'all' && !STATUSES.includes(status))
        throw new AccountError(400, 'INVALID_STATUS', 'Choose asked, approved, declined, added or all.')
      const rows = db
        .prepare(
          `SELECT rowid, *, (SELECT count(*) FROM request_askers WHERE request_id = requests.id) askers
           FROM requests WHERE (? = 'all' OR status = ?) AND rowid < ? ORDER BY rowid DESC LIMIT ?`
        )
        .all(status, status, cursor, PAGE + 1)
      return {
        items: rows.slice(0, PAGE).map(forAdmin),
        next: rows.length > PAGE ? String(rows[PAGE - 1].rowid) : null,
      }
    },
    // For the admin: every name linked by hand, newest first.
    handNames: () =>
      db
        .prepare('SELECT name, target, request_id, added_at FROM hand_names ORDER BY added_at DESC LIMIT 500')
        .all()
        .map((r) => ({ name: r.name, target: r.target, requestId: r.request_id, addedAt: iso(r.added_at) })),
    waiting: () => db.prepare("SELECT count(*) n FROM requests WHERE status = 'asked'").get().n,

    // The admin's decision: approve, decline (a note says why) or done (it's in Watcher now).
    act(id, body) {
      const r = byId.get(id)
      if (!r) throw new AccountError(404, 'NOT_FOUND', 'Request not found.')
      const action = body?.action
      // "This is Arya 2": the name asked for goes to the search names of an existing title.
      if (action === 'link') {
        const target = linkTarget(body.target)
        if (!target) throw bad('Give the title’s IMDb id, or its Watcher address or slug.')
        if (!r.name) throw bad('Only a request for a name can be linked to a title.')
        db.prepare('INSERT OR IGNORE INTO hand_names VALUES (?,?,?,?)').run(r.name, target, r.id, clock())
        writeHandNames()
        if (r.status !== 'added') setStatus(r, 'added', cleanText(body.note, REPLY) || undefined)
        record('request_linked', null, `${describe(r)} → ${target}`)
        return forAdmin(counted(id))
      }
      const status = { approve: 'approved', decline: 'declined', done: 'added' }[action]
      if (!status) throw bad('Choose approve, decline, done or link.')
      if (body.note != null && typeof body.note !== 'string') throw bad('The note must be text.')
      const reply = cleanText(body.note, REPLY) || undefined
      if (r.status === 'added' && status !== 'added')
        throw new AccountError(409, 'ALREADY_ADDED', 'It’s already in Watcher.')
      setStatus(r, status, reply)
      record(`request_${status}`, null, describe(r))
      return forAdmin(counted(id))
    },

    // Marks Added every open request the served catalogue now has. Only requests asked or
    // changed since the last check are looked at while the catalogue stays the same, and the
    // file is read only when there's something to look for. One check at a time. A failure is
    // logged and counts as nothing added; with strict (the admin's "check requests"), it's thrown.
    checkCatalogue({ strict = false } = {}) {
      checking ??= (async () => {
        const info = await fs.readFile(join(config.catalogue, 'watcher.db.json'), 'utf8').catch(() => null)
        let version = null
        try {
          version = JSON.parse(info)?.version ?? null
        } catch {
          // no catalogue to check
        }
        if (!version) return 0
        const started = clock()
        const last = await store.read('requests:checked')
        const open = db
          .prepare(`SELECT * FROM requests WHERE status IN (${OPEN.map(() => '?').join(',')})`)
          .all(...OPEN)
          .filter((r) => last?.version !== version || r.updated_at >= last.at)
        let added = 0
        if (open.length) {
          const found = await inCatalogue(open)
          for (const r of open)
            if (found.has(r.id)) {
              setStatus(r, 'added')
              record('request_added', null, describe(r))
              added++
            }
        }
        await store.write('requests:checked', { version, at: started }, null)
        return added
      })().finally(() => (checking = null))
      return checking.catch((error) => {
        log(`request check failed: ${error?.message}`)
        if (strict) throw new AccountError(500, 'CHECK_FAILED', `The request check failed: ${error?.message}`)
        return 0
      })
    },
  }
}
