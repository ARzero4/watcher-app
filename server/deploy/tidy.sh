#!/bin/bash
# Clears what the service leaves behind in /opt/watcher and no longer needs. MoviePedia's daily
# run calls it at the end of each good run (its scripts/daily-vps/tidy.sh), or by hand:
#   bash /opt/watcher/deploy/tidy.sh --dry-run   lists what would go, with sizes; deletes nothing
#   bash /opt/watcher/deploy/tidy.sh             deletes it
# What goes:
#   - data/catalogue: a file or folder half swapped in (*.next) more than an hour old, under the
#     publish lock, a patch watcher.db.json no longer names, and a version's folder (v/<version>/,
#     tool/publish-catalogue.sh) for neither the version served nor the one in .previous. The
#     service serves only the current catalogue and the one patch from the version before
#     (viewer.js), and devices ask for nothing else, so the catalogue, its note, the patch, those
#     two versions' folders and the .previous set (to put back by hand) stay
#   - data/releases: packages of versions other than latest.json's and the one before (as
#     tool/publish-update.ps1 keeps), and an upload's incoming/ untouched for a day. Versions newer
#     than latest.json's are an upload under way, and stay
#   - data/availability.backup-*.json older than 14 days, always keeping the newest 3, and the
#     source check's half-written copies older than a day
#   - backups/watcher-*.db older than 14 days, always keeping the newest 3 (backup.sh keeps 14
#     days too, but this keeps some when backups have stopped)
#   - leftovers a day old: a database copy backup.sh didn't move (data/backup-*.db), catalogues
#     unpacked by a step that stopped (data/.requests-catalogue.db, .availability-catalogue.db and
#     .sources-catalogue.db.tmp; the service keeps .sources-catalogue.db open, so it stays), a
#     poster swap (data/.art-new, data/.art-old) and pictures half fetched (data/posters/w*/*.part)
#   - TMDB pictures fetched when asked for (data/posters, every size but the pack's, w342, which
#     fill-pictures.js fetched ahead): those not looked at in TIDY_PICTURE_DAYS (30), and then the
#     least recently looked at until they take no more than TIDY_PICTURES_MB (3072). The service
#     fetches one again if it's asked for (and none while the disk is low)
#   - /var/log/watcher-backup.log cut to its last 2,000 lines once over 1 MB
#   - Docker: Watcher's own images only. Untagged ones (left by each build) and watcher-api tags
#     other than latest and previous, made more than 7 days ago and used by no container. An image
#     counts as Watcher's by its label alone (dev.abhiman.app=watcher, which every build has had
#     since the Dockerfile set it): another project's image built to the same layout is never
#     taken for one. The build cache is left alone: Docker can't clear it for one project, and
#     it's shared with mwk's and Spleet's builds
# Nothing of mwk or Spleet is touched: every path is under /opt/watcher (or the one log above),
# and images are removed without -f, so one in use stays.
set -euo pipefail

HOME_DIR=${WATCHER_HOME:-/opt/watcher}
DATA=$HOME_DIR/data
BACKUP_LOG=/var/log/watcher-backup.log
PUBLISH_LOCK=${DAILY_ROOT:-/opt/moviepedia-collect/daily}/publish.lock
image_days=${TIDY_IMAGE_DAYS:-7}
picture_days=${TIDY_PICTURE_DAYS:-30}
pictures_mb=${TIDY_PICTURES_MB:-3072}

dry=''
for a in "$@"; do
  case $a in
    --dry-run) dry=1 ;;
    *) echo "usage: $0 [--dry-run]" >&2; exit 2 ;;
  esac
done

freed=0
items=0
human() { numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "$1 bytes"; }
# Removes one file or folder (or says it would), counting its size; only under /opt/watcher.
drop() {
  local p=$1 why=$2 bytes
  [ -e "$p" ] || [ -L "$p" ] || return 0
  case "$p" in
    "$HOME_DIR"/*) ;;
    *) echo "refused (outside $HOME_DIR): $p"; return 0 ;;
  esac
  case "${p,,}" in *mwk* | *spleet*) echo "refused (not Watcher's): $p"; return 0 ;; esac
  bytes=$(du -sb -- "$p" 2>/dev/null | cut -f1 || true)
  bytes=${bytes:-0}
  if [ -n "$dry" ]; then
    echo "would remove $p ($(human "$bytes")): $why"
  elif rm -rf -- "$p"; then
    echo "removed $p ($(human "$bytes")): $why"
  else
    echo "could not remove $p"
    return 0
  fi
  freed=$((freed + bytes))
  items=$((items + 1))
}
# The paths a command prints, one a line, each dropped for [why]. Read in this shell (not a
# pipe's), so the counts add up.
drop_each() {
  local why=$1 p
  shift
  while IFS= read -r p; do
    if [ -n "$p" ]; then drop "$p" "$why"; fi
  done < <("$@" 2>/dev/null || true)
}
# Dated or stamped backups in [dir] matching [pattern] (newest last by name): those beyond the
# newest [keep] and older than [days].
old_backups() {
  local dir=$1 pattern=$2 keep=$3 days=$4 name
  [ -d "$dir" ] || return 0
  find "$dir" -maxdepth 1 -type f -name "$pattern" -printf '%f\n' | sort | head -n "-$keep" |
    while IFS= read -r name; do
      if [ -n "$(find "$dir/$name" -mtime "+$days")" ]; then echo "$dir/$name"; fi
    done
}

# The catalogue folder, under the lock the daily publish and a deploy take to swap it.
cat_dir=$DATA/catalogue
if [ -d "$cat_dir" ]; then
  if [ -d "$(dirname "$PUBLISH_LOCK")" ]; then exec 8>"$PUBLISH_LOCK"; fi
  if [ ! -d "$(dirname "$PUBLISH_LOCK")" ] || flock -n 8; then
    # The folder's own catalogue and, while two formats are built, format3/'s (vps-catalogue.sh).
    drop_each 'half swapped in by a publish that stopped' \
      find "$cat_dir" -maxdepth 3 -name '*.next' -mmin +60 -prune
    for edition in "$cat_dir" "$cat_dir"/format*/; do
      edition=${edition%/}
      # Versions' folders: the one served and the one in .previous stay.
      served=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$edition/watcher.db.json" 2>/dev/null | head -1 || true)
      before=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$edition/watcher.db.json.previous" 2>/dev/null | head -1 || true)
      if [ -n "$served" ]; then
        for version_dir in "$edition"/v/*/; do
          [ -d "$version_dir" ] || continue
          version_dir=${version_dir%/}
          case ${version_dir##*/} in "$served" | "$before" | *.next) continue ;; esac
          drop "$version_dir" "the files of catalogue ${version_dir##*/}, neither served nor the one before"
        done
      fi
      for patch in "$edition/watcher.db.patch.gz" "$edition/watcher.db.patch.zst"; do
        if [ -f "$patch" ] && [ -f "$edition/watcher.db.json" ] &&
            ! grep -q '"patch"' "$edition/watcher.db.json"; then
          drop "$patch" 'a patch the catalogue being served no longer names'
        fi
      done
    done
  else
    echo 'the catalogue is being published; its folder is left for next time'
  fi
  exec 8>&-
fi

# Releases: latest.json's version and the one before it.
releases=$DATA/releases
if [ -f "$releases/latest.json" ]; then
  latest=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([0-9][0-9.]*\)".*/\1/p' "$releases/latest.json" | head -1)
  if [ -n "$latest" ]; then
    versions=$(find "$releases" -maxdepth 1 -type f -name 'Watcher-*' -printf '%f\n' |
      sed -n 's/^Watcher-\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)-.*/\1/p' | sort -uV)
    before=$(printf '%s\n' "$versions" | awk -v l="$latest" '$0 == l { print prev; exit } { prev = $0 }')
    for v in $versions; do
      [ "$v" = "$latest" ] || [ "$v" = "$before" ] && continue
      # Newer than latest.json: an upload under way.
      [ "$(printf '%s\n%s\n' "$v" "$latest" | sort -V | tail -1)" = "$latest" ] || continue
      drop_each "Watcher $v, older than the two versions kept ($latest and ${before:-none})" \
        find "$releases" -maxdepth 1 -type f -name "Watcher-$v-*"
    done
  fi
fi
drop_each 'an upload that stopped a day ago or more' \
  find "$releases" -maxdepth 1 -type d -name incoming -mtime +1

# The source check's dated backups (availability.js keeps 7) and half-written copies.
drop_each 'a source check backup older than 14 days (the newest 3 are kept)' \
  old_backups "$DATA" 'availability.backup-*.json' 3 14
drop_each 'a half-written copy from a check that stopped' \
  find "$DATA" -maxdepth 1 -type f -name 'availability*.tmp-*' -mmin +1440

# The accounts database's backups (backup.sh).
drop_each 'an accounts backup older than 14 days (the newest 3 are kept)' \
  old_backups "$HOME_DIR/backups" 'watcher-*.db' 3 14

# Leftovers of steps that stopped.
drop_each 'left by a step that stopped' \
  find "$DATA" -maxdepth 1 \( -name 'backup-*.db' -o -name '.requests-catalogue.db' \
    -o -name '.availability-catalogue.db' -o -name '.sources-catalogue.db.tmp' -o -name '.art-new' -o -name '.art-old' \) -mmin +1440
drop_each 'a picture half fetched' \
  find "$DATA/posters" -mindepth 2 -maxdepth 2 -type f -name '*.part' -mmin +1440

# TMDB pictures fetched as asked for (not the pack): unused for a month, then the least recently
# looked at past the size. By when each was last read (atime; Linux's relatime updates it at least
# daily), so pictures the apps still show stay.
pictures_on_demand() {
  [ -d "$DATA/posters" ] || return 0
  find "$DATA/posters" -mindepth 2 -maxdepth 2 -type f \( -name '*.jpg' -o -name '*.png' \) ! -path "$DATA/posters/w342/*" -printf '%A@ %s %p\n'
}
old_pictures() {
  local cutoff
  cutoff=$(date -u -d "$picture_days days ago" +%s)
  pictures_on_demand | awk -v c="$cutoff" '$1 < c { sub(/^[^ ]+ [^ ]+ /, ""); print }'
}
drop_each "a picture not looked at in $picture_days days (fetched again if asked for)" old_pictures
too_many_pictures() {
  # The most recently looked at first; those after the size is reached go.
  pictures_on_demand | sort -rn | awk -v most="$((pictures_mb * 1024 * 1024))" '{ total += $2; if (total > most) { sub(/^[^ ]+ [^ ]+ /, ""); print } }'
}
drop_each "a picture past the ${pictures_mb} MB kept (the least recently looked at go first)" too_many_pictures

# The backup cron's log, which only grows.
if [ -f "$BACKUP_LOG" ] && [ "$(stat -c %s "$BACKUP_LOG")" -gt 1000000 ]; then
  bytes=$(stat -c %s "$BACKUP_LOG")
  if [ -n "$dry" ]; then
    echo "would cut $BACKUP_LOG ($(human "$bytes")) to its last 2000 lines"
  else
    tail -n 2000 "$BACKUP_LOG" >"$BACKUP_LOG.next" && mv -f "$BACKUP_LOG.next" "$BACKUP_LOG"
    freed=$((freed + bytes - $(stat -c %s "$BACKUP_LOG")))
    items=$((items + 1))
    echo "cut $BACKUP_LOG to its last 2000 lines"
  fi
fi

# Docker: Watcher's own images, made more than $image_days days ago.
if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
  oldest=$(date -u -d "$image_days days ago" +%s)
  running=$(docker inspect -f '{{.Image}}' watcher-api 2>/dev/null || true)
  # Images any container uses, running or not: never removed (rmi without -f refuses anyway).
  used=$(docker ps -aq | xargs -r docker inspect -f '{{.Image}}' 2>/dev/null || true)
  # And what latest and previous name: another tag of the same image frees nothing.
  used+=$'\n'$(docker image inspect -f '{{.Id}}' watcher-api:latest watcher-api:previous 2>/dev/null || true)
  # Watcher's by its label only.
  watchers() {
    [ "$(docker image inspect -f '{{index .Config.Labels "dev.abhiman.app"}}' "$1" 2>/dev/null)" = watcher ]
  }
  old_enough() {
    local created
    created=$(docker image inspect -f '{{.Created}}' "$1" 2>/dev/null) || return 1
    [ "$(date -u -d "$created" +%s)" -lt "$oldest" ]
  }
  remove_image() {
    local ref=$1 id=$2 why=$3 bytes
    bytes=$(docker image inspect -f '{{.Size}}' "$id" 2>/dev/null || echo 0)
    if [ -n "$dry" ]; then
      echo "would remove image $ref (up to $(human "$bytes")): $why"
    elif docker rmi "$ref" >/dev/null 2>&1; then
      echo "removed image $ref (up to $(human "$bytes")): $why"
    else
      echo "image $ref is still in use; kept"
      return 0
    fi
    freed=$((freed + bytes))
    items=$((items + 1))
  }
  for id in $(docker images --filter dangling=true -q --no-trunc | sort -u); do
    [ "$id" != "$running" ] || continue
    printf '%s\n' "$used" | grep -qx "$id" && continue
    watchers "$id" && old_enough "$id" || continue
    remove_image "$id" "$id" "an untagged Watcher image over $image_days days old"
  done
  while IFS=' ' read -r ref id; do
    [ -n "$ref" ] || continue
    case $ref in watcher-api:latest | watcher-api:previous) continue ;; esac
    [ "$id" != "$running" ] || continue
    printf '%s\n' "$used" | grep -qx "$id" && continue
    watchers "$id" && old_enough "$id" || continue
    remove_image "$ref" "$id" "an older Watcher build over $image_days days old"
  done < <(docker images watcher-api --format '{{.Repository}}:{{.Tag}} {{.ID}}' --no-trunc | grep -v ':<none> ' || true)
else
  echo 'Docker is not answering; images left alone'
fi

verb=freed
[ -z "$dry" ] || verb='would free'
echo "$(date -u +%FT%TZ) Watcher tidy: $verb $(human "$freed") ($items items)"
