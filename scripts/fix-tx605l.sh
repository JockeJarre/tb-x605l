#!/usr/bin/env bash
#
# fix-tx605l.sh v6 — idempotent fixes for Lenovo ThinkPad X1 Tablet (TX605L)
# running Ubuntu Touch (Halium) + Waydroid.
#
# UT storage reality on this port:
#   /           read-only squashfs (system image)
#   /etc        writable via tmpfs overlay (LOST on reboot)
#   /var/lib    read-only here
#   /home/phablet  persistent & writable  <- persistence lives here
#
# v3: autostart entries in /home/phablet/.config/autostart are the persistent
# mechanism (both fixes run at login); systemd units in /etc//run give instant
# effect for the current boot. Re-run this script after a system-image update.
#
# Fixes:
#   1. Audio keeps playing on the tablet speakers when the official
#      Lenovo USB dock (Bluetooth audio) is connected.
#      -> watcher reloads module-bluez5-discover with profile=auto (the
#         port loads it as a2dp_sink = receive-only!), forces cards to
#         a2dp-source/sink and makes the bluez sink the default.
#   2. Waydroid renders as a small strip on the left of the screen.
#      -> forces Android `wm size`/`wm density` to the panel, retrying
#         every 5s until the waydroid session is RUNNING.
#   3. (Bonus) kernel log flooded with ~1000 perm_denied/sec
#      (waydroid binder devnode spam) -> printk/devnode audit burst raised.
#   4. SSH: uses the image's sshd if present, else ships a static
#      (musl) dropbear. Key-based login ONLY for phablet:
#      NEVER 'passwd' on this device — the lockscreen PIN is checked
#      against /etc/shadow (volatile overlay) and breaks on reboot!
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

writable() { # writable <dir>  (creates if missing, quiet)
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
EOF

cat > "$PREFIX/src/waydroid-fullscreen.sh" <<'EOF'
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
EOF

# thin wrapper for autostart: watch-mode
cat > "$PREFIX/src/waydroid-fullscreen-watch.sh" <<EOF
#!/usr/bin/env bash
exec env WATCH=1 $PREFIX/src/waydroid-fullscreen.sh
EOF

chmod 0755 "$PREFIX/src/dock-audio-watch.sh" "$PREFIX/src/waydroid-fullscreen.sh" \
           "$PREFIX/src/waydroid-fullscreen-watch.sh"
ln -sf "$PREFIX/src/dock-audio-watch.sh"         "$PREFIX/bin/dock-audio-watch.sh"
ln -sf "$PREFIX/src/waydroid-fullscreen.sh"      "$PREFIX/bin/waydroid-fullscreen.sh"
ln -sf "$PREFIX/src/waydroid-fullscreen-watch.sh" "$PREFIX/bin/waydroid-fullscreen-watch.sh"

# shared config
cat > "$PREFIX/tx605l.conf" <<EOF
SCREEN_W=$SCREEN_W
SCREEN_H=$SCREEN_H
WM_DENSITY=$WM_DENSITY
PHABLET_USER=$PHABLET_USER
EOF

# --------------------------------------- autostart (persistent, /home) ---
AUTOSTART_DIR=""
for d in \
    "$PHABLET_HOME/.config/autostart" \
    "$(readlink -f "$PHABLET_HOME/.config" 2>/dev/null)/autostart"
do
    [ -n "$d" ] && mkdir -p "$d" 2>/dev/null && [ -w "$d" ] && { AUTOSTART_DIR="$d"; break; }
done

if [ -n "$AUTOSTART_DIR" ]; then
    log "autostart dir: $AUTOSTART_DIR"
    cat > "$AUTOSTART_DIR/tx605l-dock-audio.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=TX605L dock audio
Comment=Route audio to the Lenovo USB dock Bluetooth when connected
Exec=$PREFIX/bin/dock-audio-watch.sh
Terminal=false
NoDisplay=true
X-GNOME-Autostart-Enabled=true
EOF
    cat > "$AUTOSTART_DIR/tx605l-waydroid-fullscreen.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=TX605L waydroid fullscreen
Comment=Force waydroid wm size/density once the session is running
Exec=$PREFIX/bin/waydroid-fullscreen-watch.sh
Terminal=false
NoDisplay=true
X-GNOME-Autostart-Enabled=true
EOF
    chown -R "$PHABLET_USER:$PHABLET_USER" "$AUTOSTART_DIR" 2>/dev/null
else
    log "WARNING: no writable autostart dir — fixes will NOT survive reboot; run this script after every boot"
fi

# ------------------------------------------------- 1. dock bluetooth audio ---
# start the watcher now (flock kills duplicates)
if id -u "$PHABLET_USER" >/dev/null 2>&1; then
    pkill -u "$PHABLET_USER" -f dock-audio-watch.sh 2>/dev/null
    sleep 1
    runuser -u "$PHABLET_USER" -- sh -c \
        "HOME=$PHABLET_HOME setsid $PREFIX/bin/dock-audio-watch.sh >/dev/null 2>&1 &" 2>/dev/null
    sleep 1
    if pgrep -u "$PHABLET_USER" -f dock-audio-watch.sh >/dev/null; then
        log "dock audio watcher running as $PHABLET_USER"
    else
        log "NOTE: watcher not running now — autostart starts it at next login"
    fi
fi

# -------------------------------------------------- systemd unit placement ---
# Every writable unit dir gets the units: /etc (overlay, this boot),
# /run (this boot), /var/lib (persistent where writable).
UNIT_DIRS=""
for d in /etc/systemd/system /run/systemd/system /var/lib/systemd/system; do
    writable "$d" && UNIT_DIRS="$UNIT_DIRS $d"
done
[ -n "$UNIT_DIRS" ] || log "WARNING: no writable systemd unit dir found"
log "unit dirs:${UNIT_DIRS:- none}"

mk_unit() { # mk_unit <name> <content>
    local name=$1 content=$2 d
    for d in $UNIT_DIRS; do
        printf '%s\n' "$content" > "$d/$name"
        mkdir -p "$d/multi-user.target.wants"
        ln -sf "../$name" "$d/multi-user.target.wants/$name"
    done
    systemctl enable "$name" >/dev/null 2>&1 || true
}

# ------------------------------------------------------ 2. waydroid strip ---
mk_unit tx605l-waydroid-fullscreen.service "[Unit]
Description=TX605L: force Waydroid fullscreen (wm size/density)
After=waydroid-container.service
Wants=waydroid-container.service

[Service]
Type=oneshot
EnvironmentFile=$PREFIX/tx605l.conf
Environment=HOME=$PHABLET_HOME XDG_RUNTIME_DIR=/tmp
ExecStart=$PREFIX/bin/waydroid-fullscreen.sh
RemainAfterExit=yes
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target"

# ------------------------------------------ dock watcher as system service ---
mk_unit tx605l-dock-audio.service "[Unit]
Description=TX605L: route audio to dock Bluetooth
After=multi-user.target

[Service]
Type=simple
User=$PHABLET_USER
Environment=HOME=$PHABLET_HOME XDG_RUNTIME_DIR=/tmp
ExecStart=$PREFIX/bin/dock-audio-watch.sh
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target"

# ---------------------------------------- 3. kernel devnode/printk spam ---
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

mk_unit tx605l-kernel-tuning.service "[Unit]
Description=TX605L: raise printk/devnode audit burst (kills waydroid binder log spam)
DefaultDependencies=no
After=sysinit.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'x() { [ -e \"\$1\" ] && echo \"\$2\" > \"\$1\" 2>/dev/null; }; \
x /proc/sys/kernel/printk_devtty \"0 999999 999999\"; \
x /proc/sys/kernel/printk \"0 999999\"; \
x /proc/sys/dev/pty/ptmx-uid \"0 0 0 999999\"; \
x /proc/sys/dev/pty/ptmx-gid \"0 0 0 999999\"; \
x /proc/sys/dev/pty/tty-uid \"0 0 0 999999\"; \
x /proc/sys/dev/pty/tty-gid \"0 0 0 999999\"; true'

[Install]
WantedBy=multi-user.target"

apply_kernel_tuning

# ---------------------------------------------------------------- 4. ssh ---
SSH_DIR="$PREFIX/ssh"
mkdir -p "$SSH_DIR/keys"

# authorized_keys — persistent, the ONLY login method we set up (key-only,
# on purpose: changing the system password breaks the lockscreen PIN!)
mkdir -p "$PHABLET_HOME/.ssh"
touch "$PHABLET_HOME/.ssh/authorized_keys"
chmod 700 "$PHABLET_HOME/.ssh"
chmod 600 "$PHABLET_HOME/.ssh/authorized_keys"
chown -R "$PHABLET_USER:$PHABLET_USER" "$PHABLET_HOME/.ssh" 2>/dev/null
if [ ! -s "$PHABLET_HOME/.ssh/authorized_keys" ]; then
    log "NOTE: $PHABLET_HOME/.ssh/authorized_keys is empty — SSH will refuse login."
    log "  Add your PC's public key on the tablet:"
    log "    echo 'ssh-ed25519 AAAA... user@pc' >> $PHABLET_HOME/.ssh/authorized_keys"
    log "  (on the PC: cat ~/.ssh/id_ed25519.pub). DO NOT use 'passwd' — see lockscreen PIN warning."
fi

SSHD_BIN=/usr/sbin/sshd
[ "${FORCE_DROPBEAR:-0}" = 1 ] && SSHD_BIN=""
if [ -x "$SSHD_BIN" ]; then
    # --- image sshd ---
    mkdir -p "$SSH_DIR/etc/ssh"          # ssh-keygen -A -f <prefix> needs it
    ssh-keygen -A -f "$SSH_DIR" >/dev/null 2>&1
    cat > "$SSH_DIR/sshd_config" <<EOF
Port 22
ListenAddress 0.0.0.0
HostKey $SSH_DIR/etc/ssh/ssh_host_ed25519_key
HostKey $SSH_DIR/etc/ssh/ssh_host_rsa_key
PermitRootLogin no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
PasswordAuthentication no
UsePAM no
X11Forwarding no
PrintMotd no
EOF
    mk_unit tx605l-ssh.service "[Unit]
Description=TX605L: sshd
After=network.target

[Service]
Type=simple
ExecStartPre=/bin/sh -c 'mkdir -p /run/sshd; chmod 0755 /run/sshd'
ExecStart=/usr/sbin/sshd -D -e -f $SSH_DIR/sshd_config
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target"
    SSH_KIND="sshd"
else
    # --- static (musl) dropbear fallback ---
    SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
    REL='https://github.com/JockeJarre/tb-x605l/releases/latest/download'
    mkdir -p "$SSH_DIR/bin"
    ok=1
    for b in dropbear dropbearkey dbclient scp; do
        t="$SSH_DIR/bin/$b"
        [ -x "$t" ] && continue
        for cand in "$SCRIPT_DIR/ssh-bin/$b-x86_64" "$SCRIPT_DIR/../ssh-bin/$b-x86_64"; do
            [ -x "$cand" ] && { cp "$cand" "$t" && chmod 0755 "$t"; break; }
        done
        [ -x "$t" ] && continue
        wget -q -O "$t" "$REL/$b-x86_64" 2>/dev/null
        if [ "$(head -c 4 "$t" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = 7f454c46 ]; then
            chmod 0755 "$t"; continue
        fi
        rm -f "$t"; ok=0
    done
    if [ "$ok" = 1 ] && "$SSH_DIR/bin/dropbearkey" -t ed25519 -f "$SSH_DIR/keys/host_ed25519" >/dev/null 2>&1; then
        mk_unit tx605l-ssh.service "[Unit]
Description=TX605L: dropbear ssh server
After=network.target

[Service]
Type=simple
ExecStart=$SSH_DIR/bin/dropbear -F -p 22 -r $SSH_DIR/keys/host_ed25519
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target"
        SSH_KIND="dropbear"
    else
        log "NOTE: ssh: no sshd in image AND dropbear not obtainable (no package dir / no wget net?)"
        SSH_KIND=""
    fi
fi

if [ -n "$SSH_KIND" ]; then
    systemctl daemon-reload
    if systemctl restart tx605l-ssh.service 2>/dev/null && \
       systemctl is-active --quiet tx605l-ssh.service 2>/dev/null; then
        log "ssh server ($SSH_KIND) running on port 22"
    else
        log "ssh unit installed ($SSH_KIND; /etc overlay — re-run this script after reboot/update)"
    fi
    log "login: ssh $PHABLET_USER@<tablet-ip>  (public-key only)"
    log "WARNING: never run 'passwd' on this tablet — the lockscreen PIN is"
    log "         verified against /etc/shadow (volatile) and breaks on reboot."
fi

systemctl daemon-reload
systemctl restart tx605l-waydroid-fullscreen.service 2>/dev/null \
    && log "waydroid fullscreen fix applied" \
    || log "waydroid fullscreen queued (session not running — retries every 5s)"
systemctl restart tx605l-kernel-tuning.service 2>/dev/null || true

log "done. Verify with:"
log "  pactl list sinks short                       # bluez sink present & default"
log "  journalctl -t tx605l-dock-audio -n 20        # watcher log"
log "  journalctl -t tx605l-waydroid-fullscreen -n 10"
log "  dmesg | tail                                 # perm_denied spam gone"
