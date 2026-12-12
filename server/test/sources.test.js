// Titles checked as the apps are about to show them (src/sources.js, POST /v1/sources/check), and
// a run of the full check (src/availability.js) writing the same file. Add-ons are faked by the
// `net` the add-on code takes, which never connects.
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, utimesSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { beforeEach, test } from 'node:test'
import { deflateSync, gzipSync } from 'node:zlib'

import { readState, runCheck, saveState, writeResults } from '../src/availability.js'
import { build } from '../src/main.js'
import { CONFIRM_MS, WINDOW_MS } from '../src/sources.js'

const TOKEN = 'a'.repeat(40)
const DAY = 24 * 60 * 60 * 1000
const NOW = Date.parse('2026-12-08T04:00:00Z')
const PUBLIC = async () => [{ address: '93.184.216.34', family: 4 }]
const FILE = { url: 'https://cdn.example/film.mp4' }

let s, dir, now, answers, asked
const clock = () => now
const iso = (ms) => new Date(ms).toISOString()
const settings = (more = {}) => ({
  WATCHER_TOKEN_SECRET: 'b'.repeat(40),
  WATCHER_DASHBOARD_SERVICE_TOKEN: TOKEN,
  WATCHER_DB: join(dir, 'server.db'),
  WATCHER_CATALOGUE: join(dir, 'catalogue'),
  WATCHER_ART: join(dir, 'art'),
  WATCHER_POSTERS: join(dir, 'posters'),
  WATCHER_RELEASES: join(dir, 'releases'),
  // The clock is frozen here; the gap between requests has tests of its own (availability.test.js).
  SOURCES_GAP_MS: '0',
  ...more,
})
const json = (body, init = {}) => new Response(JSON.stringify(body), { headers: { 'content-type': 'application/json' }, ...init })
// A fake add-on host: answers by the id asked (answers(host, id)), counting the asks.
const net = {
  lookup: PUBLIC,
  fetch: async (href) => {
    const m = /\/stream\/(movie|series)\/([^/]+)\.json$/.exec(new URL(href).pathname)
    if (!m) throw new Error('no network in tests')
    const id = decodeURIComponent(m[2])
    const host = new URL(href).hostname
    asked.push(`${host} ${id}`)
    const a = await answers(host, id)
    if (a instanceof Response) return a
    if (a instanceof Error) throw a
    return json({ streams: a })
  },
}
const viewer = (method, path, body, headers = {}) =>
  s.viewer(new Request(`http://service${path}`, {
    method,
    headers: { ...(body ? { 'content-type': 'application/json' } : {}), ...headers },
    body: body ? JSON.stringify(body) : undefined,
  }))
const admin = (method, path, body) =>
  s.admin(new Request(`http://service/admin/v1${path}`, {
    method,
    headers: { 'content-type': 'application/json', 'x-watcher-dashboard-token': TOKEN, 'idempotency-key': randomUUID() },
    body: JSON.stringify(body),
  }))
const read = async (r) => ({ status: r.status, body: await r.json() })
// A signed-up person, as a device that signs in again once its session is a few minutes old (the
// tests move the clock on by hours).
async function signUp(username = 'ravi', hardware = 'a') {
  const device = { platform: 'windows', label: 'Desk', hardware: hardware.repeat(64) }
  const { code } = (await read(await admin('POST', '/invites', { label: 'friend' }))).body
  const r = await read(await viewer('POST', '/v1/signup', { invite: code, username, password: 'correct horse', device }))
  return { username, device, session: r.body.session, at: now }
}
async function headersOf(who) {
  if (now - who.at > 5 * 60 * 1000) {
    const r = await read(await viewer('POST', '/v1/signin', { username: who.username, password: 'correct horse', device: who.device }))
    who.session = r.body.session
    who.at = now
  }
  return { authorization: `Bearer ${who.session}` }
}
const ask = async (who, slugs) => viewer('POST', '/v1/sources/check', { slugs }, await headersOf(who)).then(read)

const manifest = (id) => ({ id, name: id, version: '1.0.0', resources: ['stream'], types: ['movie', 'series'], idPrefixes: ['tt'] })
const addon = (key, host) => ({ key, url: `https://${host}/manifest.json`, manifest: manifest(key), enabled: true, addedAt: 0, checkedAt: NOW })

// A format 2 catalogue as build-db.mjs makes it, and its watcher.db.json. Each title: { slug,
// imdb, released, year, play, seasons }.
function catalogue(titles, version = 'v1') {
  const words = '{"tconst":"tt'
  const path = join(dir, `built-${version}.db`)
  const cat = new DatabaseSync(path)
  cat.exec(`CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT, title TEXT, year INTEGER, type INTEGER, episodes INTEGER, play INTEGER);
    CREATE TABLE details (slug TEXT PRIMARY KEY, packed BLOB NOT NULL);
    CREATE TABLE episodes (slug TEXT PRIMARY KEY, packed BLOB NOT NULL);`)
  cat.prepare("INSERT INTO meta VALUES ('words', ?)").run(words)
  cat.prepare("INSERT INTO meta VALUES ('version', ?)").run(version)
  for (const [i, t] of titles.entries()) {
    cat.prepare('INSERT INTO titles VALUES (?,?,?,?,?,?,?)').run(i, t.slug, t.slug, t.year ?? 2000, t.seasons ? 1 : 0, t.seasons ? 10 : null, t.play ? 1 : 0)
    const record = { tconst: t.imdb, year: t.year ?? 2000, ...(t.released && { released: t.released }) }
    cat.prepare('INSERT INTO details VALUES (?,?)').run(t.slug, deflateSync(JSON.stringify(record), { dictionary: Buffer.from(words) }))
    if (t.seasons) cat.prepare('INSERT INTO episodes VALUES (?,?)').run(t.slug, deflateSync(JSON.stringify(t.seasons)))
  }
  cat.close()
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), gzipSync(readFileSync(path)))
  writeFileSync(join(dir, 'catalogue/watcher.db.json'), JSON.stringify({ version }))
}
const films = (n, from = 0) => Array.from({ length: n }, (_, i) => ({ slug: `f${from + i}`, imdb: `tt${100 + from + i}`, released: '2001-01-01' }))
const file = () => join(dir, 'availability.json')
const state = () => readState(file())
const results = (titles, runs = []) => saveState(file(), { version: 1, titles, runs })
// Twenty films with a source, checked first so the last half hour has enough answers for "no
// source" to be marked (sources.js, WINDOW_SAMPLE).
const FILLERS = films(20, 1000)
const isFiller = (id) => /^tt1[01]\d\d$/.test(id) && Number(id.slice(2)) >= 1100
const warmUp = async (who) => {
  await ask(who, FILLERS.map((f) => f.slug))
  await s.sources.idle()
}

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'watcher-sources-'))
  for (const d of ['catalogue', 'art', 'releases']) mkdirSync(join(dir, d))
  now = NOW
  asked = []
  answers = () => []
  s = build(settings(), net, clock)
  s.store.write('watcher:addons', [addon('one', 'one.example')])
})

test('the apps ask about titles they are about to show: signed in, at most 50, well-formed slugs', async () => {
  catalogue(films(3))
  assert.equal((await viewer('POST', '/v1/sources/check', { slugs: ['f0'] })).status, 401, 'signed in only')
  const ravi = await signUp()
  assert.equal((await ask(ravi, Array.from({ length: 51 }, (_, i) => `t${i}`))).status, 400)
  assert.equal((await ask(ravi, ['Not A Slug'])).status, 400)
  assert.equal((await ask(ravi, 'f0')).status, 400)
  assert.equal((await ask(ravi, [])).status, 200)
})

test('a title never checked is checked at once; one with no source is looked at again, then the apps hear within seconds', async () => {
  catalogue([
    ...films(3),
    ...FILLERS,
    { slug: 'coming', imdb: 'tt900', released: '2027-03-01' },
    { slug: 'own', imdb: 'tt901', released: '1950-01-01', play: true },
    { slug: 'show', imdb: 'tt902', seasons: [[1, [[1, 'A', 2010, 0, 0]]], [2, [[1, 'B', 2012, 0, 0]]]] },
  ])
  // Results kept from before for titles the check can't check again: Watcher's own now, not out
  // yet (its date moved), gone from the catalogue. The apps aren't told to hide them, as the
  // catalogue's own page wouldn't.
  const old = { ok: false, at: iso(NOW - DAY) }
  results({ own: old, coming: old, 'not-in-catalogue': old })
  s.hidden.refreshCheck()
  assert.deepEqual((await s.hidden.settled()).slugs, [])
  answers = (host, id) => (id === 'tt100' || id === 'tt902:2:1' || isFiller(id) ? [FILE] : [])
  const ravi = await signUp()
  await warmUp(ravi)
  const before = s.hidden.version()
  const first = await ask(ravi, ['f0', 'f1', 'coming', 'own', 'show', 'not-in-catalogue'])
  assert.equal(first.status, 200)
  assert.deepEqual(first.body.titles, {
    f0: { ok: null, at: null, queued: true },
    f1: { ok: null, at: null, queued: true },
    coming: { ok: null, at: null, skip: true },
    own: { ok: null, at: null, skip: true },
    show: { ok: null, at: null, queued: true },
    'not-in-catalogue': { ok: null, at: null, skip: true },
  })
  await s.sources.idle()
  // The kept results of titles not to be checked are gone; f1's one empty answer hides nothing yet.
  const { f0, show, f1, own, coming } = state().titles
  assert.deepEqual([f0, show, f1, own, coming, state().titles['not-in-catalogue']], [
    { ok: true, at: iso(NOW) },
    { ok: true, at: iso(NOW) },
    undefined,
    undefined,
    undefined,
    undefined,
  ])
  assert.ok(!asked.some((a) => /tt900|tt901/.test(a)), 'titles not to be checked are never asked about')
  assert.equal(s.sources.waiting(), 1)
  assert.deepEqual(s.hidden.served().slugs, [])
  // Asked about meanwhile: said to be under way, and not asked again before its time.
  assert.deepEqual((await ask(ravi, ['f1'])).body.titles.f1, { ok: null, at: null, queued: true })
  await s.sources.idle()
  assert.equal(asked.filter((a) => a.endsWith(' tt101')).length, 1)
  // Ten minutes on it's looked at again (main.js does this each minute), still with none: marked,
  // and told to the apps at once: the hidden list has it, under a new version.
  now += CONFIRM_MS
  s.sources.confirmDue()
  await s.sources.idle()
  assert.equal(asked.filter((a) => a.endsWith(' tt101')).length, 2)
  assert.deepEqual(state().titles.f1, { ok: false, at: iso(now) })
  assert.equal(s.sources.waiting(), 0)
  assert.notEqual(s.hidden.version(), before)
  assert.deepEqual(s.hidden.served().slugs, ['f1'])
  // Asked again: answered from what's known, nothing queued.
  const again = await ask(ravi, ['f0', 'f1'])
  assert.deepEqual(again.body.titles, { f0: { ok: true, at: iso(NOW) }, f1: { ok: false, at: iso(now) } })
  assert.equal(s.sources.queued(), 0)
  // The day's checks are kept as a run once the next day's first batch is done.
  assert.equal(state().runs.length, 0)
  now += DAY
  await ask(ravi, ['f2'])
  await s.sources.idle()
  const run = state().runs.at(-1)
  assert.equal(run.kind, 'queue')
  assert.equal(run.checked, 24)
  assert.equal(run.playable, 22)
  assert.equal(run.none, 1)
  assert.equal(run.addons[0].key, 'one')
})

test('a title with a source is checked again after 14 days, one with none after 3, an unknown not for half an hour', async () => {
  catalogue([...films(6), ...FILLERS])
  results({
    f0: { ok: true, at: iso(NOW - 13 * DAY) },
    f1: { ok: true, at: iso(NOW - 15 * DAY) },
    f2: { ok: false, at: iso(NOW - 2 * DAY) },
    f3: { ok: false, at: iso(NOW - 4 * DAY) },
  })
  s.hidden.refreshCheck()
  answers = (host, id) => (id === 'tt103' || isFiller(id) ? [FILE] : id === 'tt104' ? new Response('down', { status: 500 }) : [])
  const ravi = await signUp()
  await warmUp(ravi)
  asked.length = 0
  const r = await ask(ravi, ['f0', 'f1', 'f2', 'f3', 'f4'])
  assert.deepEqual(r.body.titles, {
    f0: { ok: true, at: iso(NOW - 13 * DAY) },
    f1: { ok: true, at: iso(NOW - 15 * DAY), queued: true },
    f2: { ok: false, at: iso(NOW - 2 * DAY) },
    f3: { ok: false, at: iso(NOW - 4 * DAY), queued: true },
    f4: { ok: null, at: null, queued: true },
  })
  assert.deepEqual(s.hidden.served().slugs, ['f2', 'f3'])
  await s.sources.idle()
  assert.deepEqual(asked.sort(), ['one.example tt101', 'one.example tt103', 'one.example tt104'])
  const titles = state().titles
  // f3 gained a source and comes back; f4's add-on failed: unknown, not marked. f1 found none,
  // once: it keeps its source until it's looked at again.
  assert.deepEqual(titles.f1, { ok: true, at: iso(NOW - 15 * DAY) })
  assert.deepEqual(titles.f3, { ok: true, at: iso(NOW) })
  assert.equal(titles.f4, undefined)
  assert.deepEqual(s.hidden.served().slugs, ['f2'])
  // An unknown isn't asked about again for half an hour, then is. Ten minutes on, f1 is looked
  // at again with the next request, and still has none: it has lost its source.
  now += 10 * 60 * 1000
  assert.deepEqual((await ask(ravi, ['f4'])).body.titles.f4, { ok: null, at: null })
  await s.sources.idle()
  assert.deepEqual(state().titles.f1, { ok: false, at: iso(now) })
  assert.deepEqual(s.hidden.served().slugs, ['f1', 'f2'])
  now += 25 * 60 * 1000
  assert.equal((await ask(ravi, ['f4'])).body.titles.f4.queued, true)
  await s.sources.idle()
  // Two apps asking about the same title while it's being checked: one check.
  asked.length = 0
  now += 20 * DAY
  let answer
  const held = new Promise((r) => (answer = r))
  answers = async () => {
    await held
    return [FILE]
  }
  const asha = await signUp('asha', 'c')
  const [a, b] = await Promise.all([ask(ravi, ['f0']), ask(asha, ['f0'])])
  assert.equal(a.body.titles.f0.queued, true)
  assert.equal(b.body.titles.f0.queued, true)
  answer()
  await s.sources.idle()
  assert.deepEqual(asked, ['one.example tt100'])
})

test('each device and account may ask only so often', async () => {
  catalogue(films(1))
  const ravi = await signUp()
  // One every 20 seconds, within the general limit of a minute: 150 an hour from one device.
  for (let i = 0; i < 150; i++) {
    assert.equal((await ask(ravi, [])).status, 200)
    now += 20 * 1000
  }
  const over = await viewer('POST', '/v1/sources/check', { slugs: [] }, await headersOf(ravi))
  assert.equal(over.status, 429)
  // How long to wait: until the hour's count starts again.
  assert.ok(Number(over.headers.get('retry-after')) > 0 && Number(over.headers.get('retry-after')) <= 3600)
  // Another device of someone else isn't held up.
  const asha = await signUp('asha', 'c')
  assert.equal((await ask(asha, [])).status, 200)
  // An hour on, the device may ask again.
  now += 60 * 60 * 1000 + 1000
  assert.equal((await ask(ravi, [])).status, 200)
})

test('the guard: while an add-on keeps failing or finds almost nothing, "no source" isn’t marked', async () => {
  catalogue(films(60))
  const ravi = await signUp()
  // Every add-on answer empty: well under 2% of films with a source.
  answers = () => []
  for (let i = 0; i < 60; i += 20) await ask(ravi, Array.from({ length: 20 }, (_, j) => `f${i + j}`))
  await s.sources.idle()
  assert.equal(asked.length, 60)
  assert.deepEqual(state().titles, {}, 'nothing marked: under 2% of films with a source looks broken')
  assert.deepEqual(s.hidden.served().slugs, [])
  // A source found always counts.
  answers = () => [FILE]
  now += RETRY()
  await ask(ravi, ['f59'])
  await s.sources.idle()
  assert.deepEqual(state().titles.f59, { ok: true, at: iso(now) })
})
const RETRY = () => 31 * 60 * 1000

test('the queue spreads titles over the add-ons as the run does, each asking its own first; torrents count too', async () => {
  catalogue(films(2))
  s.store.write('watcher:addons', [
    { ...addon('tor', 'tor.example'), manifest: { ...manifest('tor'), behaviorHints: { p2p: true } } },
    addon('one', 'one.example'),
    addon('two', 'two.example'),
  ])
  results({}, [{ kind: 'full', addons: [{ key: 'one', answered: 100, cached: 0, playable: 5 }, { key: 'two', answered: 100, cached: 0, playable: 90 }] }])
  answers = (host) => (host === 'one.example' ? [FILE] : host === 'tor.example' ? [{ infoHash: 'e'.repeat(40) }] : [])
  const ravi = await signUp()
  await ask(ravi, ['f0', 'f1'])
  await s.sources.idle()
  // f0 is two's (the likeliest), which has nothing: then the others in order, one first. f1 is
  // tor's, whose torrent nobody approved counts.
  assert.deepEqual(asked.filter((a) => a.endsWith('tt100')), ['two.example tt100', 'one.example tt100'])
  assert.deepEqual(asked.filter((a) => a.endsWith('tt101')), ['tor.example tt101'])
  assert.equal(state().titles.f0.ok, true)
  assert.equal(state().titles.f1.ok, true)
})

test('a run and the service’s checks write the same file without losing each other’s results', async () => {
  catalogue([...films(4), ...FILLERS])
  // f0 known long ago, so the run asks about it last; f1 to f3 never checked, so first.
  results({ f0: { ok: true, at: iso(NOW - 20 * DAY) } })
  const ravi = await signUp()
  // The run finds f3 has a source; then, while it asks about f0, an app's check finds f3 has
  // none any more, and writes it.
  let during = null
  answers = async (host, id) => {
    if (id === 'tt100' && !during) {
      now = NOW + 1000
      during = (async () => {
        await warmUp(ravi)
        assert.equal((await ask(ravi, ['f3'])).body.titles.f3.queued, true)
        await s.sources.idle()
        // Looked at again ten minutes on, and still none.
        now += CONFIRM_MS
        s.sources.confirmDue()
        await s.sources.idle()
      })()
      await during
    }
    if (id === 'tt103') return during ? [] : [FILE]
    return [FILE]
  }
  const code = await runCheck(
    { WATCHER_DB: join(dir, 'server.db'), WATCHER_CATALOGUE: join(dir, 'catalogue'), AVAILABILITY_MINUTES: '30', AVAILABILITY_PER_HOST: '1', AVAILABILITY_GAP_MS: '0' },
    { net, now: () => now, log: () => {} }
  )
  assert.equal(code, 0)
  const after = readState(file())
  // The run's own results, and the check's newer word on f3.
  assert.deepEqual(after.titles.f0, { ok: true, at: iso(NOW + 1000 + CONFIRM_MS) })
  assert.deepEqual(after.titles.f1, { ok: true, at: iso(NOW) })
  assert.deepEqual(after.titles.f3, { ok: false, at: iso(NOW + 1000 + CONFIRM_MS) })
  assert.deepEqual(s.hidden.served().slugs, ['f3'])
  assert.equal(after.runs.at(-1).kind, 'full')
  // Every title never checked before was asked about: the first full pass is done, for good.
  assert.equal(after.runs.at(-1).uncheckedLeft, 0)
  assert.equal(after.firstPass, after.runs.at(-1).finished)
  assert.ok(!existsSync(`${file()}.write-lock`))
  // The service's later writes keep it.
  now += DAY
  await ask(ravi, ['f1'])
  await s.sources.idle()
  assert.equal(readState(file()).firstPass, after.firstPass)
})

test('the file is written under a short lock: a writer waits for another, and takes over one left behind', async () => {
  const path = file()
  saveState(path, { version: 1, titles: { a: { ok: true, at: '2026-12-01T00:00:00Z' } }, runs: [] })
  writeFileSync(`${path}.write-lock`, 'someone\n')
  let waited = 0
  const writing = writeResults(path, (cur) => ({ ...cur, titles: { ...cur.titles, b: { ok: false, at: 'x' } } }), {
    sleep: async () => {
      if (++waited === 3) {
        // The other writer finishes, with its own result.
        saveState(path, { version: 1, titles: { a: { ok: false, at: '2026-12-02T00:00:00Z' } }, runs: [] })
        rmSync(`${path}.write-lock`)
      }
    },
  })
  const written = await writing
  assert.ok(waited >= 3)
  assert.deepEqual(written.titles, { a: { ok: false, at: '2026-12-02T00:00:00Z' }, b: { ok: false, at: 'x' } })
  assert.deepEqual(readState(path).titles, written.titles)
  // A damaged file is replaced from what the writer read last, never from nothing.
  writeFileSync(path, '{"version":1,"tit')
  await writeResults(path, (cur) => cur, { fallback: { version: 1, titles: { c: { ok: true, at: 'y' } }, runs: [], firstPass: null } })
  assert.deepEqual(readState(path).titles, { c: { ok: true, at: 'y' } })
  writeFileSync(path, 'not json')
  await assert.rejects(writeResults(path, (cur) => cur))
  // A lock left by a writer that died (two minutes old) is taken over.
  saveState(path, { version: 1, titles: {}, runs: [] })
  writeFileSync(`${path}.write-lock`, 'gone')
  const old = new Date(Date.now() - 3 * 60 * 1000)
  utimesSync(`${path}.write-lock`, old, old)
  await writeResults(path, (cur) => ({ ...cur, titles: { d: { ok: true, at: 'z' } } }), { sleep: async () => {} })
  assert.deepEqual(readState(path).titles, { d: { ok: true, at: 'z' } })
})

test('a title no add-on was asked about is unknown, never "no source"', async () => {
  catalogue(films(2))
  // The only add-on serves series: nobody is asked about a film.
  s.store.write('watcher:addons', [{ ...addon('one', 'one.example'), manifest: { ...manifest('one'), types: ['series'] } }])
  const ravi = await signUp()
  await ask(ravi, ['f0', 'f1'])
  await s.sources.idle()
  assert.equal(asked.length, 0)
  assert.equal(s.sources.waiting(), 0, 'nothing to look at again: nothing was found')
  now += CONFIRM_MS
  s.sources.confirmDue()
  await s.sources.idle()
  assert.deepEqual(readState(file()).titles, {})
})

test('the guard judges each batch on its own, and only the last half hour of batches together', async () => {
  // 180 titles known to have a source, found again in 9 batches; then an add-on starts answering
  // empty lists. Over the 10 batches together only 20 of 200 lost their source (10%), but in the
  // batch on its own all 20 did: held, and none is even looked at again.
  catalogue(films(240))
  const known = {}
  for (let i = 0; i < 200; i++) known[`f${i}`] = { ok: true, at: iso(NOW - 15 * DAY) }
  results(known)
  const ravi = await signUp()
  answers = () => [FILE]
  for (let i = 0; i < 180; i += 20) {
    await ask(ravi, Array.from({ length: 20 }, (_, j) => `f${i + j}`))
    await s.sources.idle()
  }
  answers = () => []
  await ask(ravi, Array.from({ length: 20 }, (_, j) => `f${180 + j}`))
  await s.sources.idle()
  assert.equal(asked.length, 200)
  assert.equal(s.sources.waiting(), 0)
  for (let i = 180; i < 200; i++) assert.deepEqual(state().titles[`f${i}`], known[`f${i}`])
  // Batches more than half an hour old no longer count: 20 films never checked with a source,
  // then, 31 minutes on, 20 more with none. Together that would be half with a source; the last
  // half hour alone has none of 20 with one, which looks broken: held.
  answers = () => [FILE]
  now += RETRY()
  await ask(ravi, Array.from({ length: 20 }, (_, j) => `f${200 + j}`))
  await s.sources.idle()
  now += WINDOW_MS + 60 * 1000
  answers = () => []
  await ask(ravi, Array.from({ length: 20 }, (_, j) => `f${220 + j}`))
  await s.sources.idle()
  assert.equal(s.sources.waiting(), 0)
  for (let i = 220; i < 240; i++) assert.equal(state().titles[`f${i}`], undefined)
})

test('the served catalogue is unpacked once however many ask; one that can’t be read leaves the last good one, and isn’t tried on every request', async () => {
  const { servedCatalogue, RETRY_MS } = await import('../src/served.js')
  const lines = []
  const served = servedCatalogue({ config: { catalogue: join(dir, 'catalogue'), work: dir }, clock, log: (l) => lines.push(l) })
  catalogue(films(2))
  const [a, b, c] = await Promise.all([served.current(), served.current(), served.current()])
  assert.equal(a.version, 'v1')
  assert.ok(a === b && b === c, 'one copy for all')
  assert.ok(a.titles.one('f0', '2026-12-08').title)
  // A new note naming a file that doesn't unpack: the one in use stays, and it's tried once.
  writeFileSync(join(dir, 'catalogue/watcher.db.gz'), 'not gzip')
  writeFileSync(join(dir, 'catalogue/watcher.db.json'), JSON.stringify({ version: 'v2' }))
  for (let i = 0; i < 3; i++) assert.equal((await served.current()).version, 'v1')
  assert.equal(lines.length, 1)
  assert.match(lines[0], /v2 couldn.t be read .* v1 stays in use/)
  assert.ok(a.titles.one('f1', '2026-12-08').title, 'still open')
  assert.ok(!existsSync(join(dir, '.sources-catalogue.db.tmp')))
  // Mended, it's taken once the wait is over.
  catalogue(films(3), 'v2')
  assert.equal((await served.current()).version, 'v1')
  now += RETRY_MS
  assert.equal((await served.current()).version, 'v2')
  assert.ok(served.now().titles.one('f2', '2026-12-08').title)
  served.close()
})

test('the queue asks more gently than a run: one at a time per host, at least 1.5 s apart', async () => {
  const { sourceChecks } = await import('../src/sources.js')
  const make = (env) => sourceChecks({ config: { catalogue: join(dir, 'catalogue'), work: dir }, store: s.store, db: null, net, clock, env, log: () => {} })
  assert.deepEqual(make({}).limits(), { perHost: 1, gap: 1500 })
  assert.deepEqual(make({ AVAILABILITY_GAP_MS: '3000' }).limits(), { perHost: 1, gap: 3000 }, 'never closer than a run')
  assert.deepEqual(make({ AVAILABILITY_GAP_MS: '100' }).limits(), { perHost: 1, gap: 1500 })
})

test('in a quiet half hour, or with no title found with a source in it, nothing is marked "no source"', async () => {
  catalogue([...films(4), ...FILLERS])
  // Every add-on answering an empty list for everything (a debrid service down, say), a few
  // titles at a time: none is hidden, however often it's looked at.
  answers = () => []
  const ravi = await signUp()
  for (let round = 0; round < 3; round++) {
    await ask(ravi, ['f0', 'f1', 'f2'])
    await s.sources.idle()
    assert.equal(s.sources.waiting(), 0, 'no second look is even started')
    now += CONFIRM_MS
    s.sources.confirmDue()
    await s.sources.idle()
    now += RETRY()
  }
  assert.deepEqual(state().titles, {})
  assert.deepEqual(s.hidden.served().slugs, [])
  // Twenty answers, none with a source: still nothing.
  await ask(ravi, FILLERS.map((f) => f.slug))
  await s.sources.idle()
  now += CONFIRM_MS
  s.sources.confirmDue()
  await s.sources.idle()
  assert.deepEqual(state().titles, {})
  // With enough answers, some with a source, a title with none is marked on its second look.
  now += RETRY()
  answers = (host, id) => (isFiller(id) ? [FILE] : [])
  await ask(ravi, [...FILLERS.map((f) => f.slug), 'f3'])
  await s.sources.idle()
  assert.equal(s.sources.waiting(), 1)
  now += CONFIRM_MS
  s.sources.confirmDue()
  await s.sources.idle()
  assert.deepEqual(state().titles.f3, { ok: false, at: iso(now) })
  // Quiet batches aren't a held guard: the day's run counts them apart, with no reasons.
  now += DAY
  await ask(ravi, ['f0'])
  await s.sources.idle()
  const run = state().runs.at(-1)
  assert.ok(run.quiet >= 3, 'quiet batches are counted apart from held ones')
})

test('looking again at titles already marked "no source" doesn’t make an add-on count as dead', async () => {
  s = build(settings({ AVAILABILITY_DEAD_AFTER: '5' }), net, clock)
  s.store.write('watcher:addons', [addon('big', 'big.example'), addon('niche', 'niche.example')])
  catalogue(films(14))
  // Ten titles marked "no source" four days ago, so looked at again: neither add-on has any.
  const marked = {}
  for (let i = 0; i < 10; i++) marked[`f${i}`] = { ok: false, at: iso(NOW - 4 * DAY) }
  results(marked)
  answers = () => []
  const ravi = await signUp()
  await ask(ravi, Object.keys(marked))
  await s.sources.idle()
  assert.equal(asked.filter((a) => a.startsWith('niche.example')).length, 10)
  // New titles only the niche add-on has: it's still asked.
  answers = (host) => (host === 'niche.example' ? [FILE] : [])
  await ask(ravi, ['f10', 'f11', 'f12', 'f13'])
  await s.sources.idle()
  for (const slug of ['f10', 'f11', 'f12', 'f13']) assert.deepEqual(state().titles[slug], { ok: true, at: iso(now) })
})

test('results are known at once and written off the API’s thread; the hidden list isn’t read again from the file', async () => {
  catalogue([...films(2), ...FILLERS])
  answers = (host, id) => (isFiller(id) || id === 'tt100' ? [FILE] : [])
  const ravi = await signUp()
  await warmUp(ravi)
  await ask(ravi, ['f0', 'f1'])
  // Answered from memory as soon as the batch is done, before anything is written.
  while (s.sources.queued()) await new Promise((r) => setTimeout(r, 5))
  await new Promise((r) => setTimeout(r, 20))
  assert.deepEqual((await ask(ravi, ['f0'])).body.titles.f0, { ok: true, at: iso(NOW) })
  await s.sources.idle()
  assert.deepEqual(state().titles.f0, { ok: true, at: iso(NOW) })
  // The service's own write isn't read back.
  assert.equal(s.results.refresh(), false)
  // A run's write (another process) is.
  const run = readState(file())
  saveState(file(), { ...run, titles: { ...run.titles, f1: { ok: false, at: iso(NOW + 1) } } })
  const later = new Date(Date.now() + 5000)
  utimesSync(file(), later, later)
  assert.equal(s.results.refresh(), true)
  assert.deepEqual(s.results.now().titles.f1, { ok: false, at: iso(NOW + 1) })
  await s.hidden.settled()
  assert.deepEqual(s.hidden.served().slugs, ['f1'])
})

test('the writer never starts a damaged file from nothing: its newest backup, else what the service holds', async () => {
  const { resultsState } = await import('../src/results.js')
  const lines = []
  const path = file()
  saveState(path, { version: 1, titles: { a: { ok: true, at: '2026-12-01T00:00:00Z' } }, runs: [] })
  const book = resultsState({ file: path, clock, log: (l) => lines.push(l), flushMs: 10 })
  assert.deepEqual(book.current().titles.a, { ok: true, at: '2026-12-01T00:00:00Z' })
  // Damaged, with a backup: written over from the backup, with what came since.
  writeFileSync(join(dir, 'availability.backup-20261207.json'), JSON.stringify({ version: 1, titles: { b: { ok: false, at: 'x' } }, runs: [] }))
  writeFileSync(path, '{"version":1,"tit')
  book.apply([['c', { ok: true, at: 'y' }]])
  await book.flush()
  assert.deepEqual(readState(path).titles, { b: { ok: false, at: 'x' }, c: { ok: true, at: 'y' } })
  // Damaged with no backup: the first write fails, the next starts from what the service holds.
  rmSync(join(dir, 'availability.backup-20261207.json'))
  for (const f of readdirSync(dir)) if (f.startsWith('availability.backup-')) rmSync(join(dir, f))
  writeFileSync(path, 'not json')
  book.apply([['d', { ok: true, at: 'z' }]])
  await book.flush()
  assert.match(lines.join('\n'), /not written/)
  await book.flush()
  await new Promise((r) => setTimeout(r, 50))
  await book.flush()
  assert.deepEqual(Object.keys(readState(path).titles).sort(), ['b', 'c', 'd'])
  book.close()
})

test('a writer let go of while idle that stops after a new one started takes neither the new one\'s write nor its place', async () => {
  const { EventEmitter } = await import('node:events')
  const { resultsState } = await import('../src/results.js')
  // Fake writers: each answers a job when told to, and stops (its 'exit') only when told to.
  const made = []
  class FakeWriter extends EventEmitter {
    jobs = []
    terminated = false
    postMessage(job) {
      this.jobs.push(job)
    }
    answer() {
      for (const { id } of this.jobs.splice(0)) this.emit('message', { id, ok: true, mark: 'm', foreign: false })
    }
    terminate() {
      this.terminated = true
      return Promise.resolve(0)
    }
    unref() {}
  }
  const lines = []
  const book = resultsState({
    file: file(),
    clock,
    log: (l) => lines.push(l),
    flushMs: 60 * 1000,
    idleMs: 0,
    makeWorker: () => made[made.push(new FakeWriter()) - 1],
  })
  book.apply([['a', { ok: true, at: 'x' }]])
  const first = book.flush()
  made[0].answer()
  await first
  // Idle at once: the first is let go of, but hasn't stopped yet.
  await new Promise((r) => setTimeout(r, 5))
  assert.equal(made[0].terminated, true)
  book.apply([['b', { ok: true, at: 'y' }]])
  const written = []
  book.listen((kind, entries) => kind === 'written' && written.push(...entries.map(([slug]) => slug)))
  const second = book.flush()
  assert.equal(made.length, 2)
  // Now the first one stops: the second's write and place stay.
  made[0].emit('exit', 0)
  made[1].answer()
  await second
  assert.deepEqual(written, ['b'])
  assert.doesNotMatch(lines.join('\n'), /not written/)
  // The next write goes to the same, second, writer: none was left running unseen.
  book.apply([['c', { ok: true, at: 'z' }]])
  const third = book.flush()
  assert.equal(made.length, 2)
  assert.equal(made[1].jobs.length, 1)
  made[1].answer()
  await third
  book.close()
})
