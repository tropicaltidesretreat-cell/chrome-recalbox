#!/bin/sh
# Experimental local Chromium launcher for Recalbox aarch64.
# No boot configuration changes; browser runs as an unprivileged user.
set -eu
BASE=/recalbox/share/system/chrome-local
ROOT=$BASE/root
URL=https://dl-cdn.alpinelinux.org/alpine/v3.23/releases/aarch64
FILE=alpine-minirootfs-3.23.8-aarch64.tar.gz
REPO=https://dl-cdn.alpinelinux.org/alpine/v3.23
fail() { echo "ERROR: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fail 'Run from the Recalbox root terminal.'
[ "$(uname -m)" = aarch64 ] || fail 'This launcher requires 64-bit ARM Recalbox (aarch64).'
[ -d /recalbox/share/system ] || fail 'Cannot find the Recalbox share.'
umask 077
mkdir -p "$BASE" "$ROOT"
chmod 700 "$BASE" "$ROOT"
LOCK=$BASE/lock
mkdir "$LOCK" 2>/dev/null || fail 'Another launcher is running, or a previous run was interrupted. Reboot and remove only the empty chrome-local/lock directory if needed.'
MOUNTS=''; SEATPID=''
cleanup() {
  if [ -n "$SEATPID" ]; then kill "$SEATPID" 2>/dev/null || :; wait "$SEATPID" 2>/dev/null || :; fi
  for m in $MOUNTS; do umount "$ROOT/$m" || echo "Could not unmount $m; reboot before retrying." >&2; done
  rmdir "$LOCK" 2>/dev/null || :
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
if [ ! -f "$BASE/installed" ]; then
  echo 'Installing Chromium locally (requires internet and several GB of free space).'
  df -h "$BASE"
  if [ ! -f "$ROOT/etc/alpine-release" ]; then
    wget -O "$BASE/$FILE" "$URL/$FILE"
    wget -O "$BASE/$FILE.sha256" "$URL/$FILE.sha256"
    (cd "$BASE" && sha256sum -c "$FILE.sha256") || fail 'Download checksum failed.'
    tar -xzf "$BASE/$FILE" -C "$ROOT"
    chmod 700 "$ROOT"
    # The browser user must traverse the chroot root itself.
    chmod 755 "$ROOT"
    rm -f "$BASE/$FILE" "$BASE/$FILE.sha256"
  fi
fi
# Preserve the original host filesystem and DNS configuration.
[ -f "$ROOT/etc/alpine-release" ] || fail 'Alpine files are missing.'
chmod 755 "$ROOT"
rm -f "$ROOT/etc/resolv.conf"
cp /etc/resolv.conf "$ROOT/etc/resolv.conf"
chmod 644 "$ROOT/etc/resolv.conf"
mkdir -p "$ROOT/dev" "$ROOT/proc" "$ROOT/sys" "$ROOT/run"
# Track only mounts made in this invocation; never unmount host paths.
add_mount() {
  dest=$1; shift
  if grep -F " $ROOT/$dest " /proc/mounts >/dev/null; then fail "Old mount exists at $dest; reboot and try again."; fi
  mount "$@" "$ROOT/$dest"
  MOUNTS="$dest $MOUNTS"
}
add_mount dev -o bind /dev
add_mount dev/pts -o bind /dev/pts
add_mount proc -t proc proc
add_mount sys -o bind /sys
if [ ! -f "$BASE/installed" ]; then
  printf '%s\n' "$REPO/main" "$REPO/community" > "$ROOT/etc/apk/repositories"
  chroot "$ROOT" /bin/sh -ec 'apk update; apk upgrade; apk add chromium cage seatd dbus font-dejavu mesa-dri-gallium; id browser >/dev/null 2>&1 || adduser -D -s /bin/sh browser'
  touch "$BASE/installed"
fi
if [ "${1:-}" = install ]; then echo 'Installed. Run this script again from your Pi console to open Chromium.'; exit 0; fi
[ -t 0 ] || fail 'Run directly from the Pi keyboard console, not from Kodi or a remote script.'
if pidof kodi.bin >/dev/null 2>&1 || pidof kodi >/dev/null 2>&1 || pidof emulationstation >/dev/null 2>&1; then
  fail 'Kodi or EmulationStation is still running. Exit to the local console first. Chromium needs its own display session.'
fi
[ -d /dev/dri ] || fail 'No DRM display device found. This screen may not support Cage.'
# Optional card selection: sh chrome.sh run card1
CARD=${2:-}
case "$CARD" in '') ;; card[0-9]|card[0-9][0-9]) [ -c "/dev/dri/$CARD" ] || fail "Display $CARD does not exist." ;; *) fail 'Use card0, card1, etc.' ;; esac
BUID=$(chroot "$ROOT" id -u browser)
mkdir -p "$ROOT/run/user/$BUID"
chroot "$ROOT" chown browser:browser "/run/user/$BUID"
chmod 700 "$ROOT/run/user/$BUID"
rm -f "$ROOT/run/seatd.sock"
chroot "$ROOT" /usr/bin/seatd -g browser > "$BASE/seatd.log" 2>&1 &
SEATPID=$!
for n in 1 2 3 4 5; do [ -S "$ROOT/run/seatd.sock" ] && break; sleep 1; done
[ -S "$ROOT/run/seatd.sock" ] || fail "seatd failed. See $BASE/seatd.log"
cat > "$ROOT/home/browser/start-chrome" <<'INNER'
#!/bin/sh
set -eu
export HOME=/home/browser
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
export LIBSEAT_BACKEND=seatd
export XDG_SESSION_TYPE=wayland
export WLR_RENDERER=pixman
if [ -n "${CHROME_CARD:-}" ]; then export WLR_DRM_DEVICES="/dev/dri/$CHROME_CARD"; fi
cd "$HOME"
# Keep Chromium's sandbox enabled. If unsupported, report the error instead.
exec dbus-run-session -- cage -s -- chromium --ozone-platform=wayland --disable-gpu --no-first-run --no-default-browser-check https://www.google.com
INNER
chmod 755 "$ROOT/home/browser/start-chrome"
# Pass only a validated display-card name to the unprivileged shell.
echo 'Opening Chromium. Close it with Ctrl+Shift+Q to return to the console.'
echo "Browser logs: $BASE/browser.log"
set +e
CHROME_CARD="$CARD" chroot "$ROOT" /bin/su -s /bin/sh browser -c 'exec /home/browser/start-chrome' > "$BASE/browser.log" 2>&1
RC=$?
set -e
if [ "$RC" -ne 0 ]; then tail -n 20 "$BASE/browser.log"; fail "Chromium exited with code $RC. The Recalbox display or sandbox may not be compatible."; fi
echo 'Browser closed.'
