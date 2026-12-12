// The catalogue being served (/data/catalogue/watcher.db.gz), unpacked beside the database (the
// container's /tmp is memory) once for each version and kept open, for what the service reads of
// it itself: which titles to check for a source (sources.js), and which "no source" titles the
// apps are told to hide and the names the admin picks from (hidden.js). One copy, unpacked one at
// a time however many ask at once.
//
// A new version is unpacked to a file of its own and opened there first: only once it reads is
// the copy in use let go and the new one put in its place, so a damaged or missing file leaves the
// last good one in use. A version that couldn't be read isn't tried again for RETRY_MS, rather
// than on every request.
import { createReadStream, createWriteStream, promises as fs, renameSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pipeline } from 'node:stream/promises'
import { createGunzip } from 'node:zlib'

import { openTitles } from './availability.js'

export const UNPACKED = '.sources-catalogue.db'
export const RETRY_MS = 10 * 60 * 1000

export function servedCatalogue({ config, maxSeasons = 20, clock = Date.now, log = console.log }) {
  const unpacked = join(config.work ?? '.', UNPACKED)
  // { version, titles (availability.js's openTitles), db (the same file, to read as it is), close }
  let reader = null
  let opening = null
  let failed = null
  // Once closed, nothing is opened again (a look still under way finds nothing).
  let closed = false
  const listeners = new Set()

  async function versionNow() {
    const info = await fs.readFile(join(config.catalogue, 'watcher.db.json'), 'utf8').catch(() => null)
    try {
      return JSON.parse(info)?.version ?? null
    } catch {
      return null
    }
  }

  const openAt = (version, file) => {
    const titles = openTitles(file, maxSeasons)
    let db
    try {
      db = new DatabaseSync(file, { readOnly: true })
    } catch (error) {
      titles.close()
      throw error
    }
    return {
      version,
      titles,
      db,
      close() {
        titles.close()
        db.close()
      },
    }
  }

  async function load(version) {
    const temp = `${unpacked}.tmp`
    try {
      await pipeline(createReadStream(join(config.catalogue, 'watcher.db.gz')), createGunzip(), createWriteStream(temp))
      // Read where it was unpacked, before the copy in use goes.
      openAt(version, temp).close()
      const before = reader
      reader = null
      before?.close()
      renameSync(temp, unpacked)
      reader = openAt(version, unpacked)
      failed = null
    } catch (error) {
      rmSync(temp, { force: true })
      failed = { version, at: clock() }
      log(`the served catalogue ${version} couldn't be read (${error?.message}); ${reader ? `${reader.version} stays in use` : 'none in use'}, tried again in ${RETRY_MS / 60000} minutes`)
      return
    }
    for (const listener of listeners) {
      try {
        listener(reader)
      } catch (error) {
        log(`served catalogue: ${error?.message}`)
      }
    }
  }

  return {
    // The catalogue as it's served now, opened (null when none could be).
    async current() {
      const version = await versionNow()
      if (closed || !version || reader?.version === version) return reader
      if (failed?.version === version && clock() - failed.at < RETRY_MS) return reader
      opening ??= load(version).finally(() => {
        opening = null
      })
      await opening
      return reader
    },
    // The one open now, without looking for a newer one.
    now: () => reader,
    // Called with the new one each time one is opened.
    onChange(listener) {
      listeners.add(listener)
      return () => listeners.delete(listener)
    },
    close() {
      closed = true
      reader?.close()
      reader = null
    },
  }
}
