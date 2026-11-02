// Accounts: invites, passwords and devices. An account is locked to one PC and one phone.
// The first of each to sign in is linked, and only the admin can unlink it. A hardware ID is
// stored only as a keyed hash, so a leaked database doesn't reveal it.
import { createHash, createHmac, randomBytes, randomUUID, scrypt, timingSafeEqual } from 'node:crypto'
import { promisify } from 'node:util'

const derive = promisify(scrypt)
const SCRYPT = { N: 2 ** 15, r: 8, p: 1, maxmem: 64 * 1024 * 1024 }
const KEY_BYTES = 32
const MINUTE = 60 * 1000
const DAY = 24 * 60 * MINUTE
export const SESSION_MS = 10 * MINUTE
const RENEWAL_MS = 90 * DAY
const RESET_MS = DAY
const INVITE_DAYS = 14
const MAX_INVITE_DAYS = 90
const PASSWORD_MIN = 10
const PASSWORD_MAX = 200
const USERNAME = /^[a-z0-9_-]{3,24}$/
const HARDWARE = /^[a-f0-9]{64}$/
const SLOTS = { windows: 'pc', mac: 'pc', linux: 'pc', android: 'phone' }
const LABEL = 60
// No 0, O, 1, I or L, so a code survives being read out.
const ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'

export class AccountError extends Error {
  constructor(status, code, message) {
    super(message)
    this.status = status
    this.code = code
  }
}

const refused = () =>
  new AccountError(401, 'BAD_CREDENTIALS', 'That username or password isn’t right.')
const sha = (text) => createHash('sha256').update(text).digest('hex')
const base64 = (buffer) => buffer.toString('base64url')

function makeCode(groups = 4, size = 4) {
  const bytes = randomBytes(groups * size * 2)
  let code = ''
  for (let i = 0; code.length < groups * size; i++) {
    if (bytes[i] < 248) code += ALPHABET[bytes[i] % 31]
    if (i === bytes.length - 1) return makeCode(groups, size)
  }
  return code.match(new RegExp(`.{${size}}`, 'g')).join('-')
}
const cleanCode = (text) => String(text ?? '').toUpperCase().replace(/[^A-Z0-9]/g, '')
const codeHash = (text) => sha(cleanCode(text))

async function hashPassword(password) {
  const salt = randomBytes(16)
  const key = await derive(password, salt, KEY_BYTES, SCRYPT)
  return `scrypt$${SCRYPT.N}$${base64(salt)}$${base64(key)}`
}

async function samePassword(password, stored) {
  const [, n, salt, key] = stored.split('$')
  const expected = Buffer.from(key, 'base64url')
  const actual = await derive(password, Buffer.from(salt, 'base64url'), expected.length, {
    ...SCRYPT,
    N: Number(n),
  })
  return timingSafeEqual(actual, expected)
}
// Takes as long as a real check, so a timing can't reveal whether a username exists.
const DUMMY = await hashPassword(randomBytes(16).toString('hex'))

function checkUsername(value) {
  const name = String(value ?? '').trim().toLowerCase()
  if (!USERNAME.test(name))
    throw new AccountError(
      400,
      'BAD_USERNAME',
      'Usernames are 3 to 24 letters, numbers, dashes or underscores.'
    )
  return name
}
function checkPassword(value) {
  if (typeof value !== 'string' || value.length < PASSWORD_MIN || value.length > PASSWORD_MAX)
    throw new AccountError(400, 'BAD_PASSWORD', `Passwords need at least ${PASSWORD_MIN} characters.`)
  return value
}
function checkDevice(device) {
  const slot = SLOTS[device?.platform]
  if (!slot || !HARDWARE.test(device?.hardware ?? ''))
    throw new AccountError(400, 'BAD_DEVICE', 'This device couldn’t be identified.')
  const label = String(device.label ?? '').trim().slice(0, LABEL) || `${device.platform} device`
  return { slot, platform: device.platform, label, hardware: device.hardware }
}

// Optional text from the admin. Too long is refused, not cut, so what's saved is what was sent.
export function checkText(value, limit, name) {
  if (value === undefined || value === null || value === '') return null
  if (typeof value !== 'string') throw new AccountError(400, 'BAD_REQUEST', 'Bad request.')
  if (value.length > limit)
    throw new AccountError(400, 'TOO_LONG', `${name} can be up to ${limit} characters.`)
  return value
}

export function signSession(payload, secret) {
  const body = base64(Buffer.from(JSON.stringify(payload)))
  return `${body}.${base64(createHmac('sha256', secret).update(body).digest())}`
}

export function verifySession(token, secret, now) {
  if (typeof token !== 'string' || token.length > 1024) return null
  const [body, signature] = token.split('.')
  if (!body || !signature) return null
  const expected = createHmac('sha256', secret).update(body).digest()
  const given = Buffer.from(signature, 'base64url')
  if (given.length !== expected.length || !timingSafeEqual(given, expected)) return null
  try {
    const payload = JSON.parse(Buffer.from(body, 'base64url').toString())
    return payload.e > now ? payload : null
  } catch {
    return null
  }
}

export function accounts({ db, secret, clock = Date.now }) {
  const log = (type, user, detail = null) =>
    db
      .prepare('INSERT INTO activity (at, type, person_id, username, detail) VALUES (?,?,?,?,?)')
      .run(clock(), type, user?.id ?? null, user?.username ?? null, detail)
  const hardwareKey = (hardware) => createHmac('sha256', secret).update(hardware).digest('hex')
  const userBy = (column, value) => db.prepare(`SELECT * FROM users WHERE ${column} = ?`).get(value)

  // Links the device if its slot is free. Another device in the slot is refused.
  function link(user, device) {
    const hardware = hardwareKey(device.hardware)
    const held = db
      .prepare('SELECT * FROM devices WHERE user_id = ? AND slot = ?')
      .get(user.id, device.slot)
    if (held && held.hardware !== hardware) {
      log('device_refused', user, `${device.platform}: ${device.label}`)
      throw new AccountError(
        403,
        'DEVICE_LIMIT',
        device.slot === 'pc'
          ? 'This account is linked to another PC. Ask the admin to move it.'
          : 'This account is linked to another phone. Ask the admin to move it.'
      )
    }
    if (held) {
      db.prepare('UPDATE devices SET platform = ?, label = ?, last_seen_at = ? WHERE id = ?').run(
        device.platform,
        device.label,
        clock(),
        held.id
      )
      return held.id
    }
    const id = randomUUID()
    db.prepare(
      'INSERT INTO devices (id, user_id, slot, platform, label, hardware, linked_at, last_seen_at) VALUES (?,?,?,?,?,?,?,?)'
    ).run(id, user.id, device.slot, device.platform, device.label, hardware, clock(), clock())
    log('device_linked', user, `${device.platform}: ${device.label}`)
    return id
  }

  function issue(user, deviceId) {
    const now = clock()
    const renewal = base64(randomBytes(32))
    // One live renewal per device, so a second copy of it stops working.
    db.prepare('DELETE FROM renewals WHERE device_id = ?').run(deviceId)
    db.prepare('INSERT INTO renewals VALUES (?,?,?)').run(sha(renewal), deviceId, now + RENEWAL_MS)
    db.prepare('UPDATE users SET last_seen_at = ? WHERE id = ?').run(now, user.id)
    return {
      session: signSession({ u: user.id, d: deviceId, e: now + SESSION_MS }, secret),
      sessionExpiresAt: now + SESSION_MS,
      renewal,
      username: user.username,
    }
  }

  return {
    async signUp({ invite, username, password, device }) {
      const name = checkUsername(username)
      const pass = checkPassword(password)
      const hardware = checkDevice(device)
      const row = db.prepare('SELECT * FROM invites WHERE code = ?').get(codeHash(invite))
      if (!row || row.used_by || row.used_at || row.revoked_at || row.expires_at <= clock())
        throw new AccountError(400, 'BAD_INVITE', 'That invite code isn’t valid. Ask for a new one.')
      if (userBy('username', name))
        throw new AccountError(409, 'USERNAME_TAKEN', 'That username is taken.')
      const hashed = await hashPassword(pass)
      const user = { id: randomUUID(), username: name }
      db.exec('BEGIN IMMEDIATE')
      try {
        // Re-checked inside the write, so one invite can't make two accounts at once.
        const used = db
          .prepare('UPDATE invites SET used_by = ?, used_at = ? WHERE id = ? AND used_at IS NULL')
        db.prepare('INSERT INTO users (id, username, password, joined_at) VALUES (?,?,?,?)').run(
          user.id,
          name,
          hashed,
          clock()
        )
        if (Number(used.run(user.id, clock(), row.id).changes) !== 1)
          throw new AccountError(400, 'BAD_INVITE', 'That invite code has just been used.')
        const deviceId = link(user, hardware)
        log('invite_used', user, row.label)
        const answer = issue(user, deviceId)
        db.exec('COMMIT')
        return answer
      } catch (error) {
        db.exec('ROLLBACK')
        throw error
      }
    },

    async signIn({ username, password, device }) {
      const hardware = checkDevice(device)
      const name = String(username ?? '').trim().toLowerCase()
      const user = USERNAME.test(name) ? userBy('username', name) : null
      const matches =
        typeof password === 'string' &&
        password.length <= PASSWORD_MAX &&
        (await samePassword(password, user?.password ?? DUMMY))
      if (!user || !matches) {
        if (user) log('sign_in_refused', user, 'wrong password')
        throw refused()
      }
      if (user.status !== 'active') {
        log('sign_in_refused', user, 'disabled')
        throw new AccountError(403, 'DISABLED', 'This account has been disabled.')
      }
      const deviceId = link(user, hardware)
      log('sign_in', user, `${hardware.platform}: ${hardware.label}`)
      return issue(user, deviceId)
    },

    // A fresh session for a device still linked and still holding its current renewal.
    renew({ renewal, hardware }) {
      const row = db
        .prepare(
          `SELECT r.expires_at, d.id device_id, d.hardware, u.*
           FROM renewals r JOIN devices d ON d.id = r.device_id JOIN users u ON u.id = d.user_id
           WHERE r.token = ?`
        )
        .get(sha(String(renewal ?? '')))
      if (
        !row ||
        row.expires_at <= clock() ||
        !HARDWARE.test(hardware ?? '') ||
        row.hardware !== hardwareKey(hardware)
      )
        throw new AccountError(401, 'SIGNED_OUT', 'Please sign in again.')
      if (row.status !== 'active')
        throw new AccountError(403, 'DISABLED', 'This account has been disabled.')
      db.prepare('UPDATE devices SET last_seen_at = ? WHERE id = ?').run(clock(), row.device_id)
      return issue(row, row.device_id)
    },

    signOut({ deviceId }) {
      db.prepare('DELETE FROM renewals WHERE device_id = ?').run(deviceId)
    },

    async reset({ username, code, password, device }) {
      const pass = checkPassword(password)
      const hardware = checkDevice(device)
      const user = userBy('username', String(username ?? '').trim().toLowerCase())
      const row = db.prepare('SELECT * FROM resets WHERE code = ?').get(codeHash(code))
      if (!user || !row || row.user_id !== user.id || row.expires_at <= clock())
        throw new AccountError(400, 'BAD_CODE', 'That reset code isn’t valid. Ask for a new one.')
      if (user.status !== 'active')
        throw new AccountError(403, 'DISABLED', 'This account has been disabled.')
      const hashed = await hashPassword(pass)
      db.prepare('UPDATE users SET password = ? WHERE id = ?').run(hashed, user.id)
      db.prepare('DELETE FROM resets WHERE user_id = ?').run(user.id)
      // Anything signed in with the old password has to sign in again.
      db.prepare(
        'DELETE FROM renewals WHERE device_id IN (SELECT id FROM devices WHERE user_id = ?)'
      ).run(user.id)
      log('password_reset', user)
      return issue(user, link(user, hardware))
    },

    // The account behind a session, checked against the database, so disabling or unlinking
    // works straight away, without waiting for the session to run out.
    who(token) {
      const payload = verifySession(token, secret, clock())
      if (!payload) return null
      const user = userBy('id', payload.u)
      const device = db
        .prepare('SELECT id FROM devices WHERE id = ? AND user_id = ?')
        .get(payload.d, payload.u)
      return user?.status === 'active' && device ? { user, deviceId: device.id } : null
    },

    readSync: (user) => JSON.parse(user.sync),
    writeSync(user, sync) {
      const value = {
        list: Array.isArray(sync?.list) ? sync.list.filter((s) => typeof s === 'string') : [],
        progress: sync?.progress && typeof sync.progress === 'object' ? sync.progress : {},
        region: typeof sync?.region === 'string' ? sync.region.slice(0, 2) : 'IN',
      }
      db.prepare('UPDATE users SET sync = ? WHERE id = ?').run(JSON.stringify(value), user.id)
      return value
    },

    // For the admin.
    createInvite({ label, expiresInDays: days = INVITE_DAYS } = {}) {
      if (!Number.isInteger(days) || days < 1 || days > MAX_INVITE_DAYS)
        throw new AccountError(400, 'INVALID_EXPIRY', `Invites last 1 to ${MAX_INVITE_DAYS} whole days.`)
      const name = checkText(label, LABEL, 'A label')
      const code = makeCode()
      const id = randomUUID()
      const now = clock()
      db.prepare(
        'INSERT INTO invites (id, code, label, created_at, expires_at) VALUES (?,?,?,?,?)'
      ).run(id, codeHash(code), name, now, now + days * DAY)
      log('invite_created', null, name)
      return { id, code }
    },
    revokeInvite(id) {
      const now = clock()
      const done = db
        .prepare(
          `UPDATE invites SET revoked_at = ? WHERE id = ? AND used_at IS NULL AND revoked_at IS NULL
           AND expires_at > ? RETURNING label`
        )
        .get(now, id, now)
      if (done) log('invite_revoked', null, done.label)
      return Boolean(done)
    },
    createReset(user) {
      const code = makeCode()
      db.prepare('DELETE FROM resets WHERE user_id = ?').run(user.id)
      db.prepare('INSERT INTO resets VALUES (?,?,?)').run(codeHash(code), user.id, clock() + RESET_MS)
      log('reset_code_created', user)
      return { code, expiresAt: clock() + RESET_MS }
    },
    setStatus(user, status, reason) {
      db.prepare('UPDATE users SET status = ? WHERE id = ?').run(status, user.id)
      if (status === 'disabled')
        db.prepare(
          'DELETE FROM renewals WHERE device_id IN (SELECT id FROM devices WHERE user_id = ?)'
        ).run(user.id)
      log(status === 'active' ? 'account_enabled' : 'account_disabled', user, reason ?? null)
    },
    unlink(user, deviceId) {
      const device = db
        .prepare('SELECT * FROM devices WHERE id = ? AND user_id = ?')
        .get(deviceId, user.id)
      if (!device) return false
      db.prepare('DELETE FROM devices WHERE id = ?').run(deviceId)
      log('device_unlinked', user, `${device.platform}: ${device.label}`)
      return true
    },
    remove(user) {
      db.prepare('DELETE FROM users WHERE id = ?').run(user.id)
      log('account_deleted', user)
    },
    userBy,
  }
}
