// Runs the app's tests against the real service code on this PC, with throwaway secrets and a
// temporary folder. It never touches the live server.
import { spawn, spawnSync } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { gzipSync } from 'node:zlib'

const [flutter, ...args] = process.argv.slice(2)
const dir = mkdtempSync(join(tmpdir(), 'watcher-test-'))
mkdirSync(join(dir, 'catalogue'))
mkdirSync(join(dir, 'art'))
// A catalogue with just enough in it to pass the app's check: genres, a title and its version.
const made = join(dir, 'made.db')
const db = new DatabaseSync(made)
db.exec(`CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT);
  CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT);
  CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
  INSERT INTO pages VALUES ('genres', '["Drama"]');
  INSERT INTO titles VALUES (0, 'a-film');
  INSERT INTO meta VALUES ('version', 'test');`)
db.close()
const gz = gzipSync(readFileSync(made), { level: 9 })
const gzPath = join(dir, 'catalogue/watcher.db.gz')
writeFileSync(gzPath, gz)
writeFileSync(join(dir, 'catalogue/watcher.db.json'), JSON.stringify({ version: 'test', bytes: gz.length }))

const token = randomBytes(32).toString('hex')
const server = spawn(process.execPath, ['--no-warnings', 'server/src/main.js'], {
  stdio: 'inherit',
  env: {
    ...process.env,
    WATCHER_TOKEN_SECRET: randomBytes(32).toString('hex'),
    WATCHER_DASHBOARD_SERVICE_TOKEN: token,
    WATCHER_DB: join(dir, 'server.db'),
    WATCHER_CATALOGUE: join(dir, 'catalogue'),
    WATCHER_ART: join(dir, 'art'),
    WATCHER_HOST: '127.0.0.1',
    WATCHER_PORT: '58200',
    WATCHER_ADMIN_PORT: '58201',
  },
})
await new Promise((r) => setTimeout(r, 1500))
const run = spawnSync(flutter, ['test', ...args], {
  stdio: 'inherit',
  shell: true,
  env: {
    ...process.env,
    WATCHER_TEST_API: 'http://127.0.0.1:58200',
    WATCHER_TEST_ADMIN: 'http://127.0.0.1:58201',
    WATCHER_TEST_TOKEN: token,
    WATCHER_TEST_GZ: gzPath,
  },
})
server.kill()
await new Promise((r) => setTimeout(r, 300))
rmSync(dir, { recursive: true, force: true })
process.exit(run.status ?? 1)
