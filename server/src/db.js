// The service's data, in one SQLite file. Also gives the add-on code the small key-value
// store it was written against (see addons.js), so that code moved here unchanged.
import { DatabaseSync } from 'node:sqlite'

// Version 1, as every database was before versions were kept. It only creates what's missing,
// so it also marks an existing database as version 1 without changing it.
const SCHEMA = `
  CREATE TABLE IF NOT EXISTS users (
    id TEXT PRIMARY KEY,
    username TEXT NOT NULL UNIQUE,
    password TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'active',
    note TEXT,
    joined_at INTEGER NOT NULL,
    last_seen_at INTEGER,
    sync TEXT NOT NULL DEFAULT '{}'
  );
  CREATE TABLE IF NOT EXISTS devices (
    id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    slot TEXT NOT NULL,
    platform TEXT NOT NULL,
    label TEXT NOT NULL,
    hardware TEXT NOT NULL,
    linked_at INTEGER NOT NULL,
    last_seen_at INTEGER,
    UNIQUE (user_id, slot)
  );
  CREATE TABLE IF NOT EXISTS renewals (
    token TEXT PRIMARY KEY,
    device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
    expires_at INTEGER NOT NULL
  );
  CREATE TABLE IF NOT EXISTS invites (
    id TEXT PRIMARY KEY,
    code TEXT NOT NULL UNIQUE,
    label TEXT,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    revoked_at INTEGER,
    used_by TEXT REFERENCES users(id) ON DELETE SET NULL,
    used_at INTEGER
  );
  CREATE TABLE IF NOT EXISTS resets (
    code TEXT PRIMARY KEY,
    user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    expires_at INTEGER NOT NULL
  );
  CREATE TABLE IF NOT EXISTS activity (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    at INTEGER NOT NULL,
    type TEXT NOT NULL,
    person_id TEXT,
    username TEXT,
    detail TEXT
  );
  CREATE INDEX IF NOT EXISTS activity_person ON activity (person_id, id);
  CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY, value TEXT NOT NULL, expires_at INTEGER);
  CREATE TABLE IF NOT EXISTS limits (name TEXT PRIMARY KEY, count INTEGER NOT NULL, resets_at INTEGER NOT NULL);
  CREATE TABLE IF NOT EXISTS torrents (
    hash TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    addon TEXT NOT NULL,
    type TEXT,
    video_id TEXT,
    file_idx INTEGER,
    sources TEXT NOT NULL DEFAULT '[]',
    seen INTEGER NOT NULL,
    first_at INTEGER NOT NULL,
    last_at INTEGER NOT NULL,
    decision TEXT,
    licence TEXT,
    note TEXT,
    decided_at INTEGER
  );
  CREATE INDEX IF NOT EXISTS torrents_decision ON torrents (decision);
  CREATE TABLE IF NOT EXISTS trusted_addons (
    addon_key TEXT PRIMARY KEY,
    licence TEXT NOT NULL,
    trusted_at INTEGER NOT NULL
  );
  CREATE TABLE IF NOT EXISTS torrent_hosts (host TEXT PRIMARY KEY, note TEXT, added_at INTEGER NOT NULL);
  CREATE TABLE IF NOT EXISTS idempotency (
    key TEXT PRIMARY KEY,
    request TEXT NOT NULL,
    status INTEGER NOT NULL,
    response TEXT NOT NULL,
    expires_at INTEGER NOT NULL
  );
`

// In order, and never edited once deployed: a change is a new entry. Each only adds, and nothing
// here changes a table the previous release writes to by position (renewals, resets, kv, limits
// and idempotency), so that release still runs on an upgraded database if a deploy rolls back.
export const MIGRATIONS = [
  SCHEMA,
  `ALTER TABLE devices ADD COLUMN app_version TEXT;
   ALTER TABLE devices ADD COLUMN app_seen_at INTEGER;
   ALTER TABLE devices ADD COLUMN renewal_previous TEXT;
   ALTER TABLE devices ADD COLUMN renewal_rotated_at INTEGER;
   ALTER TABLE devices ADD COLUMN renewal_session TEXT;
   CREATE INDEX IF NOT EXISTS devices_renewal_previous ON devices (renewal_previous);
   ALTER TABLE torrents ADD COLUMN addon_key TEXT;
   ALTER TABLE torrents ADD COLUMN addon_host TEXT;
   ALTER TABLE torrents ADD COLUMN offered_by TEXT;
   CREATE INDEX IF NOT EXISTS torrents_addon ON torrents (addon_key, first_at);`,
  // Private download links for friends (src/shares.js).
  `CREATE TABLE IF NOT EXISTS share_links (
     id TEXT PRIMARY KEY,
     hash TEXT NOT NULL UNIQUE,
     label TEXT NOT NULL,
     max_downloads INTEGER NOT NULL,
     downloads INTEGER NOT NULL DEFAULT 0,
     created_at INTEGER NOT NULL,
     expires_at INTEGER NOT NULL,
     revoked_at INTEGER
   );`,
  // The session each device holds now, and the one before it (src/accounts.js), so signing out
  // or a new password ends a session at once rather than when it runs out.
  `ALTER TABLE devices ADD COLUMN session_nonce TEXT;
   ALTER TABLE devices ADD COLUMN session_previous TEXT;`,
  // The renewal token a retry dropped (src/accounts.js), so a copy that renewed first is caught
  // when the device it was copied from turns up with the token it was given.
  `ALTER TABLE devices ADD COLUMN renewal_dropped TEXT;
   CREATE INDEX IF NOT EXISTS devices_renewal_dropped ON devices (renewal_dropped);`,
  // Skip times the apps found or a viewer marked (src/segments.js), kept apart from IntroDB's:
  // one per person for each part of an episode, a newer one replacing it.
  `CREATE TABLE IF NOT EXISTS segment_reports (
     imdb TEXT NOT NULL,
     season INTEGER NOT NULL,
     episode INTEGER NOT NULL,
     part TEXT NOT NULL,
     user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
     start_sec REAL NOT NULL,
     end_sec REAL,
     method TEXT NOT NULL,
     confidence REAL,
     at INTEGER NOT NULL,
     PRIMARY KEY (imdb, season, episode, part, user_id)
   ) WITHOUT ROWID;
   CREATE INDEX IF NOT EXISTS segment_reports_user ON segment_reports (user_id);`,
  // Titles people ask for (src/requests.js): one row a title (or a series' season), by its key,
  // and everyone who asked, with their note and when their app told them it was added.
  `CREATE TABLE IF NOT EXISTS requests (
     id TEXT PRIMARY KEY,
     key TEXT NOT NULL UNIQUE,
     kind TEXT NOT NULL,
     imdb TEXT,
     name TEXT,
     year INTEGER,
     season INTEGER,
     status TEXT NOT NULL DEFAULT 'asked',
     reply TEXT,
     asked_at INTEGER NOT NULL,
     updated_at INTEGER NOT NULL,
     added_at INTEGER
   );
   CREATE INDEX IF NOT EXISTS requests_status ON requests (status);
   CREATE TABLE IF NOT EXISTS request_askers (
     request_id TEXT NOT NULL REFERENCES requests(id) ON DELETE CASCADE,
     user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
     note TEXT,
     asked_at INTEGER NOT NULL,
     told_at INTEGER,
     PRIMARY KEY (request_id, user_id)
   ) WITHOUT ROWID;
   CREATE INDEX IF NOT EXISTS request_askers_user ON request_askers (user_id, asked_at);`,
  // Names linked by hand to a title (src/requests.js), from requests for a name search didn't
  // find ("Arya Ek Deewana" is Arya 2): the title by its IMDb id or its slug. The daily build
  // reads them from hand-names.json, which the service writes beside its database.
  `CREATE TABLE IF NOT EXISTS hand_names (
     name TEXT NOT NULL,
     target TEXT NOT NULL,
     request_id TEXT REFERENCES requests(id) ON DELETE SET NULL,
     added_at INTEGER NOT NULL,
     PRIMARY KEY (name, target)
   ) WITHOUT ROWID;`,
  // Titles the admin hid as having no source, or showed anyway against the source check
  // (src/hidden.js): one or the other a title.
  `CREATE TABLE IF NOT EXISTS hidden_titles (
     slug TEXT PRIMARY KEY,
     mode TEXT NOT NULL CHECK (mode IN ('hide', 'show')),
     name TEXT,
     reason TEXT,
     added_by TEXT NOT NULL,
     added_at INTEGER NOT NULL
   ) WITHOUT ROWID;`,
]

// Brings a database up to the newest version, one migration at a time, each with its version.
function migrate(db) {
  db.exec('CREATE TABLE IF NOT EXISTS schema_version (version INTEGER NOT NULL)')
  const at = db.prepare('SELECT version FROM schema_version').get()?.version ?? 0
  for (let version = at + 1; version <= MIGRATIONS.length; version++) {
    db.exec('BEGIN IMMEDIATE')
    try {
      db.exec(MIGRATIONS[version - 1])
      db.prepare('DELETE FROM schema_version').run()
      db.prepare('INSERT INTO schema_version VALUES (?)').run(version)
      db.exec('COMMIT')
    } catch (error) {
      db.exec('ROLLBACK')
      throw error
    }
  }
}

export function openDb(path, clock = Date.now) {
  const db = new DatabaseSync(path)
  db.exec('PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 3000;')
  migrate(db)
  return { db, store: sqliteStore(db, clock) }
}

const DAY = 24 * 60 * 60 * 1000
// What the hourly tidy-up keeps of the tables that only grow. The admin's activity: a year, and
// the newest 100,000 entries at most.
export const KEEP_ACTIVITY = { days: 365, most: 100_000 }
// Torrents still waiting for the admin: those no add-on has offered for 90 days go (offered
// again, they're back as new), and at most 20,000 wait. Decided ones always stay.
export const KEEP_PENDING_TORRENTS = { days: 90, most: 20_000 }
// Skip times the apps reported: each person's newest 20,000 parts, and 500,000 in all.
export const KEEP_REPORTS = { perPerson: 20_000, most: 500_000 }

function sqliteStore(db, clock) {
  const get = db.prepare('SELECT value, expires_at FROM kv WHERE key = ?')
  const put = db.prepare(
    'INSERT INTO kv VALUES (?, ?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value, expires_at = excluded.expires_at'
  )
  const take = (key) => {
    const row = get.get(key)
    if (!row || (row.expires_at && row.expires_at <= clock())) return null
    return JSON.parse(row.value)
  }
  const bump = db.prepare(
    `INSERT INTO limits VALUES (?, 1, ?)
     ON CONFLICT (name) DO UPDATE SET
       count = CASE WHEN resets_at <= ? THEN 1 ELSE count + 1 END,
       resets_at = CASE WHEN resets_at <= ? THEN excluded.resets_at ELSE resets_at END
     RETURNING count`
  )
  // A failure moves the window on, so the count lasts `seconds` after the latest one.
  const failed = db.prepare(
    `INSERT INTO limits VALUES (?, 1, ?)
     ON CONFLICT (name) DO UPDATE SET
       count = CASE WHEN resets_at <= ? THEN 1 ELSE count + 1 END, resets_at = excluded.resets_at
     RETURNING count`
  )
  const counted = db.prepare('SELECT count, resets_at FROM limits WHERE name = ? AND resets_at > ?')
  return {
    read: async (key) => take(key),
    readMany: async (keys) => keys.map(take),
    write: async (key, value, seconds) =>
      void put.run(key, JSON.stringify(value), seconds ? clock() + seconds * 1000 : null),
    // Reads, changes and writes with nothing in between, so two writers can't undo each other.
    // `change` gets the value (or null) and returns the new one, or undefined to leave it.
    update: async (key, change) => {
      const next = change(take(key))
      if (next !== undefined) put.run(key, JSON.stringify(next), null)
      return next
    },
    // Counts a hit against a named limit; the count resets `seconds` after the first hit.
    hit: async (name, seconds) => {
      const now = clock()
      return bump.get(name, now + seconds * 1000, now, now).count
    },
    // Failed attempts under a name, forgotten `seconds` after the latest.
    fail: async (name, seconds) => failed.get(name, clock() + seconds * 1000, clock()).count,
    failures: async (name, seconds) => {
      const row = counted.get(name, clock())
      return row ? { count: row.count, last: row.resets_at - seconds * 1000 } : { count: 0, last: 0 }
    },
    forgive: async (name) => void db.prepare('DELETE FROM limits WHERE name = ?').run(name),
    // When a named limit's count starts again (ms), or null when there's none.
    resetsAt: async (name) => db.prepare('SELECT resets_at FROM limits WHERE name = ?').get(name)?.resets_at ?? null,
    clearLimits: async () => Number(db.prepare('DELETE FROM limits').run().changes),
    // Old answers and spent counters, so the file doesn't grow for ever.
    tidy: () => {
      const now = clock()
      db.prepare('DELETE FROM kv WHERE expires_at IS NOT NULL AND expires_at <= ?').run(now)
      db.prepare('DELETE FROM limits WHERE resets_at <= ?').run(now)
      db.prepare('DELETE FROM renewals WHERE expires_at <= ?').run(now)
      db.prepare('DELETE FROM resets WHERE expires_at <= ?').run(now)
      db.prepare('DELETE FROM idempotency WHERE expires_at <= ?').run(now)
      db.prepare('DELETE FROM activity WHERE at < ?').run(now - KEEP_ACTIVITY.days * DAY)
      db.prepare(
        'DELETE FROM activity WHERE id IN (SELECT id FROM activity ORDER BY id DESC LIMIT -1 OFFSET ?)'
      ).run(KEEP_ACTIVITY.most)
      db.prepare('DELETE FROM torrents WHERE decision IS NULL AND last_at < ?').run(
        now - KEEP_PENDING_TORRENTS.days * DAY
      )
      db.prepare(
        `DELETE FROM torrents WHERE hash IN (SELECT hash FROM torrents WHERE decision IS NULL
           ORDER BY last_at DESC LIMIT -1 OFFSET ?)`
      ).run(KEEP_PENDING_TORRENTS.most)
      db.prepare(
        `DELETE FROM segment_reports WHERE (imdb, season, episode, part, user_id) IN (
           SELECT imdb, season, episode, part, user_id FROM (
             SELECT imdb, season, episode, part, user_id,
               row_number() OVER (PARTITION BY user_id ORDER BY at DESC) n
             FROM segment_reports)
           WHERE n > ?)`
      ).run(KEEP_REPORTS.perPerson)
      db.prepare(
        `DELETE FROM segment_reports WHERE (imdb, season, episode, part, user_id) IN (
           SELECT imdb, season, episode, part, user_id FROM segment_reports
           ORDER BY at DESC LIMIT -1 OFFSET ?)`
      ).run(KEEP_REPORTS.most)
    },
  }
}
