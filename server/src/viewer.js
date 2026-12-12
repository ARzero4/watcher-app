// What the apps ask of the service, at api.abhiman.dev. Everything but signing in needs a
// session, and video never passes through here: streams only say where a video is.
import { createHash, createHmac, timingSafeEqual } from 'node:crypto'
import { promises as fs } from 'node:fs'
import { join, normalize, sep } from 'node:path'
import { Readable } from 'node:stream'

import { AccountError, usernameOf } from './accounts.js'
import { keysFrom } from './keys.js'
import { fetchPicture, keptAt, PACK, PACKED, PICTURE_TYPES } from './pictures.js'
import { ASK_LIMIT } from './requests.js'
import { checkReport, REPORT_LIMIT, segmentFinder, segmentReports, SHOW } from './segments.js'
import { MOST_SLUGS, SLUG } from './sources.js'
import { liveHub } from './together.js'
import {
  addAddon,
  AddonError,
  changeAddons,
  checkAddon,
  describeAddons,
  describeRecommended,
  fetchSafely,
  findByName,
  gather,
  gatherSubtitles,
  ownList,
  playedFrom,
  readAddons,
  readSubtitleHref,
  toWebVtt,
} from './addons.js'

const VIDEO = /^tt\d{1,10}(:\d{1,5}:\d{1,6})?$/
const EPISODE = /^\d{1,5}:\d{1,6}$/
const NAMES = { count: 4, length: 200 }
const NO_STREAMS = { streams: [], subtitles: [], skipped: 0, skippedWhy: {}, failed: [] }
// Failed sign-ins and resets: the first few are free, and each after that doubles the wait
// before the next try, from a second up to 15 minutes. They're forgotten an hour after the
// latest. An address gets more, as friends can share one. An account gets `account` from all
// addresses together, so many addresses (a /48 is 65,536 /64s) can't each guess a few: from an
// address it was signed in from in the last `knownDays` days that count doesn't apply, so someone
// failing on purpose elsewhere can't keep its owner out at home.
const BACKOFF = { user: 5, address: 20, account: 20, knownDays: 30, seconds: 60 * 60, longest: 15 * 60 * 1000 }
const FAILURES = ['BAD_CREDENTIALS', 'BAD_CODE']
const waitAfter = (count, free) =>
  count < free ? 0 : Math.min(1000 * 2 ** (count - free), BACKOFF.longest)
const SIGN_UP_LIMIT = { count: 10, seconds: 60 * 60 }
// Renewals from one address in ten minutes. A device renews about every ten minutes, so this
// leaves room for a houseful of friends behind one address.
const RENEW_LIMIT = { count: 60, seconds: 10 * 60 }
const CODE_CHECK_LIMIT = { count: 40, seconds: 60 * 60 }
const API_LIMIT = { count: 120, seconds: 60 }
// Lists asked for afresh (fresh=1, past every add-on's kept answer) by one person in an hour.
// Past it, the kept answers are given, as for any other look.
const FRESH_LIMIT = { count: 60, seconds: 60 * 60 }
const MAX_OWN_ADDONS = 10
const MAX_BODY = 64 * 1024
const MAX_SYNC_BODY = 2 * 1024 * 1024
const SUBTITLE = { bytes: 2 * 1024 * 1024, ms: 8000 }
const ART = /^\/art\/[a-z0-9/_-]+\.webp$/i
// A TMDB picture (poster, backdrop, still, logo), kept here once fetched: some phones' networks
// can't reach TMDB, or only slowly, and the apps ask here when TMDB fails them. Only TMDB's own
// sizes and file names.
const POSTER = /^\/v1\/picture\/w(92|154|185|300|342|500|780|1280)\/([A-Za-z0-9]{10,40})\.(jpg|png)$/
// Pictures fetched for one person in an hour; those already here don't count.
const POSTER_LIMIT = { count: 3000, seconds: 60 * 60 }
// No new picture is fetched while the disk has less than this free (config.picturesMinFree), so
// they can't fill it and stop the database and the catalogue; deploy/tidy.sh removes those not
// looked at in a month, and the oldest past a size. Looked at once a minute.
const PICTURES_MIN_FREE = 2 * 1024 ** 3
const ROOM_MS = 60 * 1000
// Skip times: a series' list of episodes, and how often one person may ask.
const SEGMENTS_BODY = 256 * 1024
const MAX_EPISODES = 5000
const SEGMENTS_LIMIT = { count: 300, seconds: 60 * 60 }
// The packages an app can update itself from, by the names tool/publish-update.ps1 gives them.
const PACKAGE =
  /^Watcher-[0-9A-Za-z.+-]{1,40}-(android(?:-arm64|-arm|-x64)?\.apk|windows-setup\.exe|windows-portable\.zip|linux-x86_64\.AppImage|macos\.dmg)$/
const SHA256 = /^[0-9a-f]{64}$/
// A catalogue version as a folder name (tool/build-db.mjs makes a hash).
const VERSION_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/
// Watch together: at most 30 wrong room codes an hour from one person, so rooms can't be found by
// trying codes.
const ROOM_MISSES = { count: 30, seconds: 60 * 60 }
// Source checks (sources.js): an app asks at most once a few seconds, for titles coming into
// view; these are well past that, for one device and for one account's devices together.
const SOURCES_DEVICE_LIMIT = { count: 150, seconds: 60 * 60 }
const SOURCES_LIMIT = { count: 300, seconds: 60 * 60 }
// Share links: at most 60 wrong codes an hour from one address, so codes can't be found by trying.
const SHARE_LIMIT = { count: 60, seconds: 60 * 60 }
// A counted download can be carried on for a day; the browser has a minute to follow on to it,
// once.
// The mark is good only from the address (its /64) the download was counted for, and for at most
// `most` resumes, so a mark passed on, or "Range: bytes=1-" asked again and again, isn't a free
// download each time.
const RESUME = { ms: 24 * 60 * 60 * 1000, follow: 60 * 1000, most: 30 }
// A share link is for one person to pass on, never to be found: not indexed, kept or referred.
const PRIVATE = {
  'X-Robots-Tag': 'noindex, nofollow, noarchive',
  'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff',
}

// A plain page for a share link: no scripts, nothing from anywhere else, in Watcher's colours.
const page = (status, title, body) =>
  new Response(
    `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow, noarchive">
<title>${title}</title>
<style>
body{margin:0;background:#0b0b0b;color:#ecebe8;font:16px/1.55 system-ui,-apple-system,Segoe UI,Roboto,sans-serif}
main{max-width:560px;margin:0 auto;padding:48px 20px}
h1{font-size:28px;margin:0 0 24px}
ul{list-style:none;padding:0;margin:0 0 24px;border-top:1px solid #2a2a2a}
li a{display:block;padding:14px 4px;border-bottom:1px solid #2a2a2a;color:inherit;text-decoration:none}
li a:hover,li a:focus-visible{background:#1a1a1a;outline:none}
li span{display:block;color:#9a9a96;font-size:14px}
.quiet{color:#9a9a96;font-size:14px}
.left{margin:0 0 24px;color:#9a9a96}
.left b{display:block;color:#ecebe8;font-size:56px;line-height:1;font-weight:700}
</style></head><body><main><h1>${title}</h1>${body}</main></body></html>`,
    {
      status,
      headers: {
        'Content-Type': 'text/html; charset=utf-8',
        'Cache-Control': 'no-store',
        'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; form-action 'none'; frame-ancestors 'none'",
        ...PRIVATE,
      },
    }
  )

export const json = (body, status = 200, headers = {}) =>
  new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json',
      'Cache-Control': 'no-store',
      'X-Content-Type-Options': 'nosniff',
      ...headers,
    },
  })
export const fail = (status, code, message) => json({ error: { code, message } }, status)

export async function readBody(request, limit = MAX_BODY) {
  if (!(request.headers.get('content-type') ?? '').startsWith('application/json'))
    throw new AccountError(415, 'EXPECTED_JSON', 'Expected JSON.')
  if (Number(request.headers.get('content-length')) > limit)
    throw new AccountError(413, 'TOO_LARGE', 'Too large.')
  const text = await request.text()
  if (text.length > limit) throw new AccountError(413, 'TOO_LARGE', 'Too large.')
  try {
    const body = JSON.parse(text)
    if (body && typeof body === 'object') return body
  } catch {
    // falls through
  }
  throw new AccountError(400, 'BAD_REQUEST', 'Bad request.')
}

// Too many tries: with how long to wait, when known (also sent as Retry-After).
const busy = (seconds = null, message = 'Too many attempts. Try again later.') => {
  const error = new AccountError(429, 'TOO_MANY', message)
  if (seconds) error.retryAfter = Math.max(1, Math.ceil(seconds))
  return error
}
const inMinutes = (seconds) => (seconds < 90 ? `${Math.max(1, Math.ceil(seconds))} seconds` : `${Math.ceil(seconds / 60)} minutes`)

const lastModified = (stat) => new Date(stat.mtimeMs).toUTCString()

// The one part of a file a request asks for: a single range of bytes ("bytes=a-" or "bytes=a-b"),
// and only while the file is the one the download started on (If-Range, its date or its tag), so
// a resume never joins two versions of a file. Null means the whole file; anything else, several
// ranges included, is read as asking for the whole file.
function rangeOf(request, stat, tag = null) {
  const range = /^bytes=(\d+)-(\d*)$/.exec(request.headers.get('range') ?? '')
  const since = request.headers.get('if-range')
  if (!range || (since !== null && since !== lastModified(stat) && since !== tag)) return null
  const start = Number(range[1])
  const end = range[2] ? Math.min(Number(range[2]), stat.size - 1) : stat.size - 1
  return { start, end }
}

// Sends a file, or the part of it a Range header asks for, so a download can resume. The file is
// opened first and its size and date read from what was opened, so a file swapped in meanwhile
// (a new catalogue, say, renamed over the old) is never sent with the other's length. [known] is
// the file's details when the caller has already decided by them: a file that's changed since
// is answered as not found, so what the caller let through is what's sent.
async function sendFile(path, type, request, cache, more = {}, known = null) {
  const file = await fs.open(path, 'r').catch(() => null)
  if (!file) return fail(404, 'NOT_FOUND', 'Not found.')
  let sending = false
  try {
    const stat = await file.stat()
    const changed = known && (stat.ino !== known.ino || stat.size !== known.size || stat.mtimeMs !== known.mtimeMs)
    if (!stat.isFile() || changed) return fail(404, 'NOT_FOUND', 'Not found.')
    const answer = answerFor(file, stat, type, request, cache, more)
    sending = answer.body !== null
    return answer
  } finally {
    // The stream closes the file once it's read or the download is dropped.
    if (!sending) await file.close().catch(() => {})
  }
}

function answerFor(file, stat, type, request, cache, more) {
  const range = rangeOf(request, stat, more.ETag ?? null)
  const start = range?.start ?? 0
  const end = range?.end ?? stat.size - 1
  // A range past the end, or any range of an empty file, can't be sent. An empty file asked for
  // whole is sent as nothing.
  if (range && start > end)
    return new Response(null, { status: 416, headers: { 'Content-Range': `bytes */${stat.size}` } })
  const headers = {
    'Content-Type': type,
    'Content-Length': String(end - start + 1),
    'Accept-Ranges': 'bytes',
    'Last-Modified': lastModified(stat),
    'Cache-Control': cache,
    'X-Content-Type-Options': 'nosniff',
    ...(range ? { 'Content-Range': `bytes ${start}-${end}/${stat.size}` } : {}),
    ...more,
  }
  const whole = stat.size && request.method !== 'HEAD'
  const body = whole ? Readable.toWeb(file.createReadStream({ start, end })) : null
  return new Response(body, { status: range ? 206 : 200, headers })
}

// The same answer without its body, for a HEAD request.
async function headOf(answer) {
  await answer.body?.cancel().catch(() => {})
  return new Response(null, { status: answer.status, headers: answer.headers })
}

// A title's streams or subtitles (`find`, gather or gatherSubtitles), by id or by name.
async function lookFor(request, given, find) {
  const params = new URL(request.url).searchParams
  const type = params.get('type')
  const names = params.getAll('name')
  const fresh = params.get('fresh') === '1' && (await (given.mayAskAfresh?.() ?? true))
  // The add-ons the app says the viewer lately played from, waited for a little longer.
  const deps = { ...given, fresh, played: playedFrom(params) }
  if (names.length) return json(await byName(type, names, params, deps, find))
  const id = params.get('id') ?? ''
  const episode = id.includes(':')
  if (!VIDEO.test(id) || (type !== 'movie' && type !== 'series') || (type === 'movie' && episode))
    return fail(400, 'BAD_REQUEST', 'Bad request.')
  return json(await find(type, id, deps))
}

async function byName(type, names, params, deps, find) {
  const ep = params.get('ep') ?? ''
  const year = Number(params.get('year')) || null
  const fit =
    (type === 'movie' || type === 'series') &&
    names.length <= NAMES.count &&
    names.every((n) => n.length > 0 && n.length <= NAMES.length) &&
    (!ep || EPISODE.test(ep))
  if (!fit) return NO_STREAMS
  const found = await findByName(type, names, year, { ...deps, fresh: false })
  if (!found) return NO_STREAMS
  const look = (video) => find(type, video, deps)
  if (!ep) return look(found)
  const [season, episode] = ep.split(':')
  // IMDb ids carry a season. Other ids, like Kitsu's, only number episodes, and there a later
  // season is a title of its own, with a name of its own.
  if (found.startsWith('tt')) return look(`${found}:${ep}`)
  if (Number(season) <= 1) return look(`${found}:${episode}`)
  const later = await findByName(type, seasonNames(names, Number(season)), null, { ...deps, fresh: false })
  if (!later)
    return {
      ...NO_STREAMS,
      reason: 'season_not_found',
      message: `Season ${Number(season)} couldn’t be found, so nothing is offered rather than season 1.`,
    }
  return look(later.startsWith('tt') ? `${later}:${ep}` : `${later}:${episode}`)
}

// How catalogues name a later season: "Title Season 2" and "Title 2nd Season".
function seasonNames(names, season) {
  const ordinal = (n) => {
    const tens = n % 100
    const end = tens >= 11 && tens <= 13 ? 'th' : ['th', 'st', 'nd', 'rd'][n % 10] ?? 'th'
    return `${n}${end}`
  }
  return names.slice(0, 2).flatMap((name) => [`${name} Season ${season}`, `${name} ${ordinal(season)} Season`])
}

const digest = (text) => createHash('sha256').update(text).digest()

// An address as the limits count it: IPv4 whole, IPv6 by its first 64 bits, as one home or
// server is given a whole /64 and could otherwise try from a new address each time. An IPv4
// address written as IPv6 (::ffff:1.2.3.4) is the IPv4 one. Anything else is kept as given.
export function limitKey(address) {
  const text = String(address).trim().toLowerCase().replace(/%.*$/, '')
  if (!text.includes(':')) return text
  const mapped = /^(?:0{1,4}:){0,4}:?(?:0{0,4}:)?ffff:(\d{1,3}(?:\.\d{1,3}){3})$/.exec(text)
  if (mapped) return mapped[1]
  const halves = text.split('::')
  if (halves.length > 2) return text
  // An IPv4 address at the end stands for the last two groups.
  const groupsOf = (part) => (part ? part.split(':').flatMap((g) => (g.includes('.') ? ['0', '0'] : [g])) : [])
  const left = groupsOf(halves[0])
  const right = halves.length === 2 ? groupsOf(halves[1]) : []
  const missing = 8 - left.length - right.length
  if (halves.length === 2 ? missing < 1 : missing !== 0) return text
  const groups = [...left, ...Array(missing).fill('0'), ...right]
  if (!groups.every((g) => /^[0-9a-f]{1,4}$/.test(g))) return text
  return `${groups.slice(0, 4).map((g) => parseInt(g, 16).toString(16)).join(':')}::/64`
}

export function viewerApi({ db, accounts, store, config, net, clock = Date.now, torrents, shares, requests, live = liveHub({ clock }), hidden = null, sources = null }) {
  // A key of its own for each thing signed (keys.js).
  const keys = config.keys ?? keysFrom(config.secret, { db, clock })
  // 0 while under a limit; past it, the seconds until its count starts again (at least 1).
  const over = async (name, limit) => {
    if ((await store.hit(name, limit.seconds)) <= limit.count) return 0
    const at = await store.resetsAt(name)
    return Math.max(1, Math.ceil(((at ?? clock() + limit.seconds * 1000) - clock()) / 1000))
  }
  // Refuses past a limit, saying how long to wait (Retry-After).
  const hold = async (name, limit) => {
    const left = await over(name, limit)
    if (left) throw busy(left, `Too many attempts. Try again in ${inMinutes(left)}.`)
  }
  // Skip times the apps report, served after IntroDB's once agreed enough.
  const reports = segmentReports({ db, clock, trusted: config.skipMarkers ?? [] })
  // Tests stand in for IntroDB with net.introdb.
  const segments = segmentFinder({
    store,
    clock,
    gap: config.segmentGap ?? 600,
    get: (url, options) => (net?.introdb ?? fetch)(url, options),
    reported: async (imdb) => reports.agreed(imdb),
  })
  // The viewer's address. Only nginx can say it, and it sends the proxy secret alongside, as
  // anything else on the VPS could set X-Real-IP. Without the secret, every request is `local`.
  const proxy = config.proxySecret ? digest(config.proxySecret) : null
  const addressOf = (request) => {
    const given = request.headers.get('x-watcher-proxy')
    if (!proxy || !given || !timingSafeEqual(digest(given), proxy)) return 'local'
    return limitKey((request.headers.get('x-real-ip') ?? 'local').slice(0, 64))
  }
  const appOf = (request) => request.headers.get('x-watcher-app')

  // Before any slow password work, so a flood costs almost nothing. Only failures count, so a
  // friend who mistypes waits seconds, not a quarter of an hour, and someone guessing gets very
  // few tries an hour. The name is counted as it's stored, so spaces or capitals can't get a
  // fresh count, and a name that can't exist isn't counted at all. It's counted together with
  // the address it's tried from, so someone who knows a friend's username can't keep the friend
  // out by failing on purpose from somewhere else. Tries still being checked count as failures
  // that have only just happened, so a burst sent at once can't all read the old count and get
  // dozens of guesses; each is let off once it turns out not to have failed.
  const trying = new Map()
  const knownKey = (user, address) => `signin-known:${user}@${address}`
  async function attempt(request, name, username, work) {
    const user = usernameOf(username)
    const address = addressOf(request)
    const known = user ? Boolean(await store.read(knownKey(user, address))) : false
    const counts = [
      [`${name}-ip:${address}`, BACKOFF.address],
      ...(user ? [[`${name}-user:${user}@${address}`, BACKOFF.user]] : []),
      ...(user && !known ? [[`${name}-account:${user}`, BACKOFF.account, true]] : []),
    ]
    const held = []
    try {
      for (const [key, free, account] of counts) {
        const { count, last } = await store.failures(key, BACKOFF.seconds)
        const going = trying.get(key) ?? 0
        const left = waitAfter(count + going, free) - (going ? 0 : clock() - last)
        if (left > 0) {
          const seconds = left / 1000
          throw account
            ? busy(seconds, `Too many failed sign-ins for this account. Try again in ${inMinutes(seconds)}.`)
            : busy(seconds, `Too many attempts. Try again in ${inMinutes(seconds)}.`)
        }
        trying.set(key, going + 1)
        held.push(key)
      }
      const result = await work()
      if (user) {
        await store.forgive(`${name}-user:${user}@${address}`)
        await store.write(knownKey(user, address), true, BACKOFF.knownDays * 24 * 60 * 60)
      }
      return result
    } catch (error) {
      if (error instanceof AccountError && FAILURES.includes(error.code))
        for (const [key] of counts) await store.fail(key, BACKOFF.seconds)
      throw error
    } finally {
      for (const key of held) {
        const left = trying.get(key) - 1
        if (left) trying.set(key, left)
        else trying.delete(key)
      }
    }
  }

  // Which catalogue an app gets. One that reads format 3 asks with ?format=3, and while the
  // daily build makes both, format 3 is in its own folder, format3/ (tool/vps-catalogue.sh):
  // it gets that one, and an older app, asking nothing, the folder's own (format 2). Once
  // format 3 alone is built it's the folder's own, and there's no format3/: every app gets it,
  // and an older one is told it needs the latest Watcher. An app asking ?format=3 reads zstd
  // too, so it's sent the .zst where there is one, else the .gz.
  async function editionOf(request) {
    const asked = Number(new URL(request.url).searchParams.get('format')) || 0
    const own = join(config.catalogue, 'format3')
    const newer = asked >= 3 && (await fs.stat(join(own, 'watcher.db.json')).catch(() => null))?.isFile()
    return { folder: newer ? own : config.catalogue, zstd: asked >= 3 }
  }

  // A catalogue file, or its patch. An app that sends ?v=<version>, the version it read in
  // watcher.db.json, gets that version's files or a 409 (CATALOGUE_CHANGED, with the version
  // served now) once the note names another: it reads the note again, rather than download a
  // file of another version or join two in a resume. The publish (tool/vps-catalogue.sh,
  // deploy/deploy.sh) keeps each version's files in v/<version>/ of the folder too, the one
  // served and the one before, so the files for a version stay put while the note changes. Older
  // apps send no ?v and get the folder's own files, as before.
  async function catalogueFile(request, name) {
    const { folder, zstd } = await editionOf(request)
    const wanted = new URL(request.url).searchParams.get('v')
    if (wanted !== null) {
      const text = await fs.readFile(join(folder, 'watcher.db.json'), 'utf8').catch(() => null)
      let served = null
      try {
        served = JSON.parse(text ?? 'null')?.version ?? null
      } catch {
        served = null
      }
      if (!served || wanted !== String(served))
        return json({ error: { code: 'CATALOGUE_CHANGED', message: 'The catalogue changed meanwhile. Read watcher.db.json again.' }, version: served }, 409)
      if (VERSION_NAME.test(wanted)) {
        const own = join(folder, 'v', wanted)
        for (const ext of zstd ? ['zst', 'gz'] : ['gz']) {
          const answer = await sendFile(join(own, `${name}.${ext}`), ext === 'zst' ? 'application/zstd' : 'application/gzip', request, 'private, no-store', { ETag: `"${wanted}.${ext}"` })
          if (answer.status !== 404) return answer
        }
      }
      // Published before versions had folders of their own: the folder's own files, as before.
    }
    if (zstd) {
      const answer = await sendFile(join(folder, `${name}.zst`), 'application/zstd', request, 'private, no-store')
      if (answer.status !== 404) return answer
    }
    return sendFile(join(folder, `${name}.gz`), 'application/gzip', request, 'private, no-store')
  }

  // Answers 503 when the database or the catalogue file isn't there, so Docker and the
  // deploy see a service that can't do its job.
  async function health() {
    try {
      db.prepare('SELECT 1').get()
      if (!(await fs.stat(join(config.catalogue, 'watcher.db.gz'))).isFile()) throw new Error()
      return json({ ok: true })
    } catch {
      return json({ ok: false }, 503)
    }
  }

  const routes = {
    'POST /v1/signup': async (request) => {
      const body = await readBody(request)
      await hold(`signup-ip:${addressOf(request)}`, SIGN_UP_LIMIT)
      // Sent again after its answer was lost, it signs in, counted as a sign-in (attempt).
      const made = await accounts.signUp(body, appOf(request), {
        retry: (username, work) => attempt(request, 'signin', username, work),
      })
      // Where an account was made counts as one it was signed in from (attempt).
      await store.write(knownKey(made.username, addressOf(request)), true, BACKOFF.knownDays * 24 * 60 * 60)
      return json(made, 201)
    },
    'POST /v1/signin': async (request) => {
      const body = await readBody(request)
      return json(await attempt(request, 'signin', body.username, () => accounts.signIn(body, appOf(request))))
    },
    // An invite or reset code checked as it's typed, before the rest of the form (nothing is
    // used up). Limited per address, as codes are only worth guessing if they can be tried.
    'POST /v1/codes/check': async (request) => {
      const body = await readBody(request)
      const kind = body.kind === 'reset' ? 'reset' : 'invite'
      const code = typeof body.code === 'string' ? body.code.toUpperCase().replace(/[^A-Z0-9]/g, '') : ''
      if (code.length !== 16) return fail(400, 'BAD_REQUEST', 'A code has 16 letters and numbers.')
      await hold(`codes-ip:${addressOf(request)}`, CODE_CHECK_LIMIT)
      return json(accounts.checkCode(kind, code))
    },
    'POST /v1/renew': async (request) => {
      const body = await readBody(request)
      await hold(`renew-ip:${addressOf(request)}`, RENEW_LIMIT)
      return json(accounts.renew(body, appOf(request)))
    },
    'POST /v1/reset': async (request) => {
      const body = await readBody(request)
      return json(await attempt(request, 'reset', body.username, () => accounts.reset(body, appOf(request))))
    },
  }

  const signedIn = {
    'POST /v1/signout': async (_, me) => {
      accounts.signOut(me)
      return json({ ok: true })
    },
    // Wrong current passwords count as failed sign-ins do, so it can't be guessed from here.
    'POST /v1/password': async (request, me) => {
      const body = await readBody(request)
      return json(
        await attempt(request, 'signin', me.user.username, () => accounts.changePassword(me, body))
      )
    },
    // Watch together, and news for the apps (together.js): the live stream each app keeps open,
    // and what goes down it. Older apps add ?kind=tv, which is ignored.
    'GET /v1/live': async (_, me) => {
      live.tidyRooms()
      // Hidden titles' version, so an app that missed a change (or was off) fetches the list.
      const greet = hidden ? [['hidden', { version: hidden.version() }]] : []
      return live.open(me, { greet })
    },
    // Titles the apps leave out for having no source (hidden.js): the source check's latest,
    // and the admin's. Its version is its tag, so an app that has it is answered 304.
    'GET /v1/hidden': async (request) => {
      const list = hidden?.served() ?? { version: 'none', slugs: [], shown: [], checked: false }
      const tag = `"${list.version}"`
      const headers = { ETag: tag, 'Cache-Control': 'private, no-cache' }
      const given = (request.headers.get('if-none-match') ?? '').split(',').map((t) => t.trim().replace(/^W\//, ''))
      if (given.includes(tag)) return new Response(null, { status: 304, headers })
      return json(list, 200, headers)
    },
    // Titles an app is about to show, or a list would have offered but are hidden for having no
    // source: { slugs } (at most 50). Each is answered with what's known, { ok, at } (ok null:
    // not known yet), queued: true when it's being checked now, or skip: true when it isn't one
    // to check (not out yet, Watcher's own). sources.js says when a title is checked again.
    'POST /v1/sources/check': async (request, me) => {
      const body = await readBody(request)
      const slugs = Array.isArray(body.slugs) ? [...new Set(body.slugs)] : null
      if (!slugs || slugs.length > MOST_SLUGS || !slugs.every((s) => typeof s === 'string' && SLUG.test(s)))
        return fail(400, 'BAD_REQUEST', `Give up to ${MOST_SLUGS} titles’ slugs.`)
      await hold(`sources-device:${me.deviceId}`, SOURCES_DEVICE_LIMIT)
      await hold(`sources:${me.user.id}`, SOURCES_LIMIT)
      if (!sources) return json({ titles: {} })
      return json(await sources.check(slugs))
    },
    'POST /v1/rooms': async (request, me) => json(live.create(me, await readBody(request)), 201),
    // Only wrong codes count, before the room is looked for, so a guesser is stopped while a
    // friend with the right code never is.
    'POST /v1/rooms/join': async (request, me) => {
      const body = await readBody(request)
      const key = `room-miss:${me.user.id}`
      const misses = await store.failures(key, ROOM_MISSES.seconds)
      if (misses.count >= ROOM_MISSES.count) {
        const left = Math.max(1, Math.ceil((misses.last + ROOM_MISSES.seconds * 1000 - clock()) / 1000))
        throw busy(left, `Too many attempts. Try again in ${inMinutes(left)}.`)
      }
      const joined = live.join(me, body)
      if (joined) return json(joined)
      await store.fail(key, ROOM_MISSES.seconds)
      return fail(404, 'NO_ROOM', 'There’s no room with that code. Check it and try again.')
    },
    'POST /v1/rooms/leave': async (request, me) => json(live.leave(me, await readBody(request))),
    'POST /v1/rooms/state': async (request, me) => json(live.state(me, await readBody(request))),
    // How a member's copy is doing (loading, ready, behind): holds the room for a loader just after
    // a change (together.js).
    'POST /v1/rooms/status': async (request, me) => json(live.status(me, await readBody(request))),
    // The service's clock, for the apps to set theirs against: a round trip as short as can be.
    'GET /v1/time': async () => json({ now: clock() }, 200, { 'Cache-Control': 'no-store' }),
    // The account's copy carries a tag (ETag) that the app sends back (If-Match) when it saves,
    // so a copy changed by the other device meanwhile is answered 412 rather than overwritten.
    'GET /v1/sync': async (_, me) => {
      const { sync, tag } = accounts.readSync(me.user)
      return json(sync, 200, { ETag: `"${tag}"` })
    },
    'PUT /v1/sync': async (request, me) => {
      const body = await readBody(request, MAX_SYNC_BODY)
      const wanted = /^"?([0-9a-f]{1,64})"?$/.exec(request.headers.get('if-match') ?? '')?.[1] ?? null
      const { sync, tag } = accounts.writeSync(me.user, body, wanted)
      return json(sync, 200, { ETag: `"${tag}"` })
    },
    'GET /v1/catalogue': async (request) => {
      const { folder } = await editionOf(request)
      const info = await fs.readFile(join(folder, 'watcher.db.json'), 'utf8').catch(() => null)
      return info ? json(JSON.parse(info)) : fail(503, 'NO_CATALOGUE', 'The catalogue isn’t ready.')
    },
    'GET /v1/catalogue/file': async (request) => catalogueFile(request, 'watcher.db'),
    // What changed since the catalogue before, which watcher.db.json names (tool/build-patch.mjs).
    'GET /v1/catalogue/patch': async (request) => catalogueFile(request, 'watcher.db.patch'),
    // A series' skip times (segments.js): what's kept, and the first ask fetches the series. The
    // app sends the series' episodes, which only the catalogue on the device lists, and whether
    // the series is still airing (optional: then one IntroDB has none for is looked at sooner).
    'POST /v1/segments': async (request, me) => {
      const body = await readBody(request, SEGMENTS_BODY)
      const imdb = typeof body.imdb === 'string' ? body.imdb : ''
      const episodes = Array.isArray(body.episodes) ? body.episodes : null
      const whole = (n, most) => Number.isInteger(n) && n >= 0 && n <= most
      if (
        !SHOW.test(imdb) ||
        !episodes ||
        episodes.length > MAX_EPISODES ||
        !episodes.every((p) => Array.isArray(p) && p.length === 2 && whole(p[0], 200) && whole(p[1], 20000))
      )
        return fail(400, 'BAD_REQUEST', 'That isn’t a series and its episodes.')
      const want = Array.isArray(body.want) && body.want.length === 2 && whole(body.want[0], 200) && whole(body.want[1], 20000) && body.want[0] > 0
        ? body.want
        : null
      await hold(`segments:${me.user.id}`, SEGMENTS_LIMIT)
      const airing = body.airing === true
      return json(await segments.lookup(imdb, episodes.filter(([s]) => s > 0), want, { airing }))
    },
    // Skip times an app found for an episode, or a viewer marked: { imdb, season, episode, method
    // ('matched' or 'hand'), confidence (a match's, 0 to 1), length (the episode's, in seconds;
    // optional, but credits with no end need it), and any of intro, recap and credits as
    // { start, end } in seconds, credits' end optional }. Kept as this person's for those parts (segments.js), and served
    // to everyone once agreed enough.
    'POST /v1/segments/report': async (request, me) => {
      const body = await readBody(request)
      const report = checkReport(body)
      if (typeof report === 'string') return fail(400, 'BAD_REQUEST', report)
      await hold(`segment-reports:${me.user.id}`, REPORT_LIMIT)
      reports.add(me.user.id, report)
      return json({ ok: true })
    },
    // Titles the person asked for (requests.js), newest first, each with its status: asked,
    // approved, declined (the admin's reply says why) or added, and whether they've been told.
    'GET /v1/requests': async (_, me) => json({ items: requests.mine(me.user) }),
    // Asks for a title: { kind ('movie' or 'series'), imdb or name (and year), season (a
    // series'), note }. The same title asked again is the same request.
    'POST /v1/requests': async (request, me) => {
      const body = await readBody(request)
      await hold(`requests:${me.user.id}`, ASK_LIMIT)
      return json({ request: requests.ask(me.user, body) }, 201)
    },
    // The app told the person these were added: { ids }.
    'POST /v1/requests/told': async (request, me) => {
      requests.told(me.user, (await readBody(request)).ids)
      return json({ ok: true })
    },
    // A title's streams, with the subtitle add-ons' answers beside them, as older apps expect.
    // With subtitles=apart the subtitle add-ons aren't waited for: the app asks /v1/subtitles.
    'GET /v1/streams': async (request, me, deps) => {
      const apart = new URL(request.url).searchParams.get('subtitles') === 'apart'
      return lookFor(request, { ...deps, apart }, gather)
    },
    // The subtitle add-ons' answers alone, asked the way /v1/streams is.
    'GET /v1/subtitles': (request, me, deps) => lookFor(request, deps, gatherSubtitles),
    'GET /v1/subtitle': async (request, me, deps) => {
      const address = readSubtitleHref(new URL(request.url).searchParams, keys.accepted(keys.subtitle))
      if (!address) return fail(403, 'FORBIDDEN', 'Forbidden.')
      // A subtitle site that's down, slow or refusing is its own fault, not this service's: a 502.
      let bytes
      try {
        bytes = await fetchSafely(address, { limit: SUBTITLE.bytes, ms: SUBTITLE.ms, net })
      } catch {
        return fail(502, 'SUBTITLE_SITE', 'The subtitle site didn’t answer.')
      }
      const vtt = toWebVtt(bytes)
      if (!vtt) return fail(415, 'UNREADABLE', 'Not a subtitle format this player reads.')
      return new Response(vtt, {
        headers: { 'Content-Type': 'text/vtt; charset=utf-8', 'Cache-Control': 'private, max-age=86400' },
      })
    },
    // What the newest app is, so an app can update itself, and its files, only those listed.
    'GET /v1/update': async () => {
      const latest = await latestApp()
      return latest ? json(latest) : fail(404, 'NO_UPDATE', 'No update has been published.')
    },
    'GET /v1/update/file': async (request) => {
      const name = new URL(request.url).searchParams.get('name') ?? ''
      const latest = await latestApp()
      const listed = Object.values(latest?.files ?? {}).some((f) => f.name === name)
      if (!listed) return fail(404, 'NOT_FOUND', 'Not found.')
      return sendFile(join(config.releases, name), 'application/octet-stream', request, 'private, no-store')
    },
    'GET /v1/addons': async (_, me, deps) => json(await describeOwn(deps)),
    // The sites whose own .torrent files the admin has approved.
    'GET /v1/torrent-hosts': async () =>
      json({ hosts: torrents ? torrents.hosts().map((h) => h.host) : [] }),
    // Add-ons someone adds work for that account alone. Viewers see the shared ones by name
    // only, as their addresses can hold keys.
    'POST /v1/addons': async (request, me, deps) => {
      const body = await readBody(request)
      let notice
      if (body.action === 'add') await addAddon(body.url, { ...deps, limit: MAX_OWN_ADDONS })
      else if (body.action === 'check' && typeof body.key === 'string')
        notice = (await checkAddon(body.key, deps)) ?? 'It’s answering.'
      else if (
        body.action === 'change' &&
        Array.isArray(body.keys) &&
        ['on', 'off', 'remove'].includes(body.change)
      )
        await changeAddons(body.keys, body.change, deps)
      else return fail(400, 'BAD_REQUEST', 'Bad request.')
      return json({ notice, ...(await describeOwn(deps)) })
    },
  }

  async function describeOwn(deps) {
    const mine = await readAddons(deps.store, deps.list)
    const site = await readAddons(deps.store)
    return {
      mine: describeAddons(mine),
      site: describeAddons(site)
        .filter((a) => a.enabled)
        .map(({ key, name, description, offers }) => ({ key, name, description, offers })),
      recommended: describeRecommended([...mine, ...site]),
    }
  }

  // The newest app as published: latest.json beside the files it names. Only well-formed entries
  // are passed on, so a hand-edited file can't point an app anywhere else.
  async function latestApp() {
    const text = await fs.readFile(join(config.releases, 'latest.json'), 'utf8').catch(() => null)
    let latest
    try {
      latest = JSON.parse(text ?? 'null')
    } catch {
      return null
    }
    if (typeof latest?.version !== 'string' || !/^\d+\.\d+\.\d+$/.test(latest.version)) return null
    const files = {}
    for (const [kind, f] of Object.entries(latest.files ?? {})) {
      if (PACKAGE.test(f?.name ?? '') && SHA256.test(f?.sha256 ?? '') && Number.isSafeInteger(f?.size))
        files[kind] = { name: f.name, sha256: f.sha256, size: f.size }
    }
    const notes = typeof latest.notes === 'string' ? latest.notes.slice(0, 2000) : ''
    return { version: latest.version, notes, files }
  }

  // The mark a counted download carries, so carrying it on later isn't counted again. It names the
  // link, the file and when the download started, signed so it can't be made up or moved.
  const resumeMark = (link, file, started, address, key = keys.shareResume) =>
    createHmac('sha256', key).update(`share-resume:${link.id}:${started}:${file.name}:${address}`).digest('base64url')
  const resumeAge = (given, link, file, address) => {
    const [time, mark] = given.split('.')
    const started = parseInt(time, 36)
    if (!/^[0-9a-z]{1,12}$/.test(time ?? '') || !mark || !Number.isSafeInteger(started)) return null
    const sent = Buffer.from(mark)
    const signedBy = (key) => {
      const expected = Buffer.from(resumeMark(link, file, started, address, key))
      return sent.length === expected.length && timingSafeEqual(sent, expected)
    }
    if (!keys.accepted(keys.shareResume).some(signedBy)) return null
    const age = clock() - started
    return age >= 0 && age < RESUME.ms ? age : null
  }

  // A private download link: /v1/get/<code> is a page of the newest apps, and
  // /v1/get/<code>/<file> one of them. Each download started counts against the link, and is then
  // sent on to the same address with a resume mark (?r=), which is what the browser keeps: carrying
  // on from there doesn't count again, for a day. Asking for part of a file without a good mark
  // counts like a new download. A code that's wrong, turned off or out of days gets the same
  // answer as one that never existed, and every answer asks not to be indexed or kept. HEAD gets
  // the headers a download would, and never counts.
  async function shared(request, pathname) {
    const answer = await sharedGet(request, pathname)
    return request.method === 'HEAD' ? headOf(answer) : answer
  }

  async function sharedGet(request, pathname) {
    const [code, name, ...rest] = pathname.slice('/v1/get/'.length).split('/')
    const link = rest.length ? null : shares?.find(code)
    // Only wrong codes count against an address, so guessing is slow while a working link (its
    // page, its files, Discord's preview of it) is never held up.
    if (!link) {
      const left = await over(`share-miss-ip:${addressOf(request)}`, SHARE_LIMIT)
      if (left) {
        const answer = page(429, 'Too many tries', '<p>Wait a while, then open the link again.</p>')
        answer.headers.set('Retry-After', String(left))
        return answer
      }
      return page(404, 'Link not found', '<p>This link doesn’t work. Ask whoever sent it for a new one.</p>')
    }
    const latest = await latestApp()
    const files = latest?.files ?? {}
    if (name === undefined || name === '') return downloadPage(code, link, latest)
    let wanted = null
    try {
      wanted = decodeURIComponent(name)
    } catch {
      // a broken escape names no file
    }
    const file = Object.values(files).find((f) => f.name === wanted)
    const path = join(config.releases, file?.name ?? '')
    const stat = file ? await fs.stat(path).catch(() => null) : null
    if (!stat?.isFile()) return page(404, 'File not found', '<p>That file isn’t here any more. Go back and choose again.</p>')
    const send = () =>
      sendFile(path, 'application/octet-stream', request, 'no-store', {
        ...PRIVATE,
        'Content-Disposition': `attachment; filename="${file.name}"`,
      }, stat)
    // With a good mark, two things carry a download on without counting it: the browser
    // following the redirect just after it was counted, once, and resuming part-way through the
    // same file. The range is read as sendFile reads it, so what's let through is what's sent.
    // Anything else is a new download.
    const given = new URL(request.url).searchParams.get('r') ?? ''
    const address = addressOf(request)
    const age = resumeAge(given, link, file, address)
    if (request.method === 'HEAD') return age !== null || link.downloads < link.maxDownloads ? send() : usedUp(link)
    const range = rangeOf(request, stat)
    if (age !== null && range && range.start > 0 && (await store.hit(`share-resume:${given}`, RESUME.ms / 1000)) <= RESUME.most)
      return send()
    const following = age !== null && age < RESUME.follow
    if (following && (await store.hit(`share-follow:${given}`, RESUME.follow / 1000)) === 1) return send()
    if (!shares.take(link.id)) return usedUp(link)
    const started = clock()
    const mark = `${started.toString(36)}.${resumeMark(link, file, started, address)}`
    return new Response(null, {
      status: 302,
      headers: {
        Location: `/v1/get/${code}/${encodeURIComponent(file.name)}?r=${mark}`,
        'Cache-Control': 'no-store',
        ...PRIVATE,
      },
    })
  }

  const usedUp = (link) =>
    page(410, 'No downloads left', `<p>This link has been used ${link.maxDownloads} times, which was all it allowed. Ask whoever sent it for a new one.</p>`)

  function downloadPage(code, link, latest) {
    const files = latest?.files ?? {}
    const left = link.maxDownloads - link.downloads
    const size = (bytes) => `${(bytes / 1e6).toFixed(0)} MB`
    const row = (system, kind, what) => {
      const f = files[kind]
      return f
        ? `<li><a href="/v1/get/${code}/${encodeURIComponent(f.name)}"><b>${system}</b> <span>${what}, ${size(f.size)}</span></a></li>`
        : ''
    }
    const rows = [
      row('Windows', 'windows-setup', 'Installer'),
      row('Windows', 'windows-zip', 'Portable zip'),
      row('Android', 'android', 'Phone app'),
      row('Linux', 'linux', 'AppImage'),
      row('Mac', 'macos', 'Disk image'),
    ].join('')
    const body = left <= 0
      ? `<p>This link has been used ${link.maxDownloads} times, which was all it allowed. Ask whoever sent it for a new one.</p>`
      : `<p class="left"><b>${left}</b> of ${link.maxDownloads} downloads left</p>
        ${latest ? `<ul>${rows}</ul>` : '<p>Nothing to download yet. Try again later.</p>'}`
    return page(200, 'Download', body)
  }


  async function art(request, path) {
    if (!ART.test(path)) return fail(404, 'NOT_FOUND', 'Not found.')
    const root = normalize(config.art + sep)
    const file = normalize(join(config.art, path.slice('/art/'.length)))
    if (!file.startsWith(root)) return fail(404, 'NOT_FOUND', 'Not found.')
    return sendFile(file, 'image/webp', request, 'private, max-age=604800')
  }

  // One fetch per poster at a time, however many ask for it at once.
  const posterFetches = new Map()
  let room = { at: -Infinity, ok: true }
  async function roomForPictures() {
    if (clock() - room.at < ROOM_MS) return room.ok
    const where = await fs.statfs(config.posters).catch(() => fs.statfs(config.work ?? '.').catch(() => null))
    const free = where ? Number(where.bavail) * Number(where.bsize) : Infinity
    room = { at: clock(), ok: free >= (config.picturesMinFree ?? PICTURES_MIN_FREE) }
    if (!room.ok) console.error(`pictures: only ${Math.round(free / 1024 ** 2)} MB free; no new ones fetched for now`)
    return room.ok
  }

  async function poster(request, pathname, me) {
    const [, size, name, ext] = POSTER.exec(pathname)
    const { type } = PICTURE_TYPES[ext]
    const cache = 'private, max-age=2592000, immutable'
    // The pack first: a small poster is sent from it, which the app scales to fit.
    const places = [
      keptAt(config.posters, size, name, ext),
      ...(ext === 'jpg' && PACKED.has(Number(size)) ? [keptAt(config.posters, PACK, name, ext)] : []),
    ]
    for (const file of places) {
      const kept = await fs.stat(file).catch(() => null)
      if (kept?.isFile()) return sendFile(file, type, request, cache)
    }
    await hold(`poster:${me.user.id}`, POSTER_LIMIT)
    if (!(await roomForPictures())) return fail(503, 'PICTURE', 'There’s no room for more pictures just now.')
    const file = places[0]
    let fetching = posterFetches.get(file)
    if (!fetching) {
      // Kept until deploy/tidy.sh finds it unused for a month (or the oldest past a size).
      fetching = fetchPicture(config.posters, size, name, ext, net).finally(() =>
        posterFetches.delete(file)
      )
      posterFetches.set(file, fetching)
    }
    try {
      await fetching
    } catch {
      return fail(502, 'PICTURE', 'The picture couldn’t be fetched.')
    }
    return sendFile(file, type, request, cache)
  }

  return async function handle(request) {
    const { pathname } = new URL(request.url)
    const route = `${request.method} ${pathname}`
    try {
      if (route === 'GET /v1/health') return await health()
      if (['GET', 'HEAD'].includes(request.method) && pathname.startsWith('/v1/get/'))
        return await shared(request, pathname)
      if (routes[route]) return await routes[route](request)
      const isArt = request.method === 'GET' && pathname.startsWith('/art/')
      const isPoster = request.method === 'GET' && POSTER.test(pathname)
      if (!signedIn[route] && !isArt && !isPoster) return fail(404, 'NOT_FOUND', 'Not found.')
      const bearer = /^Bearer (.+)$/.exec(request.headers.get('authorization') ?? '')?.[1]
      const me = accounts.who(bearer, appOf(request))
      if (!me) return fail(401, 'SIGNED_OUT', 'Please sign in again.')
      if (isArt) return await art(request, pathname)
      if (isPoster) return await poster(request, pathname, me)
      await hold(`api:${me.user.id}`, API_LIMIT)
      return await signedIn[route](request, me, {
        store,
        // Subtitle links are signed with their own key.
        secret: keys.subtitle,
        list: ownList(me.user.id),
        user: me.user.id,
        net,
        torrents,
        now: clock(),
        defer: (work) => work.catch(() => {}),
        mayAskAfresh: async () => !(await over(`fresh:${me.user.id}`, FRESH_LIMIT)),
      })
    } catch (error) {
      if (error instanceof AccountError) {
        const answer = json({ error: { code: error.code, message: error.message, ...error.extra } }, error.status)
        // Every 429 says how long to wait; one that doesn't know, a minute.
        if (error.retryAfter || error.status === 429) answer.headers.set('Retry-After', String(error.retryAfter ?? 60))
        return answer
      }
      if (error instanceof AddonError) return fail(400, 'ADDON', error.message)
      console.error('viewer api:', error?.message)
      return fail(500, 'SERVER', 'Something went wrong.')
    }
  }
}
