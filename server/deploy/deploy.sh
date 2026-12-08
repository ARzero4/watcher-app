#!/bin/bash
# Runs on the VPS, from deploy.ps1. Everything Watcher owns stays in /opt/watcher. Outside it,
# it adds only its own nginx site and the secret header that site sends, a certbot hook that
# reloads nginx, the tunnel user's key and the backup cron file. A step that fails puts back
# what it replaced.
set -euo pipefail

UPLOAD=/root/watcher-upload
HOME_DIR=/opt/watcher
DOMAIN=api.abhiman.dev
SITE=/etc/nginx/sites-available/$DOMAIN.conf
LINK=/etc/nginx/sites-enabled/$DOMAIN.conf
PROXY_CONF=/etc/nginx/watcher-proxy.conf
HOOK=/etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
TUNNEL_USER=watcher-tunnel
NODE_UID=10001
# The VPS's daily catalogue build (MoviePedia scripts/daily-vps), when it's there: its publish
# and a catalogue sent with a deploy take turns on its publish.lock.
DAILY_ROOT=/opt/moviepedia-collect/daily

drop_site() {
  rm -f "$LINK" "$SITE"
  nginx -t -q && systemctl reload nginx
}
healthy() {
  for _ in $(seq 1 40); do
    curl -sf --max-time 2 http://127.0.0.1:58100/v1/health >/dev/null && return 0
    sleep 1
  done
  return 1
}
# Puts the previous image back, owning the data as it did, and stops the deploy.
roll_back() {
  if ! docker image inspect watcher-api:previous >/dev/null 2>&1; then
    echo 'there is no previous version to go back to'
    exit 1
  fi
  local owner
  owner=$(docker run --rm --network none --entrypoint sh watcher-api:previous -c 'echo "$(id -u):$(id -g)"')
  chown -R "$owner" "$HOME_DIR/data"
  # pipefail makes compose's own failure count, not tail's success.
  if ! { docker tag watcher-api:previous "$IMAGE" && docker compose up -d --no-build --force-recreate 2>&1 | tail -4; }; then
    echo 'the previous version could not be started either'
    exit 1
  fi
  if healthy; then
    echo 'rolled back: the previous version is running and answering'
  else
    echo 'rolled back, but the previous version is not answering either'
  fi
  exit 1
}

# A rejected config puts Watcher's site back below, so one that already fails for another
# reason must stop the deploy before anything changes.
nginx -t -q || { echo 'nginx -t fails before any change, so nothing was deployed'; exit 1; }
# The container's user owns Watcher's data, so no account on this host may share its uid.
if getent passwd "$NODE_UID" >/dev/null; then
  echo "uid $NODE_UID is $(getent passwd "$NODE_UID" | cut -d: -f1) on this host, so nothing was deployed"
  exit 1
fi

echo '=== files'
mkdir -p "$HOME_DIR/data/catalogue" "$HOME_DIR/data/art" "$HOME_DIR/backups"
# Replaced, not extracted over, so a file taken out of the code doesn't stay. The running
# container has its own copy in its image.
rm -rf "$HOME_DIR/src"
# Archives made on Windows mark everything writable by everyone, and root runs files from here,
# so permissions come from the umask instead and anything an earlier deploy left open is closed.
tar --no-same-permissions -xzf "$UPLOAD/service.tgz" -C "$HOME_DIR"
# Posters and the catalogue come only when they changed (deploy.ps1 compares them first).
if [ -f "$UPLOAD/art.tgz" ]; then
  # Unpacked beside the old ones and swapped in, so a poster taken out on the PC goes here too
  # and the service never sees half a folder.
  rm -rf "$HOME_DIR/data/.art-new" "$HOME_DIR/data/.art-old"
  mkdir -p "$HOME_DIR/data/.art-new"
  tar --no-same-permissions -xzf "$UPLOAD/art.tgz" -C "$HOME_DIR/data/.art-new"
  mv "$HOME_DIR/data/art" "$HOME_DIR/data/.art-old"
  mv "$HOME_DIR/data/.art-new/art" "$HOME_DIR/data/art"
  rm -rf "$HOME_DIR/data/.art-new" "$HOME_DIR/data/.art-old"
  echo 'posters updated'
else
  echo 'posters unchanged'
fi
if [ -f "$UPLOAD/watcher.db.json" ]; then
  # Swapped in as the VPS's daily publish does it (WatcherApp/tool/vps-catalogue.sh), under the
  # same lock so the two never overlap: each file in by a rename, the patch first and the note
  # naming them last, so a device never reads of a version or a patch not there yet, and never
  # downloads half a file. The catalogue replaced is kept as .previous.
  CAT="$HOME_DIR/data/catalogue"
  if [ -d "$DAILY_ROOT" ]; then
    exec 8>"$DAILY_ROOT/publish.lock"
    flock -w 3600 8 || { echo 'the daily publish held the catalogue for an hour, so the deploy stopped after the code was unpacked'; exit 1; }
  fi
  gzip -t "$UPLOAD/watcher.db.gz"
  cp -p "$CAT/watcher.db.gz" "$CAT/watcher.db.gz.previous" 2>/dev/null || true
  cp -p "$CAT/watcher.db.json" "$CAT/watcher.db.json.previous" 2>/dev/null || true
  # The patch and format 3's .zst (deploy.ps1 sends those the note goes with), then the .gz, and
  # the note naming them last.
  for file in watcher.db.patch.gz watcher.db.patch.zst watcher.db.zst; do
    [ -f "$UPLOAD/$file" ] || continue
    case $file in *.gz) gzip -t "$UPLOAD/$file" ;; esac
    install -m 644 "$UPLOAD/$file" "$CAT/$file.next"
    mv -f "$CAT/$file.next" "$CAT/$file"
  done
  install -m 644 "$UPLOAD/watcher.db.gz" "$CAT/watcher.db.gz.next"
  install -m 644 "$UPLOAD/watcher.db.json" "$CAT/watcher.db.json.next"
  mv -f "$CAT/watcher.db.gz.next" "$CAT/watcher.db.gz"
  mv -f "$CAT/watcher.db.json.next" "$CAT/watcher.db.json"
  # What wasn't sent goes, as the VPS's publish does: a format 3 app is never sent a .zst or a
  # patch from another version than the note names.
  for file in watcher.db.patch.gz watcher.db.patch.zst watcher.db.zst; do
    [ -f "$UPLOAD/$file" ] || rm -f "$CAT/$file"
  done
  # The lock goes at once: nothing after this touches the catalogue.
  exec 8>&-
  echo "catalogue updated: $(cat "$CAT/watcher.db.json")"
else
  echo 'catalogue unchanged'
fi
chmod -R go-w "$HOME_DIR"
chmod 700 "$HOME_DIR/data" "$HOME_DIR/backups" "$HOME_DIR/deploy/backup.sh" "$HOME_DIR/deploy/restore.sh"

echo '=== backup and previous image'
# Before the data changes owner, while the running container can still write a copy.
if docker inspect watcher-api >/dev/null 2>&1 && [ -f "$HOME_DIR/data/watcher-server.db" ]; then
  "$HOME_DIR/deploy/backup.sh"
  docker tag "$(docker inspect -f '{{.Image}}' watcher-api)" watcher-api:previous
  echo 'backed up, and the running image is kept as watcher-api:previous'
else
  echo 'no container yet, so there was nothing to keep'
fi

echo '=== secrets'
umask 077
if [ ! -f "$HOME_DIR/api.env" ]; then
  {
    echo "WATCHER_TOKEN_SECRET=$(openssl rand -hex 32)"
    echo "WATCHER_DASHBOARD_SERVICE_TOKEN=$(openssl rand -hex 32)"
    echo 'WATCHER_VERSION=1.0.0'
  } > "$HOME_DIR/api.env"
  echo created
else
  echo 'kept the existing ones'
fi
# nginx sends this with each request, so the service believes X-Real-IP from nginx alone. It
# goes into a file only root reads, which Watcher's site includes.
if ! grep -q '^WATCHER_PROXY_SECRET=' "$HOME_DIR/api.env"; then
  echo "WATCHER_PROXY_SECRET=$(openssl rand -hex 32)" >> "$HOME_DIR/api.env"
  echo 'added the proxy secret'
fi
# Whose hand-marked skip times, and sure matches, are served at once (src/segments.js): the
# owner's. Anyone else's wait for a second person to agree. Added once; an edit there stays.
if ! grep -q '^WATCHER_SKIP_MARKERS=' "$HOME_DIR/api.env"; then
  echo 'WATCHER_SKIP_MARKERS=arzero4' >> "$HOME_DIR/api.env"
  echo 'added the skip-time marker'
fi
# This VPS's own public addresses, which add-ons may not lead the service to (src/hosts.js): a
# container reaching them arrives from inside. Added once (IPv6 by its /64); delete the line and
# deploy again after the addresses change, or edit it.
if ! grep -q '^WATCHER_OWN_ADDRESSES=' "$HOME_DIR/api.env"; then
  OWN=$(ip -o addr show scope global 2>/dev/null |
    awk '{ split($4, a, "/"); if ($3 == "inet6") print a[1] "/64"; else if ($3 == "inet") print a[1] }' | sort -u | paste -sd, -)
  if [ -n "$OWN" ]; then
    echo "WATCHER_OWN_ADDRESSES=$OWN" >> "$HOME_DIR/api.env"
    echo "added this VPS's own addresses for the add-on checks: $OWN"
  else
    echo "WARNING: this VPS's addresses could not be read; add WATCHER_OWN_ADDRESSES to api.env by hand"
  fi
fi
PROXY_SECRET=$(sed -n 's/^WATCHER_PROXY_SECRET=//p' "$HOME_DIR/api.env")
printf 'proxy_set_header X-Watcher-Proxy "%s";\n' "$PROXY_SECRET" > "$PROXY_CONF.new"
unset PROXY_SECRET
chmod 600 "$PROXY_CONF.new"
mv "$PROXY_CONF.new" "$PROXY_CONF"
umask 022

echo '=== container'
cd "$HOME_DIR"
IMAGE=$(docker compose config --images | head -1)
# The whole build log is kept; a failed build changes nothing, as the old container still runs.
if ! docker compose build --pull > "$HOME_DIR/deploy-build.log" 2>&1; then
  chmod 600 "$HOME_DIR/deploy-build.log"
  tail -20 "$HOME_DIR/deploy-build.log"
  echo 'the build failed, so the previous version still runs'
  exit 1
fi
chmod 600 "$HOME_DIR/deploy-build.log"
chown -R "$NODE_UID:$NODE_UID" "$HOME_DIR/data"
if ! docker compose up -d --no-build 2>&1 | tail -4; then
  echo 'the new version could not be started, so the previous one goes back'
  roll_back
fi
if healthy; then
  curl -sf --max-time 3 http://127.0.0.1:58100/v1/health; echo
else
  echo 'the new version failed its health check, so the previous one goes back'
  roll_back
fi

echo '=== certificate'
if [ ! -d "/etc/letsencrypt/live/$DOMAIN" ]; then
  cat > "$SITE" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;
    location /.well-known/acme-challenge/ { root /var/www/html; }
    location / { return 404; }
}
EOF
  ln -sf "$SITE" "$LINK"
  nginx -t -q || { drop_site; echo 'nginx rejected the temporary site'; exit 1; }
  systemctl reload nginx
  certbot certonly --webroot -w /var/www/html -d "$DOMAIN" \
    --non-interactive --agree-tos --register-unsafely-without-email \
    || { drop_site; echo 'certificate failed'; exit 1; }
fi

echo '=== nginx site'
# The site there now is kept, and put back if nginx rejects the new one.
HAD_SITE=
# Whether the site changes, which is when the certificate test below is worth running.
SITE_CHANGED=1
if [ -f "$SITE" ]; then
  cp -p "$SITE" "$SITE.bak"
  HAD_SITE=1
  cmp -s "$SITE" "$HOME_DIR/deploy/$DOMAIN.conf" && SITE_CHANGED=
fi
cp "$HOME_DIR/deploy/$DOMAIN.conf" "$SITE"
ln -sf "$SITE" "$LINK"
if ! nginx -t; then
  if [ -n "$HAD_SITE" ]; then
    cp -p "$SITE.bak" "$SITE"
    nginx -t -q && systemctl reload nginx
    echo 'nginx rejected the new site, so the previous one was put back'
  else
    drop_site
    echo 'nginx rejected the site, so it was removed'
  fi
  exit 1
fi
systemctl reload nginx

echo '=== certificate renewal'
# certbot runs deploy hooks after it renews any certificate, so nginx serves the new one.
mkdir -p "$(dirname "$HOOK")"
cat > "$HOOK" <<'EOF'
#!/bin/sh
# Installed by Watcher's deploy.sh: serves a renewed certificate straight away.
nginx -t && systemctl reload nginx
EOF
chmod 755 "$HOOK"
echo "reload hook: $HOOK"

echo '=== tunnel user'
id "$TUNNEL_USER" >/dev/null 2>&1 || useradd --system --create-home --shell /usr/sbin/nologin "$TUNNEL_USER"
TUNNEL_HOME=$(getent passwd "$TUNNEL_USER" | cut -d: -f6)
KEYS="$TUNNEL_HOME/.ssh/authorized_keys"
install -d -m 700 -o "$TUNNEL_USER" -g "$TUNNEL_USER" "$TUNNEL_HOME/.ssh"
# Added if missing, so any other key there stays.
TUNNEL_PUB=$(tr -d '\r' < "$UPLOAD/tunnel.pub")
TUNNEL_KEY=$(printf '%s\n' "$TUNNEL_PUB" | awk '{print $2}')
if [ -f "$KEYS" ] && grep -qF "$TUNNEL_KEY" "$KEYS"; then
  echo 'the tunnel key is already there'
else
  echo "restrict,port-forwarding,permitopen=\"127.0.0.1:58101\" $TUNNEL_PUB" >> "$KEYS"
  echo 'added the tunnel key'
fi
chown "$TUNNEL_USER:$TUNNEL_USER" "$KEYS"
chmod 600 "$KEYS"

echo '=== daily backup'
cat > /etc/cron.d/watcher-backup <<'EOF'
# Watcher's accounts, each day at 03:17, keeping 14 days.
17 3 * * * root /opt/watcher/deploy/backup.sh >> /var/log/watcher-backup.log 2>&1
EOF
chmod 644 /etc/cron.d/watcher-backup
chmod 700 "$HOME_DIR/deploy/backup.sh"
"$HOME_DIR/deploy/backup.sh"
ls -la "$HOME_DIR/backups" | tail -1

echo '=== live'
printf 'public health: '; curl -s --max-time 10 "https://$DOMAIN/v1/health"; echo
printf 'admin on public address (want 404): '
curl -s -o /dev/null -w '%{http_code}\n' --max-time 10 "https://$DOMAIN/admin/v1/health"
printf 'admin port open to the internet (want no): '
ss -tln | grep -qE '(0\.0\.0\.0|\[::\]|\*):5810[01] ' && echo YES || echo no

# Reported, not required: a failure here doesn't undo the deploy. Only when the site changed,
# as only that can stop renewal, and for a minute at most: Let's Encrypt's test servers can hang.
if [ -n "$SITE_CHANGED" ]; then
  echo '=== certificate dry run'
  if timeout 60 certbot renew --dry-run --cert-name "$DOMAIN" > "$HOME_DIR/deploy-certbot.log" 2>&1; then
    echo 'certbot renew --dry-run: ok'
  else
    echo 'certbot renew --dry-run failed or took over a minute, see deploy-certbot.log (the deploy carries on):'
    tail -5 "$HOME_DIR/deploy-certbot.log"
  fi
fi

rm -rf "$UPLOAD"
echo DONE
