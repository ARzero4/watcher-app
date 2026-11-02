// What the apps ask of the service, at api.abhiman.dev. Everything but signing in needs a
// session, and video never passes through here: streams only say where a video is.
import { createHash, timingSafeEqual } from 'node:crypto'
import { createReadStream, promises as fs } from 'node:fs'
import { join, normalize, sep } from 'node:path'
import { Readable } from 'node:stream'

import { AccountError, SESSION_MS, usernameOf } from './accounts.js'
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
  ownList,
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
// latest. An address gets more, as friends can share one.
const BACKOFF = { user: 5, address: 20, seconds: 60 * 60, longest: 15 * 60 * 1000 }
const FAILURES = ['BAD_CREDENTIALS', 'BAD_CODE']
const waitAfter = (count, free) =>
  count < free ? 0 : Math.min(1000 * 2 ** (count - free), BACKOFF.longest)
const SIGN_UP_LIMIT = { count: 10, seconds: 60 * 60 }
const API_LIMIT = { count: 120, seconds: 60 }
const MAX_OWN_ADDONS = 10
const MAX_BODY = 64 * 1024
const MAX_SYNC_BODY = 2 * 1024 * 1024
const SUBTITLE = { bytes: 2 * 1024 * 1024, ms: 8000 }
const ART = /^\/art\/[a-z0-9/_-]+\.webp$/i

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

const busy = () => new AccountError(429, 'TOO_MANY', 'Too many attempts. Try again later.')

// Sends a file, or the part of it a Range header asks for, so a download can resume.
async function sendFile(path, type, request, cache) {
  const stat = await fs.stat(path).catch(() => null)
  if (!stat?.isFile()) return fail(404, 'NOT_FOUND', 'Not found.')
  const range = /^bytes=(\d+)-(\d*)$/.exec(request.headers.get('range') ?? '')
  const start = range ? Number(range[1]) : 0
  const end = range?.[2] ? Math.min(Number(range[2]), stat.size - 1) : stat.size - 1
  if (start > end && stat.size) return new Response(null, { status: 416 })
  const headers = {
    'Content-Type': type,
    'Content-Length': String(end - start + 1),
    'Accept-Ranges': 'bytes',
    'Cache-Control': cache,
    'X-Content-Type-Options': 'nosniff',
    ...(range ? { 'Content-Range': `bytes ${start}-${end}/${stat.size}` } : {}),
  }
  const stream = createReadStream(path, { start, end })
  return new Response(Readable.toWeb(stream), { status: range ? 206 : 200, headers })
}

async function byName(type, names, params, deps) {
  const ep = params.get('ep') ?? ''
  const year = Number(params.get('year')) || null
  const fit =
    (type === 'movie' || type === 'series') &&
    names.length <= NAMES.count &&
    names.every((n) => n.length > 0 && n.length <= NAMES.length) &&
    (!ep || EPISODE.test(ep))
  if (!fit) return NO_STREAMS
  const found = await findByName(type, names, year, deps)
  if (!found) return NO_STREAMS
  const look = (video) => gather(type, video, { ...deps, fresh: params.get('fresh') === '1' })
  if (!ep) return look(found)
  const [season, episode] = ep.split(':')
  // IMDb ids carry a season. Other ids, like Kitsu's, only number episodes, and there a later
  // season is a title of its own, with a name of its own.
  if (found.startsWith('tt')) return look(`${found}:${ep}`)
  if (Number(season) <= 1) return look(`${found}:${episode}`)
  const later = await findByName(type, seasonNames(names, Number(season)), null, deps)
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

export function viewerApi({ db, accounts, store, config, net, clock = Date.now, torrents }) {
  const over = async (name, limit) => (await store.hit(name, limit.seconds)) > limit.count
  // The viewer's address. Only nginx can say it, and it sends the proxy secret alongside, as
  // anything else on the VPS could set X-Real-IP. Without the secret, every request is `local`.
  const proxy = config.proxySecret ? digest(config.proxySecret) : null
  const addressOf = (request) => {
    const given = request.headers.get('x-watcher-proxy')
    if (!proxy || !given || !timingSafeEqual(digest(given), proxy)) return 'local'
    return (request.headers.get('x-real-ip') ?? 'local').slice(0, 64)
  }
  const appOf = (request) => request.headers.get('x-watcher-app')

  // Before any slow password work, so a flood costs almost nothing. Only failures count, so a
  // friend who mistypes waits seconds, not a quarter of an hour, and someone guessing gets very
  // few tries an hour. The name is counted as it's stored, so spaces or capitals can't get a
  // fresh count, and a name that can't exist isn't counted at all.
  async function attempt(request, name, username, work) {
    const user = usernameOf(username)
    const counts = [
      [`${name}-ip:${addressOf(request)}`, BACKOFF.address],
      ...(user ? [[`${name}-user:${user}`, BACKOFF.user]] : []),
    ]
    for (const [key, free] of counts) {
      const { count, last } = await store.failures(key, BACKOFF.seconds)
      if (clock() - last < waitAfter(count, free)) throw busy()
    }
    try {
      const result = await work()
      if (user) await store.forgive(`${name}-user:${user}`)
      return result
    } catch (error) {
      if (error instanceof AccountError && FAILURES.includes(error.code))
        for (const [key] of counts) await store.fail(key, BACKOFF.seconds)
      throw error
    }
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
      if (await over(`signup-ip:${addressOf(request)}`, SIGN_UP_LIMIT)) throw busy()
      return json(await accounts.signUp(body, appOf(request)), 201)
    },
    'POST /v1/signin': async (request) => {
      const body = await readBody(request)
      return json(await attempt(request, 'signin', body.username, () => accounts.signIn(body, appOf(request))))
    },
    'POST /v1/renew': async (request) =>
      json(accounts.renew(await readBody(request), appOf(request))),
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
    'GET /v1/me': async (_, me) =>
      json({ username: me.user.username, sessionMinutes: SESSION_MS / 60000 }),
    'GET /v1/sync': async (_, me) => json(accounts.readSync(me.user)),
    'PUT /v1/sync': async (request, me) =>
      json(accounts.writeSync(me.user, await readBody(request, MAX_SYNC_BODY))),
    'GET /v1/catalogue': async () => {
      const info = await fs.readFile(join(config.catalogue, 'watcher.db.json'), 'utf8').catch(() => null)
      return info ? json(JSON.parse(info)) : fail(503, 'NO_CATALOGUE', 'The catalogue isn’t ready.')
    },
    'GET /v1/catalogue/file': (request) =>
      sendFile(join(config.catalogue, 'watcher.db.gz'), 'application/gzip', request, 'private, no-store'),
    'GET /v1/streams': async (request, me, deps) => {
      const params = new URL(request.url).searchParams
      const type = params.get('type')
      const names = params.getAll('name')
      if (names.length) return json(await byName(type, names, params, deps))
      const id = params.get('id') ?? ''
      const episode = id.includes(':')
      if (!VIDEO.test(id) || (type !== 'movie' && type !== 'series') || (type === 'movie' && episode))
        return fail(400, 'BAD_REQUEST', 'Bad request.')
      return json(await gather(type, id, { ...deps, fresh: params.get('fresh') === '1' }))
    },
    'GET /v1/subtitle': async (request, me, deps) => {
      const address = readSubtitleHref(new URL(request.url).searchParams, deps.secret)
      if (!address) return fail(403, 'FORBIDDEN', 'Forbidden.')
      const bytes = await fetchSafely(address, { limit: SUBTITLE.bytes, ms: SUBTITLE.ms, net })
      const vtt = toWebVtt(bytes)
      if (!vtt) return fail(415, 'UNREADABLE', 'Not a subtitle format this player reads.')
      return new Response(vtt, {
        headers: { 'Content-Type': 'text/vtt; charset=utf-8', 'Cache-Control': 'private, max-age=86400' },
      })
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

  async function art(request, path) {
    if (!ART.test(path)) return fail(404, 'NOT_FOUND', 'Not found.')
    const root = normalize(config.art + sep)
    const file = normalize(join(config.art, path.slice('/art/'.length)))
    if (!file.startsWith(root)) return fail(404, 'NOT_FOUND', 'Not found.')
    return sendFile(file, 'image/webp', request, 'private, max-age=604800')
  }

  return async function handle(request) {
    const { pathname } = new URL(request.url)
    const route = `${request.method} ${pathname}`
    try {
      if (route === 'GET /v1/health') return await health()
      if (routes[route]) return await routes[route](request)
      const isArt = request.method === 'GET' && pathname.startsWith('/art/')
      if (!signedIn[route] && !isArt) return fail(404, 'NOT_FOUND', 'Not found.')
      const bearer = /^Bearer (.+)$/.exec(request.headers.get('authorization') ?? '')?.[1]
      const me = accounts.who(bearer, appOf(request))
      if (!me) return fail(401, 'SIGNED_OUT', 'Please sign in again.')
      if (isArt) return await art(request, pathname)
      if (await over(`api:${me.user.id}`, API_LIMIT)) throw busy()
      return await signedIn[route](request, me, {
        store,
        secret: config.secret,
        list: ownList(me.user.id),
        user: me.user.id,
        net,
        torrents,
        now: clock(),
        defer: (work) => work.catch(() => {}),
      })
    } catch (error) {
      if (error instanceof AccountError) return fail(error.status, error.code, error.message)
      if (error instanceof AddonError) return fail(400, 'ADDON', error.message)
      console.error('viewer api:', error?.message)
      return fail(500, 'SERVER', 'Something went wrong.')
    }
  }
}
