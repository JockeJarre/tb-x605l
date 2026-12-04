#!/usr/bin/env bash
#
# fix-tx605l.sh v2 — idempotent fixes for Lenovo ThinkPad X1 Tablet (TX605L)
# running Ubuntu Touch (Halium) + Waydroid.
#
# v2: Ubuntu Touch's system image (/etc, /opt) is READ-ONLY. Everything now
# lives in persistent writable paths: /var/lib/tx605l, /var/lib/systemd/system,
# /home/phablet/.config/autostart.
#
# Fixes:
#   1. Audio keeps playing on the tablet speakers when the official
#      Lenovo USB dock (Bluetooth audio) is connected.
#      -> autostart watcher forces bluez cards to A2DP and makes the
#         bluez sink the default; falls back to built-in on unplug.
#   2. Waydroid renders as a small strip on the left of the screen.
#      -> systemd unit forces Android `wm size`/`wm density` to the panel.
#   3. (Bonus) kernel log flooded with ~1000 perm_denied/sec from the
#      waydroid binder allocator (devnode spam).
#      -> boot unit raises the kernel printk/devnode audit burst.
#
# Usage on the tablet (idempotent — run as often as you like; UT has no curl):
#   wget -O fix-tx605l.sh https://gist.githubusercontent.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0/raw/fix-tx605l.sh
#   sudo bash fix-tx605l.sh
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
PHABLET_HOME=$(getent passwd "$PHABLET_USER" | cut -d: -f6)
[ -n "$PHABLET_HOME" ] || PHABLET_HOME="/home/$PHABLET_USER"

writable() { # writable <dir>  (creates if missing)
    mkdir -p "$1" 2>/dev/null && [ -w "$1" ]
}

# --------------------------------------------------------- writable PREFIX ---
chosen=""
for p in "$PREFIX" /var/lib/tx605l "$PHABLET_HOME/.local/share/tx605l"; do
    writable "$p" && { chosen="$p"; break; }
done
[ -n "$chosen" ] || die "no writable install dir found (tried /opt, /var/lib, ~/.local/share)"
PREFIX="$chosen"
log "install prefix: $PREFIX"
install -d "$PREFIX/src" "$PREFIX/bin"

# ---------------------------------------------------------------- files ---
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
    local card sink bluez=""

    # 1. Force A2DP profile on every bluez card (the dock).
    for card in $(pactl list cards short 2>/dev/null | awk '$3 ~ /^bluez_card\./ {print $1}'); do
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

chmod 0755 "$PREFIX/src/dock-audio-watch.sh" "$PREFIX/src/waydroid-fullscreen.sh"
ln -sf "$PREFIX/src/dock-audio-watch.sh"    "$PREFIX/bin/dock-audio-watch.sh"
ln -sf "$PREFIX/src/waydroid-fullscreen.sh" "$PREFIX/bin/waydroid-fullscreen.sh"

# shared config for the units
cat > "$PREFIX/tx605l.conf" <<EOF
SCREEN_W=$SCREEN_W
SCREEN_H=$SCREEN_H
WM_DENSITY=$WM_DENSITY
PHABLET_USER=$PHABLET_USER
EOF

# ------------------------------------------------- 1. dock bluetooth audio ---
AS_DIR=/etc/xdg/autostart
writable "$AS_DIR" || AS_DIR="$PHABLET_HOME/.config/autostart"
cat > "$AS_DIR/tx605l-dock-audio.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=TX605L dock audio
Comment=Route audio to the Lenovo USB dock Bluetooth when connected
Exec=$PREFIX/bin/dock-audio-watch.sh
Terminal=false
NoDisplay=true
X-GNOME-Autostart-Enabled=true
EOF
[ "$AS_DIR" = "$PHABLET_HOME/.config/autostart" ] && \
    chown -R "$PHABLET_USER:$PHABLET_USER" "$AS_DIR"
log "autostart entry: $AS_DIR/tx605l-dock-audio.desktop"

# restart the watcher immediately (flock kills duplicates)
if id -u "$PHABLET_USER" >/dev/null 2>&1; then
    pkill -u "$PHABLET_USER" -f dock-audio-watch.sh 2>/dev/null
    sleep 1
    runuser -u "$PHABLET_USER" -- sh -c \
        "HOME=$PHABLET_HOME setsid $PREFIX/bin/dock-audio-watch.sh >/dev/null 2>&1 &" 2>/dev/null
    sleep 1
    if pgrep -u "$PHABLET_USER" -f dock-audio-watch.sh >/dev/null; then
        log "dock audio watcher running as $PHABLET_USER"
    else
        log "NOTE: watcher not running now (no active session?) — autostart starts it at next login"
    fi
fi

# -------------------------------------------------- systemd unit placement ---
# /etc/systemd/system is read-only on UT; /var/lib/systemd/system is
# persistent, writable and in systemd's default search path.
UNIT_DIR=/etc/systemd/system
writable "$UNIT_DIR" || UNIT_DIR=/var/lib/systemd/system
mkdir -p "$UNIT_DIR"
log "unit dir: $UNIT_DIR"

enable_unit() { # enable_unit <name>
    systemctl enable "$1" >/dev/null 2>&1 && return 0
    mkdir -p "$UNIT_DIR/multi-user.target.wants"
    ln -sf "../$1" "$UNIT_DIR/multi-user.target.wants/$1"
    log "enabled $1 via $UNIT_DIR/multi-user.target.wants"
}

# ------------------------------------------------------ 2. waydroid strip ---
cat > "$UNIT_DIR/tx605l-waydroid-fullscreen.service" <<EOF
[Unit]
Description=TX605L: force Waydroid fullscreen (wm size/density)
After=waydroid-container.service
Wants=waydroid-container.service

[Service]
Type=oneshot
EnvironmentFile=$PREFIX/tx605l.conf
ExecStart=$PREFIX/bin/waydroid-fullscreen.sh
RemainAfterExit=yes
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

# ------------------------------------------ 3. kernel devnode/printk spam ---
apply_kernel_tuning() {
    sh -c 'x() { [ -e "$1" ] && echo "$2" > "$1" 2>/dev/null; }
x /proc/sys/kernel/printk_devtty "0 999999 999999"
x /proc/sys/kernel/printk "0 999999"
x /proc/sys/dev/pty/ptmx-uid "0 0 0 999999"
x /proc/sys/dev/pty/ptmx-gid "0 0 0 999999"
x /proc/sys/dev/pty/tty-uid  "0 0 0 999999"
x /proc/sys/dev/pty/tty-gid  "0 0 0 999999"
true' && log "kernel devnode/printk knobs applied"
}

cat > "$UNIT_DIR/tx605l-kernel-tuning.service" <<'EOF'
[Unit]
Description=TX605L: raise printk/devnode audit burst (kills waydroid binder log spam)
DefaultDependencies=no
After=sysinit.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'x() { [ -e "$1" ] && echo "$2" > "$1" 2>/dev/null; }; \
x /proc/sys/kernel/printk_devtty "0 999999 999999"; \
x /proc/sys/kernel/printk "0 999999"; \
x /proc/sys/dev/pty/ptmx-uid "0 0 0 999999"; \
x /proc/sys/dev/pty/ptmx-gid "0 0 0 999999"; \
x /proc/sys/dev/pty/tty-uid "0 0 0 999999"; \
x /proc/sys/dev/pty/tty-gid "0 0 0 999999"; true'

[Install]
WantedBy=multi-user.target
EOF

# /etc/sysctl.d when available (non-UT systems), else the boot unit persists it
if writable /etc/sysctl.d; then
    printf '0 999999\n' > /etc/sysctl.d/99-tx605l-devnode.conf
    sysctl -p /etc/sysctl.d/99-tx605l-devnode.conf >/dev/null 2>&1 || true
fi
apply_kernel_tuning

systemctl daemon-reload
enable_unit tx605l-waydroid-fullscreen.service
enable_unit tx605l-kernel-tuning.service
systemctl restart tx605l-waydroid-fullscreen.service 2>/dev/null \
    && log "waydroid fullscreen fix applied" \
    || log "waydroid fullscreen queued (session not running — unit retries every 5s)"
systemctl restart tx605l-kernel-tuning.service 2>/dev/null || true

log "done. Verify with:"
log "  pactl list sinks short                       # bluez sink present & default"
log "  journalctl -t tx605l-dock-audio -n 20        # watcher log"
log "  systemctl status tx605l-waydroid-fullscreen  # wm size/density set"
log "  dmesg | tail                                 # perm_denied spam gone"
