// The service's own copy of TMDB's pictures, so the apps never need TMDB: each is fetched from
// TMDB once and kept under /data/posters/w<size>/<name>.<ext>. Every title's poster is fetched
// ahead at one size, the pack (fill-pictures.js), kept for good; other sizes are fetched when
// first asked for (never while the disk is low, viewer.js), and deploy/tidy.sh removes those not
// looked at in 30 days, and the least recently looked at once they pass a size.
import { promises as fs } from 'node:fs'
import { join } from 'node:path'

import { AddonError, fetchSafely } from './addons.js'

// The pack's size, sharp enough for any card or list on a phone's screen. A smaller poster
// asked for is sent from the pack, which the app scales to fit.
export const PACK = 342
export const PACKED = new Set([92, 154, 185, 342])
export const PICTURE_FETCH = { bytes: 2 * 1024 * 1024, ms: 15000 }
export const PICTURE_TYPES = {
  jpg: { type: 'image/jpeg', is: (b) => b.length > 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff },
  png: { type: 'image/png', is: (b) => b.length > 8 && b.subarray(0, 4).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47])) },
}
export const PICTURE_NAME = /^[A-Za-z0-9]{10,40}$/

export const keptAt = (root, size, name, ext) => join(root, `w${size}`, `${name}.${ext}`)

// Fetches one picture from TMDB and keeps it, whole or not at all.
export async function fetchPicture(root, size, name, ext, net) {
  const { is } = PICTURE_TYPES[ext]
  // The fetch is shared with the add-ons, so its errors name an add-on; here it's TMDB.
  const bytes = await fetchSafely(`https://image.tmdb.org/t/p/w${size}/${name}.${ext}`, {
    limit: PICTURE_FETCH.bytes,
    ms: PICTURE_FETCH.ms,
    net,
  }).catch((error) => {
    throw error instanceof AddonError ? new AddonError(error.message.replace(/the add-on/gi, 'TMDB')) : error
  })
  if (!is(bytes)) throw new AddonError('Not a picture.')
  const file = keptAt(root, size, name, ext)
  await fs.mkdir(join(root, `w${size}`), { recursive: true })
  const part = `${file}.${process.pid}.${Date.now()}.part`
  await fs.writeFile(part, bytes)
  await fs.rename(part, file)
  return file
}
