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
// 3 is read only by apps that know it (catalogueFormat 3): each person stored once (`persons`)
// and each credit as a few numbers (`credits`) in place of format 2's `people` table, 335 MB to
// 194 on a device on 8 Dec, and the file sent zstd-compressed as well (watcher.db.zst, which
// watcher.db.json's `bytes` then counts), 163 MB gzipped to 111. The service serves format 2 to
// older apps and 3 to newer ones while both are built (tool/vps-catalogue.sh).
// Most of what's left to download is the details and episodes, packed a row at a time, which no
// compression of the whole file can shrink further.
import { createHash } from 'node:crypto'
import { closeSync, copyFileSync, createReadStream, createWriteStream, existsSync, fsyncSync, mkdirSync, openSync, readFileSync, readdirSync, renameSync, rmSync, statSync, writeFileSync, writeSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pipeline } from 'node:stream/promises'
import { pathToFileURL } from 'node:url'
import { constants as zlib, createGzip, createZstdCompress, deflateSync, gunzipSync } from 'node:zlib'

const [site, out, segmentsFile = join(import.meta.dirname, 'cache', 'segments.json')] = process.argv.slice(2)
const data = join(site, 'public/data')
const { titleSlug } = await import(pathToFileURL(join(site, 'src/lib/titleSlug.js')).href)
const read = (...path) => JSON.parse(readFileSync(join(data, ...path), 'utf8'))
// The catalogue's shape. Adding a table or a field an older app ignores keeps it; a change an
// older app would misread raises it, and those apps keep the catalogue they have until updated.
const FORMAT = Number(process.env.CATALOGUE_FORMAT ?? 2)
if (![1, 2, 3].includes(FORMAT)) throw new Error(`No catalogue format ${process.env.CATALOGUE_FORMAT}`)
const packed = FORMAT >= 2
// Format 3: people in `persons` and `credits`, each title a lasting id, and a .zst beside the .gz.
const credited = FORMAT >= 3
// How format 3's files are zstd-compressed (tool/build-patch.mjs has the same): level 19 with a
// checksum, which the app checks: 111 MB against 117 at level 15 and 109 at 22, about 3 minutes
// on one core here. A long window (--long=27) saved 0.5 MB but has a phone hold 128 MB to unpack
// it, so the window stays the level's own 8 MB. CATALOGUE_ZSTD_LEVEL sets another level.
const zstdParams = {
  [zlib.ZSTD_c_compressionLevel]: Number(process.env.CATALOGUE_ZSTD_LEVEL ?? 19),
  [zlib.ZSTD_c_checksumFlag]: 1,
}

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

// A state file kept from build to build (cache/first-seen.json): the one before goes to a dated
// backup beside it (<name>.backup-YYYYMMDD.json, the last 7 days kept) only when it still reads as
// JSON, so a damaged file never replaces a good backup; the new one is written to a temporary
// file, flushed and renamed over it, so a build killed half way never leaves it cut off.
// (MoviePedia's src/state-file.js does the same for its own state files.)
const saveState = (path, text, keep = 7) => {
  const dir = dirname(path)
  const stem = basename(path).replace(/\.json$/, '')
  if (existsSync(path)) {
    let good = true
    try {
      JSON.parse(readFileSync(path, 'utf8'))
    } catch {
      good = false
    }
    if (good) {
      const day = new Date().toISOString().slice(0, 10).replace(/-/g, '')
      const backup = join(dir, `${stem}.backup-${day}.json`)
      copyFileSync(path, `${backup}.tmp`)
      renameSync(`${backup}.tmp`, backup)
      const backups = readdirSync(dir).filter((n) => n.startsWith(`${stem}.backup-`) && /\.backup-\d{8}\.json$/.test(n)).sort()
      for (const old of backups.slice(0, -keep)) rmSync(join(dir, old), { force: true })
    }
  }
  const temp = `${path}.tmp-${process.pid}`
  const fd = openSync(temp, 'w')
  try {
    writeSync(fd, text)
    fsyncSync(fd)
  } finally {
    closeSync(fd)
  }
  renameSync(temp, path)
}

// Who made and who is in each title, for person pages, search and sorting by people (an app from
// before it ignores the table). role: director, writer, creator, cast, composer,
// cinematographer, editor or producer; ord: billing order within that role, from 0; fold: the
// name folded (see foldName); part: the character (cast only). Format 2 has a row a credit with
// the name, its fold, the role and the title's slug in each (230 of its 320 MB on 8 Dec):
const PEOPLE_2 = `
  CREATE TABLE people (fold TEXT NOT NULL, name TEXT NOT NULL, role TEXT NOT NULL, ord INTEGER NOT NULL, slug TEXT NOT NULL, part TEXT);
  CREATE INDEX people_fold ON people (fold);
  CREATE INDEX people_slug ON people (slug);`
// Format 3 keeps each person once, by a lasting id (see stableIds), with their name as most of
// their credits write it, and its fold only where that isn't the name in lower case (as SQLite's
// lower() and LIKE take it, A to Z only): a person's key is coalesce(fold, lower(name)), which
// the app's pages and follows go by. A credit is then numbers: the title's id (titles.id), the
// role as a number (ROLE_CODES, the app's order: director 0, creator 1, writer 2, cast 3,
// composer 4, cinematographer 5, editor 6, producer 7), its billing order and the person's id,
// and the character. Kept in title order, for a title page's people and the sorts' first
// director and lead (ord 0 is always there for a role a title has); credits_person finds a
// person's, and titles_id their slugs (with them, so a person's titles never read the rows of
// `titles`). No index on names or slugs: the app finds a key's id from the key, as the build
// gives it (lib/data/people.dart).
const PEOPLE_3 = `
  CREATE TABLE persons (id INTEGER PRIMARY KEY, name TEXT NOT NULL, fold TEXT);
  CREATE TABLE credits (
    title INTEGER NOT NULL, role INTEGER NOT NULL, ord INTEGER NOT NULL, person INTEGER NOT NULL, part TEXT,
    PRIMARY KEY (title, role, ord)
  ) WITHOUT ROWID;
  CREATE INDEX credits_person ON credits (person);
  CREATE UNIQUE INDEX titles_id ON titles (id, slug);`
const ROLE_CODES = { director: 0, creator: 1, writer: 2, cast: 3, composer: 4, cinematographer: 5, editor: 6, producer: 7 }

// Format 3's ids for titles (by slug) and people (by key), the same from build to build so a
// daily patch carries only the credits that changed: FNV-1a of the key's UTF-8, as a number from
// 1 to ID_SPACE, or when that's taken the first free one after it, within ID_WINDOW. The keys
// are taken in order, so the same keys always get the same ids, and one arriving can move only
// another in the same few. Under 2^23, so SQLite keeps each in 3 bytes. The app works out where
// a key's id starts the same way (lib/data/people.dart's idStart) and looks in that window.
const ID_WINDOW = 32
const ID_SPACE = 2 ** 23 - ID_WINDOW
const idStart = (key) => {
  let h = 0x811c9dc5
  for (const b of Buffer.from(key, 'utf8')) h = Math.imul(h ^ b, 0x01000193) >>> 0
  return 1 + (h % ID_SPACE)
}
const stableIds = (keys) => {
  const ids = new Map()
  const taken = new Set()
  for (const key of [...new Set(keys)].sort()) {
    const start = idStart(key)
    let id = start
    while (taken.has(id)) id++
    if (id - start >= ID_WINDOW) throw new Error(`No id free near ${start} for ${key}`)
    taken.add(id)
    ids.set(key, id)
  }
  return ids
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
    play INTEGER, poster TEXT${packed ? ', language TEXT, networks TEXT, seasons INTEGER' : ''}${credited ? ', id INTEGER NOT NULL' : ''}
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
  ${credited ? PEOPLE_3 : PEOPLE_2}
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

const addTitle = db.prepare(`INSERT INTO titles VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?${packed ? ',?,?,?' : ''}${credited ? ',?' : ''})`)
const titleIds = credited ? stableIds(rows.map(slugOf)) : null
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
    ...(packed ? factsOf(slug) : []), ...(credited ? [titleIds.get(slug)] : []))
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

// People: each title's directors, writers and creators (all, in TMDB's order), its top 20
// billed cast with their characters, and its first few composers, cinematographers, editors
// and producers, from Watcher's catalogue/people.json.gz (its scripts/build-data.mjs writes it
// beside public/data; CATALOGUE_PEOPLE names another file). Without the file the table is there
// but empty. A name is folded for search the way the app folds a query: accents taken off
// (NFKD, marks dropped), lower case, the letters NFKD leaves whole spelled plainly (ø o, æ ae,
// ß ss, đ d, ł l), anything but letters, digits and spaces removed, runs of spaces made one,
// trimmed ("Penélope Cruz" -> "penelope cruz", "J.J. Abrams" -> "jj abrams", "Søren
// Kierkegaard" -> "soren kierkegaard").
const PLAIN = { ø: 'o', æ: 'ae', ß: 'ss', đ: 'd', ł: 'l' }
const foldName = (s) =>
  s.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase().replace(/[øæßđł]/g, (c) => PLAIN[c])
    .replace(/[^\p{L}\p{N}\s]/gu, '').replace(/\s+/g, ' ').trim()
const peopleFile = process.env.CATALOGUE_PEOPLE || join(site, 'catalogue', 'people.json.gz')
// Each entry of the file: [slug, directors, writers, creators, cast ([name, character?]),
// composers, cinematographers, editors, producers]; an older file stops after cast.
const ROLES = ['director', 'writer', 'creator', 'cast', 'composer', 'cinematographer', 'editor', 'producer']
const MOST = { cast: 20 }
const asciiLower = (s) => s.replace(/[A-Z]+/g, (c) => c.toLowerCase())
if (existsSync(peopleFile)) {
  const text = (v) => (typeof v === 'string' && v.trim() ? v.trim() : null)
  // Each credit as [slug, role, ord, name, fold, part]. Format 3 leaves out a name that folds to
  // nothing (only punctuation), which no page or search could reach, before counting the order.
  const all = []
  const done = new Set()
  for (const [slug, ...lists] of JSON.parse(gunzipSync(readFileSync(peopleFile)))) {
    if (!atOf.has(slug) || (credited && done.has(slug))) continue
    done.add(slug)
    ROLES.forEach((role, r) => {
      const people = (lists[r] ?? [])
        .map((p) => (Array.isArray(p) ? p : [p]))
        .filter(([name]) => text(name) && (!credited || foldName(text(name))))
        .slice(0, MOST[role] ?? Infinity)
      people.forEach(([name, part], ord) =>
        all.push([slug, role, ord, text(name), foldName(text(name)), role === 'cast' ? text(part) : null]))
    })
  }
  db.exec('BEGIN')
  if (credited) {
    // A person's name as most of their credits write it (the first in order when as many write
    // it another way).
    const spellings = new Map()
    for (const [, , , name, fold] of all) {
      const seen = spellings.get(fold) ?? new Map()
      seen.set(name, (seen.get(name) ?? 0) + 1)
      spellings.set(fold, seen)
    }
    const personIds = stableIds(spellings.keys())
    const addPerson = db.prepare('INSERT INTO persons VALUES (?,?,?)')
    for (const [fold, seen] of [...spellings].sort((a, b) => personIds.get(a[0]) - personIds.get(b[0]))) {
      const name = [...seen].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))[0][0]
      addPerson.run(personIds.get(fold), name, fold === asciiLower(name) ? null : fold)
    }
    const addCredit = db.prepare('INSERT INTO credits VALUES (?,?,?,?,?)')
    const rowsOf = all.map(([slug, role, ord, , fold, part]) => [titleIds.get(slug), ROLE_CODES[role], ord, personIds.get(fold), part])
    rowsOf.sort((a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2])
    for (const r of rowsOf) addCredit.run(...r)
  } else {
    const addPerson = db.prepare('INSERT INTO people VALUES (?,?,?,?,?,?)')
    for (const [slug, role, ord, name, fold, part] of all) addPerson.run(fold, name, role, ord, slug, part)
  }
  db.exec('COMMIT')
} else {
  console.log(`No ${peopleFile}: the people table is empty this time (run Watcher's npm run data).`)
}

// Hindi dub names, for search: the page search:dub, { slug: [name, …] } (an app from before it
// ignores the page). Two sources:
//   - hand names, linked in the service and saved by it, on the VPS in
//     /opt/watcher/data/hand-names.json (WATCHER_HAND_NAMES names another file; none is {}):
//     { "<IMDb id tt… or Watcher slug>": ["name", …] }. Read as untrusted: only an object of
//     known titles, names trimmed, control characters dropped, 1 to 200 characters, 50 a title.
//   - names found for Telugu, Tamil, Malayalam, Kannada, Bengali and Marathi titles, from
//     Watcher's catalogue/dub-names.json.gz (its scripts/build-data.mjs; CATALOGUE_DUB_NAMES
//     names another file).
// Hand names come first and win: a found name a hand name gives to another title is dropped
// there. A found name the same as the title's own (or original) title, or as another title's
// own title, is dropped too; repeats are dropped. Names are compared folded (foldName), except
// Devanagari, compared as written (NFC, single spaces).
{
  const DEVANAGARI = /[ऀ-ॿ]/
  const same = (s) => (DEVANAGARI.test(s) ? s.normalize('NFC').replace(/\s+/g, ' ').trim() : foldName(s))
  const clean = (v) => {
    if (typeof v !== 'string') return null
    // Control characters, zero-width and direction marks, and the like become spaces.
    const junk = (c) => {
      const n = c.codePointAt(0)
      return n < 32 || (n >= 127 && n < 160) || (n >= 0x200b && n <= 0x200f) || (n >= 0x2028 && n <= 0x202e) ||
        (n >= 0x2060 && n <= 0x206f) || n === 0xfeff
    }
    const s = [...v].map((c) => (junk(c) ? ' ' : c)).join('').replace(/\s+/g, ' ').trim()
    return s && s.length <= 200 && same(s) ? s : null
  }
  const readJson = (file, gz = false) => {
    try {
      if (!existsSync(file)) return {}
      const v = JSON.parse(gz ? gunzipSync(readFileSync(file)) : readFileSync(file, 'utf8'))
      return v && typeof v === 'object' && !Array.isArray(v) ? v : {}
    } catch (err) {
      console.log(`${file} unreadable (${err.message}): left out this time.`)
      return {}
    }
  }
  const namesIn = (v) => (Array.isArray(v) ? v : [v]).slice(0, 50).map(clean).filter(Boolean)

  const handFile = process.env.WATCHER_HAND_NAMES || '/opt/watcher/data/hand-names.json'
  const hand = new Map()
  let handKeys = 0
  for (const [key, value] of Object.entries(readJson(handFile)).slice(0, 100000)) {
    const k = typeof key === 'string' ? key.trim() : ''
    const slugs = /^tt\d{1,10}$/.test(k) ? (slugsOf.get(k) ?? []) : atOf.has(k) ? [k] : []
    const names = namesIn(value)
    if (!slugs.length || !names.length) continue
    handKeys++
    for (const slug of slugs) hand.set(slug, [...(hand.get(slug) ?? []), ...names])
  }
  const found = new Map()
  for (const [slug, value] of Object.entries(readJson(process.env.CATALOGUE_DUB_NAMES || join(site, 'catalogue', 'dub-names.json.gz'), true))) {
    if (atOf.has(slug)) found.set(slug, namesIn(value))
  }

  // Each title's own titles, and which titles a hand name belongs to.
  const titled = new Map()
  const own = (slug) => {
    const r = records.get(slug)
    return [rows[atOf.get(slug)]?.[1], r?.title, r?.original].filter((t) => typeof t === 'string' && t.trim()).map(same)
  }
  for (const r of rows) {
    const key = same(String(r[1] ?? ''))
    if (key) titled.set(key, [...(titled.get(key) ?? []), slugOf(r)])
  }
  const handOf = new Map()
  for (const [slug, names] of hand) for (const n of names) handOf.set(same(n), [...(handOf.get(same(n)) ?? []), slug])

  const dub = {}
  let fromHand = 0
  for (const r of rows) {
    const slug = slugOf(r)
    if (!hand.has(slug) && !found.has(slug)) continue
    const mine = new Set(own(slug))
    const seen = new Set()
    const list = []
    for (const n of hand.get(slug) ?? []) {
      const k = same(n)
      if (mine.has(k) || seen.has(k)) continue
      seen.add(k)
      list.push(n)
      fromHand++
    }
    for (const n of found.get(slug) ?? []) {
      const k = same(n)
      if (mine.has(k) || seen.has(k)) continue
      if ((titled.get(k) ?? []).some((s) => s !== slug)) continue
      if ((handOf.get(k) ?? []).some((s) => s !== slug)) continue
      seen.add(k)
      list.push(n)
    }
    if (list.length) dub[slug] = list
  }
  db.prepare('INSERT INTO pages VALUES (?,?)').run('search:dub', JSON.stringify(dub))
  console.log(`Hindi dub names: ${Object.keys(dub).length} titles (${fromHand} hand names for ${handKeys} entries in ${handFile})`)
}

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

// Titles with nothing to play: the page `unplayable`, the index positions (titles.at), ascending,
// of released titles for which the service's daily source check (server/src/availability.js)
// last found no source on the shared add-ons. A page, so it goes in every patch with no change of
// format, and an app from before it ignores it. Read from the check's file in the service's data,
// on the VPS /opt/watcher/data/availability.json (WATCHER_AVAILABILITY names another; none means
// nothing is marked); if it doesn't parse, its newest dated backup is read instead. A film that
// comes with Watcher (play) and one whose release date is still to come are never marked.
{
  const file = process.env.WATCHER_AVAILABILITY || '/opt/watcher/data/availability.json'
  const stem = basename(file).replace(/\.json$/, '')
  const backups = existsSync(dirname(file))
    ? readdirSync(dirname(file)).filter((n) => n.startsWith(`${stem}.backup-`) && /\.backup-\d{8}\.json$/.test(n)).sort().reverse()
    : []
  let state = null
  let from = null
  for (const candidate of [file, ...backups.map((n) => join(dirname(file), n))]) {
    if (!existsSync(candidate)) continue
    try {
      const v = JSON.parse(readFileSync(candidate, 'utf8'))
      if (v?.version !== 1 || !v.titles || typeof v.titles !== 'object') throw new Error('not a source check file')
      state = v
      from = candidate
      break
    } catch (err) {
      console.log(`${candidate} unreadable (${err.message})`)
    }
  }
  const today = new Date().toISOString().slice(0, 10)
  const marked = []
  for (const [slug, result] of Object.entries(state?.titles ?? {})) {
    const at = atOf.get(slug)
    if (at == null || result?.ok !== false || rows[at][10]) continue
    const released = records.get(slug)?.released
    if (typeof released === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(released) && released > today) continue
    marked.push(at)
  }
  marked.sort((a, b) => a - b)
  addPage.run('unplayable', JSON.stringify(marked))
  console.log(state ? `No source: ${marked.length} titles marked (${from})` : `No source check file (${file}): nothing marked`)
}

// When each title first came into Watcher's catalogue, as a day number (days since 1970), for
// Recently added. Kept from build to build in tool/cache; the first build dates everything to
// that day, and only titles arriving after it come first.
// (CATALOGUE_FIRST_SEEN names another file, as the tests do.)
const firstFile = process.env.CATALOGUE_FIRST_SEEN || join(import.meta.dirname, 'cache', 'first-seen.json')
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
saveState(firstFile, JSON.stringify(firstSeen))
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

db.prepare('INSERT INTO meta VALUES (?,?)').run('format', String(FORMAT))
// The version is a hash of everything in the built file (every table, row by row in key order,
// the version itself left out), so any change devices would see (a title's details, a series'
// episodes, credits, posters, shelves, ranks, Recently added, skip times, the shape of the file)
// makes a new catalogue, and a build of the same content keeps the same version. Nothing in the
// file depends on the time of the build: Recently added's days come from first-seen.json, and
// skip times are stored without when they were fetched. (The `unplayable` page depends on the
// day only in leaving out a title whose release date is still to come.)
const contentVersion = () => {
  const hash = createHash('sha256')
  const tables = db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name").all().map((r) => r.name)
  for (const t of tables) {
    const columns = db.prepare(`PRAGMA table_info(${t})`).all()
    const keys = columns.filter((c) => c.pk > 0).sort((a, b) => a.pk - b.pk).map((c) => c.name)
    const order = (keys.length ? keys : columns.map((c) => c.name)).map((c) => `"${c}"`).join(', ')
    hash.update(`table ${t} ${columns.map((c) => `${c.name}:${c.type}`).join(',')};`)
    const where = t === 'meta' ? " WHERE key <> 'version'" : ''
    for (const row of db.prepare(`SELECT * FROM ${t}${where} ORDER BY ${order}`).iterate()) {
      for (const v of Object.values(row)) {
        if (v == null) hash.update('n;')
        else if (v instanceof Uint8Array) hash.update(`b${v.length}:`).update(v)
        else if (typeof v === 'string') hash.update(`s${Buffer.byteLength(v)}:`).update(v)
        else hash.update(`${typeof v}:${v};`)
      }
      hash.update('|')
    }
  }
  return hash.digest('hex').slice(0, 12)
}
const version = contentVersion()
db.prepare('INSERT INTO meta VALUES (?,?)').run('version', version)
db.exec('VACUUM')
const count = (t) => db.prepare(`SELECT count(*) n FROM ${t}`).get().n
const size = (t) => db.prepare('SELECT sum(pgsize) n FROM dbstat WHERE name LIKE ?').get(`%${t}%`)?.n
console.log({ titles: count('titles'), details: count('details'), episodes: count('episodes'), pages: count('pages'), ranks: count('ranks'), segments: count('segments'), ...(credited ? { persons: count('persons'), credits: count('credits') } : { people: count('people') }), lostShelfRows: lost })
db.close()

// The .gz is what apps before format 3 download, and what the service reads for itself (its
// source check and requests). Format 3 apps download the .zst (see zstdParams), which
// watcher.db.json's `bytes` counts then.
await pipeline(createReadStream(file), createGzip({ level: 9 }), createWriteStream(`${file}.gz`))
// A format 2 build leaves no .zst from an earlier format 3 one beside it, which a publish would
// send with it.
rmSync(`${file}.zst`, { force: true })
if (credited) {
  await pipeline(createReadStream(file), createZstdCompress({ params: zstdParams, pledgedSrcSize: statSync(file).size }), createWriteStream(`${file}.zst`))
}
const sent = credited ? `${file}.zst` : `${file}.gz`
writeFileSync(join(out, 'watcher.db.json'), JSON.stringify({ version, format: FORMAT, bytes: statSync(sent).size }))
console.log('version', version, 'db', Math.round(statSync(file).size / 1048576), 'MB, gz', Math.round(statSync(`${file}.gz`).size / 1048576), 'MB',
  ...(credited ? [', zst', Math.round(statSync(`${file}.zst`).size / 1048576), 'MB'] : []))
