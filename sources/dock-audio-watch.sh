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

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
export HOME="${HOME:-/home/phablet}"

TAG=tx605l-dock-audio
log() { echo "[$TAG] $*" | logger -t "$TAG" 2>/dev/null || echo "[$TAG] $*"; }

find_pulse() {
    local uid sock
    uid=$(id -u "${PHABLET_USER:-phablet}" 2>/dev/null || id -u)
    for sock in \
        "${XDG_RUNTIME_DIR}/pulse/native" \
        "/run/user/${uid}/pulse/native" \
        /run/pulse/native \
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
    local card sink bluez=""

    # 0. The port loads module-bluez5-discover with profile=a2dp_sink
    #    (tablet = A2DP sink, receive only). To PLAY to BT speakers PA
    #    must be an A2DP source -> ensure profile=auto. Give up after
    #    3 tries so we never thrash a working setup.
    ensure_bluez

    # 1. Force the right A2DP profile on every bluez card.
    for card in $(pactl list cards short 2>/dev/null | awk '$3 ~ /^bluez_card\./ {print $1}'); do
        cardinfo=$(pactl list cards 2>/dev/null | sed -n "/Card #${card}/,/^$/p")
        target=a2dp-sink
        echo "$cardinfo" | grep -q "Name: a2dp-source" && target=a2dp-source
        echo "$cardinfo" | grep -q "Active Profile: $target" || {
            pactl set-card-profile "$card" "$target" && log "card $card -> $target"
        }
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

BLUEZ_FIX_TRIES=0
ensure_bluez() {
    local mod args new
    [ "$BLUEZ_FIX_TRIES" -lt 3 ] || return 0
    mod=$(pactl list modules short 2>/dev/null | awk '$2=="module-bluez5-discover"{print $1; exit}')
    if [ -z "$mod" ]; then
        pactl load-module module-bluez5-discover profile=auto headset=auto \
              sco_sink=sink.fake.sco sco_source=source.fake.sco 2>/dev/null \
            && log "loaded module-bluez5-discover profile=auto" \
            || { BLUEZ_FIX_TRIES=$((BLUEZ_FIX_TRIES+1)); log "failed to load module-bluez5-discover"; }
        return 0
    fi
    args=$(pactl list modules 2>/dev/null | grep -A1 'Name: module-bluez5-discover' | awk -F'Argument: ' '/Argument/{print $2}')
    case " $args " in *" profile=auto "*) return 0 ;; esac
    BLUEZ_FIX_TRIES=$((BLUEZ_FIX_TRIES+1))
    case "$args" in
        *profile=*) new=$(echo "$args" | sed 's/profile=[A-Za-z0-9_-]*/profile=auto/') ;;
        *)          new="$args profile=auto" ;;
    esac
    pactl unload-module "$mod" 2>/dev/null
    pactl load-module module-bluez5-discover $new 2>/dev/null \
        && log "reloaded module-bluez5-discover: $new" \
        || log "failed to reload module-bluez5-discover (try $BLUEZ_FIX_TRIES/3)"
}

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
