// A client for Stremio add-ons (see docs/addons.md). Manifests, routes, ids and answers
// are Stremio's own; what's here is only reading them, and fetching them safely. The
// fetching is the risky part: the addresses come from outside, and this server would
// otherwise reach whatever they name.

import { isHash, trackersOf } from './torrents.js'
import { createHash, createHmac, timingSafeEqual } from 'node:crypto'
import { lookup as dnsLookup } from 'node:dns/promises'
import { isIP } from 'node:net'
import { textToVtt } from './vtt.js'

const REDIRECTS = 3
const MANIFEST_BYTES = 512 * 1024
const ANSWER_BYTES = 1024 * 1024
const MANIFEST_MS = 8000
const ANSWER_MS = 10000 // some add-ons search as they're asked
const CACHE_SECONDS = 5 * 60 // stream addresses expire, so briefly unless an add-on says more
const MAX_CACHE_SECONDS = 60 * 60
const EMPTY_CACHE_SECONDS = 60 // an add-on with nothing yet may be still searching
const MAX_STREAMS = 50 // from each add-on
const MAX_SUBTITLES = 8 // for each language
const TEXT = 200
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

// IPv4 as a number, or null.
function ipv4(address) {
  const parts = address.split('.').map(Number)
  if (parts.length !== 4 || parts.some((p) => !Number.isInteger(p) || p < 0 || p > 255)) return null
  return parts.reduce((n, p) => n * 256 + p, 0)
}
const inRange = (n, base, bits) => {
  const size = 2 ** (32 - bits)
  return n >= ipv4(base) && n < ipv4(base) + size
}
const PRIVATE_V4 = [
  ['0.0.0.0', 8],
  ['10.0.0.0', 8],
  ['100.64.0.0', 10],
  ['127.0.0.0', 8],
  ['169.254.0.0', 16],
  ['172.16.0.0', 12],
  ['192.0.0.0', 24],
  ['192.168.0.0', 16],
  ['198.18.0.0', 15],
  ['224.0.0.0', 4],
  ['240.0.0.0', 4],
]

export function isPrivateAddress(address) {
  const v4 = ipv4(address)
  if (v4 !== null) return PRIVATE_V4.some(([base, bits]) => inRange(v4, base, bits))
  const lower = address.toLowerCase()
  const mapped = lower.match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/)
  if (mapped) return isPrivateAddress(mapped[1])
  // Refuses the forms of a mapped address written in hex, too.
  return (
    lower === '::' ||
    lower === '::1' ||
    lower.startsWith('::ffff:') ||
    /^f[cd]/.test(lower) ||
    /^fe[89ab]/.test(lower) ||
    lower.startsWith('ff')
  )
}

async function checkHost(url, lookup) {
  if (url.protocol !== 'https:' || url.username || url.password)
    throw new AddonError('Only plain https addresses work.')
  const host = url.hostname.replace(/^\[|\]$/g, '')
  const found = isIP(host) ? [{ address: host }] : await lookup(host, { all: true })
  if (!found.length || found.some((f) => isPrivateAddress(f.address)))
    throw new AddonError('That address points somewhere private.')
}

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

// Fetches `address`, checking the host again at every redirect.
async function follow(address, { ms, net = {}, headers }) {
  const get = net.fetch ?? fetch
  const lookup = net.lookup ?? dnsLookup
  const signal = AbortSignal.timeout(ms)
  let url = new URL(address)
  for (let hop = 0; hop <= REDIRECTS; hop++) {
    await checkHost(url, lookup)
    const res = await get(url.href, { redirect: 'manual', signal, headers })
    if (res.status < 300 || res.status >= 400) return res
    const next = res.headers.get('location')
    if (!next) throw new AddonError('The add-on answered with a broken redirect.')
    url = new URL(next, url)
  }
  throw new AddonError('The add-on redirected too many times.')
}

export async function fetchSafely(address, { limit, ms, net }) {
  const res = await follow(address, { ms, net })
  if (!res.ok) throw new AddonError(`The add-on answered ${res.status}.`)
  return readBytes(res, limit)
}

// Whether a host lets a player jump around a file. Without it, a seek goes back to the
// start. Null when the check itself tells nothing.
async function canSeek(address, net) {
  try {
    const res = await follow(address, { ms: PROBE_MS, net, headers: { Range: 'bytes=0-0' } })
    await res.body?.cancel()
    return res.status === 206 ? true : res.status === 200 ? false : null
  } catch {
    return null
  }
}

const fetchJson = async (address, options) =>
  JSON.parse((await fetchSafely(address, options)).toString('utf8'))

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
  if (!url.pathname.endsWith('/manifest.json'))
    throw new AddonError('The address should end in /manifest.json.')
  url.hash = ''
  return url
}

const isText = (v) => typeof v === 'string' && v.length > 0
const nameOf = (r) => (typeof r === 'string' ? r : r?.name)

function checkManifest(m) {
  if (!m || typeof m !== 'object') throw new AddonError('That isn’t a manifest.')
  if (!isText(m.id) || !isText(m.name) || !isText(m.version))
    throw new AddonError('The manifest has no id, name or version.')
  if (!Array.isArray(m.resources) || !Array.isArray(m.types))
    throw new AddonError('The manifest lists no resources or types.')
  if (m.behaviorHints?.configurationRequired)
    throw new AddonError(
      'This add-on needs setting up first. Open its /configure page, then paste the address it gives you.'
    )
  if (!m.resources.some((r) => USED.includes(nameOf(r))))
    throw new AddonError('It offers no streams or subtitles, so Watcher has no use for it.')
  return m
}

// Stremio's own rule for whether an add-on should be asked: a resource may narrow
// the manifest's `types` and `idPrefixes`, and with no prefixes every id matches.
export function supports(manifest, resource, type, id) {
  const entry = manifest.resources.find((r) => nameOf(r) === resource)
  if (!entry) return false
  const types = entry.types ?? manifest.types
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

export const readAddons = async (store, list = ADDONS_KEY) => (await store.read(list)) ?? []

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
const saveAddons = (store, addons, list = ADDONS_KEY) => store.write(list, addons)
const keyOf = (address) => createHash('sha256').update(address).digest('hex').slice(0, 16)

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
    name: a.manifest.name,
    version: a.manifest.version,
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
export async function addAddon(input, { store, net, now, list, limit }) {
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
  const addons = await readAddons(store, list)
  const at = addons.findIndex((a) => a.manifest.id === manifest.id || a.key === addon.key)
  if (at < 0 && limit && addons.length >= limit)
    throw new AddonError(`You can have up to ${limit} add-ons. Remove one first.`)
  if (at >= 0) addons[at] = addon
  else addons.push(addon)
  await saveAddons(store, addons, list)
  return addon
}

// Turns add-ons on or off, or removes them.
export async function changeAddons(keys, change, { store, list }) {
  const addons = await readAddons(store, list)
  const chosen = new Set(keys)
  const next =
    change === 'remove'
      ? addons.filter((a) => !chosen.has(a.key))
      : addons.map((a) => (chosen.has(a.key) ? { ...a, enabled: change === 'on' } : a))
  await saveAddons(store, next, list)
}

// Moves an add-on up (-1) or down (1). The order is the order viewers see streams in.
export async function moveAddon(key, by, { store }) {
  const addons = await readAddons(store)
  const from = addons.findIndex((a) => a.key === key)
  const to = from + by
  if (from < 0 || to < 0 || to >= addons.length) return
  ;[addons[from], addons[to]] = [addons[to], addons[from]]
  await saveAddons(store, addons)
}

// Looks at an add-on now: its manifest, then a real question, skipping the cache.
export async function checkAddon(key, { store, net, now, list }) {
  const addons = await readAddons(store, list)
  const addon = addons.find((a) => a.key === key)
  if (!addon) throw new AddonError('That add-on is gone.')
  addon.checkedAt = now
  try {
    addon.manifest = checkManifest(
      await fetchJson(addon.url, { limit: MANIFEST_BYTES, ms: MANIFEST_MS, net })
    )
    const resource = USED.find((r) => supports(addon.manifest, r, 'movie', TRIAL_ID))
    if (resource) {
      const address = resourceAddress(addon, resource, 'movie', TRIAL_ID)
      await fetchJson(address, { limit: ANSWER_BYTES, ms: ANSWER_MS, net })
    }
    addon.problem = null
  } catch (error) {
    addon.problem = error instanceof AddonError ? error.message : 'Stopped answering.'
  }
  await saveAddons(store, addons, list)
  return addon.problem
}

// Refetches manifests that haven't been looked at for a day, so a new version needs
// nothing done. A failed look keeps what's there and tries again the next day.
export async function refreshAddons({ store, net, now }) {
  const addons = await readAddons(store)
  const due = addons.filter((a) => now - a.checkedAt > RECHECK_MS)
  if (!due.length) return
  await Promise.all(
    due.map(async (a) => {
      a.checkedAt = now
      try {
        a.manifest = checkManifest(
          await fetchJson(a.url, { limit: MANIFEST_BYTES, ms: MANIFEST_MS, net })
        )
      } catch {
        // kept as it was
      }
    })
  )
  await saveAddons(store, addons)
}

const clip = (v) => (isText(v) ? v.slice(0, TEXT) : undefined)
const httpsOnly = (v) => {
  if (!isText(v)) return null
  try {
    return new URL(v).protocol === 'https:' ? v : null
  } catch {
    return null
  }
}
const pathOf = (address) => new URL(address).pathname.toLowerCase()

const webAddress = (v) => {
  if (!isText(v)) return null
  try {
    return ['https:', 'http:'].includes(new URL(v).protocol) ? v : null
  } catch {
    return null
  }
}

// The request headers a stream says it needs, which the apps' player sends. Only plain
// names and single-line values, as the player takes them as one comma-separated list.
export function streamHeaders(s) {
  const asked = s?.behaviorHints?.proxyHeaders?.request
  if (!asked || typeof asked !== 'object') return undefined
  const kept = Object.entries(asked)
    .filter(([k, v]) => /^[A-Za-z0-9-]{1,64}$/.test(k) && isText(v) && v.length <= 512)
    .filter(([, v]) => !/[\r\n,]/.test(v))
    .slice(0, 8)
  return kept.length ? Object.fromEntries(kept) : undefined
}

// How the apps can use a stream object: 'file', 'hls' and 'dash' play in the app, and 'link'
// opens elsewhere. Anything else is null: see docs/addons.md. The apps' player reads plain
// http and sends the headers a stream needs, which a web page couldn't.
export function streamKind(s) {
  if (!s || typeof s !== 'object') return null
  if (webAddress(s.url)) {
    if (/\.m3u8($|[?#&/])/i.test(s.url)) return 'hls'
    return /\.mpd($|[?#&/])/i.test(s.url) ? 'dash' : 'file'
  }
  if (typeof s.ytId === 'string' && /^[\w-]{6,20}$/.test(s.ytId)) return 'link'
  if (httpsOnly(s.externalUrl) || /^http:/i.test(s.externalUrl ?? '')) return 'link'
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
  return 'other'
}

// Stream fields keep their names, so a viewer's page reads the same objects Stremio does.
function cleanStream(s, addon) {
  const kind = streamKind(s)
  if (!kind) return null
  const external = s.ytId ? `https://www.youtube.com/watch?v=${s.ytId}` : s.externalUrl
  return {
    name: clip(s.name),
    title: clip(s.title),
    description: clip(s.description),
    ...(kind === 'link' ? { externalUrl: external } : { url: s.url }),
    behaviorHints: { bingeGroup: clip(s.behaviorHints?.bingeGroup) },
    ...(kind === 'link' ? {} : { headers: streamHeaders(s) }),
    kind,
    uncertain: kind === 'file' && uncertain(s),
    addon: addon.manifest.name,
  }
}

const sign = (address, secret) =>
  createHmac('sha256', secret).update(`subtitle:${address}`).digest('base64url')

// The address of /api/subtitle for a subtitle file. Signed, so that endpoint fetches
// only what an add-on named, not whatever a viewer asks for.
export const subtitleHref = (address, secret) =>
  `/api/subtitle?u=${Buffer.from(address).toString('base64url')}&s=${sign(address, secret)}`

export function readSubtitleHref(params, secret) {
  const address = Buffer.from(params.get('u') ?? '', 'base64url').toString('utf8')
  const given = Buffer.from(params.get('s') ?? '')
  const expected = Buffer.from(sign(address, secret))
  return given.length === expected.length && timingSafeEqual(given, expected) ? address : null
}

function cleanSubtitles(list, secret) {
  const perLanguage = {}
  const kept = []
  for (const s of Array.isArray(list) ? list : []) {
    const url = httpsOnly(s?.url)
    if (!url || !isText(s.lang)) continue
    perLanguage[s.lang] = (perLanguage[s.lang] ?? 0) + 1
    if (perLanguage[s.lang] > MAX_SUBTITLES) continue
    kept.push({
      id: String(s.id ?? url).slice(0, TEXT),
      url: subtitleHref(url, secret),
      lang: s.lang.slice(0, 12),
      label: clip(s.label),
      release: clip(s.subtitleFileName ?? s.movieReleaseName),
    })
  }
  return kept
}

// One add-on's answer: from the cache if there is one, else from the add-on. `null`
// in the cache can't be told from nothing there, so answers are stored in `{ value }`.
async function ask(addon, resource, type, id, cached, deps) {
  if (cached && !deps.fresh) return cached.value
  const address = resourceAddress(addon, resource, type, id)
  const answer = await fetchJson(address, { limit: ANSWER_BYTES, ms: ANSWER_MS, net: deps.net })
  const list = answer?.[resource === 'stream' ? 'streams' : 'subtitles']
  if (!Array.isArray(list)) throw new AddonError('The add-on’s answer made no sense.')
  const wanted = Number(answer.cacheMaxAge)
  const seconds = !list.length
    ? EMPTY_CACHE_SECONDS
    : wanted > 0
      ? Math.min(wanted, MAX_CACHE_SECONDS)
      : CACHE_SECONDS
  const value = list.slice(0, MAX_STREAMS * 4)
  deps.defer(deps.store.write(answerKey(addon, resource, type, id), { value }, seconds))
  return value
}

// Marks the first few plain files with whether they can seek, so those that can come
// first. HLS and DASH always can.
async function markSeeking(streams, deps) {
  const files = streams.filter((s) => s.kind === 'file').slice(0, PROBES)
  if (!files.length) return
  const keys = files.map((s) => `watcher:seek:${keyOf(s.url)}`)
  const known = await deps.store.readMany(keys)
  await Promise.all(
    files.map(async (s, i) => {
      s.seeks = known[i]?.value ?? (await canSeek(s.url, deps.net))
      if (!known[i] && s.seeks !== null)
        deps.defer(deps.store.write(keys[i], { value: s.seeks }, PROBE_CACHE_SECONDS))
    })
  )
}

// Add-ons whose catalogues can be searched, by Stremio's `extra` field (or its older
// `extraSupported`), and Cinemeta, Stremio's own, which needs no installing and gives
// IMDb ids, as every add-on here understands those.
function searchers(addons, type) {
  const list = [{ url: CINEMETA, catalogs: [{ type, id: 'top' }] }]
  for (const a of addons) {
    if (!a.enabled) continue
    const catalogs = (a.manifest.catalogs ?? []).filter(
      (c) =>
        [type, 'anime'].includes(c.type) &&
        (c.extra?.some((e) => e.name === 'search') || c.extraSupported?.includes('search'))
    )
    if (catalogs.length) list.push({ url: a.url, catalogs })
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
export async function findByName(type, names, year, deps) {
  const key = `watcher:found:${keyOf([type, year, ...names].join('|'))}`
  const known = await deps.store.read(key)
  if (known && !deps.fresh) return known.id
  const addons = [
    ...(await readAddons(deps.store)),
    ...(deps.list ? await readAddons(deps.store, deps.list) : []),
  ]
  const asks = searchers(addons, type).flatMap(({ url, catalogs }) =>
    catalogs.flatMap((c) => names.map((name) => catalogAddress(url, c.type, c.id, name)))
  )
  const found = await Promise.allSettled(
    asks
      .slice(0, MAX_SEARCHES)
      .map((address) => fetchJson(address, { limit: ANSWER_BYTES, ms: ANSWER_MS, net: deps.net }))
  )
  const ids = found
    .flatMap((r) => (r.status === 'fulfilled' ? (r.value?.metas ?? []) : []))
    .filter((meta) => sameTitle(meta, names, year) && isText(meta.id))
    .map((meta) => meta.id)
  const id = ids.find((m) => /^tt\d+$/.test(m)) ?? ids[0] ?? null
  deps.defer(deps.store.write(key, { id }, id ? FOUND_SECONDS : NOT_FOUND_SECONDS))
  return id
}

// Every enabled add-on that supports this id, asked at once. One failing costs only
// its own answers. The add-ons' first failure or recovery is noted for the admin page.
export async function gather(type, id, deps) {
  // A new service installs its add-ons on the first look, so that one finds streams too.
  let addons = await readAddons(deps.store)
  if (!addons.length && (await deps.store.read(ADDONS_KEY)) === null) {
    await ensureDefaults(deps)
    addons = await readAddons(deps.store)
  }
  const own = deps.list ? await readAddons(deps.store, deps.list) : []
  // Only a shared add-on can be trusted with torrents: the admin installs those.
  const shared = new Set(addons.map((a) => a.key))
  const jobs = [...addons, ...own.filter((o) => !addons.some((a) => a.key === o.key))]
    .filter((a) => a.enabled)
    .flatMap((addon) =>
      USED.filter((r) => supports(addon.manifest, r, type, id)).map((resource) => ({
        addon,
        resource,
      }))
    )
  const cached = jobs.length
    ? await deps.store.readMany(jobs.map((j) => answerKey(j.addon, j.resource, type, id)))
    : []
  const settled = await Promise.allSettled(
    jobs.map((j, i) => ask(j.addon, j.resource, type, id, cached[i], deps))
  )

  const streams = []
  const subtitles = []
  const failed = new Set()
  let skipped = 0
  const skippedWhy = {}
  settled.forEach((result, i) => {
    const { addon, resource } = jobs[i]
    if (result.status === 'rejected') return failed.add(addon)
    if (resource === 'subtitles')
      return subtitles.push(...cleanSubtitles(result.value, deps.secret))
    let taken = 0
    for (const s of result.value) {
      // A torrent plays only once the admin has approved it, with the licence that makes it
      // legal. Until then it waits in the admin's list and is left out.
      if (isHash(s?.infoHash) && !s.url) {
        const said = deps.torrents?.offered({
          hash: s.infoHash,
          name: [s.name, s.title ?? s.description].filter(isText).join(' ').replace(/\s+/g, ' '),
          addon: addon.manifest.name,
          type,
          videoId: id,
          fileIdx: s.fileIdx,
          sources: s.sources,
        })
        const trusted = shared.has(addon.key) ? deps.torrents?.trustOf(addon.key) : null
        const allowed = said?.decision === 'approved' || (trusted && said?.decision !== 'rejected')
        if (allowed && taken < MAX_STREAMS) {
          const hash = s.infoHash.toLowerCase()
          const trackers = trackersOf(s.sources)
          streams.push({
            name: clip(s.name),
            title: clip(s.title),
            description: clip(s.description),
            url: `magnet:?xt=urn:btih:${hash}${trackers.map((t) => `&tr=${encodeURIComponent(t)}`).join('')}`,
            fileIdx: Number.isInteger(s.fileIdx) ? s.fileIdx : null,
            licence: said.decision === 'approved' ? said.licence : trusted.licence,
            behaviorHints: { bingeGroup: clip(s.behaviorHints?.bingeGroup) },
            kind: 'torrent',
            uncertain: false,
            addon: addon.manifest.name,
            subtitles: [],
          })
          taken++
          continue
        }
      }
      const clean = taken < MAX_STREAMS ? cleanStream(s, addon) : null
      if (!clean) {
        skipped++
        const why = taken < MAX_STREAMS ? whySkipped(s) : 'other'
        skippedWhy[why] = (skippedWhy[why] ?? 0) + 1
      } else if (!streams.some((o) => o.url && o.url === clean.url)) {
        streams.push({ ...clean, subtitles: cleanSubtitles(s.subtitles, deps.secret) })
        taken++
      }
    }
  })

  const worked = new Set(
    jobs.filter((_, i) => settled[i].status === 'fulfilled').map((j) => j.addon)
  )
  const changed = addons.filter(
    (a) => (failed.has(a) && !a.problem) || (worked.has(a) && !failed.has(a) && a.problem)
  )
  if (changed.length) {
    for (const a of changed) a.problem = failed.has(a) ? 'Stopped answering.' : null
    deps.defer(saveAddons(deps.store, addons))
  }
  await markSeeking(streams, deps)
  deps.defer(refreshAddons(deps))
  return {
    streams,
    subtitles,
    skipped,
    skippedWhy,
    failed: [...failed].map((a) => a.manifest.name),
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
