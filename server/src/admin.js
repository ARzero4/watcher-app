// The admin API, for the VPS Dashboard (see docs/vps-dashboard-contract.md in the prompt).
// It listens on its own port, which nginx never exposes, and also needs the service token.
import { promises as fs } from 'node:fs'
import { join } from 'node:path'
import { createHash, timingSafeEqual } from 'node:crypto'

import { AccountError, checkText } from './accounts.js'
import {
  addAddon,
  addonName,
  AddonError,
  changeAddons,
  checkAddon,
  placeAddon,
  readAddons,
} from './addons.js'
import { idempotency } from './idempotency.js'
import { fail, json, readBody } from './viewer.js'

const PAGE = 50
const NOTE = 2000
const REASON = 200
const iso = (ms) => (ms ? new Date(ms).toISOString() : null)
const digest = (text) => createHash('sha256').update(text).digest()
const sameToken = (given, expected) => timingSafeEqual(digest(given), digest(expected))
const notFound = (what) => new AccountError(404, 'NOT_FOUND', `${what} not found.`)
// Cursors are row numbers, which the caller only ever gets from `next`.
function cursorOf(params, first) {
  const text = params.get('cursor')
  if (!text) return first
  const cursor = Number(text)
  if (!Number.isInteger(cursor) || cursor < 0)
    throw new AccountError(400, 'INVALID_CURSOR', 'Invalid cursor.')
  return cursor
}

export function adminApi({ db, accounts, store, config, net, clock = Date.now, torrents, shares, requests, hidden, live = null }) {
  const started = clock()
  const once = idempotency({ db, secret: config.secret, clock })
  const devicesOf = (id) =>
    db.prepare('SELECT * FROM devices WHERE user_id = ? ORDER BY slot').all(id).map((d) => ({
      id: d.id,
      slot: d.slot,
      platform: d.platform,
      label: d.label,
      linkedAt: iso(d.linked_at),
      lastSeenAt: iso(d.last_seen_at),
      // From the x-watcher-app header, which apps before it never sent: null for those.
      appVersion: d.app_version ?? null,
      appSeenAt: iso(d.app_seen_at),
    }))
  const person = (u) => ({
    id: u.id,
    username: u.username,
    status: u.status,
    joinedAt: iso(u.joined_at),
    lastSeenAt: iso(u.last_seen_at),
    note: u.note,
    devices: devicesOf(u.id),
  })
  const inviteStatus = (i) =>
    i.used_at ? 'used' : i.revoked_at ? 'revoked' : i.expires_at <= clock() ? 'expired' : 'open'
  const invite = (i) => {
    const user = i.used_by ? accounts.userBy('id', i.used_by) : null
    return {
      id: i.id,
      label: i.label,
      status: inviteStatus(i),
      createdAt: iso(i.created_at),
      expiresAt: iso(i.expires_at),
      usedBy: user ? { id: user.id, username: user.username } : null,
    }
  }
  const activity = (a) => ({
    id: String(a.id),
    at: iso(a.at),
    type: a.type,
    personId: a.person_id,
    username: a.username,
    detail: a.detail,
  })
  const addon = (a, i) => {
    const trust = torrents.trustOf(a.key)
    return {
      id: a.key,
      name: addonName(a),
      manifestUrl: a.url,
      enabled: a.enabled,
      position: i + 1,
      lastCheckedAt: iso(a.checkedAt),
      lastError: a.problem ?? null,
      // Said by its manifest, or shown by torrents it has put up for review.
      offersTorrents: Boolean(a.manifest.behaviorHints?.p2p) || torrents.hasOffered(a.key),
      torrentsTrusted: Boolean(trust),
      torrentLicence: trust?.licence ?? null,
    }
  }
  // Trust belongs to one add-on at one address, so it goes when that add-on does, including
  // when a new setup of it replaces the old address.
  const dropTrustOfGone = (before, after) => {
    const kept = new Set(after.map((a) => a.key))
    for (const a of before) if (!kept.has(a.key)) torrents.distrust(a.key, addonName(a))
  }
  const version = async () => {
    const text = await fs.readFile(join(config.catalogue, 'watcher.db.json'), 'utf8').catch(() => null)
    return text ? JSON.parse(text).version : null
  }
  const paged = (rows, shape) => ({
    items: rows.slice(0, PAGE).map(shape),
    next: rows.length > PAGE ? String(rows[PAGE - 1].rowid) : null,
  })
  const needPerson = (id) => {
    const user = accounts.userBy('id', id)
    if (!user) throw notFound('Person')
    return user
  }
  const deps = () => ({ store, net, now: clock() })
  const needAddon = async (id) => {
    const list = await readAddons(store)
    const at = list.findIndex((a) => a.key === id)
    if (at < 0) throw notFound('Add-on')
    return addon(list[at], at)
  }

  const routes = [
    ['GET', /^\/health$/, async () =>
      json({
        ok: true,
        version: config.version,
        catalogueVersion: await version(),
        uptimeSeconds: Math.round((clock() - started) / 1000),
      })],
    ['GET', /^\/overview$/, async () => {
      const count = (sql, ...args) => db.prepare(`SELECT count(*) n FROM ${sql}`).get(...args).n
      return json({
        people: count('users'),
        active: count("users WHERE status = 'active'"),
        disabled: count("users WHERE status = 'disabled'"),
        openInvites: count(
          'invites WHERE used_at IS NULL AND revoked_at IS NULL AND expires_at > ?',
          clock()
        ),
        linkedPcs: count("devices WHERE slot = 'pc'"),
        linkedPhones: count("devices WHERE slot = 'phone'"),
        signIns24h: count("activity WHERE type = 'sign_in' AND at > ?", clock() - 86400000),
        torrentsToReview: torrents.pending(),
        requestsWaiting: requests.waiting(),
        catalogueVersion: await version(),
      })
    }],
    ['GET', /^\/people$/, async (request, _, params) => {
      const q = `%${(params.get('q') ?? '').toLowerCase().replace(/[\\%_]/g, '\\$&')}%`
      const status = params.get('status')
      const rows = db
        .prepare(
          `SELECT rowid, * FROM users WHERE username LIKE ? ESCAPE '\\' AND (? IS NULL OR status = ?)
           AND rowid > ? ORDER BY rowid LIMIT ?`
        )
        .all(q, status, status, cursorOf(params, 0), PAGE + 1)
      return json(paged(rows, person))
    }],
    ['GET', /^\/people\/([\w-]+)$/, async (_, [id]) => json(person(needPerson(id)))],
    ['GET', /^\/people\/([\w-]+)\/activity$/, async (_, [id], params) => {
      needPerson(id)
      return json(activityPage(params, id))
    }],
    ['PATCH', /^\/people\/([\w-]+)$/, async (request, [id]) => {
      needPerson(id)
      const { note } = await readBody(request)
      db.prepare('UPDATE users SET note = ? WHERE id = ?').run(checkText(note, NOTE, 'A note'), id)
      return json(person(needPerson(id)))
    }],
    ['POST', /^\/people\/([\w-]+)\/disable$/, async (request, [id]) => {
      const user = needPerson(id)
      const { reason } = await readBody(request)
      accounts.setStatus(user, 'disabled', checkText(reason, REASON, 'A reason'))
      // Its live streams and its room go now, not when the stream next ends.
      live?.drop(user.id)
      return json(person(needPerson(id)))
    }],
    ['POST', /^\/people\/([\w-]+)\/enable$/, async (_, [id]) => {
      accounts.setStatus(needPerson(id), 'active')
      return json(person(needPerson(id)))
    }],
    ['POST', /^\/people\/([\w-]+)\/reset-code$/, async (_, [id], __, commit) =>
      commit(200, () => {
        const { code, expiresAt } = accounts.createReset(needPerson(id))
        return { code, expiresAt: iso(expiresAt) }
      })],
    ['DELETE', /^\/people\/([\w-]+)$/, async (request, [id]) => {
      const user = needPerson(id)
      const { confirm } = await readBody(request)
      if (confirm !== user.username)
        throw new AccountError(400, 'CONFIRM_MISMATCH', 'The confirmation doesn’t match the username.')
      accounts.remove(user)
      live?.drop(user.id)
      return json({ ok: true })
    }],
    ['DELETE', /^\/people\/([\w-]+)\/devices\/([\w-]+)$/, async (_, [id, deviceId]) => {
      const user = needPerson(id)
      if (!accounts.unlink(user, deviceId)) throw notFound('Device')
      return json(person(user))
    }],
    ['GET', /^\/invites$/, async (_, __, params) => {
      const now = clock()
      const status = {
        open: 'used_at IS NULL AND revoked_at IS NULL AND expires_at > @now',
        used: 'used_at IS NOT NULL',
        revoked: 'revoked_at IS NOT NULL AND used_at IS NULL',
        expired: 'used_at IS NULL AND revoked_at IS NULL AND expires_at <= @now',
      }[params.get('status')] ?? '@now = @now'
      // Newest first, so a new invite is on the first page.
      const cursor = cursorOf(params, Number.MAX_SAFE_INTEGER)
      const rows = db
        .prepare(`SELECT rowid, * FROM invites WHERE (${status}) AND @now = @now AND rowid < @cursor ORDER BY rowid DESC LIMIT @limit`)
        .all({ now, cursor, limit: PAGE + 1 })
      return json(paged(rows, invite))
    }],
    ['POST', /^\/invites$/, async (request, _, __, commit) => {
      const body = await readBody(request)
      return commit(201, () => {
        const { id, code } = accounts.createInvite(body)
        return { invite: invite(db.prepare('SELECT * FROM invites WHERE id = ?').get(id)), code }
      })
    }],
    ['DELETE', /^\/invites\/([\w-]+)$/, async (_, [id]) => {
      const revoked = accounts.revokeInvite(id)
      const row = db.prepare('SELECT * FROM invites WHERE id = ?').get(id)
      if (!row) throw notFound('Invite')
      if (!revoked) throw new AccountError(409, 'INVITE_NOT_OPEN', 'Only open invites can be revoked.')
      return json(invite(row))
    }],
    // Private download links for friends who don't have Watcher yet. The code is shown once,
    // when the link is made; after that only its label and counts are.
    ['GET', /^\/share-links$/, async () => json({ items: shares.list() })],
    ['POST', /^\/share-links$/, async (request, _, __, commit) => {
      const body = await readBody(request)
      return commit(201, () => {
        const { link, code } = shares.create(body)
        return { link, url: `${config.publicUrl}/v1/get/${code}` }
      })
    }],
    ['DELETE', /^\/share-links\/([\w-]+)$/, async (_, [id]) => json(shares.revoke(id))],
    ['GET', /^\/addons$/, async () => json({ items: (await readAddons(store)).map(addon) })],
    ['POST', /^\/addons$/, async (request) => {
      const { manifestUrl } = await readBody(request)
      const before = await readAddons(store)
      const added = await addAddon(manifestUrl, deps())
      dropTrustOfGone(before, await readAddons(store))
      return json(await needAddon(added.key), 201)
    }],
    ['PATCH', /^\/addons\/([\w-]+)$/, async (request, [id]) => {
      const { enabled, position, torrentsTrusted, torrentLicence } = await readBody(request)
      const current = await needAddon(id)
      if (torrentsTrusted === true) torrents.trust(id, current.name, torrentLicence)
      if (torrentsTrusted === false) torrents.distrust(id, current.name)
      if (typeof enabled === 'boolean')
        await changeAddons([id], enabled ? 'on' : 'off', { store })
      if (Number.isInteger(position) && position !== current.position)
        await placeAddon(id, position, { store })
      return json(await needAddon(id))
    }],
    ['POST', /^\/addons\/([\w-]+)\/check$/, async (_, [id]) => {
      await needAddon(id)
      await checkAddon(id, deps())
      return json(await needAddon(id))
    }],
    ['DELETE', /^\/addons\/([\w-]+)$/, async (_, [id]) => {
      await needAddon(id)
      const before = await readAddons(store)
      await changeAddons([id], 'remove', { store })
      dropTrustOfGone(before, await readAddons(store))
      return json({ ok: true })
    }],
    // Torrents the add-ons offered, by decision: pending, approved or rejected.
    ['GET', /^\/torrents$/, async (_, __, params) => {
      const status = params.get('status') ?? 'pending'
      if (!['pending', 'approved', 'rejected'].includes(status))
        throw new AccountError(400, 'INVALID_STATUS', 'Choose pending, approved or rejected.')
      return json(torrents.list(status, cursorOf(params, Number.MAX_SAFE_INTEGER)))
    }],
    ['GET', /^\/torrents\/([0-9a-fA-F]{40})$/, async (_, [hash]) => json(torrents.get(hash))],
    ['PATCH', /^\/torrents\/([0-9a-fA-F]{40})$/, async (request, [hash]) =>
      json(torrents.decide(hash, await readBody(request)))],
    ['GET', /^\/torrent-hosts$/, async () => json({ items: torrents.hosts() })],
    ['POST', /^\/torrent-hosts$/, async (request) =>
      json(torrents.addHost(await readBody(request)), 201)],
    ['DELETE', /^\/torrent-hosts\/([a-z0-9.-]+)$/i, async (_, [host]) => {
      torrents.removeHost(host)
      return json({ ok: true })
    }],
    // Titles people asked for (requests.js), by status: asked (the default), approved,
    // declined, added or all, newest first, each with who asked and their notes.
    ['GET', /^\/requests$/, async (_, __, params) =>
      json(requests.list(params.get('status') ?? 'asked', cursorOf(params, Number.MAX_SAFE_INTEGER)))],
    // { action: 'approve', 'decline' or 'done', note }: the note is shown to whoever asked.
    ['PATCH', /^\/requests\/([\w-]+)$/, async (request, [id]) =>
      json(requests.act(id, await readBody(request)))],
    // Names linked by hand to titles (action 'link' above), as the daily build reads them.
    ['GET', /^\/hand-names$/, async () => json({ items: requests.handNames() })],
    ['POST', /^\/requests\/check$/, async () => json({ added: await requests.checkCatalogue({ strict: true }) })],
    // Titles the apps leave out for having no source (hidden.js): what the admin hid and showed
    // anyway, and what the source check found none for. Each change reaches the apps in seconds.
    ['GET', /^\/hidden$/, async () => json(await hidden.overview())],
    ['GET', /^\/hidden\/check$/, async (_, __, params) =>
      json(await hidden.checkList(params.get('q'), cursorOf(params, 0)))],
    // { slug, reason }: "Hide (no source)".
    ['POST', /^\/hidden$/, async (request) => json(await hidden.set(await readBody(request), 'hide'), 201)],
    // { slug, reason }: "Show anyway", against the source check.
    ['POST', /^\/hidden\/shown$/, async (request) => json(await hidden.set(await readBody(request), 'show'), 201)],
    // "Show again", or the source check's word again for a title shown anyway.
    ['DELETE', /^\/hidden\/([a-z0-9-]+)$/, async (_, [slug]) => json(hidden.remove(slug))],
    // Titles of the served catalogue by name (or slug), for picking one to hide.
    ['GET', /^\/titles$/, async (_, __, params) => json(await hidden.search(params.get('q')))],
    ['GET', /^\/activity$/, async (_, __, params) => json(activityPage(params))],
    ['POST', /^\/limits\/clear$/, async () => json({ cleared: await store.clearLimits() })],
  ]

  function activityPage(params, person = params.get('personId')) {
    const type = params.get('type')
    const cursor = cursorOf(params, Number.MAX_SAFE_INTEGER)
    const rows = db
      .prepare(
        `SELECT id rowid, * FROM activity WHERE id < ? AND (? IS NULL OR type = ?)
         AND (? IS NULL OR person_id = ?) ORDER BY id DESC LIMIT ?`
      )
      .all(cursor, type, type, person ?? null, person ?? null, PAGE + 1)
    return paged(rows, activity)
  }

  // A failure becomes an answer here, so a refused write is kept and repeated like any other.
  async function answer(run) {
    try {
      return await run()
    } catch (error) {
      if (error instanceof AccountError) return fail(error.status, error.code, error.message)
      if (error instanceof AddonError) return fail(400, 'ADDON', error.message)
      console.error('admin api:', error?.message)
      return fail(500, 'INTERNAL', 'Something went wrong.')
    }
  }

  return async function handle(request) {
    // Fails closed: with no token configured, nothing here answers.
    const token = request.headers.get('x-watcher-dashboard-token')
    if (!config.adminToken || !token || !sameToken(token, config.adminToken))
      return fail(401, 'UNAUTHORIZED', 'Unauthorised.')
    const url = new URL(request.url)
    if (!url.pathname.startsWith('/admin/v1/')) return fail(404, 'NOT_FOUND', 'Not found.')
    const path = url.pathname.slice('/admin/v1'.length)
    for (const [method, pattern, run] of routes) {
      const match = request.method === method && pattern.exec(path)
      if (!match) continue
      const action = (commit) =>
        answer(() => run(request, match.slice(1), url.searchParams, commit))
      return method === 'GET' ? action() : answer(() => once(request, path + url.search, action))
    }
    return fail(404, 'NOT_FOUND', 'Not found.')
  }
}
