// Fetches where each episode's intro, recap and end credits are, from IntroDB, into a cache that
// build-db.mjs puts in the catalogue. The app then knows them with no lookup while a film plays.
//   node tool/build-segments.mjs <path to Watcher> [cache file] [--most N] [--gap ms]
//
// IntroDB answers one episode at a time and has no list, so each show is asked about once (its
// first episode); only shows it knows get every episode asked for. One request at a time, a
// pause between, and a wait whenever it says to slow down. Stopping (Ctrl+C or --most) keeps
// what was fetched; the next run carries on and refreshes what has grown old.
import { existsSync, mkdirSync, readFileSync, readdirSync, renameSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { pathToFileURL } from 'node:url'

const args = process.argv.slice(2)
const flag = (name, fallback) => {
  const i = args.indexOf(name)
  return i < 0 ? fallback : Number(args.splice(i, 2)[1])
}
const most = flag('--most', Infinity)
const gap = flag('--gap', 600)
const [site, cacheFile = join(import.meta.dirname, 'cache', 'segments.json')] = args
if (!site) throw new Error('usage: node tool/build-segments.mjs <path to Watcher> [cache file]')
const data = join(site, 'public/data')
const read = (...path) => JSON.parse(readFileSync(join(data, ...path), 'utf8'))
const { titleSlug } = await import(pathToFileURL(join(site, 'src/lib/titleSlug.js')).href)

const day = 24 * 60 * 60 * 1000
// Nothing already known is asked for again too soon. A show IntroDB didn't know is asked again
// after two months. For a show it knows, every run asks only for episodes never asked about
// (new ones), an episode it had no times for after a month, and times it had after six months.
const showAgain = 60 * day
const knownAgain = 14 * day
const missAgain = 30 * day
const timesAgain = 180 * day

const cache = existsSync(cacheFile)
  ? JSON.parse(readFileSync(cacheFile, 'utf8'))
  : { shows: {}, episodes: {} }
// When each episode with no times was last asked about.
cache.missed ??= {}
const save = () => {
  mkdirSync(dirname(cacheFile), { recursive: true })
  writeFileSync(`${cacheFile}.next`, JSON.stringify(cache))
  renameSync(`${cacheFile}.next`, cacheFile)
}

// Shows in the catalogue's own order (the most watched first), with their IMDb id and episodes.
const imdbOf = new Map()
for (const name of readdirSync(join(data, 'titles')))
  for (const [slug, record] of Object.entries(read('titles', name)))
    if (/^tt\d{7,10}$/.test(record.tconst ?? '')) imdbOf.set(slug, record.tconst)
const episodesOf = new Map()
for (const name of readdirSync(join(data, 'episodes')))
  for (const [slug, seasons] of Object.entries(read('episodes', name)))
    episodesOf.set(slug, seasons.flatMap(([season, eps]) => (season > 0 ? eps.map(([n]) => [season, n]) : [])))
const shows = []
const seen = new Set()
for (const slug of read('index.json').rows.map((r) => r[0] || titleSlug(r[1], r[2]))) {
  const imdb = imdbOf.get(slug)
  if (!slug || !imdb || seen.has(imdb) || !episodesOf.get(slug)?.length) continue
  seen.add(imdb)
  shows.push({ slug, imdb, episodes: episodesOf.get(slug) })
}

let asked = 0
let stopping = false
process.on('SIGINT', () => {
  stopping = true
})
const pause = (ms) => new Promise((done) => setTimeout(done, ms))

// One episode's times, as [start, end] seconds or null; undefined when the request failed.
async function ask(imdb, season, episode) {
  for (let attempt = 0; attempt < 5; attempt++) {
    await pause(gap)
    asked++
    let answer
    try {
      answer = await fetch(
        `https://api.introdb.app/segments?imdb_id=${imdb}&season=${season}&episode=${episode}`,
        { headers: { 'user-agent': 'Watcher catalogue builder' }, signal: AbortSignal.timeout(20_000) },
      )
    } catch {
      await pause(5_000 * (attempt + 1))
      continue
    }
    if (answer.status === 404) return null
    if (answer.status === 429) {
      const body = await answer.json().catch(() => ({}))
      const until = Date.parse(body.reset_at ?? '') - Date.now()
      console.log(`asked to slow down; waiting ${Math.round((until > 0 ? until : 60_000) / 1000)} s`)
      await pause(until > 0 ? Math.min(until, 15 * 60_000) : 60_000)
      continue
    }
    if (!answer.ok) {
      await pause(5_000 * (attempt + 1))
      continue
    }
    const body = await answer.json()
    const span = (s) =>
      s && Number.isFinite(s.start_sec) && Number.isFinite(s.end_sec) && s.end_sec > s.start_sec
        ? [s.start_sec, s.end_sec]
        : null
    // Credits often have only a start: they run to the end of the episode.
    const outro = body.outro && Number.isFinite(body.outro.start_sec)
      ? span(body.outro) ?? [body.outro.start_sec, null]
      : null
    return { intro: span(body.intro), recap: span(body.recap), credits: outro }
  }
  return undefined
}

const known = (times) => times && (times.intro || times.recap || times.credits)
const now = Date.now()
let found = 0
let failures = 0

// Whether an episode is due to be asked about.
const due = (key) => {
  const times = cache.episodes[key]
  if (times) return now - (times.at ?? 0) > timesAgain
  const missed = cache.missed[key]
  return missed == null || now - missed > missAgain
}
const keep = (key, times) => {
  if (known(times)) {
    cache.episodes[key] = { ...times, at: now }
    delete cache.missed[key]
  } else {
    delete cache.episodes[key]
    cache.missed[key] = now
  }
}

for (const show of shows) {
  if (stopping || asked >= most || failures >= 20) break
  const before = cache.shows[show.imdb]
  if (before && now - before.at < (before.has ? knownAgain : showAgain)) continue
  const keyOf = ([s, e]) => `${show.imdb}:${s}:${e}`
  if (!before?.has) {
    // The first episode tells whether IntroDB knows the show at all.
    const [season, episode] = show.episodes[0]
    const first = await ask(show.imdb, season, episode)
    if (first === undefined) {
      failures++
      continue
    }
    failures = 0
    if (!known(first)) {
      cache.shows[show.imdb] = { at: now, has: false }
      if (asked % 50 === 0) save()
      continue
    }
    keep(keyOf(show.episodes[0]), first)
  }
  const wanted = show.episodes.filter((ep) => due(keyOf(ep)))
  for (const ep of wanted) {
    if (stopping || asked >= most) break
    const times = await ask(show.imdb, ...ep)
    if (times !== undefined) keep(keyOf(ep), times)
  }
  // Marked done only once every due episode was asked, so a stop part way through carries on.
  cache.shows[show.imdb] = { at: !stopping && asked < most ? now : 0, has: true }
  found++
  save()
  console.log(`${show.slug}: asked about ${wanted.length} episodes; times for ${Object.keys(cache.episodes).filter((k) => k.startsWith(`${show.imdb}:`)).length}`)
}
save()
const covered = Object.values(cache.shows).filter((s) => s.has).length
console.log({ asked, showsWithTimesThisRun: found, showsWithTimes: covered, episodes: Object.keys(cache.episodes).length, showsAsked: Object.keys(cache.shows).length, of: shows.length })
