#!/bin/bash
# A consistent copy of the accounts database. Made inside the running container, or, when it
# isn't running, in a throwaway one with no network that mounts the same data folder.
set -euo pipefail
HOME_DIR=/opt/watcher
STAMP=$(date +%Y%m%d-%H%M%S)
[ -f "$HOME_DIR/data/watcher-server.db" ] || { echo 'no database yet, so nothing to back up'; exit 0; }
COPY="
  const { DatabaseSync } = require('node:sqlite')
  new DatabaseSync('/data/watcher-server.db').exec(\"VACUUM INTO '/data/backup-$STAMP.db'\")
"
if [ "$(docker inspect -f '{{.State.Running}}' watcher-api 2>/dev/null)" = true ]; then
  docker exec watcher-api node -e "$COPY"
else
  IMAGE=$(docker inspect -f '{{.Image}}' watcher-api 2>/dev/null || echo watcher-api:latest)
  docker run --rm --network none --user "$(stat -c %u:%g "$HOME_DIR/data")" \
    -v "$HOME_DIR/data:/data" "$IMAGE" node -e "$COPY"
fi
mv "$HOME_DIR/data/backup-$STAMP.db" "$HOME_DIR/backups/watcher-$STAMP.db"
chmod 600 "$HOME_DIR/backups/watcher-$STAMP.db"
find "$HOME_DIR/backups" -name 'watcher-*.db' -mtime +14 -delete
