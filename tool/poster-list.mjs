// Every title's TMDB poster name in a catalogue, one a line, for the service to fetch once
// (tool/fill-pictures.ps1). Posters the site holds itself (/art/...) are left out.
//   node tool/poster-list.mjs <watcher.db> <list to write>
import { writeFileSync } from 'node:fs'
import { DatabaseSync } from 'node:sqlite'

const [catalogue, out] = process.argv.slice(2)
const db = new DatabaseSync(catalogue, { readOnly: true })
const rows = db
  .prepare("SELECT DISTINCT poster FROM titles WHERE poster IS NOT NULL AND poster <> '' AND poster NOT LIKE '/%'")
  .all()
writeFileSync(out, rows.map((r) => r.poster.replace(/\.jpg$/, '')).join('\n') + '\n')
console.log(`${rows.length} posters in the catalogue`)
