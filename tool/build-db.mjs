// Builds the app's catalogue, watcher.db, from Watcher's own public/data. Shelves point at
// titles by their index position, so each title is stored once.
//   node tool/build-db.mjs <path to Watcher> <output folder> [skip times cache]
// The skip times (intros, recaps, end credits) come from tool/build-segments.mjs's cache.
//
// CATALOGUE_FORMAT=1 builds the shape every app reads, each title's details and episodes as plain
// JSON. 2, the default, is read only by apps after 1.0.17 (catalogueFormat in
// lib/data/catalogue_file.dart), and older ones keep the catalogue they have until updated: the
// details and episodes compressed (about half the file on a device: 169 MB to 88 on 12 Nov),
// and each title's language, networks and seasons in columns of `titles`, which the library's
// filters read at every start rather than going through every title's details.
import { createHash } from 'node:crypto'
import { createReadStream, createWriteStream, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pipeline } from 'node:stream/promises'
import { pathToFileURL } from 'node:url'
import { createGzip, deflateSync } from 'node:zlib'

const [site, out, segmentsFile = join(import.meta.dirname, 'cache', 'segments.json')] = process.argv.slice(2)
const data = join(site, 'public/data')
const { titleSlug } = await import(pathToFileURL(join(site, 'src/lib/titleSlug.js')).href)
const read = (...path) => JSON.parse(readFileSync(join(data, ...path), 'utf8'))
// The catalogue's shape. Adding a table or a field an older app ignores keeps it; a change an
// older app would misread raises it, and those apps keep the catalogue they have until updated.
const FORMAT = Number(process.env.CATALOGUE_FORMAT ?? 2)
if (FORMAT !== 1 && FORMAT !== 2) throw new Error(`No catalogue format ${process.env.CATALOGUE_FORMAT}`)
const packed = FORMAT >= 2

// Format 2 keeps each title's details and each series' episodes compressed (zlib), a row at a
// time so a title page unpacks only its own. The details share a dictionary of what records
// usually say (tool/catalogue-words.txt, stored in the file as meta 'words'), which more than
// halves them; it's made once, from the records of the day, and kept, as a new one would change
// every row and with it the next patch. Delete the file to make a new one.
const wordsFile = join(import.meta.dirname, 'catalogue-words.txt')
const makeWords = (records) => {
  // Whole records from an even spread of the catalogue, up to zlib's 32 KB window: valid text,
  // so it's stored and read back the same.
  const sample = records.filter((_, i) => i % 200 === 0)
  const kept = []
  let size = 0
  for (let i = sample.length - 1; i >= 0; i--) {
    const bytes = Buffer.byteLength(sample[i])
    if (size + bytes > 32768) break
    kept.unshift(sample[i])
    size += bytes
  }
  return kept.join('')
}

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
    play INTEGER, poster TEXT${packed ? ', language TEXT, networks TEXT, seasons INTEGER' : ''}
  );
  CREATE TABLE details (slug TEXT PRIMARY KEY, ${packed ? 'packed BLOB' : 'record TEXT'} NOT NULL) WITHOUT ROWID;
  ${packed
    // A series' packed episodes are a kilobyte or more, which SQLite keeps better in a plain table
    // than in one without row ids (31.7 MB against 24.2).
    ? 'CREATE TABLE episodes (slug TEXT PRIMARY KEY, packed BLOB NOT NULL);'
    : 'CREATE TABLE episodes (slug TEXT PRIMARY KEY, seasons TEXT NOT NULL) WITHOUT ROWID;'}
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

// Each title's full record, by slug, as JSON text.
const records = new Map()
for (const name of readdirSync(join(data, 'titles')).sort())
  for (const [slug, record] of Object.entries(read('titles', name))) records.set(slug, record)

// What the library's filters read for every title at start: its language, its networks (one a
// line would do, but none has a bar in its name) and how many seasons.
const factsOf = (slug) => {
  const r = records.get(slug)
  const networks = Array.isArray(r?.networks) ? r.networks.filter((n) => typeof n === 'string') : []
  return [
    typeof r?.language === 'string' ? r.language : null,
    networks.join('|'),
    Number.isInteger(r?.seasons) ? r.seasons : null,
  ]
}

const addTitle = db.prepare(`INSERT INTO titles VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?${packed ? ',?,?,?' : ''})`)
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
    credits[at] || credit || '', countries || '', programme || '', play, posters[at] ?? null,
    ...(packed ? factsOf(slug) : []))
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
const texts = [...records].map(([slug, record]) => [slug, JSON.stringify(record)])
let words = ''
if (packed) {
  words = existsSync(wordsFile) ? readFileSync(wordsFile, 'utf8') : makeWords(texts.map(([, t]) => t))
  if (!existsSync(wordsFile)) writeFileSync(wordsFile, words)
  db.prepare('INSERT INTO meta VALUES (?,?)').run('words', words)
}
const dictionary = Buffer.from(words, 'utf8')
const pack = (text, withWords) =>
  deflateSync(text, { level: 9, ...(withWords ? { dictionary } : {}) })
const addDetail = db.prepare('INSERT INTO details VALUES (?,?)')
for (const [slug, text] of texts) addDetail.run(slug, packed ? pack(text, true) : text)
const addEpisodes = db.prepare('INSERT INTO episodes VALUES (?,?)')
for (const name of readdirSync(join(data, 'episodes')))
  for (const [slug, seasons] of Object.entries(read('episodes', name))) {
    const text = JSON.stringify(seasons)
    addEpisodes.run(slug, packed ? pack(text, false) : text)
  }
db.exec('COMMIT')

// Skip times, by IMDb id in the cache, stored by each show that has that id.
const segmentsText = existsSync(segmentsFile) ? readFileSync(segmentsFile, 'utf8') : '{"episodes":{}}'
const slugsOf = new Map()
for (const [slug, record] of records) {
  const imdb = record.tconst
  if (imdb) slugsOf.set(imdb, [...(slugsOf.get(imdb) ?? []), slug])
}
// Other ways people write a title (misspellings, "ddlj" and the like), by IMDb id in
// tool/search-aka.json, for search only. A page, so an older app just leaves it be.
const akaFile = join(import.meta.dirname, 'search-aka.json')
const akaText = existsSync(akaFile) ? readFileSync(akaFile, 'utf8') : '{}'
const akaBySlug = {}
for (const [imdb, names] of Object.entries(JSON.parse(akaText))) {
  for (const slug of slugsOf.get(imdb) ?? []) akaBySlug[slug] = names.join('\n')
}
db.prepare('INSERT INTO pages VALUES (?,?)').run('search:aka', JSON.stringify(akaBySlug))

// Franchise folders (universes and TMDB collections), each film as its index position. A page,
// so an older app leaves it be. A folder whose films have gone from the catalogue is left out.
// A folder's own poster, backdrop and overview (TMDB's collection, when collected) come along
// when it has them; an app from before them reads only id, name and films.
const franchisesFile = join(data, 'franchises.json')
const franchisesText = existsSync(franchisesFile) ? readFileSync(franchisesFile, 'utf8') : '[]'
const text = (v) => (typeof v === 'string' && v.trim() ? v.trim() : undefined)
const folders = JSON.parse(franchisesText)
  .map(({ id, name, films, poster, backdrop, overview }) => ({
    id,
    name,
    films: films.map((s) => atOf.get(s)).filter((at) => at != null),
    poster: text(poster),
    backdrop: text(backdrop),
    overview: text(overview),
  }))
  .filter((f) => f.films.length >= 2)
db.prepare('INSERT INTO pages VALUES (?,?)').run('franchises', JSON.stringify(folders))

// Each title's score out of 10, in tenths, and its vote count (-1: a score with no count), in
// title order, from the site's ratings.json; an older site build has none, and the app then
// offers no rating filter or sort.
const ratingsFile = join(data, 'ratings.json')
const ratingsText = existsSync(ratingsFile) ? readFileSync(ratingsFile, 'utf8') : '{}'
{
  const r = JSON.parse(ratingsText)
  if (r.rating?.length === rows.length && r.votes?.length === rows.length) {
    addPage.run('ratings', JSON.stringify({ rating: r.rating, votes: r.votes }))
  } else if (r.rating) {
    console.log('ratings.json is out of step with index.json; no ratings this time')
  }
}

// When each title first came into Watcher's catalogue, as a day number (days since 1970), for
// Recently added. Kept from build to build in tool/cache; the first build dates everything to
// that day, and only titles arriving after it come first.
const firstFile = join(import.meta.dirname, 'cache', 'first-seen.json')
const firstSeen = existsSync(firstFile) ? JSON.parse(readFileSync(firstFile, 'utf8')) : {}
const today = Math.floor(Date.now() / 86400000)
let arrived = 0
for (const slug of seenSlugs) {
  if (firstSeen[slug] == null) {
    firstSeen[slug] = today
    arrived++
  }
}
mkdirSync(join(import.meta.dirname, 'cache'), { recursive: true })
writeFileSync(firstFile, JSON.stringify(firstSeen))
addPage.run('added', JSON.stringify(rows.map((r) => firstSeen[slugOf(r)] ?? today)))
console.log(`${arrived} titles new to the catalogue today`)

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
  .update(akaText)
  .update(franchisesText)
  .update(ratingsText)
  // A catalogue in another shape is another catalogue, even with the same titles (format 1's
  // versions are named as they were before there was another).
  .update(FORMAT === 1 ? '' : `format ${FORMAT}`)
  // Only the times themselves: when they were fetched doesn't make a new catalogue.
  .update(JSON.stringify(Object.entries(JSON.parse(segmentsText).episodes ?? {}).sort(([a], [b]) => (a < b ? -1 : 1))
    .map(([key, t]) => [key, t.intro ?? null, t.recap ?? null, t.credits ?? null])))
  .digest('hex')
  .slice(0, 12)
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
