#!/usr/bin/env bash
# Tries the Linux AppImages inside Docker, offline (--network none), on a plain Ubuntu 24.04
# without build tools, a keyring or D-Bus (tool/linux-run.Dockerfile):
#  - the self-test build visits Home, a title page and Downloads and pictures each at 1280x720,
#    then plays local files and records what the engine reports (<name>-player.json);
#  - the release build is started, dragged by its header, maximized, restored, minimized and
#    closed with its own buttons, through xdotool on the container's virtual screen.
# Pictures come only from the app's own self-capture.
#
#   tool/linux-selftest.sh <out folder> <media folder> [image cache folder]
# <media folder> holds the sound test files: ac3-5.1.mkv, eac3-5.1.mkv and long-ac3.mkv (a film
# long enough to be pictured mid-play); any that are missing are skipped. The image cache is
# optional: a copy of the app's images/ cache, so posters show without a network.
set -euo pipefail

if [ -z "${WATCHER_IN_DOCKER:-}" ]; then
  root=$(cd "$(dirname "$0")/.." && pwd)
  out=$(mkdir -p "$1" && cd "$1" && pwd)
  media=$(cd "$2" && pwd)
  cache=${3:-}
  cd "$root"
  export MSYS_NO_PATHCONV=1
  host() { if pwd -W >/dev/null 2>&1; then (cd "$1" && pwd -W); else (cd "$1" && pwd); fi; }
  # WATCHER_REUSE=1 keeps AppImages built by an earlier run.
  [ -f dist/linux/Watcher-x86_64.AppImage ] || bash tool/package-linux.sh
  [ -n "${WATCHER_REUSE:-}" ] && [ -f "$out/Watcher-preview-x86_64.AppImage" ] ||
    bash tool/package-linux.sh --preview "$out"
  cp dist/linux/Watcher-x86_64.AppImage "$out/"
  docker build -q -t watcher-linux-run -f tool/linux-run.Dockerfile tool >/dev/null
  mounts=(-v "$(host "$root/tool"):/tool:ro" -v "$(host "$out"):/shots" -v "$(host "$media"):/media:ro"
    -v "$(host "$root/dist"):/dist:ro")
  [ -z "$cache" ] || mounts+=(-v "$(host "$cache"):/images:ro")
  exec docker run --rm --network none --shm-size=512m -e WATCHER_IN_DOCKER=1 "${mounts[@]}" \
    watcher-linux-run bash /tool/linux-selftest.sh
fi

# ---- Inside watcher-linux-run, as an ordinary user ----
say() { echo "$*" | tee -a /shots/linux-selftest.txt; }
: > /shots/linux-selftest.txt
cd /tmp
for kind in preview release; do
  file=/shots/Watcher-x86_64.AppImage
  [ $kind = release ] || file=/shots/Watcher-preview-x86_64.AppImage
  mkdir -p /tmp/$kind && cp "$file" /tmp/$kind/app.AppImage && chmod +x /tmp/$kind/app.AppImage
  (cd /tmp/$kind && ./app.AppImage --appimage-extract >/dev/null)
done
say "Linux self-test, $(date -u '+%Y-%m-%d %H:%M UTC'), $(. /etc/os-release; echo "$PRETTY_NAME")"
say "Engine in use: $(ldd /tmp/release/squashfs-root/lib/libmedia_kit_video_plugin.so | grep mpv)"

Xvfb :99 -screen 0 1920x1080x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
export DISPLAY=:99 LIBGL_ALWAYS_SOFTWARE=1 XDG_CACHE_HOME=/home/viewer/.cache
for _ in $(seq 50); do xdpyinfo >/dev/null 2>&1 && break; sleep 0.2; done
openbox >/tmp/openbox.log 2>&1 &
sleep 1

cp /dist/watcher.db /tmp/watcher.db
if [ -d /images ]; then
  for id in dev.abhiman.watcher watcher; do
    mkdir -p "$XDG_CACHE_HOME/$id" && cp -r /images "$XDG_CACHE_HOME/$id/images"
  done
fi
seed='{"progress":{"inception-2010":{"time":1832,"duration":8880,"updated":1793500000000},"breaking-bad-2008/1:3":{"time":900,"duration":2880,"updated":1793400000000}},"list":["interstellar-2014","breaking-bad-2008"],"region":"IN","unsent":false}'

# One run of the self-test build: visits the tour, saves pictures, quits by itself.
tour() {
  local name=$1 steps=$2 streams=${3:-}
  rm -rf /tmp/t && mkdir -p /tmp/t
  echo "$seed" > /tmp/t/store.json
  echo '{"muted":true}' > /tmp/t/player.json
  local code=0
  env WATCHER_DB=/tmp/watcher.db WATCHER_STORE=/tmp/t/store.json WATCHER_NAME="$name" \
    WATCHER_TOUR="$steps" WATCHER_WIDTH=1280 WATCHER_HEIGHT=720 \
    ${streams:+WATCHER_STREAMS=$streams} \
    timeout 150 /tmp/preview/squashfs-root/AppRun >"/shots/$name.log" 2>&1 || code=$?
  say "$name: exit $code, pictures: $(find /shots -maxdepth 1 -name "$name-*.png" -newer /tmp/t/store.json -printf '%f ')"
}

tour linux 'home=/;title=/title/inception-2010;downloads=/downloads'
for sound in ac3-5.1.mkv eac3-5.1.mkv long-ac3.mkv; do
  [ -f "/media/$sound" ] || continue
  name="linux-${sound%%-*}"
  printf '{"streams":[{"url":"/media/%s","kind":"file","addon":"Test","name":"%s"}],"subtitles":[]}' \
    "$sound" "$sound" > /tmp/streams.json
  tour "$name" 'player=/watch/inception-2010' /tmp/streams.json
  if [ -f "/shots/$name-player.json" ]; then say "  report: $(cat "/shots/$name-player.json")"; fi
done

# The release build, with its own window frame, under a window manager.
say "Window check (release build):"
/tmp/release/squashfs-root/AppRun >/shots/linux-window.log 2>&1 &
app=$!
wid=$(timeout 40 xdotool search --sync --onlyvisible --name '^Watcher$' | head -1)
sleep 8
where() { eval "$(xdotool getwindowgeometry --shell "$wid")"; echo "${X},${Y} ${WIDTH}x${HEIGHT}"; }
state() { xwininfo -id "$wid" | awk -F': ' '/Map State/{print $2}'; }
press() { xdotool mousemove --window "$wid" "$1" 16 click 1; sleep 2; }
say "  start:     $(where) $(state)"
xdotool mousemove --window "$wid" 300 12 mousedown 1
for _ in $(seq 15); do xdotool mousemove_relative -- 10 6; sleep 0.05; done
xdotool mouseup 1
sleep 1
say "  dragged:   $(where)"
eval "$(xdotool getwindowgeometry --shell "$wid")"
press $((WIDTH - 75))
say "  maximized: $(where)"
eval "$(xdotool getwindowgeometry --shell "$wid")"
press $((WIDTH - 75))
say "  restored:  $(where)"
eval "$(xdotool getwindowgeometry --shell "$wid")"
press $((WIDTH - 121))
say "  minimized: $(state)"
xdotool windowactivate "$wid" 2>/dev/null || xdotool windowmap "$wid"
sleep 2
say "  shown:     $(state)"
eval "$(xdotool getwindowgeometry --shell "$wid")"
press $((WIDTH - 29))
code=running
for _ in $(seq 20); do
  if ! kill -0 "$app" 2>/dev/null; then code=0; wait "$app" || code=$?; break; fi
  sleep 0.5
done
say "  closed:    exit $code"
[ "$code" = running ] && kill "$app"
grep -iE 'libsecret|error|exception|segfault' /shots/linux-window.log | head -5 | sed 's/^/  log: /' | tee -a /shots/linux-selftest.txt || true
