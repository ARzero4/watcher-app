#!/bin/bash
# A read-only report on watcher-api, for before and after a deploy. It prints no secrets: the
# admin token goes to curl through stdin, and logs and add-ons are filtered before printing.
# Run it as root on the VPS: bash /opt/watcher/deploy/status.sh 2>&1
set -uo pipefail

HOME_DIR=/opt/watcher
DOMAIN=api.abhiman.dev
T=$(sed -n 's/^WATCHER_DASHBOARD_SERVICE_TOKEN=//p' "$HOME_DIR/api.env" 2>/dev/null)

admin() {
  printf 'x-watcher-dashboard-token: %s\n' "$T" |
    curl -sS --max-time 10 -H @- "http://127.0.0.1:58101/admin/v1$1"
}
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$1"; }

echo '=== tools and space'
tar --version | head -1
df -h / /var/lib/docker /opt /root
free -m | head -2

echo '=== nginx'
nginx -t 2>&1 | tail -2
ls -l "/etc/nginx/sites-enabled/$DOMAIN.conf"
openssl x509 -enddate -noout -in "/etc/letsencrypt/live/$DOMAIN/fullchain.pem"
systemctl list-timers --all 2>/dev/null | grep -i certbot || echo 'no certbot timer'
ls /etc/cron.d | grep -i certbot || echo 'no certbot cron file'
stat -c '%a %U:%G %n' /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh 2>/dev/null || echo 'no reload hook'
stat -c '%a %U:%G %n' /etc/nginx/watcher-proxy.conf 2>/dev/null || echo 'no proxy secret file'

echo '=== container'
docker inspect -f '{{.Image}} {{.Config.Image}} {{.State.Status}} {{.State.StartedAt}} {{if .State.Health}}{{.State.Health.Status}}{{end}} restarts={{.RestartCount}}' watcher-api
docker images watcher-api --format '{{.Tag}} {{.ID}} {{.CreatedAt}}'
docker stats --no-stream --format '{{.CPUPerc}} {{.MemUsage}}' watcher-api
ss -tln | grep -E ':5810[01] '
docker system df

echo '=== others'
for u in https://license.spleetaudio.com/ https://spleetaudio.com/; do
  printf '%s %s\n' "$(code "$u")" "$u"
done
docker ps --format '{{.Names}} {{.Status}}' | grep mwk || echo 'no mwk containers running'

echo '=== public routes (GET)'
for p in /v1/health /v1/torrent-hosts /admin/v1/health; do
  printf '%s %s\n' "$(code "https://$DOMAIN$p")" "$p"
done

echo '=== admin api'
printf 'token length: %s\n' "${#T}"
admin /health; echo
admin /overview; echo
admin /torrent-hosts | grep -oE '"host":"[^"]*"' | tr '\n' ' '; echo
printf 'pending torrents on the first page: %s\n' "$(admin '/torrents?status=pending' | grep -o '"hash"' | wc -l)"
admin /addons | grep -oE '"(name|offersTorrents|torrentsTrusted|torrentLicence)":("[^"]*"|true|false|null)' | tr '\n' ' '; echo

echo '=== database'
ls -l "$HOME_DIR"/data/watcher-server.db*
# What grows: the database, the TMDB pictures kept for good, the posters and the catalogue.
du -sh "$HOME_DIR"/data/watcher-server.db* "$HOME_DIR/data/posters" "$HOME_DIR/data/art" "$HOME_DIR/data/catalogue" 2>/dev/null
docker exec watcher-api node -e '
  const { DatabaseSync } = require("node:sqlite")
  const db = new DatabaseSync("/data/watcher-server.db", { readOnly: true })
  const kept = db.prepare("SELECT 1 FROM sqlite_master WHERE name = ?").get("schema_version")
  console.log("schema version:", kept ? db.prepare("SELECT version FROM schema_version").get()?.version : "none")
  for (const { name } of db.prepare("SELECT name FROM sqlite_master WHERE type = ? ORDER BY name").all("table"))
    if (!name.startsWith("sqlite_")) console.log(name, db.prepare(`SELECT count(*) n FROM "${name}"`).get().n)'

echo '=== files'
stat -c '%a %U:%G %n' "$HOME_DIR" "$HOME_DIR/deploy" "$HOME_DIR/deploy/backup.sh" "$HOME_DIR/src" \
  "$HOME_DIR/compose.yaml" "$HOME_DIR/api.env" "$HOME_DIR/data" "$HOME_DIR/backups"
printf 'writable by group or others: %s\n' "$(find "$HOME_DIR" ! -type l -perm /022 | wc -l)"
DATA_UID=$(stat -c %u "$HOME_DIR/data")
printf 'data owner uid %s on this host: %s\n' "$DATA_UID" "$(getent passwd "$DATA_UID" | cut -d: -f1,6,7 || echo none)"
(cd "$HOME_DIR" && sha256sum deploy/backup.sh deploy/api.abhiman.dev.conf compose.yaml Dockerfile package.json src/*.js)
printf 'art files: %s\n' "$(find "$HOME_DIR/data/art" -type f | wc -l)"
cat "$HOME_DIR/data/catalogue/watcher.db.json"; echo

echo '=== backups'
printf 'count: %s\n' "$(ls -1 "$HOME_DIR/backups" | wc -l)"
ls -l "$HOME_DIR/backups" | tail -n +2
cat /etc/cron.d/watcher-backup
printf 'backup log bytes: %s\n' "$([ -f /var/log/watcher-backup.log ] && wc -c < /var/log/watcher-backup.log || echo 'no log')"
tail -5 /var/log/watcher-backup.log 2>/dev/null
NEWEST=$(ls -1 "$HOME_DIR/backups" | grep -E '^watcher-.*\.db$' | sort | tail -1)
# A copy is checked in a throwaway container with no network, so the backups stay untouched.
docker run --rm --network none --user 0:0 -v "$HOME_DIR/backups:/b:ro" \
  "$(docker inspect -f '{{.Image}}' watcher-api)" node -e '
    const fs = require("node:fs")
    const { DatabaseSync } = require("node:sqlite")
    fs.copyFileSync("/b/" + process.argv[1], "/tmp/check.db")
    const { integrity_check } = new DatabaseSync("/tmp/check.db").prepare("PRAGMA integrity_check").get()
    console.log("newest backup", process.argv[1], "integrity:", integrity_check)' "$NEWEST"

echo '=== tunnel key'
ssh-keygen -lf "$(getent passwd watcher-tunnel | cut -d: -f6)/.ssh/authorized_keys"

echo '=== log (addresses, queries, codes and long strings removed)'
printf 'starts: %s\n' "$(docker logs watcher-api 2>&1 | grep -c '^watcher-api is listening$')"
# Request lines are "req <id> <method> <path> <status> <ms>ms": counted by status, not listed.
echo 'requests by status:'
docker logs watcher-api 2>&1 | awk '$1 == "req" { print $5 }' | sort | uniq -c
docker logs watcher-api 2>&1 | grep -v -e '^watcher-api is listening$' -e '^req ' |
  sed -E 's#[a-zA-Z][a-zA-Z0-9+.-]*://[^[:space:]"]*#<address>#g; s#[?][^[:space:]"]*#?<query>#g; s#[A-Za-z0-9]{4}(-[A-Za-z0-9]{4}){3}#<code>#g; s#[A-Za-z0-9_-]{24,}#<long>#g' |
  sort | uniq -c | sort -rn | head -20
echo 'END'
