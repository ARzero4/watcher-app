// Starts the two listeners: the apps' API, which nginx exposes, and the admin API, which only
// the SSH tunnel reaches. Refuses to start without its secrets.
import { randomBytes } from 'node:crypto'
import { dirname, join } from 'node:path'
import { createServer } from 'node:http'
import { Readable } from 'node:stream'
import { pipeline } from 'node:stream/promises'

import { accounts as makeAccounts, usernameOf } from './accounts.js'
import { noteViewerAsksIn } from './addons.js'
import { adminApi } from './admin.js'
import { openDb } from './db.js'
import { CHECK_EVERY_MS, hiddenTitles } from './hidden.js'
import { keysFrom } from './keys.js'
import { titleRequests } from './requests.js'
import { resultsState } from './results.js'
import { servedCatalogue } from './served.js'
import { shareLinks } from './shares.js'
import { sourceChecks } from './sources.js'
import { liveHub } from './together.js'
import { torrentLedger } from './torrents.js'
import { viewerApi } from './viewer.js'

const MIN_SECRET = 32
const TIDY_MS = 60 * 60 * 1000
const MAX_REQUEST = 3 * 1024 * 1024

export function build(env, net, clock = Date.now) {
  const secret = env.WATCHER_TOKEN_SECRET ?? ''
  const adminToken = env.WATCHER_DASHBOARD_SERVICE_TOKEN ?? ''
  if (secret.length < MIN_SECRET || adminToken.length < MIN_SECRET)
    throw new Error('WATCHER_TOKEN_SECRET and WATCHER_DASHBOARD_SERVICE_TOKEN must each be 32+ characters')
  const config = {
    secret,
    adminToken,
    // What deploy.ps1 built (the release and its commit, baked into the image, deploy.sh), else
    // api.env's WATCHER_VERSION from before that.
    version: env.WATCHER_BUILD || env.WATCHER_VERSION || 'dev',
    catalogue: env.WATCHER_CATALOGUE ?? '/data/catalogue',
    art: env.WATCHER_ART ?? '/data/art',
    // TMDB posters kept for phones that can't reach TMDB well.
    posters: env.WATCHER_POSTERS ?? '/data/posters',
    // No new picture is fetched while the disk has less than this free (viewer.js).
    picturesMinFree: Number(env.WATCHER_PICTURES_MIN_FREE_MB ?? 2048) * 1024 ** 2,
    // The pause between skip-time requests to IntroDB (segments.js).
    segmentGap: Number(env.WATCHER_SEGMENT_GAP ?? 600),
    // Usernames, comma-separated, whose hand-marked skip times (or sure matches) are served at
    // once, with no one else's to agree: the owner's. Anyone else's need a second person's.
    skipMarkers: (env.WATCHER_SKIP_MARKERS ?? '').split(',').map(usernameOf).filter(Boolean),
    // The newest apps, for the apps to update themselves: tool/publish-update.ps1 puts them here.
    releases: env.WATCHER_RELEASES ?? '/data/releases',
    // Where friends open a share link.
    publicUrl: env.WATCHER_PUBLIC_URL ?? 'https://api.abhiman.dev',
    // nginx sends it with each request, so X-Real-IP is believed only from nginx.
    proxySecret: (env.WATCHER_PROXY_SECRET ?? '').length >= MIN_SECRET ? env.WATCHER_PROXY_SECRET : '',
  }
  const dbPath = env.WATCHER_DB ?? '/data/watcher-server.db'
  // Room for work files, beside the database: the container's /tmp is memory.
  config.work = dirname(dbPath)
  // The source check's results (availability.js), as it names its file.
  config.availability = env.WATCHER_AVAILABILITY ?? join(config.work, 'availability.json')
  // When viewers last asked each add-on host, for the full source check in its own container,
  // which waits while a viewer has just asked one (availability.js).
  noteViewerAsksIn(join(config.work, '.addon-asks.json'))
  const { db, store } = openDb(dbPath, clock)
  // A key of its own for each thing signed, from the one secret (keys.js).
  config.keys = keysFrom(secret, { db, clock })
  const accounts = makeAccounts({ db, secret, clock, keys: config.keys })
  const torrents = torrentLedger({ db, clock })
  const shares = shareLinks({ db, clock })
  const requests = titleRequests({ db, store, config, clock })
  // The apps' live streams, which the admin's changes to hidden titles go down too.
  const live = liveHub({ clock })
  // The catalogue being served, unpacked once and read by both below (served.js).
  const catalogue = servedCatalogue({ config, clock })
  // The source check's results, in memory and written off this thread, shared by both below
  // (results.js).
  const results = resultsState({ file: config.availability, clock })
  const hidden = hiddenTitles({ db, config, clock, live, catalogue, results })
  hidden.refreshCheck()
  // Titles checked for a source as the apps are about to show them (sources.js).
  const sources = sourceChecks({ config, store, db, torrents, net, clock, env, served: catalogue, results })
  return {
    viewer: viewerApi({ db, accounts, store, config, net, clock, torrents, shares, requests, live, hidden, sources }),
    admin: adminApi({ db, accounts, store, config, net, clock, torrents, shares, requests, hidden, live }),
    store,
    db,
    accounts,
    requests,
    hidden,
    live,
    sources,
    results,
    catalogue,
  }
}

// One line for each request: its id, method, path, status and time taken. Never the query,
// headers or body, which can hold codes, tokens and add-on addresses. A share link's code is in
// its path, so that part is left out too.
export const logLine = (id, method, path, status, ms) =>
  `req ${id} ${method} ${path
    .replace(/^\/v1\/get\/[^/]+/, '/v1/get/<code>')
    .replace(/[^\x21-\x7e]/g, '?')
    .slice(0, 200)} ${status} ${ms}ms`

const pathOf = (url) => {
  try {
    return new URL(url ?? '/', 'http://service').pathname
  } catch {
    return '?'
  }
}

// The hourly tidy-up. One that fails (a busy or full disk, say) is noted and tried again next
// hour, rather than taking the service down with it.
export function tidyUp(store, log = console.error) {
  try {
    store.tidy()
  } catch (error) {
    log(`tidy-up failed: ${error?.message}`)
  }
}

// Node's server, speaking the same Request and Response as the handlers.
export function serve(handle, port, host = '0.0.0.0', log = console.log) {
  const server = createServer(async (req, res) => {
    const id = randomBytes(6).toString('hex')
    const started = performance.now()
    res.setHeader('x-request-id', id)
    res.once('close', () => {
      log(logLine(id, req.method, pathOf(req.url), res.statusCode, Math.round(performance.now() - started)))
    })
    try {
      const chunks = []
      let size = 0
      for await (const chunk of req) {
        size += chunk.length
        if (size > MAX_REQUEST) return res.writeHead(413).end()
        chunks.push(chunk)
      }
      const hasBody = !['GET', 'HEAD'].includes(req.method)
      const headers = new Headers()
      for (const [name, value] of Object.entries(req.headers))
        if (value != null) headers.set(name, Array.isArray(value) ? value.join(', ') : value)
      const answer = await handle(
        new Request(`http://service${req.url}`, {
          method: req.method,
          headers,
          body: hasBody ? Buffer.concat(chunks) : undefined,
        })
      )
      res.writeHead(answer.status, Object.fromEntries(answer.headers))
      if (!answer.body) return res.end()
      await pipeline(Readable.fromWeb(answer.body), res).catch(() => res.destroy())
    } catch {
      // A body cut off part-way, or a request Node takes but a Request can't be (TRACE, say):
      // a plain 400, or the connection dropped if an answer had begun, never the process.
      if (res.headersSent || res.destroyed) res.destroy()
      else res.writeHead(400).end()
    }
  })
  return new Promise((resolve) => server.listen(port, host, () => resolve(server)))
}

if (process.argv[1]?.endsWith('main.js')) {
  // Docker's stop (and a redeploy) sends SIGTERM: the service ends at once, between two steps, so
  // never half way through writing a file or holding its write lock (availability.js), rather
  // than being killed 10 seconds later wherever it is. (As PID 1, Node would ignore it.)
  for (const signal of ['SIGTERM', 'SIGINT']) process.on(signal, () => process.exit(0))
  const { viewer, admin, store, requests, hidden, sources } = build(process.env)
  // 0.0.0.0 inside Docker, where compose keeps both ports on the VPS's loopback. Local runs
  // set 127.0.0.1, so nothing else on the network reaches them.
  const host = process.env.WATCHER_HOST || '0.0.0.0'
  await serve(viewer, Number(process.env.WATCHER_PORT ?? 8100), host)
  await serve(admin, Number(process.env.WATCHER_ADMIN_PORT ?? 8101), host)
  setInterval(() => tidyUp(store), TIDY_MS).unref()
  // Requests the catalogue now has become Added: hourly, so a catalogue published by the VPS's
  // daily build is seen within the hour, and once a minute after starting.
  setInterval(() => requests.checkCatalogue(), TIDY_MS).unref()
  setTimeout(() => requests.checkCatalogue(), 60 * 1000).unref()
  // A source check that finished reaches the apps within a minute (hidden.js).
  setInterval(() => hidden.refreshCheck(), CHECK_EVERY_MS).unref()
  // Titles found with no source once are looked at again some minutes later (sources.js).
  setInterval(() => sources.confirmDue(), 60 * 1000).unref()
  console.log('watcher-api is listening')
}
