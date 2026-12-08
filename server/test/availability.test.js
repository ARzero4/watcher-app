// The daily source check (src/availability.js) and the catalogue's `unplayable` page
// (tool/build-db.mjs). Add-ons are faked by the `net` the add-on code takes, which never connects.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { beforeEach, test } from 'node:test'
import { deflateSync, gzipSync, gunzipSync } from 'node:zlib'

import { askingOrder, guard, hostLimiter, inOrder, merge, readState, runCheck, saveState, settingsFrom } from '../src/availability.js'
import { openDb } from '../src/db.js'

const PUBLIC = async () => [{ address: '93.184.216.34', family: 4 }]
const NOW = Date.parse('2026-12-08T04:00:00Z')
let dir

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'watcher-availability-'))
  mkdirSync(join(dir, 'catalogue'))
})

const manifest = (id) => ({ id, name: id, version: '1.0.0', resources: ['stream'], types: ['movie', 'series'], idPrefixes: ['tt'] })
const addon = (key, host) => ({ key, url: `https://${host}/manifest.json`, manifest: manifest(key), enabled: true, addedAt: 0, checkedAt: NOW })

// The service's database, with these shared add-ons.
function service(addons, extra = () => {}) {
  const { db, store } = openDb(join(dir, 'watcher-server.db'), () => NOW)
  store.write('watcher:addons', addons)
  extra(db, store)
  db.close()
}

// A format 2 catalogue as build-db.mjs makes it. Each title: { slug, imdb, released, year, play,
// seasons: [[season, [[number, name, year, runtime, still, aired?]]]] }.
function catalogue(titles, version = 'v1') {
  const words = '{"tconst":"tt'
  const path = join(dir, 'built.db')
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
}

const env = (more = {}) => ({
  WATCHER_DB: join(dir, 'watcher-server.db'),
  WATCHER_CATALOGUE: join(dir, 'catalogue'),
  AVAILABILITY_MINUTES: '5',
  ...more,
})
const json = (body, init = {}) => new Response(JSON.stringify(body), { headers: { 'content-type': 'application/json' }, ...init })
const FILE = { url: 'https://cdn.example/film.mp4' }
const TORRENT = { infoHash: 'a'.repeat(40) }
const LINK = { externalUrl: 'https://www.netflix.com/title/1' }

// A fake add-on host: answers by the id asked, counting the asks.
function addonHost(answers) {
  const asked = []
  const fetch = async (href) => {
    const m = /\/stream\/(movie|series)\/([^/]+)\.json$/.exec(new URL(href).pathname)
    const id = decodeURIComponent(m[2])
    asked.push(`${new URL(href).hostname} ${id}`)
    const a = await answers(new URL(href).hostname, id, asked)
    if (a instanceof Response) return a
    if (a instanceof Error) throw a
    return json({ streams: a })
  }
  return { net: { lookup: PUBLIC, fetch }, asked }
}

const quiet = () => {}
const state = () => JSON.parse(readFileSync(join(dir, 'availability.json'), 'utf8'))

test('a film or series is playable when an add-on has a copy the apps play; errors never mean "no source"', async () => {
  service([addon('one', 'one.example'), addon('two', 'two.example')])
  catalogue([
    { slug: 'web', imdb: 'tt01', released: '2001-01-01' },
    { slug: 'empty', imdb: 'tt02', released: '2001-01-01' },
    { slug: 'torrent-only', imdb: 'tt03', released: '2001-01-01' },
    { slug: 'link-only', imdb: 'tt04', released: '2001-01-01' },
    { slug: 'broken', imdb: 'tt05', released: '2001-01-01' },
    { slug: 'second-addon', imdb: 'tt06', released: '2001-01-01' },
    { slug: 'busy-then-fine', imdb: 'tt07', released: '2001-01-01' },
    { slug: 'coming', imdb: 'tt08', released: '2027-03-01' },
    { slug: 'undated-this-year', imdb: 'tt09', year: 2026 },
    { slug: 'own', imdb: 'tt10', released: '1950-01-01', play: true },
    { slug: 'show', imdb: 'tt20', seasons: [[0, [[1, 'Special', 2010, 0, 0]]], [1, [[1, 'A', 2010, 0, 0], [2, 'B', 2010, 0, 0]]], [2, [[0, 'Unnumbered', 0, 0, 0], [1, 'C', 2012, 0, 0]]], [3, [[1, 'D', 2026, 0, 0, '2027-01-05']]]] },
    { slug: 'show-coming', imdb: 'tt21', seasons: [[1, [[1, 'A', 2026, 0, 0, '2026-12-25']]]] },
    { slug: 'show-none', imdb: 'tt22', seasons: [[1, [[1, 'A', 2020, 0, 0]]], [2, [[1, 'B', 2021, 0, 0, '2021-02-02']]]] },
  ])
  let busy = 0
  const { net, asked } = addonHost((host, id) => {
    if (id === 'tt01') return [FILE]
    if (id === 'tt03') return [TORRENT]
    if (id === 'tt04') return [LINK]
    if (id === 'tt05') return host === 'one.example' ? new Response('down', { status: 500 }) : []
    if (id === 'tt06') return host === 'two.example' ? [{ url: 'https://cdn.example/list.m3u8' }] : []
    if (id === 'tt07' && busy++ < 1) return new Response('slow down', { status: 429, headers: { 'retry-after': '0' } })
    if (id === 'tt07') return [FILE]
    if (id === 'tt20:2:1') return [FILE]
    return []
  })
  const lines = []
  assert.equal(await runCheck(env(), { net, now: () => NOW, log: (l) => lines.push(l) }), 0)
  const { titles, runs } = state()
  const ok = (slug) => titles[slug]?.ok
  assert.equal(ok('web'), true)
  assert.equal(ok('empty'), false)
  assert.equal(ok('torrent-only'), false, 'a torrent nobody approved plays nowhere')
  assert.equal(ok('link-only'), false, 'a link to open elsewhere is not a copy to play')
  assert.equal(ok('broken'), undefined, 'an add-on error leaves it unknown, so it stays shown')
  assert.equal(ok('second-addon'), true)
  assert.equal(ok('busy-then-fine'), true)
  assert.equal(ok('show'), true)
  assert.equal(ok('show-none'), false)
  for (const slug of ['coming', 'undated-this-year', 'own', 'show-coming']) assert.equal(titles[slug], undefined, slug)
  // Not released: never asked. A series: each aired season's first episode, until one has a copy.
  assert.ok(!asked.some((a) => /tt08|tt09|tt10|tt21/.test(a)))
  assert.deepEqual(asked.filter((a) => a.includes('tt20')), ['one.example tt20:1:1', 'two.example tt20:1:1', 'one.example tt20:2:1'])
  assert.deepEqual(asked.filter((a) => a.includes('tt22')), ['one.example tt22:1:1', 'two.example tt22:1:1', 'one.example tt22:2:1', 'two.example tt22:2:1'])
  // The first add-on answering with a copy ends the asking: the second isn't asked about tt01.
  assert.deepEqual(asked.filter((a) => a.endsWith(' tt01')), ['one.example tt01'])
  const run = runs.at(-1)
  assert.equal(run.held, false)
  assert.equal(run.titles, 9)
  assert.deepEqual(run.skipped, { unreleased: 3, own: 1, noId: 0, unreadable: 0 })
  assert.deepEqual([run.playable, run.none, run.unknown, run.left], [4, 4, 1, 0])
  const one = run.addons.find((a) => a.key === 'one')
  assert.equal(one.busy, 1)
  assert.equal(one.errors, 1)
  assert.ok(lines.some((l) => /Checked 9 titles/.test(l)))
})

test('a torrent the admin approved counts; a cached answer is read, not asked again', async () => {
  service([addon('one', 'one.example')], (db, store) => {
    db.prepare("INSERT INTO torrents (hash, name, addon, seen, first_at, last_at, decision, licence) VALUES (?, 'x', 'one', 1, 0, 0, 'approved', 'CC')").run('a'.repeat(40))
    store.write('watcher:addon-answer:one:stream:movie:tt02', { value: [FILE] }, 600)
  })
  catalogue([{ slug: 'approved', imdb: 'tt01', released: '2001-01-01' }, { slug: 'cached', imdb: 'tt02', released: '2001-01-01' }])
  const { net, asked } = addonHost(() => [TORRENT])
  assert.equal(await runCheck(env(), { net, now: () => NOW, log: quiet }), 0)
  assert.deepEqual(state().titles.approved.ok, true)
  assert.deepEqual(state().titles.cached.ok, true)
  assert.deepEqual(asked, ['one.example tt01'])
})

test('unchecked titles go first, then the oldest result; the budget leaves the rest as they were', async () => {
  const known = { a: { ok: true, at: '2026-12-01T00:00:00Z' }, b: { ok: false, at: '2026-11-01T00:00:00Z' } }
  const titles = [{ slug: 'a', at: 0 }, { slug: 'b', at: 1 }, { slug: 'c', at: 2 }, { slug: 'd', at: 3 }]
  assert.deepEqual(inOrder(titles, known).map((t) => t.slug), ['c', 'd', 'b', 'a'])

  service([addon('one', 'one.example')])
  catalogue(Array.from({ length: 30 }, (_, i) => ({ slug: `t${i}`, imdb: `tt${100 + i}`, released: '2001-01-01' })))
  saveState(join(dir, 'availability.json'), { version: 1, titles: { t0: { ok: false, at: '2026-01-01T00:00:00Z' } }, runs: [] })
  let clock = NOW
  // Each answer takes a minute of the clock; the budget is three.
  const { net } = addonHost(() => {
    clock += 60 * 1000
    return []
  })
  assert.equal(await runCheck(env({ AVAILABILITY_MINUTES: '3', AVAILABILITY_PER_HOST: '1' }), { net, now: () => clock, log: quiet }), 0)
  const after = state()
  const run = after.runs.at(-1)
  assert.ok(run.left > 20)
  assert.equal(after.titles.t0.ok, false, 'not reached: kept')
  assert.equal(after.titles.t0.at, '2026-01-01T00:00:00Z')
  assert.equal(after.titles.t1.ok, false)
  assert.equal(after.titles.t29, undefined)
})

test('the guard keeps the last results when an add-on fails a lot, its share with a source drops, or titles lose their source', () => {
  const settings = settingsFrom({})
  const results = (n, r) => new Map(Array.from({ length: n }, (_, i) => [`t${i}`, r]))
  const types = new Map(Array.from({ length: 100 }, (_, i) => [`t${i}`, 'movie']))
  const counts = (more) => ({ key: 'one', name: 'One', asked: 100, cached: 0, answered: 100, playable: 50, errors: 0, ...more })
  // Healthy.
  const mixed = new Map([...results(50, 'ok'), ...[...results(100, 'none')].slice(50)])
  assert.deepEqual(guard({ results: mixed, addons: [counts()] }, { addons: [counts()] }, {}, types, settings), [])
  // Errors and timeouts on over a fifth of the asks.
  assert.match(guard({ results: mixed, addons: [counts({ errors: 30, answered: 70 })] }, null, {}, types, settings)[0], /failed or timed out on 30 of 100/)
  // Answers, but with a source in a tenth of them where it was half.
  assert.match(guard({ results: mixed, addons: [counts({ playable: 10 })] }, { addons: [counts()] }, {}, types, settings)[0], /10% of its answers, against 50%/)
  // Most titles that had a source have none.
  const known = Object.fromEntries(Array.from({ length: 100 }, (_, i) => [`t${i}`, { ok: true, at: 'x' }]))
  assert.ok(guard({ results: mixed, addons: [counts()] }, null, known, types, settings).some((r) => /50 of 100 titles that had a source/.test(r)))
  // Almost no film with a source (an add-on answering empty lists).
  assert.ok(guard({ results: results(100, 'none'), addons: [counts({ playable: 0 })] }, null, {}, types, settings).some((r) => /only 0 of 100 films/.test(r)))

  // Held: a source found still counts, "no source" doesn't, unknown keeps the last.
  const before = { a: { ok: true, at: 'old' }, b: { ok: false, at: 'old' }, c: { ok: true, at: 'old' }, gone: { ok: false, at: 'old' } }
  const found = { results: new Map([['a', 'none'], ['b', 'ok'], ['c', 'unknown'], ['d', 'none']]) }
  const checkable = new Set(['a', 'b', 'c', 'd'])
  assert.deepEqual(merge(before, found, true, checkable, 'now'), { a: { ok: true, at: 'old' }, b: { ok: true, at: 'now' }, c: { ok: true, at: 'old' } })
  assert.deepEqual(merge(before, found, false, checkable, 'now'), { a: { ok: false, at: 'now' }, b: { ok: true, at: 'now' }, c: { ok: true, at: 'old' }, d: { ok: false, at: 'now' } })
})

test('a run held by the guard marks nothing new and says why', async () => {
  service([addon('one', 'one.example')])
  catalogue(Array.from({ length: 40 }, (_, i) => ({ slug: `t${i}`, imdb: `tt${100 + i}`, released: '2001-01-01' })))
  const { net } = addonHost(() => [])
  const lines = []
  assert.equal(await runCheck(env(), { net, now: () => NOW, log: (l) => lines.push(l) }), 0)
  const run = state().runs.at(-1)
  assert.equal(run.held, true)
  assert.match(run.reasons[0], /only 0 of 40 films/)
  assert.equal(Object.keys(state().titles).length, 0)
  assert.ok(lines.some((l) => l.startsWith('WARNING: only 0 of 40 films')))
})

test('add-on hosts get a few requests at a time, fewer after a 429', async () => {
  const limiter = hostLimiter(4)
  let inFlight = 0
  let most = 0
  await Promise.all(
    Array.from({ length: 40 }, async () => {
      const slot = await limiter.acquire('a.example')
      inFlight++
      most = Math.max(most, inFlight)
      await new Promise((r) => setTimeout(r, 2))
      inFlight--
      limiter.release(slot, false)
    })
  )
  assert.equal(most, 4)
  assert.equal(limiter.peak('a.example'), 4)
  // Two busy answers: four in flight becomes two, then one, and the host is paused.
  limiter.release(await limiter.acquire('b.example'), true)
  limiter.release(await limiter.acquire('b.example'), true)
  limiter.pause('b.example', 30)
  const started = Date.now()
  const again = await limiter.acquire('b.example')
  assert.ok(Date.now() - started >= 25, 'waits out the pause')
  const second = limiter.acquire('b.example')
  let got = false
  second.then(() => (got = true))
  await new Promise((r) => setTimeout(r, 10))
  assert.equal(got, false, 'one in flight at a time now')
  limiter.release(again, false)
  await second
})

test('the check runs over several titles at once per host, and never two checks at a time', async () => {
  service([addon('one', 'one.example')])
  catalogue(Array.from({ length: 30 }, (_, i) => ({ slug: `t${i}`, imdb: `tt${100 + i}`, released: '2001-01-01' })))
  const { net } = addonHost(async () => {
    await new Promise((r) => setTimeout(r, 5))
    return [FILE]
  })
  assert.equal(await runCheck(env({ AVAILABILITY_PER_HOST: '3' }), { net, now: () => NOW, log: quiet }), 0)
  const one = state().runs.at(-1).addons[0]
  assert.equal(one.peak, 3)
  assert.equal(one.requests, 30)
  // A check already going (its lock held by a live process): this one stops at once.
  writeFileSync(join(dir, 'availability.json.lock'), `${process.ppid} now\n`)
  const lines = []
  assert.equal(await runCheck(env(), { net, now: () => NOW, log: (l) => lines.push(l) }), 75)
  assert.match(lines[0], /Another source check is running/)
})

test('the state file is written whole, with a dated backup of a good one, and a damaged one stops the check', async () => {
  const path = join(dir, 'availability.json')
  saveState(path, { version: 1, titles: { a: { ok: true, at: 'x' } }, runs: [] }, new Date('2026-12-07T00:00:00Z'))
  saveState(path, { version: 1, titles: { a: { ok: false, at: 'y' } }, runs: [] }, new Date('2026-12-08T00:00:00Z'))
  assert.deepEqual(readdirSync(dir).filter((n) => n.startsWith('availability')).sort(), ['availability.backup-20261208.json', 'availability.json'])
  assert.equal(JSON.parse(readFileSync(join(dir, 'availability.backup-20261208.json'), 'utf8')).titles.a.ok, true)
  for (let d = 9; d <= 18; d++) saveState(path, { version: 1, titles: {}, runs: [] }, new Date(`2026-12-${String(d).padStart(2, '0')}T00:00:00Z`))
  assert.equal(readdirSync(dir).filter((n) => n.includes('.backup-')).length, 7)
  // Damaged: not backed up over a good backup, and the check refuses to start from nothing.
  writeFileSync(path, '{"version":1,"tit')
  saveState(path, { version: 1, titles: { z: { ok: true, at: 'z' } }, runs: [] }, new Date('2026-12-18T00:00:00Z'))
  assert.equal(JSON.parse(readFileSync(join(dir, 'availability.backup-20261218.json'), 'utf8')).titles.z, undefined)
  writeFileSync(path, 'not json')
  assert.throws(() => readState(path))
  service([addon('one', 'one.example')])
  catalogue([{ slug: 'a', imdb: 'tt01', released: '2001-01-01' }])
  const lines = []
  assert.equal(await runCheck(env(), { net: addonHost(() => []).net, now: () => NOW, log: (l) => lines.push(l) }), 1)
  assert.equal(readFileSync(path, 'utf8'), 'not json')
  assert.ok(!existsSync(`${path}.lock`), 'the lock goes with the run')
})

test('build-db puts released titles with no source in the unplayable page, by index position', () => {
  const site = join(dir, 'site')
  const data = join(site, 'public/data')
  for (const d of ['titles', 'episodes', 'posters', 'home', 'shelves', 'rank']) mkdirSync(join(data, d), { recursive: true })
  mkdirSync(join(site, 'src/lib'), { recursive: true })
  writeFileSync(join(site, 'src/lib/titleSlug.js'), 'export const titleSlug = (t, y) => `${t.toLowerCase()}-${y}`\n')
  const row = (title, year, type, play = 0) => [0, title, year, type, [], null, type ? 3 : null, '', 'US', '', play]
  writeFileSync(join(data, 'index.json'), JSON.stringify({ genres: [], rows: [row('Kept', 2001, 0), row('Gone', 2002, 0), row('Own', 1950, 0, 1), row('Later', 2026, 0), row('Show', 2010, 1), row('Fine', 2003, 0)] }))
  writeFileSync(join(data, 'credits.json'), '[]')
  writeFileSync(join(data, 'regions.json'), '[]')
  writeFileSync(join(data, 'posters/000.json'), '[]')
  writeFileSync(join(data, 'titles/000.json'), JSON.stringify({
    'kept-2001': { tconst: 'tt1', released: '2001-05-01' },
    'gone-2002': { tconst: 'tt2', released: '2002-05-01' },
    'own-1950': { tconst: 'tt3' },
    'later-2026': { tconst: 'tt4', released: '2099-01-01' },
    'show-2010': { tconst: 'tt5' },
    'fine-2003': { tconst: 'tt6' },
  }))
  writeFileSync(join(data, 'episodes/000.json'), JSON.stringify({ 'show-2010': [[1, [[1, 'A', 2010, 0, 0]]]] }))
  const availability = join(dir, 'availability.json')
  saveState(availability, {
    version: 1,
    titles: {
      'kept-2001': { ok: true, at: 'x' },
      'gone-2002': { ok: false, at: 'x' },
      'own-1950': { ok: false, at: 'x' },
      'later-2026': { ok: false, at: 'x' },
      'show-2010': { ok: false, at: 'x' },
      'not-in-catalogue': { ok: false, at: 'x' },
    },
    runs: [],
  })
  const out = join(dir, 'out')
  const build = () =>
    execFileSync(process.execPath, ['--no-warnings', join(import.meta.dirname, '../../tool/build-db.mjs'), site, out, join(dir, 'no-segments.json')], {
      env: { ...process.env, WATCHER_AVAILABILITY: availability, WATCHER_HAND_NAMES: join(dir, 'none.json'), CATALOGUE_PEOPLE: join(dir, 'none.gz'), CATALOGUE_FIRST_SEEN: join(dir, 'first-seen.json') },
      encoding: 'utf8',
    })
  const page = () => {
    const db = new DatabaseSync(join(out, 'watcher.db'), { readOnly: true })
    const value = JSON.parse(db.prepare("SELECT page FROM pages WHERE key = 'unplayable'").get().page)
    const version = db.prepare("SELECT value FROM meta WHERE key = 'version'").get().value
    const format = db.prepare("SELECT value FROM meta WHERE key = 'format'").get().value
    db.close()
    return { value, version, format }
  }
  assert.match(build(), /No source: 2 titles marked/)
  const first = page()
  assert.deepEqual(first.value, [1, 4], 'Gone and Show, by their places in titles')
  assert.equal(first.format, '2', 'no change of format')
  assert.ok(gunzipSync(readFileSync(join(out, 'watcher.db.gz'))).length > 0)
  // A damaged file: its newest backup is read instead.
  saveState(availability, { version: 1, titles: { 'fine-2003': { ok: false, at: 'y' } }, runs: [] }, new Date('2026-12-09T00:00:00Z'))
  saveState(availability, { version: 1, titles: { 'fine-2003': { ok: false, at: 'y' } }, runs: [] }, new Date('2026-12-10T00:00:00Z'))
  writeFileSync(availability, 'damaged')
  build()
  assert.deepEqual(page().value, [5])
  // No file: nothing marked, and the page is there, empty.
  for (const n of readdirSync(dir)) if (n.startsWith('availability')) rmSync(join(dir, n))
  assert.match(build(), /No source check file/)
  assert.deepEqual(page().value, [])
})

const p2p = (key, host) => ({ ...addon(key, host), manifest: { ...manifest(key), behaviorHints: { p2p: true } } })

test('an add-on that serves torrents nobody approved or trusts isn\'t asked, and still lets a title be "no source"', async () => {
  service([p2p('tor', 'tor.example'), addon('web', 'web.example')])
  catalogue([{ slug: 'film', imdb: 'tt01', released: '2001-01-01' }, { slug: 'empty', imdb: 'tt02', released: '2001-01-01' }])
  const { net, asked } = addonHost((host, id) => (id === 'tt01' ? [FILE] : []))
  const lines = []
  assert.equal(await runCheck(env(), { net, now: () => NOW, log: (l) => lines.push(l) }), 0)
  assert.deepEqual(asked.sort(), ['web.example tt01', 'web.example tt02'])
  assert.equal(state().titles.film.ok, true)
  assert.equal(state().titles.empty.ok, false, 'the skipped add-on could give no source, so the title has none')
  const tor = state().runs.at(-1).addons.find((a) => a.key === 'tor')
  assert.equal(tor.rank, null)
  assert.match(tor.skipped, /trusts it with none and has approved none/)
  assert.equal(tor.skips, 1, 'only where its turn came: after web had nothing')
  assert.ok(lines.some((l) => /Not asked: tor \(serves torrents/.test(l)))
  assert.ok(lines.some((l) => /^ {2}tor \(not asked\): 0 asks, .* skipped: serves torrents.*\(1 asks saved\)/.test(l)))

  // Trusted with torrents, or with a torrent approved anywhere: it can give a source, so it's asked.
  const { db } = openDb(join(dir, 'watcher-server.db'), () => NOW)
  db.prepare("INSERT INTO trusted_addons (addon_key, licence, trusted_at) VALUES ('tor', 'CC', 0)").run()
  db.close()
  const second = addonHost(() => [])
  await runCheck(env(), { net: second.net, now: () => NOW, log: quiet })
  assert.ok(second.asked.includes('tor.example tt02'))
  const again = openDb(join(dir, 'watcher-server.db'), () => NOW).db
  again.exec('DELETE FROM trusted_addons')
  again.prepare("INSERT INTO torrents (hash, name, addon, seen, first_at, last_at, decision, licence) VALUES (?, 'x', 'other', 1, 0, 0, 'approved', 'CC')").run('b'.repeat(40))
  again.close()
  const third = addonHost(() => [])
  await runCheck(env(), { net: third.net, now: () => NOW, log: quiet })
  assert.ok(third.asked.includes('tor.example tt02'))
})

test('an add-on with no source in N answers, and none last run, isn\'t asked again this run; one that had some is', async () => {
  service([addon('links', 'links.example'), addon('web', 'web.example')])
  catalogue(Array.from({ length: 30 }, (_, i) => ({ slug: `t${i}`, imdb: `tt${100 + i}`, released: '2001-01-01' })))
  const { net, asked } = addonHost((host, id) => (host === 'links.example' ? [LINK] : Number(id.slice(2)) % 2 ? [] : [FILE]))
  const lines = []
  assert.equal(await runCheck(env({ AVAILABILITY_DEAD_AFTER: '5', AVAILABILITY_PER_HOST: '1' }), { net, now: () => NOW, log: (l) => lines.push(l) }), 0)
  const links = asked.filter((a) => a.startsWith('links.example')).length
  assert.ok(links >= 5 && links <= 6, `asked ${links} times`)
  const run = state().runs.at(-1)
  const counted = run.addons.find((a) => a.key === 'links')
  assert.match(counted.skipped, /no source in \d answers, nor last run/)
  assert.equal(counted.asked + counted.skips, 30)
  assert.ok(lines.some((l) => /links: no source in \d answers, nor last run; not asked again this run/.test(l)))
  // Titles the other add-on had nothing for are "no source", not unknown.
  assert.deepEqual([run.playable, run.none, run.unknown], [15, 15, 0])
  assert.equal(state().titles.t1.ok, false)

  // The next run: it found nothing last time, so it goes last, and still stops after 5. An add-on
  // that found a source last time is asked on, however many answers come back empty.
  const next = addonHost((host, id) => (host === 'links.example' ? [LINK] : Number(id.slice(2)) % 2 ? [] : [FILE]))
  await runCheck(env({ AVAILABILITY_DEAD_AFTER: '5', AVAILABILITY_PER_HOST: '1' }), { net: next.net, now: () => NOW, log: quiet })
  const second = state().runs.at(-1).addons
  assert.deepEqual(second.map((a) => [a.key, a.rank]), [['web', 0], ['links', 1]])
  assert.equal(second.find((a) => a.key === 'web').skipped, null)
  assert.equal(next.asked.filter((a) => a.startsWith('web.example')).length, 30)
})

test('add-ons are asked the likeliest first, by their share with a source last run; new ones before those with none', () => {
  const a = (key) => addon(key, `${key}.example`)
  const runs = [
    { addons: [{ key: 'gone', answered: 100, cached: 0, playable: 100 }, { key: 'low', answered: 100, cached: 0, playable: 99 }] },
    {
      addons: [
        { key: 'low', answered: 90, cached: 10, playable: 10 },
        { key: 'high', answered: 50, cached: 0, playable: 40 },
        { key: 'none', answered: 300, cached: 0, playable: 0 },
        { key: 'few', answered: 5, cached: 0, playable: 5 },
      ],
    },
  ]
  const order = askingOrder([a('none'), a('new'), a('low'), a('few'), a('high'), p2p('tor', 'tor.example')], runs, { trustOf: () => null, anyApproved: () => false })
  assert.deepEqual(order.map((o) => [o.addon.key, o.rank]), [['high', 0], ['low', 1], ['new', 2], ['few', 3], ['none', 4], ['tor', null]])
  assert.equal(order.find((o) => o.addon.key === 'low').rate, 0.1, 'the latest run with enough answers counts')
  assert.equal(order.find((o) => o.addon.key === 'few').found, true)
  // No history: the admin's order.
  assert.deepEqual(askingOrder([a('x'), a('y'), a('z')], [], null).map((o) => o.addon.key), ['x', 'y', 'z'])
})

test('a run asks in the order the last run’s shares give, and an error still leaves a title unknown', async () => {
  service([addon('one', 'one.example'), addon('two', 'two.example'), addon('three', 'three.example')])
  catalogue([{ slug: 'film', imdb: 'tt01', released: '2001-01-01' }, { slug: 'broken', imdb: 'tt02', released: '2001-01-01' }])
  saveState(join(dir, 'availability.json'), {
    version: 1,
    titles: {},
    runs: [{ addons: [{ key: 'one', answered: 100, cached: 0, playable: 5 }, { key: 'two', answered: 100, cached: 0, playable: 90 }, { key: 'three', answered: 100, cached: 0, playable: 0 }] }],
  })
  const { net, asked } = addonHost((host, id) => {
    if (id === 'tt01') return host === 'one.example' ? [FILE] : []
    return host === 'one.example' ? new Response('down', { status: 500 }) : []
  })
  const lines = []
  assert.equal(await runCheck(env(), { net, now: () => NOW, log: (l) => lines.push(l) }), 0)
  assert.deepEqual(asked.filter((a) => a.endsWith(' tt01')), ['two.example tt01', 'one.example tt01'])
  assert.deepEqual(asked.filter((a) => a.endsWith(' tt02')), ['two.example tt02', 'one.example tt02', 'three.example tt02'])
  assert.equal(state().titles.film.ok, true)
  assert.equal(state().titles.broken, undefined, 'one add-on that could have a source failed: unknown')
  assert.ok(lines.some((l) => l === '  Asked in turn (share of answers with a source last run): two 90%, one 5%, three 0%'))
  assert.ok(lines.some((l) => /^ {2}one \(turn 2\): 2 asks, 2 requests, 1 answers \(1 with a source\), 0 from the cache, 1 errors/.test(l)))
})

test('the guard holds an add-on’s share against last run only when it was asked no later in turn', () => {
  const settings = settingsFrom({})
  const types = new Map(Array.from({ length: 100 }, (_, i) => [`t${i}`, 'movie']))
  const results = new Map(Array.from({ length: 100 }, (_, i) => [`t${i}`, i % 2 ? 'ok' : 'none']))
  const before = { addons: [{ key: 'one', name: 'One', rank: 0, answered: 100, cached: 0, playable: 80 }] }
  const now = (rank, more = {}) => ({ results, addons: [{ key: 'one', name: 'One', rank, asked: 100, cached: 0, answered: 100, playable: 10, errors: 0, ...more }] })
  assert.match(guard(now(0), before, {}, types, settings)[0], /10% of its answers, against 80%/)
  assert.deepEqual(guard(now(2), before, {}, types, settings), [], 'asked later: it gets the harder titles')
  assert.deepEqual(guard(now(null, { asked: 0, answered: 0, playable: 0 }), before, {}, types, settings), [], 'not asked: nothing to judge')
  // A run from before turns were kept: its list's order.
  const old = { addons: [{ key: 'zero', answered: 100, cached: 0, playable: 0 }, { key: 'one', name: 'One', answered: 100, cached: 0, playable: 80 }] }
  assert.match(guard(now(1), old, {}, types, settings)[0], /against 80%/)
  assert.deepEqual(guard(now(2), old, {}, types, settings), [])
})
