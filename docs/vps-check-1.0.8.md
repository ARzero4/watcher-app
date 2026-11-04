Check that the VPS is ready for Watcher 1.0.8's server changes. Only look and report; change nothing until I approve.

## What's changing

Watcher's service is `watcher-api`, a Node 24 container on this VPS:
- **Files:** everything it owns is in `/opt/watcher`. Its data is in `/opt/watcher/data`, mounted at `/data` inside the container and owned by uid 10001.
- **Container limits:** the root filesystem is read-only, memory is capped at 512 MB, and it gets 1 CPU.
- **Front:** nginx serves it as `api.abhiman.dev`, using `/etc/nginx/sites-available/api.abhiman.dev.conf`.

1.0.8 makes three changes:
1. **Posters on the server.** The service will keep its own copy of every title's poster, so the apps never contact TMDB.
   - A one-time job inside the container (`node src/fill-pictures.js`) fetches about 65,000 posters from `https://image.tmdb.org/t/p/w342/<name>.jpg`, 6 at a time.
   - They're stored in `/opt/watcher/data/posters/w342/`. Expect about 2.5 GB and 65,000 files.
   - Larger pictures (backdrops, big posters, episode stills) are fetched once on demand and kept in `/opt/watcher/data/posters/w<size>/`. Nothing there is ever pruned, so this grows slowly.
2. **Skip times on demand.** When someone plays a series, the service fetches that whole series' intro, recap and credits times from `https://api.introdb.app/segments?imdb_id=...&season=...&episode=...`.
   - One request at a time, 0.6 s apart. It waits when IntroDB answers 429.
   - Results are kept in the service's own SQLite database, `/opt/watcher/data/watcher-server.db`.
3. **nginx.** Pictures get their own rate limit: a `limit_req_zone` called `watcher_pictures` at 100 r/s with bursts of 400, on `location ~ ^/(v1/picture|art)/`. The deploy writes this.

## Rules

- **Read-only:** don't install, restart, change or delete anything.
- **Secrets:** don't print secrets. Don't cat `/opt/watcher/api.env` or `/etc/nginx/watcher-proxy.conf`, and don't run a bare `docker inspect` or `docker compose config`.
- **Other projects:** don't touch the other projects on this server (the Spleet sites, the mwk containers).
- **Outbound requests:** keep them to the handful below.

## Check, and report each as pass or fail with the numbers

1. **Disk.**
   - Free space on the filesystem holding `/opt/watcher`: `df -h /opt/watcher`. Pass if at least 5 GB is free.
   - Free inodes: `df -i /opt/watcher`. Pass if at least 100,000 are free.
   - Current size of `/opt/watcher/data` and of `/opt/watcher/backups`.
2. **TMDB pictures from the host.**
   - `curl -s -o /dev/null -w '%{http_code} %{time_total}s %{remote_ip}\n' --max-time 20 https://image.tmdb.org/t/p/w342/gO8Fo47KV1opiutRDdBS5jclTQB.jpg`
   - What `image.tmdb.org` resolves to: `getent ahosts image.tmdb.org`.
   - Pass if the curl gives 200.
3. **TMDB pictures from inside the container.**
   - `docker exec watcher-api node -e "fetch('https://image.tmdb.org/t/p/w342/gO8Fo47KV1opiutRDdBS5jclTQB.jpg',{signal:AbortSignal.timeout(20000)}).then(r=>console.log(r.status)).catch(e=>console.log('failed',e.cause?.code??e.name))"`
   - Pass if it prints 200. If it fails on the host or here, say whether it's DNS (the wrong or no address), a timeout, or a refusal, and what the VPS's resolver is (`resolvectl status` or `/etc/resolv.conf`).
4. **IntroDB from inside the container.**
   - Same as step 3, but with `https://api.introdb.app/segments?imdb_id=tt0903747&season=1&episode=1`, also printing the first 200 characters of the body.
   - Pass on 200, or on 404 with a JSON body.
5. **Outbound firewall.** Any rules that could block outbound HTTPS from Docker containers: `iptables -S OUTPUT`, `iptables -S DOCKER-USER` and `ufw status verbose`, if ufw is present. Pass if outbound 443 is allowed.
6. **Writing to the data folder.**
   - `docker exec watcher-api sh -c 'mkdir -p /data/posters && touch /data/posters/.check && rm /data/posters/.check && echo ok'`
   - Pass on `ok`. This creates an empty folder, which is fine.
7. **Container health.**
   - `docker ps --filter name=watcher-api --format '{{.Status}}'`
   - `docker stats --no-stream --format '{{.MemUsage}} {{.CPUPerc}}' watcher-api`
   - Pass if it's up and healthy, using under 400 MB of memory.
8. **Service routes.** Run these from the VPS against the public address:
   - `curl -s -o /dev/null -w '%{http_code}\n' https://api.abhiman.dev/v1/picture/w342/gO8Fo47KV1opiutRDdBS5jclTQB.jpg` should give 401.
   - `curl -s -o /dev/null -w '%{http_code}\n' -X POST https://api.abhiman.dev/v1/segments` should give 401 once 1.0.8's service is deployed. Before that it gives 404, which is expected.
9. **nginx.**
   - `nginx -t`.
   - Whether the site has the `watcher_pictures` zone: `grep -n watcher_pictures /etc/nginx/sites-available/api.abhiman.dev.conf`. It may be missing until 1.0.8 is deployed.
10. **Backups.** Confirm `/opt/watcher/deploy/backup.sh` copies only `watcher-server.db`, not the posters.

## Report

- **Results:** a table with one row per check: pass or fail, and the numbers.
- **For each failure:** what's needed to make it pass, as exact commands. Don't run them; I'll approve them first.
- **TMDB blocked:** if TMDB is unreachable from the VPS, say so plainly, with the error. We'll then decide another way to get the posters onto the server.
