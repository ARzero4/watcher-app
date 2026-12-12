# Sourced, not run: publish_catalogue FROM DEST puts the catalogue built in FROM (its note,
# watcher.db.json, its watcher.db.gz and whichever of watcher.db.zst, watcher.db.patch.gz and
# watcher.db.patch.zst it made) where the service serves it, DEST. Used by every publish, under
# publish.lock, which the caller holds: the VPS's daily build (tool/vps-catalogue.sh), a deploy
# (server/deploy/deploy.sh) and tool/update-catalogue.ps1.
#
# A device reads the note, then downloads the files; an app that names the version it read
# (?v=, server/src/viewer.js) is sent that version's files or told the note changed (409). So:
#   1. each version's files sit in v/<version>/ of DEST, complete before the note names them. The
#      version served now gets its folder first if it has none (a catalogue published before
#      this), from the files there now;
#   2. what's served now is kept as *.previous: the .gz, the .zst, the patch and the note together,
#      so putting them back gives a set that belongs together;
#   3. DEST's own files (older apps; the service's source check and the next patch read the .gz)
#      are replaced one at a time, each by a rename, the note naming them last;
#   4. what this version didn't make goes from DEST's own files, so no app is given a .zst or a
#      patch of another version;
#   5. versions other than this one and the one served before go from v/: a download under way
#      of the one before still finds its files.
# Files are hard links, never copies: a version's files are stored once, whatever names them.
# To put the one before back by hand (under publish.lock): each x.previous over x, the note last.
#
# Every publish is checked first against the catalogue served (catalogue_check, below), unless
# the caller ran catalogue_guard itself against what devices have and passes "guarded" as a third
# argument (tool/vps-catalogue.sh, which knows the base across formats). ALLOW_SMALLER=1 publishes
# one that fails the check.
# The publish guard: the new catalogue against the one devices have. Titles, details and episodes
# must keep 95% of their rows, the shelves' rows (home pages and genre shelves) and the credits
# (format 2's people rows or format 3's credits, one a credit either way; once the served one
# has them) 90%, and the gzipped file 90% of its size, unless the format changed, which changes
# the size by itself (format 3 is about 20% smaller gzipped, 45% on a device).
#   catalogue_guard NEW_DB OLD_DB NEW_GZ OLD_GZ
# Prints what it compared; returns 1 when something looks broken. Run by this host's Node when it
# has node:sqlite, otherwise by the service's own image (Node 24), with only those files' folders.
catalogue_guard() {
  local script='
    const { DatabaseSync } = require("node:sqlite")
    const { statSync } = require("node:fs")
    const [newDb, oldDb, newGz, oldGz] = process.argv.slice(-4)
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
    let now, was
    try {
      now = read(newDb)
      was = read(oldDb)
    } catch (error) {
      console.log(`Looks broken: a catalogue could not be read (${error.message})`)
      process.exit(1)
    }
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
  '
  if command -v node >/dev/null 2>&1 && node -e 'require("node:sqlite")' >/dev/null 2>&1; then
    node --disable-warning=ExperimentalWarning -e "$script" "$@"
    return
  fi
  if ! command -v docker >/dev/null 2>&1 || ! docker image inspect watcher-api:latest >/dev/null 2>&1; then
    echo 'catalogue_guard: no Node with node:sqlite here and no watcher-api image, so the catalogue could not be checked'
    return 1
  fi
  local mounts=() f d
  for f in "$@"; do
    d=$(cd "$(dirname "$f")" && pwd)
    mounts+=(-v "$d:$d:ro")
  done
  local args=()
  for f in "$@"; do args+=("$(cd "$(dirname "$f")" && pwd)/$(basename "$f")"); done
  docker run --rm --network none --user 0:0 "${mounts[@]}" --entrypoint node watcher-api:latest \
    --disable-warning=ExperimentalWarning -e "$script" "${args[@]}"
}

# The guard for a publish: FROM's catalogue against DEST's, each unpacked beside FROM's for the
# check and removed after. ALLOW_SMALLER=1 publishes it even when the guard fails.
catalogue_check() {
  local from=$1 dest=$2 tmp failed=
  tmp=$(mktemp -d "$from/.guard.XXXXXX") || return 1
  if gunzip -c "$from/watcher.db.gz" >"$tmp/new.db" && gunzip -c "$dest/watcher.db.gz" >"$tmp/old.db"; then
    echo '--- the new catalogue against the one served'
    catalogue_guard "$tmp/new.db" "$tmp/old.db" "$from/watcher.db.gz" "$dest/watcher.db.gz" || failed=1
  else
    echo 'A catalogue could not be unpacked for the check.'
    failed=1
  fi
  rm -rf "$tmp"
  [ -n "$failed" ] || return 0
  if [ -n "${ALLOW_SMALLER:-}" ]; then
    echo 'ALLOW_SMALLER is set: publishing it anyway.'
    return 0
  fi
  echo "So it wasn't published (ALLOW_SMALLER=1 publishes it)." >&2
  return 1
}

publish_catalogue() {
  local from=$1 dest=$2 version old own f d
  local files='watcher.db.gz watcher.db.zst watcher.db.patch.gz watcher.db.patch.zst'
  local version_of='s/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p'
  version=$(sed -n "$version_of" "$from/watcher.db.json" | head -1)
  old=$(sed -n "$version_of" "$dest/watcher.db.json" 2>/dev/null | head -1 || true)
  if ! [[ $version =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]]; then
    echo "publish_catalogue: '$version' isn't a version this can publish" >&2
    return 1
  fi
  [ -f "$from/watcher.db.gz" ] || { echo "publish_catalogue: no $from/watcher.db.gz" >&2; return 1; }
  # 0. The guard, against the catalogue served now, if there is one.
  if [ "${3:-}" != guarded ] && [ -f "$dest/watcher.db.gz" ]; then
    catalogue_check "$from" "$dest" || return 1
  fi
  mkdir -p "$dest/v"
  # 1. The one served now, from before folders of their own, and the new one.
  if [[ $old =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]] && [ "$old" != "$version" ] && [ ! -d "$dest/v/$old" ]; then
    rm -rf "$dest/v/$old.next"
    mkdir "$dest/v/$old.next"
    for f in $files; do
      if [ -f "$dest/$f" ]; then ln "$dest/$f" "$dest/v/$old.next/$f"; fi
    done
    mv "$dest/v/$old.next" "$dest/v/$old"
  fi
  own=$dest/v/$version
  rm -rf "$own.next"
  mkdir "$own.next"
  for f in $files; do
    [ -f "$from/$f" ] || continue
    case $f in *.gz) gzip -t "$from/$f" ;; esac
    install -m 644 "$from/$f" "$own.next/$f"
  done
  rm -rf "$own"
  mv "$own.next" "$own"
  # 2. What's served now, kept as a set.
  for f in $files watcher.db.json; do
    rm -f "$dest/$f.previous"
    if [ -f "$dest/$f" ]; then ln "$dest/$f" "$dest/$f.previous"; fi
  done
  # 3. The folder's own files, then the note.
  for f in watcher.db.patch.gz watcher.db.patch.zst watcher.db.zst watcher.db.gz; do
    [ -f "$own/$f" ] || continue
    ln -f "$own/$f" "$dest/$f.next"
    mv -f "$dest/$f.next" "$dest/$f"
  done
  install -m 644 "$from/watcher.db.json" "$dest/watcher.db.json.next"
  mv -f "$dest/watcher.db.json.next" "$dest/watcher.db.json"
  # 4. What this version didn't make.
  for f in watcher.db.patch.gz watcher.db.patch.zst watcher.db.zst; do
    [ -f "$own/$f" ] || rm -f "$dest/$f"
  done
  # 5. Older versions' folders.
  for d in "$dest"/v/*; do
    [ -e "$d" ] || continue
    case ${d##*/} in "$version" | "$old") continue ;; esac
    rm -rf "$d"
  done
}
