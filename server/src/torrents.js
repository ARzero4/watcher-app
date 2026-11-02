// Which torrents the apps may play. A program can't tell whether a torrent is legal, so the admin
// decides, with the licence that makes it legal: one torrent at a time, or every torrent from a
// shared add-on the admin trusts. Torrents waiting for a decision are left out. Separately, the
// admin keeps a short list of sites whose own .torrent files are legal to play.
import { AccountError, checkText } from './accounts.js'
import { isLocalHost } from './hosts.js'

const HASH = /^[0-9a-f]{40}$/
const HOST = /^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/
const LICENCE = 200
const NOTE = 2000
const MAX_SOURCES = 20
const MAX_FILE_IDX = 100000
// New review entries one add-on can make in a day, so it can't bury the list.
export const DAILY_ENTRIES = 100
const DAY = 24 * 60 * 60 * 1000
// The sites Watcher starts with: each gives away its own films.
const STARTING_HOSTS = [
  ['archive.org', 'Internet Archive: public-domain and openly licensed films.'],
  ['download.blender.org', 'Blender Foundation: its own open films.'],
]

export const isHash = (text) => typeof text === 'string' && HASH.test(text.toLowerCase())

// A torrent's own trackers, as Stremio lists them ("tracker:udp://…"), kept to plain addresses
// on the internet: a tracker on a viewer's own network is left out.
export function trackersOf(sources) {
  if (!Array.isArray(sources)) return []
  return sources
    .filter((s) => typeof s === 'string' && s.startsWith('tracker:'))
    .map((s) => s.slice('tracker:'.length))
    .filter((s) => /^(udp|https?):\/\/[^\s,&]{1,300}$/i.test(s) && !isLocalHost(trackerHost(s)))
    .slice(0, MAX_SOURCES)
}
function trackerHost(address) {
  try {
    return new URL(address).hostname
  } catch {
    return ''
  }
}

export function torrentLedger({ db, clock = Date.now }) {
  if (!db.prepare("SELECT 1 FROM kv WHERE key = 'watcher:torrent-hosts-started'").get()) {
    const add = db.prepare('INSERT OR IGNORE INTO torrent_hosts (host, note, added_at) VALUES (?,?,?)')
    for (const [host, note] of STARTING_HOSTS) add.run(host, note, clock())
    db.prepare("INSERT INTO kv (key, value) VALUES ('watcher:torrent-hosts-started', 'true')").run()
  }
  const log = (type, detail) =>
    db
      .prepare('INSERT INTO activity (at, type, person_id, username, detail) VALUES (?,?,?,?,?)')
      .run(clock(), type, null, null, detail)

  const shape = (r) => ({
    hash: r.hash,
    name: r.name,
    addon: r.addon,
    // Where the add-on is, and whose lookup first brought the torrent here. Null for torrents
    // recorded before these were kept, and for an account since deleted.
    addonHost: r.addon_host ?? null,
    offeredBy: r.offered_by && r.offered_by_name ? { id: r.offered_by, username: r.offered_by_name } : null,
    type: r.type,
    videoId: r.video_id,
    seen: r.seen,
    firstSeenAt: new Date(r.first_at).toISOString(),
    lastSeenAt: new Date(r.last_at).toISOString(),
    status: r.decision ?? 'pending',
    licence: r.licence,
    note: r.note,
    decidedAt: r.decided_at ? new Date(r.decided_at).toISOString() : null,
  })
  const ROW = `SELECT t.rowid, t.*, u.username offered_by_name FROM torrents t
    LEFT JOIN users u ON u.id = t.offered_by`
  const find = (hash) => db.prepare(`${ROW} WHERE t.hash = ?`).get(hash)
  const decision = (row) => ({ decision: row?.decision ?? null, licence: row?.licence ?? null })

  return {
    // A torrent a shared add-on offered, kept for the admin to decide on. Returns its decision.
    // Past DAILY_ENTRIES new ones from one add-on in a day, more are left out, unrecorded.
    offered({ hash, name, addon, addonKey, addonHost, offeredBy, type, videoId, fileIdx, sources }) {
      const h = hash.toLowerCase()
      const now = clock()
      const known = find(h)
      if (!known && addonKey) {
        const today = db
          .prepare('SELECT count(*) n FROM torrents WHERE addon_key = ? AND first_at > ?')
          .get(addonKey, now - DAY).n
        if (today >= DAILY_ENTRIES) return decision(null)
      }
      db.prepare(
        `INSERT INTO torrents (hash, name, addon, addon_key, addon_host, offered_by, type, video_id,
           file_idx, sources, seen, first_at, last_at)
         VALUES (?,?,?,?,?,?,?,?,?,?,1,?,?)
         ON CONFLICT (hash) DO UPDATE SET seen = seen + 1, last_at = excluded.last_at`
      ).run(
        h,
        String(name ?? '').slice(0, 300),
        String(addon ?? '').slice(0, 100),
        addonKey ?? null,
        addonHost ? String(addonHost).slice(0, 253) : null,
        offeredBy ?? null,
        type,
        String(videoId ?? '').slice(0, 60),
        Number.isInteger(fileIdx) && fileIdx >= 0 && fileIdx < MAX_FILE_IDX ? fileIdx : null,
        JSON.stringify(trackersOf(sources)),
        now,
        now
      )
      return decision(find(h))
    },

    // The admin's decision on a torrent, recording nothing.
    decisionOf: (hash) => decision(isHash(hash) ? find(hash.toLowerCase()) : null),

    // Whether an add-on has put torrents up for review, so the admin can be offered trust.
    hasOffered: (key) =>
      Boolean(db.prepare('SELECT 1 FROM torrents WHERE addon_key = ? LIMIT 1').get(key)),

    list(status, cursor) {
      const where = status === 'pending' ? 't.decision IS NULL' : 't.decision = ?'
      const args = status === 'pending' ? [] : [status]
      const rows = db
        .prepare(`${ROW} WHERE ${where} AND t.rowid < ? ORDER BY t.rowid DESC LIMIT ?`)
        .all(...args, cursor, 51)
      return {
        items: rows.slice(0, 50).map(shape),
        next: rows.length > 50 ? String(rows[49].rowid) : null,
      }
    },

    pending: () => db.prepare('SELECT count(*) n FROM torrents WHERE decision IS NULL').get().n,

    get(hash) {
      const row = isHash(hash) ? find(hash.toLowerCase()) : null
      if (!row) throw new AccountError(404, 'NOT_FOUND', 'Torrent not found.')
      return shape(row)
    },

    // approved needs the licence that makes it legal; rejected and pending don't.
    decide(hash, { decision, licence, note }) {
      const row = isHash(hash) ? find(hash.toLowerCase()) : null
      if (!row) throw new AccountError(404, 'NOT_FOUND', 'Torrent not found.')
      if (!['approved', 'rejected', 'pending'].includes(decision))
        throw new AccountError(400, 'INVALID_DECISION', 'Choose approved, rejected or pending.')
      const why = checkText(licence, LICENCE, 'A licence')
      if (decision === 'approved' && !why)
        throw new AccountError(400, 'LICENCE_REQUIRED', 'Say what makes it legal, such as its licence.')
      db.prepare(
        'UPDATE torrents SET decision = ?, licence = ?, note = ?, decided_at = ? WHERE hash = ?'
      ).run(
        decision === 'pending' ? null : decision,
        decision === 'approved' ? why : null,
        checkText(note, NOTE, 'A note'),
        decision === 'pending' ? null : clock(),
        row.hash
      )
      if (decision !== 'pending') log(`torrent_${decision}`, row.name)
      return shape(find(row.hash))
    },

    // A shared add-on whose torrents are all legal, by the licence the admin gives. Null if not.
    trustOf: (key) =>
      db.prepare('SELECT licence, trusted_at FROM trusted_addons WHERE addon_key = ?').get(key) ?? null,

    trust(key, name, licence) {
      const why = checkText(licence, LICENCE, 'A licence')
      if (!why)
        throw new AccountError(400, 'LICENCE_REQUIRED', 'Say what makes all its torrents legal.')
      db.prepare(
        'INSERT OR REPLACE INTO trusted_addons (addon_key, licence, trusted_at) VALUES (?,?,?)'
      ).run(key, why, clock())
      log('addon_torrents_trusted', `${name}: ${why}`)
    },

    distrust(key, name) {
      const done = db.prepare('DELETE FROM trusted_addons WHERE addon_key = ?').run(key)
      if (Number(done.changes)) log('addon_torrents_distrusted', name)
    },

    hosts: () =>
      db
        .prepare('SELECT host, note, added_at FROM torrent_hosts ORDER BY host')
        .all()
        .map((r) => ({ host: r.host, note: r.note, addedAt: new Date(r.added_at).toISOString() })),

    addHost({ host, note }) {
      const name = String(host ?? '').trim().toLowerCase()
      if (!HOST.test(name)) throw new AccountError(400, 'INVALID_HOST', 'Give a site’s name, such as archive.org.')
      db.prepare('INSERT OR REPLACE INTO torrent_hosts (host, note, added_at) VALUES (?,?,?)').run(
        name,
        checkText(note, LICENCE, 'A note'),
        clock()
      )
      log('torrent_host_added', name)
      return this.hosts().find((h) => h.host === name)
    },

    removeHost(host) {
      const done = db.prepare('DELETE FROM torrent_hosts WHERE host = ?').run(String(host).toLowerCase())
      if (!Number(done.changes)) throw new AccountError(404, 'NOT_FOUND', 'Site not found.')
      log('torrent_host_removed', String(host).toLowerCase())
    },
  }
}
