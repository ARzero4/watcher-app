// The change from one catalogue to the next, so a device on the one before downloads that
// (about a fifth of the whole) instead of the whole file.
//   node tool/build-patch.mjs <previous watcher.db> <folder of the new one>
// Writes watcher.db.patch.gz beside the new watcher.db (watcher.db.patch.zst for format 3, zstd
// as its watcher.db.zst) and adds `patch: { from, bytes }` to its watcher.db.json. A device
// further behind, or one whose patch fails, downloads the whole file.
//
// The file is gzipped (or zstd) JSON, one object a line:
//   { from, to, format }                         first
//   { t, clear: true }                           empty this table (it is sent whole)
//   { t, key: [...], delete: [[...], ...] }      rows gone, by their key columns
//   { t, columns: [...], rows: [[...], ...] }    rows to put in (insert or replace)
//   { end: true, lines }                         last, so a cut-off file is refused
// A packed value (format 2's details and episodes) goes as { b: <base64> }.
import { createWriteStream, existsSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pipeline } from 'node:stream/promises'
import { Readable } from 'node:stream'
import { constants as zlib, createGzip, createZstdCompress } from 'node:zlib'

// Rows all move when popularity changes (a title's place, the shelves, the country rankings),
// so these are sent whole. The others are compared row by row, by their key.
const WHOLE = ['meta', 'titles', 'ranks', 'pages']
const KEYED = {
  details: ['slug'],
  episodes: ['slug'],
  segments: ['slug', 'season', 'episode'],
  people: ['slug', 'role', 'ord'],
  // Format 3's (tool/build-db.mjs): ids that last from build to build, so only what changed goes.
  persons: ['id'],
  credits: ['title', 'role', 'ord'],
}
// Tables whose key isn't a primary key on the device (people), so "insert or replace" wouldn't
// replace: a changed row is deleted by its key first, then put in. (An app that doesn't know the
// people table refuses a patch naming it and downloads the whole file, as with any patch it can't
// apply; the first catalogue with the table goes whole to everyone, as the one before has no
// table to patch.)
const NO_KEY = new Set(['people'])
const CHUNK = 500

const [before, out] = process.argv.slice(2)
if (!before || !out) {
  console.error('node tool/build-patch.mjs <previous watcher.db> <folder of the new one>')
  process.exit(2)
}
const infoFile = join(out, 'watcher.db.json')
const info = JSON.parse(readFileSync(infoFile, 'utf8'))
// Format 3 apps read zstd, at build-db.mjs's settings; info.bytes counts the .zst then.
const zstd = (info.format ?? 1) >= 3
const patchFile = join(out, zstd ? 'watcher.db.patch.zst' : 'watcher.db.patch.gz')
delete info.patch
for (const name of ['watcher.db.patch.gz', 'watcher.db.patch.zst']) rmSync(join(out, name), { force: true })

const finish = (why) => {
  writeFileSync(infoFile, JSON.stringify(info))
  console.log(why)
  process.exit(0)
}
if (!existsSync(before)) finish('No previous catalogue: no patch this time.')

const oldDb = new DatabaseSync(before, { readOnly: true })
const newDb = new DatabaseSync(join(out, 'watcher.db'), { readOnly: true })
const versionOf = (db) => db.prepare("SELECT value FROM meta WHERE key = 'version'").get()?.value
const from = versionOf(oldDb)
const to = versionOf(newDb)
if (!from || from === to) finish('The previous catalogue is the same version: no patch.')
// A device can't be patched from one shape of catalogue into another (format 2 packs what format
// 1 kept as text): it downloads the whole file.
const formatOf = (db) => db.prepare("SELECT value FROM meta WHERE key = 'format'").get()?.value ?? '1'
if (formatOf(oldDb) !== formatOf(newDb)) finish('The catalogue changed format: no patch.')
const tablesOf = (db) => new Set(db.prepare("SELECT name FROM sqlite_master WHERE type = 'table'").all().map((r) => r.name))
const oldTables = tablesOf(oldDb)
const newTables = tablesOf(newDb)
for (const t of newTables) {
  if (!WHOLE.includes(t) && !KEYED[t]) {
    finish(`The new catalogue has a table this patch doesn't know (${t}): no patch.`)
  }
}

const lines = []
lines.push({ from, to, format: info.format ?? 1 })
const columnsOf = (db, t) => db.prepare(`PRAGMA table_info(${t})`).all().map((c) => c.name)
// A table sent whole is still put into the device's own, so its columns must be the same too.
for (const t of WHOLE) {
  if (newTables.has(t) && oldTables.has(t) && columnsOf(oldDb, t).join() !== columnsOf(newDb, t).join()) {
    finish(`The ${t} table changed shape: no patch.`)
  }
}
const cell = (v) => (v instanceof Uint8Array ? { b: Buffer.from(v).toString('base64') } : v)
const put = (t, columns, rows) => {
  for (let i = 0; i < rows.length; i += CHUNK) lines.push({ t, columns, rows: rows.slice(i, i + CHUNK) })
}
const counts = {}

const wholeTables = () => {
for (const t of WHOLE) {
  if (!newTables.has(t)) continue
  const columns = columnsOf(newDb, t)
  const rows = newDb.prepare(`SELECT * FROM ${t}`).all().map((r) => columns.map((c) => cell(r[c])))
  lines.push({ t, clear: true })
  put(t, columns, rows)
  counts[t] = `${rows.length} whole`
}
}

const keyedTables = () => {
for (const [t, key] of Object.entries(KEYED)) {
  if (!newTables.has(t)) continue
  const columns = columnsOf(newDb, t)
  const keyOf = (r) => JSON.stringify(key.map((k) => r[k]))
  const seen = new Map()
  // A table the device's copy doesn't have yet would need creating: then no patch.
  if (!oldTables.has(t)) finish(`The previous catalogue has no ${t} table: no patch.`)
  if (columnsOf(oldDb, t).join() !== columns.join()) finish(`The ${t} table changed shape: no patch.`)
  for (const r of oldDb.prepare(`SELECT * FROM ${t}`).iterate()) seen.set(keyOf(r), JSON.stringify(columns.map((c) => cell(r[c]))))
  const changed = []
  const replaced = []
  for (const r of newDb.prepare(`SELECT * FROM ${t}`).iterate()) {
    const k = keyOf(r)
    const row = columns.map((c) => cell(r[c]))
    if (seen.get(k) !== JSON.stringify(row)) {
      changed.push(row)
      if (NO_KEY.has(t) && seen.has(k)) replaced.push(JSON.parse(k))
    }
    seen.delete(k)
  }
  const gone = [...seen.keys()].map((k) => JSON.parse(k)).concat(replaced)
  for (let i = 0; i < gone.length; i += CHUNK) lines.push({ t, key, delete: gone.slice(i, i + CHUNK) })
  put(t, columns, changed)
  counts[t] = `${changed.length} changed, ${gone.length} gone`
}
}

// The whole tables (meta, with the new version, among them) first, then the rest row by row.
wholeTables()
keyedTables()
lines.push({ end: true, lines: lines.length + 1 })

const text = Readable.from((function* () {
  for (const l of lines) yield `${JSON.stringify(l)}\n`
})())
const packer = zstd
  ? createZstdCompress({ params: { [zlib.ZSTD_c_compressionLevel]: Number(process.env.CATALOGUE_ZSTD_LEVEL ?? 19), [zlib.ZSTD_c_checksumFlag]: 1 } })
  : createGzip({ level: 9 })
await pipeline(text, packer, createWriteStream(patchFile))
const bytes = statSync(patchFile).size
// A patch nearly as big as the whole file saves nothing.
if (bytes > info.bytes * 0.8) {
  rmSync(patchFile, { force: true })
  finish(`The patch would be ${Math.round(bytes / 1e6)} MB, nearly the whole file: no patch.`)
}
info.patch = { from, bytes }
writeFileSync(infoFile, JSON.stringify(info))
console.log({ from, to, patchMB: +(bytes / 1e6).toFixed(1), wholeMB: +(info.bytes / 1e6).toFixed(1), ...counts })
