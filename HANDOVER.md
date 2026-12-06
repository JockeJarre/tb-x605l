# Handover — tb-x605l (Lenovo Tab M10 / TB-X605L, Ubuntu Touch)

**Gist (the script):** https://gist.github.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0
**Repo (binaries + docs):** https://github.com/JockeJarre/tb-x605l

```sh
wget -qO /tmp/fix.sh https://gist.githubusercontent.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0/raw/fix-tx605l.sh
sudo bash /tmp/fix.sh              # interactive menu, pick a..i
sudo bash /tmp/fix.sh --list       # list fixes, change nothing
sudo bash /tmp/fix.sh --only b,i   # non-interactive
```

**Published state (2026-12-06):** gist **v18**, sha256
`50246bfe8f8890db16a6d5edd333d6b2dd20f4e21b1a0f8c35e79457b509cabf` (single file, LF,
0 CR bytes). Repo `README.md` at `f8fa16cf`, repo `scripts/fix-tx605l.sh` at
`73ab12f3` — its blob hashes **identically to the gist**. The GitHub **release
asset is still v8** (`tx605l-fix.tar.gz`), which is the one stale artifact.

## Device facts (measured over SSH, 2026-12-04..06)

- **Ubuntu 24.04.5 LTS (noble)**, aarch64, kernel `3.18.120-lineage-ge217582c`,
  **Snapdragon 450 (SDM450)** — the older note here said SD625/msm8953, that was
  wrong. Panel **1920x1200**. Hostname `ubuntu-phablet`, user `phablet` uid **32011**.
- `/bin/sh` → **dash**. Anything with a `/bin/sh` shebang must be POSIX.
- SSH: `phablet@192.168.1.184` (DHCP, key-only; the IP can move).
- **No `strings`, no `pgrep`/`pkill` in every context, no `curl`, no sftp**
  (`subsystem request failed`). Transfer with `cat > file` over ssh + strip CRs.
- Waydroid 1.5.1, `Vendor type: HALIUM_9`, container IP `192.168.240.112`,
  Wayland display `wayland-0`.

## Persistence model — the single most important thing here

The rootfs (`/`) is **read-only**: `tee: /etc/…: Read-only file system`. So
persistence is **not** about `/etc`, it is about a fixed set of **bind mounts from
userdata**, plus **`systemctl enable`** (the wants symlink must live in the
persistent `/etc/systemd/system` too, or the unit boots disabled).

| Persistent (userdata bind mount) | **Not** persistent |
|---|---|
| `/etc/systemd/system`, `/etc/ssh`, `/etc/netplan`, `/etc/ufw`, `/etc/modules-load.d`, `/etc/udev/rules.d`, `/etc/NetworkManager/system-connections`, `/var/lib/systemd`, `/var/log`, `/opt/click.ubuntu.com`, `/home`, `/etc/writable` | `/etc` itself, `/etc/sudoers.d`, `/etc/sysctl.d`, `/etc/pam.d`, `/etc/console-setup`, `/etc/modprobe.d`, `/etc/NetworkManager/conf.d` |

`/etc/fstab` is a writable tmpfs. Consequences the script relies on:

- Units in `/etc/systemd/system` **survive**; units anywhere else do not.
- A change to a non-persistent `/etc` file needs a **bind mount** (fix **i**), and
  is then temporary by definition.
- `systemctl enable` **arms for next boot; it does not start in the running
  session** — true for `.path` units, which is why fix b also `systemctl restart`s it.
- The old autostart-only persistence model in previous revisions of this file is
  **obsolete**: the durable mechanisms are now systemd units (system) + lingered
  `systemd --user` (fix f) + files under `~phablet`.

## Status of the fixes (a–i), with the measurement that matters

| Fix | Status | The fact that decides it |
|---|---|---|
| **a** dock BT audio | **Working, verified on hardware** | The dock has **two** Bluetooth identities: the FastPair/vendor one (`6666`/`7777`/`fe04`, resolvable private addr) reports `Connected: yes` with **no audio**; the **A2DP sink** identity `84:B8_B8_7A:3D:46` (`Audio Sink 110b`) is the one to pair, and bluez drops it as soon as discovery stops, so the pairer keeps discovery on. The card offers **no `a2dp-source`** profile, and **unloading `module-bluez5-discover` aborts PulseAudio** (`bluez5-util.c:2861`, `status=6/ABRT`) — the watcher only sets profile + default sink. v14 fixed the reconnect guard: the `else` branch reused the variable `sink`, clobbering the `$sink` the `[ -z "$sink" ]` guard tested, so reconnection after a dock power-cycle never fired. Now: `journalctl -t tx605l-dock-audio` → `reconnecting audio device 84:B8:B8:7A:3D:46` and audio routes. |
| **b** Waydroid fullscreen | **Working, user-confirmed** | **Android is not at fault**: via `nsenter`, `wm size` → `Physical size: 1920x1161` with **no `Override size` line**, `wm density` → 240 (matches `ro.sf.lcd_density=240`), `dumpsys window displays` → `mBounds=Rect(0, 0 - 1920, 1161)`, `mWindowingMode=fullscreen`. The Wayland client is the **session** (`SDL_VIDEODRIVER=wayland`), and **Lomiri sizes its window from the app's `.desktop` file**: no `X-Lomiri-Touch`/`X-Ubuntu-Touch` key = "unadapted" = the narrow **phone-aspect** window. Adding the keys + `portrait;landscape;` filled the panel **and restored the missing drawer icon** — one key, two symptoms. Waydroid generates **one `.desktop` per installed Android app** (12 measured, **0** with a touch key), so all of them are patched, and `tx605l-waydroid-desktop.path` re-applies after an app-list sync. |
| **c** kernel log spam | applied (devnode part) | `tx605l-devnode.service` kills the `perm_denied` flood and must stay `enabled`. **`printk` is deliberately left `6 6 1 7`**: `/etc/sysctl.d` is not persistent, the distro's own `10-console-messages.conf` is equally ignored, and the real spam is the vendor `vendor.media.omx` crash-loop (`hwservicemanager` missing `IOmxStore/default`) — a halium defect, not ours. |
| **d** SSH, key-only | **active + survives reboot** | `tx605l-ssh.service` (:22) + rootless `tx605l-ssh-user.service` (:2222), both `enabled`. Key file: `~phablet/.ssh/authorized_keys` (persistent). The "won't survive reboot" warning in previous revisions of this file no longer applies. |
| **e** adb | **skipped by user request** | Do not implement. Container networking is dead anyway: ARP for `192.168.240.112` is `INCOMPLETE/FAILED` → `adb connect` → *No route to host*. |
| **f** herdr-core (`hc`) | installed, `0.1.23` | Static non-PIE aarch64 ELF runs fine on the 3.18 kernel, ~3 MB RSS. Daemonises under `systemd --user` → needs `loginctl enable-linger`; `/var/lib/systemd` is persistent. **No mouse support** (see Waydroid/terminal section). |
| **g** apps from `apps.txt` | working, **7 apps** | No `openstore` CLI, no usable `pkcon`, no python bindings — so: resolve against the store's public JSON API → download → verify **sha512** → `click install`. `apps.txt` is **private**: never in the gist, never pushed. |
| **h** mask `console-setup.service` | masked | Fails on **every** boot on every UT device (read-only rootfs → `setupcon` can't cache its keymap). It was the **only** failed unit, which made `systemctl --failed` useless as a health check. Nothing `Requires=` it. |
| **i** passwordless sudo | working, **temporary by design** | `/etc` is read-only, so a sudoers drop-in needs a **bind mount** (changes the mount table, not the filesystem). sudo checks the **ownership of `/etc/sudoers.d`** (`is owned by uid 32011, should be 0`) → the mounted dir **and** the file must be `root:root`; the drop-in name must contain **no `.`/`~`** (sudo silently skips it). The script mounts, **then** `visudo -c`, and **unmounts on failure**; it refuses outright if `visudo` is missing. `/etc/sudoers.d` is not persistent → **a reboot clears it**. Undo: `sudo umount /etc/sudoers.d`. |

## Post-reboot verification (done 2026-12-05)

`boot_id` changed, uptime 29 min. After the reboot: every `tx605l-*` unit
`enabled` + `active`, `console-setup` `masked`, `systemctl list-units --failed`
**empty**, `Linger = yes`, SSH listening on `:22` and `:2222`, 7 apps present,
`Waydroid.desktop` kept its touch keys (it lives in `~phablet`), and the
`/etc/sudoers.d` bind mount was **gone** — fix **i** behaving exactly as designed.

## Waydroid: how to poke at it, and what is broken

- **The container channel.** `waydroid shell` runs `lxc-attach`, and `lxc-attach`
  is refused on this kernel **even as root** (`same_ns: 529 Permission denied -
  Failed to open 4(ns/user)`) — **zero** AppArmor denials, no `lxc.idmap`
  (privileged container), no `hidepid`, so it is not confinement. The route that
  works:
  ```sh
  PID=$(sudo lxc-info -P /var/lib/waydroid/lxc -n waydroid -p -H)   # -H, there is no -h
  sudo nsenter --all --target "$PID" -- wm size
  ```
  Note `waydroid shell` **exits 0 while failing**, which is what made the old
  geometry unit log `display set 1920x1200 @ 320dpi (was 'unknown')` about
  **2,880 times a day** while changing nothing. That unit is removed by fix b.
- **It is an app, not a service.** `waydroid show-full-ui` exits when you close
  the window and the session goes with it → `Session: STOPPED`. Open Waydroid
  from the drawer. There is no boot-time session any more, by design.
- `waydroid` 1.5.1 has **no** top-level `start`/`stop`: `waydroid session
  {start,stop}`, `waydroid container {start,stop,restart,freeze,unfreeze}`.
- **`lxc-start -n android` (pid 1267, running Android `/init` with `/apex/...`)
  is a second LXC container, distinct from waydroid's.** Present since boot,
  unrelated to window geometry, **not investigated**.
- pid `2920` `waydroid -w container start` is **not hung** — it is the container
  supervisor, parent of `lxc-start` and `waydroid-sensord`. This has been
  misdiagnosed as a stuck process three times.

## Finger taps are not mouse clicks (measured 2026-12-06)

Three layers; two block; the decisive one is upstream.

1. **`hc` has no mouse support at all.** Its binary contains only the **disable**
   forms (`\E[?1000l..\E[?1005l`) inside its terminal-reset string; a pty capture
   of its UI emits **zero** `?1000h` (the same capture method yields 2 for a
   control that prints the sequence); `hc schema` (its JSON API) has no
   mouse/click/tap field. It is keyboard/script-driven.
2. **The terminal app** (`lomiri-terminal-app` + `QMLTermWidget`) *can* do mouse —
   `simulateMousePress`, `sendMouseEvent`, `programUsesMouse` — and forwards
   **real** mouse events, but its touch gestures are keyboard-mapped by design:
   tap = Tab (options Disabled/Tab/Paste), one-finger swipe = **Up/Down keys**,
   two-finger swipe = mouse wheel. There is **no tap→click**, and the QML is on
   the **read-only rootfs** → unpatchable. Settings (persistent, stock values are
   the useful ones): `~/.config/terminal.ubports/terminal.ubports.conf`. A
   one-finger swipe sending Up/Down in a shell *is* the "it only scrolls my
   history" symptom.
3. What works: **a Bluetooth mouse** (real events reach programs in a plain
   shell, not hc's UI), or running the mouse-aware program over ssh from
   **Termux inside Waydroid** — Termux implements DECSET 1000/1002/1006 and turns
   taps/drags into SGR mouse reports. Termux caveats: an app requesting **only**
   1003 gets nothing; long-press is selection, not right-click.

## Working on this device: rules that cost time to learn

- **Never run `passwd`.** The lockscreen PIN is checked against volatile
  `/etc/shadow`; setting a password breaks the PIN at the next boot. SSH is
  key-only for this reason.
- **PowerShell → device transfer:** pipe the file and strip CRs
  (`cat > /tmp/q.sh; tr -d '\r' < /tmp/q.sh > /tmp/q2.sh; bash /tmp/q2.sh`).
  Inline `bash -s` leaks CRs into the script (`$'sort\r'`), and PowerShell
  appends a trailing `\n`, so a device copy hashes one byte off the published file.
- **`sudo -n` from a terminal is not a valid test** — a warm `tty_tickets` cache
  reports "passwordless active" falsely. A **non-tty SSH session** has no cached
  ticket; that side is the test.
- `sudo tr ... < /proc/PID/environ` fails (the redirect is unprivileged) →
  `sudo cat /proc/PID/environ | tr '\0' '\n'`.
- `waydroid app launch` needs `DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/32011/bus`.
- **There is no screenshot path**: no `/dev/fb0`, empty `/sys/class/drm`, no
  screenshot tool, and the rootfs is read-only so none can be installed. To get
  eyes on the screen, make a noise and ask:
  ```sh
  XDG_RUNTIME_DIR=/run/user/32011 PULSE_SERVER=unix:/run/user/32011/pulse/native \
    paplay --device=sink.primary_output /usr/share/sounds/lomiri/notifications/Xylo.ogg
  ```
  `--device=sink.primary_output` targets the built-in speaker **and leaves the
  dock as the default sink**, so fix a's watcher does not fight it.
- **`bash`/`set -u` trap that bit twice in one day:** `local a=x b=$a` aborts with
  `a: unbound variable` — the shell expands every word before the builtin runs.
  Split multi-assignments into separate `local` statements. (Check with
  `grep -n 'local .*=[^ ]* .*\$' scripts/fix-tx605l.sh`.)
- Embedded `/bin/sh` scripts in the fixer must be syntax-checked **under dash**,
  not just `bash -n`.

## Documented, deliberately not applied

Wi-Fi powersave, PAM log noise, RTC-at-boot skew, load average, and `printk`
(cosmetic; see fix c). Fix **e** (adb) is skipped entirely by request.

## Open items

- **Release asset is v8** — cut a v18 release with a rebuilt `tx605l-fix.tar.gz`
  (arm64 dropbear + current script).
- `sources/waydroid-fullscreen.sh` in the repo tree is the **retired** fix b
  helper; delete it (needs an explicit OK, it is repo content).
- **Dock `Bonded: no`** (virtual HCI): auto-reconnect after a dock power-cycle is
  unproven; the watcher compensates by re-routing.
- **Media player shows `-2343.00 seconds`** while the bluez sink is default —
  sink timestamp/latency. Carried over from an earlier session, **not re-checked
  since the v14 watcher fix.**
- Upstream: ask herdr for mouse forwarding (touch-as-click in `hc`).
- `apps.txt` is **not** covered by `.gitignore` (`*.swp`, `*.log` only) — every
  repo push names files explicitly.

## Publishing flow

`D:\git\tb-x605l` is **not a git checkout** (no `.git`), so pushes go through the
GitHub contents API. Helper scripts used for the last publishes live in
`%TEMP%\opencode` (not versioned): `build-gist.py` (LF-normalise + gist payload),
`check-local-selfref.py` (the `local a=x b=$a` checker), and per-file payloads for
repo pushes.

1. Edit `scripts/fix-tx605l.sh`, bump the version in line 2, `bash -n` it.
2. Deploy to the device, `bash -n` **there**, run the changed fix, then run it a
   second time to prove idempotency (compare a `md5sum` digest of touched files).
3. Publish the gist: **LF-normalise** (CRLF breaks bash on device), single file,
   `gh api -X PATCH gists/<id> --input payload.json`.
4. **Verify by downloading the published file and comparing sha256** to the local
   LF file, then run the downloaded file on the device (`bash -n`, `--list`).
5. Repo pushes: `gh api -X PUT repos/…/contents/<path>` with the **current blob
   sha**. Note `raw.githubusercontent.com/HEAD/...` is **CDN-cached** — it served
   the pre-push v8 for ~1 minute after a successful push; verify with the
   contents API (`?ref=<commit>`), not `raw`.

`gh` on this PC is authenticated as `JockeJarre` (scopes `gist, repo, read:org,
admin:public_key`).
