#!/usr/bin/env bash
# tx605l-waydroid-fullscreen — force the Android UI to the full panel.
#
# Symptom: Waydroid only renders a small strip on the left of the screen.
# Cause: Android's wm size/density are out of sync with the real panel on
# this port. Fix: set them explicitly.
#
# WATCH=1  -> loop, retrying every 5s until the session is RUNNING
#             (autostart mode). Without WATCH -> single shot; exit 1 while
#             not RUNNING so the systemd unit (Restart=on-failure) retries.
set -u

W="${SCREEN_W:-2736}"
H="${SCREEN_H:-1824}"
D="${WM_DENSITY:-320}"
WATCH="${WATCH:-0}"
TAG=tx605l-waydroid-fullscreen

log() { echo "[$TAG] $*" | logger -t "$TAG" 2>/dev/null || echo "[$TAG] $*"; }

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
export HOME="${HOME:-/home/phablet}"

command -v waydroid >/dev/null || { log "waydroid not installed"; exit 0; }

apply() {
    waydroid shell wm size "${W}x${H}" && log "wm size ${W}x${H}"
    waydroid shell wm density "$D"     && log "wm density $D"
}

running() {
    waydroid status 2>/dev/null | grep -Eq 'Session[[:space:]]*:[[:space:]]*RUNNING'
}

if [ "$WATCH" = 1 ]; then
    while :; do
        running && { apply; exit 0; }
        sleep 5
    done
fi

if ! running; then
    log "waydroid session not running yet"
    exit 1
fi
apply
exit 0
