#!/bin/bash
# Puts a backup back in place of the live database. Run it as root on the VPS:
#   bash /opt/watcher/deploy/restore.sh watcher-YYYYMMDD-HHMMSS.db
# Watcher is stopped while it runs. The database it replaces is kept in backups/ as
# pre-restore-<time>.db, with its write-ahead log, so the restore itself can be undone.
set -euo pipefail
HOME_DIR=/opt/watcher
NAME=${1:-}
if [[ ! "$NAME" =~ ^watcher-[0-9]{8}-[0-9]{6}\.db$ ]] || [ ! -f "$HOME_DIR/backups/$NAME" ]; then
  echo 'Name one of these backups:'
  ls -1 "$HOME_DIR/backups" | grep -E '^watcher-[0-9]{8}-[0-9]{6}\.db$' || echo '(none)'
  exit 1
fi
STAMP=$(date +%Y%m%d-%H%M%S)
OWNER=$(stat -c %u:%g "$HOME_DIR/data")
cd "$HOME_DIR"

docker compose stop watcher-api
for part in '' -wal; do
  if [ -f "data/watcher-server.db$part" ]; then
    mv "data/watcher-server.db$part" "backups/pre-restore-$STAMP.db$part"
    chmod 600 "backups/pre-restore-$STAMP.db$part"
  fi
done
rm -f data/watcher-server.db-shm
cp "backups/$NAME" data/watcher-server.db
chown "$OWNER" data/watcher-server.db
chmod 600 data/watcher-server.db
echo "restored $NAME; the database it replaced is backups/pre-restore-$STAMP.db"

docker compose up -d --no-build
for _ in $(seq 1 40); do
  if curl -sf --max-time 2 http://127.0.0.1:58100/v1/health >/dev/null; then
    echo 'watcher-api is answering'
    exit 0
  fi
  sleep 1
done
echo 'watcher-api is not answering. To undo, run this script again after moving'
echo "backups/pre-restore-$STAMP.db back to data/watcher-server.db."
exit 1
