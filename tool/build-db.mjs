// Builds the app's catalogue, watcher.db, from Watcher's own public/data. Shelves point at
// titles by their index position, so each title is stored once.
//   node tool/build-db.mjs <path to Watcher> <output folder> [skip times cache]
// The skip times (intros, recaps, end credits) come from tool/build-segments.mjs's cache.
import { createHash } from 'node:crypto'
import { createReadStream, createWriteStream, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pipeline } from 'node:stream/promises'
import { pathToFileURL } from 'node:url'
import { createGzip } from 'node:zlib'

const [site, out, segmentsFile = join(import.meta.dirname, 'cache', 'segments.json')] = process.argv.slice(2)
const data = join(site, 'public/data')
const { titleSlug } = await import(pathToFileURL(join(site, 'src/lib/titleSlug.js')).href)
const read = (...path) => JSON.parse(readFileSync(join(data, ...path), 'utf8'))

mkdirSync(out, { recursive: true })
const file = join(out, 'watcher.db')
rmSync(file, { force: true })
const db = new DatabaseSync(file)
db.exec(`
  PRAGMA journal_mode = OFF;
  PRAGMA synchronous = OFF;
  PRAGMA page_size = 8192;
  CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT) WITHOUT ROWID;
  CREATE TABLE titles (
    at INTEGER PRIMARY KEY, slug TEXT NOT NULL, title TEXT NOT NULL, year INTEGER, type INTEGER,
    genres TEXT, runtime INTEGER, episodes INTEGER, credit TEXT, countries TEXT, programme TEXT,
    play INTEGER, poster TEXT
  );
  CREATE TABLE details (slug TEXT PRIMARY KEY, record TEXT NOT NULL) WITHOUT ROWID;
  CREATE TABLE episodes (slug TEXT PRIMARY KEY, seasons TEXT NOT NULL) WITHOUT ROWID;
  CREATE TABLE ranks (region TEXT PRIMARY KEY, positions TEXT NOT NULL) WITHOUT ROWID;
  CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT NOT NULL) WITHOUT ROWID;
  CREATE TABLE segments (
    slug TEXT NOT NULL, season INTEGER NOT NULL, episode INTEGER NOT NULL,
    intro_start REAL, intro_end REAL, recap_start REAL, recap_end REAL,
    credits_start REAL, credits_end REAL,
    PRIMARY KEY (slug, season, episode)
  ) WITHOUT ROWID;
`)

const { genres, rows } = read('index.json')
const credits = read('credits.json')
const posters = readdirSync(join(data, 'posters')).sort().flatMap((f) => read('posters', f))
const slugOf = (r) => r[0] || titleSlug(r[1], r[2])

const addTitle = db.prepare('INSERT INTO titles VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)')
const atOf = new Map()
const seenSlugs = new Set()
db.exec('BEGIN')
rows.forEach((r, at) => {
  const [, title, year, type, genreIds, runtime, count, credit, countries, programme, play] = r
  const slug = slugOf(r)
  if (seenSlugs.has(slug)) console.log('repeated slug', slug)
  seenSlugs.add(slug)
  atOf.set(slug, at)
  addTitle.run(at, slug, title, year, type, JSON.stringify(genreIds), runtime, count,
    credits[at] || credit || '', countries || '', programme || '', play, posters[at] ?? null)
})
db.exec('COMMIT')

let lost = 0
// A shelf's titles, as index positions. Shelves name genres from their own list, which is
// the same list as the index's; the check below stops the build if that ever changes.
const toRows = (list) =>
  list.flatMap(([r]) => {
    const at = atOf.get(slugOf(r))
    if (at == null) lost++
    return at == null ? [] : [at]
  })
const sameGenres = (page) => {
  if (JSON.stringify(page.genres) !== JSON.stringify(genres)) throw new Error('genre lists differ')
}
const shelvesOf = (first, more, field = 'shelves') =>
  (first[field] ?? []).map((s, i) => {
    const { rows: _rows, ...rest } = s
    return { ...rest, rows: toRows([...s.rows, ...(more?.[field]?.[i] ?? [])]) }
  })

const addPage = db.prepare('INSERT INTO pages VALUES (?,?)')
const readMore = (...path) => (existsSync(join(data, ...path)) ? read(...path) : null)
db.exec('BEGIN')
addPage.run('genres', JSON.stringify(genres))
addPage.run('regions', JSON.stringify(read('regions.json')))
for (const name of readdirSync(join(data, 'home'))) {
  if (name.endsWith('.more.json')) continue
  const code = name.replace('.json', '')
  const first = read('home', name)
  const more = readMore('home', `${code}.more.json`)
  sameGenres(first)
  addPage.run(`home:${code}`, JSON.stringify({
    shelves: shelvesOf(first, more),
    rows: shelvesOf(first, more, 'rows'),
  }))
}
for (const name of readdirSync(join(data, 'shelves'))) {
  if (name.endsWith('.more.json')) continue
  const key = name.replace('.json', '')
  const first = read('shelves', name)
  sameGenres(first)
  addPage.run(`shelves:${key}`, JSON.stringify({
    counts: first.counts,
    shelves: shelvesOf(first, readMore('shelves', `${key}.more.json`)),
  }))
}
const addRank = db.prepare('INSERT INTO ranks VALUES (?,?)')
for (const name of readdirSync(join(data, 'rank')))
  addRank.run(name.replace('.json', ''), readFileSync(join(data, 'rank', name), 'utf8'))
const addDetail = db.prepare('INSERT INTO details VALUES (?,?)')
for (const name of readdirSync(join(data, 'titles')))
  for (const [slug, record] of Object.entries(read('titles', name))) addDetail.run(slug, JSON.stringify(record))
const addEpisodes = db.prepare('INSERT INTO episodes VALUES (?,?)')
for (const name of readdirSync(join(data, 'episodes')))
  for (const [slug, seasons] of Object.entries(read('episodes', name))) addEpisodes.run(slug, JSON.stringify(seasons))
db.exec('COMMIT')

// Skip times, by IMDb id in the cache, stored by each show that has that id.
const segmentsText = existsSync(segmentsFile) ? readFileSync(segmentsFile, 'utf8') : '{"episodes":{}}'
const slugsOf = new Map()
for (const { slug, record } of db.prepare('SELECT slug, record FROM details').all()) {
  const imdb = JSON.parse(record).tconst
  if (imdb) slugsOf.set(imdb, [...(slugsOf.get(imdb) ?? []), slug])
}
const addSegment = db.prepare('INSERT OR REPLACE INTO segments VALUES (?,?,?,?,?,?,?,?,?)')
// Community times are sometimes plainly wrong (an eight-minute "recap" at the start of a pilot);
// a skip that long would jump past the story, so such a part is left out.
const longest = { intro: 180, recap: 240 }
const sane = (part, name) => (part && part[1] != null && part[1] - part[0] > longest[name] ? null : part)
db.exec('BEGIN')
for (const [key, t] of Object.entries(JSON.parse(segmentsText).episodes ?? {})) {
  const [imdb, season, episode] = key.split(':')
  const intro = sane(t.intro, 'intro'), recap = sane(t.recap, 'recap')
  if (!intro && !recap && !t.credits) continue
  for (const slug of slugsOf.get(imdb) ?? [])
    addSegment.run(slug, Number(season), Number(episode),
      intro?.[0] ?? null, intro?.[1] ?? null, recap?.[0] ?? null, recap?.[1] ?? null,
      t.credits?.[0] ?? null, t.credits?.[1] ?? null)
}
db.exec('COMMIT')

// New skip times make a new catalogue too, so devices take them in.
const version = createHash('sha256')
  .update(readFileSync(join(data, 'index.json')))
  // Only the times themselves: when they were fetched doesn't make a new catalogue.
  .update(JSON.stringify(Object.entries(JSON.parse(segmentsText).episodes ?? {}).sort(([a], [b]) => (a < b ? -1 : 1))
    .map(([key, t]) => [key, t.intro ?? null, t.recap ?? null, t.credits ?? null])))
  .digest('hex')
  .slice(0, 12)
// The catalogue's shape. Adding a table or a field an older app ignores keeps it; a change an
// older app would misread raises it, and those apps keep the catalogue they have until updated.
const FORMAT = 1
db.prepare('INSERT INTO meta VALUES (?,?)').run('version', version)
db.prepare('INSERT INTO meta VALUES (?,?)').run('format', String(FORMAT))
db.exec('VACUUM')
const count = (t) => db.prepare(`SELECT count(*) n FROM ${t}`).get().n
const size = (t) => db.prepare('SELECT sum(pgsize) n FROM dbstat WHERE name LIKE ?').get(`%${t}%`)?.n
console.log({ titles: count('titles'), details: count('details'), episodes: count('episodes'), pages: count('pages'), ranks: count('ranks'), segments: count('segments'), lostShelfRows: lost })
db.close()

await pipeline(createReadStream(file), createGzip({ level: 9 }), createWriteStream(`${file}.gz`))
writeFileSync(join(out, 'watcher.db.json'), JSON.stringify({ version, format: FORMAT, bytes: statSync(`${file}.gz`).size }))
console.log('version', version, 'db', Math.round(statSync(file).size / 1048576), 'MB, gz', Math.round(statSync(`${file}.gz`).size / 1048576), 'MB')
