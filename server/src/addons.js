// A client for Stremio add-ons (see docs/addons.md). Manifests, routes, ids and answers
// are Stremio's own; what's here is only reading them, and fetching them safely. The
// fetching is the risky part: the addresses come from outside, and this server would
// otherwise reach whatever they name.

import { isHash, trackersOf } from './torrents.js'
import { createHash, createHmac, timingSafeEqual } from 'node:crypto'
import { renameSync, writeFileSync } from 'node:fs'
import { lookup as dnsLookup } from 'node:dns/promises'
import { request as httpsRequest } from 'node:https'
import { isIP } from 'node:net'
import { pipeline, Readable } from 'node:stream'
import { createBrotliDecompress, createGunzip, createInflate } from 'node:zlib'
import { FETCH_PORTS, isLocalHost, isPrivateAddress } from './hosts.js'
import { textToVtt } from './vtt.js'

export { isPrivateAddress }

const REDIRECTS = 3
const MANIFEST_BYTES = 512 * 1024
const ANSWER_BYTES = 1024 * 1024
const MANIFEST_MS = 8000
const ANSWER_MS = 10000 // some add-ons search as they're asked
const CACHE_SECONDS = 5 * 60 // stream addresses expire, so briefly unless an add-on says more
const MAX_CACHE_SECONDS = 60 * 60
// Signed stream links expire, whatever an add-on says, so a list of streams is kept less long.
const MAX_STREAM_CACHE_SECONDS = 10 * 60
const EMPTY_CACHE_SECONDS = 60 // an add-on with nothing yet may be still searching
// An add-on that failed or ran out of time for a title isn't asked again for that title for a
// while, so one that's down doesn't cost ANSWER_MS on every look.
const FAILED_CACHE_SECONDS = 3 * 60
// Once one add-on has answered with something to play, the rest have this long to join in: a
// second, so Play pressed early waits little for the slower ones. Those later still go on
// asking, and their answers are kept for the next look.
const GRACE_MS = 1000
// Except for an add-on still asking that the viewer has lately played from (the app says, by
// name), or that has lately answered with something to play most times it was asked: those
// may have up to this long after the first. Since 16 Dec the same second as the rest: the list
// comes back quickly, a slower add-on goes on asking behind it (up to ANSWER_MS), and the app asks
// again each second for five (watch_page.dart's askMore), taking its answer as soon as it's kept.
// A second ask while an add-on is still asking joins that ask (asksUnderWay), never a new one.
const LONG_GRACE_MS = GRACE_MS
const RATE_ANSWERS = 10 // an add-on's latest answers counted for its rate
const RATE_LEAST = 3 // fewer than this tells nothing
const RATE_MOST = 0.6 // the share with something to play that earns the longer grace
const RATE_ADDONS = 500 // add-ons remembered, the least lately asked let go first
const MAX_PLAYED = 5 // add-on names an app may give as played from
const MAX_STREAMS = 50 // from each add-on
const MAX_SUBTITLES = 8 // for each language
const MAX_STREAM_SUBTITLES = 20 // carried by one stream
const MAX_ANSWER_SUBTITLES = 200 // beside the streams, from all the add-ons together
const MAX_FILE_IDX = 100000
const MAX_LIST = 50 // types, id prefixes, resources and catalogues kept from a manifest
const TEXT = 200
const NAME = 100
const VERSION = 40
const DESCRIPTION = 500
const USED = ['stream', 'subtitles']
const PROBES = 6 // streams checked for seeking on each lookup, best first
const PROBE_MS = 2500
const PROBE_CACHE_SECONDS = 60 * 60
const RECHECK_MS = 24 * 60 * 60 * 1000
const TRIAL_ID = 'tt0816692' // a film any add-on for IMDb ids should know
const CINEMETA = 'https://v3-cinemeta.strem.io/manifest.json'
const MAX_SEARCHES = 12
const FOUND_SECONDS = 24 * 60 * 60
const NOT_FOUND_SECONDS = 60 * 60
// IMDb's ids, and the "kitsu:123" kind other catalogues use.
const TITLE_ID = /^tt\d+$|^[a-z]+:\d+$/
// The only request headers a stream may ask the apps to send, by their usual spelling.
const HEADERS = { 'user-agent': 'User-Agent', referer: 'Referer', origin: 'Origin' }

// Add-ons from Stremio's own catalogue that are legal to use here. All of them install
// themselves on a new site, and any the admin later removes can be added back in one
// click. Add-ons that offer only torrents, or subtitle scrapers of doubtful standing,
// aren't listed.
export const RECOMMENDED = [
  {
    url: 'https://watchhub.strem.io/manifest.json',
    name: 'WatchHub',
    note: 'Links to where a title streams legally, such as Netflix or Prime Video.',
  },
  {
    url: 'https://opensubtitles-v3.strem.io/manifest.json',
    name: 'OpenSubtitles v3',
    note: 'Subtitles in many languages. Stremio’s official add-on.',
  },
  {
    url: 'https://aftercredits.almosteffective.com/manifest.json',
    name: 'AfterCredits',
    note: 'Says whether a film has scenes during or after the credits.',
  },
  {
    url: 'https://discussio.elfhosted.com/manifest.json',
    name: 'Discussio',
    note: 'Links to reviews and discussion of a title or episode.',
  },
]

const ADDONS_KEY = 'watcher:addons'
const answerKey = (addon, resource, type, id) =>
  `watcher:addon-answer:${addon.key}:${resource}:${type}:${id}`

// A problem to show the admin, as opposed to a fault in this code.
export class AddonError extends Error {}

// Rejects once `signal` aborts, for work that can't itself be stopped, such as a DNS lookup.
const deadline = (signal) =>
  new Promise((_, reject) => {
    const stop = () => reject(new AddonError('The add-on took too long to answer.'))
    if (signal.aborted) stop()
    else signal.addEventListener('abort', stop, { once: true })
  })

// The addresses a host has, once all of them are found to be public.
async function checkHost(url, lookup, signal) {
  if (url.protocol !== 'https:' || url.username || url.password)
    throw new AddonError('Only plain https addresses work.')
  if (!FETCH_PORTS.has(url.port)) throw new AddonError('Only addresses on the usual https port work.')
  const host = url.hostname.replace(/^\[|\]$/g, '')
  const found = isIP(host)
    ? [{ address: host, family: isIP(host) }]
    : await Promise.race([lookup(host, { all: true }), deadline(signal)])
  if (!found.length || found.some((f) => isPrivateAddress(f.address)))
    throw new AddonError('That address points somewhere private.')
  return found
}

// A lookup that gives the connection the addresses checkHost found, in place of asking DNS a
// second time: one lookup a request, and the connection goes only where the check looked, so a
// name can't turn private in between.
export const knownLookup = (found) => async (hostname, options) => {
  const family = typeof options === 'object' && options ? options.family : options
  return family ? found.filter((f) => f.family === family) : found
}

// The lookup a connection itself makes, in Node's callback form. A name can answer with a public
// address when checkHost asks and a private one a moment later (DNS rebinding); follow() gives
// the connection the addresses already checked, and every address is checked again here anyway,
// the one time that decides where the connection goes.
export const guardedLookup = (lookup) => (hostname, options, callback) => {
  const asked = typeof options === 'object' && options ? options : { family: options || 0 }
  lookup(hostname, { ...asked, all: true }).then(
    (found) => {
      if (!found.length || found.some((f) => isPrivateAddress(f.address)))
        return callback(new AddonError('That address points somewhere private.'))
      if (asked.all) callback(null, found)
      else callback(null, found[0].address, found[0].family)
    },
    (error) => callback(error)
  )
}

const DECODERS = { gzip: createGunzip, 'x-gzip': createGunzip, deflate: createInflate, br: createBrotliDecompress }

// One request, by Node's https with the guarded lookup, answered as fetch would. Redirects aren't
// followed here: follow() does that, checking each.
function connect(href, { signal, headers = {}, lookup }) {
  return new Promise((resolve, reject) => {
    const req = httpsRequest(
      href,
      { headers: { 'accept-encoding': 'gzip, deflate, br', ...headers }, lookup: guardedLookup(lookup), signal },
      (res) => {
        const answer = new Headers()
        for (let i = 0; i < res.rawHeaders.length; i += 2) answer.append(res.rawHeaders[i], res.rawHeaders[i + 1])
        const decode = DECODERS[(res.headers['content-encoding'] ?? '').trim().toLowerCase()]
        let body = res
        if (decode) {
          body = pipeline(res, decode(), () => {})
          answer.delete('content-encoding')
          answer.delete('content-length')
        }
        const empty = [204, 205, 304].includes(res.statusCode)
        if (empty) res.resume()
        try {
          resolve(new Response(empty ? null : Readable.toWeb(body), { status: res.statusCode, headers: answer }))
        } catch (error) {
          res.destroy()
          reject(error)
        }
      }
    )
    req.on('error', reject)
    req.end()
  })
}

// Lets a body go without reading it, so its connection is closed rather than left waiting.
const drop = (res) => res.body?.cancel().catch(() => {})

// A response's body as bytes, stopping as soon as it passes `limit`.
async function readBytes(res, limit) {
  const reader = res.body.getReader()
  const chunks = []
  let total = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) return Buffer.concat(chunks)
    total += value.length
    if (total > limit) {
      await reader.cancel()
      throw new AddonError('The answer was too large.')
    }
    chunks.push(value)
  }
}

// Fetches `address`, checking the host again at every redirect, and the addresses again as each
// connection is made. Tests give their own fetch in `net`, which never connects anywhere. `stop`
// (optional) ends it early, as running out of `ms` does: the connection, and the body being read.
async function follow(address, { ms, net = {}, headers, stop = null }) {
  const lookup = net.lookup ?? dnsLookup
  const get = net.fetch ?? connect
  const signal = stop ? AbortSignal.any([AbortSignal.timeout(ms), stop]) : AbortSignal.timeout(ms)
  let url = new URL(address)
  for (let hop = 0; hop <= REDIRECTS; hop++) {
    const found = await checkHost(url, lookup, signal)
    const res = await get(url.href, { redirect: 'manual', signal, headers, lookup: knownLookup(found) })
    if (res.status < 300 || res.status >= 400) return res
    await drop(res)
    const next = res.headers.get('location')
    if (!next) throw new AddonError('The add-on answered with a broken redirect.')
    url = new URL(next, url)
  }
  throw new AddonError('The add-on redirected too many times.')
}

export async function fetchSafely(address, { limit, ms, net }) {
  const res = await follow(address, { ms, net })
  if (!res.ok) {
    await drop(res)
    throw new AddonError(`The add-on answered ${res.status}.`)
  }
  return readBytes(res, limit)
}

// Whether a host lets a player jump around a file (without it, a seek goes back to the start),
// and whether the file is there at all. Each is null when the check itself tells nothing. Both
// are hints for the order: the apps check every copy again themselves, so nothing is dropped.
async function canSeek(address, net) {
  try {
    const res = await follow(address, { ms: PROBE_MS, net, headers: { Range: 'bytes=0-0' } })
    await drop(res)
    const seeks = res.status === 206 ? true : res.status === 200 ? false : null
    const gone = res.status === 404 || res.status === 410 || res.status >= 500
    return { seeks, answers: gone ? false : seeks === null ? null : true }
  } catch {
    return { seeks: null, answers: null }
  }
}

// Some add-ons start their JSON with a byte-order mark, which JSON.parse refuses.
const fetchJson = async (address, options) =>
  JSON.parse((await fetchSafely(address, options)).toString('utf8').replace(/^﻿/, ''))

// The address of a manifest from what was pasted. `stremio://` is Stremio's install
// link for the same address.
export function manifestAddress(input) {
  const text = typeof input === 'string' ? input.trim().replace(/^stremio:\/\//i, 'https://') : ''
  let url
  try {
    url = new URL(text)
  } catch {
    throw new AddonError('That isn’t an address.')
  }
  if (url.protocol !== 'https:') throw new AddonError('Only https addresses work.')
  if (!FETCH_PORTS.has(url.port)) throw new AddonError('Only addresses on the usual https port work.')
  if (!url.pathname.endsWith('/manifest.json'))
    throw new AddonError('The address should end in /manifest.json.')
  url.hash = ''
  return url
}

const isText = (v) => typeof v === 'string' && v.length > 0
const nameOf = (r) => (typeof r === 'string' ? r : r?.name)
const isObject = (v) => Boolean(v) && typeof v === 'object' && !Array.isArray(v)

// Control characters, and those that reorder text, which can make one name read as another.
const HIDDEN = /[\p{Cc}؜‎‏‪-‮⁦-⁩]/gu
// Text from an add-on, on one line and at most `limit` characters.
export function plainText(v, limit) {
  if (!isText(v)) return undefined
  const text = v.slice(0, limit * 4).replace(HIDDEN, ' ').replace(/\s+/g, ' ').trim()
  return Array.from(text).slice(0, limit).join('') || undefined
}
// An add-on's name wherever it's shown. Stored manifests from before names were cleaned too.
export const addonName = (a) => plainText(a?.manifest?.name, NAME) ?? 'Add-on'
// A list of short strings, where an add-on may have written one string on its own.
const strings = (v, limit = 60) =>
  (typeof v === 'string' ? [v] : Array.isArray(v) ? v : [])
    .filter((s) => isText(s) && s.length <= limit)
    .slice(0, MAX_LIST)

// Only the manifest fields Watcher reads, each in the shape it expects. Never throws, so a
// manifest stored before this check still reads, at worst as one that offers nothing.
function normaliseManifest(m) {
  if (!isObject(m)) return null
  const hints = isObject(m.behaviorHints) ? m.behaviorHints : {}
  const resource = (r) => {
    const name = nameOf(r)
    if (!USED.includes(name)) return null
    if (typeof r === 'string') return name
    return {
      name,
      ...(r.types !== undefined && { types: strings(r.types) }),
      ...(r.idPrefixes !== undefined && { idPrefixes: strings(r.idPrefixes) }),
    }
  }
  const searchable = (c) =>
    isObject(c) &&
    isText(c.type) &&
    isText(c.id) &&
    ((Array.isArray(c.extra) && c.extra.some((e) => e?.name === 'search')) ||
      (Array.isArray(c.extraSupported) && c.extraSupported.includes('search')))
  return {
    id: isText(m.id) ? m.id.slice(0, TEXT) : undefined,
    name: plainText(m.name, NAME),
    version: plainText(m.version, VERSION),
    description: plainText(m.description, DESCRIPTION),
    resources: (Array.isArray(m.resources) ? m.resources : []).map(resource).filter(Boolean).slice(0, MAX_LIST),
    types: strings(m.types),
    ...(m.idPrefixes !== undefined && { idPrefixes: strings(m.idPrefixes) }),
    catalogs: (Array.isArray(m.catalogs) ? m.catalogs : [])
      .filter(searchable)
      .slice(0, MAX_LIST)
      .map((c) => ({ type: c.type.slice(0, 60), id: c.id.slice(0, TEXT), extra: [{ name: 'search' }] })),
    behaviorHints: {
      p2p: Boolean(hints.p2p),
      adult: Boolean(hints.adult),
      configurable: Boolean(hints.configurable),
      configurationRequired: Boolean(hints.configurationRequired),
    },
  }
}

function checkManifest(raw) {
  const m = normaliseManifest(raw)
  if (!m) throw new AddonError('That isn’t a manifest.')
  if (!m.id || !m.name || !m.version) throw new AddonError('The manifest has no id, name or version.')
  if (!Array.isArray(raw.resources) || !(m.types.length || m.resources.some((r) => r.types?.length)))
    throw new AddonError('The manifest lists no resources or types.')
  if (m.behaviorHints.configurationRequired)
    throw new AddonError(
      'This add-on needs setting up first. Open its /configure page, then paste the address it gives you.'
    )
  if (!m.resources.length)
    throw new AddonError('It offers no streams or subtitles, so Watcher has no use for it.')
  return m
}

// Stremio's own rule for whether an add-on should be asked: a resource may narrow
// the manifest's `types` and `idPrefixes`, and with no prefixes every id matches.
export function supports(manifest, resource, type, id) {
  const entry = (manifest?.resources ?? []).find((r) => nameOf(r) === resource)
  if (!entry) return false
  const types = entry.types ?? manifest.types ?? []
  const prefixes = entry.idPrefixes ?? manifest.idPrefixes
  return types.includes(type) && (!prefixes?.length || prefixes.some((p) => id.startsWith(p)))
}

// /{resource}/{type}/{id}.json beside the manifest. Colons in episode ids stay as they are.
export function resourceAddress(addon, resource, type, id) {
  const url = new URL(addon.url)
  const name = encodeURIComponent(id).replaceAll('%3A', ':')
  url.pathname = url.pathname.replace(
    /manifest\.json$/,
    `${resource}/${encodeURIComponent(type)}/${name}.json`
  )
  return url.href
}

// /catalog/{type}/{id}/search={name}.json beside the manifest.
export function catalogAddress(manifest, type, id, name) {
  const url = new URL(manifest)
  const query = `search=${encodeURIComponent(name)}`
  url.pathname = url.pathname.replace(
    /manifest\.json$/,
    `catalog/${encodeURIComponent(type)}/${encodeURIComponent(id)}/${query}.json`
  )
  return url.href
}

// Stored add-ons, each with its manifest in the shape the code expects.
const tidyAddons = (stored) =>
  (Array.isArray(stored) ? stored : [])
    .filter((a) => isObject(a) && isText(a.key) && isText(a.url))
    .map((a) => ({
      ...a,
      manifest: normaliseManifest(a.manifest) ?? normaliseManifest({}),
    }))

export const readAddons = async (store, list = ADDONS_KEY) => tidyAddons(await store.read(list))

// Changes a list in one step, so a lookup or an edit running at the same time can't write back
// what it read before. `change` returns the new list, or undefined to leave it as it is.
const updateAddons = (store, list, change) =>
  store.update(list, (stored) => change(tidyAddons(stored)))

// Sets only the given fields of one add-on, if it's still there.
const patchAddon = (store, list, key, fields) =>
  updateAddons(store, list, (addons) => {
    const at = addons.findIndex((a) => a.key === key)
    if (at < 0) return undefined
    addons[at] = { ...addons[at], ...fields }
    return addons
  })

// A device's own add-ons, which only that device uses.
export const ownList = (device) => `watcher:device-addons:${device}`

// Installs the recommended add-ons the first time, so a new site works with nothing done.
// Once the list exists it's the admin's, even if they empty it.
export async function ensureDefaults(deps) {
  if ((await deps.store.read(ADDONS_KEY)) !== null) return
  const wanted = deps.defaults ?? RECOMMENDED.map((r) => r.url)
  const site = { ...deps, list: undefined, limit: undefined }
  for (const url of wanted) await addAddon(url, site).catch(() => {})
}
const keyOf = (address) => createHash('sha256').update(address).digest('hex').slice(0, 16)
export const hostOf = (address) => {
  try {
    return new URL(address).hostname
  } catch {
    return null
  }
}

// When the service last asked each add-on host for a viewer's streams: host -> ms. The source
// checks let a host be while a viewer has just asked it (availability.js hostLimiter), so viewers
// come first and the checks never add to a burst: in this process (sources.js) from here, and in
// the full check's own container from the file noteViewerAsksIn names (written at most once a
// second, hosts asked in the last minute).
const viewerAsks = new Map()
let viewerAsksFile = null
let viewerAsksWritten = -Infinity
export function noteViewerAsksIn(path) {
  viewerAsksFile = path
}
export const lastViewerAsk = (host) => viewerAsks.get(host) ?? null
function noteViewerAsk(address) {
  const host = hostOf(address)
  if (!host) return
  const t = Date.now()
  viewerAsks.set(host, t)
  if (!viewerAsksFile || t - viewerAsksWritten < 1000) return
  viewerAsksWritten = t
  for (const [h, at] of viewerAsks) if (t - at > 60 * 1000) viewerAsks.delete(h)
  try {
    writeFileSync(`${viewerAsksFile}.tmp`, JSON.stringify(Object.fromEntries(viewerAsks)))
    renameSync(`${viewerAsksFile}.tmp`, viewerAsksFile)
  } catch {
    // Only a courtesy to the full check: never in a viewer's way.
  }
}

function warnings(m) {
  const list = []
  if (m.behaviorHints?.p2p) list.push('Uses torrents, which Watcher leaves out.')
  if (m.behaviorHints?.adult) list.push('Marked as adult content.')
  if (!USED.some((r) => supports(m, r, 'movie', 'tt1') || supports(m, r, 'series', 'tt1')))
    list.push('Its ids aren’t IMDb’s, so it won’t match titles here.')
  return list
}

// What the admin page shows. Nothing here reaches viewers.
export const describeAddons = (addons) =>
  addons.map((a) => ({
    key: a.key,
    url: a.url,
    name: addonName(a),
    version: a.manifest.version ?? '',
    description: a.manifest.description ?? '',
    offers: USED.filter((r) => a.manifest.resources.some((e) => nameOf(e) === r)),
    warnings: warnings(a.manifest),
    enabled: a.enabled,
    problem: a.problem ?? null,
    addedAt: a.addedAt,
    checkedAt: a.checkedAt,
    configure: a.manifest.behaviorHints?.configurable
      ? a.url.replace(/manifest\.json.*$/, 'configure')
      : null,
    manifest: a.manifest,
  }))

// The recommended list, marked with what's already in.
export const describeRecommended = (addons) =>
  RECOMMENDED.map((r) => ({
    url: r.url,
    name: r.name,
    note: r.note,
    installed: addons.some((a) => a.url === r.url),
  }))

// Adds an add-on, or replaces the one with the same manifest id (a new setup of the
// same add-on has a new address).
export async function addAddon(input, { store, net, now, list = ADDONS_KEY, limit }) {
  const url = manifestAddress(input)
  let manifest
  try {
    manifest = checkManifest(
      await fetchJson(url.href, { limit: MANIFEST_BYTES, ms: MANIFEST_MS, net })
    )
  } catch (error) {
    if (error instanceof AddonError) throw error
    throw new AddonError('Couldn’t read a manifest from that address.')
  }
  const addon = {
    key: keyOf(url.href),
    url: url.href,
    manifest,
    enabled: true,
    addedAt: now,
    checkedAt: now,
    problem: null,
  }
  let full = false
  await updateAddons(store, list, (addons) => {
    const at = addons.findIndex((a) => a.manifest.id === manifest.id || a.key === addon.key)
    if (at < 0 && limit && addons.length >= limit) {
      full = true
      return undefined
    }
    if (at >= 0) addons[at] = addon
    else addons.push(addon)
    return addons
  })
  if (full) throw new AddonError(`You can have up to ${limit} add-ons. Remove one first.`)
  return addon
}

// Turns add-ons on or off, or removes them.
export async function changeAddons(keys, change, { store, list = ADDONS_KEY }) {
  const chosen = new Set(keys)
  await updateAddons(store, list, (addons) =>
    change === 'remove'
      ? addons.filter((a) => !chosen.has(a.key))
      : addons.map((a) => (chosen.has(a.key) ? { ...a, enabled: change === 'on' } : a))
  )
}

// Moves an add-on to a place in the list, counted from 1, in one step; the order is the order
// viewers see streams in. A place past either end means that end, so a huge number can't keep
// the service busy.
export async function placeAddon(key, position, { store }) {
  await updateAddons(store, ADDONS_KEY, (addons) => {
    const from = addons.findIndex((a) => a.key === key)
    const to = Math.min(Math.max(position, 1), addons.length) - 1
    if (from < 0 || from === to) return undefined
    const [moved] = addons.splice(from, 1)
    addons.splice(to, 0, moved)
    return addons
  })
}

// Looks at an add-on now: its manifest, then a real question, skipping the cache. A manifest
// that no longer passes is kept as it was, with the problem shown.
export async function checkAddon(key, { store, net, now, list = ADDONS_KEY }) {
  const addon = (await readAddons(store, list)).find((a) => a.key === key)
  if (!addon) throw new AddonError('That add-on is gone.')
  const fields = { checkedAt: now, problem: null }
  try {
    const manifest = checkManifest(
      await fetchJson(addon.url, { limit: MANIFEST_BYTES, ms: MANIFEST_MS, net })
    )
    fields.manifest = manifest
    const resource = USED.find((r) => supports(manifest, r, 'movie', TRIAL_ID))
    if (resource) {
      const address = resourceAddress(addon, resource, 'movie', TRIAL_ID)
      await fetchJson(address, { limit: ANSWER_BYTES, ms: ANSWER_MS, net })
    }
  } catch (error) {
    fields.problem = error instanceof AddonError ? error.message : 'Stopped answering.'
  }
  await patchAddon(store, list, key, fields)
  return fields.problem
}

// Refetches manifests that haven't been looked at for a day, so a new version needs
// nothing done. A failed look, or a manifest that no longer passes, keeps what's there and
// tries again the next day. Each is marked as checked first, so lookups at the same time
// don't all fetch it.
export async function refreshAddons({ store, net, now }) {
  const due = (await readAddons(store)).filter((a) => now - a.checkedAt > RECHECK_MS)
  await Promise.all(
    due.map(async (a) => {
      await patchAddon(store, ADDONS_KEY, a.key, { checkedAt: now })
      try {
        const manifest = checkManifest(
          await fetchJson(a.url, { limit: MANIFEST_BYTES, ms: MANIFEST_MS, net })
        )
        await patchAddon(store, ADDONS_KEY, a.key, { manifest })
      } catch {
        // kept as it was
      }
    })
  )
}

const clip = (v) => (isText(v) ? v.slice(0, TEXT) : undefined)

// An address the apps may fetch or open: the scheme allowed, no private host, normalised.
function addressOf(v, schemes) {
  if (!isText(v)) return null
  try {
    const url = new URL(v)
    return schemes.includes(url.protocol) && !isLocalHost(url.hostname) ? url.href : null
  } catch {
    return null
  }
}
const httpsOnly = (v) => addressOf(v, ['https:'])
// Plain http plays too: the apps' player reads it, which a web page couldn't.
const webAddress = (v) => addressOf(v, ['https:', 'http:'])
// A link the apps open in a browser, which they do only for https. Plain http is moved up.
const linkAddress = (v) => {
  const href = webAddress(v)
  return href ? href.replace(/^http:/, 'https:') : null
}
const youTube = (id) => typeof id === 'string' && /^[\w-]{6,20}$/.test(id)
const pathOf = (address) => new URL(address).pathname.toLowerCase()

// The request headers a stream says it needs, which the apps' player sends: only User-Agent,
// Referer and Origin, with visible ASCII values on one line and no commas, as the player takes
// them as one comma-separated list.
export function streamHeaders(s) {
  const asked = s?.behaviorHints?.proxyHeaders?.request
  if (!isObject(asked)) return undefined
  const kept = {}
  for (const [name, value] of Object.entries(asked)) {
    const header = HEADERS[name.toLowerCase()]
    if (!header || header in kept || !isText(value) || value.length > 512) continue
    if (/^[\x20-\x7e]+$/.test(value) && !value.includes(',') && value.trim())
      kept[header] = value.trim()
  }
  return Object.keys(kept).length ? kept : undefined
}

// How the apps can use a stream object: 'file', 'hls' and 'dash' play in the app, and 'link'
// opens elsewhere. Anything else is null: see docs/addons.md. The apps' player reads plain
// http and sends the headers a stream needs, which a web page couldn't.
export function streamKind(s) {
  if (!s || typeof s !== 'object') return null
  const url = webAddress(s.url)
  if (url) {
    if (/\.m3u8($|[?#&/])/i.test(url)) return 'hls'
    return /\.mpd($|[?#&/])/i.test(url) ? 'dash' : 'file'
  }
  if (youTube(s.ytId) || linkAddress(s.externalUrl)) return 'link'
  return null
}

const PLAYS_EVERYWHERE = /\.(mp4|m4v|webm)$/
const HARD_FORMATS = /\b(hevc|[hx]\.?265|10.?bit|av1|dts|truehd|e-?ac-?3|ddp)\b/i

// Whether a browser may fail on a stream, by what the add-on says about it. These are
// tried last.
function uncertain(s) {
  const hints = s.behaviorHints ?? {}
  const words = [s.name, s.title, s.description, hints.filename].filter(isText).join(' ')
  const file = isText(hints.filename) ? hints.filename.toLowerCase() : pathOf(s.url)
  return Boolean(hints.notWebReady) || !PLAYS_EVERYWHERE.test(file) || HARD_FORMATS.test(words)
}

// Why a stream was left out, so the viewer can be told.
function whySkipped(s) {
  if (s?.infoHash) return 'torrent'
  if (s?.nzbUrl || s?.rarUrls || s?.zipUrls || s?.['7zipUrls'] || s?.tgzUrls || s?.tarUrls)
    return 'download'
  const named = [s?.url, s?.externalUrl].find(isText)
  if (named && addressOf(named, ['https:', 'http:']) === null) {
    try {
      if (isLocalHost(new URL(named).hostname)) return 'private'
    } catch {
      // not an address at all
    }
  }
  return 'other'
}

// Stream fields keep their names, so a viewer's page reads the same objects Stremio does.
function cleanStream(s, addon) {
  const kind = streamKind(s)
  if (!kind) return null
  const link =
    kind === 'link'
      ? { externalUrl: youTube(s.ytId) ? `https://www.youtube.com/watch?v=${s.ytId}` : linkAddress(s.externalUrl) }
      : { url: webAddress(s.url) }
  return {
    name: clip(s.name),
    title: clip(s.title),
    description: clip(s.description),
    ...link,
    ...streamMetadata(s),
    ...(kind === 'link' ? {} : { headers: streamHeaders(s) }),
    kind,
    uncertain: kind === 'file' && uncertain(s),
    addon: addonName(addon),
  }
}

// Preserve bounded, useful metadata: quality/bitrate selection must not depend on titles alone.
function streamMetadata(s) {
  const size = s.behaviorHints?.videoSize ?? s.size
  return {
    behaviorHints: {
      bingeGroup: clip(s.behaviorHints?.bingeGroup),
      ...(typeof s.behaviorHints?.filename === 'string' ? { filename: clip(s.behaviorHints.filename) } : {}),
      ...(Number.isSafeInteger(size) && size > 0 ? { videoSize: size } : {}),
    },
  }
}

const sign = (address, secret) =>
  createHmac('sha256', secret).update(`subtitle:${address}`).digest('base64url')

// The address of /api/subtitle for a subtitle file. Signed, so that endpoint fetches
// only what an add-on named, not whatever a viewer asks for.
export const subtitleHref = (address, secret) =>
  `/api/subtitle?u=${Buffer.from(address).toString('base64url')}&s=${sign(address, secret)}`

// `secret`: the key links are signed with, or a list of those accepted (keys.js).
export function readSubtitleHref(params, secret) {
  const address = Buffer.from(params.get('u') ?? '', 'base64url').toString('utf8')
  const given = Buffer.from(params.get('s') ?? '')
  const signedBy = (key) => {
    const expected = Buffer.from(sign(address, key))
    return given.length === expected.length && timingSafeEqual(given, expected)
  }
  return (Array.isArray(secret) ? secret : [secret]).some(signedBy) ? address : null
}

// Two-letter codes, and the other three-letter spelling of some, as the three-letter codes
// subtitle add-ons mostly use, so "en", "EN " and "eng" are one language.
const LANGUAGES = {
  af: 'afr', ar: 'ara', bg: 'bul', bn: 'ben', ca: 'cat', cs: 'cze', da: 'dan', de: 'ger',
  el: 'gre', en: 'eng', es: 'spa', et: 'est', eu: 'baq', fa: 'per', fi: 'fin', fr: 'fre',
  gl: 'glg', gu: 'guj', he: 'heb', hi: 'hin', hr: 'hrv', hu: 'hun', hy: 'arm', id: 'ind',
  is: 'ice', it: 'ita', ja: 'jpn', ka: 'geo', km: 'khm', kn: 'kan', ko: 'kor', lt: 'lit',
  lv: 'lav', mk: 'mac', ml: 'mal', mr: 'mar', ms: 'may', my: 'bur', nb: 'nor', ne: 'nep',
  nl: 'dut', no: 'nor', pa: 'pan', pl: 'pol', pt: 'por', ro: 'rum', ru: 'rus', si: 'sin',
  sk: 'slo', sl: 'slv', sq: 'alb', sr: 'srp', sv: 'swe', sw: 'swa', ta: 'tam', te: 'tel',
  th: 'tha', tl: 'tgl', tr: 'tur', uk: 'ukr', ur: 'urd', vi: 'vie', zh: 'chi',
  ces: 'cze', deu: 'ger', ell: 'gre', eus: 'baq', fas: 'per', fra: 'fre', hye: 'arm',
  isl: 'ice', kat: 'geo', mkd: 'mac', msa: 'may', mya: 'bur', nld: 'dut', ron: 'rum',
  slk: 'slo', sqi: 'alb', zho: 'chi', 'pt-br': 'pob',
}
export function languageOf(v) {
  if (!isText(v)) return null
  const code = v.trim().toLowerCase().replace('_', '-').slice(0, 12)
  if (!/^[a-z]{2,3}(-[a-z0-9]{2,8})?$/.test(code)) return null
  return LANGUAGES[code] ?? LANGUAGES[code.split('-')[0]] ?? code.split('-')[0]
}

// Subtitles the apps can fetch, with at most MAX_SUBTITLES for each language and `room.left`
// in all. `room` is shared by everything that counts towards one cap.
function cleanSubtitles(list, secret, room) {
  const kept = []
  for (const s of Array.isArray(list) ? list : []) {
    if (room.left <= 0) break
    const url = httpsOnly(s?.url)
    const lang = languageOf(s?.lang)
    if (!url || !lang) continue
    room.languages[lang] = (room.languages[lang] ?? 0) + 1
    if (room.languages[lang] > MAX_SUBTITLES) continue
    room.left--
    kept.push({
      id: String(s.id ?? url).slice(0, TEXT),
      url: subtitleHref(url, secret),
      lang,
      label: clip(s.label),
      release: clip(s.subtitleFileName ?? s.movieReleaseName),
    })
  }
  return kept
}
const roomFor = (left) => ({ languages: {}, left })

// One add-on's answer: from the cache if there is one, else from the add-on. `null`
// in the cache can't be told from nothing there, so answers are stored in `{ value }`. A failure
// is kept too, as `{ failed: true }`, for FAILED_CACHE_SECONDS; asking afresh skips both. Asked
// afresh and failing, a good answer kept from before is better than none: it's given, and kept.
// Asks under way, by answer key: a look while an add-on is still asking for the same title (the
// app asking again a second later) waits on that ask rather than starting another.
const asksUnderWay = new Map()

function ask(addon, resource, type, id, cached, deps) {
  if (cached && !deps.fresh) {
    if (cached.failed) return Promise.reject(new AddonError('The add-on failed a moment ago.'))
    return Promise.resolve(cached.value)
  }
  const key = answerKey(addon, resource, type, id)
  const under = asksUnderWay.get(key)
  if (under) return under
  const asked = askNow(addon, resource, type, id, cached, deps, key)
  asksUnderWay.set(key, asked)
  const done = () => {
    if (asksUnderWay.get(key) === asked) asksUnderWay.delete(key)
  }
  asked.then(done, done)
  return asked
}

async function askNow(addon, resource, type, id, cached, deps, key) {
  let answer, list
  try {
    const address = resourceAddress(addon, resource, type, id)
    if (resource === 'stream') noteViewerAsk(address)
    answer = await fetchJson(address, { limit: ANSWER_BYTES, ms: ANSWER_MS, net: deps.net })
    list = answer?.[resource === 'stream' ? 'streams' : 'subtitles']
    if (!Array.isArray(list)) throw new AddonError('The add-on’s answer made no sense.')
  } catch (error) {
    if (cached && !cached.failed) return cached.value
    deps.defer(deps.store.write(key, { failed: true }, FAILED_CACHE_SECONDS))
    throw error
  }
  const wanted = Number(answer.cacheMaxAge)
  const most = resource === 'stream' ? MAX_STREAM_CACHE_SECONDS : MAX_CACHE_SECONDS
  const seconds = !list.length
    ? EMPTY_CACHE_SECONDS
    : wanted > 0
      ? Math.min(wanted, most)
      : CACHE_SECONDS
  const value = list.slice(0, MAX_STREAMS * 4)
  deps.defer(deps.store.write(key, { value }, seconds))
  return value
}

// A stream answer a viewer's look left in the cache, for the daily source check (availability.js),
// which reads it rather than asking again. A failure kept there counts as nothing kept.
export async function cachedStreams(store, addon, type, id) {
  const kept = await store.read(answerKey(addon, 'stream', type, id))
  return kept && !kept.failed && Array.isArray(kept.value) ? kept.value : null
}

// The seconds a Retry-After header asks for (a number, or a date), or null.
export function retryAfterSeconds(value, now = Date.now()) {
  if (!isText(value)) return null
  const text = value.trim()
  if (/^\d+$/.test(text)) return Number(text)
  const at = Date.parse(text)
  return Number.isFinite(at) ? Math.max(0, Math.round((at - now) / 1000)) : null
}

// One add-on's streams for an id, for the daily source check (availability.js): fetched as a
// viewer's look is (the same host checks, size limit and time limit), but nothing is cached and
// the status is kept, so the check can tell an add-on with nothing from one that's busy or down.
//   { streams: [...] }                          an answer, possibly empty
//   { busy: true, retryAfter: seconds | null }  429 or 503: ask again later
//   { error: 'why' }                             anything else: never "nothing to play"
// `stop` (an AbortSignal, optional): the check gave up on this request; it ends at once.
export async function askStreams(addon, type, id, net, now = Date.now, stop = null) {
  let res
  try {
    res = await follow(resourceAddress(addon, 'stream', type, id), { ms: ANSWER_MS, net, stop })
  } catch (error) {
    return { error: error instanceof AddonError ? error.message : 'no answer' }
  }
  if (res.status === 429 || res.status === 503) {
    await drop(res)
    return { busy: true, retryAfter: retryAfterSeconds(res.headers.get('retry-after'), now()) }
  }
  if (!res.ok) {
    await drop(res)
    return { error: `answered ${res.status}` }
  }
  try {
    const answer = JSON.parse((await readBytes(res, ANSWER_BYTES)).toString('utf8').replace(/^﻿/, ''))
    const list = answer?.streams
    if (!Array.isArray(list)) return { error: 'an answer that made no sense' }
    return { streams: list.slice(0, MAX_STREAMS * 4) }
  } catch (error) {
    return { error: error instanceof AddonError ? error.message : 'an unreadable answer' }
  }
}

const seekKey = (address) => `watcher:seek:${keyOf(address)}`
// Files being checked now, so lookups at the same time don't each ask the same host.
const seeking = new Set()

// Marks the first few plain files with what's already known: whether they can seek, and whether
// their host had them. HLS and DASH always can. The answer never waits on a host: a file not
// checked yet counts as unknown, and is checked after the answer has gone, for the next one.
async function markSeeking(streams, deps) {
  const files = streams.filter((s) => s.kind === 'file').slice(0, PROBES)
  if (!files.length) return
  const keys = files.map((s) => seekKey(s.url))
  const known = await deps.store.readMany(keys)
  const unknown = []
  files.forEach((s, i) => {
    if (!known[i]) {
      s.seeks = null
      if (!seeking.has(keys[i])) unknown.push({ url: s.url, key: keys[i] })
      return
    }
    s.seeks = known[i].value
    if (known[i].answers === false) s.answers = false
  })
  if (unknown.length) deps.defer(checkSeeking(unknown, deps))
}

// The seek check itself, each bounded by PROBE_MS. Only what tells something is kept.
async function checkSeeking(files, deps) {
  for (const { key } of files) seeking.add(key)
  await Promise.all(
    files.map(async ({ url, key }) => {
      try {
        const found = await canSeek(url, deps.net)
        if (found.seeks !== null || found.answers === false)
          await deps.store.write(key, { value: found.seeks, answers: found.answers }, PROBE_CACHE_SECONDS)
      } finally {
        seeking.delete(key)
      }
    })
  )
}

// Waits for the stream add-ons until all have answered, or until `grace` after the first one
// with something to play (`plays`), whichever is sooner (with no grace, for all of them). An
// add-on still asking then that `waitFor` names is given until `longer` after that first one,
// and the wait ends as soon as none of those is still asking. Each result is settled as
// Promise.allSettled would; one still asking is left undefined, and goes on alone: its answer,
// or its failure, is kept for the next look by ask().
function settleStreams(asking, grace, plays = () => true, waitFor = () => false, longer = grace) {
  return new Promise((resolve) => {
    const results = []
    let left = asking.length
    let timer = null
    let done = false
    // Past the short grace, waiting only for those `waitFor` names.
    let overtime = false
    const finish = () => {
      if (done) return
      done = true
      clearTimeout(timer)
      resolve(Array.from({ length: asking.length }, (_, i) => results[i]))
    }
    const waiting = () => asking.some((_, i) => results[i] === undefined && waitFor(i))
    const graceOver = () => {
      if (done) return
      if (longer <= grace || !waiting()) return finish()
      overtime = true
      timer = setTimeout(finish, longer - grace)
    }
    const settled = () => {
      if (!--left) finish()
      else if (overtime && !waiting()) finish()
    }
    if (!left) return finish()
    asking.forEach((p, i) =>
      p.then(
        (value) => {
          results[i] = { status: 'fulfilled', value }
          if (grace !== null && timer === null && !done && plays(value, i)) timer = setTimeout(graceOver, grace)
          settled()
        },
        (reason) => {
          results[i] = { status: 'rejected', reason }
          settled()
        }
      )
    )
  })
}

// How each add-on answered when lately asked (key -> [true when it had something to play]),
// counting only answers fetched, not ones read from the cache. In this process only: a restart
// starts each afresh, at the usual grace.
const answerRates = new Map()
function noteAnswer(rates, key, playable) {
  const was = rates.get(key) ?? []
  rates.delete(key)
  rates.set(key, [...was, playable].slice(-RATE_ANSWERS))
  if (rates.size > RATE_ADDONS) rates.delete(rates.keys().next().value)
}
// Whether an add-on has answered with something to play in most of its latest answers.
export function answersMostly(rates, key) {
  const was = rates.get(key) ?? []
  return was.length >= RATE_LEAST && was.filter(Boolean).length / was.length >= RATE_MOST
}

// The add-on names an app gives as lately played from (`played`, repeated), a few at most.
export const playedFrom = (params) =>
  new Set(
    params
      .getAll('played')
      .map((n) => plainText(n, NAME))
      .filter(Boolean)
      .slice(0, MAX_PLAYED)
  )

// Whether an add-on's answer holds something the apps play: a web copy, or a torrent the admin
// approved or trusts this add-on for. Links to open elsewhere and torrents still waiting for
// review don't count, so an add-on answering only those at once doesn't cut the others short.
// The daily source check (availability.js) counts a title playable by the same rule.
export function playableIn(value, addon, deps) {
  if (!Array.isArray(value)) return false
  return value.some((s) => {
    if (isHash(s?.infoHash) && !s.url) {
      if (!deps.torrents) return false
      const decision = deps.torrents.decisionOf(s.infoHash)?.decision
      return decision === 'approved' || (!!deps.torrents.trustOf(addon.key) && decision !== 'rejected')
    }
    const kind = streamKind(s)
    return !!kind && kind !== 'link'
  })
}

// The seek check is a hint, not a filter: copies that can't skip ahead go after those that can
// or weren't checked, and copies whose host didn't have them after those, each keeping the
// add-ons' own order. They're still offered: a host can be back by the time someone plays.
export function rankBySeeking(streams) {
  const weight = (s) => (s.answers === false ? 2 : s.seeks === false ? 1 : 0)
  return streams
    .map((s, i) => [s, i])
    .sort(([a, i], [b, j]) => weight(a) - weight(b) || i - j)
    .map(([s]) => s)
}

// Add-ons whose catalogues can be searched, by Stremio's `extra` field (or its older
// `extraSupported`), which normaliseManifest folds together. One add-on with an odd
// manifest is passed over, not allowed to stop the search.
function searchers(addons, type) {
  const list = []
  for (const a of addons) {
    try {
      if (!a.enabled) continue
      const catalogs = a.manifest.catalogs.filter((c) => [type, 'anime'].includes(c.type))
      if (catalogs.length) list.push({ url: a.url, catalogs })
    } catch {
      // skipped
    }
  }
  return list
}

const nameKey = (text) =>
  String(text ?? '')
    .normalize('NFKD')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, '')

// Whether a search result is this title: the same name, and within a year of its date.
function sameTitle(meta, names, year) {
  const wanted = names.map(nameKey)
  if (!wanted.includes(nameKey(meta?.name))) return false
  const released = Number(String(meta.releaseInfo ?? meta.year ?? '').slice(0, 4))
  return !year || !released || Math.abs(released - year) <= 1
}

// Looks a title up by name. Gives the id add-ons know it by, preferring IMDb's, or null.
// Cinemeta, Stremio's own, needs no installing and gives IMDb ids, as every add-on here
// understands those. The shared cache comes only from it and the shared add-ons. Someone
// whose own add-ons can search gets a cache of their own, so their add-ons decide nothing
// for anyone else.
export async function findByName(type, names, year, deps) {
  const own = deps.list ? searchers(await readAddons(deps.store, deps.list), type) : []
  const scope = own.length ? deps.list : 'shared'
  const key = `watcher:found:${keyOf([scope, type, year, ...names].join('|'))}`
  const known = await deps.store.read(key)
  if (known && !deps.fresh) return known.id
  const everyone = [
    { url: CINEMETA, catalogs: [{ type, id: 'top' }] },
    ...searchers(await readAddons(deps.store), type),
  ]
  const asks = [...everyone, ...own].flatMap(({ url, catalogs }) =>
    catalogs.flatMap((c) => names.map((name) => catalogAddress(url, c.type, c.id, name)))
  )
  const found = await Promise.allSettled(
    asks
      .slice(0, MAX_SEARCHES)
      .map((address) => fetchJson(address, { limit: ANSWER_BYTES, ms: ANSWER_MS, net: deps.net }))
  )
  const ids = found
    .flatMap((r) => (r.status === 'fulfilled' && Array.isArray(r.value?.metas) ? r.value.metas : []))
    .filter((meta) => isText(meta?.id) && TITLE_ID.test(meta.id) && sameTitle(meta, names, year))
    .map((meta) => meta.id)
  const id = ids.find((m) => /^tt\d+$/.test(m)) ?? ids[0] ?? null
  deps.defer(deps.store.write(key, { id }, id ? FOUND_SECONDS : NOT_FOUND_SECONDS))
  return id
}

// A torrent from an add-on, as a stream the apps play, if the admin allows it. Only shared
// add-ons, which the admin installs, put torrents up for review. A torrent from someone's own
// add-on is never recorded, and plays only when the admin trusts that exact add-on.
function torrentStream(s, addon, shared, type, id, deps) {
  if (!deps.torrents) return null
  const fileIdx =
    Number.isInteger(s.fileIdx) && s.fileIdx >= 0 && s.fileIdx < MAX_FILE_IDX ? s.fileIdx : null
  const trust = deps.torrents.trustOf(addon.key)
  const said = shared
    ? deps.torrents.offered({
        hash: s.infoHash,
        name: [s.name, s.title ?? s.description].filter(isText).join(' ').replace(/\s+/g, ' '),
        addon: addonName(addon),
        addonKey: addon.key,
        addonHost: hostOf(addon.url),
        offeredBy: deps.user ?? null,
        type,
        videoId: id,
        fileIdx,
        sources: s.sources,
      })
    : deps.torrents.decisionOf(s.infoHash)
  const approved = shared && said?.decision === 'approved'
  if (!approved && !(trust && said?.decision !== 'rejected')) return null
  const hash = s.infoHash.toLowerCase()
  const trackers = trackersOf(s.sources)
  return {
    name: clip(s.name),
    title: clip(s.title),
    description: clip(s.description),
    url: `magnet:?xt=urn:btih:${hash}${trackers.map((t) => `&tr=${encodeURIComponent(t)}`).join('')}`,
    fileIdx,
    licence: approved ? said.licence : trust.licence,
    ...streamMetadata(s),
    kind: 'torrent',
    uncertain: false,
    addon: addonName(addon),
    subtitles: [],
  }
}

// Every enabled add-on that supports this id, asked at once. One failing, or answering
// something odd, costs only its own answers. The add-ons' first failure or recovery is
// noted for the admin page. The answer comes once the stream add-ons have answered, or GRACE_MS
// after the first with streams (all of them, asked afresh). Subtitle add-ons are waited for too,
// unless `deps.apart` says the app asks for them on their own (gatherSubtitles).
export const gather = (type, id, deps) =>
  collect(type, id, deps, deps.apart ? ['stream'] : USED)

// Only the subtitle add-ons' answers, which an app asks for beside the streams.
export async function gatherSubtitles(type, id, deps) {
  const { subtitles, failed } = await collect(type, id, deps, ['subtitles'])
  return { subtitles, failed }
}

async function collect(type, id, deps, resources) {
  // A new service installs its add-ons on the first look, so that one finds streams too.
  let addons = await readAddons(deps.store)
  if (!addons.length && (await deps.store.read(ADDONS_KEY)) === null) {
    await ensureDefaults(deps)
    addons = await readAddons(deps.store)
  }
  const own = deps.list ? await readAddons(deps.store, deps.list) : []
  // Only a shared add-on can be trusted with torrents: the admin installs those.
  const shared = new Set(addons.map((a) => a.key))
  const failed = new Set()
  const jobs = []
  for (const addon of [...addons, ...own.filter((o) => !shared.has(o.key))]) {
    if (!addon.enabled) continue
    try {
      for (const resource of resources)
        if (supports(addon.manifest, resource, type, id)) jobs.push({ addon, resource })
    } catch {
      failed.add(addon)
    }
  }
  const cached = jobs.length
    ? await deps.store.readMany(jobs.map((j) => answerKey(j.addon, j.resource, type, id)))
    : []
  const asking = jobs.map((j, i) => ask(j.addon, j.resource, type, id, cached[i], deps))
  const of = (resource) => asking.filter((_, i) => jobs[i].resource === resource)
  // Asked afresh (the cache passed over) keeps the grace too: an add-on still asking after it goes
  // on alone, and its answer is kept for the next look.
  const grace = deps.grace ?? GRACE_MS
  const streamJobs = jobs.filter((j) => j.resource === 'stream')
  // Each answer fetched counts towards its add-on's rate, whenever it comes.
  const rates = deps.rates ?? answerRates
  of('stream').forEach((p, i) => {
    const { addon } = streamJobs[i]
    const at = jobs.indexOf(streamJobs[i])
    if (cached[at] && !deps.fresh) return
    p.then(
      (value) => noteAnswer(rates, addon.key, playableIn(value, addon, deps)),
      () => noteAnswer(rates, addon.key, false)
    )
  })
  const played = deps.played ?? new Set()
  const relied = streamJobs.map(({ addon }) => played.has(addonName(addon)) || answersMostly(rates, addon.key))
  const [streamsIn, subtitlesIn] = await Promise.all([
    settleStreams(
      of('stream'),
      grace,
      (value, i) => playableIn(value, streamJobs[i].addon, deps),
      (i) => relied[i],
      deps.longGrace ?? LONG_GRACE_MS
    ),
    Promise.allSettled(of('subtitles')),
  ])
  // Back in the jobs' order. A stream add-on still asking past the grace is undefined: neither
  // failed nor working.
  const settled = jobs.map((j) => (j.resource === 'stream' ? streamsIn : subtitlesIn).shift())

  const streams = []
  const subtitles = []
  const answerRoom = roomFor(MAX_ANSWER_SUBTITLES)
  let skipped = 0
  const skippedWhy = {}
  settled.forEach((result, i) => {
    const { addon, resource } = jobs[i]
    if (!result) return
    if (result.status === 'rejected') return failed.add(addon)
    // Kept apart until the whole answer has been read, so a fault drops all of this add-on's.
    const found = []
    const left = {}
    try {
      if (resource === 'subtitles') {
        subtitles.push(...cleanSubtitles(result.value, deps.secret, answerRoom))
        return
      }
      for (const s of result.value) {
        const room = found.length < MAX_STREAMS
        // A torrent plays only once the admin has approved it, with the licence that makes it
        // legal. Until then it waits in the admin's list and is left out.
        const torrent =
          room && isHash(s?.infoHash) && !s.url
            ? torrentStream(s, addon, shared.has(addon.key), type, id, deps)
            : null
        const clean = torrent ?? (room ? cleanStream(s, addon) : null)
        if (!clean) {
          const why = room ? whySkipped(s) : 'other'
          left[why] = (left[why] ?? 0) + 1
        } else if (![...streams, ...found].some((o) => o.url && o.url === clean.url)) {
          found.push(torrent ?? { ...clean, subtitles: cleanSubtitles(s.subtitles, deps.secret, roomFor(MAX_STREAM_SUBTITLES)) })
        }
      }
    } catch {
      return failed.add(addon)
    }
    streams.push(...found)
    for (const [why, n] of Object.entries(left)) {
      skipped += n
      skippedWhy[why] = (skippedWhy[why] ?? 0) + n
    }
  })

  const worked = new Set(
    jobs.filter((_, i) => settled[i]?.status === 'fulfilled' && !failed.has(jobs[i].addon)).map((j) => j.addon)
  )
  for (const a of addons) {
    if (failed.has(a) && !a.problem)
      deps.defer(patchAddon(deps.store, ADDONS_KEY, a.key, { problem: 'Stopped answering.' }))
    else if (worked.has(a) && a.problem) deps.defer(patchAddon(deps.store, ADDONS_KEY, a.key, { problem: null }))
  }
  await markSeeking(streams, deps)
  deps.defer(refreshAddons(deps))
  return {
    streams: rankBySeeking(streams),
    subtitles,
    skipped,
    skippedWhy,
    failed: [...failed].map(addonName),
    pending: jobs.filter((job, i) => job.resource === 'stream' && !settled[i]).length,
  }
}

const decode = (bytes) => {
  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(bytes)
  } catch {
    return new TextDecoder('windows-1252').decode(bytes)
  }
}

// WebVTT from a subtitle file; null for what the player can't read.
export const toWebVtt = (bytes) => textToVtt(decode(bytes))
