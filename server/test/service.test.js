import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { beforeEach, test } from 'node:test'

import { build } from '../src/main.js'

const TOKEN = 'a'.repeat(40)
const pc = (n = 'a') => ({ platform: 'windows', label: 'Desk', hardware: n.repeat(64) })
const phone = (n = 'b') => ({ platform: 'android', label: 'Pixel', hardware: n.repeat(64) })
const DAY = 24 * 60 * 60 * 1000

let s, dir, net, now
const clock = () => now ?? Date.now()
const settings = () => ({
  WATCHER_TOKEN_SECRET: 'b'.repeat(40),
  WATCHER_DASHBOARD_SERVICE_TOKEN: TOKEN,
  WATCHER_DB: join(dir, 'server.db'),
  WATCHER_CATALOGUE: join(dir, 'catalogue'),
  WATCHER_ART: join(dir, 'art'),
})
const viewer = (method, path, body, headers = {}) =>
  s.viewer(new Request(`http://service${path}`, {
    method,
    headers: { ...(body ? { 'content-type': 'application/json' } : {}), ...headers },
    body: body ? JSON.stringify(body) : undefined,
  }))
const admin = (method, path, body, token = TOKEN, key = method === 'GET' ? null : randomUUID()) =>
  s.admin(new Request(`http://service/admin/v1${path}`, {
    method,
    headers: {
      ...(body ? { 'content-type': 'application/json' } : {}),
      ...(token ? { 'x-watcher-dashboard-token': token } : {}),
      ...(key !== null ? { 'idempotency-key': key } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  }))
const read = async (r) => ({ status: r.status, body: await r.json() })
const invite = async () => (await read(await admin('POST', '/invites', { label: 'friend' }))).body
const signUp = async (username = 'ravi', device = pc()) => {
  const { code } = await invite()
  return read(await viewer('POST', '/v1/signup', { invite: code, username, password: 'correct horse', device }))
}
const signIn = (username, device, password = 'correct horse') =>
  viewer('POST', '/v1/signin', { username, password, device }).then(read)
const bearer = (t) => ({ authorization: `Bearer ${t}` })

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'watcher-'))
  mkdirSync(join(dir, 'catalogue'))
  mkdirSync(join(dir, 'art/anime'), { recursive: true })
  now = null
  net = { fetch: async () => { throw new Error('no network in tests') } }
  s = build(settings(), net, clock)
})

test('refuses to start with weak secrets', () => {
  assert.throws(() => build({ WATCHER_TOKEN_SECRET: 'short', WATCHER_DASHBOARD_SERVICE_TOKEN: TOKEN }))
})

test('an invite works once, and the code is never stored', async () => {
  const { code } = await invite()
  const first = await read(await viewer('POST', '/v1/signup', {
    invite: code.toLowerCase().replaceAll('-', ''), username: 'Ravi', password: 'correct horse', device: pc(),
  }))
  assert.equal(first.status, 201)
  assert.equal(first.body.username, 'ravi')
  const again = await read(await viewer('POST', '/v1/signup', {
    invite: code, username: 'sita', password: 'correct horse', device: pc('c'),
  }))
  assert.equal(again.body.error.code, 'BAD_INVITE')
  const stored = s.db.prepare('SELECT code FROM invites').get().code
  assert.notEqual(stored, code)
  assert.match(stored, /^[a-f0-9]{64}$/)
})

test('expired and revoked invites are refused', async () => {
  const { invite: made, code } = await invite()
  await admin('DELETE', `/invites/${made.id}`)
  const r = await read(await viewer('POST', '/v1/signup', {
    invite: code, username: 'ravi', password: 'correct horse', device: pc(),
  }))
  assert.equal(r.body.error.code, 'BAD_INVITE')
})

test('a wrong password and an unknown user look the same', async () => {
  await signUp()
  const wrong = await signIn('ravi', pc(), 'wrong password')
  const nobody = await signIn('nobody', pc())
  assert.equal(wrong.status, 401)
  assert.deepEqual(wrong.body, nobody.body)
})

test('passwords and hardware ids are never stored in the clear', async () => {
  await signUp()
  assert.match(s.db.prepare('SELECT password FROM users').get().password, /^scrypt\$/)
  assert.notEqual(s.db.prepare('SELECT hardware FROM devices').get().hardware, pc().hardware)
})

test('one PC and one phone: others are refused until the admin unlinks', async () => {
  const made = await signUp()
  assert.equal((await signIn('ravi', pc())).status, 200) // same PC again
  assert.equal((await signIn('ravi', phone())).status, 200) // first phone
  const second = await signIn('ravi', pc('c'))
  assert.equal(second.status, 403)
  assert.equal(second.body.error.code, 'DEVICE_LIMIT')
  assert.match(second.body.error.message, /another PC/)
  assert.equal((await signIn('ravi', phone('d'))).body.error.code, 'DEVICE_LIMIT')

  const { body: people } = await read(await admin('GET', '/people'))
  const person = people.items[0]
  assert.equal(person.devices.length, 2)
  const old = person.devices.find((d) => d.slot === 'pc')
  await admin('DELETE', `/people/${person.id}/devices/${old.id}`)

  assert.equal((await viewer('GET', '/v1/me', null, bearer(made.body.session))).status, 401)
  assert.equal((await signIn('ravi', pc('c'))).status, 200)
  assert.equal((await signIn('ravi', pc())).body.error.code, 'DEVICE_LIMIT')
})

test('a session opens the service, and disabling stops it straight away', async () => {
  const { body } = await signUp()
  assert.equal((await viewer('GET', '/v1/me', null, bearer(body.session))).status, 200)
  assert.equal((await viewer('GET', '/v1/me')).status, 401)
  assert.equal((await viewer('GET', '/v1/me', null, bearer(`${body.session}x`))).status, 401)
  const { body: people } = await read(await admin('GET', '/people'))
  await admin('POST', `/people/${people.items[0].id}/disable`, { reason: 'test' })
  assert.equal((await viewer('GET', '/v1/me', null, bearer(body.session))).status, 401)
  assert.equal((await signIn('ravi', pc())).body.error.code, 'DISABLED')
  await admin('POST', `/people/${people.items[0].id}/enable`, {})
  assert.equal((await signIn('ravi', pc())).status, 200)
})

test('a renewal needs the same hardware, and works once', async () => {
  const { body } = await signUp()
  const wrong = await viewer('POST', '/v1/renew', { renewal: body.renewal, hardware: pc('c').hardware })
  assert.equal(wrong.status, 401)
  const next = await read(await viewer('POST', '/v1/renew', { renewal: body.renewal, hardware: pc().hardware }))
  assert.equal(next.status, 200)
  const reused = await viewer('POST', '/v1/renew', { renewal: body.renewal, hardware: pc().hardware })
  assert.equal(reused.status, 401)
})

test('a reset code changes the password once and signs other sessions out', async () => {
  const { body } = await signUp()
  const { body: people } = await read(await admin('GET', '/people'))
  const { body: made } = await read(await admin('POST', `/people/${people.items[0].id}/reset-code`))
  const reset = (code) => viewer('POST', '/v1/reset', {
    username: 'ravi', code, password: 'a new password', device: pc(),
  })
  assert.equal((await reset(made.code)).status, 200)
  assert.equal((await reset(made.code)).status, 400)
  assert.equal((await signIn('ravi', pc())).status, 401)
  assert.equal((await signIn('ravi', pc(), 'a new password')).status, 200)
  assert.equal((await viewer('POST', '/v1/renew', { renewal: body.renewal, hardware: pc().hardware })).status, 401)
})

test('sign-in attempts are limited', async () => {
  await signUp()
  for (let i = 0; i < 10; i++) await signIn('ravi', pc(), 'wrong password')
  assert.equal((await signIn('ravi', pc())).status, 429)
  await admin('POST', '/limits/clear', {})
  assert.equal((await signIn('ravi', pc())).status, 200)
})

test('My list and progress follow the account, and stay private to it', async () => {
  const a = (await signUp('ravi', pc())).body
  const b = (await signUp('sita', pc('c'))).body
  await viewer('PUT', '/v1/sync', { list: ['dune'], progress: { dune: { time: 5 } }, region: 'IN' }, bearer(a.session))
  assert.deepEqual((await read(await viewer('GET', '/v1/sync', null, bearer(a.session)))).body.list, ['dune'])
  assert.deepEqual((await read(await viewer('GET', '/v1/sync', null, bearer(b.session)))).body, {})
})

test('the catalogue and art need a session, and paths can’t escape', async () => {
  const { body } = await signUp()
  writeFileSync(join(dir, 'catalogue/watcher.db.json'), '{"version":"v1","bytes":6}')
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), 'abcdef')
  writeFileSync(join(dir, 'art/anime/x.webp'), 'img')
  assert.equal((await viewer('GET', '/v1/catalogue/file')).status, 401)
  assert.equal((await viewer('GET', '/art/anime/x.webp')).status, 401)
  const h = bearer(body.session)
  assert.equal((await read(await viewer('GET', '/v1/catalogue', null, h))).body.version, 'v1')
  const part = await viewer('GET', '/v1/catalogue/file', null, { ...h, range: 'bytes=2-' })
  assert.equal(part.status, 206)
  assert.equal(await part.text(), 'cdef')
  assert.equal(await (await viewer('GET', '/art/anime/x.webp', null, h)).text(), 'img')
  assert.equal((await viewer('GET', '/art/../catalogue/watcher.db.webp', null, h)).status, 404)
})

test('the admin API needs the token, and viewers can’t reach it', async () => {
  assert.equal((await admin('GET', '/overview', null, 'wrong')).status, 401)
  assert.equal((await admin('GET', '/overview', null, null)).status, 401)
  assert.equal((await admin('GET', '/overview')).status, 200)
  const { body } = await signUp()
  assert.equal((await viewer('GET', '/admin/v1/overview', null, {
    ...bearer(body.session), 'x-watcher-dashboard-token': TOKEN,
  })).status, 404)
})

test('the admin contract: overview, invites, activity, delete', async () => {
  await signUp()
  const { body: o } = await read(await admin('GET', '/overview'))
  assert.deepEqual([o.people, o.active, o.linkedPcs, o.linkedPhones], [1, 1, 1, 0])
  const { body: invites } = await read(await admin('GET', '/invites?status=used'))
  assert.equal(invites.items[0].usedBy.username, 'ravi')
  assert.equal(invites.items[0].code, undefined)
  const { body: log } = await read(await admin('GET', '/activity?type=device_linked'))
  assert.equal(log.items[0].username, 'ravi')
  const { body: people } = await read(await admin('GET', '/people?q=rav'))
  const id = people.items[0].id
  assert.equal((await admin('DELETE', `/people/${id}`, { confirm: 'wrong' })).status, 400)
  assert.equal((await admin('DELETE', `/people/${id}`, { confirm: 'ravi' })).status, 200)
  assert.equal((await read(await admin('GET', '/overview'))).body.linkedPcs, 0)
})

// Admin writes. Tests that repeat a request pass their own key; `admin` makes a new one each call.
const KEY = 'test-key-0001'
const write = (method, path, body, key = KEY) => admin(method, path, body, TOKEN, key)
const count = (table) => s.db.prepare(`SELECT count(*) n FROM ${table}`).get().n
const logged = (type) => s.db.prepare('SELECT * FROM activity WHERE type = ?').all(type)
const firstPerson = async () => {
  await signUp()
  return (await read(await admin('GET', '/people'))).body.items[0]
}
const onDisk = () => Buffer.concat(
  readdirSync(dir).filter((f) => f.startsWith('server.db')).map((f) => readFileSync(join(dir, f)))
)
const manifest = (name) => ({ id: name, name, version: '1.0.0', resources: ['stream'], types: ['movie'] })

test('a repeated invite gives the same code, with one row and one activity entry', async () => {
  const first = await read(await write('POST', '/invites', { label: 'sita' }))
  const again = await read(await write('POST', '/invites', { label: 'sita' }))
  assert.equal(first.status, 201)
  assert.equal(again.status, 201)
  assert.deepEqual(again.body, first.body)
  assert.equal(count('invites'), 1)
  assert.equal(logged('invite_created').length, 1)
  const joined = await viewer('POST', '/v1/signup', {
    invite: again.body.code, username: 'sita', password: 'correct horse', device: pc(),
  })
  assert.equal(joined.status, 201)
})

test('a repeated reset code gives the same code, with one row and one activity entry', async () => {
  const { id } = await firstPerson()
  const first = await read(await write('POST', `/people/${id}/reset-code`))
  const again = await read(await write('POST', `/people/${id}/reset-code`))
  assert.equal(first.status, 200)
  assert.deepEqual(again, first)
  assert.equal(count('resets'), 1)
  assert.equal(logged('reset_code_created').length, 1)
  const reset = await viewer('POST', '/v1/reset', {
    username: 'ravi', code: again.body.code, password: 'a new password', device: pc(),
  })
  assert.equal(reset.status, 200)
})

test('repeats of the other writes run once', async () => {
  const { id, devices } = await firstPerson()
  const twice = async (method, path, body) => {
    const key = randomUUID()
    const first = await read(await write(method, path, body, key))
    assert.deepEqual(await read(await write(method, path, body, key)), first)
    return first
  }
  assert.equal((await twice('POST', `/people/${id}/disable`, { reason: 'test' })).status, 200)
  assert.equal(logged('account_disabled').length, 1)
  assert.equal((await twice('POST', `/people/${id}/enable`)).status, 200)
  assert.equal(logged('account_enabled').length, 1)
  assert.equal((await twice('DELETE', `/people/${id}/devices/${devices[0].id}`)).status, 200)
  assert.equal(logged('device_unlinked').length, 1)
  assert.equal((await twice('DELETE', `/people/${id}`, { confirm: 'ravi' })).status, 200)
  assert.equal(logged('account_deleted').length, 1)
})

test('codes and keys never reach the database file in the clear', async () => {
  const { id } = await firstPerson()
  const made = await read(await write('POST', '/invites', { label: 'plain-marker' }, KEY))
  const reset = await read(await write('POST', `/people/${id}/reset-code`, undefined, `${KEY}-reset`))
  for (const when of ['in the log', 'checkpointed']) {
    const bytes = onDisk()
    assert.ok(bytes.includes('plain-marker'), `the scan has to see plain data, ${when}`)
    for (const secret of [made.body.code, reset.body.code, KEY, `${KEY}-reset`]) {
      assert.ok(!bytes.includes(secret), when)
      assert.ok(!bytes.includes(secret.replaceAll('-', '')), when)
    }
    s.db.exec('PRAGMA wal_checkpoint(TRUNCATE)')
  }
  const rows = s.db.prepare('SELECT * FROM idempotency').all()
  assert.equal(rows.length, 3) // with the invite signUp used
  for (const row of rows) {
    assert.match(row.key, /^[a-f0-9]{64}$/)
    assert.match(row.request, /^[a-f0-9]{64}$/)
    assert.ok(!row.response.includes('code'))
  }
})

test('a 4xx is kept and replayed, even once the request could succeed', async () => {
  now = 1_000_000_000_000
  const { invite: made } = await invite()
  now += 15 * DAY
  const first = await read(await write('DELETE', `/invites/${made.id}`))
  assert.equal(first.status, 409)
  now -= 15 * DAY
  assert.deepEqual(await read(await write('DELETE', `/invites/${made.id}`)), first)
  assert.equal(s.db.prepare('SELECT revoked_at r FROM invites').get().r, null)
  assert.equal(logged('invite_revoked').length, 0)
})

test('a 5xx is not kept, so a repeat runs the action again', async (t) => {
  t.mock.method(console, 'error', () => {})
  await signUp()
  for (let i = 0; i < 10; i++) await signIn('ravi', pc(), 'wrong password')
  const entries = count('idempotency')
  const clear = s.store.clearLimits
  s.store.clearLimits = async () => { throw new Error('broken') }
  const failed = await read(await write('POST', '/limits/clear', {}))
  assert.equal(failed.status, 500)
  assert.equal(failed.body.error.code, 'INTERNAL')
  assert.equal(count('idempotency'), entries)
  assert.equal((await signIn('ravi', pc())).status, 429)
  s.store.clearLimits = clear
  assert.equal((await write('POST', '/limits/clear', {})).status, 200)
  assert.equal((await signIn('ravi', pc())).status, 200)
})

test('a code and its saved answer are committed together', async (t) => {
  const errors = t.mock.method(console, 'error', () => {})
  const { id } = await firstPerson()
  const { code } = (await read(await write('POST', `/people/${id}/reset-code`, undefined, 'earlier-reset'))).body
  const stored = s.db.prepare('SELECT code FROM resets').get().code
  s.db.exec("CREATE TRIGGER boom BEFORE INSERT ON idempotency BEGIN SELECT RAISE(ABORT, 'boom'); END")

  assert.equal((await write('POST', '/invites', { label: 'x' })).status, 500)
  assert.equal(count('invites'), 1) // the one signUp used
  assert.equal(logged('invite_created').length, 1)

  assert.equal((await write('POST', `/people/${id}/reset-code`, undefined, 'failed-reset')).status, 500)
  assert.equal(logged('reset_code_created').length, 1)
  assert.equal(s.db.prepare('SELECT code FROM resets').get().code, stored, 'the earlier code survives')

  s.db.exec('DROP TRIGGER boom')
  assert.equal((await write('POST', '/invites', { label: 'x' })).status, 201)
  assert.equal(count('invites'), 2)
  assert.equal(errors.mock.callCount(), 2)
  for (const secret of [KEY, code])
    assert.ok(errors.mock.calls.every((c) => !c.arguments.join(' ').includes(secret)))
})

test('a key used for a different request gets 422 and runs nothing', async () => {
  const { invite: made } = (await read(await write('POST', '/invites', { label: 'one' }))).body
  for (const [method, path, body] of [
    ['POST', '/invites', { label: 'two' }],
    ['POST', '/invites?x=1', { label: 'one' }],
    ['DELETE', `/invites/${made.id}`, undefined],
  ]) {
    const r = await read(await write(method, path, body))
    assert.equal(r.status, 422, `${method} ${path}`)
    assert.equal(r.body.error.code, 'IDEMPOTENCY_KEY_REUSED')
  }
  assert.equal(count('invites'), 1)
  assert.equal(logged('invite_created').length, 1)
  assert.equal(logged('invite_revoked').length, 0)

  assert.equal((await write('PATCH', '/addons/x', { enabled: true }, 'other-key')).status, 404)
  assert.equal((await write('DELETE', '/addons/x', { enabled: true }, 'other-key')).status, 422)
})

test('the key is required on every write, and checked', async () => {
  const { id, devices } = await firstPerson()
  const { invite: made } = await invite()
  const activity = count('activity')
  const entries = count('idempotency')
  for (const [method, path, body] of [
    ['PATCH', `/people/${id}`, { note: 'x' }],
    ['POST', `/people/${id}/disable`, {}],
    ['POST', `/people/${id}/enable`],
    ['POST', `/people/${id}/reset-code`],
    ['DELETE', `/people/${id}`, { confirm: 'ravi' }],
    ['DELETE', `/people/${id}/devices/${devices[0].id}`],
    ['POST', '/invites', {}],
    ['DELETE', `/invites/${made.id}`],
    ['POST', '/addons', { manifestUrl: 'https://1.1.1.1/manifest.json' }],
    ['PATCH', '/addons/x', { enabled: false }],
    ['POST', '/addons/x/check'],
    ['DELETE', '/addons/x'],
    ['POST', '/limits/clear', {}],
  ]) {
    const missing = await read(await write(method, path, body, null))
    assert.equal(missing.status, 400, `${method} ${path}`)
    assert.equal(missing.body.error.code, 'IDEMPOTENCY_KEY_REQUIRED')
    const wrong = await read(await write(method, path, body, 'short'))
    assert.equal(wrong.status, 400, `${method} ${path}`)
    assert.equal(wrong.body.error.code, 'IDEMPOTENCY_KEY_INVALID')
  }
  assert.equal(count('activity'), activity)
  assert.equal(count('idempotency'), entries)

  for (const key of ['seven77', 'a'.repeat(129), 'has space1', 'has.a.dot', 'semi;colon', ''])
    assert.equal((await read(await write('POST', '/invites', {}, key))).body.error.code, 'IDEMPOTENCY_KEY_INVALID')
  for (const key of ['eight888', 'a'.repeat(128), 'A_b-9_c-', randomUUID()])
    assert.equal((await write('POST', '/invites', {}, key)).status, 201)
  assert.equal((await admin('POST', '/invites', {}, 'wrong', null)).status, 401)
  assert.equal((await admin('POST', '/nothing', {}, TOKEN, null)).status, 404)
})

test('two requests at once with one key run the action once', async () => {
  const answers = await Promise.all(
    Array.from({ length: 5 }, () => write('POST', '/invites', { label: 'x' }).then(read))
  )
  for (const answer of answers) assert.deepEqual(answer, answers[0])
  assert.equal(answers[0].status, 201)
  assert.equal(count('invites'), 1)
  assert.equal(logged('invite_created').length, 1)
})

test('a slow write in progress is joined, not repeated or refused', async () => {
  let fetches = 0
  let finish
  const held = new Promise((resolve) => { finish = resolve })
  net.fetch = async () => {
    fetches++
    await held
    return new Response(JSON.stringify(manifest('slow')))
  }
  const body = { manifestUrl: 'https://1.1.1.1/manifest.json' }
  const first = write('POST', '/addons', body).then(read)
  await new Promise((resolve) => setTimeout(resolve, 20))
  const second = write('POST', '/addons', body).then(read)
  const other = write('POST', '/addons', { manifestUrl: 'https://1.1.1.2/manifest.json' }).then(read)
  assert.equal((await other).status, 422)
  finish()
  const [a, b] = await Promise.all([first, second])
  assert.equal(a.status, 201)
  assert.deepEqual(b, a)
  assert.equal(fetches, 1)
})

test('many writes at once with their own keys all finish', async () => {
  const answers = await Promise.all(
    Array.from({ length: 25 }, (_, i) => write('POST', '/invites', { label: `n${i}` }, `parallel-${i}`).then(read))
  )
  assert.ok(answers.every((a) => a.status === 201))
  assert.equal(count('invites'), 25)
  assert.equal(new Set(answers.map((a) => a.body.code)).size, 25)
})

test('entries last 24 hours, and tidy removes them', async () => {
  now = 1_000_000_000_000
  const first = await read(await write('POST', '/invites', {}))
  now += DAY - 1
  assert.deepEqual(await read(await write('POST', '/invites', {})), first)
  s.store.tidy()
  assert.equal(count('idempotency'), 1)
  now += 1
  s.store.tidy()
  assert.equal(count('idempotency'), 0)
})

test('an expired entry that tidy has not reached is replaced', async () => {
  now = 1_000_000_000_000
  const first = await read(await write('POST', '/invites', {}))
  now += DAY
  const second = await read(await write('POST', '/invites', {}))
  assert.equal(second.status, 201)
  assert.notEqual(second.body.code, first.body.code)
  assert.equal(count('invites'), 2)
  assert.equal(count('idempotency'), 1)
  now += DAY - 1
  assert.deepEqual(await read(await write('POST', '/invites', {})), second)
})

test('an answer that can’t be read gives 500 and runs nothing', async (t) => {
  const errors = t.mock.method(console, 'error', () => {})
  const { code } = (await read(await write('POST', '/invites', { label: 'x' }))).body
  const other = build({ ...settings(), WATCHER_TOKEN_SECRET: 'c'.repeat(40) }, net, clock)
  const answer = await other.admin(new Request('http://service/admin/v1/invites', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-watcher-dashboard-token': TOKEN, 'idempotency-key': KEY },
    body: JSON.stringify({ label: 'x' }),
  }))
  assert.equal(answer.status, 500)
  assert.ok(!(await answer.text()).includes(code))
  assert.equal(count('invites'), 1)
  assert.equal(logged('invite_created').length, 1)
  assert.equal(count('idempotency'), 1, 'kept, in case the old secret comes back')
  assert.equal((await read(await write('POST', '/invites', { label: 'x' }))).body.code, code)
  for (const secret of [KEY, code])
    assert.ok(errors.mock.calls.every((c) => !c.arguments.join(' ').includes(secret)))
})

test('a sealed answer can’t be moved to another entry', async (t) => {
  t.mock.method(console, 'error', () => {})
  await write('POST', '/invites', { label: 'a' }, 'first-key')
  await write('POST', '/invites', { label: 'a' }, 'second-key')
  const rows = s.db.prepare('SELECT * FROM idempotency').all()
  s.db.prepare('UPDATE idempotency SET response = ? WHERE key = ?').run(rows[0].response, rows[1].key)
  s.db.prepare('UPDATE idempotency SET response = ? WHERE key = ?').run(rows[1].response, rows[0].key)
  assert.equal((await write('POST', '/invites', { label: 'a' }, 'first-key')).status, 500)
  assert.equal(count('invites'), 2)
})

test('only an open invite can be revoked', async () => {
  now = 1_000_000_000_000
  const labelled = (await read(await admin('POST', '/invites', { label: 'for sita' }))).body
  const revoked = await read(await admin('DELETE', `/invites/${labelled.invite.id}`))
  assert.equal(revoked.status, 200)
  assert.equal(revoked.body.status, 'revoked')
  assert.equal(logged('invite_revoked').at(-1).detail, 'for sita')

  const notOpen = async (id, status) => {
    const before = s.db.prepare('SELECT revoked_at r FROM invites WHERE id = ?').get(id).r
    const r = await read(await admin('DELETE', `/invites/${id}`))
    assert.equal(r.status, 409)
    assert.deepEqual(r.body.error, { code: 'INVITE_NOT_OPEN', message: 'Only open invites can be revoked.' })
    assert.equal(s.db.prepare('SELECT revoked_at r FROM invites WHERE id = ?').get(id).r, before)
    const listed = (await read(await admin('GET', '/invites'))).body.items.find((i) => i.id === id)
    assert.equal(listed.status, status)
  }
  await notOpen(labelled.invite.id, 'revoked')

  await signUp('ravi')
  const used = (await read(await admin('GET', '/invites?status=used'))).body.items[0]
  await notOpen(used.id, 'used')

  const old = (await read(await admin('POST', '/invites', { expiresInDays: 1 }))).body
  now += DAY
  await notOpen(old.invite.id, 'expired')
  assert.equal(logged('invite_revoked').length, 1)

  const missing = await read(await admin('DELETE', '/invites/nothing'))
  assert.equal(missing.status, 404)
  assert.equal(missing.body.error.code, 'NOT_FOUND')
})

test('a note is 2000 characters at most, and comes back as saved', async () => {
  const { id } = await firstPerson()
  const ok = await read(await admin('PATCH', `/people/${id}`, { note: 'n'.repeat(2000) }))
  assert.equal(ok.status, 200)
  assert.equal(ok.body.note.length, 2000)
  assert.equal(s.db.prepare('SELECT note FROM users').get().note.length, 2000)
  const long = await read(await admin('PATCH', `/people/${id}`, { note: 'n'.repeat(2001) }))
  assert.equal(long.status, 400)
  assert.equal(long.body.error.code, 'TOO_LONG')
  assert.equal(s.db.prepare('SELECT note FROM users').get().note.length, 2000)
  assert.equal((await read(await admin('PATCH', `/people/${id}`, { note: '' }))).body.note, null)
  assert.equal((await admin('PATCH', `/people/${id}`, { note: 5 })).status, 400)
  assert.equal((await read(await admin('PATCH', `/people/${id}`, { note: null }))).body.note, null)
})

test('a disable reason is 200 characters at most', async () => {
  const { id } = await firstPerson()
  const long = await read(await admin('POST', `/people/${id}/disable`, { reason: 'r'.repeat(201) }))
  assert.equal(long.status, 400)
  assert.equal(long.body.error.code, 'TOO_LONG')
  assert.equal(s.db.prepare('SELECT status FROM users').get().status, 'active')
  assert.equal((await admin('POST', `/people/${id}/disable`, { reason: 'r'.repeat(200) })).status, 200)
  assert.equal(logged('account_disabled')[0].detail.length, 200)
})

test('an invite label is 60 characters at most', async () => {
  const ok = await read(await admin('POST', '/invites', { label: 'l'.repeat(60) }))
  assert.equal(ok.status, 201)
  assert.equal(ok.body.invite.label.length, 60)
  const long = await read(await admin('POST', '/invites', { label: 'l'.repeat(61) }))
  assert.equal(long.status, 400)
  assert.equal(long.body.error.code, 'TOO_LONG')
  assert.equal(count('invites'), 1)
  assert.equal(logged('invite_created').length, 1)
  assert.equal((await admin('POST', '/invites', { label: 5 })).status, 400)
})

test('invites last 1 to 90 whole days', async () => {
  now = 1_000_000_000_000
  const days = async (expiresInDays) =>
    (new Date((await read(await admin('POST', '/invites', { expiresInDays }))).body.invite.expiresAt) - now) / DAY
  assert.equal(await days(1), 1)
  assert.equal(await days(90), 90)
  assert.equal(await days(undefined), 14)
  const made = count('invites')
  for (const bad of [0, 91, -1, 1.5, '7', '', null, true]) {
    const r = await read(await admin('POST', '/invites', { expiresInDays: bad }))
    assert.equal(r.status, 400, String(bad))
    assert.equal(r.body.error.code, 'INVALID_EXPIRY')
  }
  assert.equal(count('invites'), made)
})

test('the admin contract: errors match what the dashboard was built against', async () => {
  assert.equal((await read(await admin('GET', '/overview', null, 'wrong'))).body.error.code, 'UNAUTHORIZED')
  const { id } = await firstPerson()
  const wrong = await read(await admin('DELETE', `/people/${id}`, { confirm: 'wrong' }))
  assert.equal(wrong.body.error.code, 'CONFIRM_MISMATCH')
  assert.equal((await read(await admin('GET', '/people/nothing'))).body.error.message, 'Person not found.')
  assert.equal((await admin('GET', '/people/nothing/activity')).status, 404)
  for (const path of ['/people', '/invites', '/activity', `/people/${id}/activity`]) {
    const r = await read(await admin('GET', `${path}?cursor=abc`))
    assert.equal(r.status, 400, path)
    assert.equal(r.body.error.code, 'INVALID_CURSOR')
  }
})

test('a search matches underscores literally', async () => {
  await signUp('ravi_k')
  await signUp('ravik', pc('c'))
  const names = async (q) => (await read(await admin('GET', `/people?q=${q}`))).body.items.map((p) => p.username)
  assert.deepEqual(await names('ravi_'), ['ravi_k'])
  assert.deepEqual(await names('r%25k'), [])
  assert.deepEqual(await names('RAVI'), ['ravi_k', 'ravik'])
})

test('invites list newest first, across pages', async () => {
  for (let i = 0; i < 52; i++) await admin('POST', '/invites', { label: `n${i}` })
  const first = (await read(await admin('GET', '/invites'))).body
  assert.equal(first.items.length, 50)
  assert.equal(first.items[0].label, 'n51')
  const second = (await read(await admin('GET', `/invites?cursor=${first.next}`))).body
  assert.deepEqual(second.items.map((i) => i.label), ['n1', 'n0'])
  assert.equal(second.next, null)
})

test('add-on positions start at 1, and swapping two as the dashboard does works', async () => {
  net.fetch = async (url) => new Response(JSON.stringify(manifest(url)))
  for (const host of ['1.1.1.1', '1.1.1.2', '1.1.1.3'])
    assert.equal((await admin('POST', '/addons', { manifestUrl: `https://${host}/manifest.json` })).status, 201)
  const list = async () => (await read(await admin('GET', '/addons'))).body.items
  const [a, b, c] = await list()
  assert.deepEqual([a.position, b.position, c.position], [1, 2, 3])
  await admin('PATCH', `/addons/${b.id}`, { position: c.position })
  await admin('PATCH', `/addons/${c.id}`, { position: b.position })
  assert.deepEqual((await list()).map((x) => [x.id, x.position]), [[a.id, 1], [c.id, 2], [b.id, 3]])
  assert.equal((await read(await admin('DELETE', '/addons/nothing'))).body.error.message, 'Add-on not found.')
})

test('the apps get plain http streams and those needing headers, with safe headers only', async () => {
  const { streamKind, streamHeaders } = await import('../src/addons.js')
  assert.equal(streamKind({ url: 'http://host.example/film.mkv' }), 'file')
  assert.equal(streamKind({ url: 'https://host.example/list.m3u8' }), 'hls')
  assert.equal(streamKind({ url: 'ftp://host.example/film.mkv' }), null)
  assert.equal(streamKind({ infoHash: 'abc' }), null)
  const s = {
    url: 'https://host.example/film.mkv',
    behaviorHints: {
      proxyHeaders: {
        request: {
          Referer: 'https://host.example/',
          'User-Agent': 'Player/1.0',
          'Bad Name': 'x',
          Cookie: 'a=1\r\nInjected: yes',
          Accept: 'a, b',
        },
      },
    },
  }
  assert.equal(streamKind(s), 'file')
  assert.deepEqual(streamHeaders(s), { Referer: 'https://host.example/', 'User-Agent': 'Player/1.0' })
  assert.equal(streamHeaders({ url: 'https://x.example/a.mkv' }), undefined)
})

test('torrents wait for the admin, who approves one, trusts an add-on, or rejects', async () => {
  const { build } = await import('../src/main.js')
  const { torrentLedger } = await import('../src/torrents.js')
  const env = {
    WATCHER_TOKEN_SECRET: 'x'.repeat(40),
    WATCHER_DASHBOARD_SERVICE_TOKEN: 'y'.repeat(40),
    WATCHER_DB: ':memory:',
  }
  const service = build(env, {})
  const ledger = torrentLedger({ db: service.db })
  const hash = 'a'.repeat(40)
  const offer = (h = hash) =>
    ledger.offered({ hash: h, name: 'A film', addon: 'Some add-on', type: 'movie', videoId: 'tt1', sources: ['tracker:udp://t.example:80', 'dht:x'] })
  assert.equal(offer().decision, null)
  assert.equal(offer().decision, null)
  assert.equal(ledger.list('pending', Number.MAX_SAFE_INTEGER).items[0].seen, 2)
  assert.throws(() => ledger.decide(hash, { decision: 'approved' }), /legal/)
  ledger.decide(hash, { decision: 'approved', licence: 'Public domain' })
  assert.deepEqual(offer(), { decision: 'approved', licence: 'Public domain' })
  assert.equal(ledger.pending(), 0)
  ledger.decide(hash, { decision: 'rejected' })
  assert.equal(offer().decision, 'rejected')
  assert.equal(ledger.trustOf('k1'), null)
  assert.throws(() => ledger.trust('k1', 'Open films', ''), /legal/)
  ledger.trust('k1', 'Open films', 'Only Creative Commons films')
  assert.equal(ledger.trustOf('k1').licence, 'Only Creative Commons films')
  ledger.distrust('k1', 'Open films')
  assert.equal(ledger.trustOf('k1'), null)
  assert.deepEqual(ledger.hosts().map((h) => h.host), ['archive.org', 'download.blender.org'])
  assert.throws(() => ledger.addHost({ host: 'not a host' }), /site/)
  ledger.addHost({ host: 'Example.org', note: 'Our own films' })
  ledger.removeHost('archive.org')
  assert.deepEqual(ledger.hosts().map((h) => h.host), ['download.blender.org', 'example.org'])
  const { trackersOf } = await import('../src/torrents.js')
  assert.deepEqual(trackersOf(['tracker:udp://t.example:80', 'dht:x', 'tracker:javascript:x']), ['udp://t.example:80'])
})

test('an approved or trusted torrent reaches the apps, and others are left out', async () => {
  const { gather } = await import('../src/addons.js')
  const { openDb } = await import('../src/db.js')
  const { torrentLedger } = await import('../src/torrents.js')
  const { db, store } = openDb(':memory:')
  const torrents = torrentLedger({ db })
  const approved = 'b'.repeat(40)
  const other = 'c'.repeat(40)
  const manifest = { id: 'open', name: 'Open films', version: '1', resources: ['stream'], types: ['movie'], idPrefixes: ['tt'] }
  await store.write('watcher:addons', [{ key: 'k1', url: 'https://open.example/manifest.json', manifest, enabled: true }])
  const answer = { streams: [
    { infoHash: approved, name: 'Approved', fileIdx: 0, sources: ['tracker:udp://t.example:80'] },
    { infoHash: other, name: 'Waiting' },
  ] }
  const net = {
    lookup: async () => [{ address: '93.184.216.34', family: 4 }],
    fetch: async () => new Response(JSON.stringify(answer), { headers: { 'content-type': 'application/json' } }),
  }
  const deps = { store, net, torrents, secret: 's'.repeat(40), now: Date.now(), defer: (w) => w.catch(() => {}) }
  torrents.offered({ hash: approved, name: 'Approved', addon: 'Open films', type: 'movie', videoId: 'tt1' })
  torrents.decide(approved, { decision: 'approved', licence: 'Creative Commons' })
  let found = await gather('movie', 'tt1', deps)
  assert.deepEqual(found.streams.map((s) => s.name), ['Approved'])
  assert.equal(found.streams[0].kind, 'torrent')
  assert.match(found.streams[0].url, /^magnet:\?xt=urn:btih:b{40}&tr=udp/)
  assert.equal(found.skippedWhy.torrent, 1)
  torrents.trust('k1', 'Open films', 'Only Creative Commons films')
  found = await gather('movie', 'tt1', { ...deps, now: Date.now() + 86400001 })
  assert.deepEqual(found.streams.map((s) => s.name).sort(), ['Approved', 'Waiting'])
})
