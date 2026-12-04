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
a  Dock Bluetooth audio (a2dp-source)
b  Waydroid fullscreen (1920x1200 @ 320dpi)
c  Kernel devnode/printk log-spam quieting
d  SSH server (key-only; sshd or dropbear)
e  adb without login (persist USB + TCP :5555)
```

```sh
sudo bash fix-tx605l.sh              # interactive menu — pick a..e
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
| **a** | Dock Bluetooth audio | The port loads `module-bluez5-discover` with `profile=a2dp_sink` (receive-only) → dock speakers can't be an output. Watcher reloads it with `profile=auto` + forces `a2dp-source`. Dock pogo pins are **charge-only** (no data/keyboard/OTG): [dock thread](https://forums.ubports.com/post/66624), [BT peripherals list](https://forums.ubports.com/post/66879) |
| **b** | Waydroid fullscreen | Android display defaults to a small strip; `waydroid shell wm size 1920x1200 && wm density 320`. X605 Waydroid/Focal thread: [forums.ubports.com/post/70767](https://forums.ubports.com/post/70767), [Waydroid wiki](https://gitlab.com/waydroid/waydroid/-/wikis/home) |
| **c** | Kernel log spam | binder/devnode `perm_denied` audit flood (~1000/s) from the halium container; quiet console via `kernel.printk`. Kernel sysctl docs: [kernel.org](https://www.kernel.org/doc/Documentation/sysctl/kernel.txt) |
| **d** | SSH, key-only | No `sshd` in image; read-only rootfs blocks apt. Deploys **dropbear** (ARM64: Debian build + bundled libs; x86_64: musl-static): [dropbear](https://matt.ucc.asn.au/dropbear/), [Debian pkg](https://packages.debian.org/bullseye/dropbear-bin) |
| **e** | adb, no login needed | adbd enabled **persistently** via Android properties (`persist.sys.usb.config`, `persist.adb.tcp.port=5555`): starts at boot, works with locked screen; over Wi‑Fi `adb connect <ip>:5555` — no Windows drivers: [adb docs](https://developer.android.com/tools/adb) |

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
pactl list sinks short                        # a: bluez_sink.* a2dp-source & default
journalctl -t tx605l-dock-audio -n 20
waydroid shell wm size                        # b: 1920x1200
dmesg | tail                                  # c: perm_denied spam gone
systemctl status tx605l-ssh                   # d: active on :22
```

## Uninstall

```sh
sudo rm -f /etc/systemd/system/tx605l-*.service /run/systemd/system/tx605l-*.service \
           /home/phablet/.config/autostart/tx605l-*.desktop
sudo rm -rf /home/phablet/.local/share/tx605l
pkill -u phablet -f 'dock-audio-watch.sh|waydroid-fullscreen.sh'
sudo systemctl daemon-reload
```
