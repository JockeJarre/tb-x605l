#!/usr/bin/env bash
# tx605l-dock-audio-watch — TX605L (Ubuntu Touch / Halium)
#
# When a Bluetooth sink appears (e.g. the BT audio of the official Lenovo
# USB dock), force its card to the A2DP profile and make it the default
# output. When it disappears, fall back to the built-in speakers.
#
# Self-healing: exits if PulseAudio goes away for >60s (respawned by
# autostart at next session). flock guarantees a single instance, so
# starting it multiple times is harmless.
set -u

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/phablet-xdg}"
export HOME="${HOME:-/home/phablet}"

TAG=tx605l-dock-audio
log() { echo "[$TAG] $*" | logger -t "$TAG" 2>/dev/null || echo "[$TAG] $*"; }

find_pulse() {
    local uid sock
    uid=$(id -u "${PHABLET_USER:-phablet}" 2>/dev/null || id -u)
    for sock in \
        "${XDG_RUNTIME_DIR}/pulse/native" \
        "/run/user/${uid}/pulse/native" \
        /tmp/pulse-*/native \
        /tmp/pulse/native
    do
        [ -S "$sock" ] || continue
        if PULSE_SERVER="unix:${sock}" pactl info >/dev/null 2>&1; then
            export PULSE_SERVER="unix:${sock}"
            return 0
        fi
    done
    return 1
}

tick() {
    local card sink profile bluez=""

    # 1. Force A2DP profile on every bluez card (the dock).
    for card in $(pactl list cards short 2>/dev/null | awk '$3 ~ /^bluez_card\./ {print $1}'); do
        profile=$(pactl list cards 2>/dev/null | \
            awk -v id="	Card #${card}" '$0 ~ id {f=1;next} f && /State: profile/{print $2; exit}')
        pactl list cards 2>/dev/null | grep -q "Card #${card}" || continue
        if ! pactl list cards 2>/dev/null | \
            sed -n "/Card #${card}/,/^\s*$/p" | grep -q "Active Profile: a2dp-sink"; then
            if pactl set-card-profile "$card" a2dp-sink 2>/dev/null; then
                log "card $card -> a2dp-sink (was: ${profile:-unknown})"
            fi
        fi
    done

    # 2. Default sink: prefer bluetooth, else built-in alsa.
    bluez=$(pactl list sinks short 2>/dev/null | awk '/bluez/{print $1; exit}')
    cur=$(pactl info 2>/dev/null | awk -F': ' '/Default Sink/{print $2}')
    if [ -n "$bluez" ]; then
        sink=$(pactl list sinks short 2>/dev/null | awk '/bluez/{print $2; exit}')
        if [ -n "$sink" ] && [ "$cur" != "$sink" ]; then
            pactl set-default-sink "$sink" && log "default sink -> $sink"
        fi
    else
        sink=$(pactl list sinks short 2>/dev/null | awk '/alsa\.|builtin|platform-/{print $2; exit}')
        if [ -n "$sink" ] && [ "$cur" != "$sink" ]; then
            pactl set-default-sink "$sink" && log "default sink -> $sink (built-in)"
        fi
    fi
}

# single instance
exec 200>/run/lock/${TAG}.lock 2>/dev/null || exec 200>/tmp/${TAG}.lock
flock -n 200 || { log "already running, exiting"; exit 0; }

log "watcher started (uid $(id -u))"
dead=0
while :; do
    if find_pulse; then
        dead=0
        tick || true
    else
        dead=$((dead+5))
        [ "$dead" -ge 60 ] && { log "no PulseAudio for 60s, exiting"; exit 0; }
    fi
    sleep 5
done
