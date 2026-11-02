// Starts the two listeners: the apps' API, which nginx exposes, and the admin API, which only
// the SSH tunnel reaches. Refuses to start without its secrets.
import { randomBytes } from 'node:crypto'
import { createServer } from 'node:http'
import { Readable } from 'node:stream'
import { pipeline } from 'node:stream/promises'

import { accounts as makeAccounts } from './accounts.js'
import { adminApi } from './admin.js'
import { openDb } from './db.js'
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
    version: env.WATCHER_VERSION ?? 'dev',
    catalogue: env.WATCHER_CATALOGUE ?? '/data/catalogue',
    art: env.WATCHER_ART ?? '/data/art',
    // nginx sends it with each request, so X-Real-IP is believed only from nginx.
    proxySecret: (env.WATCHER_PROXY_SECRET ?? '').length >= MIN_SECRET ? env.WATCHER_PROXY_SECRET : '',
  }
  const { db, store } = openDb(env.WATCHER_DB ?? '/data/watcher-server.db', clock)
  const accounts = makeAccounts({ db, secret, clock })
  const torrents = torrentLedger({ db, clock })
  return {
    viewer: viewerApi({ db, accounts, store, config, net, clock, torrents }),
    admin: adminApi({ db, accounts, store, config, net, clock, torrents }),
    store,
    db,
    accounts,
  }
}

// One line for each request: its id, method, path, status and time taken. Never the query,
// headers or body, which can hold codes, tokens and add-on addresses.
const logLine = (id, method, path, status, ms) =>
  `req ${id} ${method} ${path.replace(/[^\x21-\x7e]/g, '?').slice(0, 200)} ${status} ${ms}ms`

// Node's server, speaking the same Request and Response as the handlers.
export function serve(handle, port, host = '0.0.0.0', log = console.log) {
  const server = createServer(async (req, res) => {
    const id = randomBytes(6).toString('hex')
    const started = performance.now()
    res.setHeader('x-request-id', id)
    res.once('close', () => {
      const path = new URL(req.url ?? '/', 'http://service').pathname
      log(logLine(id, req.method, path, res.statusCode, Math.round(performance.now() - started)))
    })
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
  })
  return new Promise((resolve) => server.listen(port, host, () => resolve(server)))
}

if (process.argv[1]?.endsWith('main.js')) {
  const { viewer, admin, store } = build(process.env)
  // 0.0.0.0 inside Docker, where compose keeps both ports on the VPS's loopback. Local runs
  // set 127.0.0.1, so nothing else on the network reaches them.
  const host = process.env.WATCHER_HOST || '0.0.0.0'
  await serve(viewer, Number(process.env.WATCHER_PORT ?? 8100), host)
  await serve(admin, Number(process.env.WATCHER_ADMIN_PORT ?? 8101), host)
  setInterval(() => store.tidy(), TIDY_MS).unref()
  console.log('watcher-api is listening')
}
