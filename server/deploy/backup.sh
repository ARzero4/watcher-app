#!/bin/bash
# A consistent copy of the accounts database, made inside the running container.
set -euo pipefail
STAMP=$(date +%Y%m%d-%H%M%S)
docker exec watcher-api node -e "
  const { DatabaseSync } = require('node:sqlite')
  new DatabaseSync('/data/watcher-server.db').exec(\"VACUUM INTO '/data/backup-$STAMP.db'\")
"
mv "/opt/watcher/data/backup-$STAMP.db" "/opt/watcher/backups/watcher-$STAMP.db"
chmod 600 "/opt/watcher/backups/watcher-$STAMP.db"
find /opt/watcher/backups -name 'watcher-*.db' -mtime +14 -delete
