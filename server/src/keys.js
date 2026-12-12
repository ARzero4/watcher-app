// The keys the service signs and hashes with, each derived (HKDF) from the one secret
// (WATCHER_TOKEN_SECRET) for its own use, so a signature made for one can never pass for another:
//   session       sessions (accounts.js)
//   subtitle      subtitle links (addons.js, /v1/subtitle)
//   shareResume   a share link's resume mark (viewer.js)
//   hardware      the keyed hash a device's hardware id is stored as (accounts.js)
// (The admin's idempotency seal derives its own the same way, idempotency.js.)
//
// Before 11 Dec 2026 the secret itself did all four. So nobody is signed out and no link breaks,
// a signature made with it is still accepted for LEGACY_MS from when this service first ran with
// derived keys (kept in the database, so restarts don't start the time again); everything new is
// signed with the derived keys. A device's stored hardware hash made with the secret still
// matches, without end (a device can stay away for months), and is replaced with the derived one
// the first time it matches.
import { hkdfSync } from 'node:crypto'

export const LEGACY_MS = 30 * 24 * 60 * 60 * 1000
const SINCE = 'watcher:keys-derived-since'

export function keysFrom(secret, { db = null, clock = Date.now } = {}) {
  const derive = (purpose) => Buffer.from(hkdfSync('sha256', secret, '', `watcher-${purpose}-v1`, 32))
  let since = clock()
  if (db) {
    db.prepare('INSERT OR IGNORE INTO kv (key, value, expires_at) VALUES (?, ?, NULL)').run(SINCE, JSON.stringify(since))
    try {
      since = Number(JSON.parse(db.prepare('SELECT value FROM kv WHERE key = ?').get(SINCE).value)) || since
    } catch {
      // Unreadable: from now.
    }
  }
  const legacyUntil = since + LEGACY_MS
  return {
    session: derive('session'),
    subtitle: derive('subtitle'),
    shareResume: derive('share-resume'),
    hardware: derive('hardware'),
    // The secret itself, as everything was signed and hashed with before.
    legacy: secret,
    // The keys a signature for `key`'s use is checked against: its own, and the old one while
    // signatures made with it can still be about.
    accepted: (key) => (clock() < legacyUntil ? [key, secret] : [key]),
  }
}
