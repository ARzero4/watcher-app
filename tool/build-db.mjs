// Builds the app's catalogue, watcher.db, from Watcher's own public/data. Shelves point at
// titles by their index position, so each title is stored once.
//   node tool/build-db.mjs <path to Watcher> <output folder>
import { createHash } from 'node:crypto'
import { createReadStream, createWriteStream, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pipeline } from 'node:stream/promises'
import { pathToFileURL } from 'node:url'
import { createGzip } from 'node:zlib'

const [site, out] = process.argv.slice(2)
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

const version = createHash('sha256').update(readFileSync(join(data, 'index.json'))).digest('hex').slice(0, 12)
db.prepare('INSERT INTO meta VALUES (?,?)').run('version', version)
db.exec('VACUUM')
const count = (t) => db.prepare(`SELECT count(*) n FROM ${t}`).get().n
const size = (t) => db.prepare('SELECT sum(pgsize) n FROM dbstat WHERE name LIKE ?').get(`%${t}%`)?.n
console.log({ titles: count('titles'), details: count('details'), episodes: count('episodes'), pages: count('pages'), ranks: count('ranks'), lostShelfRows: lost })
db.close()

await pipeline(createReadStream(file), createGzip({ level: 9 }), createWriteStream(`${file}.gz`))
writeFileSync(join(out, 'watcher.db.json'), JSON.stringify({ version, bytes: statSync(`${file}.gz`).size }))
console.log('version', version, 'db', Math.round(statSync(file).size / 1048576), 'MB, gz', Math.round(statSync(`${file}.gz`).size / 1048576), 'MB')
