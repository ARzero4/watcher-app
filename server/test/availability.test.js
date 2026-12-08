// The daily source check (src/availability.js) and the catalogue's `unplayable` page
// (tool/build-db.mjs). Add-ons are faked by the `net` the add-on code takes, which never connects.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, utimesSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { beforeEach, test } from 'node:test'
import { deflateSync, gzipSync, gunzipSync } from 'node:zlib'

import { askingOrder, checkTitles, guard, hostLimiter, inOrder, merge, offersSource, readState, runCheck, runGoing, saveState, settingsFrom, spreader, writeResults } from '../src/availability.js'
import { askStreams } from '../src/addons.js'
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
  // Most tests keep to a frozen clock; the gap between requests has tests of its own.
  AVAILABILITY_GAP_MS: '0',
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

test('a film or series has a source when an add-on offers any stream; a link out is not one, and errors never mean "no source"', async () => {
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
  assert.equal(ok('torrent-only'), true, 'any stream offered counts, a torrent nobody approved too (the owner’s rule)')
  assert.equal(ok('link-only'), false, 'a link to open elsewhere is not a copy to play')
  assert.equal(ok('broken'), undefined, 'an add-on error leaves it unknown, so it stays shown')
  assert.equal(ok('second-addon'), true)
  assert.equal(ok('busy-then-fine'), true)
  assert.equal(ok('show'), true)
  assert.equal(ok('show-none'), false)
  for (const slug of ['coming', 'undated-this-year', 'own', 'show-coming']) assert.equal(titles[slug], undefined, slug)
  // Not released: never asked. A series: each aired season's first episode, until one has a copy;
  // each id asked of the title's own add-on first, and of the other only when it had nothing.
  assert.ok(!asked.some((a) => /tt08|tt09|tt10|tt21/.test(a)))
  const of = (id) => asked.filter((a) => a.endsWith(` ${id}`)).sort()
  assert.deepEqual(of('tt20:1:1'), ['one.example tt20:1:1', 'two.example tt20:1:1'])
  assert.equal(of('tt20:2:1').length, 1, 'found by the first asked')
  assert.deepEqual([...of('tt22:1:1'), ...of('tt22:2:1')], ['one.example tt22:1:1', 'two.example tt22:1:1', 'one.example tt22:2:1', 'two.example tt22:2:1'])
  // The first add-on answering with a copy ends the asking: the other isn't asked about tt01.
  assert.equal(of('tt01').length, 1)
  const run = runs.at(-1)
  assert.equal(run.held, false)
  assert.equal(run.titles, 9)
  assert.deepEqual(run.skipped, { unreleased: 3, own: 1, noId: 0, unreadable: 0 })
  assert.deepEqual([run.playable, run.none, run.unknown, run.left], [5, 3, 1, 0])
  const one = run.addons.find((a) => a.key === 'one')
  assert.equal(run.addons.reduce((n, a) => n + a.busy, 0), 1)
  assert.equal(one.errors, 1)
  // The titles were spread: each add-on was given some to ask first.
  assert.ok(run.addons.every((a) => a.given > 0), JSON.stringify(run.addons.map((a) => [a.key, a.given])))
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

test('an add-on that serves torrents is asked like any other, and its torrents count, approved or not', async () => {
  service([p2p('tor', 'tor.example'), addon('web', 'web.example')])
  catalogue([{ slug: 'film', imdb: 'tt01', released: '2001-01-01' }, { slug: 'magnet', imdb: 'tt02', released: '2001-01-01' }, { slug: 'empty', imdb: 'tt03', released: '2001-01-01' }])
  const { net, asked } = addonHost((host, id) => (id === 'tt01' && host === 'web.example' ? [FILE] : id === 'tt02' && host === 'tor.example' ? [TORRENT] : id === 'tt03' ? [LINK, { title: 'nothing to play' }] : []))
  assert.equal(await runCheck(env(), { net, now: () => NOW, log: quiet }), 0)
  assert.ok(asked.some((a) => a.startsWith('tor.example')))
  assert.equal(state().titles.film.ok, true)
  assert.equal(state().titles.magnet.ok, true, 'nobody approved it, and it counts')
  assert.equal(state().titles.empty.ok, false, 'a link out, or an entry with nothing to play, is no source')
  assert.equal(state().runs.at(-1).addons.find((a) => a.key === 'tor').skipped, null)
})

test('any stream offered counts, whatever Watcher would make of it; only links out don\'t', () => {
  for (const s of [{ url: 'http://insecure.example/a.mkv' }, { url: 'https://h.example/a.m3u8', behaviorHints: { proxyHeaders: { request: { Referer: 'x' } } } }, { infoHash: 'C'.repeat(40) }, { url: 'https://10.0.0.1/private.mp4' }, { nzbUrl: 'https://n.example/a.nzb' }, { rarUrls: [{ url: 'x' }] }])
    assert.equal(offersSource([LINK, s]), true, JSON.stringify(s))
  for (const s of [LINK, { ytId: 'dQw4w9WgXcQ' }, { title: 'only a name' }, { infoHash: 'short' }, { url: '' }, null])
    assert.equal(offersSource([s]), false, JSON.stringify(s))
  assert.equal(offersSource(null), false)
})

test('an add-on with no source in N answers, and none last run, isn\'t asked again this run; one that had some is', async () => {
  service([addon('links', 'links.example'), addon('web', 'web.example')])
  catalogue(Array.from({ length: 30 }, (_, i) => ({ slug: `t${i}`, imdb: `tt${100 + i}`, released: '2001-01-01' })))
  const { net, asked } = addonHost((host, id) => (host === 'links.example' ? [LINK] : Number(id.slice(2)) % 2 ? [] : [FILE]))
  const lines = []
  assert.equal(await runCheck(env({ AVAILABILITY_DEAD_AFTER: '5', AVAILABILITY_PER_HOST: '1' }), { net, now: () => NOW, log: (l) => lines.push(l) }), 0)
  // A few asked at once may already be waiting for it when it's found dead.
  const links = asked.filter((a) => a.startsWith('links.example')).length
  assert.ok(links >= 5 && links <= 12, `asked ${links} times`)
  const run = state().runs.at(-1)
  const counted = run.addons.find((a) => a.key === 'links')
  assert.match(counted.skipped, /no source in \d+ answers, nor last run/)
  assert.ok(lines.some((l) => /links: no source in \d+ answers, nor last run; not asked again this run/.test(l)))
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
  // It found nothing last run, so it's given no titles of its own to ask first.
  assert.equal(second.find((a) => a.key === 'links').given, 0)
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
  const order = askingOrder([a('none'), a('new'), a('low'), a('few'), a('high'), p2p('tor', 'tor.example')], runs)
  assert.deepEqual(order.map((o) => [o.addon.key, o.rank]), [['high', 0], ['low', 1], ['new', 2], ['few', 3], ['tor', 4], ['none', 5]])
  assert.equal(order.find((o) => o.addon.key === 'low').rate, 0.1, 'the latest run with enough answers counts')
  assert.equal(order.find((o) => o.addon.key === 'few').found, true)
  // No history: the admin's order.
  assert.deepEqual(askingOrder([a('x'), a('y'), a('z')], []).map((o) => o.addon.key), ['x', 'y', 'z'])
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

// ---- nothing waits for ever (the run of 2026-12-09 stalled behind a host that kept answering
// busy) ----

// A clock of its own: sleep(ms, signal) waits on it, and run() moves it on to the next timer each
// time everything else has settled, so hours pass in moments. `every` is the minute's timer.
function virtualTime(start = NOW) {
  let t = start
  let timers = []
  const now = () => t
  const sleep = (ms, signal) =>
    new Promise((resolve) => {
      if (signal?.aborted) return resolve()
      const timer = { at: t + Math.max(0, ms), resolve }
      timers.push(timer)
      signal?.addEventListener('abort', () => {
        timers = timers.filter((x) => x !== timer)
        resolve()
      }, { once: true })
    })
  const every = (fn, ms) => {
    let on = true
    ;(async () => {
      while (on) {
        await sleep(ms)
        if (on) fn()
      }
    })()
    return () => (on = false)
  }
  // The promise's value, and how long it took on this clock; or { settled: false } once `most`
  // has passed with it still waiting, or nothing is left that could move it on.
  async function run(promise, most = 24 * 60 * 60 * 1000) {
    let settled = false
    let value
    let error
    promise.then((v) => ((settled = true), (value = v)), (e) => ((settled = true), (error = e)))
    for (;;) {
      await new Promise(setImmediate)
      if (settled) break
      timers.sort((a, b) => a.at - b.at)
      const next = timers.shift()
      if (!next || next.at - start > most) return { settled: false, took: t - start, stuck: !next }
      t = next.at
      next.resolve()
    }
    if (error) throw error
    return { settled: true, value, took: t - start }
  }
  return { now, sleep, every, run }
}

const SETTINGS = settingsFrom({ AVAILABILITY_DEAD_AFTER: '0', AVAILABILITY_GAP_MS: '0' })
const films = (n) => Array.from({ length: n }, (_, i) => ({ slug: `t${i}`, at: i, type: 'movie', ids: [`tt${1000 + i}`] }))
const MIN = 60 * 1000

test('a host that keeps answering busy, Retry-After an hour, is benched: titles that need it end unknown, not stuck', async () => {
  const clock = virtualTime()
  const lines = []
  // The likeliest first (a), then the one that refuses (b), then one with nothing (c).
  const history = [{ addons: [{ key: 'a', answered: 100, playable: 50 }, { key: 'b', answered: 100, playable: 10 }, { key: 'c', answered: 100, playable: 0 }] }]
  const asked = { a: 0, b: 0, c: 0 }
  const ask = async (a, type, id) => {
    asked[a.key]++
    await clock.sleep(a.key === 'a' ? 5000 : 1000)
    if (a.key === 'a') return { streams: Number(id.slice(2)) % 2 ? [FILE] : [] }
    if (a.key === 'b') return { busy: true, retryAfter: 3600 }
    return { streams: [] }
  }
  const found = clock.run(
    checkTitles(films(1000), {
      addons: [addon('a', 'a.example'), addon('b', 'b.example'), addon('c', 'c.example')],
      history, settings: { ...SETTINGS, perHost: 6 }, now: clock.now, sleep: clock.sleep, every: clock.every, log: (l) => lines.push(l),
      deadline: NOW + 6 * 60 * MIN, ask,
    }),
    6 * 60 * MIN
  )
  const { settled, value, took } = await found
  assert.ok(settled, 'it finishes')
  // Each pause at most 120 s (not the hour asked), and no title waits past its id's 90 s for it.
  assert.ok(took < 20 * MIN, `took ${took / MIN} min`)
  assert.equal(value.ok, 500)
  assert.equal(value.unknown, 500, 'every title the refusing host was needed for is unknown, never "none"')
  assert.equal(value.none, 0)
  assert.equal(value.left, 0)
  const b = value.addons.find((x) => x.key === 'b')
  assert.match(b.benched, /answered busy 6 times in a row/)
  assert.ok(asked.b < 60, `${asked.b} requests to the benched host`)
  assert.ok(b.benchSkips + b.asked >= 500)
  assert.ok(b.benchSkips > 0)
  assert.ok(lines.some((l) => /b\.example: answered busy 6 times in a row; not asked again/.test(l)))
})

test('a request that never settles is given up at the hard limit and its slot comes back', async () => {
  const clock = virtualTime()
  const limiter = hostLimiter(1, { now: clock.now, sleep: clock.sleep })
  let calls = 0
  const cut = []
  // The first two requests hang for ever, whatever they're told.
  const ask = async (a, type, id, net, now, signal) => {
    if (++calls <= 2) {
      signal.addEventListener('abort', () => cut.push(id))
      return new Promise(() => {})
    }
    await clock.sleep(500)
    return { streams: [FILE] }
  }
  const { settled, value, took } = await clock.run(
    checkTitles(films(10), { addons: [addon('h', 'h.example')], settings: { ...SETTINGS, perHost: 1 }, now: clock.now, sleep: clock.sleep, every: clock.every, deadline: NOW + 60 * MIN, ask, limiter })
  )
  assert.ok(settled)
  // The two given up on are tried again at the end, and answer then.
  assert.equal(value.unknown, 0)
  assert.equal(value.ok, 10)
  assert.ok(took <= 2 * 30 * 1000 + 10 * 500, `took ${took / 1000} s`)
  assert.equal(limiter.state('h.example').busy, 0, 'no slot held')
  assert.equal(cut.length, 2, 'the hung requests were told to stop')
})

test('a hanging or broken add-on host, at the network level, never holds a title past the hard limit', async () => {
  const hang = () => new Promise(() => {})
  const json = (body, init = {}) => new Response(JSON.stringify(body), { headers: { 'content-type': 'application/json' }, ...init })
  // Each: a fake network (it ignores the abort, as a socket that's wedged would), the result, and
  // the longest it may take on the clock: one that runs out of time is tried once more at the end.
  const cases = {
    'connects, never answers': { fetch: hang, result: 'unknown', most: 60 * 1000 },
    'answers, then the body stops': {
      fetch: async () => new Response(new ReadableStream({ start: (c) => c.enqueue(new TextEncoder().encode('{"streams":[')), pull: hang })),
      result: 'unknown',
      most: 60 * 1000,
    },
    'a body that drips for ever': (clock) => ({
      fetch: async () => new Response(new ReadableStream({ async pull(c) { await clock.sleep(1000); c.enqueue(new TextEncoder().encode(' ')) } })),
      result: 'unknown',
      most: 62 * 1000,
    }),
    'DNS never answers': { lookup: hang, fetch: async () => json({ streams: [FILE] }), result: 'unknown', most: 60 * 1000 },
    'DNS fails': { lookup: async () => { throw Object.assign(new Error('getaddrinfo ENOTFOUND'), { code: 'ENOTFOUND' }) }, fetch: async () => json({ streams: [FILE] }), result: 'unknown', most: 0 },
    'connection reset': { fetch: async () => { throw Object.assign(new Error('read ECONNRESET'), { code: 'ECONNRESET' }) }, result: 'unknown', most: 0 },
    'redirects to itself': { fetch: async (href) => new Response(null, { status: 302, headers: { location: href } }), result: 'unknown', most: 0 },
    'redirects somewhere that hangs': { fetch: async (href) => (href.includes('/stream/') ? new Response(null, { status: 302, headers: { location: 'https://h.example/elsewhere' } }) : hang()), result: 'unknown', most: 60 * 1000 },
    '429 with Retry-After an hour, then fine': (clock) => {
      let n = 0
      return { fetch: async () => (n++ ? json({ streams: [FILE] }) : new Response('slow down', { status: 429, headers: { 'retry-after': '3600' } })), result: 'unknown', most: 0 }
    },
    '429 with Retry-After a minute, then fine': (clock) => {
      let n = 0
      return { fetch: async () => (n++ ? json({ streams: [FILE] }) : new Response('slow down', { status: 429, headers: { 'retry-after': '60' } })), result: 'ok', least: 60 * 1000, most: 60 * 1000 }
    },
  }
  for (const [name, make] of Object.entries(cases)) {
    const clock = virtualTime()
    const c = typeof make === 'function' ? make(clock) : make
    const net = { lookup: c.lookup ?? PUBLIC, fetch: c.fetch }
    const { settled, value, took } = await clock.run(
      checkTitles(films(1), { addons: [addon('h', 'h.example')], net, settings: SETTINGS, now: clock.now, sleep: clock.sleep, every: clock.every, deadline: NOW + 60 * MIN, ask: askStreams })
    )
    assert.ok(settled, name)
    assert.equal(value.results.get('t0'), c.result, name)
    assert.ok(took <= c.most && took >= (c.least ?? 0), `${name}: took ${took / 1000} s`)
  }
})

test('a host\'s share halves on busy answers but never below one, and comes back', async () => {
  const clock = virtualTime()
  const limiter = hostLimiter(6, { now: clock.now, sleep: clock.sleep })
  for (let i = 0; i < 5; i++) limiter.release(await limiter.acquire('h'), true)
  assert.equal(limiter.state('h').limit, 1)
  // Released twice: given back once.
  const slot = await limiter.acquire('h')
  limiter.release(slot, false)
  limiter.release(slot, false)
  assert.equal(limiter.state('h').busy, 0)
  // A wait for a slot ends by its time, or its signal, and leaves nothing behind.
  const held = await limiter.acquire('h')
  const late = limiter.acquire('h', { by: clock.now() + 5000 })
  const stop = new AbortController()
  const stopped = limiter.acquire('h', { signal: stop.signal })
  stop.abort()
  assert.equal((await clock.run(late)).value, null)
  assert.equal(await stopped, null)
  assert.equal(limiter.state('h').waiting, 0)
  limiter.release(held, false)
  // Good answers a minute apart bring it back to six.
  for (let i = 0; i < 6; i++) {
    await clock.run(clock.sleep(61 * 1000))
    limiter.release(await limiter.acquire('h'), false)
  }
  assert.equal(limiter.state('h').limit, 6)
})

test('one slow title can\'t hold the check up: an id has 90 s, a title 8 minutes, then it\'s unknown', async () => {
  const clock = virtualTime()
  const show = { slug: 'long-show', at: 0, type: 'series', ids: Array.from({ length: 20 }, (_, i) => `tt500:${i + 1}:1`) }
  // Five add-ons on five hosts, each 25 s an answer for the show, with nothing in it.
  const addons = ['p', 'q', 'r', 's', 'u'].map((k) => addon(k, `${k}.example`))
  const ask = async (a, type, id) => {
    if (type === 'series') {
      await clock.sleep(25 * 1000)
      return { streams: [] }
    }
    await clock.sleep(1000)
    return { streams: [FILE] }
  }
  const asked = []
  const { settled, value, took } = await clock.run(
    checkTitles([show, ...films(30)], { addons, settings: SETTINGS, now: clock.now, sleep: clock.sleep, every: clock.every, deadline: NOW + 60 * MIN, ask: (...a) => (asked.push(a[2]), ask(...a)) })
  )
  assert.ok(settled)
  assert.equal(value.results.get('long-show'), 'unknown')
  assert.equal(value.ok, 30, 'the films went on meanwhile')
  assert.ok(took <= 8 * MIN + 30 * 1000, `took ${took / MIN} min`)
  // Each season: four answers fit in its 90 s, not the fifth.
  assert.equal(asked.filter((id) => id === 'tt500:1:1').length, 4)
  assert.ok(new Set(asked.filter((id) => id.startsWith('tt500:'))).size < 20, 'not every season was reached')
})

test('every minute a line says what each host has in flight; with nothing finished in 10 minutes the check stops', async () => {
  const clock = virtualTime()
  const lines = []
  const { settled, value, took } = await clock.run(
    checkTitles(films(20), {
      addons: [addon('h', 'h.example')],
      settings: { ...SETTINGS, perHost: 2 },
      now: clock.now, sleep: clock.sleep, every: clock.every, log: (l) => lines.push(l),
      deadline: NOW + 60 * MIN,
      // As if something below ignored every limit it was given.
      limits: { requestMs: Infinity, idMs: Infinity, titleMs: Infinity },
      ask: () => new Promise(() => {}),
    })
  )
  assert.ok(settled, 'it stops')
  assert.equal(took, 10 * MIN)
  assert.equal(value.stalled, true)
  assert.equal(value.unknown, 4, 'those in hand (two a slot, so a host is never left idle)')
  assert.equal(value.left, 16)
  assert.ok(lines.includes('  in flight: h.example 2/2 every 0.00 s (2 waiting); last title finished 60 s ago'), lines.join('\n'))
  assert.ok(lines.some((l) => /WARNING: no title finished in 10 minutes; the check stops here/.test(l)))
})

test('a run says which host it benched, and marks nothing "no source" that needed it', async () => {
  service([addon('one', 'one.example'), addon('two', 'two.example')])
  catalogue(Array.from({ length: 4 }, (_, i) => ({ slug: `t${i}`, imdb: `tt${100 + i}`, released: '2001-01-01' })))
  const { net } = addonHost((host) => (host === 'two.example' ? new Response('busy', { status: 503, headers: { 'retry-after': '0' } }) : []))
  const lines = []
  assert.equal(await runCheck(env(), { net, now: () => NOW, log: (l) => lines.push(l) }), 0)
  const run = state().runs.at(-1)
  assert.equal(run.unknown, 4)
  assert.equal(run.none, 0)
  assert.deepEqual(state().titles, {})
  assert.ok(lines.some((l) => /two\.example: answered busy 6 times in a row; not asked again this run/.test(l)), lines.join('\n'))
  assert.ok(lines.some((l) => /benched: answered busy 6 times in a row \(\d+ asks not made, unknown\)/.test(l)))
})

test('a check in another container holds its lock while it keeps it fresh; one left behind is taken over', async () => {
  service([addon('one', 'one.example')])
  catalogue([{ slug: 'web', imdb: 'tt01', released: '2001-01-01' }])
  const { net } = addonHost(() => [FILE])
  const path = join(dir, 'availability.json')
  const lock = `${path}.lock`
  // Its process can't be looked for from here (another container's, by its host name): the
  // lock's time says whether it's still going.
  writeFileSync(lock, `1 2026-12-08T03:00:00.000Z another-container abc\n`)
  assert.equal(runGoing(path), true)
  const lines = []
  assert.equal(await runCheck(env(), { net, now: () => NOW, log: (l) => lines.push(l) }), 75)
  assert.match(lines[0], /Another source check is running/)
  // Untouched for six minutes (a run keeps it fresh each minute): left by one that died.
  const old = new Date(Date.now() - 6 * 60 * 1000)
  utimesSync(lock, old, old)
  assert.equal(runGoing(path), false)
  assert.equal(await runCheck(env(), { net, now: () => NOW, log: quiet }), 0)
  assert.equal(state().titles.web.ok, true)
  assert.ok(!existsSync(lock), 'its own lock goes with the run')
  assert.deepEqual(readdirSync(dir).filter((n) => n.includes('.stale-')), [], 'nothing left from the takeover')
})

test('a write lock whose process is gone is taken over at once; a writer lets go of its own lock only', async () => {
  const path = join(dir, 'availability.json')
  saveState(path, { version: 1, titles: {}, runs: [] })
  // This container (the lock says no other), a process that isn't there.
  writeFileSync(`${path}.write-lock`, '999999999 2026-12-08T03:00:00.000Z\n')
  let waited = 0
  await writeResults(path, (cur) => ({ ...cur, titles: { a: { ok: true, at: 'x' } } }), { sleep: async () => void waited++ })
  assert.equal(waited, 0)
  assert.ok(!existsSync(`${path}.write-lock`))
  // While writing, someone else's lock replaces this writer's (taken over as stale): the writer
  // leaves it in place when done.
  await writeResults(path, (cur) => {
    writeFileSync(`${path}.write-lock`, 'someone else\n')
    return cur
  })
  assert.equal(readFileSync(`${path}.write-lock`, 'utf8'), 'someone else\n')
})

test('a title no add-on was asked about is unknown: every one skipped, or none serving its kind', async () => {
  const series = { ...addon('s', 's.example'), manifest: { ...manifest('s'), types: ['series'] } }
  const { net } = addonHost(() => [])
  const film = { slug: 'f', at: 0, type: 'movie', ids: ['tt01'] }
  const show = { slug: 's', at: 1, type: 'series', ids: ['tt02:1:1'] }
  const found = await checkTitles([film, show], { addons: [series], net, settings: SETTINGS, now: () => NOW, deadline: NOW + 60 * 60 * 1000 })
  assert.equal(found.results.get('f'), 'unknown')
  assert.equal(found.results.get('s'), 'none')
  // Each skipped (found dead earlier, say): nothing known either.
  const skipped = await checkTitles([show], { addons: [series], net, settings: SETTINGS, now: () => NOW, deadline: NOW + 60 * 60 * 1000, skip: new Map([['s', 'dead']]) })
  assert.equal(skipped.results.get('s'), 'unknown')
})

test('requests to a host start at least the gap apart; a 429 doubles it for good, up to 10 s; viewers come first', async () => {
  const clock = virtualTime()
  const limiter = hostLimiter(2, { now: clock.now, sleep: clock.sleep, gap: 750 })
  const starts = []
  const take = async () => {
    const slot = await limiter.acquire('h')
    starts.push(clock.now() - NOW)
    return slot
  }
  // Two in flight at most, and never two started within 750 ms.
  await clock.run((async () => {
    for (let i = 0; i < 4; i++) limiter.release(await take(), false)
  })())
  assert.deepEqual(starts, [0, 750, 1500, 2250])
  assert.equal(limiter.state('h').gap, 750)
  // A busy answer: the gap doubles; requests sent together and answered busy together double it once.
  const a = (await clock.run(take())).value
  const b = (await clock.run(take())).value
  limiter.release(a, true)
  limiter.release(b, true)
  assert.equal(limiter.state('h').gap, 1500)
  // Good answers don't bring it down; each later round of busy answers doubles it, up to 10 s.
  for (let i = 0; i < 5; i++) {
    limiter.release((await clock.run(take())).value, false)
    limiter.release((await clock.run(take())).value, true)
  }
  assert.equal(limiter.state('h').gap, 10000)
  // A viewer's ask of the host just now: the check waits until three seconds after it.
  const viewer = virtualTime()
  let asked = viewer.now() - 1000
  const polite = hostLimiter(2, { now: viewer.now, sleep: viewer.sleep, gap: 0, users: (host) => (host === 'h' ? asked : null) })
  const waited = async (host) => {
    const from = viewer.now()
    await viewer.run(polite.acquire(host))
    return viewer.now() - from
  }
  assert.equal(await waited('h'), 2000)
  assert.equal(await waited('other'), 0, 'other hosts aren’t held')
  // One from the future (another clock), or long ago, doesn't count.
  asked = viewer.now() + 60 * 60 * 1000
  assert.equal(await waited('h'), 0)
})

test('titles are spread over the add-ons by last run’s share, each asking its own first and the others only when it has nothing', async () => {
  const clock = virtualTime()
  const keys = ['a', 'b', 'c', 'd', 'e', 'f']
  const addons = [...keys.map((k) => addon(k, `${k}.example`)), addon('dud', 'dud.example')]
  // Last run: a found a source in 80% of its first answers, the rest in 40%; dud in none.
  const history = [{ addons: [...keys.map((k) => ({ key: k, answered: 100, playable: k === 'a' ? 80 : 40, firstAnswers: 100, firstPlayable: k === 'a' ? 80 : 40 })), { key: 'dud', answered: 100, playable: 0 }] }]
  const firsts = []
  const seen = new Set()
  const ask = async (a, type, id) => {
    if (!seen.has(id)) firsts.push(a.key)
    seen.add(id)
    await clock.sleep(500)
    // Every third title has nothing on its own add-on, but has on another.
    const n = Number(id.slice(2))
    return { streams: n % 3 === 0 && firsts[n - 1000] === a.key ? [] : [FILE] }
  }
  const settings = settingsFrom({ AVAILABILITY_GAP_MS: '750', AVAILABILITY_PER_HOST: '2', AVAILABILITY_DEAD_AFTER: '0' })
  const { settled, value, took } = await clock.run(
    checkTitles(films(600), { addons, history, settings, now: clock.now, sleep: clock.sleep, every: clock.every, deadline: NOW + 6 * 60 * MIN, ask }),
    6 * 60 * MIN
  )
  assert.ok(settled)
  assert.equal(value.ok, 600)
  const given = Object.fromEntries(value.addons.map((x) => [x.key, x.given]))
  assert.equal(given.dud, 0, 'one that found nothing last run gets no titles of its own')
  assert.ok(Math.abs(given.a - 600 * 0.8 / 2.8) <= 1, 'shares by last run’s first answers')
  for (const k of keys.slice(1)) assert.ok(Math.abs(given[k] - 600 * 0.4 / 2.8) <= 1, k)
  assert.deepEqual(firsts.filter((k) => k === 'dud'), [])
  // Each host one request each 750 ms at most: the busiest (a, 171 titles plus its share of the
  // others' misses) sets the pace, far under the 600 x 0.75 s = 7.5 minutes of one host alone.
  assert.ok(took < 3.5 * MIN, `took ${took / MIN} min`)
  assert.ok(value.addons.every((x) => x.gap === 750))
})

test('spreading: no useful add-on, no titles of its own; one skipped meanwhile is passed over', () => {
  const order = askingOrder([addon('x', 'x.example'), addon('y', 'y.example')], [])
  let skipX = false
  const pick = spreader(order, (key) => key === 'x' && skipX)
  assert.deepEqual([pick(), pick(), pick(), pick()], ['x', 'y', 'x', 'y'])
  skipX = true
  assert.deepEqual([pick(), pick()], ['y', 'y'])
  assert.equal(spreader(askingOrder([addon('z', 'z.example')], [{ addons: [{ key: 'z', answered: 50, playable: 0 }] }]))(), null)
})

test('a raised gap eases back after good answers, never under the first', async () => {
  const clock = virtualTime()
  const limiter = hostLimiter(2, { now: clock.now, sleep: clock.sleep, gap: 750 })
  const take = async () => (await clock.run(limiter.acquire('h'))).value
  limiter.release(await take(), true)
  limiter.release(await take(), true)
  assert.equal(limiter.state('h').gap, 3000)
  for (let i = 0; i < 20; i++) limiter.release(await take(), false)
  assert.equal(limiter.state('h').gap, 1500)
  for (let i = 0; i < 40; i++) limiter.release(await take(), false)
  assert.equal(limiter.state('h').gap, 750)
})

test('a strict host at a 10 s gap doesn\u2019t hold the check up: its titles go to idle hosts, and those only it has are tried again at the end', async () => {
  const clock = virtualTime()
  const keys = ['hd', 'b', 'c', 'd', 'e', 'f']
  const addons = keys.map((k) => addon(k, `${k}.example`))
  // hd found the most last run, so it's given the most titles.
  const history = [{ addons: keys.map((k) => ({ key: k, answered: 100, playable: k === 'hd' ? 80 : 40, firstAnswers: 100, firstPlayable: k === 'hd' ? 80 : 40 })) }]
  const starts = Object.fromEntries(keys.map((k) => [k, []]))
  const flying = Object.fromEntries(keys.map((k) => [k, 0]))
  const most = Object.fromEntries(keys.map((k) => [k, 0]))
  let refusals = 0
  const ask = async (a, type, id) => {
    starts[a.key].push(clock.now())
    most[a.key] = Math.max(most[a.key], ++flying[a.key])
    try {
      if (a.key === 'hd') {
        // It refuses its first few, so its gap goes to 10 s; then it answers, slowly.
        if (refusals++ < 4) return { busy: true, retryAfter: 0 }
        await clock.sleep(2000)
        return { streams: [FILE] }
      }
      await clock.sleep(500)
      // Every tenth title only hd has.
      return { streams: Number(id.slice(2)) % 10 === 0 ? [] : [FILE] }
    } finally {
      flying[a.key]--
    }
  }
  const settings = settingsFrom({ AVAILABILITY_GAP_MS: '750', AVAILABILITY_PER_HOST: '2', AVAILABILITY_DEAD_AFTER: '0' })
  const done = []
  const { settled, value, took } = await clock.run(
    checkTitles(films(600), { addons, history, settings, now: clock.now, sleep: clock.sleep, every: clock.every, deadline: NOW + 60 * MIN, ask, onDone: () => done.push(clock.now()) }),
    60 * MIN
  )
  assert.ok(settled)
  assert.equal(value.ok, 600, 'those only hd has too, on their second go')
  assert.equal(value.unknown, 0)
  // Never more than 2 in flight to a host, nor two started less than 750 ms apart.
  for (const k of keys) {
    assert.ok(most[k] <= 2, `${k}: ${most[k]} at once`)
    const gaps = starts[k].slice(1).map((t, i) => t - starts[k][i])
    assert.ok(gaps.every((g) => g >= 750), `${k}: ${Math.min(...gaps)} ms apart`)
  }
  // The 540 the other hosts have go at well over 3 a second, while hd is held to 10 s apart.
  const stolen = value.addons.find((x) => x.key === 'hd')
  assert.ok(stolen.deferred > 0)
  assert.ok(value.addons.reduce((n, x) => n + x.stolen, 0) > 100)
  const firstGo = done[539] - NOW
  assert.ok(540 / (firstGo / 1000) >= 3, `${(540 / (firstGo / 1000)).toFixed(2)} titles a second`)
  assert.ok(took < 30 * MIN, `took ${took / MIN} min`)
  if (process.env.SHOW_RATE) console.log(`RATE ${(540 / (firstGo / 1000)).toFixed(2)}/s first go, all 600 in ${(took / 1000).toFixed(0)} s`)
})
