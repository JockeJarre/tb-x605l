# tb-x605l — Lenovo Tab M10 (TB-X605L) on Ubuntu Touch

Selectable, idempotent fixes for the **Lenovo Tab M10 FHD (TB-X605L/F**, kernel
board name `tx605l`**)** running Ubuntu Touch (halium android9 community port)
+ Waydroid.

## The fixer script

[`scripts/fix-tx605l.sh`](scripts/fix-tx605l.sh) is one self-contained script
(also published as a secret gist):

https://gist.github.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0

**You pick which fixes to apply** — nothing runs unless you choose it:

```
a  Dock Bluetooth audio (pair audio identity, route to a2dp_sink)
b  Waydroid fullscreen (declare it a Lomiri touch app in .desktop)
c  Kernel devnode/printk log-spam quieting
d  SSH server (key-only; sshd or dropbear)
e  adb without login (persist USB + TCP :5555)
f  herdr-core (persistent terminals/agents, reachable over ssh)
g  Apps from an apps.txt list (OpenStore click packages)
h  Mask console-setup.service (fails every boot on a read-only rootfs)
i  Passwordless sudo, temporary (bind mount; gone at reboot)
```

```sh
sudo bash fix-tx605l.sh              # interactive menu — pick a..i
sudo bash fix-tx605l.sh --only a,b   # non-interactive selection
sudo bash fix-tx605l.sh --all
sudo bash fix-tx605l.sh --list
```

### Install on the tablet (UT has no curl — wget)

```sh
# Option A — gist one-liner:
wget -O fix-tx605l.sh https://gist.githubusercontent.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0/raw/fix-tx605l.sh
sudo bash fix-tx605l.sh

# Option B — package (recommended for SSH fix d, ships the arm64 binaries):
wget -O tx605l.tar.gz https://github.com/JockeJarre/tb-x605l/releases/latest/download/tx605l-fix.tar.gz
tar xzf tx605l.tar.gz
sudo bash tx605l-fix/scripts/fix-tx605l.sh
```

## The fixes and where they come from

| | Fix | Problem / source |
|---|---|---|
| **a** | Dock Bluetooth audio | The dock exposes **two** Bluetooth identities: a FastPair/vendor one (`6666`, `7777`, `fe04`, resolvable private address) that shows `Connected: yes` with **no audio at all**, and the **A2DP sink** (Audio Sink `110b`) which is the only one that matters. bluez drops the audio entry as soon as discovery stops, so discovery must stay on while pairing (`dock-audio-pair.sh`). Once paired, bluez5 creates `bluez_sink.<mac>.a2dp_sink` — that is the output. The card offers **no `a2dp-source` profile** (`set-card-profile … a2dp-source` → `No such entity`), and **unloading `module-bluez5-discover` aborts pulseaudio** on this image (`bluez5-util.c:2861`), so the watcher only sets the profile/default sink. Dock pogo pins are **charge-only**: [dock thread](https://forums.ubports.com/post/66624), [BT peripherals list](https://forums.ubports.com/post/66879), [postmarketOS Smart Tab M10 wiki (two BT devices, one A2DP/HSP sink)](https://wiki.postmarketos.org/wiki/Lenovo_Smart_Tab_M10_FHD_Plus_(lenovo-x606x)) |
| **b** | Waydroid fullscreen | Waydroid opens as a narrow strip pinned to one side of the 1920x1200 panel. **Android is not at fault** — via `nsenter`, `wm size` → `Physical size: 1920x1161` with **no `Override size` line**, `wm density` → 240 (matching `ro.sf.lcd_density=240`), and `dumpsys window displays` shows `mBounds=Rect(0, 0 - 1920, 1161)` with `mWindowingMode=fullscreen`. The Wayland client is the **session** (`SDL_VIDEODRIVER=wayland`), which blits Android's framebuffer into an `xdg_toplevel`; **Lomiri sizes that window from the app's `.desktop` file**, and an app with no `X-Lomiri-Touch`/`X-Ubuntu-Touch` key is treated as unadapted and given the narrow **phone-aspect** window. Adding those keys plus `X-Lomiri-Supported-Orientations=portrait;landscape;` filled the screen **and restored the vanished drawer icon** — one missing key, two unrelated-looking symptoms. The old root unit is **removed**, not repaired: `waydroid shell` drives `lxc-attach`, which is refused on this kernel even as root (`same_ns: Permission denied - Failed to open 4(ns/user)`) while waydroid still exits 0 — so it logged `display set 1920x1200 @ 320dpi (was 'unknown')` ~2,880×/day and changed nothing. `nsenter --all --target <init pid> -- wm size` is the route that works; `adb` is not, because ARP to `192.168.240.112` is unanswered on this image. [lomiri-app-launch](https://gitlab.com/ubports/development/core/lomiri-app-launch), [Waydroid wiki](https://gitlab.com/waydroid/waydroid/-/wikis/home) |
| **c** | Kernel log spam | binder/devnode `perm_denied` audit flood (~1000/s) from the halium container; quiet console via `kernel.printk`. Kernel sysctl docs: [kernel.org](https://www.kernel.org/doc/Documentation/sysctl/kernel.txt) |
| **d** | SSH, key-only | No `sshd` in image; read-only rootfs blocks apt. Deploys **dropbear** (ARM64: Debian build + bundled libs; x86_64: musl-static): [dropbear](https://matt.ucc.asn.au/dropbear/), [Debian pkg](https://packages.debian.org/bullseye/dropbear-bin) |
| **e** | adb, no login needed | adbd enabled **persistently** via Android properties (`persist.sys.usb.config`, `persist.adb.tcp.port=5555`): starts at boot, works with locked screen; over Wi‑Fi `adb connect <ip>:5555` — no Windows drivers: [adb docs](https://developer.android.com/tools/adb) |
| **f** | herdr-core | Installs [herdr-core](https://herdr.dev/core) — the small server behind the herdr app / `hc` CLI that keeps terminals and coding agents alive after you disconnect, reachable from another machine over ssh. The official `linux-aarch64` build is a **static non-PIE ELF** and runs fine on this 3.18 kernel; the core costs **~3 MB RSS**. Two things it needs from the system: the binary goes in `~/.local/bin/hc` (where herdr looks for it, and which is *not* on the non-interactive ssh PATH otherwise), and **`loginctl enable-linger`** — the core reparents to `systemd --user`, so without linger that user manager stops at last logout and takes every terminal with it. `/var/lib/systemd` is a persistent bind mount here, so the linger file survives reboots. Version + sha256 are read from the official manifest, never hardcoded. Verified end to end: `hc run --on <tablet> --bg`, `hc read`, `hc send`, `hc exec --on <tablet>` |
| **g** | Apps from `apps.txt` | A `requirements.txt`-style list of OpenStore packages the script installs/verifies. There is **no OpenStore CLI** on this image and **no `pkcon`** (packagekit is present but only ships the apt backend), so neither is scriptable — instead it talks to the store's own public JSON API (`https://open-store.io/api/v4`), the same one the OpenStore app uses: resolve → download → **verify sha512** → `click install --all-users --allow-unauthenticated`. Measured: a 24.04 device has **no `noble` channel** in the store; every app installed here resolves to **`focal`** with arch `arm64` (or `all`), and that selector reproduced all six installed versions exactly. `/opt/click.ubuntu.com` is a persistent bind mount, so installs survive reboots. Optional `id@version` pins; comments with `#`. Put your own `apps.txt` beside the script — **the gist ships no list** |
| **h** | Mask `console-setup.service` | Generic to **every** Ubuntu Touch device, not just this one: the rootfs is read-only, so `setupcon` cannot cache its keymap and the unit exits 1 on **every boot** (`cannot create /etc/console-setup/cached_UTF-8_del.kmap.gz: Read-only file system`). Measured here: it is the **only** failed unit on the image, which makes `systemctl --failed` useless as a health check. Nothing `Requires=` it (only `multi-user.target` wants it) and a touch device with no physical console does not use a console keymap, so masking is safe. Reversible with `systemctl unmask console-setup.service`; the mask symlink lives in `/etc/systemd/system`, a persistent bind mount |
| **i** | Passwordless sudo, temporary | This image's sudo demands a password from a real tty — `sudo -n true` fails — so scripted root work stops dead. `/etc` is the **read-only rootfs**, so writing `/etc/sudoers.d/90-nopasswd` directly fails (`Read-only file system`); a **bind mount** changes the mount table, not the filesystem, so it works. Measured: the mounted directory **and** the file inside it must both be `root:root`, because sudo checks the ownership of `/etc/sudoers.d` (`is owned by uid 32011, should be 0`), and the drop-in's name must contain **no dot** — sudo silently skips `sudoers.d` entries with `.` or `~`. **Temporary by design**: `/etc/sudoers.d` is not one of this image's persistent bind mounts, so a reboot clears it and password sudo returns. The script mounts first, **then** runs `visudo -c`, and unmounts if validation fails — so a bad sudoers file can never be left in place — and it refuses outright when `visudo` is missing. Undo: `sudo umount /etc/sudoers.d` |

## Other known X605L quirks (not fixable from the container — FYI)

- **Updating/flashing:** 24.04-2.x is installer-supported now (boot + camera
  fixes); on Windows 11 run the installer **as Administrator** (7zip extract
  error): [thread](https://forums.ubports.com/post/100115),
  [7zip error](https://forums.ubports.com/post/100711)
- **Boot loops after install** (some units): recovery → format data/cache →
  mount system → reboot, patiently:
  [thread](https://forums.ubports.com/post/96059)
- **Battery stuck at 100%** on older channels; RC/24.04 behaves better:
  [thread](https://forums.ubports.com/post/66628)
- **BT headsets >5.0** may lose *call* audio (incoming/outgoing):
  [peripherals list](https://forums.ubports.com/post/66879)
- adb over USB: works **without unlocking** the lockscreen (adbd on the host);
  on Windows you just need the ADB/WinUSB driver.
- **Getting into the Waydroid container from the host**: `waydroid shell` — and
  `lxc-attach` called directly — is **refused on this kernel even as root**
  (`same_ns: 529 Permission denied - Failed to open 4(ns/user)`), with **zero**
  AppArmor denials in `dmesg`/`journalctl -k` and **no** `lxc.id_map` in the
  container config, so it is not confinement and the container is in the init
  user namespace. `nsenter --all --target <init pid> -- <cmd>` **does work**; get
  the pid with `sudo lxc-info -P /var/lib/waydroid/lxc -n waydroid -p -H` (note
  `-H`, not `-h` — that `lxc-info` has no `-h`). The `adb` route is closed: ARP
  to the container (`192.168.240.112`) is unanswered even with a valid lease and
  `waydroid0`/`veth` both `UP`, so `adb connect` returns *No route to host*.
  `waydroid -w container start` is **not** hung — it is the container
  supervisor, and the parent of `lxc-start` and `waydroid-sensord`.
- **Battery:** airplane mode when the tablet is parked is the single biggest
  win reported for this model (~5 days per charge):
  [thread](https://forums.ubports.com/post/79806). Desktop mode drains faster
  because app lifecycle is not enforced there.
- **Forum search for other fixes (2026-12-05):** the *Lenovo Tab M10 X605F/L*
  category is almost entirely boot/flash war stories — boot loops, QDL/firehose
  flashing, the power-button ribbon cable, "no boot device" after updates. The
  detailed issue list (camera shows no image, hardware-access permission on
  first boot, ~5-minute shutdown, display staying black after sleep) belongs to
  the **X306F / focal-era** port, not to a 24.04.5 X605L. Nothing there maps to
  a scriptable fix beyond what is already in this script. The one runtime item
  worth having is **fix h** (`console-setup.service`), which is generic to every
  read-only-rootfs UT device. Two more notes from the same sweep: upgrading to
  **24.04-2.x is still broken for X605** (outdated device tarball — 24.04-1.x is
  the safe ceiling), and the **OpenStore app crashes on large downloads**, which
  independently justifies the scripted `apps.txt` route in **fix g**.
- **Wi‑Fi powersave is ON** (`iw dev wlan0 get power_save`) — *deliberately not
  applied.* Disabling it removes latency jitter, which matters when the tablet is
  an ssh terminal host, but costs battery, so it is a tradeoff rather than an
  unambiguous bug. NetworkManager owns `wlan0`, and `/etc/NetworkManager/conf.d`
  sits on the **read-only rootfs**, so a global drop-in would not survive a
  reboot; only a per-connection change would, via
  `/etc/NetworkManager/system-connections` (a persistent bind mount):
  `sudo nmcli connection modify "<ssid>" 802-11-wireless.powersave 2`
  (2 = disable, 3 = enable).
- **PAM noise, left alone:** `/etc/pam.d/login` references `pam_lastlog.so`,
  which is absent, and `pam_fscrypt`/`pam_group` log failures on every login.
  All are `optional` modules (harmless), `/etc/pam.d` is **not** a persistent
  mount here, and patching security-sensitive files on every boot is not worth
  it.
- **RTC reads 1970 at boot** (`hctosys=1`, never set) and `hwclock` is not
  installed, so there is no clean way to set it; NTP corrects the clock shortly
  after boot regardless.
- **Load average ~3.3 is not a problem.** The D-state tasks are `mdss_dsi_event`
  and `msm-core:sampli` kernel threads; iowait is negligible and nothing exceeds
  25% CPU. Worth knowing so you do not go chasing it.

## ⚠️ Lockscreen PIN / `passwd` warning (learned the hard way)

The lockscreen PIN is verified against `/etc/shadow`, which lives in the
*volatile* `/etc` overlay. Running `passwd` desynchronises the two; after a
reboot the overlay resets → **PIN rejected**. Recovery: leave the pad **empty**
(image default is no password) or
`adb shell` → `sudo lxc-attach -n halium -- passwd phablet` (set it to your
PIN). Fix **d** is deliberately **key-only** so a password is never involved
(keys live in `~phablet/.ssh/authorized_keys`, persistent).

## Persistence model

`/`, `/opt`, `/var/lib` are read-only; `/etc` is a tmpfs overlay (**lost on
reboot**); `/home/phablet` is persistent. So: scripts live in
`~phablet/.local/share/tx605l`, autostart `.desktop` files (persistent)
restore the systemd units after every reboot/update, and
`/var/lib/snapd/apparmor`-style paths are not used. **Re-run the script
(`--all`) after a system-image update.**

## Verify

```sh
pactl list cards short                        # a: bluez_card.<dock-mac> present
pactl list sinks short                        # a: bluez_sink.<dock-mac>.a2dp_sink
pactl get-default-sink                        # a: that bluez sink (dock connected)
journalctl -t tx605l-dock-audio -n 20         # a: watcher actions
grep X-Lomiri-Touch ~/.local/share/applications/Waydroid.desktop
                                              # b: present (this is what makes the window full-size)
lomiri-app-launch Waydroid                    # b: fills the panel, not a strip on one side
ls /etc/systemd/system/tx605l-waydroid.service
                                              # b: "No such file" — the geometry unit is retired
sudo lxc-info -P /var/lib/waydroid/lxc -n waydroid -p -H   # b: container init pid
sudo nsenter --all --target <pid> -- wm size  # b: "Physical size: 1920x1161", no Override line
grep " /etc/sudoers.d " /proc/mounts          # i: bind mount listed
sudo -n true                                  # i: exits 0 from a fresh session, no prompt
dmesg | tail                                  # c: perm_denied spam gone
systemctl status tx605l-ssh                   # d: active on :22
systemctl is-enabled tx605l-devnode           # c: enabled (else printk reverts at boot)
systemctl is-enabled tx605l-ssh-user          # d: enabled
loginctl show-user phablet -p Linger --value  # f: yes
~/.local/bin/hc server status                 # f: core up
hc machine ls                                 # f: from the PC, tablet listed + connected
hc exec --on <tablet-name> /bin/echo ok       # f: round trip
systemctl is-enabled console-setup.service    # h: masked
systemctl list-units --failed --no-pager      # h: no loaded units listed
```

## Uninstall

```sh
sudo rm -f /etc/systemd/system/tx605l-*.service /run/systemd/system/tx605l-*.service \
           /home/phablet/.config/autostart/tx605l-*.desktop
sudo rm -rf /home/phablet/.local/share/tx605l
pkill -u phablet -f 'dock-audio-watch.sh'
sudo systemctl daemon-reload
sudo systemctl unmask console-setup.service    # h: restore the stock unit
mv /home/phablet/.local/share/applications/Waydroid.desktop.tx605l-bak \
   /home/phablet/.local/share/applications/Waydroid.desktop
                                              # b: stock .desktop entry (window goes back to a strip)
sudo umount /etc/sudoers.d                     # i: end passwordless sudo immediately
rm -rf /home/phablet/.local/share/tx605l/sudoers.d   # i: and the source dir
```
