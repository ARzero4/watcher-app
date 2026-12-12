// Accounts: invites, passwords and devices. An account is locked to one PC and one phone.
// The first of each to sign in is linked, and only the admin can unlink it. A hardware ID is
// stored only as a keyed hash, so a leaked database doesn't reveal it.
import { createHash, createHmac, randomBytes, randomUUID, scrypt, timingSafeEqual } from 'node:crypto'
import { promisify } from 'node:util'

import { ownList } from './addons.js'
import { keysFrom } from './keys.js'

const SCRYPT = { N: 2 ** 15, r: 8, p: 1, maxmem: 64 * 1024 * 1024 }
const KEY_BYTES = 32
const MINUTE = 60 * 1000
const DAY = 24 * 60 * MINUTE
export const SESSION_MS = 10 * MINUTE
const RENEWAL_MS = 90 * DAY
// How long the token a renewal replaced still works, for an app whose reply was lost, until the
// app uses the session that renewal gave. A day, so a computer that slept or lost its connection
// just as the reply was on its way still gets back in when it wakes.
const RENEWAL_GRACE_MS = DAY
const RESET_MS = DAY
// How often a device's app version is written down again while it stays the same.
const APP_SEEN_MS = 10 * MINUTE
// How long after an invite is used a lost sign-up reply can still be recovered.
const SIGN_UP_RETRY_MS = DAY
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
// Runs at most [most] jobs at a time; the rest wait their turn, in order. Past [waitMost]
// waiting, a new one is turned away as busy rather than queued.
export function gate(most, waitMost = Infinity) {
  let running = 0
  const waiting = []
  return {
    get running() {
      return running
    },
    get waiting() {
      return waiting.length
    },
    async run(work) {
      if (running < most) running++
      else if (waiting.length >= waitMost)
        throw Object.assign(new AccountError(429, 'TOO_MANY', 'Too many sign-ins at once. Try again in a moment.'), { retryAfter: 5 })
      // A job that ends hands its place straight to the next, so running never goes over.
      else await new Promise((go) => waiting.push(go))
      try {
        return await work()
      } finally {
        const next = waiting.shift()
        if (next) next()
        else running--
      }
    },
  }
}

// Password checks and hashes, a few at a time for the whole service. Each takes 32 MB and one
// of Node's 16 pool threads, which DNS lookups and files need too, so a burst of sign-ins (also
// for names that don't exist, as those are checked against DUMMY) would otherwise fill the
// container's 512 MB and stall everything else.
export const passwordChecks = gate(2, 64)
const deriveNow = promisify(scrypt)
const derive = (...args) => passwordChecks.run(() => deriveNow(...args))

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

// A username as it's stored, or null when it can't be one. Limits count by this too.
export function usernameOf(value) {
  const name = String(value ?? '').trim().toLowerCase()
  return USERNAME.test(name) ? name : null
}

function checkUsername(value) {
  const name = usernameOf(value)
  if (!name)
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

const SYNC = { list: 5000, progress: 20000, key: 200 }
const PROGRESS_FIELDS = new Set(['time', 'duration', 'updated'])
const isPlain = (v) => Boolean(v) && typeof v === 'object' && !Array.isArray(v)
const badSync = (part) => new AccountError(400, 'BAD_SYNC', `That ${part} couldn’t be saved.`)

// What an app saves on the account: My list, watch progress and the chosen country, each
// checked, so one broken app can't fill the account or break its other device. A part that's
// left out is saved empty, as before.
function checkSync(sync) {
  if (!isPlain(sync) || Object.keys(sync).some((k) => !['list', 'progress', 'region'].includes(k)))
    throw badSync('synced data')
  const list = sync.list ?? []
  if (
    !Array.isArray(list) ||
    list.length > SYNC.list ||
    !list.every((s) => typeof s === 'string' && s.length > 0 && s.length <= SYNC.key)
  )
    throw badSync('list')
  const progress = sync.progress ?? {}
  if (!isPlain(progress) || Object.keys(progress).length > SYNC.progress) throw badSync('progress')
  for (const [key, entry] of Object.entries(progress)) {
    if (!key || key.length > SYNC.key || !isPlain(entry)) throw badSync('progress')
    for (const [field, n] of Object.entries(entry))
      if (!PROGRESS_FIELDS.has(field) || typeof n !== 'number' || !Number.isFinite(n) || n < 0)
        throw badSync('progress')
  }
  const region = sync.region ?? 'IN'
  if (typeof region !== 'string' || !/^[A-Z]{2}$/.test(region)) throw badSync('country')
  return { list, progress, region }
}

// The app's version from its `x-watcher-app: <version> <platform>` header, or null.
// A short tag for a stored copy of synced data.
export const syncTag = (text) => sha(String(text)).slice(0, 24)

export function appVersionOf(header) {
  const match = /^([0-9A-Za-z.+-]{1,32}) [a-z]{1,16}$/.exec(String(header ?? '').trim())
  return match ? match[1] : null
}

export function signSession(payload, key) {
  const body = base64(Buffer.from(JSON.stringify(payload)))
  return `${body}.${base64(createHmac('sha256', key).update(body).digest())}`
}

// `keys`: the key sessions are signed with, or a list of those accepted (keys.js).
export function verifySession(token, keys, now) {
  if (typeof token !== 'string' || token.length > 1024) return null
  const [body, signature] = token.split('.')
  if (!body || !signature) return null
  const given = Buffer.from(signature, 'base64url')
  const signedBy = (key) => {
    const expected = createHmac('sha256', key).update(body).digest()
    return given.length === expected.length && timingSafeEqual(given, expected)
  }
  if (!(Array.isArray(keys) ? keys : [keys]).some(signedBy)) return null
  try {
    const payload = JSON.parse(Buffer.from(body, 'base64url').toString())
    return payload.e > now ? payload : null
  } catch {
    return null
  }
}

export function accounts({ db, secret, clock = Date.now, keys = keysFrom(secret, { db, clock }) }) {
  const log = (type, user, detail = null) =>
    db
      .prepare('INSERT INTO activity (at, type, person_id, username, detail) VALUES (?,?,?,?,?)')
      .run(clock(), type, user?.id ?? null, user?.username ?? null, detail)
  const hardwareKey = (hardware) => createHmac('sha256', keys.hardware).update(hardware).digest('hex')
  // As devices linked before the derived keys were stored (keys.js).
  const oldHardwareKey = (hardware) => createHmac('sha256', keys.legacy).update(hardware).digest('hex')
  const userBy = (column, value) => db.prepare(`SELECT * FROM users WHERE ${column} = ?`).get(value)
  const signedOut = () => new AccountError(401, 'SIGNED_OUT', 'Please sign in again.')
  const disabled = () => new AccountError(403, 'DISABLED', 'This account has been disabled.')
  // Whether a device row holds this hardware id. One stored the old way is stored the new way
  // once it matches.
  const sameHardware = (row, hardware, id = row.device_id ?? row.id) => {
    if (!HARDWARE.test(hardware ?? '')) return false
    const now = hardwareKey(hardware)
    if (row.hardware === now) return true
    if (row.hardware !== oldHardwareKey(hardware)) return false
    db.prepare('UPDATE devices SET hardware = ? WHERE id = ?').run(now, id)
    return true
  }

  // Runs `work` as one write, so nothing it checked can change before it acts. A refusal can
  // carry `record`, activity kept even though the rest is undone.
  function inWrite(work) {
    db.exec('BEGIN IMMEDIATE')
    try {
      const result = work()
      db.exec('COMMIT')
      return result
    } catch (error) {
      db.exec('ROLLBACK')
      error.record?.()
      throw error
    }
  }

  // Links the device if its slot is free. Another device in the slot is refused.
  function link(user, device) {
    const hardware = hardwareKey(device.hardware)
    const held = db
      .prepare('SELECT * FROM devices WHERE user_id = ? AND slot = ?')
      .get(user.id, device.slot)
    if (held && !sameHardware(held, device.hardware, held.id)) {
      const error = new AccountError(
        403,
        'DEVICE_LIMIT',
        device.slot === 'pc'
          ? 'This account is linked to another PC. Ask the admin to move it.'
          : 'This account is linked to another phone. Ask the admin to move it.'
      )
      error.record = () => log('device_refused', user, `${device.platform}: ${device.label}`)
      // The device holding the slot, so the app can name it (the admin unlinks it).
      error.extra = { device: held.label ?? null }
      throw error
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

  // Notes the app version a device runs, from the header the apps send. Older apps send none.
  function noteApp(deviceId, app, known) {
    const version = appVersionOf(app)
    if (!version) return
    if (known && version === known.app_version && clock() - known.app_seen_at < APP_SEEN_MS) return
    db.prepare('UPDATE devices SET app_version = ?, app_seen_at = ? WHERE id = ?').run(
      version,
      clock(),
      deviceId
    )
  }

  // Ends a device's renewals, including the token its last renewal replaced, and its sessions
  // too: '' matches no session, where NULL is a device from before sessions were noted.
  function endRenewals(column, value) {
    const devices = column === 'user_id' ? 'SELECT id FROM devices WHERE user_id = ?' : '?'
    db.prepare(`DELETE FROM renewals WHERE device_id IN (${devices})`).run(value)
    db.prepare(
      `UPDATE devices SET renewal_previous = NULL, renewal_session = NULL, session_nonce = '',
         session_previous = NULL, renewal_dropped = NULL WHERE ${column} = ?`
    ).run(value)
  }

  // A session and a renewal. One renewal lives per device, so a second copy of it stops
  // working. `replaced` is the token a renewal replaced: it still works for RENEWAL_GRACE_MS
  // after `replaced.at`, in case the answer was lost, until the app uses the new session. The
  // device keeps this session's nonce and the one before, so requests the app sent just before
  // renewing still go through, and nothing older does. A retry (`replaced.retry`) drops the
  // token the first try gave, which the app never saw; it's noted, so that token turning up
  // later shows the retry came from a copy.
  function issue(user, deviceId, replaced = null) {
    const now = clock()
    const renewal = base64(randomBytes(32))
    const nonce = base64(randomBytes(9))
    const dropped = replaced?.retry
      ? (db.prepare('SELECT token FROM renewals WHERE device_id = ?').get(deviceId)?.token ?? null)
      : null
    db.prepare('DELETE FROM renewals WHERE device_id = ?').run(deviceId)
    db.prepare('INSERT INTO renewals VALUES (?,?,?)').run(sha(renewal), deviceId, now + RENEWAL_MS)
    db.prepare(
      `UPDATE devices SET renewal_previous = ?, renewal_rotated_at = ?, renewal_session = ?,
         session_previous = session_nonce, session_nonce = ?, renewal_dropped = ? WHERE id = ?`
    ).run(
      replaced?.token ?? null,
      replaced?.at ?? null,
      replaced ? nonce : null,
      nonce,
      dropped,
      deviceId
    )
    db.prepare('UPDATE users SET last_seen_at = ? WHERE id = ?').run(now, user.id)
    return {
      session: signSession({ u: user.id, d: deviceId, e: now + SESSION_MS, n: nonce }, keys.session),
      sessionExpiresAt: now + SESSION_MS,
      renewal,
      username: user.username,
    }
  }

  async function signIn({ username, password, device }, app) {
    const hardware = checkDevice(device)
    const name = usernameOf(username)
    const user = name ? userBy('username', name) : null
    const matches =
      typeof password === 'string' &&
      password.length <= PASSWORD_MAX &&
      (await samePassword(password, user?.password ?? DUMMY))
    if (!user || !matches) {
      if (user) log('sign_in_refused', user, 'wrong password')
      throw refused()
    }
    // Checked again now the slow hash is done: the account may have changed meanwhile.
    return inWrite(() => {
      const current = userBy('id', user.id)
      if (!current || current.password !== user.password) throw refused()
      if (current.status !== 'active') {
        const error = disabled()
        error.record = () => log('sign_in_refused', current, 'disabled')
        throw error
      }
      const deviceId = link(current, hardware)
      noteApp(deviceId, app)
      log('sign_in', current, `${hardware.platform}: ${hardware.label}`)
      return issue(current, deviceId)
    })
  }

  return {
    // `retry` runs the password check of a sign-up sent again (below) as a sign-in is run, so it
    // counts against the same failure budget (viewer.js's attempt): (username, work) => result.
    async signUp({ invite, username, password, device }, app, { retry = (_, work) => work() } = {}) {
      const name = checkUsername(username)
      const pass = checkPassword(password)
      const hardware = checkDevice(device)
      const row = db.prepare('SELECT * FROM invites WHERE code = ?').get(codeHash(invite))
      // The same sign-up again soon after, most likely because its answer was lost: the invite
      // made this very account, so this signs in to it instead. A wrong password here is a failed
      // sign-in for the account, so guesses through a used invite are limited as sign-ins are.
      if (row?.used_by && row.used_at > clock() - SIGN_UP_RETRY_MS) {
        const made = userBy('id', row.used_by)
        if (made?.username === name) {
          try {
            return await retry(name, () => signIn({ username: name, password: pass, device }, app))
          } catch (error) {
            if (error?.code !== 'BAD_CREDENTIALS') throw error
          }
        }
      }
      if (!row || row.used_by || row.used_at || row.revoked_at || row.expires_at <= clock())
        throw new AccountError(400, 'BAD_INVITE', 'That invite code isn’t valid. Ask for a new one.')
      const taken = () => new AccountError(409, 'USERNAME_TAKEN', 'That username is taken.')
      if (userBy('username', name)) throw taken()
      const hashed = await hashPassword(pass)
      const user = { id: randomUUID(), username: name }
      // Re-checked inside the write, so one invite or name can't make two accounts at once.
      return inWrite(() => {
        if (userBy('username', name)) throw taken()
        const used = db.prepare(
          'UPDATE invites SET used_by = ?, used_at = ? WHERE id = ? AND used_at IS NULL AND revoked_at IS NULL'
        )
        db.prepare('INSERT INTO users (id, username, password, joined_at) VALUES (?,?,?,?)').run(
          user.id,
          name,
          hashed,
          clock()
        )
        if (Number(used.run(user.id, clock(), row.id).changes) !== 1)
          throw new AccountError(400, 'BAD_INVITE', 'That invite code has just been used.')
        const deviceId = link(user, hardware)
        noteApp(deviceId, app)
        log('invite_used', user, row.label)
        return issue(user, deviceId)
      })
    },

    signIn,

    // A fresh session for a device still linked and still holding its current renewal, or the
    // one that renewal replaced, within a day and before the app used what replaced it (its
    // reply was lost). That one once the app has used its new session, or the token a retry
    // dropped, means a copy is in someone else's hands: the device's renewals end, and the admin
    // sees `renewal_reuse`. One that's only too late, its new session never used, is most likely
    // a reply lost long ago: the device signs in again, with no alarm.
    renew({ renewal, hardware }, app) {
      const token = sha(String(renewal ?? ''))
      return inWrite(() => {
        const row = db
          .prepare(
            `SELECT r.expires_at, d.id device_id, d.hardware, u.*
             FROM renewals r JOIN devices d ON d.id = r.device_id JOIN users u ON u.id = d.user_id
             WHERE r.token = ?`
          )
          .get(token)
        const known = (column) =>
          db
            .prepare(
              `SELECT d.id device_id, d.hardware, d.platform, d.label, d.renewal_rotated_at,
                 d.renewal_session, u.*
               FROM devices d JOIN users u ON u.id = d.user_id WHERE d.${column} = ?`
            )
            .get(token)
        const old = row ? null : known('renewal_previous')
        const copied = row || old ? null : known('renewal_dropped')
        if (copied || (old && !old.renewal_session)) {
          const by = copied ?? old
          const error = signedOut()
          error.record = () => {
            endRenewals('id', by.device_id)
            log('renewal_reuse', by, `${by.platform}: ${by.label}`)
          }
          throw error
        }
        if (old && clock() - old.renewal_rotated_at > RENEWAL_GRACE_MS) {
          const error = signedOut()
          error.record = () => endRenewals('id', old.device_id)
          throw error
        }
        const found = row ?? old
        if (!found || (row && row.expires_at <= clock()) || !sameHardware(found, hardware))
          throw signedOut()
        if (found.status !== 'active') throw disabled()
        db.prepare('UPDATE devices SET last_seen_at = ? WHERE id = ?').run(clock(), found.device_id)
        noteApp(found.device_id, app)
        // A retry keeps the first rotation's time, so retries can't stretch the grace.
        return issue(found, found.device_id, {
          token,
          at: row ? clock() : old.renewal_rotated_at,
          retry: !row,
        })
      })
    },

    signOut({ deviceId }) {
      endRenewals('id', deviceId)
    },

    async reset({ username, code, password, device }, app) {
      const pass = checkPassword(password)
      const hardware = checkDevice(device)
      const user = userBy('username', usernameOf(username))
      const row = db.prepare('SELECT * FROM resets WHERE code = ?').get(codeHash(code))
      const badCode = () =>
        new AccountError(400, 'BAD_CODE', 'That reset code isn’t valid. Ask for a new one.')
      if (!user || !row || row.user_id !== user.id || row.expires_at <= clock()) throw badCode()
      if (user.status !== 'active') throw disabled()
      const hashed = await hashPassword(pass)
      // Checked again now the slow hash is done: the code may have been used or replaced, or the
      // account disabled, meanwhile. The device is linked before anything changes, so a refused
      // one leaves the password and the code as they were.
      return inWrite(() => {
        const spent = db
          .prepare('DELETE FROM resets WHERE code = ? AND user_id = ? AND expires_at > ? RETURNING code')
          .get(row.code, user.id, clock())
        if (!spent) throw badCode()
        const current = userBy('id', user.id)
        if (current?.status !== 'active') throw disabled()
        const deviceId = link(current, hardware)
        db.prepare('UPDATE users SET password = ? WHERE id = ?').run(hashed, user.id)
        db.prepare('DELETE FROM resets WHERE user_id = ?').run(user.id)
        // Anything signed in with the old password has to sign in again.
        endRenewals('user_id', user.id)
        noteApp(deviceId, app)
        log('password_reset', current)
        return issue(current, deviceId)
      })
    },

    // A new password chosen in the app, after the current one. Every device signed in with the
    // old one has to sign in again; this one carries on, with a new session. A 400, not a 401, for
    // a wrong current password: the app takes a 401 as being signed out.
    async changePassword({ user, deviceId }, { current, password }) {
      const pass = checkPassword(password)
      const wrong = () =>
        new AccountError(400, 'BAD_CREDENTIALS', 'That isn’t your current password.')
      const before = userBy('id', user.id)
      if (!before || typeof current !== 'string' || !(await samePassword(current, before.password)))
        throw wrong()
      if (current === pass)
        throw new AccountError(400, 'BAD_PASSWORD', 'Choose a password different from the one you have.')
      const hashed = await hashPassword(pass)
      return inWrite(() => {
        // Checked again now the slow hash is done: changed or disabled meanwhile.
        const now = userBy('id', user.id)
        if (now?.status !== 'active') throw disabled()
        if (now.password !== before.password) throw wrong()
        db.prepare('UPDATE users SET password = ? WHERE id = ?').run(hashed, user.id)
        db.prepare('DELETE FROM resets WHERE user_id = ?').run(user.id)
        endRenewals('user_id', user.id)
        log('password_changed', now)
        return issue(now, deviceId)
      })
    },

    // The account behind a session, checked against the database, so disabling, unlinking,
    // signing out and a new password work straight away, without waiting for it to run out.
    who(token, app) {
      const payload = verifySession(token, keys.accepted(keys.session), clock())
      if (!payload) return null
      const user = userBy('id', payload.u)
      const device = db
        .prepare(
          `SELECT id, renewal_session, session_nonce, session_previous, app_version, app_seen_at
           FROM devices WHERE id = ? AND user_id = ?`
        )
        .get(payload.d, payload.u)
      if (user?.status !== 'active' || !device) return null
      // Only the device's current session, or the one its last renewal replaced: signing out or
      // a new password ends the rest now. A device not seen since sessions were noted has none
      // on record, and its session runs out as before.
      const noted = device.session_nonce !== null
      if (noted && payload.n !== device.session_nonce && payload.n !== device.session_previous) return null
      // The app is using the session from its last renewal, so it got that answer, and the
      // token that renewal replaced no longer counts as a retry.
      if (device.renewal_session && payload.n === device.renewal_session)
        db.prepare('UPDATE devices SET renewal_session = NULL WHERE id = ?').run(device.id)
      noteApp(device.id, app, device)
      return { user, deviceId: device.id }
    },

    // The account's copy, with a tag that changes whenever it does.
    readSync(user) {
      const text = db.prepare('SELECT sync FROM users WHERE id = ?').get(user.id)?.sync ?? '{}'
      return { sync: JSON.parse(text), tag: syncTag(text) }
    },
    // Saved only if the copy is still the one the app read (`tag`, when it sends one), so the
    // PC and the phone sending at once can't undo each other: the second is told to read the
    // newer copy, take it in and send again. Older apps send no tag, and are saved as before.
    writeSync(user, sync, tag = null) {
      const value = checkSync(sync)
      const text = JSON.stringify(value)
      // Read and written with nothing in between: both are synchronous.
      const now = db.prepare('SELECT sync FROM users WHERE id = ?').get(user.id)?.sync ?? '{}'
      if (tag !== null && tag !== syncTag(now))
        throw new AccountError(412, 'SYNC_CHANGED', 'The account’s copy changed meanwhile.')
      db.prepare('UPDATE users SET sync = ? WHERE id = ?').run(text, user.id)
      return { sync: value, tag: syncTag(text) }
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
    // Whether an invite or reset code is worth going on with, without using it, for the apps'
    // code boxes: valid (and for how many more days), used, expired, or not one at all. A
    // withdrawn invite reads as unknown.
    checkCode(kind, code) {
      const now = clock()
      const left = (until) => ({ state: 'valid', days: Math.max(1, Math.ceil((until - now) / DAY)) })
      if (kind === 'reset') {
        const row = db.prepare('SELECT expires_at FROM resets WHERE code = ?').get(codeHash(code))
        if (!row) return { state: 'unknown' }
        return row.expires_at <= now ? { state: 'expired' } : left(row.expires_at)
      }
      const row = db
        .prepare('SELECT used_at, revoked_at, expires_at FROM invites WHERE code = ?')
        .get(codeHash(code))
      if (!row || row.revoked_at) return { state: 'unknown' }
      if (row.used_at) return { state: 'used' }
      return row.expires_at <= now ? { state: 'expired' } : left(row.expires_at)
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
      if (status === 'disabled') endRenewals('user_id', user.id)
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
    // The account and what's kept for it alone: its devices, renewals and resets go with it
    // (the database's own links), and its own add-on list here.
    remove(user) {
      db.prepare('DELETE FROM users WHERE id = ?').run(user.id)
      db.prepare('DELETE FROM kv WHERE key = ?').run(ownList(user.id))
      log('account_deleted', user)
    },
    userBy,
  }
}
