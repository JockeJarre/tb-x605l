# tb-x605l — Lenovo ThinkPad X1 Tablet (TX605L) on Ubuntu Touch

Small collection of idempotent fixes for my TX605L "tabless" running
Ubuntu Touch (Halium) + Waydroid.

## Fixer script

[`scripts/fix-tx605l.sh`](scripts/fix-tx605l.sh) is a **self-contained, idempotent**
installer — run it as often as you like, it always converges to the same state.
It is also published as a (secret) gist:

https://gist.github.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0

**Run on the tablet** (UT has no curl, use wget):

```sh
wget -qO- https://gist.githubusercontent.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0/raw/fix-tx605l.sh | sudo bash

# ...or fetch first, then run (recommended — you can inspect it):
wget -O fix-tx605l.sh https://gist.githubusercontent.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0/raw/fix-tx605l.sh
sudo bash fix-tx605l.sh

# panel geometry defaults to 2736x1824 @ density 320; override with:
sudo SCREEN_W=2736 SCREEN_H=1824 WM_DENSITY=320 bash fix-tx605l.sh
```

> **Note (v3):** Ubuntu Touch storage on this port: `/`, `/opt`, `/var/lib` are
> read-only; `/etc` is a tmpfs overlay (writable, **lost on reboot**);
> `/home/phablet` is persistent. So the **persistent** mechanism is
> `/home/phablet/.config/autostart` (both fixes run at login), while systemd
> units in every writable unit dir (`/etc`, `/run`) give instant effect for the
> current boot. Scripts live in the first writable of: `/opt/tx605l`,
> `/var/lib/tx605l`, `~phablet/.local/share/tx605l`.
> **Re-run the one-liner after every system-image update** (system updates
> reset the overlay).

## Install

**Option A — gist (single file):**

```sh
wget -O fix-tx605l.sh https://gist.githubusercontent.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0/raw/fix-tx605l.sh
sudo bash fix-tx605l.sh
```

**Option B — package (GitHub Release tarball):**

```sh
wget -O tx605l.tar.gz https://github.com/JockeJarre/tb-x605l/releases/latest/download/tx605l-fix.tar.gz
tar xzf tx605l.tar.gz
sudo bash tx605l-fix/fix-tx605l.sh
```

Panel geometry defaults to 2736x1824 @ density 320; override with:

```sh
sudo SCREEN_W=2736 SCREEN_H=1824 WM_DENSITY=320 bash fix-tx605l.sh
```

## SSH access (public-key only)

The installer starts an SSH server on **port 22**:
- the image's `sshd` if present, otherwise a bundled **static dropbear**
  (musl-linked, zero dependencies; `dropbear`/`dbclient`/`scp`/`dropbearkey`
  ship in `ssh-bin/` and are installed to `~phablet/.local/share/tx605l/ssh/bin`).

Setup:
1. On the tablet, add your PC's public key (on the PC: `cat ~/.ssh/id_ed25519.pub`):
   ```sh
   echo 'ssh-ed25519 AAAA... you@pc' >> ~/.ssh/authorized_keys
   ```
2. From the PC: `ssh phablet@<tablet-ip>` — keys persist forever (home partition).

> ⚠️ **NEVER run `passwd` on this tablet.** The lockscreen PIN is verified
> against `/etc/shadow`, which lives in the *volatile* `/etc` overlay. Changing
> the password desynchronises it from your PIN, and after a reboot the overlay
> resets → PIN rejected, numeric-only pad on unlock. Recovery via adb:
> `adb shell` → `sudo lxc-attach -n halium -- passwd phablet` (set it to your
> PIN) or leave the pad empty (image default = no password).

That is why SSH here is **key-only** — no password is ever involved.

## Issues fixed

### 1. Dock Bluetooth audio plays on the tablet speakers
When the official Lenovo USB dock is connected, its Bluetooth audio device
appears in PulseAudio but the default sink stays on the built-in speakers
(card profile is often left at `off`).

**Fix:** an autostart watcher (`/opt/tx605l/bin/dock-audio-watch.sh`, started
via `/etc/xdg/autostart/tx605l-dock-audio.desktop`) that:
- forces every `bluez_card.*` to the `a2dp-sink` profile,
- makes the bluez sink the default output while it exists,
- switches back to the built-in sink when the dock goes away.

### 2. Waydroid renders as a small strip on the left
Android's `wm size`/`wm density` are out of sync with the panel on this port.

**Fix:** a systemd unit (`tx605l-waydroid-fullscreen.service`) that runs
`waydroid shell wm size ${SCREEN_W}x${SCREEN_H}` and `wm density ${WM_DENSITY}`
as soon as the waydroid session is RUNNING (it retries every 5 s until then,
and after every boot — no manual step needed).

### 3. Kernel log flooded with `perm_denied ... devnode` (~1000/s)
The Halium binder allocator inside the waydroid container keeps trying to
chmod `/dev/binderfs/binder` and `/dev/ashmem`, which don't exist on the UT
host; the audit rate limiter floods dmesg.

**Fix:** `/etc/sysctl.d/99-tx605l-devnode.conf` + a oneshot that raises the
kernel `printk`/devnode audit burst, letting the container mknod its own
nodes, which stops the spam.

## Layout

| Path | Purpose |
|---|---|
| `scripts/fix-tx605l.sh` | self-contained idempotent installer (== the gist) |
| `sources/dock-audio-watch.sh` | readable source: PulseAudio dock watcher |
| `sources/waydroid-fullscreen.sh` | readable source: wm size/density fixer |
| `sources/99-tx605l-devnode.conf` | readable source: sysctl devnode fix |

On the device: scripts in `~phablet/.local/share/tx605l` (this port),
autostart entries `tx605l-dock-audio.desktop` +
`tx605l-waydroid-fullscreen.desktop` (persistent), systemd units
`tx605l-waydroid-fullscreen`, `tx605l-dock-audio`, `tx605l-kernel-tuning`
(all writable unit dirs). Kernel printk/devnode knobs are re-applied at
every boot the units cover; after that, re-run the installer.

## Verify

```sh
pactl list sinks short                       # bluez sink present & default?
journalctl -t tx605l-dock-audio -n 20        # watcher log
systemctl status tx605l-waydroid-fullscreen  # wm size/density applied?
dmesg | tail                                 # perm_denied spam gone?
```

## Uninstall

```sh
sudo systemctl disable --now tx605l-waydroid-fullscreen tx605l-dock-audio tx605l-kernel-tuning
sudo rm -f /etc/systemd/system/tx605l-*.service \
           /run/systemd/system/tx605l-*.service \
           /var/lib/systemd/system/tx605l-*.service \
           /home/phablet/.config/autostart/tx605l-*.desktop
sudo rm -rf /home/phablet/.local/share/tx605l /var/lib/tx605l /opt/tx605l
pkill -u phablet -f dock-audio-watch.sh
sudo systemctl daemon-reload
```
