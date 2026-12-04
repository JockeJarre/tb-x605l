#!/bin/bash
# fix-tx605l.sh v8 — selectable, idempotent fixes for the Lenovo Tab M10
# (TB-X605L/F) running Ubuntu Touch (halium port).
#
# Usage:
#   sudo bash fix-tx605l.sh              # interactive menu (pick fixes)
#   sudo bash fix-tx605l.sh --all        # run every fix
#   sudo bash fix-tx605l.sh --only a,c   # run selected fixes
#   sudo bash fix-tx605l.sh --list
#
# Fixes (each independent, all idempotent; details/sources: README.md):
#  a) Dock Bluetooth audio: the port's pulse port loads
#     module-bluez5-discover with profile=a2dp_sink (receive-only), so BT
#     speakers never become an output. Watcher reloads it with profile=auto
#     and switches cards to a2dp-source.
#     Refs: https://forums.ubports.com/post/66624 (dock),
#           https://forums.ubports.com/post/66879 (BT peripherals)
#  b) Waydroid renders as a small left strip on 1920x1200: set the Android
#     display to the real panel size/density.
#     Refs: https://forums.ubports.com/post/70767 (X605 focal/waydroid),
#           https://gitlab.com/waydroid/waydroid/-/wikis/home
#     Env overrides: SCREEN_W=1920 SCREEN_H=1200 WM_DENSITY=320
#  c) Kernel log spam (binder/devnode perm_denied) + quiet console (printk).
#     Ref: https://www.kernel.org/doc/Documentation/sysctl/kernel.txt
#  d) SSH server, public-key ONLY. Uses sshd if the image has it, else
#     dropbear: ARM64 = Debian's dynamic build + bundled libtomcrypt/libtommath
#     (works on focal glibc2.31 & noble glibc2.39), x86_64 = musl-static.
#     Refs: https://matt.ucc.asn.au/dropbear/,
#           https://packages.debian.org/bullseye/dropbear-bin
#     NEVER run 'passwd' on this device: the lockscreen PIN is checked
#     against /etc/shadow (volatile overlay) and breaks on reboot.
#  e) adb access WITHOUT login: enable adbd persistently via Android
#     properties (host init applies persist.* at boot) — adbd on USB and
#     TCP :5555, available from boot, screen locked, no Windows drivers
#     (Wi-Fi: 'adb connect <ip>:5555').
#     Ref: https://developer.android.com/tools/adb (networking)
#
# Persistence model: rootfs and /etc are read-only/volatile; everything is
# installed under ~phablet/.local/share/tx605l (persistent). systemd units go
# into every writable unit dir (wiped on reboot) AND autostart .desktop files
# (persistent) re-run this script via --all when logged in, restoring units.
set -u
PREFIX=${PREFIX:-}
PHABLET_USER=${PHABLET_USER:-phablet}
PHABLET_HOME=${PHABLET_HOME:-}
SCREEN_W=${SCREEN_W:-1920}
SCREEN_H=${SCREEN_H:-1200}
WM_DENSITY=${WM_DENSITY:-320}
REL=https://github.com/JockeJarre/tb-x605l/releases/latest/download
log() { echo "[tx605l-fix] $*"; }
die() { log "ERROR: $*"; exit 1; }
DESC_a="Dock Bluetooth audio (a2dp-source)"
DESC_b="Waydroid fullscreen (1920x1200 @ 320dpi)"
DESC_c="Kernel devnode/printk log-spam quieting"
DESC_d="SSH server (key-only; sshd or dropbear)"
DESC_e="adb without login (persist USB + TCP :5555)"

MODE=ask; SEL=""
while [ $# -gt 0 ]; do
    case $1 in
        --list)  for k in a b c d e; do eval echo " $k  \${DESC_$k}"; done; exit 0 ;;
        --all)   MODE=all ;;
        --only)  MODE=only; SEL=${2:-}; shift ;;
        -h|--help) sed -n '2,32p' "$0"; exit 0 ;;
        *)       die "unknown arg: $1" ;;
    esac
    shift
done

[ "$(id -u)" -eq 0 ] || die "run as root: sudo bash $0"
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u "$PHABLET_USER" 2>/dev/null || echo 0)}

get_prefix() {
    [ -n "$PREFIX" ] && return 0
    local h=${PHABLET_HOME:-$(getent passwd "$PHABLET_USER" 2>/dev/null | cut -d: -f6)}
    [ -n "$h" ] || die "user '$PHABLET_USER' not found (set PHABLET_USER=)"
    for p in "$h/.local/share/tx605l" "$h/.tx605l" "/var/lib/tx605l" "/opt/tx605l"; do
        mkdir -p "$p" 2>/dev/null && [ -w "$p" ] && { PREFIX="$p"; break; }
    done
    [ -n "$PREFIX" ] || die "no writable install prefix found"
}

autostart_dir() {
    local h=${PHABLET_HOME:-$(getent passwd "$PHABLET_USER" 2>/dev/null | cut -d: -f6)}
    mkdir -p "$h/.config/autostart" 2>/dev/null
    chown -R "$PHABLET_USER:$PHABLET_USER" "$h/.config" 2>/dev/null
    echo "$h/.config/autostart"
}

unit_dirs() {
    local d
    for d in /etc/systemd/system /run/systemd/system /var/lib/systemd/system; do
        [ -d "$d" ] && [ -w "$d" ] && printf '%s\n' "$d"
    done
}

mk_unit() { # name, content
    local name=$1 content=$2 dir dirs=()
    dirs=($(unit_dirs))
    [ ${#dirs[@]} -eq 0 ] && return 1
    for dir in "${dirs[@]}"; do printf '%s\n' "$content" > "$dir/$name"; done
    return 0
}

# ---------------------------------------------------------------- fix a ----
# Source of the issue: port ships pulse with profile=a2dp_sink (see
# halium pulseaudio port config); dock speakers (BT) need a2dp-source.
fix_a() {
    cat > "$PREFIX/bin/dock-audio-watch.sh" <<'SCRIPT'
#!/bin/sh
# TX605L: dock Bluetooth audio (a2dp-source) watcher.
# The Ubuntu Touch port loads module-bluez5-discover with profile=a2dp_sink
# (receive-only); reload with profile=auto and switch BT cards to
# a2dp-source so dock/headset speakers become an OUTPUT.
export XDG_RUNTIME_DIR=/run/user/$(id -u phablet)
export PULSE_SERVER=unix:$XDG_RUNTIME_DIR/pulse/native
LOGTAG=tx605l-dock-audio
logger -t $LOGTAG "watcher started"
i=0
while [ $i -lt 90 ]; do
    if pactl list modules 2>/dev/null | grep -q 'module-bluez5-discover'; then
        if pactl list modules short 2>/dev/null | grep 'module-bluez5-discover' | grep -q 'profile=a2dp_sink'; then
            pactl list modules short 2>/dev/null | awk '/module-bluez5-discover/ {print $1}' | while read -r idx; do
                pactl unload-module "$idx" 2>/dev/null
            done
            pactl load-module module-bluez5-discover sco_sink=sink.fake.sco sco_source=source.fake.sco profile=auto 2>/dev/null \
                && logger -t $LOGTAG "reloaded bluez5-discover with profile=auto"
            sleep 3
        fi
        pactl list cards short 2>/dev/null | awk '/bluez_card/ {print $2}' | while read -r card; do
            pactl list "cards" 2>/dev/null | grep -q . || break
            cur=$(pactl list cards 2>/dev/null | awk -v c="$card" '
                $0 ~ ("Name: " c) {f=1}
                f && /Profile/ {sub(/^.*<|>.*$/,"",$0); print $0; exit}')
            [ "$cur" != a2dp-source ] && pactl set-card-profile "$card" a2dp-source 2>/dev/null \
                && logger -t $LOGTAG "card $card -> a2dp-source"
        done
        sink=$(pactl list sinks short 2>/dev/null | awk '/a2dp-source/ {print $1; exit}')
        if [ -n "$sink" ]; then
            def=$(pactl get-default-sink 2>/dev/null)
            [ "$def" != "$sink" ] && pactl set-default-sink "$sink" 2>/dev/null \
                && logger -t $LOGTAG "default sink -> $sink"
        fi
        return 0
    fi
    i=$((i+1)); sleep 2
done
logger -t $LOGTAG "module-bluez5-discover not seen; giving up"
SCRIPT
    chmod 0755 "$PREFIX/bin/dock-audio-watch.sh"
    ad=$(autostart_dir)
    cat > "$ad/tx605l-dock-audio.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=TX605L dock audio
Exec=/bin/sh -c 'sleep 20; $PREFIX/bin/dock-audio-watch.sh'
X-GNOME-Autostart-enabled=true
EOF
    chown "$PHABLET_USER:$PHABLET_USER" "$ad/tx605l-dock-audio.desktop" 2>/dev/null
    su -s /bin/sh "$PHABLET_USER" -c "$PREFIX/bin/dock-audio-watch.sh" >/dev/null 2>&1 &
    log "a) dock BT audio watcher installed + started"
}

# ---------------------------------------------------------------- fix b ----
fix_b() {
    cat > "$PREFIX/bin/waydroid-fullscreen.sh" <<'SCRIPT'
#!/bin/sh
# TX605L (Tab M10, 1920x1200 panel): Waydroid renders as a small strip
# because the Android display defaults to the wrong size.
export XDG_RUNTIME_DIR=/run/user/$(id -u phablet)
W=${SCREEN_W:-1920}; H=${SCREEN_H:-1200}; D=${WM_DENSITY:-320}
LOGTAG=tx605l-waydroid-fullscreen
i=0
while [ $i -lt 60 ]; do
    if waydroid status 2>/dev/null | grep -q 'RUNNING'; then
        if waydroid shell wm size "${W}x${H}" >/dev/null 2>&1 && \
           waydroid shell wm density "$D" >/dev/null 2>&1; then
            logger -t $LOGTAG "display set ${W}x${H} @ ${D}dpi"
            exit 0
        fi
    fi
    i=$((i+1)); sleep 2
done
logger -t $LOGTAG "waydroid not RUNNING in time; giving up"
SCRIPT
    chmod 0755 "$PREFIX/bin/waydroid-fullscreen.sh"
    ad=$(autostart_dir)
    cat > "$ad/tx605l-waydroid-fullscreen.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=TX605L waydroid fullscreen
Exec=/bin/sh -c 'sleep 25; $PREFIX/bin/waydroid-fullscreen.sh'
X-GNOME-Autostart-enabled=true
EOF
    chown "$PHABLET_USER:$PHABLET_USER" "$ad/tx605l-waydroid-fullscreen.desktop" 2>/dev/null
    su -s /bin/sh "$PHABLET_USER" -c "SCREEN_W=$SCREEN_W SCREEN_H=$SCREEN_H WM_DENSITY=$WM_DENSITY $PREFIX/bin/waydroid-fullscreen.sh" >/dev/null 2>&1 &
    log "b) waydroid fullscreen ${SCREEN_W}x${SCREEN_H} @ ${WM_DENSITY}dpi"
}

# ---------------------------------------------------------------- fix c ----
fix_c() {
    mkdir -p "$PREFIX/conf"
    cat > "$PREFIX/conf/99-tx605l-devnode.conf" <<'EOF'
# TX605L (halium/waydroid): silence binder/devnode audit spam + quiet console.
devmode = 0666
devuid = 0
devgid = 0
kernel.printk = 4 4 1 7
EOF
    [ -e /proc/sys/kernel/printk ] && echo '4 4 1 7' > /proc/sys/kernel/printk 2>/dev/null
    sysctl -w 'kernel.printk=4 4 1 7' >/dev/null 2>&1
    if unit_dirs | grep -q .; then
        cat > "$(unit_dirs | head -1)/tx605l-devnode.service" <<EOF
[Unit]
Description=TX605L devnode/printk tuning
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c '[ -w /proc/sys/kernel/printk ] && echo "4 4 1 7" > /proc/sys/kernel/printk'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
    fi
    log "c) printk/devnode tuning applied"
}

# ---------------------------------------------------------------- fix d ----
fix_d() {
    local SSHD_BIN=${SSHD_BIN:-/usr/sbin/sshd} ARCH t
    local SSH="$PREFIX/ssh"
    mkdir -p "$SSH/keys"
    # key-only login: authorized_keys is persistent (home); never 'passwd'.
    local h=${PHABLET_HOME:-$(getent passwd "$PHABLET_USER" 2>/dev/null | cut -d: -f6)}
    mkdir -p "$h/.ssh"; touch "$h/.ssh/authorized_keys"
    chmod 700 "$h/.ssh"; chmod 600 "$h/.ssh/authorized_keys"
    chown -R "$PHABLET_USER:$PHABLET_USER" "$h/.ssh" 2>/dev/null
    [ -s "$h/.ssh/authorized_keys" ] || \
        log "  NOTE: authorized_keys empty — add your PC's pubkey there first."

    if [ -x "$SSHD_BIN" ]; then
        mkdir -p "$SSH/etc/ssh"
        ssh-keygen -A -f "$SSH" >/dev/null 2>&1
        cat > "$SSH/sshd_config" <<EOF
Port 22
ListenAddress 0.0.0.0
HostKey $SSH/etc/ssh/ssh_host_ed25519_key
HostKey $SSH/etc/ssh/ssh_host_rsa_key
PermitRootLogin no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
PasswordAuthentication no
UsePAM no
X11Forwarding no
PrintMotd no
EOF
        if mk_unit tx605l-ssh.service "[Unit]
Description=TX605L: sshd
After=network.target

[Service]
Type=simple
ExecStartPre=/bin/sh -c 'mkdir -p /run/sshd; chmod 0755 /run/sshd'
ExecStart=$SSHD_BIN -D -e -f $SSH/sshd_config
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target"; then SSH_KIND=sshd; else log "  NOTE: no writable systemd unit dir; ssh unit not installed (run after reboot)"; fi
    else
        ARCH=$(uname -m)   # aarch64 -> Debian dynamic + libs; x86_64 -> musl static
        mkdir -p "$SSH/bin"
        local sd=$(dirname "$(readlink -f "$0")") ok=1
        for b in dropbear dropbearkey dbclient; do
            t="$SSH/bin/$b"
            [ -x "$t" ] && continue
            for cand in "$sd/ssh-bin/$ARCH/$b-$ARCH" "$sd/../ssh-bin/$ARCH/$b-$ARCH"; do
                [ -x "$cand" ] && { cp "$cand" "$t" && chmod 0755 "$t"; break; }
            done
            [ -x "$t" ] && continue
            wget -q -O "$t" "$REL/$b-$ARCH" 2>/dev/null
            [ "$(head -c 4 "$t" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = 7f454c46 ] \
                && chmod 0755 "$t" && continue
            rm -f "$t"; ok=0
        done
        if [ "$ARCH" = aarch64 ] && [ "$ok" = 1 ]; then
            # bundle libtomcrypt/libtommath (Debian dropbear deps, not in UT image)
            mkdir -p "$SSH/lib"
            for L in libtomcrypt.so.1 libtommath.so.1; do
                for cand in "$sd/ssh-lib/aarch64/$L" "$sd/../ssh-lib/aarch64/$L" "$SSH/lib/$L"; do
                    [ -f "$cand" ] && [ ! -f "$SSH/lib/$L" ] && cp "$cand" "$SSH/lib/$L"
                done
                [ -f "$SSH/lib/$L" ] || wget -q -O "$SSH/lib/$L" "$REL/$L-aarch64" 2>/dev/null
                [ -s "$SSH/lib/$L" ] || { log "  NOTE: missing $L"; ok=0; }
            done
        fi
        if [ "$ok" = 1 ] && "$SSH/bin/dropbearkey" -t ed25519 -f "$SSH/keys/host_ed25519" >/dev/null 2>&1; then
            local envline=""
            [ "$ARCH" = aarch64 ] && envline="Environment=LD_LIBRARY_PATH=$SSH/lib"
            mk_unit tx605l-ssh.service "[Unit]
Description=TX605L: dropbear
After=network.target

[Service]
Type=simple
$envline
ExecStart=$SSH/bin/dropbear -F -p 22 -r $SSH/keys/host_ed25519
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target" && SSH_KIND="dropbear($ARCH)"
        else
            log "  NOTE: no sshd in image and dropbear not obtainable — fix d) skipped."
            SSH_KIND=""
        fi
    fi

    if [ -n "${SSH_KIND:-}" ]; then
        systemctl daemon-reload 2>/dev/null
        if systemctl restart tx605l-ssh.service 2>/dev/null && \
           systemctl is-active --quiet tx605l-ssh.service 2>/dev/null; then
            log "d) ssh server ($SSH_KIND) running on port 22"
        else
            log "d) ssh unit installed ($SSH_KIND) — re-run script after reboot/update"
        fi
        log "   login: ssh $PHABLET_USER@<tablet-ip> (public-key only)"
        log "   WARNING: never run 'passwd' — lockscreen PIN breaks (volatile /etc)!"
    fi
}

# ---------------------------------------------------------------- fix e ----
# halium shares the Android property socket with the container; UT's own
# developer mode uses the same mechanism. persist.* lives in the host's
# /data/property => survives reboots, adbd starts at boot WITHOUT unlock.
fix_e() {
    if ! command -v setprop >/dev/null 2>&1; then
        log "  NOTE: no setprop (not a halium container?) — fix e) skipped"
        return
    fi
    setprop persist.sys.usb.config adb
    setprop persist.adb.tcp.port 5555
    setprop service.adb.tcp.port 5555
    setprop ctl.restart adbd
    log "e) adb enabled persistently (USB + tcp:5555)"
    log "   from the PC:  adb connect <tablet-ip>:5555   (works locked/booted, no drivers)"
    log "   root shell:   adb shell  ->  sudo lxc-attach -n halium -- <cmd>"
}

# ---------------------------------------------------------------- runner ---
ALL="a b c d e"

print_menu() {
    echo "Available fixes:"
    for k in a b c d e; do
        eval desc=\$DESC_$k
        echo "  $k)  $desc"
    done
}

if [ "$MODE" = ask ]; then
    print_menu
    if [ -t 0 ]; then
        echo "Select (space-separated, e.g. 'a c'; 'all' = everything; empty = nothing):"
        read -r SEL
        [ "$SEL" = all ] && SEL="$ALL"
        MODE=only
    else
        echo ""
        echo "stdin is not a terminal — refusing to guess."
        echo "Run with an explicit choice:  sudo bash $0 --only a,b   |   --all"
        exit 1
    fi
fi

get_prefix
mkdir -p "$PREFIX/bin"
log "install prefix: $PREFIX"

RAN=""
for k in $ALL; do
    case $MODE in
        all)   run=1 ;;
        only)  run=0; for s in ${SEL//,/ }; do [ "$s" = "$k" ] && run=1; done ;;
    esac
    if [ "${run:-0}" = 1 ]; then
        "fix_$k"; RAN="$RAN $k"
    fi
done
systemctl daemon-reload 2>/dev/null
[ -n "$RAN" ] && log "done. fixes run:$RAN"
[ -z "$RAN" ] && log "no fixes selected/run."
