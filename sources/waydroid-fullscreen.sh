#!/usr/bin/env bash
# tx605l-waydroid-fullscreen — force the Android UI to the full panel.
#
# Symptom: Waydroid only renders a small strip on the left of the screen.
# Cause: Android's wm size/density is out of sync with the real panel
# size on this port. Fix: set them explicitly.
#
# Exits 1 while the waydroid session is not RUNNING so the systemd unit
# (Restart=on-failure) keeps retrying — no manual step needed.
set -u

W="${SCREEN_W:-2736}"
H="${SCREEN_H:-1824}"
D="${WM_DENSITY:-320}"
TAG=tx605l-waydroid-fullscreen

log() { echo "[$TAG] $*" | logger -t "$TAG" 2>/dev/null || echo "[$TAG] $*"; }

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/phablet-xdg}"
export HOME="${HOME:-/home/phablet}"

command -v waydroid >/dev/null || { log "waydroid not installed"; exit 0; }

if ! waydroid status 2>/dev/null | grep -Eq 'Session[[:space:]]*:[[:space:]]*RUNNING'; then
    log "waydroid session not running yet"
    exit 1
fi

waydroid shell wm size "${W}x${H}"    && log "wm size ${W}x${H}"
waydroid shell wm density "$D"        && log "wm density $D"
exit 0
