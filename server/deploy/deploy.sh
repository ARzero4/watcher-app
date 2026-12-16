#!/bin/bash
# Runs on the VPS, from deploy.ps1. Everything Watcher owns stays in /opt/watcher. Outside it,
# it adds only its own nginx site and the secret header that site sends, a certbot hook that
# reloads nginx, the tunnel user's key and the backup cron file. A step that fails puts back
# what it replaced.
# deploy.ps1 says what it built: WATCHER_IMAGE_TAG (the commit, -dirty with changes not
# committed), the image's tag beside latest, and WATCHER_BUILD (the release and the commit), baked
# into the image and reported on the admin's /health.
set -euo pipefail
# The files it unpacks take their permissions from the umask (below), and the container reads them
# as an ordinary user: so 022 here, whatever started this (deploy.ps1 runs it under 077 to keep its
# log private, which once made every file root's alone and the new version unable to start).
umask 022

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
# Puts the previous image back, owning the data as it did, and stops the deploy. .env names the
# previous build again (so restore.sh and a plain `docker compose up` start that one), and the new
# build's tag goes, rather than being left naming a version that isn't running.
roll_back() {
  if ! docker image inspect watcher-api:previous >/dev/null 2>&1; then
    echo 'there is no previous version to go back to'
    exit 1
  fi
  local owner prev_image
  owner=$(docker run --rm --network none --entrypoint sh watcher-api:previous -c 'echo "$(id -u):$(id -g)"')
  chown -R "$owner" "$HOME_DIR/data"
  if [ -f "$HOME_DIR/.env.previous" ]; then
    cp -p "$HOME_DIR/.env.previous" "$HOME_DIR/.env.next"
  else
    # A deploy from before .env: the kept image under a tag of its own.
    printf 'WATCHER_IMAGE_TAG=previous\nWATCHER_BUILD=unknown\n' > "$HOME_DIR/.env.next"
  fi
  mv -f "$HOME_DIR/.env.next" "$HOME_DIR/.env"
  prev_image=$(docker compose config --images | head -1)
  # pipefail makes compose's own failure count, not tail's success.
  if ! { docker tag watcher-api:previous "$prev_image" && docker tag watcher-api:previous watcher-api:latest &&
      docker compose up -d --no-build --force-recreate 2>&1 | tail -4; }; then
    echo 'the previous version could not be started either'
    exit 1
  fi
  # The failed build's own tag, unless the previous one has the same name.
  if [ "$IMAGE" != "$prev_image" ] && [ "$IMAGE" != watcher-api:latest ] && [ "$IMAGE" != watcher-api:previous ]; then
    docker image rm "$IMAGE" >/dev/null 2>&1 || true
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
# Shipped by earlier deploys by mistake (the tests' copy); the service's own is data/hand-names.json.
rm -f "$HOME_DIR/hand-names.json"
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
  # Swapped in as the VPS's daily publish does it (WatcherApp/tool/vps-catalogue.sh), by the same
  # publish_catalogue (tool/publish-catalogue.sh, which deploy.ps1 sends with a catalogue) and
  # under the same lock, so the two never overlap: the version's files in v/<version>/, each of
  # the folder's own in by a rename, the note naming them last, so a device never reads of a
  # version or a patch not there yet, never downloads half a file, and one naming the version it
  # read gets that version's files. The set replaced is kept as .previous; what wasn't sent goes
  # (deploy.ps1 sends the .zst and the patch the note goes with), so a format 3 app is never sent
  # a .zst or a patch from another version than the note names.
  CAT="$HOME_DIR/data/catalogue"
  if [ -d "$DAILY_ROOT" ]; then
    exec 8>"$DAILY_ROOT/publish.lock"
    flock -w 3600 8 || { echo 'the daily publish held the catalogue for an hour, so the deploy stopped after the code was unpacked'; exit 1; }
  fi
  [ -f "$UPLOAD/publish-catalogue.sh" ] || { echo 'publish-catalogue.sh was not sent with the catalogue, so it was not swapped in'; exit 1; }
  . <(tr -d '\r' < "$UPLOAD/publish-catalogue.sh")
  publish_catalogue "$UPLOAD" "$CAT"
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
# container reaching them arrives from inside. Added once (IPv6 by its /64), from the machine's own
# interfaces; delete the line and deploy again after the addresses change, or edit it. It must
# list the server's current public IP: an api.env brought from another server keeps that one's,
# and on a host whose public IP isn't on its interfaces (Oracle Cloud maps it to a private address
# at the network's edge) only the private address is found, so add the public IP by hand.
# WATCHER_PUBLIC_IP, when given (deploy.ps1 -PublicIp, the environment, or a line in api.env), is
# included with what the interfaces show. A line already there is never changed.
if ! grep -q '^WATCHER_OWN_ADDRESSES=' "$HOME_DIR/api.env"; then
  DETECTED=$(ip -o addr show scope global 2>/dev/null |
    awk '{ split($4, a, "/"); if ($3 == "inet6") print a[1] "/64"; else if ($3 == "inet") print a[1] }' | sort -u)
  PUBLIC_IP=${WATCHER_PUBLIC_IP:-$(sed -n 's/^WATCHER_PUBLIC_IP=//p' "$HOME_DIR/api.env" | tail -1)}
  PUBLIC_IP=$(printf '%s' "$PUBLIC_IP" | tr -d '[:space:]')
  # An address and nothing else (digits, hex, dots and colons): it's written into api.env.
  if [ -n "$PUBLIC_IP" ] && ! [[ $PUBLIC_IP =~ ^[0-9A-Fa-f.:]+$ ]]; then
    echo "WARNING: WATCHER_PUBLIC_IP '$PUBLIC_IP' isn't an IP address; left out"
    PUBLIC_IP=''
  fi
  # Every address the interfaces show is private (10/8, 172.16/12, 192.168/16; an IPv6 global
  # one is public): the public IP is mapped at the network's edge (Oracle Cloud), so it isn't
  # among them.
  SEEN=$(printf '%s\n' "$DETECTED" | paste -sd, -)
  if [ -n "$DETECTED" ] &&
    ! printf '%s\n' "$DETECTED" | grep -qvE '^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)'; then
    if [ -n "$PUBLIC_IP" ]; then
      echo "WARNING: this VPS's interfaces show only private addresses ($SEEN); the public IP given ($PUBLIC_IP) is included"
    else
      echo "WARNING: this VPS's interfaces show only private addresses ($SEEN); its public IP must be added to WATCHER_OWN_ADDRESSES in api.env by hand (or delete that line and deploy again with deploy.ps1 -PublicIp)"
    fi
  fi
  OWN=$(printf '%s\n%s\n' "$DETECTED" "$PUBLIC_IP" | sed '/^$/d' | sort -u | paste -sd, -)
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

echo '=== nginx site, tested first'
# Tested before the container changes, so a site nginx rejects stops the deploy while the previous
# version still runs: the new one is put in place of the one there, tested, and the old one put
# straight back (nginx isn't reloaded, so it serves the old one throughout). It's installed for
# good further down. Without a certificate yet the site can't be tested until certbot has run.
if [ -d "/etc/letsencrypt/live/$DOMAIN" ]; then
  HAD_SITE=
  HAD_LINK=
  if [ -f "$SITE" ]; then cp -p "$SITE" "$SITE.pretest"; HAD_SITE=1; fi
  if [ -L "$LINK" ] || [ -e "$LINK" ]; then HAD_LINK=1; fi
  cp "$HOME_DIR/deploy/$DOMAIN.conf" "$SITE"
  ln -sf "$SITE" "$LINK"
  SITE_OK=1
  nginx -t -q 2>"$HOME_DIR/deploy-nginx.log" || SITE_OK=
  if [ -n "$HAD_SITE" ]; then mv -f "$SITE.pretest" "$SITE"; else rm -f "$SITE"; fi
  [ -n "$HAD_LINK" ] || rm -f "$LINK"
  if [ -z "$SITE_OK" ]; then
    cat "$HOME_DIR/deploy-nginx.log"
    echo 'nginx rejects the new site, so the container was not changed and the previous version still runs'
    exit 1
  fi
  echo 'nginx accepts the new site'
fi

echo '=== container'
cd "$HOME_DIR"
# What deploy.ps1 built, for compose (its .env): the image's tag and the build it reports. An
# older deploy.ps1 sends neither: latest, and the build unknown.
tag=${WATCHER_IMAGE_TAG:-latest}
build=${WATCHER_BUILD:-unknown}
[[ $tag =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$ ]] || { echo "not an image tag: $tag"; exit 1; }
[[ $build =~ ^[A-Za-z0-9][A-Za-z0-9_.+-]{0,63}$ ]] || { echo "not a build name: $build"; exit 1; }
# The new .env is used for the build and moved into place only once the build succeeded, so a
# failed build leaves .env naming the image that runs (restore.sh starts what .env names). The
# one it replaces is kept as .env.previous, which a roll back puts back.
printf 'WATCHER_IMAGE_TAG=%s\nWATCHER_BUILD=%s\n' "$tag" "$build" > "$HOME_DIR/.env.next"
echo "building $build as watcher-api:$tag"
IMAGE=$(docker compose --env-file "$HOME_DIR/.env.next" config --images | head -1)
# The whole build log is kept; a failed build changes nothing, as the old container still runs.
if ! docker compose --env-file "$HOME_DIR/.env.next" build --pull > "$HOME_DIR/deploy-build.log" 2>&1; then
  chmod 600 "$HOME_DIR/deploy-build.log"
  rm -f "$HOME_DIR/.env.next"
  tail -20 "$HOME_DIR/deploy-build.log"
  echo 'the build failed, so the previous version still runs'
  exit 1
fi
chmod 600 "$HOME_DIR/deploy-build.log"
if [ -f "$HOME_DIR/.env" ]; then cp -p "$HOME_DIR/.env" "$HOME_DIR/.env.previous"; else rm -f "$HOME_DIR/.env.previous"; fi
mv -f "$HOME_DIR/.env.next" "$HOME_DIR/.env"
# latest is always the newest build, whatever its own tag.
[ "$IMAGE" = watcher-api:latest ] || docker tag "$IMAGE" watcher-api:latest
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
