#!/bin/bash
# The catalogue's daily build and publish on the VPS, what tool/update-catalogue.ps1 does on
# the PC: Watcher's site data from MoviePedia's collected files, the catalogue, the patch from
# the one being served, and the swap into the service's catalogue folder. Run by MoviePedia's
# scripts/daily-vps/daily.sh, in /opt/moviepedia-collect/daily, where the three folders sit side
# by side as on the PC:
#   Watcher/      scripts, src and public/art/anime; public/data is written here
#   WatcherApp/   tool/ (this, build-db.mjs, build-patch.mjs, the words, the aka list and
#                 cache/first-seen.json, which dates Recently added), work/ (the builds)
#   MoviePedia/   collected/ and data/, only read
# The catalogue's `unplayable` page comes from the service's source check, read in place from
# /opt/watcher/data/availability.json (WATCHER_AVAILABILITY names another; see build-db.mjs).
#
# Formats (build-db.mjs): CATALOGUE_FORMATS lists those built, "2 3" until the cut-over. The
# first one listed is the catalogue folder's own, which apps asking for nothing get (apps before
# format 3) and which the service reads itself (its source check and requests read its
# watcher.db.gz). Each other one goes in a folder of its own, format3/, which apps reading format
# 3 get (server/src/viewer.js). Each format is built in its own work folder (work/,
# work/format3/), patched from its own served copy and checked against it (format3/'s first
# against the folder's own). The cut-over is CATALOGUE_FORMATS=3: format 3 becomes the folder's
# own and format3/ goes, so every app gets format 3 and older ones are told they need the latest
# Watcher.
#
# The patch is made from the catalogue the service is serving (its watcher.db.gz), whoever put it
# there, so a catalogue sent from the PC in between never leaves a wrong patch. The swap is
# the PC's: each file in by a rename, the note naming them last, the one replaced kept as
# .previous; and it takes publish.lock, as update-catalogue.ps1's swap does, so two never
# overlap. Anything failing before a swap leaves that catalogue as it was.
#   ALLOW_SMALLER=1    publish even when the new catalogue fails the size check against the
#                      one served (far fewer titles, details, episodes, shelf rows or credits,
#                      or a much smaller file). FORCE=1 no longer does this: it only makes
#                      daily.sh build.
#   PUBLISHED_MARKER   a file this writes the folder's own version to once a swap is done, and
#                      only then (daily.sh reads it for status.json; "Nothing new" leaves it alone)
set -euo pipefail

root=${DAILY_ROOT:-/opt/moviepedia-collect/daily}
serve=${CATALOGUE_DIR:-/opt/watcher/data/catalogue}
formats=${CATALOGUE_FORMATS:-2 3}
app=$root/WatcherApp
site=$root/Watcher
node_flags=--disable-warning=ExperimentalWarning
mkdir -p "$app/work"
json() { node -e 'try { const v = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))[process.argv[2]]; console.log(v ?? "") } catch { console.log("") }' "$1" "$2"; }
# The publish guard: the new catalogue against the one devices have. Titles, details and episodes
# must keep 95% of their rows, the shelves' rows (home pages and genre shelves) and the credits
# (format 2's people rows or format 3's credits, one a credit either way; once the served one
# has them) 90%, and the gzipped file 90% of its size, unless the format changed, which changes
# the size by itself (format 3 is about 20% smaller gzipped, 45% on a device).
# Prints what it compared; exits 1 when something looks broken.
guard() {
  node "$node_flags" -e '
    const { DatabaseSync } = require("node:sqlite")
    const { statSync } = require("node:fs")
    const [newDb, oldDb, newGz, oldGz] = process.argv.slice(1)
    const read = (file) => {
      const db = new DatabaseSync(file, { readOnly: true })
      const n = (t) => db.prepare(`SELECT count(*) n FROM ${t}`).get().n
      let shelfRows = 0
      for (const { page } of db.prepare("SELECT page FROM pages WHERE key LIKE ? OR key LIKE ?").iterate("home:%", "shelves:%")) {
        const p = JSON.parse(page)
        for (const s of [...(p.shelves ?? []), ...(p.rows ?? [])]) shelfRows += s.rows?.length ?? 0
      }
      const format = db.prepare("SELECT value FROM meta WHERE key = ?").get("format")?.value ?? "1"
      const has = (t) => !!db.prepare("SELECT 1 FROM sqlite_master WHERE type = ? AND name = ?").get("table", t)
      const credits = has("credits") ? n("credits") : has("people") ? n("people") : null
      const r = { titles: n("titles"), details: n("details"), episodes: n("episodes"), shelfRows, format, credits }
      db.close()
      return r
    }
    const now = read(newDb), was = read(oldDb)
    const bad = []
    const check = (what, a, b, pct) => {
      console.log(`  ${what}: ${a} (served: ${b})`)
      if (a * 100 < b * pct) bad.push(`${what} ${a} against ${b} (under ${pct}%)`)
    }
    check("titles", now.titles, was.titles, 95)
    check("details", now.details, was.details, 95)
    check("episodes", now.episodes, was.episodes, 95)
    check("shelf rows", now.shelfRows, was.shelfRows, 90)
    // Credits, once the one served has them (the first with them is bigger, not smaller).
    if (was.credits) check("credits", now.credits ?? 0, was.credits, 90)
    let gzWas = 0
    try { gzWas = statSync(oldGz).size } catch {}
    if (gzWas && now.format === was.format) check("gzipped bytes", statSync(newGz).size, gzWas, 90)
    if (bad.length) { console.log(`Looks broken: ${bad.join("; ")}`); process.exit(1) }
  ' "$1" "$2" "$3" "$4"
}

echo '--- title data (read from MoviePedia, written to Watcher/public/data)'
(cd "$site" && node "$node_flags" scripts/build-data.mjs)

# Each format's work folder and the folder it's served from: the first listed is the folder's own.
first=${formats%% *}
work_of() { if [ "$1" = "$first" ]; then echo "$app/work"; else echo "$app/work/format$1"; fi; }
serve_of() { if [ "$1" = "$first" ]; then echo "$serve"; else echo "$serve/format$1"; fi; }

for format in $formats; do
  work=$(work_of "$format")
  mkdir -p "$work"
  echo "--- catalogue (format $format)"
  # Recently added's dates come from the one cache/first-seen.json; the second build of the day
  # finds nothing new in it, so both date every title the same.
  CATALOGUE_FORMAT=$format node "$node_flags" "$app/tool/build-db.mjs" "$site" "$work"
  [ -n "$(json "$work/watcher.db.json" version)" ] || { echo 'the build wrote no version'; exit 1; }
  gzip -t "$work/watcher.db.gz"
done

# Everything from reading what's served to the swaps, under the lock a PC upload takes too.
mkdir -p "$serve"
exec 8>"$root/publish.lock"
flock -w 3600 8

for format in $formats; do
  work=$(work_of "$format")
  dest=$(serve_of "$format")
  version=$(json "$work/watcher.db.json" version)
  mkdir -p "$dest"
  served=$(json "$dest/watcher.db.json" version)
  if [ "$version" = "$served" ]; then
    echo "Nothing new in format $format: the service already offers $version."
    continue
  fi

  # What devices have now, unpacked once per version served, for the patch and the title check.
  base=$work/published.db
  if [ -f "$dest/watcher.db.gz" ] && [ "$(cat "$work/published.version" 2>/dev/null || true)" != "$served" ]; then
    rm -f "$base" "$work/published.version"
    gunzip -c "$dest/watcher.db.gz" >"$base.next"
    mv -f "$base.next" "$base"
    echo "$served" >"$work/published.version"
  fi
  # A format's first catalogue in a folder of its own is checked against the folder's own.
  against=$base
  against_gz=$dest/watcher.db.gz
  if [ ! -f "$against" ] && [ "$dest" != "$serve" ]; then
    against=$(work_of "$first")/published.db
    against_gz=$serve/watcher.db.gz
  fi
  # The cut-over: the folder's own becomes this format while its folder of its own (format3/) is
  # still served. Devices reading this format have that folder's catalogue, so the patch is made
  # from it (build-patch.mjs makes none across formats) and the new one checked against it; the
  # folder goes once the swap is done (below).
  own_base=$app/work/format$format/published.db
  if [ "$dest" = "$serve" ] && [ -f "$own_base" ] && [ -f "$serve/format$format/watcher.db.json" ] &&
      [ "$(cat "$app/work/format$format/published.version" 2>/dev/null || true)" = "$(json "$serve/format$format/watcher.db.json" version)" ]; then
    echo "Format $format becomes the folder's own: patched from format$format/'s $(json "$serve/format$format/watcher.db.json" version)"
    base=$own_base
    against=$own_base
    against_gz=$serve/format$format/watcher.db.gz
  fi

  if [ -f "$against" ]; then
    echo "--- the new catalogue (format $format) against the one served"
    if ! guard "$work/watcher.db" "$against" "$work/watcher.db.gz" "$against_gz"; then
      if [ -n "${ALLOW_SMALLER:-}" ]; then
        echo 'ALLOW_SMALLER is set: sending it anyway.'
      else
        echo "So it wasn't sent (ALLOW_SMALLER=1 sends it)."
        exit 1
      fi
    fi
  fi

  rm -f "$work/watcher.db.patch.gz" "$work/watcher.db.patch.zst"
  if [ -f "$base" ]; then
    if ! node "$node_flags" "$app/tool/build-patch.mjs" "$base" "$work"; then
      echo 'No patch this time: devices download the whole catalogue.'
      rm -f "$work/watcher.db.patch.gz" "$work/watcher.db.patch.zst"
    fi
  fi
  zst=''
  [ ! -f "$work/watcher.db.zst" ] || zst=", $(($(stat -c %s "$work/watcher.db.zst") / 1048576)) MB zstd"
  echo "New catalogue $version, format $format ($(($(stat -c %s "$work/watcher.db.gz") / 1048576)) MB gzipped$zst), replacing ${served:-none} in $dest"

  echo "--- publish (format $format)"
  cp -p "$dest/watcher.db.gz" "$dest/watcher.db.gz.previous" 2>/dev/null || true
  cp -p "$dest/watcher.db.json" "$dest/watcher.db.json.previous" 2>/dev/null || true
  # The patch and the .zst, then the .gz, and the note naming them last.
  for file in watcher.db.patch.gz watcher.db.patch.zst watcher.db.zst; do
    [ -f "$work/$file" ] || continue
    case $file in *.gz) gzip -t "$work/$file" ;; esac
    install -m 644 "$work/$file" "$dest/$file.next"
    mv -f "$dest/$file.next" "$dest/$file"
  done
  install -m 644 "$work/watcher.db.gz" "$dest/watcher.db.gz.next"
  install -m 644 "$work/watcher.db.json" "$dest/watcher.db.json.next"
  mv -f "$dest/watcher.db.gz.next" "$dest/watcher.db.gz"
  mv -f "$dest/watcher.db.json.next" "$dest/watcher.db.json"
  # What this build didn't make goes: no patch this time, or a format 2 build after a .zst.
  for file in watcher.db.patch.gz watcher.db.patch.zst watcher.db.zst; do
    [ -f "$work/$file" ] || rm -f "$dest/$file"
  done
  # What devices have from now on, for the next patch (in this format's own work folder, also
  # at the cut-over, when the patch came from format3/'s).
  cp -f "$work/watcher.db" "$work/published.db.next"
  mv -f "$work/published.db.next" "$work/published.db"
  echo "$version" >"$work/published.version"
  echo "The service now offers in $dest: $(cat "$dest/watcher.db.json")"
  # Only now is the folder's own published: daily.sh reads this for status.json.
  if [ "$dest" = "$serve" ] && [ -n "${PUBLISHED_MARKER:-}" ]; then echo "$version" >"$PUBLISHED_MARKER"; fi
done

# After the cut-over (format 3 the folder's own), a folder of a format no longer built on its own
# goes, so every app gets the folder's own. Its work folder goes too.
for old in "$serve"/format*; do
  [ -d "$old" ] || continue
  f=${old##*/format}
  if [ "$f" != "$first" ] && [[ " $formats " == *" $f "* ]]; then continue; fi
  echo "Format $f is no longer built in a folder of its own: $old goes"
  rm -rf "$old" "$app/work/format$f"
done
