// Fetches every title's poster from TMDB once, at the pack's size, into the service's own copy,
// so the apps get them from here and never from TMDB. Run inside the container (see
// tool/fill-pictures.ps1):
//   node src/fill-pictures.js /data/posters/wanted.txt
// The list is one poster name a line (TMDB's file name, without .jpg). Posters already kept are
// skipped, so it can be stopped and run again. It goes a few at a time and stops when TMDB stops
// answering, writing how far it got to /data/posters/fill-status.json as it goes.
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { fetchPicture, keptAt, PACK, PICTURE_NAME } from './pictures.js'

const ROOT = process.env.WATCHER_POSTERS ?? '/data/posters'
const AT_ONCE = 6
// This many failures in a row means TMDB isn't answering this server: stop and say so.
const GIVE_UP = 40

const list = process.argv[2] ?? join(ROOT, 'wanted.txt')
const names = [
  ...new Set(
    readFileSync(list, 'utf8')
      .split('\n')
      .map((l) => l.trim())
      .filter((l) => PICTURE_NAME.test(l))
  ),
]
const status = {
  state: 'running',
  total: names.length,
  had: 0,
  fetched: 0,
  failed: 0,
  startedAt: new Date().toISOString(),
  updatedAt: null,
  lastError: null,
}
const write = () => {
  status.updatedAt = new Date().toISOString()
  writeFileSync(join(ROOT, 'fill-status.json'), JSON.stringify(status, null, 2))
}

const failedNames = []
let inARow = 0
let next = 0

async function worker() {
  while (next < names.length && status.state === 'running') {
    const name = names[next++]
    if (existsSync(keptAt(ROOT, PACK, name, 'jpg'))) {
      status.had++
      continue
    }
    try {
      await fetchPicture(ROOT, PACK, name, 'jpg')
      status.fetched++
      inARow = 0
    } catch (error) {
      status.failed++
      failedNames.push(name)
      status.lastError = `${name}: ${error?.cause?.code ?? error?.message ?? error}`
      if (++inARow >= GIVE_UP) status.state = 'stopped: TMDB is not answering this server'
    }
    if ((status.had + status.fetched + status.failed) % 200 === 0) write()
  }
}

write()
await Promise.all(Array.from({ length: AT_ONCE }, worker))
// Those that failed once get one more try, slowly, when TMDB answered the rest.
if (status.state === 'running' && failedNames.length) {
  for (const name of failedNames.splice(0)) {
    try {
      await fetchPicture(ROOT, PACK, name, 'jpg')
      status.fetched++
      status.failed--
    } catch {
      // Left out; the next run tries it again.
    }
  }
}
if (status.state === 'running') status.state = 'done'
write()
console.log(JSON.stringify(status))
