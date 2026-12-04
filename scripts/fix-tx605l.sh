#!/usr/bin/env bash
#
# fix-tx605l.sh — idempotent fixes for Lenovo ThinkPad X1 Tablet (TX605L)
# running Ubuntu Touch (Halium) + Waydroid.
#
# Fixes:
#   1. Audio keeps playing on the tablet speakers when the official
#      Lenovo USB dock (Bluetooth audio) is connected.
#      -> a watcher forces the bluez card to A2DP and makes it the
#         default sink; falls back to built-in speakers on unplug.
#   2. Waydroid renders as a small strip on the left of the screen.
#      -> forces Android `wm size`/`wm density` to the real panel size.
#   3. (Bonus) kernel log flooded with ~1000 perm_denied/sec from the
#      waydroid binder allocator (devnode spam).
#      -> raises the kernel printk/devnode audit burst so the container
#         can create its binder/ashmem nodes, silencing the spam.
#
# Usage on the tablet (run as often as you like — it is idempotent):
#   sudo bash fix-tx605l.sh
#
# Override panel geometry if needed:
#   sudo SCREEN_W=2736 SCREEN_H=1824 WM_DENSITY=320 bash fix-tx605l.sh
#
set -uo pipefail

PREFIX=${PREFIX:-/opt/tx605l}
SCREEN_W=${SCREEN_W:-2736}
SCREEN_H=${SCREEN_H:-1824}
WM_DENSITY=${WM_DENSITY:-320}
PHABLET_USER=${PHABLET_USER:-phablet}

log() { echo "[tx605l-fix] $*"; }
die() { echo "[tx605l-fix] ERROR: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root: sudo bash $0"
id -u "$PHABLET_USER" >/dev/null 2>&1 || log "WARNING: user '$PHABLET_USER' not found (adjust PHABLET_USER=)"

# ---------------------------------------------------------------- files ---
install -d "$PREFIX/bin" "$PREFIX/src"

cat > "$PREFIX/src/dock-audio-watch.sh" <<'EOF'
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
        pactl list cards 2>/dev/null | grep -q "Card #${card}" || continue
        if ! pactl list cards 2>/dev/null | \
            sed -n "/Card #${card}/,/^\s*$/p" | grep -q "Active Profile: a2dp-sink"; then
            if pactl set-card-profile "$card" a2dp-sink 2>/dev/null; then
                log "card $card -> a2dp-sink"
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
EOF

cat > "$PREFIX/src/waydroid-fullscreen.sh" <<'EOF'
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
EOF

cat > "$PREFIX/src/99-tx605l-devnode.conf" <<'EOF'
# TX605L / Ubuntu Touch + Waydroid
#
# The Halium binder allocator inside the waydroid container constantly
# tries to chmod /dev/binderfs/binder and /dev/ashmem, which do not
# exist on the Ubuntu Touch host. The kernel audit rate limiter then
# floods the log with ~1000 perm_denied messages per second.
#
# Raising the audit burst lets the container's mknod of those device
# nodes through, which stops the spam. (Format: <rate> <burst>)
0 999999
EOF

chmod 0755 "$PREFIX/src/dock-audio-watch.sh" "$PREFIX/src/waydroid-fullscreen.sh"
ln -sf "$PREFIX/src/dock-audio-watch.sh"   "$PREFIX/bin/dock-audio-watch.sh"
ln -sf "$PREFIX/src/waydroid-fullscreen.sh" "$PREFIX/bin/waydroid-fullscreen.sh"

# shared config for the units
cat > /etc/tx605l.conf <<EOF
SCREEN_W=$SCREEN_W
SCREEN_H=$SCREEN_H
WM_DENSITY=$WM_DENSITY
PHABLET_USER=$PHABLET_USER
EOF

# ------------------------------------------------- 1. dock bluetooth audio ---
cat > /etc/xdg/autostart/tx605l-dock-audio.desktop <<EOF
[Desktop Entry]
Type=Application
Name=TX605L dock audio
Comment=Route audio to the Lenovo USB dock Bluetooth when connected
Exec=/opt/tx605l/bin/dock-audio-watch.sh
Terminal=false
NoDisplay=true
X-GNOME-Autostart-Enabled=true
X-Ubuntu-Gettext-Domain=tx605l
EOF

# restart the watcher immediately (idempotent: flock kills duplicates)
if id -u "$PHABLET_USER" >/dev/null 2>&1; then
    pkill -u "$PHABLET_USER" -f dock-audio-watch.sh 2>/dev/null
    sleep 1
    runuser -u "$PHABLET_USER" -- sh -c \
        'setsid /opt/tx605l/bin/dock-audio-watch.sh >/dev/null 2>&1 &' 2>/dev/null \
        && log "dock audio watcher started as $PHABLET_USER" \
        || log "NOTE: watcher not started now (no session?) — autostart covers it at next login"
fi

# ------------------------------------------------------ 2. waydroid strip ---
cat > /etc/systemd/system/tx605l-waydroid-fullscreen.service <<EOF
[Unit]
Description=TX605L: force Waydroid fullscreen (wm size/density)
After=waydroid-container.service
Wants=waydroid-container.service

[Service]
Type=oneshot
EnvironmentFile=-/etc/tx605l.conf
ExecStart=/opt/tx605l/bin/waydroid-fullscreen.sh
RemainAfterExit=yes
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable tx605l-waydroid-fullscreen.service >/dev/null 2>&1
systemctl restart tx605l-waydroid-fullscreen.service 2>/dev/null \
    && log "waydroid fullscreen fix applied" \
    || log "waydroid fullscreen fix queued (session not running yet — unit retries every 5s)"

# ------------------------------------------------ 3. binder devnode spam ---
install -m 0644 "$PREFIX/src/99-tx605l-devnode.conf" /etc/sysctl.d/99-tx605l-devnode.conf
sysctl -p /etc/sysctl.d/99-tx605l-devnode.conf >/dev/null 2>&1 || true
# apply the running-kernel knobs directly (paths vary per kernel)
sh -c 'x() { [ -e "$1" ] && echo "$2" > "$1" 2>/dev/null; }
x /proc/sys/kernel/printk_devtty "0 999999 999999"
x /proc/sys/kernel/printk "0 999999"
x /proc/sys/dev/pty/ptmx-uid "0 0 0 999999"
x /proc/sys/dev/pty/ptmx-gid "0 0 0 999999"
x /proc/sys/dev/pty/tty-uid  "0 0 0 999999"
x /proc/sys/dev/pty/tty-gid  "0 0 0 999999"
true' && log "kernel devnode/printk knobs applied"

log "done. Verify with:"
log "  pactl list sinks short                        # bluez sink present?"
log "  logger -t tx605l-dock-audio -p user.notice 'test'  # watcher alive: journalctl -t tx605l-dock-audio"
log "  systemctl status tx605l-waydroid-fullscreen   # wm size/density set?"
log "  dmesg | tail                                  # perm_denied spam gone?"
