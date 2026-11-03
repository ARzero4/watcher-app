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

# The backup is checked before anything is stopped, so a damaged one never replaces a working
# database. A copy is checked, in a throwaway container with no network, as backup.sh makes them.
IMAGE=$(docker inspect -f '{{.Image}}' watcher-api 2>/dev/null || echo watcher-api:latest)
CHECK=$(docker run --rm --network none --user 0:0 -v "$HOME_DIR/backups:/b:ro" "$IMAGE" node -e '
  const fs = require("node:fs")
  const { DatabaseSync } = require("node:sqlite")
  fs.copyFileSync("/b/" + process.argv[1], "/tmp/check.db")
  const rows = new DatabaseSync("/tmp/check.db").prepare("PRAGMA integrity_check").all()
  console.log(rows.map((r) => r.integrity_check).join("; "))' "$NAME" || true)
if [ "$CHECK" != ok ]; then
  echo "$NAME failed its integrity check, so nothing was changed:"
  echo "$CHECK" | head -5
  exit 1
fi
echo "$NAME passed its integrity check"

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
echo "restored $NAME; the database it replaced is backups/pre-restore-$STAMP.db, with its -wal beside it if it had one"

docker compose up -d --no-build
for _ in $(seq 1 40); do
  if curl -sf --max-time 2 http://127.0.0.1:58100/v1/health >/dev/null; then
    echo 'watcher-api is answering'
    exit 0
  fi
  sleep 1
done
# The replaced database is only whole with its write-ahead log, so both go back, and the
# restored one's log and index are removed first so they can't be read against it.
echo 'watcher-api is not answering. To undo: docker compose stop watcher-api, delete'
echo 'data/watcher-server.db-wal and data/watcher-server.db-shm, move these back, then start it again:'
echo "  backups/pre-restore-$STAMP.db     -> data/watcher-server.db"
if [ -f "backups/pre-restore-$STAMP.db-wal" ]; then
  echo "  backups/pre-restore-$STAMP.db-wal -> data/watcher-server.db-wal"
fi
exit 1
