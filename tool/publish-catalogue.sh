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
