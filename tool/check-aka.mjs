// Checks other spellings for search (misspellings, short names like "ddlj") against the whole
// catalogue, and writes the ones that help to tool/search-aka.json, by IMDb id.
//   node --no-warnings tool/check-aka.mjs <watcher.db> <aliases.json> [more aliases.json ...]
// Each file maps an IMDb id to a list of other spellings. One is kept only when search, as the
// app does it (lib/data/filters.dart, copied here), puts that title first for it, and doesn't
// already without it. The ones already in tool/search-aka.json are checked again with the rest.
//   --rules   instead, shows which popular titles' own names answer differently under the
//             spelling rules before z/j, q/k, ck/k, x/ks and the final y (a check on those rules)
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { inflateSync } from 'node:zlib'

const args = process.argv.slice(2)
const rulesOnly = args.includes('--rules')
const [dbFile, ...files] = args.filter((a) => a !== '--rules')
const out = join(import.meta.dirname, 'search-aka.json')

const fold = (s) => s.toLowerCase().normalize('NFD').replace(/\p{M}/gu, '')
const wordGap = /[^\p{L}\p{N}]+/gu
const words = (s) => s.split(wordGap).filter(Boolean)

const oldLoose = (s) => s.replaceAll('ph', 'f').replaceAll('ee', 'i').replaceAll('oo', 'u').replaceAll('w', 'v')
  .replaceAll('z', 'j').replaceAll('ck', 'k').replaceAll('q', 'k').replaceAll('x', 'ks').replace(/y(?![a-z])/g, 'i')
  .replace(/([bcdgjkpst])h/g, '$1').replace(/(.)\1+/g, '$1')
const newLoose = (s) => s.replaceAll('ph', 'f').replaceAll('ee', 'i').replaceAll('oo', 'u').replaceAll('w', 'v')
  .replaceAll('z', 'j').replaceAll('ck', 'k').replaceAll('q', 'k').replaceAll('x', 'ks').replace(/y(?![a-z])/g, 'i')
  .replace(/c(?![eiyh])/g, 'k').replace(/([bcdgjkpst])h+/g, '$1').replace(/(.)\1+/g, '$1')
const joinLines = (s) => s.split('\n').map((l) => l.replace(wordGap, '')).join('\n')

const db = new DatabaseSync(dbFile, { readOnly: true })
const titles = []
const byImdb = new Map()
// A format 2 catalogue keeps each record packed with its dictionary (tool/build-db.mjs).
const packWords = db.prepare("SELECT value FROM meta WHERE key = 'words'").get()?.value
const dictionary = packWords == null ? null : Buffer.from(packWords, 'utf8')
const body = packWords == null ? 'record' : 'packed'
const recordOf = (v) => JSON.parse(dictionary ? inflateSync(v, { dictionary }).toString() : v)
for (const r of db.prepare(`SELECT t.at, t.slug, t.title, t.year, t.credit, d.${body} AS record FROM titles t LEFT JOIN details d ON d.slug = t.slug ORDER BY t.at`).all()) {
  const imdb = r.record ? recordOf(r.record).tconst : null
  const m = { at: r.at, title: r.title, imdb, year: r.year, fold: fold(r.title), credits: fold(r.credit.replaceAll('|', '\n')), aka: '' }
  titles.push(m)
  if (imdb && !byImdb.has(imdb)) byImdb.set(imdb, m)
}

// What search sees of each title, worked out once (and again when its other spellings change).
function prepare(m, loose) {
  m.joined = m.fold.replace(wordGap, '')
  m.lName = loose(m.fold)
  m.lJoined = loose(m.joined)
  m.lCredits = loose(m.credits)
  m.akaJoined = joinLines(m.aka)
  m.lAka = loose(m.aka)
  m.lAkaJoined = loose(m.akaJoined)
  m.akaNames = m.aka ? m.aka.split('\n') : []
  m.words = null
}

function search(query, loose) {
  const q = fold(query.trim())
  const ws = words(q)
  const lw = ws.map(loose)
  const has = (m, w, l) => m.fold.includes(w) || m.credits.includes(w) || (m.year != null && `${m.year}` === w) ||
    m.joined.includes(w) || (m.aka !== '' && (m.aka.includes(w) || m.akaJoined.includes(w))) ||
    (w.length >= 3 && (m.lName.includes(l) || m.lJoined.includes(l) || m.lCredits.includes(l) ||
      (m.aka !== '' && (m.lAka.includes(l) || m.lAkaJoined.includes(l)))))
  let found = titles.filter((m) => ws.every((w, i) => has(m, w, lw[i])))
  if (!found.length && ws.some((w) => w.length >= 5)) {
    const near = (m, w, i) => has(m, w, lw[i]) || (w.length >= 5 &&
      (m.words ??= words(`${m.fold} ${m.aka}`).map((t) => [t, loose(t)])).some(([t, lt]) => oneApart(t, w) || oneApart(lt, lw[i])))
    found = titles.filter((m) => ws.every((w, i) => near(m, w, i)))
  }
  const lq = loose(q)
  const tier = (m) => {
    if (m.fold.startsWith(q)) return 0
    if (ws.length && ws.every((w) => atWordStart(m.fold, w))) return 1
    if (m.lName.startsWith(lq)) return 1
    for (const name of m.akaNames) {
      if (name.startsWith(q) || loose(name).startsWith(lq)) return 1
      if (ws.length && ws.every((w) => atWordStart(name, w))) return 1
    }
    return 2
  }
  return found.map((m) => [tier(m), m]).sort((a, b) => a[0] - b[0] || a[1].at - b[1].at).map(([, m]) => m)
}

function atWordStart(text, word) {
  for (let i = text.indexOf(word); i >= 0; i = text.indexOf(word, i + 1)) {
    if (i === 0 || /[^\p{L}\p{N}]/u.test(text[i - 1])) return true
  }
  return false
}

function oneApart(a, b) {
  if (a === b) return true
  if (Math.abs(a.length - b.length) > 1) return false
  let i = 0, j = 0, edits = 0
  while (i < a.length && j < b.length) {
    if (a[i] === b[j]) { i++; j++; continue }
    if (++edits > 1) return false
    if (a.length > b.length) i++
    else if (b.length > a.length) j++
    else { i++; j++ }
  }
  return edits + (a.length - i) + (b.length - j) <= 1
}

if (rulesOnly) {
  // The popular titles' own names, searched as typed, under the old rules and the new.
  const popular = titles.filter((m) => m.imdb).slice(0, 5000)
  for (const m of titles) prepare(m, oldLoose)
  const before = popular.map((m) => search(m.title, oldLoose).slice(0, 3).map((t) => t.at).join())
  for (const m of titles) prepare(m, newLoose)
  let changed = 0
  popular.forEach((m, i) => {
    const after = search(m.title, newLoose).slice(0, 3)
    if (after.map((t) => t.at).join() !== before[i]) {
      changed++
      if (changed <= 40) console.log(`${m.title}: now ${after.map((t) => t.title).join(' | ')}`)
    }
  })
  console.log(`${changed} of ${popular.length} titles' own names answer differently in the first 3.`)
  process.exit(0)
}

// Every alias offered, tidied: lower case, plain letters, digits and single spaces.
const why = { notInCatalogue: 0, alreadyFirst: 0, anotherFirst: 0 }
const offered = new Map()
const sources = [...(existsSync(out) ? [out] : []), ...files]
for (const f of sources) {
  for (const [imdb, names] of Object.entries(JSON.parse(readFileSync(f, 'utf8')))) {
    const m = byImdb.get(imdb)
    if (!m || !Array.isArray(names)) {
      why.notInCatalogue++
      continue
    }
    const set = offered.get(imdb) ?? new Set()
    for (const n of names) {
      const clean = fold(String(n)).replace(/[^a-z0-9]+/g, ' ').trim()
      if (clean.length < 2 || clean === m.fold.replace(/[^a-z0-9]+/g, ' ').trim()) continue
      set.add(clean)
    }
    offered.set(imdb, set)
  }
}

// Already answered without it: not needed.
for (const m of titles) prepare(m, newLoose)
const wanted = new Map()
for (const [imdb, set] of offered) {
  for (const n of set) {
    if (search(n, newLoose)[0] === byImdb.get(imdb)) why.alreadyFirst++
    else wanted.set(imdb, [...(wanted.get(imdb) ?? []), n])
  }
}
// With all of them in, each has to put its own title first; twice, as dropping one can change
// what another answers.
let kept = wanted
for (let round = 0; round < 2; round++) {
  for (const m of titles) m.aka = ''
  for (const [imdb, names] of kept) byImdb.get(imdb).aka = names.join('\n')
  for (const m of titles) prepare(m, newLoose)
  const next = new Map()
  for (const [imdb, names] of kept) {
    const good = names.filter((n) => search(n, newLoose)[0] === byImdb.get(imdb))
    why.anotherFirst += names.length - good.length
    if (good.length) next.set(imdb, good)
  }
  kept = next
}

const result = Object.fromEntries([...kept].sort(([a], [b]) => byImdb.get(a).at - byImdb.get(b).at))
writeFileSync(out, `${JSON.stringify(result, null, 0).replace(/\],"/g, '],\n"')}\n`)
const count = [...kept.values()].reduce((n, l) => n + l.length, 0)
console.log({ titles: kept.size, kept: count, ...why })
