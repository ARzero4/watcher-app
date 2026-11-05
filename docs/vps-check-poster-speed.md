Check that the VPS is ready for Watcher's poster speed changes. Only look and report; change nothing until I approve.

## What's planned

Watcher's service is `watcher-api`, a Node 24 container on this VPS:
- **Files:** everything it owns is in `/opt/watcher`. Its data is in `/opt/watcher/data`, mounted at `/data` inside the container and owned by uid 10001.
- **Container limits:** the root filesystem is read-only and memory is capped at 512 MB.
- **Front:** nginx serves it as `api.abhiman.dev`, using `/etc/nginx/sites-available/api.abhiman.dev.conf`, which Watcher's deploy writes.
- **Posters:** they're kept in `/opt/watcher/data/posters/w<size>/<name>.jpg`. The apps fetch everything from this VPS and nowhere else.

The planned changes:
1. **nginx sends the poster files itself.**
   - The service checks the sign-in, then answers with an `X-Accel-Redirect` header pointing at an internal nginx location.
   - That location is `location /_posters/ { internal; alias /opt/watcher/data/posters/; }`, and nginx sends the file with `sendfile`.
   - Node no longer streams posters.
2. **TLS sessions resumed:** `ssl_session_cache shared:WatcherTLS:10m; ssl_session_timeout 1d;` in Watcher's server block.
3. **`open_file_cache`** for that internal location: `open_file_cache max=20000 inactive=10m; open_file_cache_valid 5m;`.
4. **Later: posters as WebP.**
   - Each poster is converted once, when it's fetched, about 40% smaller.
   - This needs either the `sharp` library inside the container image (installed at build, from npm) or `cwebp` on the host (the `webp` package).

## Rules

- **Read-only:** don't install, restart, change or delete anything.
- **Secrets:** don't print secrets. Don't cat `/opt/watcher/api.env` or `/etc/nginx/watcher-proxy.conf`, and don't run a bare `docker inspect` or `docker compose config`.
- **Other projects:** don't touch the other projects on this server (the Spleet sites, the mwk containers), but do say if a change to nginx's global settings could affect them.

## Check, and report each as pass or fail with the details

1. **nginx version and modules.**
   - Run `nginx -V 2>&1`.
   - Confirm it's 1.18 or newer and has `--with-http_ssl_module` and `--with-http_v2_module`. `X-Accel-Redirect`, `sendfile` and `open_file_cache` are standard.
2. **Can nginx read the posters folder?**
   - Which user nginx's workers run as: `ps -o user= -C nginx | sort -u`.
   - The permissions on each folder from `/opt/watcher` down to `/opt/watcher/data/posters/w342`: `namei -l /opt/watcher/data/posters/w342`.
   - Note that `/opt/watcher/data` is mode 700, owned by uid 10001, so nginx's user probably can't read it now.
   - Say exactly what would let nginx read only the posters folder, without opening the rest of `/opt/watcher/data`. For example, a group that both uid 10001 and nginx's user share, with `posters/` alone made group-readable, or a bind mount of `posters/` somewhere nginx can read. Don't apply it.
3. **sendfile and the global settings.**
   - Show the relevant lines of `/etc/nginx/nginx.conf`: `sendfile`, `tcp_nopush`, `keepalive_timeout`, `keepalive_requests`, any `ssl_session_cache` or `ssl_session_tickets`, and `http2` settings.
   - Say whether adding `ssl_session_cache shared:WatcherTLS:10m` inside Watcher's own server block would clash with anything set globally, or with the other sites.
4. **TLS resumption now.**
   - From the VPS, run `openssl s_client -connect api.abhiman.dev:443 -servername api.abhiman.dev -reconnect < /dev/null 2>/dev/null | grep -E '^(New|Reused)' | sort | uniq -c`.
   - Report whether sessions are reused already.
5. **WebP tooling.**
   - Whether `cwebp` is installed on the host (`command -v cwebp`) and whether the `webp` package is available (`apt-cache policy webp`).
   - Inside the container: `docker exec watcher-api node -e "import('sharp').then(()=>console.log('sharp present')).catch(()=>console.log('sharp absent'))"`.
   - Also report the container image's base, `docker exec watcher-api cat /etc/os-release | head -2`, since sharp needs prebuilt binaries for Alpine and musl.
6. **Disk and inodes** for a second copy of the posters while converting: `df -h /opt/watcher` and `df -i /opt/watcher`.
7. **Memory headroom:** `docker stats --no-stream --format '{{.MemUsage}}' watcher-api` and `free -m`. Image conversion uses memory.
8. **Poster download progress:** `cat /opt/watcher/data/posters/fill-status.json` and `find /opt/watcher/data/posters/w342 -name '*.jpg' | wc -l`.

## Report

- **Results:** a table with one row per check: pass or fail, and the details.
- **For each change in "What's planned":** whether the VPS is ready for it as it is. If not, give the exact commands or config lines needed, and whether they could affect anything other than Watcher. Don't run them; I'll approve them first.
