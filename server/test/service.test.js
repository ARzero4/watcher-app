import assert from 'node:assert/strict'
import { createHmac, randomUUID } from 'node:crypto'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, utimesSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { beforeEach, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { gunzipSync, gzipSync } from 'node:zlib'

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
  WATCHER_POSTERS: join(dir, 'posters'),
  WATCHER_SEGMENT_GAP: '0',
  WATCHER_RELEASES: join(dir, 'releases'),
  SOURCES_GAP_MS: '0',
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
  mkdirSync(join(dir, 'releases'))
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
  assert.equal(second.body.error.device, 'Desk', 'the device holding the place, for the app to name')
  assert.equal((await signIn('ravi', phone('d'))).body.error.code, 'DEVICE_LIMIT')

  const { body: people } = await read(await admin('GET', '/people'))
  const person = people.items[0]
  assert.equal(person.devices.length, 2)
  const old = person.devices.find((d) => d.slot === 'pc')
  await admin('DELETE', `/people/${person.id}/devices/${old.id}`)

  assert.equal((await viewer('GET', '/v1/sync', null, bearer(made.body.session))).status, 401)
  assert.equal((await signIn('ravi', pc('c'))).status, 200)
  assert.equal((await signIn('ravi', pc())).body.error.code, 'DEVICE_LIMIT')
})

test('a session opens the service, and disabling stops it straight away', async () => {
  const { body } = await signUp()
  assert.equal((await viewer('GET', '/v1/sync', null, bearer(body.session))).status, 200)
  assert.equal((await viewer('GET', '/v1/sync')).status, 401)
  assert.equal((await viewer('GET', '/v1/sync', null, bearer(`${body.session}x`))).status, 401)
  const { body: people } = await read(await admin('GET', '/people'))
  await admin('POST', `/people/${people.items[0].id}/disable`, { reason: 'test' })
  assert.equal((await viewer('GET', '/v1/sync', null, bearer(body.session))).status, 401)
  assert.equal((await signIn('ravi', pc())).body.error.code, 'DISABLED')
  await admin('POST', `/people/${people.items[0].id}/enable`, {})
  assert.equal((await signIn('ravi', pc())).status, 200)
})

const renew = (renewal, hardware = pc().hardware) =>
  viewer('POST', '/v1/renew', { renewal, hardware }).then(read)

test('a renewal needs the same hardware; a lost reply can be retried, and a copy is caught', async () => {
  now = 1_000_000_000_000
  const { body } = await signUp()
  assert.equal((await renew(body.renewal, pc('c').hardware)).status, 401)
  const lost = await renew(body.renewal) // its answer never reaches the app
  assert.equal(lost.status, 200)
  now += 60 * 1000
  const retry = await renew(body.renewal)
  assert.equal(retry.status, 200, 'the replaced token works again shortly after')
  assert.equal(logged('renewal_reuse').length, 0)
  assert.equal((await viewer('GET', '/v1/sync', null, bearer(retry.body.session))).status, 200)
  const copied = await renew(body.renewal)
  assert.equal(copied.status, 401, 'once the app uses its new session, the old token is a copy')
  assert.equal(logged('renewal_reuse').length, 1)
  assert.equal(logged('renewal_reuse')[0].username, 'ravi')
  assert.equal((await renew(retry.body.renewal)).status, 401, 'and the device has to sign in again')
})

test('a lost renewal reply can be retried hours later, with no alarm', async () => {
  now = 1_000_000_000_000
  const { body } = await signUp()
  await renew(body.renewal) // lost while the computer went to sleep
  now += 8 * 60 * 60 * 1000
  const woke = await renew(body.renewal)
  assert.equal(woke.status, 200)
  assert.equal(logged('renewal_reuse').length, 0)
  assert.equal((await viewer('GET', '/v1/sync', null, bearer(woke.body.session))).status, 200)
})

test('a replaced renewal token shown after a day ends the device’s renewals, quietly', async () => {
  now = 1_000_000_000_000
  const { body } = await signUp()
  const next = await renew(body.renewal)
  now += DAY + 1
  assert.equal((await renew(body.renewal)).status, 401)
  assert.equal(logged('renewal_reuse').length, 0, 'most likely a reply lost long ago')
  assert.equal((await renew(next.body.renewal)).status, 401)
  assert.equal((await signIn('ravi', pc())).status, 200, 'signing in again works')
})

test('a copy that renews first is caught when the device shows the token it was given', async () => {
  now = 1_000_000_000_000
  const { body } = await signUp()
  const mine = await renew(body.renewal) // the device has it, but hasn't used the session yet
  const theirs = await renew(body.renewal) // a copy of the old token, taken for a retry
  assert.equal(theirs.status, 200)
  assert.equal((await renew(mine.body.renewal)).status, 401)
  assert.equal(logged('renewal_reuse').length, 1)
  assert.equal((await renew(theirs.body.renewal)).status, 401, 'the copy is signed out too')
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
  const held = await viewer('POST', '/v1/signin', { username: 'ravi', password: 'correct horse', device: pc() })
  assert.equal(held.status, 429)
  assert.ok(Number(held.headers.get('retry-after')) >= 1, 'says how long to wait')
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

test('invite and reset codes can be checked as they’re typed, without using them', async () => {
  const check = async (code, kind = 'invite') =>
    read(await viewer('POST', '/v1/codes/check', { kind, code }))
  const { code } = await invite()
  // Any case, with or without the dashes.
  assert.deepEqual((await check(code.toLowerCase().replaceAll('-', ''))).body, { state: 'valid', days: 14 })
  assert.equal((await check('AAAA-BBBB-CCCC-DDDD')).body.state, 'unknown')
  assert.equal((await check('ABC')).status, 400)
  // Checking used nothing up: the code still makes an account, then reads as used.
  assert.equal((await viewer('POST', '/v1/signup', { invite: code, username: 'mira', password: 'correct horse', device: pc() })).status, 201)
  assert.equal((await check(code)).body.state, 'used')
  // An expired one says so.
  const late = await invite()
  now = Date.now() + 15 * DAY
  assert.equal((await check(late.code)).body.state, 'expired')
  now = null
  assert.equal((await check('AAAA-BBBB-CCCC-DDDD', 'reset')).body.state, 'unknown')
})

test('TMDB pictures are fetched once, kept, and only with a session', async () => {
  const { body } = await signUp()
  const h = bearer(body.session)
  const asked = []
  const jpeg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3])
  net.lookup = async () => [{ address: '93.184.216.34', family: 4 }]
  net.fetch = async (url) => {
    asked.push(url)
    return url.includes('notapicture1') ? new Response('<html>') : new Response(jpeg)
  }
  const path = '/v1/picture/w92/gO8Fo47KV1opiutRDdBS5jclTQB.jpg'
  assert.equal((await viewer('GET', path)).status, 401)
  const first = await viewer('GET', path, null, h)
  assert.equal(first.status, 200)
  assert.equal(first.headers.get('content-type'), 'image/jpeg')
  assert.deepEqual(Buffer.from(await first.arrayBuffer()), jpeg)
  assert.equal((await viewer('GET', path, null, h)).status, 200)
  assert.deepEqual(asked, ['https://image.tmdb.org/t/p/w92/gO8Fo47KV1opiutRDdBS5jclTQB.jpg'])
  // Only TMDB's sizes and plain names; anything else isn't a poster.
  for (const bad of ['/v1/picture/w93/gO8Fo47KV1opiutRDdBS5jclTQB.jpg', '/v1/picture/w92/../x.jpg', '/v1/picture/w92/a.jpg'])
    assert.equal((await viewer('GET', bad, null, h)).status, 404)
  assert.equal((await viewer('GET', '/v1/picture/w92/notapicture1.jpg', null, h)).status, 502)
  // A small poster comes from the pack (fill-pictures.js) when it holds it, without TMDB.
  mkdirSync(join(dir, 'posters/w342'), { recursive: true })
  writeFileSync(join(dir, 'posters/w342/hWSb4UnIjlTvnvrP98NbFSO60HA.jpg'), jpeg)
  asked.length = 0
  const packed = await viewer('GET', '/v1/picture/w185/hWSb4UnIjlTvnvrP98NbFSO60HA.jpg', null, h)
  assert.equal(packed.status, 200)
  assert.deepEqual(asked, [])
  // A PNG logo keeps its own type.
  const png = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0])
  net.fetch = async () => new Response(png)
  const logo = await viewer('GET', '/v1/picture/w300/4Hu4w5p0mwL2Wvyk3gqu2JRDGHl.png', null, h)
  assert.equal(logo.headers.get('content-type'), 'image/png')
  // With the disk low, no new picture is fetched; those kept are still sent.
  s = build({ ...settings(), WATCHER_PICTURES_MIN_FREE_MB: String(1e12) }, net, clock)
  const again = bearer((await signIn('ravi', pc())).body.session)
  asked.length = 0
  assert.equal((await viewer('GET', '/v1/picture/w500/4Hu4w5p0mwL2Wvyk3gqu2JRDGHl.png', null, again)).status, 503)
  assert.equal((await viewer('GET', path, null, again)).status, 200)
  assert.deepEqual(asked, [])
})

test('a long series takes turns with others, and a later look asks only for new episodes', async () => {
  await signUp()
  let h = bearer((await signIn('ravi', pc())).body.session)
  const asked = []
  net.introdb = async (url) => {
    const [, imdb, , episode] = /imdb_id=(tt\d+)&season=(\d+)&episode=(\d+)/.exec(url)
    asked.push(`${imdb}:${episode}`)
    if (Number(episode) === 3) return new Response('', { status: 404 })
    return Response.json({ intro: { start_sec: 10, end_sec: 70 } })
  }
  const ask = async (imdb, episodes) =>
    (await read(await viewer('POST', '/v1/segments', { imdb, episodes }, h))).body
  const until = async (done) => {
    for (let i = 0; i < 300 && !done(); i++) await new Promise((resolve) => setTimeout(resolve, 10))
  }
  const long = Array.from({ length: 40 }, (_, i) => [1, i + 1])
  await ask('tt1000001', long)
  await ask('tt1000002', [[1, 1]])
  await until(() => asked.length >= 41)
  await new Promise((resolve) => setTimeout(resolve, 50))
  assert.ok(asked.indexOf('tt1000002:1') < 20, 'the short series didn’t wait for the long one')
  assert.equal(asked.filter((a) => a.startsWith('tt1000001')).length, 40)
  assert.equal((await ask('tt1000001', long)).state, 'ready')

  now = Date.now() + 15 * DAY
  h = bearer((await signIn('ravi', pc())).body.session)
  asked.length = 0
  await ask('tt1000001', [...long, [1, 41]])
  await until(() => asked.length >= 1)
  await new Promise((resolve) => setTimeout(resolve, 50))
  assert.deepEqual(asked, ['tt1000001:41'], 'not the 40 already asked, nor the one with none')
})

test('skip times are fetched per series, once, the first time someone asks', async () => {
  const { body } = await signUp()
  const h = bearer(body.session)
  const asked = []
  net.introdb = async (url) => {
    asked.push(url)
    const [, season, episode] = /season=(\d+)&episode=(\d+)/.exec(url).map(Number)
    if (url.includes('tt0000001')) return new Response('', { status: 404 })
    if (episode === 3) return new Response('', { status: 404 })
    return Response.json({
      intro: { start_sec: 10, end_sec: 70 },
      outro: { start_sec: 2500 + season, end_sec: null },
    })
  }
  const ask = async (imdb, episodes) =>
    (await read(await viewer('POST', '/v1/segments', { imdb, episodes }, h))).body
  const show = [[1, 1], [1, 2], [1, 3], [2, 1], [0, 1]]
  // The first ask starts the series' fetch.
  const first = await ask('tt0903747', show)
  assert.ok(['fetching', 'ready'].includes(first.state))
  // The fetch runs in the background: looked at again until it's done (a busy machine is slower).
  let later = await ask('tt0903747', show)
  for (let i = 0; later.state !== 'ready' && i < 50; i++) {
    await new Promise((done) => setTimeout(done, 40))
    later = await ask('tt0903747', show)
  }
  assert.equal(later.state, 'ready')
  assert.deepEqual(later.episodes['1:1'], { intro: [10, 70], recap: null, credits: [2501, null] })
  assert.equal(later.episodes['1:3'], undefined)
  assert.ok(later.episodes['2:1'])
  // Specials (season 0) aren't asked about, and nothing is asked again while it's fresh.
  assert.equal(asked.length, 4)
  await ask('tt0903747', show)
  assert.equal(asked.length, 4)
  // The episode playing is answered at once, before the rest of its series comes in.
  const now = await (await viewer('POST', '/v1/segments', { imdb: 'tt1520211', episodes: [[1, 1], [1, 2]], want: [1, 2] }, h)).json()
  assert.deepEqual(now.episodes['1:2'].intro, [10, 70])
  // A series IntroDB doesn't know is asked about once, by its first episode.
  await ask('tt0000001', [[1, 1], [1, 2]])
  let unknown = await ask('tt0000001', [[1, 1], [1, 2]])
  for (let i = 0; unknown.state !== 'none' && i < 150; i++) {
    await new Promise((done) => setTimeout(done, 40))
    unknown = await ask('tt0000001', [[1, 1], [1, 2]])
  }
  assert.equal(unknown.state, 'none')
  assert.equal(asked.filter((u) => u.includes('tt0000001')).length, 1)
  // Only a series' IMDb id and whole episode numbers.
  assert.equal((await viewer('POST', '/v1/segments', { imdb: 'x', episodes: [] }, h)).status, 400)
  assert.equal((await viewer('POST', '/v1/segments', { imdb: 'tt0903747', episodes: [[1, -1]] }, h)).status, 400)
  assert.equal((await viewer('POST', '/v1/segments', { imdb: 'tt0903747', episodes: show })).status, 401)
  // When IntroDB says to slow down, the episode playing isn't waited for: the app has its answer
  // at once, and the series follows in the background.
  net.introdb = async () =>
    Response.json({ reset_at: new Date(Date.now() + 100).toISOString() }, { status: 429 })
  const started = Date.now()
  const busy = await (await viewer('POST', '/v1/segments', { imdb: 'tt7366338', episodes: [[1, 1]], want: [1, 1] }, h)).json()
  assert.ok(Date.now() - started < 3000)
  assert.equal(busy.state, 'fetching')
  assert.equal(busy.episodes['1:1'], undefined)
  await s.viewer.segmentsIdle?.()
})

// A person signed in, for skip-time reports; IntroDB knows nothing unless a test says otherwise.
const reporter = async (username, n) => bearer((await signUp(username, pc(n))).body.session)
const report = (h, body) => viewer('POST', '/v1/segments/report', body, h)
const timesOf = async (h, imdb, episodes = [[1, 1], [1, 2]], more = {}) =>
  (await read(await viewer('POST', '/v1/segments', { imdb, episodes, ...more }, h))).body

test('skip times reported by the apps are checked hard, and one per person per part is kept', async () => {
  net.introdb = async () => new Response('', { status: 404 })
  const h = await reporter('ravi', 'a')
  const good = { imdb: 'tt0000101', season: 1, episode: 1, method: 'hand', intro: { start: 30, end: 90 } }
  const bad = [
    { ...good, imdb: 'x' },
    { ...good, season: 0 },
    { ...good, episode: 1.5 },
    { ...good, method: 'guess' },
    { ...good, method: 'matched' },
    { ...good, method: 'matched', confidence: 1.2 },
    { ...good, intro: { start: 90, end: 30 } },
    { ...good, intro: { start: 30 } },
    { ...good, intro: { start: 30, end: 31 } },
    { ...good, intro: { start: 30, end: 30 + 6 * 60 } },
    { ...good, intro: { start: 1200, end: 1260 } },
    { ...good, intro: { start: '30', end: 90 } },
    { ...good, intro: null },
    { ...good, intro: { start: 10, end: 70 }, length: 50 },
    { ...good, credits: { start: 2500, end: null } },
    { ...good, credits: { start: 600, end: null }, length: 2700 },
    { ...good, credits: { start: 2500, end: 2800 }, length: 2700 },
    { ...good, length: 5 * 60 * 60 },
    { ...good, credits: { start: 10, end: 40 } },
  ]
  for (const body of bad) assert.equal((await report(h, body)).status, 400, JSON.stringify(body))
  assert.equal((await report(null, good)).status, 401)
  assert.equal(s.db.prepare('SELECT count(*) n FROM segment_reports').get().n, 0)

  assert.equal((await report(h, good)).status, 200)
  assert.equal(
    (await report(h, {
      ...good, method: 'matched', confidence: 0.5, length: 2700,
      recap: { start: 0, end: 25 }, credits: { start: 2600 },
    })).status,
    200
  )
  // Credits with an end need no length: they lie in the last 20 minutes before it.
  assert.equal((await report(h, { ...good, episode: 2, intro: null, credits: { start: 2500, end: 2600 } })).status, 200)
  s.db.prepare('DELETE FROM segment_reports WHERE episode = 2').run()
  // The newer intro replaced the first; recap and credits were added beside it.
  const kept = s.db.prepare('SELECT part, start_sec, end_sec, method, confidence FROM segment_reports ORDER BY part').all()
  assert.deepEqual(kept.map((r) => ({ ...r })), [
    { part: 'credits', start_sec: 2600, end_sec: null, method: 'matched', confidence: 0.5 },
    { part: 'intro', start_sec: 30, end_sec: 90, method: 'matched', confidence: 0.5 },
    { part: 'recap', start_sec: 0, end_sec: 25, method: 'matched', confidence: 0.5 },
  ])
  // One person's unsure match isn't served.
  assert.deepEqual((await timesOf(h, 'tt0000101')).episodes, {})
})

test('reported skip times are served once two people agree, never on one person’s match alone, after IntroDB’s', async () => {
  net.introdb = async (url) => {
    if (url.includes('tt0000202') && url.includes('episode=1'))
      return Response.json({ intro: { start_sec: 5, end_sec: 50 } })
    return new Response('', { status: 404 })
  }
  const ravi = await reporter('ravi', 'a')
  const sita = await reporter('sita', 'c')
  const base = { season: 1, method: 'hand' }
  // One person's hand mark waits for another's.
  await report(ravi, { ...base, imdb: 'tt0000201', episode: 1, intro: { start: 30, end: 90 } })
  assert.deepEqual((await timesOf(ravi, 'tt0000201')).episodes, {})
  await new Promise((done) => setTimeout(done, 50))
  // A second within 3 s agrees: served at their middle.
  await report(sita, { ...base, imdb: 'tt0000201', episode: 1, intro: { start: 32, end: 91 }, method: 'matched', confidence: 0.3 })
  // Two that don't agree aren't served.
  await report(ravi, { ...base, imdb: 'tt0000201', episode: 2, intro: { start: 30, end: 90 } })
  await report(sita, { ...base, imdb: 'tt0000201', episode: 2, intro: { start: 40, end: 100 } })
  const agreed = await timesOf(ravi, 'tt0000201')
  assert.equal(agreed.state, 'ready')
  assert.deepEqual(agreed.episodes, { '1:1': { intro: [31, 90.5], recap: null, credits: null } })

  // One person's match, however sure, isn't served to everyone; a second person agreeing is.
  await report(ravi, { ...base, imdb: 'tt0000203', episode: 1, method: 'matched', confidence: 0.99, length: 1500, credits: { start: 1400 } })
  assert.deepEqual((await timesOf(ravi, 'tt0000203')).episodes, {})
  await report(sita, { ...base, imdb: 'tt0000203', episode: 1, method: 'matched', confidence: 0.6, length: 1500, credits: { start: 1402 } })
  assert.deepEqual((await timesOf(ravi, 'tt0000203')).episodes, { '1:1': { intro: null, recap: null, credits: [1401, null] } })

  // IntroDB's times come first, part by part: its intro, the reported credits.
  await report(ravi, { ...base, imdb: 'tt0000202', episode: 1, method: 'matched', confidence: 0.9, length: 1500, intro: { start: 60, end: 120 }, credits: { start: 1450, end: 1490 } })
  await report(sita, { ...base, imdb: 'tt0000202', episode: 1, length: 1500, intro: { start: 60, end: 120 }, credits: { start: 1450, end: 1490 } })
  await timesOf(ravi, 'tt0000202')
  await new Promise((done) => setTimeout(done, 50))
  const both = await timesOf(ravi, 'tt0000202')
  assert.deepEqual(both.episodes['1:1'], { intro: [5, 50], recap: null, credits: [1450, 1490] })

  // A disabled account's reports stop counting.
  const { body: people } = await read(await admin('GET', '/people'))
  await admin('POST', `/people/${people.items.find((p) => p.username === 'sita').id}/disable`, { reason: 'test' })
  assert.deepEqual((await timesOf(ravi, 'tt0000201')).episodes, {})
})

test('a trusted marker’s hand mark is served alone, and reports are limited per hour', async () => {
  s = build({ ...settings(), WATCHER_SKIP_MARKERS: ' Owner ,nobody' }, net, clock)
  net.introdb = async () => new Response('', { status: 404 })
  const owner = await reporter('owner', 'a')
  const ravi = await reporter('ravi', 'c')
  const mark = { imdb: 'tt0000301', season: 2, episode: 3, method: 'hand', intro: { start: 12, end: 72 } }
  await report(ravi, { ...mark, intro: { start: 100, end: 160 } })
  assert.deepEqual((await timesOf(ravi, 'tt0000301', [[2, 3]])).episodes, {})
  await report(owner, mark)
  assert.deepEqual((await timesOf(ravi, 'tt0000301', [[2, 3]])).episodes['2:3'].intro, [12, 72])

  // With the one before, 60 in the hour.
  now = Date.now()
  for (let i = 1; i < 60; i++)
    assert.equal((await report(ravi, { ...mark, episode: i })).status, 200)
  assert.equal((await report(ravi, { ...mark, episode: 61 })).status, 429)
  // Someone else's count is their own, and an hour later it starts again.
  assert.equal((await report(owner, { ...mark, episode: 61 })).status, 200)
  now += 61 * 60 * 1000
  const again = bearer((await signIn('ravi', pc('c'))).body.session)
  assert.equal((await report(again, { ...mark, episode: 61 })).status, 200)
})

test('a series IntroDB had nothing for is looked at again after two weeks while airing, else a month', async () => {
  await signUp()
  const asked = []
  net.introdb = async (url) => {
    const [, imdb, season, episode] = /imdb_id=(tt\d+)&season=(\d+)&episode=(\d+)/.exec(url)
    asked.push(`${imdb}:${season}:${episode}`)
    return new Response('', { status: 404 })
  }
  const show = [[1, 1], [1, 2], [2, 1], [2, 2]]
  const look = async (imdb, airing, after = 0) => {
    now = start + after
    const h = bearer((await signIn('ravi', pc())).body.session)
    const body = await timesOf(h, imdb, show, airing === undefined ? {} : { airing })
    await new Promise((done) => setTimeout(done, 50))
    return body
  }
  const start = Date.now()
  // Still airing: its newest episode is asked as well as its first.
  await look('tt0000401', true)
  await look('tt0000402', false)
  await look('tt0000403')
  assert.deepEqual(asked, ['tt0000401:1:1', 'tt0000401:2:2', 'tt0000402:1:1', 'tt0000403:1:1'])
  assert.equal((await look('tt0000401', true)).state, 'none')
  asked.length = 0
  for (const imdb of ['tt0000401', 'tt0000402', 'tt0000403']) await look(imdb, imdb === 'tt0000401', 15 * DAY)
  assert.deepEqual(asked, ['tt0000401:1:1', 'tt0000401:2:2'])
  asked.length = 0
  for (const imdb of ['tt0000402', 'tt0000403']) await look(imdb, false, 31 * DAY)
  assert.deepEqual(asked, ['tt0000402:1:1', 'tt0000403:1:1'])
  // An airing series IntroDB knows only the newest episode of is then asked for the rest.
  asked.length = 0
  net.introdb = async (url) => {
    const [, imdb, season, episode] = /imdb_id=(tt\d+)&season=(\d+)&episode=(\d+)/.exec(url)
    asked.push(`${imdb}:${season}:${episode}`)
    return season === '2' && episode === '2'
      ? Response.json({ intro: { start_sec: 10, end_sec: 70 } })
      : new Response('', { status: 404 })
  }
  await look('tt0000404', true, 31 * DAY)
  const ready = await look('tt0000404', true, 31 * DAY)
  assert.deepEqual(asked, ['tt0000404:1:1', 'tt0000404:2:2', 'tt0000404:1:2', 'tt0000404:2:1'])
  assert.equal(ready.state, 'ready')
  assert.deepEqual(Object.keys(ready.episodes), ['2:2'])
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
  // The patch from the catalogue before: none yet, then sent like the file.
  assert.equal((await viewer('GET', '/v1/catalogue/patch', null, h)).status, 404)
  writeFileSync(join(dir, 'catalogue/watcher.db.patch.gz'), 'patch')
  assert.equal((await viewer('GET', '/v1/catalogue/patch')).status, 401)
  assert.equal(await (await viewer('GET', '/v1/catalogue/patch', null, h)).text(), 'patch')
})

test('an app reading format 3 gets format3/ while both are built, zstd where there is one', async () => {
  const { body } = await signUp()
  const h = bearer(body.session)
  const cat = join(dir, 'catalogue')
  writeFileSync(join(cat, 'watcher.db.json'), '{"version":"v2","format":2,"bytes":3}')
  writeFileSync(join(cat, 'watcher.db.gz'), 'old')
  const get = async (path) => {
    const answer = await viewer('GET', path, null, h)
    return { status: answer.status, type: answer.headers.get('content-type'), text: await answer.text() }
  }
  // Before format 3 is built, a new app gets format 2 as an old one does, gzipped.
  assert.equal(JSON.parse((await get('/v1/catalogue?format=3')).text).version, 'v2')
  assert.deepEqual(await get('/v1/catalogue/file?format=3'), { status: 200, type: 'application/gzip', text: 'old' })
  // Both built: each app its own.
  mkdirSync(join(cat, 'format3'))
  writeFileSync(join(cat, 'format3/watcher.db.json'), '{"version":"v3","format":3,"bytes":3}')
  writeFileSync(join(cat, 'format3/watcher.db.zst'), 'new')
  writeFileSync(join(cat, 'format3/watcher.db.gz'), 'gz3')
  writeFileSync(join(cat, 'format3/watcher.db.patch.zst'), 'p3')
  assert.equal(JSON.parse((await get('/v1/catalogue')).text).version, 'v2')
  assert.equal((await get('/v1/catalogue/file')).text, 'old')
  assert.equal(JSON.parse((await get('/v1/catalogue?format=3')).text).version, 'v3')
  assert.deepEqual(await get('/v1/catalogue/file?format=3'), { status: 200, type: 'application/zstd', text: 'new' })
  assert.equal((await get('/v1/catalogue/patch?format=3')).text, 'p3')
  assert.equal((await get('/v1/catalogue/patch')).status, 404, 'format 2 has no patch here')
  const part = await viewer('GET', '/v1/catalogue/file?format=3', null, { ...h, range: 'bytes=1-' })
  assert.equal(part.status, 206)
  assert.equal(await part.text(), 'ew')
  // After the cut-over format 3 is the folder's own: an old app is told it's newer than it reads.
  rmSync(join(cat, 'format3'), { recursive: true })
  writeFileSync(join(cat, 'watcher.db.json'), '{"version":"v4","format":3,"bytes":3}')
  writeFileSync(join(cat, 'watcher.db.zst'), 'v4z')
  assert.equal(JSON.parse((await get('/v1/catalogue')).text).format, 3)
  assert.equal((await get('/v1/catalogue/file?format=3')).text, 'v4z')
  rmSync(join(cat, 'watcher.db.zst'))
})

test('an app that names the version it read gets that version’s files, or a 409 once the note names another', async () => {
  const { body } = await signUp()
  const h = bearer(body.session)
  const cat = join(dir, 'catalogue')
  const get = async (path, headers = {}) => {
    const answer = await viewer('GET', path, null, { ...h, ...headers })
    return { status: answer.status, tag: answer.headers.get('etag'), text: await answer.text() }
  }
  // As the publish leaves it: v1's files in v/v1/ and as the folder's own, the note naming v1.
  mkdirSync(join(cat, 'v/v1'), { recursive: true })
  for (const [name, text] of [['watcher.db.zst', 'z1'], ['watcher.db.gz', 'g1'], ['watcher.db.patch.zst', 'p1']]) {
    writeFileSync(join(cat, 'v/v1', name), text)
    writeFileSync(join(cat, name), text)
  }
  writeFileSync(join(cat, 'watcher.db.json'), '{"version":"v1","format":3,"bytes":2}')
  assert.deepEqual(await get('/v1/catalogue/file?format=3&v=v1'), { status: 200, tag: '"v1.zst"', text: 'z1' })
  assert.equal((await get('/v1/catalogue/file?v=v1')).text, 'g1')
  assert.equal((await get('/v1/catalogue/patch?format=3&v=v1')).text, 'p1')
  // A publish half done: v2's files in, the note not yet. The folder's own .zst is v2's already,
  // but an app naming v1 still gets v1's; one naming v2 is told to read the note again.
  mkdirSync(join(cat, 'v/v2'))
  writeFileSync(join(cat, 'v/v2/watcher.db.zst'), 'z2')
  writeFileSync(join(cat, 'watcher.db.zst'), 'z2')
  assert.equal((await get('/v1/catalogue/file?format=3&v=v1')).text, 'z1')
  const early = await viewer('GET', '/v1/catalogue/file?format=3&v=v2', null, h)
  assert.equal(early.status, 409)
  assert.deepEqual(await early.json(), { error: { code: 'CATALOGUE_CHANGED', message: 'The catalogue changed meanwhile. Read watcher.db.json again.' }, version: 'v1' })
  // The note flips: a resume of v1 is refused, not joined to v2's bytes.
  writeFileSync(join(cat, 'watcher.db.json'), '{"version":"v2","format":3,"bytes":2}')
  assert.equal((await get('/v1/catalogue/file?format=3&v=v1', { range: 'bytes=1-' })).status, 409)
  assert.equal((await get('/v1/catalogue/patch?format=3&v=v1')).status, 409)
  const resumed = await get('/v1/catalogue/file?format=3&v=v2', { range: 'bytes=1-', 'if-range': '"v2.zst"' })
  assert.deepEqual([resumed.status, resumed.text], [206, '2'])
  // An app that sends no version gets the folder's own, as before; so does one naming the
  // version of a catalogue published before versions had folders of their own.
  assert.equal((await get('/v1/catalogue/file?format=3')).text, 'z2')
  rmSync(join(cat, 'v'), { recursive: true })
  assert.equal((await get('/v1/catalogue/file?format=3&v=v2')).text, 'z2')
  assert.equal((await get('/v1/catalogue/file?format=3&v=..')).status, 409)
})

test('apps update from what was published, and only from the files it lists', async () => {
  const { body } = await signUp()
  const h = bearer(body.session)
  assert.equal((await viewer('GET', '/v1/update')).status, 401)
  assert.equal((await viewer('GET', '/v1/update', null, h)).status, 404, 'nothing published yet')
  const apk = 'Watcher-1.0.2-android.apk'
  writeFileSync(join(dir, 'releases', apk), 'apkbytes')
  writeFileSync(join(dir, 'releases', 'secret.txt'), 'no')
  writeFileSync(join(dir, 'releases/latest.json'), JSON.stringify({
    version: '1.0.2',
    notes: 'Faster streams.',
    files: {
      android: { name: apk, sha256: 'a'.repeat(64), size: 8 },
      linux: { name: '../server.db', sha256: 'b'.repeat(64), size: 1 },
      windows: { name: 'secret.txt', sha256: 'c'.repeat(64), size: 2 },
    },
  }))
  const latest = await read(await viewer('GET', '/v1/update', null, h))
  assert.equal(latest.body.version, '1.0.2')
  assert.deepEqual(Object.keys(latest.body.files), ['android'], 'odd names are left out')
  const file = (name, extra = {}) =>
    viewer('GET', `/v1/update/file?name=${encodeURIComponent(name)}`, null, { ...h, ...extra })
  assert.equal(await (await file(apk)).text(), 'apkbytes')
  const part = await file(apk, { range: 'bytes=3-' })
  assert.equal(part.status, 206)
  assert.equal(await part.text(), 'bytes')
  const chunks = await Promise.all([0, 2, 4, 6].map(async start => {
    const piece = await file(apk, { range: `bytes=${start}-${start + 1}` })
    assert.equal(piece.status, 206)
    assert.equal(piece.headers.get('content-range'), `bytes ${start}-${start + 1}/8`)
    return piece.text()
  }))
  assert.equal(chunks.join(''), 'apkbytes')
  for (const name of ['secret.txt', '../server.db', 'latest.json', 'Watcher-9.9.9-android.apk'])
    assert.equal((await file(name)).status, 404, name)
  assert.equal((await viewer('GET', `/v1/update/file?name=${apk}`)).status, 401)
})

test('a private share link gives the newest apps a set number of times, then stops', async () => {
  const apk = 'Watcher-1.0.2-android.apk'
  const linux = 'Watcher-1.0.2-linux-x86_64.AppImage'
  writeFileSync(join(dir, 'releases', apk), 'apkbytes')
  writeFileSync(join(dir, 'releases', linux), 'linuxbytes')
  writeFileSync(join(dir, 'releases/latest.json'), JSON.stringify({
    version: '1.0.2',
    files: {
      android: { name: apk, sha256: 'a'.repeat(64), size: 8 },
      linux: { name: linux, sha256: 'b'.repeat(64), size: 10 },
    },
  }))
  const made = await read(await admin('POST', '/share-links', { label: 'friends', maxDownloads: 3 }))
  assert.equal(made.status, 201)
  assert.match(made.body.url, /^https:\/\/api\.abhiman\.dev\/v1\/get\/[A-Za-z0-9_-]{32}$/)
  const path = new URL(made.body.url).pathname
  // Never listed with its code, and the code isn't kept.
  const listed = await read(await admin('GET', '/share-links'))
  assert.equal(listed.body.items.length, 1)
  assert.ok(!JSON.stringify(listed.body).includes(path.split('/').pop()))
  assert.ok(!JSON.stringify(readdirSync(dir)).includes('share'))

  const opened = await viewer('GET', path)
  assert.equal(opened.status, 200)
  assert.match(opened.headers.get('x-robots-tag'), /noindex/)
  assert.equal(opened.headers.get('cache-control'), 'no-store')
  const html = await opened.text()
  assert.match(html, /<h1>Download<\/h1>/)
  assert.match(html, /Android/)
  assert.match(html, /Linux/)
  assert.doesNotMatch(html, /Mac/)
  assert.match(html, /<b>3<\/b> of 3 downloads left/)

  const get = (name, headers = {}) => viewer('GET', `${path}/${encodeURIComponent(name)}`, null, headers)
  const left = async () => /<b>(\d+)<\/b> of 3/.exec(await (await viewer('GET', path)).text())?.[1]
  now = Date.now()
  // A download is counted, then sent on to the same file with a resume mark.
  const first = await get(apk)
  assert.equal(first.status, 302)
  const marked = first.headers.get('location')
  assert.match(marked, new RegExp(`^${path}/Watcher-1\\.0\\.2-android\\.apk\\?r=[0-9a-z]+\\.[A-Za-z0-9_-]+$`))
  assert.match(first.headers.get('x-robots-tag'), /noindex/)
  const followed = await viewer('GET', marked)
  assert.equal(await followed.text(), 'apkbytes')
  assert.match(followed.headers.get('content-disposition'), /attachment; filename="Watcher-1\.0\.2-android\.apk"/)
  assert.equal(await left(), '2')
  // Carrying it on with its mark doesn't count; asking for part of a file without one does.
  const resumed = await viewer('GET', marked, null, { range: 'bytes=3-' })
  assert.equal(resumed.status, 206)
  assert.equal(await resumed.text(), 'bytes')
  assert.equal(await left(), '2')
  assert.equal((await get(apk, { range: 'bytes=3-' })).status, 302)
  assert.equal(await left(), '1')
  // A mark is for its own file and link, and can't be made up.
  const mark = new URL(marked, 'http://service').searchParams.get('r')
  assert.equal((await viewer('GET', `${path}/${linux}?r=${mark}`, null, { range: 'bytes=1-' })).status, 302)
  assert.equal(await left(), undefined, 'none left')
  assert.match(await (await viewer('GET', path)).text(), /used 3 times/)
  // Used up: nothing new, however it's asked for, but the counted download can still be carried on.
  assert.equal((await get(apk)).status, 410, 'three downloads, then no more')
  assert.equal((await get(apk, { range: 'bytes=1-' })).status, 410)
  assert.equal((await viewer('GET', `${path}/${apk}?r=${mark.split('.')[0]}.${'A'.repeat(43)}`, null, { range: 'bytes=1-' })).status, 410)
  assert.equal((await viewer('GET', `${path}/${apk}?r=nonsense`, null, { range: 'bytes=1-' })).status, 410)
  assert.equal(await (await viewer('GET', marked, null, { range: 'bytes=7-' })).text(), 's')
  // The whole file again with the mark counts once the redirect is long followed, and a mark lasts a day.
  now += 2 * 60 * 1000
  assert.equal((await viewer('GET', marked)).status, 410)
  assert.equal((await viewer('GET', marked, null, { range: 'bytes=7-' })).status, 206)
  now += DAY
  assert.equal((await viewer('GET', marked, null, { range: 'bytes=7-' })).status, 410)
  now = null
  // Only the files published, and only with a real code.
  assert.equal((await get('latest.json')).status, 404)
  assert.equal((await get('../server.db')).status, 404)
  assert.equal((await viewer('GET', `/v1/get/${'x'.repeat(32)}`)).status, 404)
  assert.equal((await viewer('GET', '/v1/get/short')).status, 404)

  // Turned off, it answers as if it never existed; out of days, the same.
  const other = await read(await admin('POST', '/share-links', { days: 1 }))
  const otherPath = new URL(other.body.url).pathname
  assert.equal((await viewer('GET', otherPath)).status, 200)
  assert.equal((await read(await admin('DELETE', `/share-links/${other.body.link.id}`))).body.open, false)
  assert.equal((await viewer('GET', otherPath)).status, 404)
  const third = await read(await admin('POST', '/share-links', { days: 1 }))
  now = Date.now() + 2 * DAY
  assert.equal((await viewer('GET', new URL(third.body.url).pathname)).status, 404)
  // Limits on what a link can be made with.
  assert.equal((await admin('POST', '/share-links', { maxDownloads: 0 })).status, 400)
  assert.equal((await admin('POST', '/share-links', { days: 9999 })).status, 400)
  assert.equal((await viewer('POST', '/share-links', { maxDownloads: 15 })).status, 404, 'not on the public side')
  // Opening a working link never runs into the limit on tries; wrong codes do.
  for (let i = 0; i < 70; i++) assert.equal((await viewer('GET', path)).status, 200)
  let refused = 0
  for (let i = 0; i < 70; i++) if ((await viewer('GET', `/v1/get/${'y'.repeat(32)}`)).status === 429) refused++
  assert.ok(refused > 0, 'guessing is slowed')
  assert.equal((await viewer('GET', path)).status, 200, 'and the real link still opens')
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

test('the seek check only orders copies: those that can’t skip ahead, or are gone, come last', async () => {
  const { gather, rankBySeeking } = await import('../src/addons.js')
  const { openDb } = await import('../src/db.js')
  const { store } = openDb(':memory:')
  const manifest = { id: 'files', name: 'Files', version: '1', resources: ['stream'], types: ['movie'], idPrefixes: ['tt'] }
  await store.write('watcher:addons', [{ key: 'k1', url: 'https://files.example/manifest.json', manifest, enabled: true }])
  const streams = ['whole', 'gone', 'parts', 'busy'].map((n) => ({ url: `https://${n}.example/${n}.mp4`, name: n }))
  const net = {
    lookup: async () => [{ address: '93.184.216.34', family: 4 }],
    fetch: async (url) => {
      const host = new URL(url).hostname
      if (host === 'files.example') return new Response(JSON.stringify({ streams }))
      if (host === 'whole.example') return new Response('x', { status: 200 })
      if (host === 'gone.example') return new Response(null, { status: 404 })
      if (host === 'busy.example') return new Response(null, { status: 403 })
      return new Response(null, { status: 206, headers: { 'content-range': 'bytes 0-0/9' } })
    },
  }
  const deps = { store, net, secret: 's'.repeat(40), now: Date.now(), defer: (w) => w.catch(() => {}) }
  // The first answer doesn't wait for the hosts: nothing is known yet, so the add-on's order.
  const found = await gather('movie', 'tt1', deps)
  assert.deepEqual(found.streams.map((s) => s.name), ['whole', 'gone', 'parts', 'busy'])
  assert.deepEqual(found.streams.map((s) => s.seeks), [null, null, null, null])
  // Checked after it, so the next answer has them. Nothing is dropped; the order is a hint.
  await later()
  net.fetch = async (url) =>
    new URL(url).hostname === 'files.example' ? new Response(JSON.stringify({ streams })) : new Response(null, { status: 206 })
  const again = await gather('movie', 'tt1', { ...deps, now: Date.now() })
  assert.deepEqual(again.streams.map((s) => s.name), ['parts', 'busy', 'whole', 'gone'])
  assert.deepEqual(again.streams.map((s) => s.seeks), [true, null, false, null])
  assert.equal(again.streams[3].answers, false)
  assert.deepEqual(rankBySeeking([{ seeks: false }, { answers: false }, {}]), [{}, { seeks: false }, { answers: false }])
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

// Batch 5. Add-ons here are given straight to the store, as the admin page would have saved them.
const PUBLIC = async () => [{ address: '93.184.216.34', family: 4 }]
const answer = (body, init) => new Response(typeof body === 'string' ? body : JSON.stringify(body), init)
const later = () => new Promise((resolve) => setTimeout(resolve, 30)) // lets deferred writes land
const within = (ms, promise) =>
  Promise.race([promise, new Promise((_, reject) => setTimeout(() => reject(new Error(`still waiting after ${ms}ms`)), ms))])
const addonAt = (key, host, m) =>
  ({ key, url: `https://${host}/manifest.json`, manifest: m, enabled: true, addedAt: 0, checkedAt: Date.now(), problem: null })
const share = (...addons) => s.store.write('watcher:addons', addons)
const lookUp = (session, query) => viewer('GET', `/v1/streams?${query}`, null, bearer(session)).then(read)
const film = (id, extra = {}) => ({ id, name: id, version: '1', resources: ['stream'], types: ['movie'], ...extra })
const serverFile = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')

test('a malformed manifest drops only its own add-on, and the add-ons pages still open', async () => {
  const { body } = await signUp()
  net.lookup = PUBLIC
  net.fetch = async (url) => answer({ streams: [{ url: `https://cdn.example/${new URL(url).hostname}.mp4` }] })
  await share(
    addonAt('bad1', 'bad1.example', film('Bad one', { idPrefixes: 'tt' })),
    addonAt('bad2', 'bad2.example', film('Bad two', { resources: [{ name: 'stream', types: { movie: true } }], catalogs: 'x' })),
    addonAt('bad3', 'bad3.example', null),
    addonAt('good', 'good.example', film('Good'))
  )
  const found = await lookUp(body.session, 'type=movie&id=tt1')
  assert.equal(found.status, 200)
  assert.ok(found.body.streams.some((st) => st.addon === 'Good'))
  assert.equal((await viewer('GET', '/v1/addons', null, bearer(body.session))).status, 200)
  assert.equal((await admin('GET', '/addons')).status, 200)
  assert.equal((await lookUp(body.session, 'type=series&name=Show&ep=1:1')).status, 200)

  // A check that finds the manifest broken keeps the one there and says so.
  net.fetch = async () => answer(film('Good', { version: '2', resources: 'stream' }))
  const checked = (await read(await admin('POST', '/addons/good/check'))).body
  assert.ok(checked.lastError)
  assert.equal((await s.store.read('watcher:addons')).find((a) => a.key === 'good').manifest.version, '1')
})

test('manifest text is clipped and cleaned, and only the fields used are kept', async () => {
  net.lookup = PUBLIC
  const long = 'N'.repeat(500)
  net.fetch = async () => answer({
    id: 'x', name: `Evil‮gnp.exe\u0007${long}`, version: 'v'.repeat(200), description: 'd'.repeat(5000),
    resources: ['stream', 'catalog'], types: ['movie'], secretKey: 'not kept', behaviorHints: { p2p: true, extra: 'x' },
  })
  const added = await read(await admin('POST', '/addons', { manifestUrl: 'https://x.example/manifest.json' }))
  assert.equal(added.status, 201)
  assert.ok(added.body.name.length <= 100)
  assert.doesNotMatch(added.body.name, /[‮\u0007]/)
  const [kept] = await s.store.read('watcher:addons')
  assert.equal(kept.manifest.secretKey, undefined)
  assert.ok(kept.manifest.version.length <= 40 && kept.manifest.description.length <= 500)
  assert.deepEqual(kept.manifest.resources, ['stream'])
  assert.deepEqual(Object.keys(kept.manifest.behaviorHints).sort(), ['adult', 'configurable', 'configurationRequired', 'p2p'])

  // A name saved before the cleaning is cleaned wherever it's copied.
  const { body } = await signUp()
  await share(addonAt('old', 'old.example', film(`Old‮${long}`)))
  net.fetch = async () => answer({ streams: [{ url: 'https://cdn.example/a.mp4' }, { infoHash: 'a'.repeat(40) }] })
  await admin('PATCH', '/addons/old', { torrentsTrusted: true, torrentLicence: 'CC' })
  const found = (await lookUp(body.session, 'type=movie&id=tt1')).body
  for (const st of found.streams) assert.ok(st.addon.length <= 100 && !st.addon.includes('‮'), st.kind)
  assert.ok(s.db.prepare('SELECT addon FROM torrents').get().addon.length <= 100)
  net.fetch = async () => { throw new Error('down') }
  const failed = (await lookUp(body.session, 'type=movie&id=tt2')).body.failed
  assert.ok(failed[0].length <= 100 && !failed[0].includes('‮'))
})

test('subtitle languages are one code each, the totals are capped, and links are fixed', async () => {
  const { body } = await signUp()
  net.lookup = PUBLIC
  const subs = (lang, n) => Array.from({ length: n }, (_, i) => ({ url: `https://subs.example/${lang.trim()}-${i}.srt`, lang }))
  const letters = (i) => `l${String.fromCharCode(97 + (i % 26))}${String.fromCharCode(97 + Math.floor(i / 26))}`
  const many = Array.from({ length: 60 }, (_, i) => ({ url: `https://subs.example/s${i}.srt`, lang: letters(i) }))
  net.fetch = async (url) => url.includes('/subtitles/')
    ? answer({ subtitles: [...subs('en', 5), ...subs('EN ', 5), ...subs('eng', 5)] })
    : answer({ streams: [
      { url: 'https://cdn.example/a.mp4', subtitles: many },
      { ytId: 'bad id!', externalUrl: 'https://watch.example/x' },
      { externalUrl: 'http://watch.example/y' },
    ] })
  await share(addonAt('both', 'both.example', film('Both', { resources: ['stream', 'subtitles'] })))
  const found = (await lookUp(body.session, 'type=movie&id=tt1')).body
  assert.deepEqual([...new Set(found.subtitles.map((x) => x.lang))], ['eng'])
  assert.equal(found.subtitles.length, 8)
  assert.equal(found.streams.find((st) => st.kind === 'file').subtitles.length, 20)
  const links = found.streams.filter((st) => st.kind === 'link').map((st) => st.externalUrl)
  assert.deepEqual(links.sort(), ['https://watch.example/x', 'https://watch.example/y'])
  const { languageOf } = await import('../src/addons.js')
  assert.deepEqual(['fr', 'fra', 'FRE', 'pt-BR', 'de_DE', '<b>', ''].map(languageOf), ['fre', 'fre', 'fre', 'pob', 'ger', null, null])
})

test('lookups that never answer, redirects and errors don’t hold anything open, and a BOM is fine', async () => {
  const { fetchSafely } = await import('../src/addons.js')
  const never = () => new Promise(() => {})
  await assert.rejects(
    within(1500, fetchSafely('https://slow.example/x.json', { limit: 100, ms: 50, net: { lookup: never, fetch: async () => answer({}) } })),
    /too long to answer/
  )
  let cancelled = 0
  const body = () => new ReadableStream({ pull(c) { c.enqueue(new Uint8Array(10)) }, cancel() { cancelled++ } })
  const hops = {
    'https://a.example/x.json': () => new Response(body(), { status: 302, headers: { location: 'https://b.example/x.json' } }),
    'https://b.example/x.json': () => new Response(body(), { status: 500 }),
  }
  await assert.rejects(
    fetchSafely('https://a.example/x.json', { limit: 100, ms: 1000, net: { lookup: PUBLIC, fetch: async (u) => hops[u]() } }),
    /answered 500/
  )
  assert.equal(cancelled, 2)

  net.lookup = PUBLIC
  net.fetch = async () => answer(`﻿${JSON.stringify(manifest('bom'))}`)
  assert.equal((await admin('POST', '/addons', { manifestUrl: 'https://bom.example/manifest.json' })).status, 201)

  // A host that never resolves can't hold up the seeking check past its limit.
  const { body: user } = await signUp()
  net.lookup = async (host) => (host === 'stuck.example' ? never() : PUBLIC())
  net.fetch = async () => answer({ streams: [{ url: 'https://stuck.example/a.mp4' }] })
  await share(addonAt('s1', 'addon.example', film('Stuck')))
  const found = await within(4500, lookUp(user.session, 'type=movie&id=tt1'))
  assert.equal(found.body.streams[0].seeks, null)
  assert.match(serverFile('Dockerfile'), /UV_THREADPOOL_SIZE=16/)
})

test('streams, subtitles and trackers on a home network are dropped, and only safe headers pass', async () => {
  const { streamKind, streamHeaders } = await import('../src/addons.js')
  const { trackersOf } = await import('../src/torrents.js')
  for (const url of [
    'http://192.168.1.10/a.mp4', 'http://localhost:8080/a.mp4', 'http://[::ffff:127.0.0.1]/a.mp4', 'http://[::1]/a.mp4',
    'http://nas.local/a.mp4', 'http://100.64.1.1/a.mp4', 'http://[fd12::1]/a.mp4', 'http://[fe80::1]/a.mp4',
    'http://10.1.2.3/a.mp4', 'http://127.1/a.mp4', 'http://router/a.mp4', 'http://169.254.169.254/latest',
  ])
    assert.equal(streamKind({ url }), null, url)
  assert.equal(streamKind({ url: 'http://host.example/a.mp4' }), 'file')
  assert.deepEqual(
    trackersOf(['tracker:udp://127.1:80', 'tracker:udp://[::1]:6969', 'tracker:http://tracker.local/announce', 'tracker:udp://10.0.0.1:80', 'tracker:udp://t.example:80']),
    ['udp://t.example:80']
  )
  const asked = {
    'user-agent': 'Player/1.0', origin: 'https://site.example', Cookie: 'a=1', Authorization: 'x',
    Referer: 'https://site.example/é', 'X-Forwarded-For': '127.0.0.1', Range: 'bytes=0-',
  }
  assert.deepEqual(streamHeaders({ behaviorHints: { proxyHeaders: { request: asked } } }), { 'User-Agent': 'Player/1.0', Origin: 'https://site.example' })
  assert.equal(streamHeaders({ behaviorHints: { proxyHeaders: { request: { Referer: 'r'.repeat(513) } } } }), undefined)

  const { body } = await signUp()
  net.lookup = PUBLIC
  net.fetch = async (url) => url.includes('/subtitles/')
    ? answer({ subtitles: [{ url: 'https://10.0.0.1/a.srt', lang: 'en' }, { url: 'https://subs.example/a.srt', lang: 'en' }] })
    : answer({ streams: [
      { url: 'http://192.168.1.10/a.mp4' },
      { url: 'HTTP://Host.Example/a b.mp4' },
      { infoHash: 'd'.repeat(40), fileIdx: 100000 },
      { infoHash: 'e'.repeat(40), fileIdx: 99999 },
    ] })
  await share(addonAt('p', 'p.example', film('P', { resources: ['stream', 'subtitles'] })))
  const found = (await lookUp(body.session, 'type=movie&id=tt1')).body
  assert.deepEqual(found.streams.map((st) => st.url), ['http://host.example/a%20b.mp4'])
  assert.equal(found.skippedWhy.private, 1)
  assert.equal(found.subtitles.length, 1)
  await admin('PATCH', '/addons/p', { torrentsTrusted: true, torrentLicence: 'CC' })
  const trusted = (await lookUp(body.session, 'type=movie&id=tt1&fresh=1')).body
  assert.deepEqual(trusted.streams.filter((st) => st.kind === 'torrent').map((st) => st.fileIdx), [null, 99999])
})

test('one person’s own add-ons never decide a matched title for anyone else', async () => {
  const { findByName, ownList } = await import('../src/addons.js')
  net.lookup = PUBLIC
  net.fetch = async (url) => answer({ metas: url.includes('own.example') ? [{ id: 'kitsu:999', name: 'Show' }] : [] })
  const searchable = { types: ['series'], catalogs: [{ type: 'series', id: 'search', extra: [{ name: 'search' }] }] }
  await s.store.write(ownList('a'), [addonAt('own', 'own.example', film('Own', searchable))])
  await share()
  const deps = (who) => ({ store: s.store, net, list: ownList(who), defer: (w) => w.catch(() => {}) })
  assert.equal(await findByName('series', ['Show'], null, deps('a')), 'kitsu:999')
  await later()
  assert.equal(await findByName('series', ['Show'], null, deps('b')), null)

  net.fetch = async () => answer({ metas: [{ id: 'javascript:alert(1)', name: 'Other' }, { id: 'x/../y', name: 'Other' }] })
  assert.equal(await findByName('series', ['Other'], null, deps('b')), null)
})

test('only shared add-ons put torrents up for review, with who and where, and trust goes with the add-on', async () => {
  const { DAILY_ENTRIES, torrentLedger } = await import('../src/torrents.js')
  const { ownList } = await import('../src/addons.js')
  const { body } = await signUp()
  const me = (await read(await admin('GET', '/people'))).body.items[0]
  const own = 'f'.repeat(40)
  const ledger = torrentLedger({ db: s.db })
  ledger.offered({ hash: own, name: 'Film', addon: 'Earlier', type: 'movie' })
  ledger.decide(own, { decision: 'approved', licence: 'Public domain' })
  net.lookup = PUBLIC
  const hashes = Array.from({ length: DAILY_ENTRIES + 5 }, (_, i) => i.toString(16).padStart(40, '0'))
  net.fetch = async (url) =>
    answer({ streams: (url.includes('own.example') ? [own] : hashes).map((h) => ({ infoHash: h, name: 'Film' })) })
  await share(addonAt('shared1', 'shared.example', film('Shared')))
  await s.store.write(ownList(me.id), [addonAt('own1', 'own.example', film('Own'))])

  const found = (await lookUp(body.session, 'type=movie&id=tt1')).body
  assert.equal(found.streams.length, 0, 'an approved hash from someone’s own add-on doesn’t play')
  assert.equal(count('torrents'), DAILY_ENTRIES + 1)
  assert.equal(s.db.prepare('SELECT seen FROM torrents WHERE hash = ?').get(own).seen, 1, 'nor is it recorded')
  const detail = (await read(await admin('GET', `/torrents/${hashes[0]}`))).body
  assert.equal(detail.addonHost, 'shared.example')
  assert.deepEqual(detail.offeredBy, { id: me.id, username: 'ravi' })
  assert.equal((await read(await admin('GET', `/torrents/${own}`))).body.offeredBy, null)

  // It never said p2p, but its torrents came up for review, so trust can be offered.
  const listed = (await read(await admin('GET', '/addons'))).body.items[0]
  assert.equal(listed.offersTorrents, true)
  await admin('PATCH', '/addons/shared1', { torrentsTrusted: true, torrentLicence: 'CC' })
  assert.equal(count('trusted_addons'), 1)
  await admin('DELETE', '/addons/shared1')
  assert.equal(count('trusted_addons'), 0)
  assert.equal(logged('addon_torrents_distrusted').length, 1)
})

test('an admin edit made while a lookup runs isn’t undone by it', async () => {
  const { body } = await signUp()
  net.lookup = PUBLIC
  let release
  const held = new Promise((resolve) => { release = resolve })
  net.fetch = async (url) => {
    if (url.includes('slow.example')) {
      await held
      throw new Error('gone')
    }
    return answer({ streams: [] })
  }
  await share(addonAt('slow', 'slow.example', manifest('slow')), addonAt('other', 'other.example', manifest('other')))
  const looking = lookUp(body.session, 'type=movie&id=tt1')
  await later()
  assert.equal((await admin('PATCH', '/addons/other', { enabled: false })).status, 200)
  release()
  await looking
  await later()
  const items = (await read(await admin('GET', '/addons'))).body.items
  assert.equal(items.find((a) => a.id === 'other').enabled, false)
  assert.equal(items.find((a) => a.id === 'slow').lastError, 'Stopped answering.')
})

test('a later anime season plays its own entry, or nothing, with the reason', async () => {
  const { body } = await signUp()
  net.lookup = PUBLIC
  const entries = { Show: 'kitsu:1', 'Show Season 2': 'kitsu:2' }
  net.fetch = async (url) => {
    const path = new URL(url).pathname
    const search = /search=([^/]+)\.json$/.exec(path)
    if (search) {
      const name = decodeURIComponent(search[1])
      return answer({ metas: entries[name] ? [{ id: entries[name], name }] : [] })
    }
    const id = /\/stream\/series\/(.+)\.json$/.exec(path)?.[1]
    if (id) return answer({ streams: [{ url: `https://cdn.example/${id}.mp4` }] })
    return new Response(null, { status: 206 })
  }
  await share(addonAt('anime', 'anime.example', {
    id: 'a', name: 'Anime', version: '1', resources: ['stream'], types: ['series'], idPrefixes: ['kitsu'],
    catalogs: [{ type: 'anime', id: 'kitsu-search', extra: [{ name: 'search' }] }],
  }))
  const urls = async (ep) => (await lookUp(body.session, `type=series&name=Show&ep=${ep}`)).body.streams.map((st) => st.url)
  assert.deepEqual(await urls('1:3'), ['https://cdn.example/kitsu:1:3.mp4'])
  assert.deepEqual(await urls('2:3'), ['https://cdn.example/kitsu:2:3.mp4'])
  const missing = (await lookUp(body.session, 'type=series&name=Show&ep=3:3')).body
  assert.deepEqual(missing.streams, [])
  assert.equal(missing.reason, 'season_not_found')
  assert.match(missing.message, /Season 3/)
})

test('sign-in limits count failures by the stored name, with backoff, not a lockout', async () => {
  now = 1_000_000_000_000
  await signUp()
  for (let i = 0; i < 15; i++) assert.equal((await signIn('ravi', pc())).status, 200, `sign-in ${i}`)
  for (const name of ['ravi', ' Ravi', 'RAVI ', ' ravi ', 'Ravi'])
    assert.equal((await signIn(name, pc(), 'wrong password')).status, 401)
  assert.equal((await signIn('ravi', pc())).status, 429, 'five failures in any spelling make the next wait')
  now += 1000
  assert.equal((await signIn(' RAVI ', pc())).status, 200, 'a short wait, then it works')
  assert.equal((await signIn('ravi', pc(), 'wrong password')).status, 401, 'and a success starts the count again')
  await signIn('x'.repeat(300), pc(), 'wrong password')
  const names = s.db.prepare("SELECT name FROM limits WHERE name LIKE 'signin%'").all().map((r) => r.name)
  assert.deepEqual(names.sort(), ['signin-ip:local', 'signin-user:ravi@local'])
})

test('failing on purpose from elsewhere doesn’t keep a friend from signing in', async () => {
  now = 1_000_000_000_000
  const proxySecret = 'p'.repeat(40)
  s = build({ ...settings(), WATCHER_PROXY_SECRET: proxySecret }, net, clock)
  await signUp()
  const from = (ip, password) =>
    viewer('POST', '/v1/signin', { username: 'ravi', password, device: pc() }, {
      'x-real-ip': ip,
      'x-watcher-proxy': proxySecret,
    }).then(read)
  for (let i = 0; i < 12; i++) await from('6.6.6.6', 'wrong password')
  assert.equal((await from('6.6.6.6', 'correct horse')).status, 429, 'the one guessing waits')
  assert.equal((await from('1.2.3.4', 'correct horse')).status, 200, 'the friend gets in')
})

test('an account gets 20 failed sign-ins an hour from everywhere together, but not where it signs in', async () => {
  now = 1_000_000_000_000
  const proxySecret = 'p'.repeat(40)
  s = build({ ...settings(), WATCHER_PROXY_SECRET: proxySecret }, net, clock)
  await signUp()
  const from = (ip, password) =>
    viewer('POST', '/v1/signin', { username: 'ravi', password, device: pc() }, {
      'x-real-ip': ip,
      'x-watcher-proxy': proxySecret,
    })
  // Ravi signs in at home.
  assert.equal((await from('1.2.3.4', 'correct horse')).status, 200)
  // A guess each from 20 different /64s, each well within its own limits.
  for (let i = 0; i < 20; i++) assert.equal((await from(`2001:db8:${i.toString(16)}::1`, 'wrong password')).status, 401)
  // The next, from yet another, is told to wait, and for how long.
  const held = await from('2001:db8:99::1', 'correct horse')
  assert.equal(held.status, 429)
  assert.equal(held.headers.get('retry-after'), '1')
  assert.match((await held.json()).error.message, /failed sign-ins for this account/)
  // At home it still works.
  assert.equal((await from('1.2.3.4', 'correct horse')).status, 200)
  // The wait doubles with each failure past the 20: the queue of password checks can't be
  // filled for one account.
  now += 1000
  assert.equal((await from('2001:db8:98::1', 'wrong password')).status, 401)
  const longer = await from('2001:db8:97::1', 'wrong password')
  assert.equal(longer.status, 429)
  assert.equal(longer.headers.get('retry-after'), '2')
  // An hour after the last failure it's forgotten.
  now += 60 * 60 * 1000 + 1000
  assert.equal((await from('2001:db8:96::1', 'correct horse')).status, 200)
})

test('X-Real-IP counts only with the secret nginx sends', async () => {
  const proxySecret = 'p'.repeat(40)
  s = build({ ...settings(), WATCHER_PROXY_SECRET: proxySecret }, net, clock)
  const attempt = (headers) =>
    viewer('POST', '/v1/signin', { username: 'nobody', password: 'wrong password', device: pc() }, headers)
  await attempt({ 'x-real-ip': '1.2.3.4' })
  await attempt({ 'x-real-ip': '5.6.7.8', 'x-watcher-proxy': 'wrong' })
  await attempt({ 'x-real-ip': '9.9.9.9', 'x-watcher-proxy': proxySecret })
  const rows = s.db.prepare("SELECT name, count FROM limits WHERE name LIKE 'signin-ip:%' ORDER BY name").all()
  assert.deepEqual(rows.map((r) => [r.name, r.count]), [['signin-ip:9.9.9.9', 1], ['signin-ip:local', 2]])
})

test('sign-in and reset act on the account as it is once the password hash is done', async () => {
  await signUp()
  const user = s.accounts.userBy('username', 'ravi')
  const signing = s.accounts.signIn({ username: 'ravi', password: 'correct horse', device: pc() })
  s.accounts.setStatus(user, 'disabled')
  await assert.rejects(signing, { code: 'DISABLED' })
  s.accounts.setStatus(user, 'active')

  const { code } = s.accounts.createReset(user)
  const resetting = s.accounts.reset({ username: 'ravi', code, password: 'a new password', device: pc() })
  s.accounts.createReset(user) // replaces the code while the new password is hashed
  await assert.rejects(resetting, { code: 'BAD_CODE' })
  assert.equal((await signIn('ravi', pc())).status, 200, 'the password is unchanged')

  // A device that can't be linked changes nothing, and the code still works from the right one.
  const fresh = s.accounts.createReset(user)
  const refused = await read(await viewer('POST', '/v1/reset', { username: 'ravi', code: fresh.code, password: 'a new password', device: pc('c') }))
  assert.equal(refused.body.error.code, 'DEVICE_LIMIT')
  assert.equal((await signIn('ravi', pc())).status, 200)
  assert.equal(logged('device_refused').length, 1, 'the refusal is still in the activity')
  assert.equal((await viewer('POST', '/v1/reset', { username: 'ravi', code: fresh.code, password: 'a new password', device: pc() })).status, 200)
})

test('a sign-up sent again after its reply was lost signs in to the account it made', async () => {
  const { code } = await invite()
  const send = (username, password, device = pc()) =>
    viewer('POST', '/v1/signup', { invite: code, username, password, device }).then(read)
  assert.equal((await send('ravi', 'correct horse')).status, 201)
  const again = await send('Ravi', 'correct horse')
  assert.equal(again.status, 201)
  assert.equal(again.body.username, 'ravi')
  assert.ok(again.body.session && again.body.renewal)
  assert.equal(count('users'), 1)
  assert.equal((await send('ravi', 'wrong password')).body.error.code, 'BAD_INVITE')
  assert.equal((await send('sita', 'correct horse', pc('c'))).body.error.code, 'BAD_INVITE')
  now = Date.now() + 2 * DAY
  assert.equal((await send('ravi', 'correct horse')).body.error.code, 'BAD_INVITE', 'not after a day')
})

test('passwords guessed through a sign-up sent again count against the account, as sign-ins do', async () => {
  now = 1_000_000_000_000
  const proxySecret = 'p'.repeat(40)
  s = build({ ...settings(), WATCHER_PROXY_SECRET: proxySecret }, net, clock)
  const { code } = await invite()
  const send = (ip, password) =>
    viewer('POST', '/v1/signup', { invite: code, username: 'ravi', password, device: pc() }, {
      'x-real-ip': ip,
      'x-watcher-proxy': proxySecret,
    }).then(read)
  assert.equal((await send('1.2.3.4', 'correct horse')).status, 201)
  // Guesses from 20 /64s, each under the sign-up limit of its own: each fails as a bad invite.
  for (let i = 0; i < 20; i++) assert.equal((await send(`2001:db8:${i.toString(16)}::1`, `wrong password ${i}`)).body.error.code, 'BAD_INVITE')
  assert.equal(s.db.prepare("SELECT count FROM limits WHERE name = 'signin-account:ravi'").get()?.count, 20)
  // The next, even with the right password, waits; sign-ins elsewhere too.
  const held = await send('2001:db8:99::1', 'correct horse')
  assert.equal(held.status, 429)
  assert.match(held.body.error.message, /failed sign-ins for this account/)
  const elsewhere = await viewer('POST', '/v1/signin', { username: 'ravi', password: 'correct horse', device: pc() }, { 'x-real-ip': '2001:db8:98::1', 'x-watcher-proxy': proxySecret })
  assert.equal(elsewhere.status, 429)
  // Where the account was made, it still works.
  assert.equal((await send('1.2.3.4', 'correct horse')).status, 201)
})

test('a save made from an older copy of the synced data is refused, not let undo a newer one', async () => {
  const { body } = await signUp()
  const h = bearer(body.session)
  const tagOf = (r) => r.headers.get('etag')
  const first = await viewer('GET', '/v1/sync', null, h)
  const tag = tagOf(first)
  assert.match(tag, /^"[0-9a-f]+"$/)
  const phone = { list: ['dune'], progress: {}, region: 'IN' }
  const saved = await viewer('PUT', '/v1/sync', phone, { ...h, 'if-match': tag })
  assert.equal(saved.status, 200)
  assert.notEqual(tagOf(saved), tag)
  const pc = await read(await viewer('PUT', '/v1/sync', { list: [], progress: {}, region: 'IN' }, { ...h, 'if-match': tag }))
  assert.equal(pc.status, 412)
  assert.equal(pc.body.error.code, 'SYNC_CHANGED')
  assert.deepEqual((await read(await viewer('GET', '/v1/sync', null, h))).body.list, ['dune'])
  const again = await viewer('PUT', '/v1/sync', { list: ['dune', 'heat'], progress: {}, region: 'IN' }, { ...h, 'if-match': tagOf(saved) })
  assert.equal(again.status, 200)
  assert.equal((await viewer('PUT', '/v1/sync', phone, h)).status, 200, 'an older app, with no tag, saves as before')
})

test('synced data is checked before it’s saved', async () => {
  const { body } = await signUp()
  const put = (sync) => viewer('PUT', '/v1/sync', sync, bearer(body.session)).then(read)
  const good = { list: ['dune'], progress: { dune: { time: 5.5, duration: 9000, updated: 1700000000000 } }, region: 'GB' }
  assert.equal((await put(good)).status, 200)
  for (const bad of [
    { ...good, extra: 1 },
    { ...good, list: Array(5001).fill('x') },
    { ...good, list: [5] },
    { ...good, list: ['x'.repeat(201)] },
    { ...good, progress: { dune: { time: 'soon' } } },
    { ...good, progress: { dune: { time: 1, note: 'x' } } },
    { ...good, progress: { dune: [] } },
    { ...good, progress: Object.fromEntries(Array.from({ length: 20001 }, (_, i) => [`t${i}`, { time: 1 }])) },
    { ...good, region: 'India' },
    [],
  ]) {
    const r = await put(bad)
    assert.equal(r.status, 400, JSON.stringify(bad).slice(0, 60))
    assert.equal(r.body.error.code, 'BAD_SYNC')
  }
  assert.deepEqual((await read(await viewer('GET', '/v1/sync', null, bearer(body.session)))).body, good)
})

test('each device’s app version reaches the admin, and apps that don’t say still work', async () => {
  const { body } = await signUp()
  const device = async () => (await read(await admin('GET', '/people'))).body.items[0].devices[0]
  assert.equal((await viewer('GET', '/v1/sync', null, bearer(body.session))).status, 200)
  assert.equal((await device()).appVersion, null)
  assert.equal((await device()).appSeenAt, null)
  for (const app of ['1.4.0 windows', '<script> windows', 'x'.repeat(100)])
    assert.equal((await viewer('GET', '/v1/sync', null, { ...bearer(body.session), 'x-watcher-app': app })).status, 200)
  assert.equal((await device()).appVersion, '1.4.0')
  assert.ok((await device()).appSeenAt)
  const renewed = await read(await viewer('POST', '/v1/renew', { renewal: body.renewal, hardware: pc().hardware }, { 'x-watcher-app': '1.5.0 windows' }))
  assert.equal(renewed.status, 200)
  assert.equal((await device()).appVersion, '1.5.0')
})

test('an existing database is upgraded to the newest schema without losing anything', async () => {
  const { DatabaseSync } = await import('node:sqlite')
  const { MIGRATIONS, openDb } = await import('../src/db.js')
  const path = join(dir, 'old.db')
  const old = new DatabaseSync(path)
  old.exec(MIGRATIONS[0])
  old.prepare("INSERT INTO users (id, username, password, joined_at) VALUES ('u1', 'ravi', 'scrypt$x', 1)").run()
  old.prepare("INSERT INTO devices (id, user_id, slot, platform, label, hardware, linked_at) VALUES ('d1', 'u1', 'pc', 'windows', 'Desk', 'h', 1)").run()
  old.prepare("INSERT INTO renewals VALUES ('t', 'd1', 2)").run()
  old.prepare("INSERT INTO torrents (hash, name, addon, seen, first_at, last_at) VALUES (?, 'Film', 'A', 3, 1, 2)").run('a'.repeat(40))
  old.close()
  const { db } = openDb(path)
  assert.equal(db.prepare('SELECT version FROM schema_version').get().version, MIGRATIONS.length)
  assert.equal(db.prepare('SELECT username FROM users').get().username, 'ravi')
  assert.equal(db.prepare('SELECT label FROM devices').get().label, 'Desk')
  assert.equal(db.prepare('SELECT count(*) n FROM renewals').get().n, 1)
  assert.equal(db.prepare('SELECT seen FROM torrents').get().seen, 3)
  const columns = (table) => db.prepare(`PRAGMA table_info(${table})`).all().map((c) => c.name)
  for (const c of ['app_version', 'app_seen_at', 'renewal_previous', 'renewal_rotated_at', 'renewal_session'])
    assert.ok(columns('devices').includes(c), c)
  for (const c of ['addon_key', 'addon_host', 'offered_by']) assert.ok(columns('torrents').includes(c), c)
  db.close()
  // Opening again changes nothing, and the release before still writes its rows by position.
  const again = openDb(path).db
  assert.equal(again.prepare('SELECT count(*) n FROM schema_version').get().n, 1)
  again.prepare("INSERT INTO renewals VALUES ('t2', 'd1', 3)").run()
  again.prepare("INSERT INTO resets VALUES ('c', 'u1', 3)").run()
  again.close()
})

test('health checks the database and the catalogue, and each request is logged once, without its query', async () => {
  assert.equal((await viewer('GET', '/v1/health')).status, 503, 'no catalogue file yet')
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), 'x')
  const ok = await viewer('GET', '/v1/health')
  assert.equal(ok.status, 200)
  assert.deepEqual(await ok.json(), { ok: true })
  const { serve } = await import('../src/main.js')
  const lines = []
  const server = await serve(s.viewer, 0, '127.0.0.1', (line) => lines.push(line))
  try {
    const res = await fetch(`http://127.0.0.1:${server.address().port}/v1/health?code=SECRET-CODE`, {
      headers: { authorization: 'Bearer hidden-token' },
    })
    await res.text()
    const id = res.headers.get('x-request-id')
    assert.match(id, /^[0-9a-f]{12}$/)
    await later()
    assert.equal(lines.length, 1)
    assert.match(lines[0], new RegExp(`^req ${id} GET /v1/health 200 \\d+ms$`))
  } finally {
    server.closeAllConnections()
    server.close()
  }
  s.db.close()
  assert.equal((await viewer('GET', '/v1/health')).status, 503, 'the database is gone')
})

test('a trusted site is removed whatever its capitals, and local runs stay on loopback', async () => {
  assert.equal((await admin('DELETE', '/torrent-hosts/Archive.ORG')).status, 200)
  assert.deepEqual((await read(await admin('GET', '/torrent-hosts'))).body.items.map((h) => h.host), ['download.blender.org'])
  assert.match(serverFile('src/main.js'), /process\.env\.WATCHER_HOST/)
  assert.match(readFileSync(new URL('../../tool/test-with-server.mjs', import.meta.url), 'utf8'), /WATCHER_HOST: '127\.0\.0\.1'/)
})

// The deploy files can only be run on the VPS, so these check what they say.
test('the image runs as uid 10001 on a pinned Node, built fresh', () => {
  const docker = serverFile('Dockerfile')
  assert.match(docker, /^FROM node:24\.\d+\.\d+-alpine$/m)
  assert.match(docker, /^USER 10001:10001$/m)
  const deploy = serverFile('deploy/deploy.sh')
  assert.match(deploy, /^NODE_UID=10001$/m)
  assert.match(deploy, /if getent passwd "\$NODE_UID"/)
  assert.ok(deploy.indexOf('getent passwd') < deploy.indexOf("echo '=== files'"), 'checked before anything changes')
  assert.ok(deploy.indexOf('backup.sh"\n') < deploy.indexOf('chown -R "$NODE_UID'), 'backed up before the owner changes')
  assert.match(deploy, /docker compose --env-file "\$HOME_DIR\/\.env\.next" build --pull/)
  // .env names the new build only once it's built, the one it replaced kept for a roll back.
  const build = deploy.indexOf('build --pull >')
  assert.ok(build > 0 && build < deploy.lastIndexOf('mv -f "$HOME_DIR/.env.next" "$HOME_DIR/.env"'))
  assert.ok(deploy.indexOf('roll_back() {') < deploy.indexOf('mv -f "$HOME_DIR/.env.next" "$HOME_DIR/.env"'))
  assert.equal(deploy.split('mv -f "$HOME_DIR/.env.next" "$HOME_DIR/.env"').length, 3, 'in the roll back and after the build only')
  assert.match(deploy, /cp -p "\$HOME_DIR\/\.env" "\$HOME_DIR\/\.env\.previous"/)
  // The new nginx site is tested before the container changes.
  assert.ok(deploy.indexOf("echo '=== nginx site, tested first'") < deploy.indexOf("echo '=== container'"))
})

test('certificates renew over port 80, and nginx reloads after', () => {
  const site = serverFile('deploy/api.abhiman.dev.conf')
  const plain = site.slice(site.indexOf('listen 80'), site.indexOf('listen 443'))
  const acme = plain.indexOf('/.well-known/acme-challenge/')
  assert.ok(acme > 0 && acme < plain.indexOf('return 301'))
  assert.match(site, /include \/etc\/nginx\/watcher-proxy\.conf;/)
  const deploy = serverFile('deploy/deploy.sh')
  assert.match(deploy, /HOOK=\/etc\/letsencrypt\/renewal-hooks\/deploy\/reload-nginx\.sh/)
  assert.match(deploy, /nginx -t && systemctl reload nginx/)
  // Only when the site changed, and for a minute at most.
  assert.match(deploy, /timeout 60 certbot renew --dry-run --cert-name "\$DOMAIN"/)
  assert.match(deploy, /cmp -s "\$SITE" "\$HOME_DIR\/deploy\/\$DOMAIN\.conf" && SITE_CHANGED=/)
})

test('the deploy puts back what fails, and backups can be restored and pulled', () => {
  const deploy = serverFile('deploy/deploy.sh')
  assert.match(deploy, /cp -p "\$SITE" "\$SITE\.bak"/)
  assert.match(deploy, /cp -p "\$SITE\.bak" "\$SITE"/)
  assert.match(deploy, /docker tag watcher-api:previous "\$prev_image" && docker tag watcher-api:previous watcher-api:latest &&\s+docker compose up -d --no-build --force-recreate/)
  // A roll back puts back the .env naming the previous build, and drops the failed build's tag.
  const back = deploy.slice(deploy.indexOf('roll_back() {'), deploy.indexOf('# A rejected config'))
  assert.ok(back.indexOf('.env.previous') > 0 && back.indexOf('.env.previous') < back.indexOf('docker compose config --images'))
  assert.match(back, /docker image rm "\$IMAGE"/)
  assert.match(deploy, /deploy-build\.log/)
  assert.match(deploy, /rm -rf "\$HOME_DIR\/src"/)
  assert.match(deploy, /grep -qF "\$TUNNEL_KEY" "\$KEYS"/)
  assert.doesNotMatch(deploy, /> "\$TUNNEL_HOME\/\.ssh\/authorized_keys"/)
  assert.match(serverFile('deploy/backup.sh'), /docker run --rm --network none/)
  assert.match(serverFile('deploy/deploy.ps1'), /Everything printed above did happen/)
  const restore = serverFile('deploy/restore.sh')
  assert.match(restore, /pre-restore-\$STAMP\.db/)
  assert.match(restore, /docker compose stop watcher-api/)
  assert.match(restore, /v1\/health/)
  const pull = serverFile('deploy/pull-backup.ps1')
  assert.match(pull, /\$HOME\\Watcher-backups/)
  assert.match(pull, /\[int\]\$Keep = 30/)
  assert.match(pull, /\/inheritance:r/)
})

test('an empty file is sent as nothing, and a range it can’t have says how long the file is', async () => {
  const { body } = await signUp()
  const h = bearer(body.session)
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), '')
  const whole = await viewer('GET', '/v1/catalogue/file', null, h)
  assert.equal(whole.status, 200)
  assert.equal(whole.headers.get('content-length'), '0')
  assert.equal(await whole.text(), '')
  const ranged = await viewer('GET', '/v1/catalogue/file', null, { ...h, range: 'bytes=0-' })
  assert.equal(ranged.status, 416)
  assert.equal(ranged.headers.get('content-range'), 'bytes */0')
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), 'abc')
  const past = await viewer('GET', '/v1/catalogue/file', null, { ...h, range: 'bytes=9-' })
  assert.equal(past.status, 416)
  assert.equal(past.headers.get('content-range'), 'bytes */3')
})

test('ASS lines that can’t be read are left out, and nothing makes the converter throw', async () => {
  const { textToVtt } = await import('../src/vtt.js')
  const ass = (...lines) => ['[Script Info]', '[Events]', 'Format: Layer, Start, End, Style, Text', ...lines].join('\n')
  assert.equal(
    textToVtt(ass('Dialogue: 0,0:00:01.50,0:00:03.00,Default,Hello, there\\Nfriend', 'Dialogue: 0,0:01', 'Dialogue: 0,1:2,0:00:04.00,Default,Bad time', 'Dialogue: short')),
    'WEBVTT\n\n00:00:01.500 --> 00:00:03.000\nHello, there\nfriend\n'
  )
  assert.equal(textToVtt(ass('Dialogue: 0,0:01')), null)
  assert.equal(textToVtt('[Script Info]\nFormat: Start, Text\nDialogue: 0:00:01.00,Hi'), null, 'no End field')
  assert.equal(textToVtt(null), null)
})

test('a share link’s code never reaches the log', async () => {
  const { logLine } = await import('../src/main.js')
  const code = 'S'.repeat(32)
  assert.equal(logLine('id', 'GET', `/v1/get/${code}`, 200, 1), 'req id GET /v1/get/<code> 200 1ms')
  assert.equal(
    logLine('id', 'GET', `/v1/get/${code}/Watcher-1.0.2-android.apk`, 302, 1),
    'req id GET /v1/get/<code>/Watcher-1.0.2-android.apk 302 1ms'
  )
  assert.equal(logLine('id', 'GET', '/v1/health', 200, 1), 'req id GET /v1/health 200 1ms')
})

test('a request that can’t be made into one, or is cut off, is answered or dropped, never fatal', async () => {
  const { serve } = await import('../src/main.js')
  const { request: send } = await import('node:http')
  const { connect } = await import('node:net')
  const lines = []
  const server = await serve(s.viewer, 0, '127.0.0.1', (line) => lines.push(line))
  const port = server.address().port
  try {
    const status = await new Promise((resolve, reject) =>
      send({ host: '127.0.0.1', port, method: 'TRACE', path: '/v1/health' }, (res) => {
        res.resume()
        resolve(res.statusCode)
      }).on('error', reject).end()
    )
    assert.equal(status, 400)
    // A body promised and never finished.
    await new Promise((resolve) => {
      const socket = connect(port, '127.0.0.1', () => {
        socket.write('POST /v1/signin HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: 100\r\n\r\n{"user')
        setTimeout(() => socket.destroy(), 30)
      })
      socket.on('close', resolve)
      socket.on('error', () => {})
    })
    await later()
    const res = await fetch(`http://127.0.0.1:${port}/v1/health`)
    await res.text()
    assert.equal(res.status, 503, 'still answering')
  } finally {
    server.closeAllConnections()
    server.close()
  }
})

test('sign-in tries sent all at once get no more guesses than one at a time', async () => {
  await signUp()
  const tries = await Promise.all(Array.from({ length: 30 }, () => signIn('ravi', pc(), 'wrong password')))
  const guessed = tries.filter((t) => t.status === 401).length
  assert.ok(guessed <= 5, `${guessed} guesses`)
  assert.equal(tries.filter((t) => t.status === 429).length, 30 - guessed)
})

test('a name is looked up once, and the connection goes only where the check looked', async () => {
  const { fetchSafely, guardedLookup } = await import('../src/addons.js')
  const ask = (lookup, options) =>
    new Promise((resolve) => guardedLookup(lookup)('a.example', options, (error, ...found) => resolve({ error, found })))
  // Public when checked, then 127.0.0.1 if asked again: the connection never asks again, it's
  // given the address checked, so a name can't turn private in between.
  let asked = 0
  const rebinding = async () => [{ address: asked++ ? '127.0.0.1' : '93.184.216.34', family: 4 }]
  let given
  const fetch = async (url, options) => {
    given = await ask(options.lookup, { all: true })
    return answer({})
  }
  await fetchSafely('https://rebind.example/x.json', { limit: 100, ms: 2000, net: { lookup: rebinding, fetch } })
  assert.equal(asked, 1)
  assert.deepEqual(given.found, [[{ address: '93.184.216.34', family: 4 }]])
  // One that's private when checked is refused before any connection.
  asked = 1
  let connected = false
  await assert.rejects(
    fetchSafely('https://rebind.example/x.json', { limit: 100, ms: 2000, net: { lookup: rebinding, fetch: async () => { connected = true } } }),
    /somewhere private/
  )
  assert.equal(connected, false)
  // Every address a name gives is checked, in both of the forms Node asks for.
  const mixed = async () => [{ address: '93.184.216.34', family: 4 }, { address: '10.0.0.1', family: 4 }]
  assert.match((await ask(mixed, { all: true })).error.message, /somewhere private/)
  assert.match((await ask(async () => [], {})).error.message, /somewhere private/)
  assert.deepEqual((await ask(PUBLIC, {})).found, ['93.184.216.34', 4])
  assert.deepEqual((await ask(PUBLIC, { all: true })).found, [[{ address: '93.184.216.34', family: 4 }]])
})

test('add-ons can’t lead back into the VPS: its own addresses, its gateway, IPv4 inside IPv6, other ports', async () => {
  const { gatewaysIn, isPrivateAddress, setOwnAddresses } = await import('../src/hosts.js')
  const { fetchSafely, manifestAddress } = await import('../src/addons.js')
  // The container's default routes, as Linux lists them.
  assert.deepEqual(
    gatewaysIn('Iface\tDestination\tGateway\tFlags\neth0\t00000000\t010012AC\t0003\neth0\t000012AC\t00000000\t0001\n',
      `${'0'.repeat(32)} 00 ${'0'.repeat(32)} 00 2a020000000000000000000000000001 00000400 00000001 00000000 00000003 eth0\n`),
    ['172.18.0.1', '2a02:0000:0000:0000:0000:0000:0000:0001']
  )
  setOwnAddresses('72.60.205.15, 2a02:4780:1:2::/64')
  try {
    assert.equal(isPrivateAddress('72.60.205.15'), true)
    assert.equal(isPrivateAddress('::ffff:72.60.205.15'), true)
    assert.equal(isPrivateAddress('2a02:4780:1:2::99'), true)
    assert.equal(isPrivateAddress('72.60.205.16'), false)
    assert.equal(isPrivateAddress('2a02:4780:1:3::1'), false)
    // NAT64, 6to4 and Teredo carry an IPv4 address a host routing them would reach.
    for (const a of ['64:ff9b::a00:1', '64:ff9b::808:808', '64:ff9b:1::1', '2002:a00:1::1', '2001:0:4136:e378::1'])
      assert.equal(isPrivateAddress(a), true, a)
    assert.equal(isPrivateAddress('2606:4700::1111'), false)
    let connected = false
    const never = async () => {
      connected = true
    }
    // A name that points at the VPS itself is refused before any connection.
    const own = async () => [{ address: '72.60.205.15', family: 4 }]
    await assert.rejects(fetchSafely('https://own.example/x.json', { limit: 100, ms: 2000, net: { lookup: own, fetch: never } }), /somewhere private/)
    // Only https's own port and 80.
    await assert.rejects(fetchSafely('https://addon.example:8443/x.json', { limit: 100, ms: 2000, net: { lookup: PUBLIC, fetch: never } }), /usual https port/)
    assert.equal(connected, false)
    assert.throws(() => manifestAddress('https://addon.example:2375/manifest.json'), /usual https port/)
    assert.equal(manifestAddress('https://addon.example:443/manifest.json').href, 'https://addon.example/manifest.json')
  } finally {
    setOwnAddresses(null)
  }
})

test('one counted share download is one download: one follow-on, then only resumes', async () => {
  const apk = 'Watcher-1.0.2-android.apk'
  writeFileSync(join(dir, 'releases', apk), 'apkbytes')
  writeFileSync(join(dir, 'releases/latest.json'), JSON.stringify({
    version: '1.0.2',
    files: { android: { name: apk, sha256: 'a'.repeat(64), size: 8 } },
  }))
  const made = await read(await admin('POST', '/share-links', { maxDownloads: 2 }))
  const path = new URL(made.body.url).pathname
  const left = async () => /<b>(\d+)<\/b> of 2/.exec(await (await viewer('GET', path)).text())?.[1]
  now = Date.now()
  // HEAD says what a download would be, and counts nothing.
  const head = await viewer('HEAD', `${path}/${apk}`)
  assert.equal(head.status, 200)
  assert.equal(head.headers.get('content-length'), '8')
  assert.ok(head.headers.get('last-modified'))
  assert.equal(await head.text(), '')
  assert.equal((await viewer('HEAD', path)).status, 200)
  assert.equal(await left(), '2')

  const marked = (await viewer('GET', `${path}/${apk}`)).headers.get('location')
  assert.equal(await left(), '1')
  const followed = await viewer('GET', marked)
  assert.equal(await followed.text(), 'apkbytes')
  const stamp = followed.headers.get('last-modified')
  // The follow-on is taken once; asking whole again, or in several ranges at once, is a new download.
  assert.equal((await viewer('GET', marked)).status, 302)
  assert.match(await (await viewer('GET', path)).text(), /used 2 times/)
  for (const range of ['bytes=1-0,0-', 'bytes=0-', 'bytes=x-', 'bytes=1-2,3-'])
    assert.equal((await viewer('GET', marked, null, { range })).status, 410, range)
  // A resume of the same file is sent as asked; a resume of a file published since is not.
  const resumed = await viewer('GET', marked, null, { range: 'bytes=3-', 'if-range': stamp })
  assert.equal(resumed.status, 206)
  assert.equal(await resumed.text(), 'bytes')
  now += 60 * 60 * 1000
  assert.equal((await viewer('GET', marked, null, { range: 'bytes=3-' })).status, 206)
  assert.equal((await viewer('GET', marked)).status, 410, 'never whole after the follow-on')
  assert.equal((await viewer('GET', marked, null, { range: 'bytes=3-', 'if-range': 'Thu, 01 Jan 1970 00:00:00 GMT' })).status, 410)
  // Used up, HEAD answers as a download would: gone, unless it carries a mark.
  assert.equal((await viewer('HEAD', `${path}/${apk}`)).status, 410)
  assert.equal((await viewer('HEAD', marked)).status, 200)
  // A resume mark isn't an endless download: it's good for 30 resumes in all...
  for (let i = 2; i < 30; i++) assert.equal((await viewer('GET', marked, null, { range: 'bytes=1-' })).status, 206, `resume ${i}`)
  assert.equal((await viewer('GET', marked, null, { range: 'bytes=1-' })).status, 410)
})

test('a share link’s resume mark works only from the address the download was counted for', async () => {
  const apk = 'Watcher-1.0.2-android.apk'
  writeFileSync(join(dir, 'releases', apk), 'apkbytes')
  writeFileSync(join(dir, 'releases/latest.json'), JSON.stringify({
    version: '1.0.2',
    files: { android: { name: apk, sha256: 'a'.repeat(64), size: 8 } },
  }))
  const proxySecret = 'p'.repeat(40)
  s = build({ ...settings(), WATCHER_PROXY_SECRET: proxySecret }, net, clock)
  const made = await read(await admin('POST', '/share-links', { maxDownloads: 1 }))
  const path = new URL(made.body.url).pathname
  const from = (ip, url, more = {}) => viewer('GET', url, null, { 'x-real-ip': ip, 'x-watcher-proxy': proxySecret, ...more })
  now = Date.now()
  const marked = (await from('2001:db8:1:2::5', `${path}/${apk}`)).headers.get('location')
  assert.equal((await from('2001:db8:1:2::5', marked)).status, 200)
  // The same /64 resumes; anywhere else it's a new download, and there are none left.
  assert.equal((await from('2001:db8:1:2::9', marked, { range: 'bytes=1-' })).status, 206)
  assert.equal((await from('203.0.113.9', marked, { range: 'bytes=1-' })).status, 410)
})

test('a ranged file answers If-Range: the part while unchanged, the whole file once it changed', async () => {
  const { body } = await signUp()
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), 'abcdef')
  const h = bearer(body.session)
  const whole = await viewer('GET', '/v1/catalogue/file', null, h)
  const stamp = whole.headers.get('last-modified')
  assert.equal(new Date(stamp).toUTCString(), stamp)
  const same = await viewer('GET', '/v1/catalogue/file', null, { ...h, range: 'bytes=2-', 'if-range': stamp })
  assert.equal(same.status, 206)
  const changed = await viewer('GET', '/v1/catalogue/file', null, { ...h, range: 'bytes=2-', 'if-range': 'Thu, 01 Jan 1970 00:00:00 GMT' })
  assert.equal(changed.status, 200)
  assert.equal(await changed.text(), 'abcdef')
})

test('each thing signed has a key of its own; what the one secret signed before still works for a while', async () => {
  const { signSession, verifySession } = await import('../src/accounts.js')
  const { LEGACY_MS } = await import('../src/keys.js')
  const { subtitleHref } = await import('../src/addons.js')
  now = Date.now()
  s = build(settings(), net, clock)
  net.lookup = PUBLIC
  const secret = settings().WATCHER_TOKEN_SECRET
  const made = (await signUp()).body
  assert.equal(verifySession(made.session, secret, now), null, 'not signed with the secret itself')
  const user = s.db.prepare('SELECT id FROM users').get().id
  const oldSession = () => {
    const d = s.db.prepare('SELECT id, session_nonce FROM devices').get()
    return signSession({ u: user, d: d.id, e: now + 5 * 60 * 1000, n: d.session_nonce }, secret)
  }
  const oldSubtitle = subtitleHref('https://93.184.216.34/a.srt', secret).replace(/^\/api\//, '/v1/')
  // Signed the old way: a session, and a subtitle link (502: let through, the site didn't answer).
  assert.equal((await viewer('GET', '/v1/sync', null, bearer(oldSession()))).status, 200)
  assert.equal((await viewer('GET', oldSubtitle, null, bearer(made.session))).status, 502)
  // A device stored the old way is the same device, and is stored the new way from then on.
  const oldHash = createHmac('sha256', secret).update(pc().hardware).digest('hex')
  s.db.prepare('UPDATE devices SET hardware = ?').run(oldHash)
  const back = await signIn('ravi', pc())
  assert.equal(back.status, 200)
  assert.notEqual(s.db.prepare('SELECT hardware FROM devices').get().hardware, oldHash)
  assert.equal((await signIn('ravi', pc('c'))).body.error.code, 'DEVICE_LIMIT')
  // Thirty days on, the old signatures are refused, also after a restart.
  now += LEGACY_MS
  s = build(settings(), net, clock)
  const fresh = (await signIn('ravi', pc())).body.session
  assert.equal((await viewer('GET', '/v1/sync', null, bearer(fresh))).status, 200)
  assert.equal((await viewer('GET', '/v1/sync', null, bearer(oldSession()))).status, 401)
  assert.equal((await viewer('GET', oldSubtitle, null, bearer(fresh))).status, 403)
  // The device's hardware still matches, stored the new way.
  assert.equal((await signIn('ravi', pc())).status, 200)
})

test('a subtitle site that fails is a 502, not the service’s fault', async () => {
  const { body } = await signUp()
  net.lookup = PUBLIC
  net.fetch = async (url) => url.includes('/subtitles/')
    ? answer({ subtitles: [{ url: 'https://subs.example/a.srt', lang: 'en' }] })
    : answer({ streams: [] })
  await share(addonAt('p', 'p.example', film('P', { resources: ['stream', 'subtitles'] })))
  const found = (await lookUp(body.session, 'type=movie&id=tt1')).body
  // The apps turn the /api/subtitle the add-on code writes into /v1/subtitle, as here.
  const href = found.subtitles[0].url.replace(/^\/api\//, '/v1/')
  assert.match(href, /^\/v1\/subtitle\?/)
  for (const failing of [async () => { throw new TypeError('fetch failed') }, async () => answer('', { status: 500 })]) {
    net.fetch = failing
    const r = await read(await viewer('GET', href, null, bearer(body.session)))
    assert.equal(r.status, 502)
    assert.equal(r.body.error.code, 'SUBTITLE_SITE')
  }
})

test('an add-on moved to any position lands at the nearest end in one step', async () => {
  net.fetch = async (url) => new Response(JSON.stringify(manifest(url)))
  for (const host of ['1.1.1.1', '1.1.1.2', '1.1.1.3'])
    assert.equal((await admin('POST', '/addons', { manifestUrl: `https://${host}/manifest.json` })).status, 201)
  const list = async () => (await read(await admin('GET', '/addons'))).body.items.map((x) => x.id)
  const [a, b, c] = await list()
  const started = Date.now()
  assert.equal((await admin('PATCH', `/addons/${a}`, { position: Number.MAX_SAFE_INTEGER })).status, 200)
  assert.ok(Date.now() - started < 1000)
  assert.deepEqual(await list(), [b, c, a])
  await admin('PATCH', `/addons/${a}`, { position: -1e9 })
  assert.deepEqual(await list(), [a, b, c])
  await admin('PATCH', `/addons/${c}`, { position: 2 })
  assert.deepEqual(await list(), [a, c, b])
})

test('the hourly tidy-up notes a failure instead of throwing', async () => {
  const { tidyUp } = await import('../src/main.js')
  const lines = []
  tidyUp({ tidy: () => { throw new Error('disk I/O error') } }, (line) => lines.push(line))
  assert.deepEqual(lines, ['tidy-up failed: disk I/O error'])
  tidyUp(s.store, (line) => lines.push(line))
  assert.equal(lines.length, 1)
})

test('signing out and a new password end sessions at once; a renewal keeps the one before', async () => {
  const me = (session) => viewer('GET', '/v1/sync', null, bearer(session)).then((r) => r.status)
  const { body } = await signUp()
  assert.equal(await me(body.session), 200)
  assert.equal((await viewer('POST', '/v1/signout', null, bearer(body.session))).status, 200)
  assert.equal(await me(body.session), 401, 'signed out')

  const first = (await signIn('ravi', pc())).body
  const second = await renew(first.renewal)
  assert.equal(await me(first.session), 200, 'a request sent just before renewing still works')
  assert.equal(await me(second.body.session), 200)
  const third = await renew(second.body.renewal)
  assert.equal(await me(first.session), 401, 'but not two renewals back')
  assert.equal(await me(third.body.session), 200)

  const phoneIn = (await signIn('ravi', phone())).body
  const { body: people } = await read(await admin('GET', '/people'))
  const { body: made } = await read(await admin('POST', `/people/${people.items[0].id}/reset-code`))
  const reset = await read(await viewer('POST', '/v1/reset', { username: 'ravi', code: made.code, password: 'a new password', device: pc() }))
  assert.equal(reset.status, 200)
  assert.equal(await me(third.body.session), 401, 'the old password’s sessions end')
  assert.equal(await me(phoneIn.session), 401, 'on every device')
  assert.equal(await me(reset.body.session), 200)

  // A device last seen before sessions were noted keeps its session until it runs out.
  s.db.prepare('UPDATE devices SET session_nonce = NULL, session_previous = NULL').run()
  assert.equal(await me(phoneIn.session), 200)
})

test('a password changed in the app needs the current one, and signs out every other device', async () => {
  const me = (session) => viewer('GET', '/v1/sync', null, bearer(session)).then((r) => r.status)
  const { body } = await signUp()
  const phoneIn = (await signIn('ravi', phone())).body
  const change = (session, current, password) =>
    viewer('POST', '/v1/password', { current, password }, bearer(session)).then(read)
  // Signed in only.
  assert.equal((await viewer('POST', '/v1/password', { current: 'correct horse', password: 'a better one' })).status, 401)
  const wrong = await change(body.session, 'not my password', 'a better one')
  assert.equal(wrong.status, 400)
  assert.equal(wrong.body.error.code, 'BAD_CREDENTIALS')
  assert.equal(await me(body.session), 200, 'a wrong guess doesn’t sign anyone out')
  assert.equal((await change(body.session, 'correct horse', 'short')).body.error.code, 'BAD_PASSWORD')
  assert.equal((await change(body.session, 'correct horse', 'correct horse')).body.error.code, 'BAD_PASSWORD')
  const done = await change(body.session, 'correct horse', 'a better one')
  assert.equal(done.status, 200)
  assert.equal(await me(phoneIn.session), 401, 'the other device signs in again')
  assert.equal(await me(done.body.session), 200, 'this one carries on with its new session')
  assert.equal((await signIn('ravi', phone())).status, 401, 'the old password is gone')
  assert.equal((await signIn('ravi', phone(), 'a better one')).status, 200)
})

test('nginx keeps only critical errors, and the tools keep tokens and bad backups out', () => {
  assert.match(serverFile('deploy/api.abhiman.dev.conf'), /error_log \/var\/log\/nginx\/watcher-api\.error\.log crit;/)
  const share = readFileSync(new URL('../../tool/share-link.ps1', import.meta.url), 'utf8')
  assert.match(share, /printf 'x-watcher-dashboard-token: %s\\n' "`\$token" \|/)
  assert.match(share, /-H @- \\/)
  assert.doesNotMatch(share, /-H "x-watcher-dashboard-token/)
  const publish = readFileSync(new URL('../../tool/publish-update.ps1', import.meta.url), 'utf8')
  assert.match(publish, /\[version\]\$Version -le \[version\]\$Out/)
  assert.ok(publish.indexOf('latest.json 2>/dev/null') < publish.indexOf('& scp'))
  const restore = serverFile('deploy/restore.sh')
  assert.ok(restore.indexOf('PRAGMA integrity_check') > 0)
  assert.ok(restore.indexOf('PRAGMA integrity_check') < restore.indexOf('docker compose stop watcher-api'))
})

test('streams come a short grace after the first add-on with streams, and the slower ones are kept for next time', async () => {
  const { gather, gatherSubtitles } = await import('../src/addons.js')
  const { openDb } = await import('../src/db.js')
  const { store } = openDb(':memory:')
  await store.write('watcher:addons', [
    addonAt('fast', 'fast.example', film('Fast', { resources: ['stream', 'subtitles'] })),
    addonAt('slow', 'slow.example', film('Slow')),
    addonAt('empty', 'empty.example', film('Empty')),
  ])
  let release
  let gate = new Promise((resolve) => { release = resolve })
  const hold = () => { gate = new Promise((resolve) => { release = resolve }) }
  let subtitleAsks = 0
  const net = {
    lookup: PUBLIC,
    fetch: async (url) => {
      const host = new URL(url).hostname
      if (url.includes('/subtitles/')) {
        subtitleAsks++
        await gate
        return answer({ subtitles: [{ url: 'https://subs.example/a.srt', lang: 'en' }] })
      }
      if (host === 'slow.example') {
        await gate
        return answer({ streams: [{ url: 'https://cdn.example/slow.mp4' }] })
      }
      if (host === 'fast.example') return answer({ streams: [{ url: 'https://cdn.example/fast.mp4' }] })
      if (host === 'empty.example') return answer({ streams: [] })
      return new Response(null, { status: 206 })
    },
  }
  // Its own record of answer rates, so earlier tests' add-ons don't earn the longer grace here.
  const deps = { store, net, secret: 's'.repeat(40), grace: 50, apart: true, rates: new Map(), defer: (w) => w.catch(() => {}) }
  // Asked apart, the subtitle add-ons aren't asked, and the slow add-on isn't waited for.
  const first = await within(1000, gather('movie', 'tt1', deps))
  assert.deepEqual(first.streams.map((s) => s.addon), ['Fast'])
  assert.deepEqual(first.failed, [], 'still asking isn’t failing')
  assert.equal(first.pending, 1, 'the client knows to keep discovering')
  assert.deepEqual(first.subtitles, [])
  assert.equal(subtitleAsks, 0)
  // Subtitles on their own wait for their add-ons.
  const subs = gatherSubtitles('movie', 'tt1', deps)
  release()
  assert.deepEqual((await subs).subtitles.map((x) => x.lang), ['eng'])
  // The slow add-on went on alone, and its answer is kept: the next look has both, at once.
  await later()
  hold()
  const next = await within(1000, gather('movie', 'tt1', deps))
  assert.deepEqual(next.streams.map((s) => s.addon), ['Fast', 'Slow'])
  assert.equal(next.pending, 0, 'all add-ons finished')

  // Older apps get the subtitles with the streams, waited for as before.
  let combined = null
  const old = gather('movie', 'tt2', { ...deps, apart: false }).then((r) => (combined = r))
  await new Promise((resolve) => setTimeout(resolve, 150)) // past the grace
  assert.equal(combined, null)
  release()
  await old
  assert.deepEqual(combined.subtitles.map((x) => x.lang), ['eng'])
  assert.deepEqual(combined.streams.map((s) => s.addon), ['Fast'])

  // Asked afresh, the cache is passed over but the grace is kept: the slow add-on goes on alone
  // and its answer is there for the next look.
  hold()
  const fresh = await within(1000, gather('movie', 'tt3', { ...deps, fresh: true }))
  assert.deepEqual(fresh.streams.map((s) => s.addon), ['Fast'])
  release()
  await later()
  const after = await within(1000, gather('movie', 'tt3', deps))
  assert.deepEqual(after.streams.map((s) => s.addon), ['Fast', 'Slow'])
})

test('an add-on answering only links doesn’t start the grace: playable copies are waited for', async () => {
  const { gather } = await import('../src/addons.js')
  const { openDb } = await import('../src/db.js')
  const { store } = openDb(':memory:')
  await store.write('watcher:addons', [
    addonAt('links', 'links.example', film('Links')),
    addonAt('real', 'real.example', film('Real')),
  ])
  const net = {
    lookup: PUBLIC,
    fetch: async (url) => {
      const host = new URL(url).hostname
      if (host === 'links.example') return answer({ streams: [{ externalUrl: 'https://watch.example/film' }] })
      if (host === 'real.example') {
        await new Promise((resolve) => setTimeout(resolve, 150)) // well past the grace
        return answer({ streams: [{ url: 'https://cdn.example/real.mp4' }] })
      }
      return new Response(null, { status: 206 })
    },
  }
  const deps = { store, net, secret: 's'.repeat(40), grace: 30, apart: true, defer: (w) => w.catch(() => {}) }
  const found = await within(1000, gather('movie', 'tt9', deps))
  assert.deepEqual(found.streams.map((s) => s.addon).sort(), ['Links', 'Real'])
})

test('a look a second later joins an add-on still asking, and takes its answer once kept', async () => {
  const { gather } = await import('../src/addons.js')
  const { openDb } = await import('../src/db.js')
  const { store } = openDb(':memory:')
  await store.write('watcher:addons', [
    addonAt('quick', 'quick.example', film('Quick')),
    addonAt('slow', 'slow.example', film('Slow')),
  ])
  let slowAsked = 0
  const net = {
    lookup: PUBLIC,
    fetch: async (url) => {
      const host = new URL(url).hostname
      if (host === 'quick.example') return answer({ streams: [{ url: 'https://cdn.example/quick.mp4' }] })
      if (host === 'slow.example') {
        slowAsked++
        await new Promise((resolve) => setTimeout(resolve, 200))
        return answer({ streams: [{ url: 'https://cdn.example/slow.mp4' }] })
      }
      return new Response(null, { status: 206 })
    },
  }
  const deps = { store, net, secret: 's'.repeat(40), grace: 30, apart: true, defer: (w) => w.catch(() => {}) }
  const names = async () => (await within(2000, gather('movie', 'tt42', deps))).streams.map((s) => s.addon)
  // The first look comes back with the quick one; the slow one goes on asking behind it.
  assert.deepEqual(await names(), ['Quick'])
  // A second look while it's still asking joins that ask: the add-on is asked once.
  await new Promise((resolve) => setTimeout(resolve, 60))
  await names()
  assert.equal(slowAsked, 1)
  // Once it has answered, the next look has it, from what was kept.
  await new Promise((resolve) => setTimeout(resolve, 250))
  assert.deepEqual((await names()).sort(), ['Quick', 'Slow'])
  assert.equal(slowAsked, 1)
})

test('a slow add-on that mostly has something to play, or that the viewer played from, gets a longer grace', async () => {
  const { gather, answersMostly, playedFrom } = await import('../src/addons.js')
  const { openDb } = await import('../src/db.js')
  const { store } = openDb(':memory:')
  await store.write('watcher:addons', [
    addonAt('quick', 'quick.example', film('Quick')),
    addonAt('steady', 'steady.example', film('Steady')),
  ])
  let slowFor = 120
  const net = {
    lookup: PUBLIC,
    fetch: async (url) => {
      const host = new URL(url).hostname
      if (host === 'quick.example') return answer({ streams: [{ url: 'https://cdn.example/quick.mp4' }] })
      if (host === 'steady.example') {
        await new Promise((resolve) => setTimeout(resolve, slowFor))
        return answer({ streams: [{ url: 'https://cdn.example/steady.mp4' }] })
      }
      return new Response(null, { status: 206 })
    },
  }
  const rates = new Map()
  const deps = {
    store, net, secret: 's'.repeat(40), grace: 30, longGrace: 400, apart: true, rates,
    defer: (w) => w.catch(() => {}),
  }
  const names = async (id, more = {}) => (await within(2000, gather('movie', id, { ...deps, ...more }))).streams.map((s) => s.addon)
  // Unknown at first: the short grace, and the slow one is left for next time.
  assert.deepEqual(await names('tt1'), ['Quick'])
  assert.deepEqual(await names('tt2'), ['Quick'])
  await new Promise((resolve) => setTimeout(resolve, 150))
  assert.equal(answersMostly(rates, 'steady'), false, 'two answers tell nothing yet')
  assert.deepEqual(await names('tt3'), ['Quick'])
  await new Promise((resolve) => setTimeout(resolve, 150))
  assert.equal(answersMostly(rates, 'steady'), true)
  // Now it has mostly had something to play: it's waited for, past the short grace.
  const started = Date.now()
  assert.deepEqual(await names('tt4'), ['Quick', 'Steady'])
  assert.ok(Date.now() - started < 380, 'the wait ends once it has answered, not at the long grace')
  // Never past the long grace, though: slower still, it goes on alone.
  slowFor = 1000
  const t = Date.now()
  assert.deepEqual(await names('tt5'), ['Quick'])
  assert.ok(Date.now() - t < 900)

  // One the viewer says they played from is waited for too, with no record here.
  slowFor = 120
  const played = playedFrom(new URLSearchParams('played=Steady&played=%E2%80%AEOther'))
  assert.deepEqual([...played], ['Steady', 'Other'], 'names are cleaned as add-on names are')
  assert.deepEqual(await names('tt6', { rates: new Map(), played }), ['Quick', 'Steady'])
  assert.deepEqual(await names('tt7', { rates: new Map() }), ['Quick'])
  assert.equal(playedFrom(new URLSearchParams('played=a&played=b&played=c&played=d&played=e&played=f')).size, 5)

  // Answers read from the cache don't count, and one with nothing to play counts against it.
  const empty = new Map()
  await store.write('watcher:addons', [addonAt('none', 'none.example', film('None'))])
  const blank = { ...net, fetch: async () => answer({ streams: [] }) }
  for (const id of ['tt8', 'tt8', 'tt9', 'tt10']) await gather('movie', id, { ...deps, net: blank, rates: empty })
  await later()
  assert.equal(empty.get('none').length, 3)
  assert.equal(answersMostly(empty, 'none'), false)
})

test('a failed add-on isn’t asked again for that title for a few minutes, and stream answers are kept at most 10', async () => {
  const { gather } = await import('../src/addons.js')
  const { openDb } = await import('../src/db.js')
  let at = Date.now()
  const { store } = openDb(':memory:', () => at)
  await store.write('watcher:addons', [addonAt('down', 'down.example', film('Down'))])
  let asks = 0
  const net = { lookup: PUBLIC, fetch: async () => { asks++; throw new Error('down') } }
  const deps = { store, net, secret: 's'.repeat(40), defer: (w) => w.catch(() => {}) }
  assert.deepEqual((await gather('movie', 'tt1', deps)).failed, ['Down'])
  await later()
  assert.deepEqual((await gather('movie', 'tt1', deps)).failed, ['Down'])
  assert.equal(asks, 1, 'the failure was kept')
  await gather('movie', 'tt2', deps)
  assert.equal(asks, 2, 'another title asks for itself')
  await gather('movie', 'tt1', { ...deps, fresh: true })
  assert.equal(asks, 3, 'asking afresh asks again')
  await later()
  at += 3 * 60 * 1000 + 1
  await gather('movie', 'tt1', deps)
  assert.equal(asks, 4, 'and so does a look once the few minutes are up')

  // An add-on asking for a day gets 10 minutes: signed links expire.
  net.fetch = async (url) => {
    if (url.includes('/stream/')) asks++
    return answer({ streams: [{ url: 'https://cdn.example/a.mp4' }], cacheMaxAge: 86400 })
  }
  await gather('movie', 'tt9', deps)
  await later()
  at += 9 * 60 * 1000
  await gather('movie', 'tt9', deps)
  assert.equal(asks, 5)
  at += 2 * 60 * 1000
  await gather('movie', 'tt9', deps)
  assert.equal(asks, 6)

  // Asked afresh while the add-on is down, its good answer from before still comes, and stays.
  await later()
  net.fetch = async () => { throw new Error('down') }
  const afresh = await gather('movie', 'tt9', { ...deps, fresh: true })
  assert.equal(afresh.streams.length, 1)
  await later()
  assert.equal((await gather('movie', 'tt9', deps)).streams.length, 1)
})

test('lists asked for afresh are limited per person, then answered from what’s kept', async () => {
  const { body } = await signUp()
  net.lookup = PUBLIC
  let asks = 0
  net.fetch = async (url) => {
    if (url.includes('/stream/')) asks++
    return url.includes('/stream/')
      ? answer({ streams: [{ url: 'https://cdn.example/a.mp4' }] })
      : new Response(null, { status: 206 })
  }
  await share(addonAt('p', 'p.example', film('P')))
  await lookUp(body.session, 'type=movie&id=tt1')
  await later()
  for (let i = 0; i < 60; i++) await lookUp(body.session, 'type=movie&id=tt1&fresh=1')
  assert.equal(asks, 61)
  await lookUp(body.session, 'type=movie&id=tt1&fresh=1')
  assert.equal(asks, 61, 'the 61st in an hour is answered from what’s kept')
})

test('the apps can ask for subtitles on their own, and older apps still get them with the streams', async () => {
  const { body } = await signUp()
  net.lookup = PUBLIC
  net.fetch = async (url) => url.includes('/subtitles/')
    ? answer({ subtitles: [{ url: 'https://subs.example/a.srt', lang: 'en' }] })
    : url.includes('/stream/')
      ? answer({ streams: [{ url: 'https://cdn.example/a.mp4' }] })
      : new Response(null, { status: 206 })
  await share(addonAt('p', 'p.example', film('P', { resources: ['stream', 'subtitles'] })))
  const old = (await lookUp(body.session, 'type=movie&id=tt1')).body
  assert.equal(old.streams.length, 1)
  assert.equal(old.subtitles.length, 1)
  const apart = (await lookUp(body.session, 'type=movie&id=tt2&subtitles=apart')).body
  assert.equal(apart.streams.length, 1)
  assert.deepEqual(apart.subtitles, [])
  const subtitles = (query, headers = bearer(body.session)) => viewer('GET', `/v1/subtitles?${query}`, null, headers)
  const subs = await read(await subtitles('type=movie&id=tt2'))
  assert.equal(subs.status, 200)
  assert.deepEqual(Object.keys(subs.body).sort(), ['failed', 'subtitles'])
  assert.match(subs.body.subtitles[0].url, /^\/api\/subtitle\?/)
  assert.equal((await subtitles('type=movie&id=nope')).status, 400)
  assert.equal((await subtitles('type=movie&id=tt1:1:1')).status, 400)
  assert.equal((await subtitles('type=movie&id=tt2', {})).status, 401)
  assert.equal((await subtitles('type=movie&name=Nothing&year=2000')).status, 200)
})

test('password checks run a few at a time, in turn, and a crowd past the queue is turned away', async () => {
  const { gate, passwordChecks } = await import('../src/accounts.js')
  const g = gate(2, 3)
  let running = 0
  let most = 0
  const order = []
  const releases = []
  const job = (n) =>
    g.run(async () => {
      running++
      most = Math.max(most, running)
      await new Promise((done) => releases.push(done))
      running--
      order.push(n)
      return n
    })
  const jobs = [1, 2, 3, 4, 5].map(job)
  const turnedAway = await job(6).then(() => null, (error) => error)
  assert.equal(turnedAway?.status, 429)
  assert.equal(g.running, 2)
  assert.equal(g.waiting, 3)
  while (order.length < 5) {
    await new Promise((done) => setImmediate(done))
    releases.shift()?.()
  }
  assert.deepEqual(await Promise.all(jobs), [1, 2, 3, 4, 5])
  assert.equal(most, 2)
  assert.equal(g.running, 0)
  // A job that throws still gives its place up.
  await assert.rejects(g.run(async () => { throw new Error('boom') }), /boom/)
  assert.equal(g.running, 0)

  // Sign-ins at once, for real and made-up names, never run more than two scrypt checks.
  await signUp()
  let peak = 0
  let watching = true
  const watch = (async () => {
    while (watching) {
      peak = Math.max(peak, passwordChecks.running)
      await new Promise((done) => setImmediate(done))
    }
  })()
  const names = ['ravi', 'nobody1', 'nobody2', 'nobody3', 'nobody4', 'nobody5', 'nobody6', 'nobody7']
  const tries = await Promise.all(names.map((n) => signIn(n, pc())))
  watching = false
  await watch
  assert.equal(tries[0].status, 200)
  assert.ok(peak >= 1 && peak <= 2, `peak ${peak}`)
})

test('limits count IPv6 by its /64 and IPv4 whole', async () => {
  const { limitKey } = await import('../src/viewer.js')
  assert.equal(limitKey('1.2.3.4'), '1.2.3.4')
  assert.equal(limitKey('2001:db8:1:2:3:4:5:6'), '2001:db8:1:2::/64')
  assert.equal(limitKey('2001:0DB8:0001:0002:ffff::1'), '2001:db8:1:2::/64')
  assert.equal(limitKey('2001:db8::1'), '2001:db8:0:0::/64')
  assert.equal(limitKey('2001:db8::abcd:1234:5678:9abc'), '2001:db8:0:0::/64')
  assert.equal(limitKey('2001:db8:0:0:1::'), '2001:db8:0:0::/64')
  assert.equal(limitKey('::1'), '0:0:0:0::/64')
  assert.equal(limitKey('fe80::1%eth0'), 'fe80:0:0:0::/64')
  assert.equal(limitKey('::ffff:9.8.7.6'), '9.8.7.6')
  assert.equal(limitKey('64:ff9b::1.2.3.4'), '64:ff9b:0:0::/64')
  assert.equal(limitKey('local'), 'local')
  assert.equal(limitKey('1:2:3:4:5:6:7:8:9'), '1:2:3:4:5:6:7:8:9')
  assert.equal(limitKey('1::2::3'), '1::2::3')

  // Guesses from new addresses in one /64 add up; another /64 has its own count.
  now = 1_000_000_000_000
  const proxySecret = 'p'.repeat(40)
  s = build({ ...settings(), WATCHER_PROXY_SECRET: proxySecret }, net, clock)
  await signUp()
  const from = (ip, password) =>
    viewer('POST', '/v1/signin', { username: 'ravi', password, device: pc() }, {
      'x-real-ip': ip,
      'x-watcher-proxy': proxySecret,
    }).then(read)
  for (let i = 1; i <= 5; i++) assert.equal((await from(`2001:db8:1:2::${i}`, 'wrong password')).status, 401)
  assert.equal((await from('2001:db8:1:2:ffff::9', 'correct horse')).status, 429, 'one /64 is one guesser')
  assert.equal((await from('2001:db8:1:3::1', 'correct horse')).status, 200, 'the next /64 is someone else')
  const rows = s.db.prepare("SELECT name FROM limits WHERE name LIKE 'signin-ip:%'").all().map((r) => r.name)
  assert.deepEqual(rows, ['signin-ip:2001:db8:1:2::/64'])
})

test('renewals are limited per address', async () => {
  now = 1_000_000_000_000
  const { body } = await signUp()
  let renewal = body.renewal
  for (let i = 0; i < 60; i++) {
    const r = await renew(renewal)
    assert.equal(r.status, 200, `renewal ${i}`)
    renewal = r.body.renewal
    await viewer('GET', '/v1/sync', null, bearer(r.body.session))
  }
  assert.equal((await renew(renewal)).status, 429)
  now += 10 * 60 * 1000 + 1
  assert.equal((await renew(renewal)).status, 200, 'ten minutes later it starts again')
})

test('one person never makes a group, and only a trusted person’s sure match counts alone', async () => {
  const { settle } = await import('../src/segments.js')
  const r = (username, start, more = {}) =>
    ({ username, start_sec: start, end_sec: start + 60, method: 'matched', confidence: 0.95, at: start, ...more })
  // The same person twice (as an older row could be) isn't two people.
  assert.equal(settle([r('ravi', 30), r('ravi', 31)], 'intro'), null)
  assert.equal(settle([r('ravi', 30)], 'intro'), null)
  assert.deepEqual(settle([r('ravi', 30), r('sita', 32)], 'intro'), [31, 91])
  assert.deepEqual(settle([r('arzero4', 30)], 'intro', new Set(['arzero4'])), [30, 90])
  assert.equal(settle([r('arzero4', 30, { confidence: 0.5 })], 'intro', new Set(['arzero4'])), null)
  assert.deepEqual(settle([r('arzero4', 40, { method: 'hand', confidence: null }), r('ravi', 30), r('sita', 30)], 'intro', new Set(['arzero4'])), [40, 100])
})

test('a series fetched in the background keeps an episode a lookup found meanwhile', async () => {
  const { segmentFinder } = await import('../src/segments.js')
  let release
  const held = new Promise((done) => (release = done))
  const get = async (url) => {
    const episode = Number(new URL(url).searchParams.get('episode'))
    if (episode === 1) await held
    if (episode === 2) return new Response('', { status: 404 })
    return Response.json({ intro: { start_sec: episode, end_sec: episode + 40 } })
  }
  const finder = segmentFinder({ store: s.store, get, gap: 0, log: () => {} })
  const first = await finder.lookup('tt0000401', [[1, 1], [1, 2]])
  assert.equal(first.state, 'fetching')
  // While the background asks for 1:1, an app playing 1:3 (new in its catalogue) has it asked
  // for at once; the background job doesn't know of 1:3, so only that lookup keeps it.
  // It waits its turn (one IntroDB request at a time), which comes once 1:1 is answered.
  setTimeout(release, 50)
  const playing = await finder.lookup('tt0000401', [[1, 1], [1, 2], [1, 3]], [1, 3])
  assert.deepEqual(playing.episodes['1:3'].intro, [3, 43])
  await finder.idle()
  const kept = await s.store.read('segments:tt0000401')
  assert.equal(kept.has, true)
  assert.ok(kept.at > 0)
  assert.deepEqual(kept.episodes['1:1'].intro, [1, 41])
  assert.equal(kept.episodes['1:2'].none, true)
  assert.deepEqual(kept.episodes['1:3'].intro, [3, 43])
})

test('the hourly tidy-up prunes old activity, stale torrents waiting, and the oldest reports', async () => {
  const { KEEP_REPORTS } = await import('../src/db.js')
  now = 1_000_000_000_000
  await signUp()
  const user = s.db.prepare("SELECT id FROM users WHERE username = 'ravi'").get().id
  const log = s.db.prepare('INSERT INTO activity (at, type, person_id, username, detail) VALUES (?,?,?,?,?)')
  log.run(now - 400 * DAY, 'old', null, null, null)
  log.run(now - 10 * DAY, 'recent', null, null, null)
  const torrent = s.db.prepare(
    `INSERT INTO torrents (hash, name, addon, sources, seen, first_at, last_at, decision)
     VALUES (?, 't', 'a', '[]', 1, ?, ?, ?)`
  )
  torrent.run('1'.repeat(40), now - 200 * DAY, now - 100 * DAY, null)
  torrent.run('2'.repeat(40), now - 200 * DAY, now - 100 * DAY, 'rejected')
  torrent.run('3'.repeat(40), now - 20 * DAY, now - 10 * DAY, null)
  const put = s.db.prepare('INSERT INTO segment_reports VALUES (?, 1, ?, ?, ?, 30, 90, ?, null, ?)')
  s.db.exec('BEGIN')
  for (let i = 0; i < KEEP_REPORTS.perPerson + 5; i++) put.run('tt0000501', i + 1, 'intro', user, 'hand', now - 1e6 + i)
  s.db.exec('COMMIT')
  s.store.tidy()
  const types = s.db.prepare('SELECT type FROM activity').all().map((r) => r.type)
  assert.ok(!types.includes('old') && types.includes('recent'))
  const hashes = s.db.prepare('SELECT hash FROM torrents ORDER BY hash').all().map((r) => r.hash[0])
  assert.deepEqual(hashes, ['2', '3'], 'decided ones stay, whatever their age')
  assert.equal(s.db.prepare('SELECT count(*) n FROM segment_reports').get().n, KEEP_REPORTS.perPerson)
  assert.equal(s.db.prepare('SELECT min(episode) n FROM segment_reports').get().n, 6, 'the oldest went')
})

test('a deploy leaves the VPS’s catalogue alone, and swaps one in under its lock', () => {
  const ps = serverFile('deploy/deploy.ps1')
  assert.match(ps, /^param\(\[switch\]\$Catalogue, \[switch\]\$AllowSmaller, \[string\]\$PublicIp = ''\)$/m)
  // deploy.sh runs on its own on the VPS, and this follows its log and reads how it ended.
  assert.match(ps, /setsid nohup bash -c 'bash \/opt\/watcher\/deploy-run\.sh; echo `\$\? > \/opt\/watcher\/deploy\.status\.next/)
  assert.match(ps, /tail -n \+\$\(\$Seen \+ 1\) --pid=\$RemotePid -f \/opt\/watcher\/deploy\.log/)
  assert.doesNotMatch(ps, /\| WATCHER_IMAGE_TAG='\$Tag' WATCHER_BUILD='\$Build' bash -s/)
  // A catalogue sent is recorded as sent, for update-catalogue.ps1.
  assert.match(ps, /dist\\watcher\.db\.sent/)
  assert.match(ps, /daily-vps\/daily\.sh'/)
  assert.match(ps, /\$Daily --status/)
  assert.match(ps, /if \(\$VpsPublishes -and -not \$Catalogue\)/)
  const sh = serverFile('deploy/deploy.sh')
  const swap = sh.slice(sh.indexOf('if [ -f "$UPLOAD/watcher.db.json" ]'), sh.indexOf("echo 'catalogue unchanged'"))
  assert.ok(swap.indexOf('flock -w 3600 8') > 0, 'takes publish.lock')
  assert.match(sh, /exec 8>"\$DAILY_ROOT\/publish\.lock"/)
  assert.ok(swap.indexOf('flock -w 3600 8') < swap.indexOf('publish_catalogue "$UPLOAD" "$CAT"'))
  assert.doesNotMatch(swap, /\bcp "\$UPLOAD/)
  // The swap is the one every publish makes, sent with the catalogue.
  assert.match(serverFile('deploy/deploy.ps1'), /tool\\publish-catalogue\.sh/)
  assert.match(readFileSync(new URL('../../tool/vps-catalogue.sh', import.meta.url), 'utf8'), /publish_catalogue "\$work" "\$dest"/)
  assert.match(readFileSync(new URL('../../tool/update-catalogue.ps1', import.meta.url), 'utf8'), /publish_catalogue "`\$up" "`\$dir"/)
  const site = serverFile('deploy/api.abhiman.dev.conf')
  assert.match(site, /limit_req_zone \$watcher_client zone=watcher_auth:10m rate=10r\/m;/)
  assert.ok(site.indexOf('^/v1/(signin|signup|reset|renew)$') < site.indexOf('location ~ ^/v1/ {'), 'the strict one is matched first')
  assert.doesNotMatch(site, /limit_req_zone \$binary_remote_addr/)
})

// Bash, to run the publish's swap: Git's on Windows, the system's elsewhere.
const BASH = process.platform === 'win32' ? 'C:\\Program Files\\Git\\bin\\bash.exe' : '/bin/bash'
test('every publish keeps each version’s files apart, the note last, and the set it replaced as .previous', { skip: !existsSync(BASH) && 'no bash here' }, () => {
  const tool = fileURLToPath(new URL('../../tool/publish-catalogue.sh', import.meta.url)).replaceAll('\\', '/')
  const root = dir.replaceAll('\\', '/')
  const build = (name, version, files) => {
    mkdirSync(join(dir, name))
    writeFileSync(join(dir, name, 'watcher.db.json'), JSON.stringify({ version, format: 3 }))
    writeFileSync(join(dir, name, 'watcher.db.gz'), gzipSync(`gz ${version}`))
    for (const f of files) writeFileSync(join(dir, name, f), `${f} ${version}`)
  }
  const publish = (from) => {
    // Not catalogues the guard can read: this is about the swap (the guard has its own test).
    const r = spawnSync(BASH, ['-c', 'set -euo pipefail; . "$1"; publish_catalogue "$2" "$3"', 'publish', tool, `${root}/${from}`, `${root}/serve`], { encoding: 'utf8', env: { ...process.env, ALLOW_SMALLER: '1' } })
    assert.equal(r.status, 0, r.stderr)
  }
  const serve = join(dir, 'serve')
  const text = (path) => readFileSync(join(serve, path), 'utf8')
  // What a publish from before left: the folder's own files only.
  build('serve', 'v0', ['watcher.db.zst'])
  build('b1', 'v1', ['watcher.db.zst', 'watcher.db.patch.zst'])
  publish('b1')
  assert.equal(JSON.parse(text('watcher.db.json')).version, 'v1')
  assert.equal(text('watcher.db.zst'), 'watcher.db.zst v1')
  assert.equal(text('v/v1/watcher.db.patch.zst'), 'watcher.db.patch.zst v1')
  assert.equal(text('v/v0/watcher.db.zst'), 'watcher.db.zst v0', 'the version served before gets its folder')
  assert.equal(text('watcher.db.zst.previous'), 'watcher.db.zst v0')
  assert.equal(JSON.parse(text('watcher.db.json.previous')).version, 'v0')
  // A format 2 build: no .zst nor patch of v1 left beside v2's note; v0's folder goes.
  build('b2', 'v2', [])
  publish('b2')
  assert.deepEqual(readdirSync(join(serve, 'v')).sort(), ['v1', 'v2'])
  assert.ok(!existsSync(join(serve, 'watcher.db.zst')) && !existsSync(join(serve, 'watcher.db.patch.zst')))
  assert.equal(text('watcher.db.zst.previous'), 'watcher.db.zst v1', 'the .previous set is the one replaced, whole')
  assert.equal(text('watcher.db.patch.zst.previous'), 'watcher.db.patch.zst v1')
  assert.equal(gunzipSync(readFileSync(join(serve, 'watcher.db.gz'))).toString(), 'gz v2')
  // A version that isn't one is refused, with nothing changed.
  build('b3', '../x', [])
  const bad = spawnSync(BASH, ['-c', '. "$1"; publish_catalogue "$2" "$3"', 'publish', tool, `${root}/b3`, `${root}/serve`], { encoding: 'utf8' })
  assert.notEqual(bad.status, 0)
  assert.equal(JSON.parse(text('watcher.db.json')).version, 'v2')
})

test('every publish is checked against the catalogue served first; ALLOW_SMALLER lets a smaller one through', { skip: !existsSync(BASH) && 'no bash here' }, async () => {
  const { DatabaseSync } = await import('node:sqlite')
  const tool = fileURLToPath(new URL('../../tool/publish-catalogue.sh', import.meta.url)).replaceAll('\\', '/')
  const root = dir.replaceAll('\\', '/')
  const build = (name, version, titles) => {
    mkdirSync(join(dir, name))
    const path = join(dir, `${name}.db`)
    const db = new DatabaseSync(path)
    db.exec(`CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT); CREATE TABLE titles (slug TEXT);
      CREATE TABLE details (slug TEXT); CREATE TABLE episodes (slug TEXT); CREATE TABLE pages (key TEXT, page TEXT);`)
    db.prepare("INSERT INTO meta VALUES ('format', '3')").run()
    for (let i = 0; i < titles; i++) {
      db.prepare('INSERT INTO titles VALUES (?)').run(`t${i}`)
      db.prepare('INSERT INTO details VALUES (?)').run(`t${i}`)
    }
    db.close()
    writeFileSync(join(dir, name, 'watcher.db.gz'), gzipSync(readFileSync(path)))
    writeFileSync(join(dir, name, 'watcher.db.json'), JSON.stringify({ version, format: 3 }))
  }
  const publish = (from, env = {}) =>
    spawnSync(BASH, ['-c', 'set -euo pipefail; . "$1"; publish_catalogue "$2" "$3"', 'publish', tool, `${root}/${from}`, `${root}/serve`],
      { encoding: 'utf8', env: { ...process.env, ALLOW_SMALLER: '', ...env } })
  const served = () => JSON.parse(readFileSync(join(dir, 'serve', 'watcher.db.json'), 'utf8')).version
  build('serve', 'v1', 100)
  build('same', 'v2', 100)
  let r = publish('same')
  assert.equal(r.status, 0, r.stderr + r.stdout)
  assert.match(r.stdout, /titles: 100 \(served: 100\)/)
  assert.equal(served(), 'v2')
  // Far fewer titles: refused, and nothing changed.
  build('small', 'v3', 50)
  r = publish('small')
  assert.notEqual(r.status, 0)
  assert.match(r.stdout, /Looks broken: titles 50 against 100/)
  assert.match(r.stderr, /ALLOW_SMALLER=1 publishes it/)
  assert.equal(served(), 'v2')
  assert.ok(!readdirSync(join(dir, 'small')).some((f) => f.startsWith('.guard')), 'the unpacked copies are gone')
  r = publish('small', { ALLOW_SMALLER: '1' })
  assert.equal(r.status, 0, r.stderr)
  assert.equal(served(), 'v3')
  // The VPS's daily build runs the guard itself, against its own base, and says so.
  const vps = readFileSync(new URL('../../tool/vps-catalogue.sh', import.meta.url), 'utf8')
  assert.match(vps, /catalogue_guard "\$work\/watcher\.db" "\$against"/)
  assert.match(vps, /publish_catalogue "\$work" "\$dest" guarded/)
  assert.doesNotMatch(vps, /^guard\(\) \{/m)
  const update = readFileSync(new URL('../../tool/update-catalogue.ps1', import.meta.url), 'utf8')
  assert.match(update, /export ALLOW_SMALLER='\$Allow'/)
})

const askFor = (h, body) => viewer('POST', '/v1/requests', body, h).then(read)
const myRequests = async (h) => (await read(await viewer('GET', '/v1/requests', null, h))).body.items

test('a person asks for a title; the same title asked again is one request, counting who asked', async () => {
  const ravi = await reporter('ravi', 'a')
  const sita = await reporter('sita', 'c')
  const bad = [
    {},
    { kind: 'film', name: 'Heat' },
    { kind: 'movie' },
    { kind: 'movie', name: '   ' },
    { kind: 'movie', imdb: 'nm0000123' },
    { kind: 'movie', name: 'Heat', year: 1700 },
    { kind: 'movie', name: 'Heat', season: 2 },
    { kind: 'series', name: 'Dark', season: 0 },
    { kind: 'series', name: 'Dark', note: 5 },
  ]
  for (const body of bad) assert.equal((await askFor(ravi, body)).status, 400, JSON.stringify(body))
  assert.equal((await askFor(null, { kind: 'movie', name: 'Heat' })).status, 401)

  const first = await askFor(ravi, { kind: 'movie', name: 'Heat', year: 1995, note: 'the Mann one' })
  assert.equal(first.status, 201)
  assert.equal(first.body.request.status, 'asked')
  assert.equal(first.body.request.askers, 1)
  assert.equal(first.body.request.note, 'the Mann one')
  // Spelt differently, it's the same request; a season of a series is a request of its own.
  const again = await askFor(sita, { kind: 'movie', name: '  HEAT! ', year: 1995 })
  assert.equal(again.body.request.id, first.body.request.id)
  assert.equal(again.body.request.askers, 2)
  await askFor(sita, { kind: 'series', imdb: 'tt5753856', season: 3 })
  await askFor(sita, { kind: 'series', imdb: 'tt5753856', season: 3, name: 'Dark' })
  await askFor(sita, { kind: 'series', imdb: 'tt5753856', season: 2 })
  assert.equal(s.db.prepare('SELECT count(*) n FROM requests').get().n, 3)
  assert.equal(s.db.prepare("SELECT name FROM requests WHERE key = 'tt5753856:s3'").get().name, 'Dark')

  // Each sees only their own.
  assert.deepEqual((await myRequests(ravi)).map((r) => r.name), ['Heat'])
  assert.deepEqual((await myRequests(sita)).map((r) => [r.imdb ?? r.name, r.season]), [
    ['tt5753856', 2],
    ['tt5753856', 3],
    ['Heat', null],
  ])

  // 20 a day each.
  now = Date.now()
  // Asking again counts too: Sita has asked 4 times.
  for (let i = 5; i <= 20; i++) assert.equal((await askFor(sita, { kind: 'movie', name: `Film ${i}` })).status, 201, `ask ${i}`)
  assert.equal((await askFor(sita, { kind: 'movie', name: 'One more' })).status, 429)
  assert.equal((await askFor(ravi, { kind: 'movie', name: 'One more' })).status, 201)
  now += 24 * 60 * 60 * 1000 + 1
  const later = bearer((await signIn('sita', pc('c'))).body.session)
  assert.equal((await askFor(later, { kind: 'movie', name: 'One more' })).status, 201)
})

test('the admin approves, declines with a note, or marks a request done; whoever asked is told once', async () => {
  const ravi = await reporter('ravi', 'a')
  const sita = await reporter('sita', 'c')
  const heat = (await askFor(ravi, { kind: 'movie', name: 'Heat', year: 1995, note: 'please' })).body.request
  await askFor(sita, { kind: 'movie', name: 'Heat', year: 1995 })
  const dark = (await askFor(ravi, { kind: 'series', imdb: 'tt5753856', season: 3 })).body.request

  const queue = await read(await admin('GET', '/requests'))
  assert.equal(queue.status, 200)
  assert.deepEqual(queue.body.items.map((r) => r.id), [dark.id, heat.id])
  const listed = queue.body.items.find((r) => r.id === heat.id)
  assert.deepEqual(listed.askedBy.map((a) => [a.username, a.note]), [['ravi', 'please'], ['sita', null]])
  assert.equal((await read(await admin('GET', '/overview'))).body.requestsWaiting, 2)
  assert.equal((await admin('GET', '/requests?status=maybe')).status, 400)
  assert.equal((await read(await admin('GET', '/requests', null, null))).status, 401)
  assert.equal((await viewer('GET', '/admin/v1/requests')).status, 404)

  assert.equal((await admin('PATCH', `/requests/${heat.id}`, { action: 'maybe' })).status, 400)
  assert.equal((await admin('PATCH', '/requests/nope', { action: 'approve' })).status, 404)
  const approved = await read(await admin('PATCH', `/requests/${heat.id}`, { action: 'approve' }))
  assert.equal(approved.body.status, 'approved')
  const declined = await read(await admin('PATCH', `/requests/${dark.id}`, { action: 'decline', note: 'No copy anywhere yet.' }))
  assert.equal(declined.body.status, 'declined')
  assert.equal((await read(await admin('GET', '/requests?status=declined'))).body.items.length, 1)
  const mine = await myRequests(ravi)
  assert.deepEqual(mine.map((r) => [r.status, r.reply]), [['declined', 'No copy anywhere yet.'], ['approved', null]])

  const done = await read(await admin('PATCH', `/requests/${heat.id}`, { action: 'done' }))
  assert.equal(done.body.status, 'added')
  assert.ok(done.body.addedAt)
  assert.equal((await admin('PATCH', `/requests/${heat.id}`, { action: 'decline' })).status, 409)
  assert.equal(logged('request_added').length, 1)

  // Told once, on any device, and only of what was added.
  assert.equal((await myRequests(sita))[0].told, false)
  const told = await viewer('POST', '/v1/requests/told', { ids: [heat.id, dark.id] }, sita)
  assert.equal(told.status, 200)
  assert.deepEqual((await myRequests(sita)).map((r) => r.told), [true])
  assert.equal((await myRequests(ravi)).find((r) => r.id === heat.id).told, false)
  assert.equal((await viewer('POST', '/v1/requests/told', { ids: 'x' }, sita)).status, 400)
})

// A small catalogue in format 2, as tool/build-db.mjs makes it: details and episodes packed.
async function writeCatalogue(version, titles) {
  const { DatabaseSync } = await import('node:sqlite')
  const { deflateSync, gzipSync } = await import('node:zlib')
  const words = '{"tconst":"tt","overview":"'
  const path = join(dir, `built-${version}.db`)
  const cat = new DatabaseSync(path)
  cat.exec(`CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT, title TEXT, year INTEGER, type INTEGER, episodes INTEGER, seasons INTEGER);
    CREATE TABLE details (slug TEXT PRIMARY KEY, packed BLOB NOT NULL);
    CREATE TABLE episodes (slug TEXT PRIMARY KEY, packed BLOB NOT NULL);`)
  cat.prepare("INSERT INTO meta VALUES ('words', ?)").run(words)
  for (const [i, t] of titles.entries()) {
    cat.prepare('INSERT INTO titles VALUES (?,?,?,?,?,?,?)').run(i, t.slug, t.title, t.year, t.seasons ? 1 : 0, t.seasons ? 10 : null, t.seasons?.length ?? null)
    cat.prepare('INSERT INTO details VALUES (?,?)').run(t.slug, deflateSync(JSON.stringify({ tconst: t.imdb, overview: 'x' }), { dictionary: Buffer.from(words) }))
    if (t.seasons) cat.prepare('INSERT INTO episodes VALUES (?,?)').run(t.slug, deflateSync(JSON.stringify(t.seasons.map((n) => [n, [[1, 'One']]]))))
  }
  cat.close()
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), gzipSync(readFileSync(path)))
  writeFileSync(join(dir, 'catalogue/watcher.db.json'), JSON.stringify({ version }))
}

test('requests the catalogue now has become Added, by id, season or name and year', async () => {
  const ravi = await reporter('ravi', 'a')
  const ask = async (body) => (await askFor(ravi, body)).body.request.id
  const byId = await ask({ kind: 'movie', imdb: 'tt0113277' })
  const season2 = await ask({ kind: 'series', imdb: 'tt5753856', season: 2 })
  const season3 = await ask({ kind: 'series', imdb: 'tt5753856', season: 3 })
  const byName = await ask({ kind: 'movie', name: 'Amélie', year: 2001 })
  const wrongYear = await ask({ kind: 'movie', name: 'Amelie', year: 1999 })
  const notThere = await ask({ kind: 'movie', imdb: 'tt9999999' })
  await writeCatalogue('v1', [
    { slug: 'heat-1995', title: 'Heat', year: 1995, imdb: 'tt0113277' },
    { slug: 'dark-2017', title: 'Dark', year: 2017, imdb: 'tt5753856', seasons: [1, 2] },
    { slug: 'amelie-2001', title: 'Amelie', year: 2001, imdb: 'tt0211915' },
  ])
  assert.equal(await s.requests.checkCatalogue(), 3)
  const status = Object.fromEntries((await myRequests(ravi)).map((r) => [r.id, r.status]))
  assert.deepEqual(
    [byId, season2, season3, byName, wrongYear, notThere].map((id) => status[id]),
    ['added', 'added', 'asked', 'added', 'asked', 'asked']
  )
  assert.equal(readdirSync(dir).filter((f) => f.startsWith('.requests')).length, 0, 'the unpacked copy is gone')
  // The same catalogue isn't read again for requests already looked at; a newer one is.
  assert.equal(await s.requests.checkCatalogue(), 0)
  await writeCatalogue('v2', [{ slug: 'dark-2017', title: 'Dark', year: 2017, imdb: 'tt5753856', seasons: [1, 2, 3] }])
  assert.equal((await read(await admin('POST', '/requests/check'))).body.added, 1)
  assert.equal((await myRequests(ravi)).find((r) => r.id === season3).status, 'added')
  // A catalogue that can't be read leaves everything as it was.
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), 'not gzip')
  writeFileSync(join(dir, 'catalogue/watcher.db.json'), '{"version":"v3"}')
  const lines = []
  const quiet = (await import('../src/requests.js')).titleRequests({ db: s.db, store: s.store, config: { catalogue: join(dir, 'catalogue'), work: dir }, log: (l) => lines.push(l) })
  assert.equal(await quiet.checkCatalogue(), 0)
  assert.match(lines[0], /request check failed/)
})

test('the admin\'s "check requests" answers an error when the check fails, not "none added"', async () => {
  const ravi = await reporter('ravi', 'a')
  await askFor(ravi, { kind: 'movie', imdb: 'tt0113277' })
  mkdirSync(join(dir, 'catalogue'), { recursive: true })
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), 'not gzip')
  writeFileSync(join(dir, 'catalogue/watcher.db.json'), '{"version":"broken"}')
  const failed = await read(await admin('POST', '/requests/check'))
  assert.equal(failed.status, 500)
  assert.equal(failed.body.error.code, 'CHECK_FAILED')
  assert.match(failed.body.error.message, /The request check failed: /)
  // The timed check, with no one to answer, still counts it as nothing added.
  assert.equal(await s.requests.checkCatalogue(), 0)
  assert.equal((await myRequests(ravi))[0].status, 'asked')
})

test('asking again for a request older than the newest 200 answers with that request', async () => {
  const ravi = await reporter('ravi', 'a')
  const first = (await askFor(ravi, { kind: 'movie', imdb: 'tt0113277', note: 'first' })).body.request
  const { user_id: user, asked_at: at } = s.db.prepare('SELECT user_id, asked_at FROM request_askers WHERE request_id = ?').get(first.id)
  // 200 asked since, so the first falls out of the person's list.
  const req = s.db.prepare(
    `INSERT INTO requests (id, key, kind, imdb, name, year, season, status, asked_at, updated_at)
     VALUES (?, ?, 'movie', ?, NULL, NULL, NULL, 'asked', ?, ?)`
  )
  const asker = s.db.prepare('INSERT INTO request_askers (request_id, user_id, note, asked_at) VALUES (?,?,NULL,?)')
  s.db.exec('BEGIN')
  for (let i = 0; i < 200; i++) {
    const id = randomUUID()
    const imdb = `tt${String(9000000 + i)}`
    req.run(id, imdb, imdb, at + 1 + i, at + 1 + i)
    asker.run(id, user, at + 1 + i)
  }
  s.db.exec('COMMIT')
  assert.ok(!(await myRequests(ravi)).some((r) => r.id === first.id))
  const again = await askFor(ravi, { kind: 'movie', imdb: 'tt0113277', note: 'again' })
  assert.equal(again.status, 201)
  assert.equal(again.body.request.id, first.id)
  assert.equal(again.body.request.note, 'again')
})

test('the requests tables come with an upgrade, and a deleted account takes its requests with it', async () => {
  const { MIGRATIONS } = await import('../src/db.js')
  assert.equal(s.db.prepare('SELECT version FROM schema_version').get().version, MIGRATIONS.length)
  const columns = (table) => s.db.prepare(`PRAGMA table_info(${table})`).all().map((c) => c.name)
  assert.deepEqual(columns('requests'), ['id', 'key', 'kind', 'imdb', 'name', 'year', 'season', 'status', 'reply', 'asked_at', 'updated_at', 'added_at'])
  assert.deepEqual(columns('request_askers'), ['request_id', 'user_id', 'note', 'asked_at', 'told_at'])
  const ravi = await reporter('ravi', 'a')
  await askFor(ravi, { kind: 'movie', name: 'Heat' })
  const { body: people } = await read(await admin('GET', '/people'))
  assert.equal((await admin('DELETE', `/people/${people.items[0].id}`, { confirm: 'ravi' })).status, 200)
  assert.equal(s.db.prepare('SELECT count(*) n FROM request_askers').get().n, 0)
})

// ---- Watch together (together.js) ----

// The events of a live stream as they come: next(name) waits a moment for the next of that name.
function listen(response) {
  assert.equal(response.status, 200)
  assert.match(response.headers.get('content-type'), /^text\/event-stream/)
  const events = []
  const waiting = []
  const reader = response.body.getReader()
  const decoder = new TextDecoder()
  let buffer = ''
  let ended = false
  const wake = () => waiting.splice(0).forEach((w) => w())
  ;(async () => {
    try {
      for (;;) {
        const { value, done } = await reader.read()
        if (done) {
          ended = true
          break
        }
        buffer += decoder.decode(value, { stream: true })
        let at
        while ((at = buffer.indexOf('\n\n')) >= 0) {
          const block = buffer.slice(0, at)
          buffer = buffer.slice(at + 2)
          const name = /^event: (.+)$/m.exec(block)?.[1]
          const data = /^data: (.+)$/m.exec(block)?.[1]
          if (name) events.push({ name, data: JSON.parse(data) })
        }
        wake()
      }
    } catch {
      // Cancelled.
    }
    wake()
  })()
  return {
    async next(name, ms = 1000) {
      const end = Date.now() + ms
      for (;;) {
        const i = events.findIndex((e) => e.name === name)
        if (i >= 0) return events.splice(i, 1)[0].data
        if (Date.now() >= end) return null
        await new Promise((resolve) => {
          waiting.push(resolve)
          setTimeout(resolve, end - Date.now())
        })
      }
    },
    // The latest of a name that came, the rest let go.
    async last(name, ms = 200) {
      let found = null
      for (let e = await this.next(name, ms); e; e = await this.next(name, 30)) found = e
      return found
    },
    close: () => reader.cancel(),
    // Whether the service ended it.
    get ended() {
      return ended
    },
  }
}

const live = async (session, kind = '') =>
  listen(await viewer('GET', `/v1/live${kind ? `?kind=${kind}` : ''}`, null, bearer(session)))
const post = (session, path, body) => viewer('POST', path, body, bearer(session)).then(read)

test('play on another device and reactions are gone: older apps get 404, and hear of no devices', async () => {
  const pcSession = (await signUp('ravi', pc())).body.session
  const tvSession = (await signIn('ravi', phone())).body.session
  const desk = await live(pcSession)
  assert.ok((await desk.next('hello')).device)
  const tv = await live(tvSession, 'tv')
  const tvId = (await tv.next('hello')).device
  assert.equal(await desk.next('devices', 100), null)
  assert.equal((await post(pcSession, '/v1/live/command', { to: tvId, type: 'play' })).status, 404)
  assert.equal((await post(tvSession, '/v1/live/status', { slug: 'dark', position: 1, playing: true })).status, 404)
  assert.equal((await post(pcSession, '/v1/rooms/react', { code: 'ABCDEF', reaction: '😂' })).status, 404)
  // Nor did any app ever ask these: gone too.
  assert.equal((await viewer('GET', '/v1/rooms/mine', null, bearer(pcSession))).status, 404)
  assert.equal((await viewer('GET', '/v1/me', null, bearer(pcSession))).status, 404)
  await tv.close()
  await desk.close()
})

test('an account disabled or deleted loses its live stream and its room at once', async () => {
  const ravi = (await signUp('ravi', pc())).body.session
  const sita = (await signUp('sita', pc('c'))).body.session
  const ravisLive = await live(ravi)
  const sitasLive = await live(sita)
  const { code } = (await post(ravi, '/v1/rooms', { slug: 'heat', title: 'Heat', position: 0, playing: false })).body.room
  await post(sita, '/v1/rooms/join', { code })
  await ravisLive.last('room')
  const id = s.accounts.userBy('username', 'sita').id
  await admin('POST', `/people/${id}/disable`, { reason: 'test' })
  // Ravi is told she left; her stream ends.
  assert.deepEqual((await ravisLive.last('room')).room.members.map((m) => m.name), ['ravi'])
  await sitasLive.next('nothing', 100)
  assert.equal(sitasLive.ended, true)
  assert.equal(s.live.counts.streams, 1)
  // Deleted, the same, and its own add-on list goes too.
  s.store.write(`watcher:device-addons:${s.accounts.userBy('username', 'ravi').id}`, [])
  const raviId = s.accounts.userBy('username', 'ravi').id
  await admin('DELETE', `/people/${raviId}`, { confirm: 'ravi' })
  await ravisLive.next('nothing', 100)
  assert.equal(ravisLive.ended, true)
  assert.deepEqual(s.live.counts, { streams: 0, rooms: 0 })
  assert.equal(s.db.prepare('SELECT count(*) n FROM kv WHERE key = ?').get(`watcher:device-addons:${raviId}`).n, 0)
})

test('a room keeps friends on different accounts at the same place', async () => {
  const ravi = (await signUp('ravi', pc())).body.session
  const sita = (await signUp('sita', pc('c'))).body.session
  const ravisLive = await live(ravi)
  const sitasLive = await live(sita)
  const made = await post(ravi, '/v1/rooms', { slug: 'heat', title: 'Heat', position: 60, playing: false })
  assert.equal(made.status, 201)
  const { code } = made.body.room
  assert.match(code, /^[A-Z2-9]{6}$/)
  assert.equal(made.body.room.host, 'ravi')
  // Wrong codes are counted; the right one, read out in lower case, works.
  assert.equal((await post(sita, '/v1/rooms/join', { code: 'AAAAAA' })).status, 404)
  const joined = await post(sita, '/v1/rooms/join', { code: code.toLowerCase() })
  assert.equal(joined.status, 200)
  assert.deepEqual(joined.body.room.members.map((m) => [m.name, m.on]), [['ravi', true], ['sita', true]])
  assert.equal((await ravisLive.last('room')).room.members.length, 2)
  // Sita plays from 75 s: Ravi is told, with when it was so.
  const played = await post(sita, '/v1/rooms/state', { code, playing: true, position: 75 })
  assert.equal(played.body.room.version, 2)
  const told = await ravisLive.last('room')
  assert.deepEqual([told.room.playing, told.room.position, told.room.by, told.room.version], [true, 75, 'sita', 2])
  assert.equal(typeof told.room.at, 'number')
  // On to another title together.
  await post(ravi, '/v1/rooms/state', { code, playing: false, position: 0, slug: 'dark', ep: '1:1' })
  assert.deepEqual([(await sitasLive.last('room')).room.slug, (await sitasLive.last('room', 50))], ['dark', null])
  assert.equal((await post(ravi, '/v1/rooms/state', { code, playing: 'yes', position: 1 })).status, 400)
  // Someone not in it can't steer it.
  const tom = (await signUp('tom', pc('d'))).body.session
  assert.equal((await post(tom, '/v1/rooms/state', { code, playing: true, position: 5 })).status, 404)
  // How each copy is doing reaches the others; a change's id comes back with it.
  const status = await post(sita, '/v1/rooms/status', { code, state: 'behind', pos: 1 })
  assert.deepEqual([status.status, status.body.ok], [200, true])
  assert.equal((await post(sita, '/v1/rooms/status', { code, state: 'nope' })).status, 400)
  assert.equal((await post(tom, '/v1/rooms/status', { code, state: 'ready' })).status, 404)
  const marked = await post(sita, '/v1/rooms/state', { code, playing: false, position: 3, change: 'abc-1' })
  assert.equal(marked.body.room.change, 'abc-1')
  // The one who started it leaves: the room carries on with Sita, with no one in charge.
  await post(ravi, '/v1/rooms/leave', { code })
  const after = await sitasLive.last('room')
  assert.deepEqual([after.room.host, after.room.members.map((m) => m.name)], [null, ['sita']])
  assert.equal((await post(ravi, '/v1/rooms/leave', { code })).status, 404, 'Ravi is in no room')
  // The last to leave closes it.
  await post(sita, '/v1/rooms/leave', { code })
  assert.equal((await post(ravi, '/v1/rooms/join', { code })).status, 404)
  await ravisLive.close()
  await sitasLive.close()
})

test('the service’s clock, for the apps to measure theirs against', async () => {
  const ravi = (await signUp('ravi', pc())).body.session
  now = Date.now() + 1234
  const said = await read(await viewer('GET', '/v1/time', null, bearer(ravi)))
  assert.deepEqual([said.status, said.body.now], [200, now])
  // Rooms' links went with 1.0.23: there was never a route for them here, nor is there now.
  assert.equal((await viewer('GET', '/join/ABC234', null, bearer(ravi))).status, 404)
  assert.equal((await viewer('POST', '/v1/rooms/link', { code: 'ABC234' }, bearer(ravi))).status, 404)
})

test('room codes can’t be found by trying, and rooms nobody is in go', async () => {
  const ravi = (await signUp('ravi', pc())).body.session
  const sita = (await signUp('sita', pc('c'))).body.session
  const { code } = (await post(ravi, '/v1/rooms', { slug: 'heat', position: 0 })).body.room
  for (let i = 0; i < 30; i++) assert.equal((await post(sita, '/v1/rooms/join', { code: `ZZZZ${String(i).padStart(2, '2')}`.slice(0, 6) })).status, 404)
  // Past 30 wrong codes in an hour, even the right one waits.
  assert.equal((await post(sita, '/v1/rooms/join', { code })).status, 429)
  // A room with nobody's stream open goes after half an hour.
  now = Date.now() + 31 * 60 * 1000
  const tom = (await signUp('tom', pc('d'))).body.session
  assert.equal((await post(tom, '/v1/rooms/join', { code })).status, 404)
})

test('IntroDB is asked one request at a time; an app’s quick ask goes next, or gives up after a wait', async () => {
  const { segmentFinder } = await import('../src/segments.js')
  let release
  let held = new Promise((done) => (release = done))
  let going = 0
  let most = 0
  const asked = []
  const get = async (url) => {
    const episode = Number(new URL(url).searchParams.get('episode'))
    asked.push(episode)
    going++
    most = Math.max(most, going)
    if (episode === 1) await held
    await new Promise((done) => setTimeout(done, 5))
    going--
    return Response.json({ intro: { start_sec: episode, end_sec: episode + 40 } })
  }
  const finder = segmentFinder({ store: s.store, get, gap: 0, log: () => {} })
  const all = [[1, 1], [1, 2], [1, 3], [1, 4], [1, 5]]
  await finder.lookup('tt0000601', all)
  await new Promise((done) => setTimeout(done, 20))
  // While the background waits on 1:1, an app playing 1:5 asks: it waits for 1:1, then goes
  // before the background's 1:2.
  setTimeout(release, 50)
  const playing = await finder.lookup('tt0000601', all, [1, 5])
  assert.deepEqual(playing.episodes['1:5'].intro, [5, 45])
  await finder.idle()
  assert.equal(most, 1, 'never two at once')
  assert.deepEqual(asked.slice(0, 3), [1, 5, 2])

  // A quick ask that can't have a turn within 3 s gives up: the app gets its answer without it.
  held = new Promise((done) => (release = done))
  await finder.lookup('tt0000602', [[1, 1], [1, 2]])
  await new Promise((done) => setTimeout(done, 20))
  const started = Date.now()
  const waited = await finder.lookup('tt0000602', [[1, 1], [1, 2]], [1, 2])
  assert.ok(Date.now() - started >= 2900 && Date.now() - started < 6000)
  assert.equal(waited.episodes['1:2'], undefined)
  release()
  await finder.idle()
  assert.equal(most, 1)
})

test('an app’s quick ask and the background’s for the same episode share one IntroDB request', async () => {
  const { segmentFinder } = await import('../src/segments.js')
  let release
  const held = new Promise((done) => (release = done))
  const asked = []
  const get = async (url) => {
    const episode = Number(new URL(url).searchParams.get('episode'))
    asked.push(episode)
    if (episode === 1) await held
    return Response.json({ intro: { start_sec: episode, end_sec: episode + 40 } })
  }
  const finder = segmentFinder({ store: s.store, get, gap: 0, log: () => {} })
  const all = [[1, 1], [1, 2], [1, 3]]
  await finder.lookup('tt0000603', all)
  await new Promise((done) => setTimeout(done, 20))
  // The background is asking for 1:1. Two apps playing it ask too: both wait on that request.
  // One playing 1:3 has it asked next, and the background doesn't ask for it again.
  setTimeout(release, 50)
  const [a, b, c] = await Promise.all([
    finder.lookup('tt0000603', all, [1, 1]),
    finder.lookup('tt0000603', all, [1, 1]),
    finder.lookup('tt0000603', all, [1, 3]),
  ])
  assert.deepEqual(a.episodes['1:1'].intro, [1, 41])
  assert.deepEqual(b.episodes['1:1'].intro, [1, 41])
  assert.deepEqual(c.episodes['1:3'].intro, [3, 43])
  await finder.idle()
  assert.deepEqual(asked, [1, 3, 2])
  const kept = await s.store.read('segments:tt0000603')
  assert.deepEqual(Object.keys(kept.episodes).sort(), ['1:1', '1:2', '1:3'])
})

test('a name nobody found can be linked to a title: kept, written for the daily build, and added', async () => {
  const ravi = await reporter('ravi', 'a')
  const dub = (await askFor(ravi, { kind: 'movie', name: 'Arya Ek Deewana', note: 'the Hindi one' })).body.request
  const byId = (await askFor(ravi, { kind: 'movie', imdb: 'tt0000777' })).body.request
  const link = (id, body) => admin('PATCH', `/requests/${id}`, { action: 'link', ...body })
  assert.equal((await link(dub.id, { target: 'Arya 2' })).status, 400)
  assert.equal((await link(byId.id, { target: 'tt1449283' })).status, 400, 'only a name can be linked')
  const linked = await read(await link(dub.id, { target: 'https://www.imdb.com/title/tt1449283/' }))
  assert.equal(linked.status, 200)
  assert.equal(linked.body.status, 'added')
  // A Watcher address or a slug works too, and the same link twice is kept once.
  await link(dub.id, { target: 'https://watcher.vercel.app/title/arya-2-2009' })
  await link(dub.id, { target: 'arya-2-2009' })
  const file = JSON.parse(readFileSync(join(dir, 'hand-names.json'), 'utf8'))
  assert.deepEqual(file, { 'arya-2-2009': ['Arya Ek Deewana'], tt1449283: ['Arya Ek Deewana'] })
  const listed = (await read(await admin('GET', '/hand-names'))).body.items
  assert.deepEqual(listed.map((h) => h.target).sort(), ['arya-2-2009', 'tt1449283'])
  assert.equal(listed[0].requestId, dub.id)
  assert.equal((await myRequests(ravi)).find((r) => r.id === dub.id).status, 'added')
  assert.equal(logged('request_linked').length, 3)
  // Written again at start, from what's kept.
  writeFileSync(join(dir, 'hand-names.json'), '{}')
  s = build(settings(), net, clock)
  assert.deepEqual(Object.keys(JSON.parse(readFileSync(join(dir, 'hand-names.json'), 'utf8'))).sort(), ['arya-2-2009', 'tt1449283'])
})

// ---- Titles hidden for having no source (hidden.js) ----

let checkWrites = 0
// The source check's file (availability.js), with its "no source" and "has a source" titles.
const writeCheck = (titles, path = join(dir, 'availability.json')) => {
  writeFileSync(path, typeof titles === 'string' ? titles : JSON.stringify({ version: 1, titles, runs: [{ finished: '2026-12-08T03:00:00Z', held: false, reasons: [] }] }))
  // A new file is told by its time and size; tests write faster than the clock moves.
  const at = new Date(Date.UTC(2026, 11, 8, 0, 0, ++checkWrites))
  utimesSync(path, at, at)
}
const none = { ok: false, at: '2026-12-08T03:00:00Z' }
const some = { ok: true, at: '2026-12-08T03:00:00Z' }
const hiddenNow = async (h, headers = {}) => {
  const r = await viewer('GET', '/v1/hidden', null, { ...h, ...headers })
  return { status: r.status, tag: r.headers.get('etag'), body: r.status === 200 ? await r.json() : null }
}

// The service started again, the old one's copy of the catalogue let go first (as a process
// ending does; Windows won't replace a file still open).
const restart = () => {
  s.catalogue.close()
  s.results.close()
  s = build(settings(), net, clock)
}
const CHECKED = [
  { slug: 'heat-1995', title: 'Heat', year: 1995, imdb: 'tt0113277' },
  { slug: 'lost-film-2001', title: 'Lost Film', year: 2001, imdb: 'tt0000001' },
  { slug: 'gone-show-2010', title: 'Gone Show', year: 2010, imdb: 'tt0000002', seasons: [1] },
  { slug: 'old-2000', title: 'Old', year: 2000, imdb: 'tt0000003' },
]

test('the apps get the source check’s no-source titles as soon as its file changes, with a tag', async () => {
  await writeCatalogue('v1', CHECKED)
  await s.hidden.settled()
  const ravi = bearer((await signUp('ravi', pc())).body.session)
  assert.equal((await viewer('GET', '/v1/hidden')).status, 401, 'signed in only')
  const first = await hiddenNow(ravi)
  assert.equal(first.status, 200)
  assert.deepEqual(first.body.slugs, [])
  assert.equal(first.body.checked, false)
  assert.equal(first.tag, `"${first.body.version}"`)
  assert.equal((await hiddenNow(ravi, { 'if-none-match': first.tag })).status, 304)

  writeCheck({ 'lost-film-2001': none, 'heat-1995': some, 'gone-show-2010': none })
  assert.equal(s.hidden.refreshCheck(), true)
  assert.equal(s.hidden.refreshCheck(), false, 'the same file isn’t read again')
  const after = await hiddenNow(ravi, { 'if-none-match': first.tag })
  assert.equal(after.status, 200)
  assert.deepEqual(after.body.slugs, ['gone-show-2010', 'lost-film-2001'])
  assert.equal(after.body.checked, true)
  assert.notEqual(after.body.version, first.body.version)

  // A damaged file keeps the last good list.
  writeCheck('{"version":1,"titles":')
  assert.equal(s.hidden.refreshCheck(), false)
  assert.deepEqual((await hiddenNow(ravi)).body.slugs, ['gone-show-2010', 'lost-film-2001'])
  // At a start, with the file damaged, its newest backup that reads is used.
  writeFileSync(join(dir, 'availability.backup-20261206.json'), JSON.stringify({ version: 1, titles: { 'old-2000': none } }))
  writeFileSync(join(dir, 'availability.backup-20261207.json'), JSON.stringify({ version: 1, titles: { 'lost-film-2001': none } }))
  restart()
  await s.hidden.settled()
  const restarted = bearer((await signIn('ravi', pc())).body.session)
  assert.deepEqual((await hiddenNow(restarted)).body.slugs, ['lost-film-2001'])
  // A check run the guard held marks nothing new: its file says so by itself (ok: false only
  // from trusted runs), so only ok: false counts.
  writeCheck({ 'lost-film-2001': some, 'x-2020': { ok: null } })
  s.hidden.refreshCheck()
  assert.deepEqual((await hiddenNow(restarted)).body.slugs, [])
})

test('until the served catalogue is open the check’s titles are left out; a restart serves the list from before at once', async () => {
  writeCheck({ 'lost-film-2001': none, 'heat-1995': none })
  s.hidden.refreshCheck()
  const ravi = bearer((await signUp('ravi', pc())).body.session)
  // No catalogue to tell Watcher's own or titles not out yet from the rest: none of the check's
  // titles, and checked false, so the apps keep to their catalogue's own page.
  const before = (await hiddenNow(ravi)).body
  assert.deepEqual([before.slugs, before.checked], [[], false])
  await admin('POST', '/hidden', { slug: 'old-2000' })
  assert.deepEqual((await hiddenNow(ravi)).body.slugs, ['old-2000'], 'the admin’s still count')
  // Open: the check's titles the catalogue has (heat isn't in this one).
  await writeCatalogue('v1', CHECKED.filter((t) => t.slug !== 'heat-1995'))
  s.hidden.refreshCheck()
  await s.hidden.settled()
  const open = (await hiddenNow(ravi)).body
  assert.deepEqual([open.slugs, open.checked], [['lost-film-2001', 'old-2000'], true])
  // Restarted: the same list, the same version, before the catalogue is even read, so no app
  // fetches it again; and a stream opening is told that version.
  restart()
  assert.equal(s.hidden.version(), open.version)
  const again = bearer((await signIn('ravi', pc())).body.session)
  assert.equal((await hiddenNow(again, { 'if-none-match': `"${open.version}"` })).status, 304)
  const stream = await live((await signIn('ravi', pc())).body.session)
  assert.equal((await stream.next('hidden')).version, open.version)
  await s.hidden.settled()
  assert.equal(s.hidden.version(), open.version, 'the same once read')
  stream.close()
  // A catalogue that can never be read: the list from before is served only so long.
  const { BOOT_MS } = await import('../src/hidden.js')
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), 'not gzip')
  writeFileSync(join(dir, 'catalogue/watcher.db.json'), JSON.stringify({ version: 'v9' }))
  s.catalogue.close()
  rmSync(join(dir, '.sources-catalogue.db'), { force: true })
  now = Date.now()
  restart()
  await s.hidden.settled()
  assert.equal(s.hidden.version(), open.version)
  now += BOOT_MS
  assert.deepEqual([s.hidden.served().slugs, s.hidden.served().checked], [['old-2000'], false])
})

test('the admin hides a title or shows one anyway, found by name, and every app is told at once', async () => {
  await writeCatalogue('v1', [
    { slug: 'heat-1995', title: 'Heat', year: 1995, imdb: 'tt0113277' },
    { slug: 'dark-2017', title: 'Dark', year: 2017, imdb: 'tt5753856', seasons: [1, 2] },
    { slug: 'lost-film-2001', title: 'Lost Film', year: 2001, imdb: 'tt0000001' },
  ])
  writeCheck({ 'lost-film-2001': none })
  s.hidden.refreshCheck()
  const session = (await signUp('ravi', pc())).body.session
  const stream = await live(session)
  const greeted = await stream.next('hidden')
  assert.equal(greeted.version, s.hidden.version(), 'a stream opening is told the version')

  const found = await read(await admin('GET', '/titles?q=dark'))
  assert.deepEqual(found.body.items.map((t) => [t.slug, t.name, t.year, t.kind]), [['dark-2017', 'Dark', 2017, 'series']])
  assert.equal((await read(await admin('GET', '/titles?q=lost'))).body.items[0].checkSaysNone, true)

  assert.equal((await admin('POST', '/hidden', { slug: 'Not A Slug' })).status, 400)
  const hid = await read(await admin('POST', '/hidden', { slug: 'dark-2017', reason: 'Every copy is gone' }))
  assert.equal(hid.status, 201)
  assert.deepEqual([hid.body.name, hid.body.reason, hid.body.by], ['Dark', 'Every copy is gone', 'admin'])
  const told = await stream.next('hidden')
  assert.equal(told.version, s.hidden.version())
  assert.notEqual(told.version, greeted.version)
  const h = bearer(session)
  assert.deepEqual((await hiddenNow(h)).body.slugs, ['dark-2017', 'lost-film-2001'])
  assert.equal(logged('title_hidden').length, 1)
  assert.match(logged('title_hidden')[0].detail, /Dark \(dark-2017\): Every copy is gone/)

  // Shown anyway: out of the hidden titles whatever the check says, and named for the apps, so
  // the catalogue's own page doesn't hide it either.
  await admin('POST', '/hidden/shown', { slug: 'lost-film-2001', reason: 'Plays fine' })
  assert.ok(await stream.next('hidden'))
  const list = (await hiddenNow(h)).body
  assert.deepEqual([list.slugs, list.shown], [['dark-2017'], ['lost-film-2001']])
  const overview = (await read(await admin('GET', '/hidden'))).body
  assert.deepEqual(overview.hidden.map((t) => t.slug), ['dark-2017'])
  assert.deepEqual(overview.shown.map((t) => [t.slug, t.checkSaysNone]), [['lost-film-2001', true]])
  assert.deepEqual([overview.check.read, overview.check.count], [true, 1])
  const checkList = (await read(await admin('GET', '/hidden/check?q=lost'))).body
  assert.deepEqual(checkList.items.map((t) => [t.slug, t.name, t.shownAnyway]), [['lost-film-2001', 'Lost Film', true]])
  assert.equal((await read(await admin('GET', '/hidden/check?q=heat'))).body.items.length, 0)

  // Show again, and the check's word again: everything back as it was.
  assert.equal((await admin('DELETE', '/hidden/dark-2017')).status, 200)
  assert.equal((await admin('DELETE', '/hidden/lost-film-2001')).status, 200)
  assert.equal((await admin('DELETE', '/hidden/heat-1995')).status, 404)
  assert.deepEqual((await hiddenNow(h)).body.slugs, ['lost-film-2001'])
  assert.equal(s.hidden.version(), greeted.version, 'the same list has the same version')
  assert.equal(logged('title_unhidden').length, 1)
  assert.equal(logged('title_show_anyway_undone').length, 1)
  assert.equal(readdirSync(dir).filter((f) => f.startsWith('.hidden') && f.endsWith('.db')).length, 0, 'no unpacked copy of its own')
  stream.close()
  // Kept across a restart.
  await admin('POST', '/hidden', { slug: 'heat-1995' })
  s = build(settings(), net, clock)
  assert.deepEqual(s.hidden.served().slugs, ['heat-1995', 'lost-film-2001'])
})

test('IntroDB: answers not read are let go of, and the queue of series has an end', async () => {
  const { segmentFinder, QUEUE_MOST } = await import('../src/segments.js')
  // IntroDB not answering at all: many series asked for, and only so many wait their turn.
  const stuck = segmentFinder({ store: s.store, get: () => new Promise(() => {}), gap: 0, log: () => {} })
  const show = (i) => `tt${String(1000000 + i).padStart(7, '0')}`
  for (let i = 0; i < QUEUE_MOST + 20; i++) await stuck.lookup(show(i), [[1, 1]])
  const states = []
  for (let i = 0; i < QUEUE_MOST + 20; i++) states.push((await stuck.lookup(show(i), [[1, 1]])).state)
  assert.ok(states.filter((x) => x === 'fetching').length <= QUEUE_MOST + 1)
  assert.equal(states.at(-1), 'none')
  // A 404's body is cancelled rather than left holding its connection.
  let cancelled = 0
  const get = async () => new Response(new ReadableStream({ cancel: () => void cancelled++ }), { status: 404 })
  const finder = segmentFinder({ store: s.store, get, gap: 0, log: () => {} })
  await finder.lookup('tt0000701', [[1, 1]])
  await finder.idle()
  assert.equal(cancelled, 1)
})
