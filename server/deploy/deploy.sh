#!/bin/bash
# Runs on the VPS, from deploy.ps1. Everything Watcher owns stays in /opt/watcher. It touches
# nginx only by adding its own site, and removes that site again if nginx rejects it.
set -euo pipefail

UPLOAD=/root/watcher-upload
HOME_DIR=/opt/watcher
DOMAIN=api.abhiman.dev
SITE=/etc/nginx/sites-available/$DOMAIN.conf
LINK=/etc/nginx/sites-enabled/$DOMAIN.conf
TUNNEL_USER=watcher-tunnel
NODE_UID=1000

others() {
  for u in https://license.spleetaudio.com/ https://spleetaudio.com/; do
    printf '%s %s\n' "$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$u")" "$u"
  done
  docker ps --format '{{.Names}} {{.Status}}' | grep mwk || echo 'no mwk containers running'
}
drop_site() {
  rm -f "$LINK" "$SITE"
  nginx -t -q && systemctl reload nginx
}

echo '=== others before'; others
# A rejected config removes Watcher's site below, so one that already fails for another reason
# must stop the deploy before anything changes.
nginx -t -q || { echo 'nginx -t fails before any change, so nothing was deployed'; exit 1; }

echo '=== files'
mkdir -p "$HOME_DIR/data/catalogue" "$HOME_DIR/data/art" "$HOME_DIR/backups"
# Archives made on Windows mark everything writable by everyone, and root runs files from here,
# so permissions come from the umask instead and anything an earlier deploy left open is closed.
tar --no-same-permissions -xzf "$UPLOAD/service.tgz" -C "$HOME_DIR"
tar --no-same-permissions -xzf "$UPLOAD/art.tgz" -C "$HOME_DIR/data"
cp "$UPLOAD/watcher.db.gz" "$UPLOAD/watcher.db.json" "$HOME_DIR/data/catalogue/"
chown -R "$NODE_UID:$NODE_UID" "$HOME_DIR/data"
chmod -R go-w "$HOME_DIR"
chmod 700 "$HOME_DIR/data" "$HOME_DIR/backups" "$HOME_DIR/deploy/backup.sh"

echo '=== backup and previous image'
if [ "$(docker inspect -f '{{.State.Running}}' watcher-api 2>/dev/null)" = true ]; then
  "$HOME_DIR/deploy/backup.sh"
  docker tag "$(docker inspect -f '{{.Image}}' watcher-api)" watcher-api:previous
  echo 'backed up, and the running image is kept as watcher-api:previous'
else
  echo 'not running, so there was nothing to keep'
fi

echo '=== secrets'
if [ ! -f "$HOME_DIR/api.env" ]; then
  umask 077
  {
    echo "WATCHER_TOKEN_SECRET=$(openssl rand -hex 32)"
    echo "WATCHER_DASHBOARD_SERVICE_TOKEN=$(openssl rand -hex 32)"
    echo 'WATCHER_VERSION=1.0.0'
  } > "$HOME_DIR/api.env"
  umask 022
  echo created
else
  echo 'kept the existing ones'
fi

echo '=== container'
cd "$HOME_DIR"
docker compose up -d --build 2>&1 | tail -4
for i in $(seq 1 20); do
  curl -sf --max-time 2 http://127.0.0.1:58100/v1/health >/dev/null && break
  sleep 1
done
curl -sf --max-time 3 http://127.0.0.1:58100/v1/health; echo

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
cp "$HOME_DIR/deploy/$DOMAIN.conf" "$SITE"
ln -sf "$SITE" "$LINK"
if ! nginx -t; then
  drop_site
  echo 'nginx rejected the site, so it was removed'
  exit 1
fi
systemctl reload nginx

echo '=== tunnel user'
id "$TUNNEL_USER" >/dev/null 2>&1 || useradd --system --create-home --shell /usr/sbin/nologin "$TUNNEL_USER"
TUNNEL_HOME=$(getent passwd "$TUNNEL_USER" | cut -d: -f6)
install -d -m 700 -o "$TUNNEL_USER" -g "$TUNNEL_USER" "$TUNNEL_HOME/.ssh"
echo "restrict,port-forwarding,permitopen=\"127.0.0.1:58101\" $(cat "$UPLOAD/tunnel.pub")" > "$TUNNEL_HOME/.ssh/authorized_keys"
chown "$TUNNEL_USER:$TUNNEL_USER" "$TUNNEL_HOME/.ssh/authorized_keys"
chmod 600 "$TUNNEL_HOME/.ssh/authorized_keys"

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
ss -tln | grep -qE '0\.0\.0\.0:5810[01] ' && echo YES || echo no

echo '=== others after'; others
rm -rf "$UPLOAD"
echo DONE
