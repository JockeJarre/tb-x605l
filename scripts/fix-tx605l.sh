#!/bin/bash
# fix-tx605l.sh v20 — selectable, idempotent fixes for the Lenovo Tab M10
# (TB-X605L/F) running Ubuntu Touch (halium port).
#
# Usage:
#   sudo bash fix-tx605l.sh              # interactive menu (pick fixes)
#   sudo bash fix-tx605l.sh --all        # run every fix
#   sudo bash fix-tx605l.sh --only a,c   # run selected fixes
#   sudo bash fix-tx605l.sh --list
#
# Fixes (each independent, all idempotent; details/sources: README.md):
#  a) Dock Bluetooth audio: the dock has TWO bluetooth identities and only
#     the second one is audio (Audio Sink 110b); pairing the FastPair/vendor
#     one gives "Connected" with no audio at all. Pairing the audio identity
#     makes bluez5 create bluez_sink.<mac>.a2dp_sink, which is the output.
#     Watcher keeps it the default sink. NEVER unload module-bluez5-discover:
#     that aborts pulseaudio on this image (bluez5-util.c:2861).
#     Refs: https://forums.ubports.com/post/66624 (dock),
#           https://forums.ubports.com/post/66879 (BT peripherals),
#           https://wiki.postmarketos.org/wiki/Lenovo_Smart_Tab_M10_FHD_Plus_(lenovo-x606x)
#  b) Waydroid opens as a narrow strip on one side of the 1920x1200 panel. The
#     Android display is already correct (1920x1161 @ 240dpi, fullscreen, no wm
#     override) — Lomiri sizes the app window from its .desktop file, and an app
#     with no X-Lomiri-Touch/X-Ubuntu-Touch key is treated as unadapted and given
#     the narrow phone-aspect window. Marking it a touch app, and allowing
#     landscape, fills the screen and also restores the drawer icon. Waydroid
#     generates one entry per installed app (measured: 12, none with a touch key),
#     so ALL of them are patched, and a .path unit re-applies the keys when
#     waydroid rewrites the directory on an app-list sync.
#     Refs: https://gitlab.com/ubports/development/core/lomiri-app-launch
#           https://gitlab.com/waydroid/waydroid/-/wikis/home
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
#  f) herdr-core: the small server behind the herdr app / `hc` CLI that keeps
#     terminals and coding agents alive after you disconnect, reachable from
#     another machine over ssh. Measured here: the official linux-aarch64 build
#     is a static non-PIE ELF and runs fine on this 3.18 kernel; the core costs
#     ~3 MB RSS. It daemonises under `systemd --user`, so what ends it at last
#     logout is user@<uid>.service stopping => it needs loginctl enable-linger,
#     and /var/lib/systemd is a persistent bind mount on this image, so the
#     linger file survives reboots.
#     Ref: https://herdr.dev/core, https://github.com/herdrdev/herdr-core
#  g) Apps from an 'apps.txt' list, the way requirements.txt works for pip:
#     put one OpenStore package id per line (comments with #) next to this
#     script and it installs whatever is missing. There is no OpenStore CLI on
#     this image and no pkcon, so this talks to the same public API the store
#     app uses (https://open-store.io/api/v4), verifies each download against
#     the API's sha512, and installs with 'click install --all-users
#     --allow-unauthenticated' as root. Measured: a 24.04 device resolves to
#     the 'focal' channel with arch arm64 (or 'all'); /opt/click.ubuntu.com is
#     a persistent bind mount, so installs survive reboots.
#     Ref: https://open-store.io, /usr/lib/python3/dist-packages/click_package
#  h) Mask console-setup.service. On every Ubuntu Touch device the rootfs is
#     mounted read-only, so setupcon cannot cache its keymap and the unit exits
#     1 on EVERY boot:
#         setupcon: /etc/console-setup is not writable. No files will be saved.
#         /usr/bin/setupcon: 1024: cannot create
#             /etc/console-setup/cached_UTF-8_del.kmap.gz: Read-only file system
#     Measured here: it is the ONLY failed unit on the image, which makes
#     `systemctl --failed` useless as a health check. Nothing depends on it
#     except multi-user.target (nothing Requires= it), and a touch device with
#     no physical console does not use a console keymap, so masking is safe and
#     reversible with `systemctl unmask console-setup.service`. The mask symlink
#     lands in /etc/systemd/system, a persistent bind mount, so it sticks.
#  i) Passwordless sudo, temporary. This image's sudo demands a password from a
#     real tty (`sudo -n true` fails), so scripted root work stops dead. /etc is
#     the read-only rootfs, so you cannot write into /etc/sudoers.d at all
#     ("Read-only file system"); a bind mount changes the mount table, not the
#     filesystem, so it works on a read-only /etc. It is deliberately NOT
#     persistent: /etc/sudoers.d is not one of this image's persistent bind
#     mounts, so the rule is simply gone after a reboot. Measured on device: the
#     source dir and the file must both be root:root, or sudo rejects the
#     directory ("is owned by uid 32011, should be 0"), and the file name must
#     contain no dot - sudo silently ignores sudoers.d entries with '.' or '~'.
#     Undo: sudo umount /etc/sudoers.d
#  j) Bluetooth HID (mouse/keyboard) without pairing. bluez 5.72's input
#     profile defaults to ClassicBondedOnly=true and rejects every HID
#     connection from a device it has not bonded: measured here, a ThinkPad
#     BT mouse got "Rejected connection from !bonded device"
#     (profiles/input/device.c hidp_add_connection) and never became a
#     pointer. The gate is configurable in [General] ClassicBondedOnly of
#     /etc/bluetooth/input.conf, but that directory is read-only here and
#     is NOT one of the persistent bind mounts, so the file cannot just be
#     edited. A oneshot unit bind-mounts a generated input.conf over it,
#     ordered Before=bluetooth.service so bluetoothd reads it at startup.
#     The file lives in /userdata (writable, persistent).
#     Ref: https://github.com/bluez/bluez/blob/5.72/profiles/input/device.c
#          https://github.com/bluez/bluez/blob/5.72/profiles/input/manager.c
#  k) Bluetooth pairing reset helper. lomiri-system-settings registers its
#     pairing agent with bluez at startup; when a previous Settings instance
#     left a stale registration, bluez answers "Already Exists" and Settings
#     logs "Failed to register our agent with BlueZ". Without a working agent
#     bluez has nowhere to ask for a pairing code, so every pairing attempt
#     fails ("Authentication Failed" / "Page Timeout") even though the device
#     is in pairing mode. Measured 2026-12-08: a ThinkPad mouse could not be
#     (re)paired for this reason. This fix installs a root-run helper,
#     tx605l-bt-reset (in $PREFIX/bin), that restarts bluetooth.service,
#     which drops ALL agent registrations (measured: the "Already Exists"
#     error disappears after the restart). Run it whenever a device refuses
#     to pair, then re-open Settings > Bluetooth. It does not change any
#     persistent state. NOTE: restarting bluetooth briefly drops connected
#     BT devices (dock audio, paired mouse/keyboard); they reconnect on
#     their own. Do not relaunch Settings from this helper: a root-launched
#     GUI app has no display/session and is useless.
#
# Known but deliberately NOT applied (decided 2026-12-05):
#   - Wi-Fi powersave is ON (`iw dev wlan0 get power_save`). Turning it off
#     removes latency jitter, which matters when using the tablet as an ssh
#     terminal host, but costs battery. NetworkManager owns wlan0 and
#     /etc/NetworkManager/conf.d is on the read-only rootfs, so a global drop-in
#     would not survive a reboot; only a per-connection change would, via
#     /etc/NetworkManager/system-connections (a persistent bind mount):
#         sudo nmcli connection modify "<ssid>" 802-11-wireless.powersave 2
#     (2 = disable, 3 = enable). Left to the reader: it is a battery/responsiveness
#     tradeoff, not an unambiguous bug fix.
#   - pam_lastlog.so is referenced by /etc/pam.d/login but absent, and
#     pam_fscrypt/pam_group log failures on every login. All are `optional`
#     modules (harmless), and /etc/pam.d is NOT a persistent mount here, so any
#     edit would be lost at reboot and would mean touching security-sensitive
#     files on every boot. Not worth it.
#   - The RTC reads 1970 at boot (hctosys=1, never set) and `hwclock` is not
#     installed, so there is no clean way to set it; NTP corrects the clock
#     shortly after boot anyway.
#
# Persistence model (measured on device, 2026-12-04):
#   - the rootfs and most of /etc are volatile, BUT /etc/systemd/system is a
#     persistent bind mount (userdata:/system-data/etc/systemd/system), and a
#     unit that is 'systemctl enable'd there starts at boot (tx605l-ssh came up
#     17 s after a reboot). Units are therefore the only dependable mechanism.
#   - ~/.config/autostart is NOT honoured by this image's Lomiri session: two
#     boots produced zero journal lines from the .desktop entries we installed,
#     while every watcher/session start we saw came from a manual sudo run.
#     The .desktop files are still written (harmless, useful on other sessions)
#     but the systemd unit is what actually persists.
#   - logind kills a session's children at logout (SIGTERM), so anything started
#     by hand from an SSH/sudo session dies when that session ends.
#   - binaries/config live under ~phablet/.local/share/tx605l (persistent).
set -u
PREFIX=${PREFIX:-}
PHABLET_USER=${PHABLET_USER:-phablet}
PHABLET_HOME=${PHABLET_HOME:-}
PHABLET_UID=${PHABLET_UID:-$(id -u "$PHABLET_USER" 2>/dev/null || echo 32011)}
# fix g: requirements.txt-style list of OpenStore click packages to install.
# Searched in this order: $APPS_FILE, <dir of this script>/apps.txt,
# ~/.config/tx605l/apps.txt, <install prefix>/apps.txt.
APPS_FILE=${APPS_FILE:-}
REL=https://github.com/JockeJarre/tb-x605l/releases/latest/download
log() { echo "[tx605l-fix] $*"; }
die() { log "ERROR: $*"; exit 1; }
DESC_a="Dock Bluetooth audio (pair audio identity, route to a2dp_sink)"
DESC_b="Waydroid fullscreen (mark every Waydroid .desktop a Lomiri touch app)"
DESC_c="Kernel devnode/printk log-spam quieting"
DESC_d="SSH server (key-only; :22 unit + rootless :2222 unit)"
DESC_e="adb without login (persist USB + TCP :5555)"
DESC_f="herdr-core (persistent terminals/agents, reachable over ssh)"
DESC_g="Apps from an apps.txt list (OpenStore click packages)"
DESC_h="Mask console-setup.service (fails every boot on a read-only rootfs)"
DESC_i="Passwordless sudo, temporary (bind mount; gone at reboot)"
DESC_j="Bluetooth HID mouse/keyboard without pairing (ClassicBondedOnly=false)"
DESC_k="Bluetooth pairing reset helper (tx605l-bt-reset; fixes stale pairing agent)"

MODE=ask; SEL=""
while [ $# -gt 0 ]; do
    case $1 in
        --list)  for k in a b c d e f g h i j k; do eval echo " $k  \${DESC_$k}"; done; exit 0 ;;
        --all)   MODE=all ;;
        --only)  MODE=only; SEL=${2:-}; shift ;;
        -h|--help) sed -n '/^# fix-tx605l/,/^set -u/p' "$0"; exit 0 ;;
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
    # 'enable' is what makes the unit come back after a reboot: on this image
    # /etc/systemd/system is a persistent bind mount (userdata:/system-data/etc/…),
    # so the unit FILE survives, but without the wants symlink it starts disabled.
    systemctl daemon-reload >/dev/null 2>&1
    systemctl enable "$name" >/dev/null 2>&1 \
        || log "  NOTE: 'systemctl enable $name' failed -> unit won't start at boot"
    return 0
}

# ---------------------------------------------------------------- fix a ----
# Two facts measured on device:
#   - The dock exposes TWO bluetooth identities: a services one (FastPair /
#     vendor UUIDs, resolvable private address) and the A2DP sink. Pairing the
#     services identity gives "Connected: yes" with NO audio; only the second
#     one has Audio Sink (110b). bluez drops it from the device list as soon
#     as discovery stops, so discovery must stay on while pairing -> use
#     dock-audio-pair.sh (installed by this fix).
#   - Unloading module-bluez5-discover ABORTS pulseaudio on this image
#     (bluez5-util.c:2861 assertion, "A handler is already registered for
#     /MediaEndpoint"). So never reload it: only set the card profile and the
#     default sink.
fix_a() {
    cat > "$PREFIX/bin/dock-audio-watch.sh" <<'SCRIPT'
#!/bin/sh
# TX605L: keep dock/headset BT audio routed. Continuous (5s), single instance.
# Never unloads bluez modules: that aborts pulseaudio on this image.
# The dock's card offers only a2dp_sink (+ handsfree); a2dp-source does NOT
# exist for it, so the profile is taken from the card's own list, verbatim.
export XDG_RUNTIME_DIR=/run/user/$(id -u phablet)
export PULSE_SERVER=unix:$XDG_RUNTIME_DIR/pulse/native
LOGTAG=tx605l-dock-audio
# Single instance. /bin/sh here is DASH, which has no "exec N>" fd redirection
# (that killed the watcher silently at line 9), so guard with a pidfile.
PIDF=/tmp/tx605l-dock-audio.pid
[ -f "$PIDF" ] && kill -0 "$(cat "$PIDF" 2>/dev/null)" 2>/dev/null && exit 0
echo $$ > "$PIDF"
logger -t $LOGTAG "watcher started"
while :; do
    if pactl info >/dev/null 2>&1; then
        sink=$(pactl list sinks short 2>/dev/null | awk '/bluez/ {print $2; exit}')
        card=$(pactl list cards short 2>/dev/null | awk '/bluez_card/ {print $2; exit}')
        def=$(pactl get-default-sink 2>/dev/null)
        if [ -n "$sink" ]; then
            [ "$def" != "$sink" ] && pactl set-default-sink "$sink" 2>/dev/null \
                && logger -t $LOGTAG "default sink -> $sink"
        elif [ -n "$card" ]; then
            prof=$(pactl list cards 2>/dev/null | sed -n "/Name: $card/,/^$/p" \
                   | awk '/Name: a2dp/ {print $NF; exit}')
            [ -n "$prof" ] && pactl set-card-profile "$card" "$prof" 2>/dev/null \
                && logger -t $LOGTAG "card $card -> profile $prof"
        else
            # NB: must NOT reuse $sink here. The reconnect test below keys off
            # "[ -z $sink ]" meaning "no bluez sink to route to"; overwriting it
            # with the built-in output makes that test always false and the
            # reconnect becomes dead code (seen after a reboot: the dock stayed
            # disconnected and the watcher never logged an attempt).
            alt=$(pactl list sinks short 2>/dev/null | awk '/primary_output|alsa/ {print $2; exit}')
            [ -n "$alt" ] && [ "$def" != "$alt" ] \
                && pactl set-default-sink "$alt" 2>/dev/null \
                && logger -t $LOGTAG "default sink -> $alt (built-in)"
        fi
        # Nothing to route to? The dock may have power-cycled or gone out of
        # range: reconnect a paired device that advertises Audio Sink (110b).
        if [ -z "$sink" ]; then
            for mac in $(bluetoothctl devices Paired 2>/dev/null | awk '{print $2}'); do
                info=$(bluetoothctl info "$mac" 2>/dev/null)
                echo "$info" | grep -q 'Connected: yes' && continue
                echo "$info" | grep -qi '110b' || continue
                logger -t $LOGTAG "reconnecting audio device $mac"
                timeout 30 bluetoothctl connect "$mac" >/dev/null 2>&1
            done
        fi
    fi
    sleep 5
done
SCRIPT
    chmod 0755 "$PREFIX/bin/dock-audio-watch.sh"

    # Dock pairing helper: pairs the dock's A2DP identity (the one advertising
    # Audio Sink 110b), keeping discovery on during pairing.
    cat > "$PREFIX/bin/dock-audio-pair.sh" <<'SCRIPT'
#!/bin/sh
# TX605L: pair the dock's BLUETOOTH AUDIO identity.
# The dock shows up twice; the FastPair/vendor one has no audio at all.
export XDG_RUNTIME_DIR=/run/user/$(id -u phablet)
export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus
LOGTAG=tx605l-dock-audio
PATTERN=${DOCK_PATTERN:-Lenovo Smart Dock}
logger -t $LOGTAG "pairing: scanning for '$PATTERN' (put the dock in pairing mode)"
bluetoothctl --timeout 60 scan on >/dev/null 2>&1 &
SCANPID=$!
sleep 8
for mac in $(bluetoothctl devices 2>/dev/null | grep -i "$PATTERN" | awk '{print $2}'); do
    bluetoothctl info "$mac" 2>/dev/null | grep -qi '0000110b' || {
        logger -t $LOGTAG "skip $mac (no Audio Sink UUID)"; continue; }
    logger -t $LOGTAG "pairing audio identity $mac"
    timeout 60 bluetoothctl pair "$mac" 2>/dev/null | grep -vi mgmt_socket | tail -3
    timeout 20 bluetoothctl trust "$mac" 2>/dev/null | grep -vi mgmt_socket | tail -1
    timeout 60 bluetoothctl connect "$mac" 2>/dev/null | grep -vi mgmt_socket | tail -3
done
kill $SCANPID 2>/dev/null
logger -t $LOGTAG "pairing done; check: pactl list cards short"
SCRIPT
    chmod 0755 "$PREFIX/bin/dock-audio-pair.sh"

    ad=$(autostart_dir)
    cat > "$ad/tx605l-dock-audio.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=TX605L dock audio
Exec=/bin/sh -c 'sleep 20; $PREFIX/bin/dock-audio-watch.sh'
X-GNOME-Autostart-enabled=true
EOF
    chown "$PHABLET_USER:$PHABLET_USER" "$ad/tx605l-dock-audio.desktop" 2>/dev/null

    # The unit is the persistent mechanism (autostart is not honoured here).
    # Kill any watcher left over from an earlier version of this script first:
    # v8's watcher reloaded module-bluez5-discover, which aborts pulseaudio.
    pkill -f "$PREFIX/bin/dock-audio-watch.sh" 2>/dev/null
    mk_unit tx605l-dock-audio.service "[Unit]
Description=TX605L dock Bluetooth audio watcher
After=bluetooth.service

[Service]
Type=simple
User=$PHABLET_USER
Environment=XDG_RUNTIME_DIR=/run/user/$PHABLET_UID
Environment=DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$PHABLET_UID/bus
Environment=PULSE_SERVER=unix:/run/user/$PHABLET_UID/pulse/native
ExecStart=$PREFIX/bin/dock-audio-watch.sh
Restart=on-failure
RestartSec=15

[Install]
WantedBy=multi-user.target" && \
    systemctl restart tx605l-dock-audio.service 2>/dev/null || \
        setsid su -s /bin/sh "$PHABLET_USER" -c "$PREFIX/bin/dock-audio-watch.sh" >/dev/null 2>&1 &
    log "a) dock audio watcher installed (continuous). Pair the dock with:"
    log "     sudo -u phablet $PREFIX/bin/dock-audio-pair.sh   (dock in pairing mode)"
}

# ---------------------------------------------------------------- fix b ----
# Measured on device, tracing the whole display path, because the previous
# version of this fix was a no-op that reported success (see below):
#   - Android's display is ALREADY right. Via nsenter: `wm size` -> "Physical
#     size: 1920x1161" with NO "Override size" line, `wm density` -> "Physical
#     density: 240" (matching ro.sf.lcd_density=240 in waydroid.prop), and
#     `dumpsys window displays` -> init=1920x1161 240dpi,
#     mBounds=Rect(0, 0 - 1920, 1161), mWindowingMode=fullscreen, ROTATION_0,
#     with the focused app filling all of it. Panel is 1920x1200. So there is
#     nothing on the Android side to correct.
#   - The Wayland client is the session, not the container's composer
#     (`waydroid session start` has SDL_VIDEODRIVER=wayland +
#     WAYLAND_DISPLAY=wayland-0; the composer@2.1-service in the container has
#     no Wayland env at all). The session blits Android's framebuffer into an
#     xdg_toplevel.
#   - Lomiri (lomiri --mode=full-greeter on Mir, serving
#     /run/user/32011/wayland-0) sizes that window from the app's .desktop
#     file. An app that does NOT declare itself a touch app is treated as
#     unadapted and gets the narrow phone-aspect window, which on a 1920x1200
#     landscape panel is a strip pinned to one side. The distro's
#     Waydroid.desktop has no X-Lomiri-Touch/X-Ubuntu-Touch key at all, and
#     X-Lomiri-Supported-Orientations=portrait; on a landscape device.
#   - Confirmed on the tablet: adding X-Lomiri-Touch=true, X-Ubuntu-Touch=true
#     and portrait;landscape; to ~/.local/share/applications/Waydroid.desktop
#     and starting it with `lomiri-app-launch Waydroid` filled the screen, and
#     the drawer icon (also missing) came back. One missing key explained both
#     symptoms.
#
# Why the old geometry unit is removed rather than repaired: `waydroid shell`
# runs lxc-attach, and lxc-attach is refused on this kernel even as root
# ("same_ns: 529 Permission denied - Failed to open 4(ns/user)"), while waydroid
# still exits 0. So the loop's && chain succeeded and it logged "display set
# 1920x1200 @ 320dpi (was 'unknown')" every 30 s - about 2,880 false successes a
# day - while changing nothing. `nsenter --all --target <init pid> -- wm size`
# is the route that works; `adb` is not an option because ARP to the container
# (192.168.240.112) is unanswered on this image.
#
# The file lives under ~phablet, which is persistent, so no unit and no root
# loop is needed: Lomiri launches it from the drawer, and `waydroid
# show-full-ui` starts the session by itself.
fix_b() {
    local h=${PHABLET_HOME:-$(getent passwd "$PHABLET_USER" 2>/dev/null | cut -d: -f6)}
    local d="$h/.local/share/applications"
    local f="$d/Waydroid.desktop"
    if [ -z "$h" ] || [ ! -d "$h" ]; then
        log "  NOTE: no phablet home — fix b) skipped"; return 0
    fi
    mkdir -p "$d" || { log "  ! cannot create $d"; return 1; }

    # Keep the distro's entry the first time only; later runs rewrite our own.
    [ -f "$f" ] && [ ! -f "$f.tx605l-bak" ] && cp "$f" "$f.tx605l-bak" 2>/dev/null

    cat > "$f" <<'EOF'
[Desktop Entry]
Type=Application
Name=Waydroid
Exec=waydroid show-full-ui
Categories=X-WayDroid-App;
X-Purism-FormFactor=Workstation;Mobile;
X-Lomiri-Touch=true
X-Ubuntu-Touch=true
X-Lomiri-Supported-Orientations=portrait;landscape;
Icon=/usr/share/icons/hicolor/512x512/apps/waydroid.png
NoDisplay=false
EOF

    chown "$PHABLET_USER:$PHABLET_USER" "$f" "$f.tx605l-bak" 2>/dev/null

    # The same defect exists in EVERY entry waydroid generates for its installed
    # apps (measured: 12 of them, 0 with a touch-app key), so an app launched
    # from its own icon - e.g. one added via the waydroid helper - lands in the
    # phone-aspect strip even after Waydroid.desktop is fixed. Those files are
    # rewritten by waydroid's app-list sync whenever an app is added, so patching
    # once is not enough: a .path unit re-runs the patcher when the directory
    # changes. The patcher is a no-op on already-fixed files, so the re-trigger
    # it causes converges after one pass (no loop).
    cat > "$PREFIX/bin/waydroid-desktop-fix.sh" <<'SCRIPT'
#!/bin/sh
# Give every Waydroid .desktop entry the keys that make Lomiri hand it a
# full-device window. Without X-Lomiri-Touch/X-Ubuntu-Touch Lomiri treats the
# app as unadapted and uses the narrow phone-aspect window; a 1920x1200 panel
# then shows it as a strip pinned to one side.
#
# NB: insert inside [Desktop Entry] only. Each per-app file ends with a
# [Desktop Action ...] block (App Settings), which must NOT receive the keys.
D=${1:-/home/phablet/.local/share/applications}
LOGTAG=tx605l-waydroid-desktop
# This runs as root when called from the fixer, and as the session user from the
# .path unit. Rewriting a file as root leaves it root-owned, and waydroid's
# session (running as phablet) then cannot update its own icons - so restore the
# owner of the directory on every file we touch. As an unprivileged user the
# chown simply fails and the file is already owned correctly.
OWNER=$(stat -c '%u:%g' "$D" 2>/dev/null)
for f in "$D"/Waydroid.desktop "$D"/waydroid.*.desktop; do
    [ -f "$f" ] || continue
    grep -q '^X-Lomiri-Touch=true' "$f" && \
        grep -q '^X-Lomiri-Supported-Orientations=portrait;landscape;' "$f" && continue
    sed -i -e '/^X-Lomiri-Touch=/d' -e '/^X-Ubuntu-Touch=/d' \
           -e '/^X-Lomiri-Supported-Orientations=/d' "$f"
    awk 'NR==1 && /^\[Desktop Entry\]/ {
            print
            print "X-Lomiri-Touch=true"
            print "X-Ubuntu-Touch=true"
            print "X-Lomiri-Supported-Orientations=portrait;landscape;"
            next }
         { print }' "$f" > "$f.tx605l.tmp" && mv "$f.tx605l.tmp" "$f"
    [ -n "$OWNER" ] && chown "$OWNER" "$f" 2>/dev/null
    logger -t $LOGTAG "touch-app keys set: $(basename "$f")"
done
SCRIPT
    chmod 0755 "$PREFIX/bin/waydroid-desktop-fix.sh"

    mk_unit tx605l-waydroid-desktop.service "[Unit]
Description=TX605L: keep Waydroid .desktop entries marked as Lomiri touch apps

[Service]
Type=oneshot
User=$PHABLET_USER
Group=$PHABLET_USER
ExecStart=$PREFIX/bin/waydroid-desktop-fix.sh" && \
    mk_unit tx605l-waydroid-desktop.path "[Unit]
Description=TX605L: re-apply touch-app keys when waydroid syncs its app list

[Path]
PathModified=$h/.local/share/applications
Unit=tx605l-waydroid-desktop.service

[Install]
WantedBy=multi-user.target"

    # 'enable' alone does not start a .path unit in the CURRENT session (it only
    # arms it for the next boot), so start it now or it never watches.
    systemctl restart tx605l-waydroid-desktop.path >/dev/null 2>&1 \
        || log "  NOTE: tx605l-waydroid-desktop.path did not start -> newly installed apps keep the old window size until this fix is re-run"

    # Patch what is already on disk right now, so the fix takes effect without
    # waiting for the next app install.
    "$PREFIX/bin/waydroid-desktop-fix.sh" "$d" >/dev/null 2>&1

    # This fix runs as root, and rewriting a file as root leaves it root-owned.
    # waydroid's session runs as phablet and would then be unable to update its
    # own icons on the next app sync, so restore ownership here (the patcher
    # skips files that are already correct, so it cannot do this itself).
    chown "$PHABLET_USER:$PHABLET_USER" "$d/Waydroid.desktop" 2>/dev/null
    chown "$PHABLET_USER:$PHABLET_USER" "$d"/waydroid.*.desktop 2>/dev/null

    # Retire the geometry unit and its helpers. They are installed AND enabled
    # on any device that ran an earlier version of this script, and the unit
    # only ever produced false log lines, so removal is part of this fix.
    systemctl disable --now tx605l-waydroid.service >/dev/null 2>&1
    rm -f /etc/systemd/system/tx605l-waydroid.service
    rm -f "$PREFIX/bin/waydroid-fullscreen.sh"
    rm -f "$PREFIX/bin/waydroid-session-start.sh"
    rm -f "$(autostart_dir)/tx605l-waydroid-fullscreen.desktop"

    log "b) Waydroid .desktop entries marked as Lomiri touch apps (window fills the panel)"
    log "     $(grep -l '^X-Lomiri-Touch=true' "$d"/*.desktop 2>/dev/null | wc -l) entries patched;"
    log "     tx605l-waydroid-desktop.path re-applies them when waydroid syncs its app list"
    log "     geometry unit retired; nothing polls"
    log "     launch: drawer, or  lomiri-app-launch Waydroid"
    log "     undo:   sudo systemctl disable --now tx605l-waydroid-desktop.path"
    log "             mv $f.tx605l-bak $f"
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
        # mk_unit (not a bare cat) so the unit is ENABLED: /etc/systemd/system
        # is persistent here, but a unit file without a wants symlink boots
        # disabled, which is why printk was back to 6 6 1 7 after a reboot.
        mk_unit tx605l-devnode.service "$(cat <<'EOF'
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
)"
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

    # Rootless sshd on :2222: a second, independent login path that survives
    # the volatile /etc unit and does not need root at boot. It runs as its own
    # system unit (User=phablet) because ~/.config/autostart is ignored by this
    # Lomiri session and logind kills session children at logout.
    # Keys go under $HOME: $PREFIX is root-owned when installed with sudo.
    cat > "$PREFIX/bin/sshd-user.sh" <<EOSCRIPT
#!/bin/sh
# Key-only sshd on :2222 as the session user. "--fg" = run attached (for the
# systemd unit); without it, daemonise (manual start).
KDIR="\$HOME/.ssh/tx605l-hostkeys"
CFG=/tmp/tx605l-sshd-user.conf
LOGTAG=tx605l-ssh
[ -f "\$KDIR/host_ed25519" ] || { mkdir -p "\$KDIR"; chmod 700 "\$KDIR"; ssh-keygen -q -t ed25519 -N '' -f "\$KDIR/host_ed25519"; }
grep -q . "\$HOME/.ssh/authorized_keys" 2>/dev/null || { logger -t \$LOGTAG "authorized_keys empty, not starting :2222"; exit 0; }
if [ "\$1" != "--fg" ]; then pgrep -f 'sshd-user.conf' >/dev/null && exit 0; fi
cat > "\$CFG" <<ECONF
Port 2222
ListenAddress 0.0.0.0
HostKey \$KDIR/host_ed25519
PermitRootLogin no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
PasswordAuthentication no
UsePAM no
X11Forwarding no
PrintMotd no
PidFile /tmp/tx605l-sshd-user.pid
ECONF
if [ "\$1" = "--fg" ]; then exec /usr/sbin/sshd -D -f "\$CFG" -E /tmp/tx605l-sshd-user.log; fi
/usr/sbin/sshd -f "\$CFG" -E /tmp/tx605l-sshd-user.log \\
    && logger -t \$LOGTAG "rootless sshd on :2222" \\
    || logger -t \$LOGTAG "rootless sshd FAILED: \$(tail -2 /tmp/tx605l-sshd-user.log 2>/dev/null)"
EOSCRIPT
    chmod 0755 "$PREFIX/bin/sshd-user.sh"
    ad=$(autostart_dir)
    cat > "$ad/tx605l-ssh-user.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=TX605L ssh (rootless :2222)
Exec=/bin/sh -c 'sleep 25; $PREFIX/bin/sshd-user.sh'
X-GNOME-Autostart-enabled=true
EOF
    chown "$PHABLET_USER:$PHABLET_USER" "$ad/tx605l-ssh-user.desktop" 2>/dev/null
    mk_unit tx605l-ssh-user.service "[Unit]
Description=TX605L rootless sshd on :2222
After=network.target

[Service]
Type=simple
User=$PHABLET_USER
ExecStart=$PREFIX/bin/sshd-user.sh --fg
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target" && \
    systemctl restart tx605l-ssh-user.service 2>/dev/null || \
        setsid su -s /bin/sh "$PHABLET_USER" -c "$PREFIX/bin/sshd-user.sh" >/dev/null 2>&1 &

    if [ -n "${SSH_KIND:-}" ]; then
        systemctl daemon-reload 2>/dev/null
        if systemctl restart tx605l-ssh.service 2>/dev/null && \
           systemctl is-active --quiet tx605l-ssh.service 2>/dev/null; then
            log "d) ssh server ($SSH_KIND) running on port 22"
        else
            log "d) ssh unit installed ($SSH_KIND) — re-run script after reboot/update"
        fi
    log "d) ssh: :22 unit (enabled for boot) + rootless :2222 autostart. After a reboot use:"
    log "     ssh -p 2222 $PHABLET_USER@<tablet-ip>   (no root, no systemd needed)"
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

# ---------------------------------------------------------------- fix f ----
# herdr-core (https://herdr.dev/core): a server that keeps terminals and coding
# agents running after you disconnect; the herdr app (or `hc` on any other
# machine) reaches it over ssh. Nothing here is a "tablet fix" in the driver
# sense — it is the one piece of tooling worth installing on the device, and
# the only thing it needs from the system is linger (see the header note).
HC_REL=https://releases.herdr.dev/core
fix_f() {
    local arch; arch=$(uname -m)
    case $arch in
        aarch64|arm64) arch=aarch64 ;;
        x86_64|amd64)  arch=x86_64 ;;
        *) log "  NOTE: no herdr-core build for $arch — fix f) skipped"; return ;;
    esac

    local h=${PHABLET_HOME:-$(getent passwd "$PHABLET_USER" 2>/dev/null | cut -d: -f6)}
    [ -n "$h" ] || { log "  NOTE: no home for '$PHABLET_USER' — fix f) skipped"; return; }
    # herdr looks for hc in ~/.local/bin, and $PREFIX is root-owned when this
    # script runs under sudo, so the binary belongs in the user's own home.
    local bin="$h/.local/bin/hc"

    # Version + checksum come from the official manifest, never hardcoded, so
    # this does not rot the way a pinned URL would.
    local man spec want url sum cur tmp got
    man=$(wget -qO- "$HC_REL/latest.json" 2>/dev/null) || man=""
    [ -n "$man" ] || { log "  NOTE: cannot reach $HC_REL/latest.json — fix f) skipped"; return; }
    spec=$(printf '%s' "$man" | python3 -c '
import json, sys
d = json.load(sys.stdin)
t = d.get("targets", {}).get("linux-" + sys.argv[1], {})
print(d.get("version", ""), t.get("url", ""), t.get("sha256", ""))
' "$arch" 2>/dev/null)
    want=${spec%% *}; spec=${spec#* }; url=${spec%% *}; sum=${spec##* }
    [ -n "$url" ] && [ -n "$sum" ] || { log "  NOTE: manifest lists no linux-$arch build — fix f) skipped"; return; }

    cur=""
    [ -x "$bin" ] && cur=$("$bin" --version 2>/dev/null | awk '{print $2}')
    if [ -n "$cur" ] && [ "$cur" = "$want" ]; then
        log "f) herdr-core $cur already installed ($bin)"
    else
        tmp=/tmp/hc-install.$$
        rm -rf "$tmp"; mkdir -p "$tmp"
        if ! wget -q -O "$tmp/hc.tar.gz" "$url"; then
            log "  NOTE: download from $url failed — fix f) skipped"; rm -rf "$tmp"; return
        fi
        got=$(sha256sum "$tmp/hc.tar.gz" | cut -d' ' -f1)
        if [ "$got" != "$sum" ]; then
            log "  ERROR: sha256 mismatch on $url — NOT installing (got $got)"
            rm -rf "$tmp"; return 1
        fi
        tar -xzf "$tmp/hc.tar.gz" -C "$tmp" || { log "  ERROR: extract failed"; rm -rf "$tmp"; return 1; }
        mkdir -p "$h/.local/bin" "$h/.local/share/herdr-core"
        install -o "$PHABLET_USER" -g "$PHABLET_USER" -m 0755 "$tmp/herdr-core" "$bin"
        # Apache-2.0 requires the notices to ship with the binary.
        install -o "$PHABLET_USER" -g "$PHABLET_USER" -m 0644 \
            "$tmp/LICENSE" "$tmp/THIRD-PARTY-NOTICES" "$h/.local/share/herdr-core/" 2>/dev/null
        rm -rf "$tmp"
        log "f) herdr-core $("$bin" --version 2>/dev/null | awk '{print $2}') installed -> $bin"
    fi

    # Linger. The core reparents to `systemd --user`; without linger that user
    # manager is stopped at last logout and takes every terminal with it.
    if command -v loginctl >/dev/null 2>&1; then
        if [ "$(loginctl show-user "$PHABLET_USER" -p Linger --value 2>/dev/null)" = yes ]; then
            log "   linger already enabled for $PHABLET_USER"
        elif loginctl enable-linger "$PHABLET_USER" >/dev/null 2>&1; then
            log "   loginctl enable-linger $PHABLET_USER (terminals survive logout)"
        else
            log "   NOTE: enable-linger failed — the core dies at last logout"
        fi
    fi

    # Bring it up now, detached: logind kills a session's children at logout.
    [ -x "$bin" ] && setsid su -s /bin/sh "$PHABLET_USER" -c \
        "XDG_RUNTIME_DIR=/run/user/$PHABLET_UID DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$PHABLET_UID/bus $bin server start" \
        >/dev/null 2>&1 &

    log "   from another machine:  hc machine add $PHABLET_USER@<tablet-ip> --name <name>"
    log "   from the herdr app:    add machine $PHABLET_USER@<tablet-ip>  (ssh, no account)"
    # Measured here: hc has NO mouse support. Its only mouse sequences are the
    # DISABLE forms (?1000l..?1005l) in its terminal-reset string; a pty capture
    # of its UI shows zero ?1000h, and `hc schema` has no mouse/click/tap field.
    # So finger taps can never reach a program run inside hc. Drive it with keys
    # (the terminal app maps a one-finger swipe to Up/Down keys) or from another
    # machine. For real clicks: a Bluetooth mouse (the terminal app forwards real
    # mouse events), or ssh from a client that turns touch into SGR mouse reports
    # (Termux on Android does: DECSET 1000/1002/1006).
    log "   touch note: hc has no mouse support - use keys, a BT mouse, or Termux (see docs)"
}

# ---------------------------------------------------------------- fix g ----
# Install OpenStore apps from a requirements.txt-style list.
#
# Why not the OpenStore app or pkcon: this image has no `openstore` CLI and no
# `pkcon` (packagekit is installed but only ships the apt backend, and its
# python bindings are absent), so neither is scriptable here. What IS here is
# the `click` tool plus python3, and the store's own public JSON API — which is
# exactly what the OpenStore app talks to. So: resolve -> download -> verify
# sha512 -> `click install`.
#
# The list format is deliberately boring (one package id per line, # comments),
# so anyone can supply one:
#
#     # apps.txt
#     wayfreezr.wilfridd
#     wireguard.sysadmin
#
# An optional ==version pin is honoured; without one the newest build for this
# device is used. Channel/arch are NOT pinned: a 24.04 device has no 'noble'
# channel in the store, and 'focal' + arm64 (or 'all') is what resolves for
# every app installed here, so that is the preference order.
OS_API=https://open-store.io/api/v4

apps_file() { # echo the first apps list we can find
    local c d
    [ -n "$APPS_FILE" ] && { [ -f "$APPS_FILE" ] && { echo "$APPS_FILE"; return 0; }; }
    d=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
    for c in "$d/apps.txt" \
             "${PHABLET_HOME:-}/.config/tx605l/apps.txt" \
             "$PREFIX/apps.txt"; do
        [ -n "$c" ] && [ -f "$c" ] && { echo "$c"; return 0; }
    done
    return 1
}

# Pick the best download for this device out of an app's channel/arch list.
os_pick() { # <id> -> "channel arch version url sha512" (empty if unresolvable)
    wget -qO- --timeout=30 "$OS_API/apps/$1/" 2>/dev/null | python3 -c '
import json, sys
arch = sys.argv[1]
chan = {"focal": 0, "xenial": 1}          # what a 24.04 UT device resolves to
try:
    d = json.load(sys.stdin)["data"]
except Exception:
    sys.exit(1)
ds = [r for r in (d.get("downloads") or []) if r.get("download_url")]
if not ds:
    sys.exit(1)
def ar(k):                                # exact arch wins, then arch-independent
    return 0 if k == arch else (1 if k == "all" else 2)
ds.sort(key=lambda r: (ar(r["architecture"]), chan.get(r["channel"], 9)))
b = ds[0]
print(b["channel"], b["architecture"], b["version"],
      b["download_url"], b.get("download_sha512") or "")
' "$(dpkg --print-architecture 2>/dev/null || echo arm64)"
}

fix_g() {
    local list
    if ! list=$(apps_file); then
        log "  NOTE: no apps.txt found (looked beside this script,"
        log "        ~/.config/tx605l/ and the install prefix) — fix g) skipped"
        return
    fi
    command -v click >/dev/null 2>&1 || { log "  NOTE: no 'click' tool — fix g) skipped"; return; }
    command -v python3 >/dev/null 2>&1 || { log "  NOTE: no python3 — fix g) skipped"; return; }

    local arch; arch=$(dpkg --print-architecture 2>/dev/null || echo arm64)
    log "g) apps from $list (arch $arch)"

    local tmp; tmp=$(mktemp -d) || { log "  ERROR: mktemp failed"; return 1; }
    local ok=0 skip=0 bad=0 line id want ch av ver url sum got cur err
    local -A have=()
    while read -r n v _; do [ -n "$n" ] && have["$n"]="$v"; done < <(click list 2>/dev/null)

    while IFS= read -r line || [ -n "$line" ]; do
        line=${line%$'\r'}
        line=${line%%'#'*}          # drop full-line and trailing comments
        line="${line#"${line%%[![:space:]]*}"}"      # trim left
        line="${line%"${line##*[![:space:]]}"}"      # trim right
        [ -n "$line" ] || continue

        # id@version — '@' pins; without it the newest build for this device wins
        id=${line%%@*}; want=""
        case "$line" in *@*) want=${line#*@} ;; esac
        [ -n "$id" ] || { log "  skip (unparsable): $line"; bad=$((bad+1)); continue; }

        # already installed at the wanted version? nothing to do.
        cur=${have[$id]:-}
        if [ -n "$cur" ] && { [ -z "$want" ] || [ "$cur" = "$want" ]; }; then
            log "  = $id $cur (already installed)"
            skip=$((skip+1)); continue
        fi

        read -r ch av ver url sum <<< "$(os_pick "$id")"
        if [ -z "${url:-}" ]; then
            log "  ! $id not resolvable on OpenStore (skip)"
            bad=$((bad+1)); continue
        fi
        if [ -n "$want" ] && [ "$ver" != "$want" ]; then
            log "  ! $id wants $want but the store offers $ver for $ch/$av (skip)"
            bad=$((bad+1)); continue
        fi

        if ! wget -q -O "$tmp/$id.click" --timeout=90 "$url"; then
            log "  ! $id download failed (skip)"; bad=$((bad+1)); continue
        fi
        # Verify against the API's own sha512 before anything touches the system.
        if [ -n "$sum" ]; then
            got=$(sha512sum "$tmp/$id.click" 2>/dev/null | cut -d' ' -f1)
            if [ "$got" != "$sum" ]; then
                log "  ! $id sha512 mismatch — NOT installing"
                rm -f "$tmp/$id.click"; bad=$((bad+1)); continue
            fi
        fi
        # OpenStore clicks are unsigned, hence --allow-unauthenticated.
        # Keep the error text: a missing framework otherwise shows up as a
        # bare "install failed" with no way to tell what went wrong.
        if err=$(click install --all-users --allow-unauthenticated "$tmp/$id.click" 2>&1); then
            log "  + $id $ver ($ch/$av) installed"
            have[$id]="$ver"
            ok=$((ok+1))
        else
            log "  ! $id install failed: $(printf '%s' "$err" | tail -1)"
            bad=$((bad+1))
        fi
        rm -f "$tmp/$id.click"
    done < "$list"

    rm -rf "$tmp"
    log "   apps: $ok installed, $skip already present, $bad skipped/failed"
    [ "$bad" -eq 0 ] || return 1
    return 0
}

# ---------------------------------------------------------------- fix h ----
# console-setup.service can never succeed on Ubuntu Touch: the rootfs is
# read-only, so setupcon cannot write /etc/console-setup/cached_*.kmap.gz and
# the unit exits 1 on every boot. Measured on this device it is the only failed
# unit present, which otherwise makes `systemctl --failed` meaningless.
#
# Safe to mask: `systemctl list-dependencies --reverse` shows nothing Requires
# it (only multi-user.target Wants it), and a touch device with no physical
# console does not use a console keymap. The mask is a symlink in
# /etc/systemd/system, which is a persistent bind mount here.
fix_h() {
    local unit=console-setup.service
    # Already masked? nothing to do.
    if [ -L "/etc/systemd/system/$unit" ] &&
       [ "$(readlink "/etc/systemd/system/$unit")" = /dev/null ]; then
        log "h) $unit already masked"
        return 0
    fi
    if ! command -v systemctl >/dev/null 2>&1; then
        log "  NOTE: no systemctl — fix h) skipped"; return 0
    fi
    # Masking is idempotent; do it directly rather than shipping a drop-in, so
    # the unit cannot be re-enabled by a package upgrade touching its Wants= line.
    if systemctl mask "$unit" >/dev/null 2>&1; then
        # Clear the recorded failure so `systemctl --failed` is clean now, not
        # only after the next reboot.
        systemctl reset-failed "$unit" >/dev/null 2>&1
        log "h) $unit masked (was failing every boot on the read-only rootfs)"
        log "   undo with:  sudo systemctl unmask $unit"
    else
        log "  ! could not mask $unit"
        return 1
    fi
}

# ---------------------------------------------------------------- fix i ----
# This image's sudo demands a password from a real tty: `sudo -n true` fails, so
# scripted root work (container shell access, sysctl, package installs) stops
# dead at the first privileged command.
#
# A bind mount is the only way in. /etc is the READ-ONLY rootfs on Ubuntu Touch,
# so creating the drop-in directly fails outright:
#     tee: /etc/sudoers.d/90-nopasswd: Read-only file system
# A bind mount changes the mount table, not the filesystem, so it works on a
# read-only /etc. Measured on device: the mounted directory AND the file inside
# it must both be root:root, because sudo checks who owns /etc/sudoers.d and
# rejects the bind-mounted owner:
#     sudo: /etc/sudoers.d is owned by uid 32011, should be 0
# The file name must contain no dot: sudo silently skips sudoers.d entries whose
# name includes '.' or '~', hence '90-nopasswd'.
#
# Temporary on purpose. /etc/sudoers.d is NOT one of this image's persistent
# bind mounts (only /etc/systemd/system, /etc/ssh, /etc/netplan, /etc/ufw,
# /etc/udev/rules.d and a few others are), so the mount does not survive a
# reboot and password sudo returns by itself. That is the point: a NOPASSWD rule
# should not silently outlive the debugging session that needed it.
fix_i() {
    # NB: separate `local` statements. `local src=x f="$src/y"` expands every
    # word BEFORE the builtin runs, so $src is unset at expansion time and
    # `set -u` aborts the whole script ("src: unbound variable").
    local src="$PREFIX/sudoers.d"
    local f="$src/90-nopasswd"
    local user=${SUDO_USER:-phablet}
    if grep -q " /etc/sudoers.d " /proc/mounts 2>/dev/null; then
        log "i) already active (sudoers.d is bind mounted)"
        log "   undo with:  sudo umount /etc/sudoers.d"
        return 0
    fi
    if ! command -v visudo >/dev/null 2>&1; then
        log "  NOTE: no visudo — fix i) skipped."
        log "       Not applying an unverified sudoers change: a bad sudoers"
        log "       file locks you out of root, and this device has no recovery"
        log "       path (no recovery console, read-only rootfs)."
        return 0
    fi
    mkdir -p "$src" || { log "  ! cannot create $src"; return 1; }
    echo "$user ALL=(ALL) NOPASSWD: ALL" > "$f" \
        || { log "  ! cannot write $f"; return 1; }
    chown root:root "$src" "$f" 2>/dev/null
    chmod 755 "$src"
    chmod 440 "$f"
    if ! mount --bind "$src" /etc/sudoers.d; then
        log "  ! mount --bind $src /etc/sudoers.d failed"
        return 1
    fi
    if ! visudo -c >/dev/null 2>&1; then
        # Roll back immediately: validating after mounting is the whole point of
        # doing this in a separate directory.
        umount /etc/sudoers.d 2>/dev/null
        log "  ! visudo -c rejected it — unmounted, sudo left unchanged"
        return 1
    fi
    log "i) $user: passwordless sudo ON (temporary: cleared by the next reboot)"
    log "   undo now:  sudo umount /etc/sudoers.d"
}

# ---------------------------------------------------------------- fix j ----
# bluez 5.72 ships ClassicBondedOnly=true (profiles/input/manager.c): the
# input profile REJECTS every HID connection from a device that is not
# bonded. Measured on this tablet with a ThinkPad Bluetooth Laser Mouse:
# pairing never completes on the virtual hci0 adapter, and bluez logs
#     Rejected connection from !bonded device /org/bluez/hci0/dev_F0_65_...
# (profiles/input/device.c hidp_add_connection), so no /dev/input event node
# is ever created and the pointer does not move. The same flag also blocks
# auto-reconnect for unbonded devices (device.c input_device_enter_reconnect_mode).
#
# The knob is [General] ClassicBondedOnly in /etc/bluetooth/input.conf, read
# once by bluetoothd at startup (not exposed over D-Bus). But /etc/bluetooth
# is on the read-only rootfs AND is not one of the persistent bind mounts, so
# editing it directly is impossible and would not survive a reboot anyway.
#
# Mechanism: write the file to /userdata/system-data/etc/bluetooth/input.conf
# (writable + persistent userdata mount) and bind-mount it over
# /etc/bluetooth/input.conf. A oneshot unit ordered Before=bluetooth.service
# installs the mount before bluetoothd reads it. A bluetooth.service drop-in
# would NOT work: the shipped unit sets ProtectSystem=strict, so a mount
# created inside its namespace is invisible to it. /etc/systemd/system is a
# persistent bind mount here (the same route as every other unit), so the
# unit survives reboots.
#
# Security note: ClassicBondedOnly=false lets HID devices connect without a
# bond/pairing. That is the whole point (mice that never pair), but it widens
# the attack surface to any HID device in range. Undo:
#     sudo systemctl disable --now tx605l-bt-mouse.service
#     sudo rm /etc/systemd/system/tx605l-bt-mouse.service
#     sudo rm -r /userdata/system-data/etc/bluetooth
fix_j() {
    local conf_dir=/userdata/system-data/etc/bluetooth
    local conf="$conf_dir/input.conf"
    local unit=/etc/systemd/system/tx605l-bt-mouse.service

    # already applied? the unit file is the source of truth.
    if [ -f "$unit" ] && grep -q "ClassicBondedOnly=false" "$conf" 2>/dev/null; then
        log "j) already active (tx605l-bt-mouse.service installed)"
        log "   undo with:  sudo systemctl disable --now tx605l-bt-mouse.service"
        return 0
    fi

    mkdir -p "$conf_dir" || { log "  ! cannot create $conf_dir"; return 1; }
    # Start from the shipped file when readable so any future bluez keys
    # keep their defaults; fall back to the minimal override.
    if [ -r /etc/bluetooth/input.conf ]; then
        cp /etc/bluetooth/input.conf "$conf" || { log "  ! cannot write $conf"; return 1; }
    else
        printf '# generated by fix-tx605l.sh (fix j)\n' > "$conf" || return 1
    fi
    printf 'ClassicBondedOnly=false\n' >> "$conf"
    # manager.c parses [General] keys case-insensitively via g_key_file; one
    # assignment is enough. Make sure it is inside the [General] section:
    if ! grep -q '^\[General\]' "$conf"; then
        sed -i '1i [General]' "$conf"
    fi

    cat > "$unit" <<'EOF'
[Unit]
Description=TX605L: allow Bluetooth HID (mouse/keyboard) before bonding
DefaultDependencies=no
Before=bluetooth.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'mount --bind /userdata/system-data/etc/bluetooth/input.conf /etc/bluetooth/input.conf'
ExecStop=/bin/sh -c 'umount /etc/bluetooth/input.conf'

[Install]
WantedBy=multi-user.target
EOF

    # /etc/systemd/system is a persistent bind mount on this image; if it is
    # not writable we have nowhere durable to put the unit.
    if ! [ -d /etc/systemd/system ] || ! [ -w /etc/systemd/system ]; then
        log "  ! /etc/systemd/system is not writable — cannot install the unit"
        return 1
    fi

    systemctl daemon-reload 2>/dev/null
    systemctl enable tx605l-bt-mouse.service >/dev/null 2>&1 \
        || log "  NOTE: 'systemctl enable' failed — unit will not start at boot"
    systemctl start tx605l-bt-mouse.service >/dev/null 2>&1 \
        || log "  NOTE: starting the unit failed; is $conf readable?"

    # apply now without waiting for a reboot: bluetoothd must re-read the file.
    if systemctl is-active bluetooth >/dev/null 2>&1; then
        systemctl restart bluetooth >/dev/null 2>&1 \
            || log "  NOTE: restart of bluetooth.service failed"
    fi
    log "j) Bluetooth HID: ClassicBondedOnly=false installed (survives reboot)"
    log "   security note: unbonded HID devices may now connect; undo with"
    log "     sudo systemctl disable --now tx605l-bt-mouse.service"
}

# ---------------------------------------------------------------- fix k ---
# Helper for a lomiri-system-settings/bluez quirk, not a persistent unit.
# When Settings starts it registers its pairing agent with bluez; if a
# previous Settings instance left a stale registration behind, bluez
# answers "Already Exists" and Settings logs:
#     Failed to register our agent with BlueZ: "Already Exists"
# Without a working agent bluez cannot ask for a pairing code, so every
# pairing attempt fails ("Authentication Failed"/"Page Timeout") even when
# the device is in pairing mode. Measured 2026-12-08: restarting
# bluetooth.service clears the stale registration (bluez drops ALL agent
# registrations when it exits) and pairing works again.
# Installed to $PREFIX/bin so it is persistent; run it by hand when a
# device refuses to pair. Nothing persistent is changed by running it.
# NOTE: the bluetooth restart briefly drops connected BT devices (dock
# audio, mouse, keyboard); they reconnect on their own.
fix_k() {
    get_prefix
    local bin="$PREFIX/bin/tx605l-bt-reset.sh"

    cat > "$bin" <<'EOF'
#!/bin/sh
# tx605l-bt-reset: recover Bluetooth pairing when lomiri-system-settings'
# pairing agent registration is stale (bluez: "Already Exists").
# Restarts bluetooth.service, which drops all agent registrations, so the
# next Settings instance can register its pairing agent cleanly.
# Run as root. Connected BT devices reconnect on their own.
set -u

echo "[tx605l-bt-reset] restarting bluetooth.service ..."
systemctl restart bluetooth.service 2>/dev/null \
    || { echo "[tx605l-bt-reset] ERROR: restart of bluetooth.service failed" >&2; exit 1; }

echo "[tx605l-bt-reset] done. Open System Settings > Bluetooth and retry pairing;"
echo "[tx605l-bt-reset] the PIN/passkey dialog should now appear."
echo "[tx605l-bt-reset] (connected BT devices may take ~20 s to reconnect)"
EOF

    chmod 755 "$bin"
    log "k) installed $bin"
    log "   run it whenever a Bluetooth device refuses to pair (stale agent:"
    log "   'Failed to register our agent with BlueZ: Already Exists')."
    log "   It restarts bluetooth only; nothing persistent is changed."
}

# ---------------------------------------------------------------- runner ---
ALL="a b c d e f g h i j k"

print_menu() {
    echo "Available fixes:"
    for k in a b c d e f g h i j k; do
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
