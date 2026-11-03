// Private download links for friends who don't have Watcher yet. Each link is a long random code
// that nothing lists or links to, good for a set number of downloads (15 unless the admin says
// otherwise) and a set number of days, and it can be turned off. Only a hash of the code is kept,
// so the database alone can't give a link away.
import { createHash, randomBytes, randomUUID } from 'node:crypto'

import { AccountError } from './accounts.js'

const DAY = 24 * 60 * 60 * 1000
export const SHARE = { downloads: 15, days: 30, mostDownloads: 500, mostDays: 365, label: 80 }
const CODE = /^[A-Za-z0-9_-]{32}$/
const hash = (code) => createHash('sha256').update(code).digest('hex')

export function shareLinks({ db, clock = Date.now }) {
  const row = (r) => ({
    id: r.id,
    label: r.label,
    maxDownloads: r.max_downloads,
    downloads: r.downloads,
    createdAt: new Date(r.created_at).toISOString(),
    expiresAt: new Date(r.expires_at).toISOString(),
    revokedAt: r.revoked_at ? new Date(r.revoked_at).toISOString() : null,
    open: !r.revoked_at && r.expires_at > clock() && r.downloads < r.max_downloads,
  })

  return {
    create({ label = '', maxDownloads = SHARE.downloads, days = SHARE.days } = {}) {
      const fits = (n, most) => Number.isInteger(n) && n >= 1 && n <= most
      if (typeof label !== 'string' || label.length > SHARE.label || !fits(maxDownloads, SHARE.mostDownloads) || !fits(days, SHARE.mostDays))
        throw new AccountError(400, 'BAD_REQUEST', `A label of up to ${SHARE.label} characters, 1–${SHARE.mostDownloads} downloads and 1–${SHARE.mostDays} days.`)
      const code = randomBytes(24).toString('base64url')
      const id = randomUUID()
      const now = clock()
      db.prepare(
        'INSERT INTO share_links (id, hash, label, max_downloads, downloads, created_at, expires_at) VALUES (?, ?, ?, ?, 0, ?, ?)'
      ).run(id, hash(code), label.trim(), maxDownloads, now, now + days * DAY)
      return { link: row(db.prepare('SELECT * FROM share_links WHERE id = ?').get(id)), code }
    },

    list() {
      return db.prepare('SELECT * FROM share_links ORDER BY created_at DESC').all().map(row)
    },

    revoke(id) {
      const found = db.prepare('SELECT * FROM share_links WHERE id = ?').get(id)
      if (!found) throw new AccountError(404, 'NOT_FOUND', 'Link not found.')
      if (!found.revoked_at) db.prepare('UPDATE share_links SET revoked_at = ? WHERE id = ?').run(clock(), id)
      return row(db.prepare('SELECT * FROM share_links WHERE id = ?').get(id))
    },

    // The link a code opens, while it hasn't been turned off or run out of days; null otherwise,
    // the same as a code that never existed.
    find(code) {
      if (!CODE.test(code ?? '')) return null
      const found = db.prepare('SELECT * FROM share_links WHERE hash = ?').get(hash(code))
      if (!found || found.revoked_at || found.expires_at <= clock()) return null
      return row(found)
    },

    // Counts one download, if any are left. One statement, so two at once can't both take the
    // last one.
    take(id) {
      return db
        .prepare('UPDATE share_links SET downloads = downloads + 1 WHERE id = ? AND downloads < max_downloads')
        .run(id).changes === 1
    },
  }
}
