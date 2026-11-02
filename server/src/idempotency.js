// Makes an admin write safe to send twice. The dashboard repeats a write with the same key
// when it never saw the answer, so the first answer is kept and given again, and the action
// runs once. Answers can hold invite and reset codes, which the service otherwise keeps only
// as hashes, so they're stored sealed, and a key is stored only as its hash.
import { createCipheriv, createDecipheriv, createHash, hkdfSync, randomBytes } from 'node:crypto'

import { AccountError } from './accounts.js'
import { json } from './viewer.js'

const KEY = /^[A-Za-z0-9_-]{8,128}$/
const KEEP_MS = 24 * 60 * 60 * 1000
const PURPOSE = 'watcher-admin-idempotency-v1'
const TAG_BYTES = 16
const sha = (...parts) => {
  const hash = createHash('sha256')
  for (const part of parts) hash.update(part)
  return hash.digest('hex')
}
const reused = () =>
  new AccountError(422, 'IDEMPOTENCY_KEY_REUSED', 'That idempotency key was used for a different request.')

export function idempotency({ db, secret, clock = Date.now }) {
  const sealKey = Buffer.from(hkdfSync('sha256', secret, '', PURPOSE, 32))
  const find = db.prepare('SELECT * FROM idempotency WHERE key = ? AND expires_at > ?')
  // An expired entry can still be here until the next tidy, so this replaces it.
  const put = db.prepare(
    `INSERT INTO idempotency VALUES (?,?,?,?,?) ON CONFLICT (key) DO UPDATE SET
       request = excluded.request, status = excluded.status,
       response = excluded.response, expires_at = excluded.expires_at`
  )
  const running = new Map()

  // A sealed answer is tied to its own entry, so it can't be moved to another.
  const context = (key, request, status) => Buffer.from(`${key}:${request}:${status}`)
  function seal(text, context) {
    const iv = randomBytes(12)
    const cipher = createCipheriv('aes-256-gcm', sealKey, iv).setAAD(context)
    const sealed = Buffer.concat([cipher.update(text, 'utf8'), cipher.final()])
    return [iv, cipher.getAuthTag(), sealed].map((b) => b.toString('base64url')).join('.')
  }
  function unseal(stored, context) {
    const [iv, tag, sealed] = stored.split('.').map((p) => Buffer.from(p, 'base64url'))
    const decipher = createDecipheriv('aes-256-gcm', sealKey, iv, { authTagLength: TAG_BYTES })
    decipher.setAAD(context).setAuthTag(tag)
    return Buffer.concat([decipher.update(sealed), decipher.final()]).toString('utf8')
  }

  const save = (key, request, status, text) =>
    put.run(key, request, status, seal(text, context(key, request, status)), clock() + KEEP_MS)
  // Throws if it can't be read, so the caller answers 500 and the action isn't run again.
  const recall = ({ key, request, status, response }) => ({
    status,
    text: unseal(response, context(key, request, status)),
  })
  const reply = ({ status, text }) => json(JSON.parse(text), status)

  // Runs the action and keeps its answer. A 5xx isn't kept, so it can be tried again.
  async function perform(key, request, action) {
    let kept = false
    // For an answer that must not outlive the action or the other way round: both are written
    // together. `make` must be synchronous, as the one connection is shared with every handler.
    const commit = (status, make) => {
      db.exec('BEGIN IMMEDIATE')
      try {
        const body = make()
        save(key, request, status, JSON.stringify(body))
        db.exec('COMMIT')
        kept = true
        return json(body, status)
      } catch (error) {
        db.exec('ROLLBACK')
        throw error
      }
    }
    const response = await action(commit)
    const answer = { status: response.status, text: await response.text() }
    if (kept || answer.status >= 500) return answer
    try {
      save(key, request, answer.status, answer.text)
    } catch (error) {
      // The action is done, so the admin still gets its answer. A repeat would run it again.
      console.error('admin api: an answer could not be kept:', error?.message)
    }
    return answer
  }

  return async function once(incoming, target, action) {
    const given = incoming.headers.get('idempotency-key')
    if (given === null)
      throw new AccountError(400, 'IDEMPOTENCY_KEY_REQUIRED', 'Writes need an idempotency-key header.')
    if (!KEY.test(given))
      throw new AccountError(400, 'IDEMPOTENCY_KEY_INVALID', 'That idempotency key isn’t valid.')
    const body = Buffer.from(await incoming.clone().arrayBuffer())
    const key = sha(given)
    const request = sha(`${incoming.method}\n${target}\n`, body)

    // No await from here until `running` is set, so two requests with one key can't both start.
    const started = running.get(key)
    if (started) {
      if (started.request !== request) throw reused()
      return reply(await started.answer)
    }
    const stored = find.get(key, clock())
    if (stored) {
      if (stored.request !== request) throw reused()
      return reply(recall(stored))
    }
    const answer = perform(key, request, action)
    running.set(key, { request, answer })
    try {
      return reply(await answer)
    } finally {
      running.delete(key)
    }
  }
}
