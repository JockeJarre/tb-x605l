# Handover — tb-x605l (Lenovo Tab M10 / TB-X605L, Ubuntu Touch)

**Gist (the script):** https://gist.github.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0
**Repo/release (binaries):** https://github.com/JockeJarre/tb-x605l (release `v7`)

```sh
wget -O fix-tx605l.sh https://gist.githubusercontent.com/JockeJarre/87b1f7375d87ccccb4d919415d1f43c0/raw/fix-tx605l.sh
sudo bash fix-tx605l.sh          # menu: pick a/b/c/d
sudo bash fix-tx605l.sh --only b # non-interactive
```

## Status of the fixes

| Fix | What it does | Status on device |
|---|---|---|
| **a** dock BT audio | reload `module-bluez5-discover` `profile=a2dp_sink→auto`, force `a2dp-source`, default the bluez sink | **NOT confirmed working.** Tablet state showed *no* `bluez_card` at all → dock BT audio device likely not paired/connected. Blocked on diagnostics (see below). Refs: [dock](https://forums.ubports.com/post/66624), [BT peripherals](https://forums.ubports.com/post/66879) |
| **b** waydroid fullscreen | `waydroid shell wm size 1920x1200; wm density 320` at boot + login | **NOT confirmed.** v5 gist used wrong defaults (2736x1824 — a ThinkPad mis-assumption). v7 defaults 1920x1200@320. Verify: `waydroid shell wm size`. Refs: [X605 waydroid](https://forums.ubports.com/post/70767), [wiki](https://gitlab.com/waydroid/waydroid/-/wikis/home) |
| **c** kernel log spam | quiet `kernel.printk` (+ sysctl file); binder/devnode `perm_denied` flood | applied, **needs final `dmesg | tail` confirmation**. Ref: [kernel sysctl docs](https://www.kernel.org/doc/Documentation/sysctl/kernel.txt) |
| **d** SSH, key-only | `sshd` (present on this image) with key-only config; dropbear fallback (arm64 Debian build + libs; x86_64 musl-static) | **sshd running** ✔. First login = put PC pubkey in `~phablet/.ssh/authorized_keys` (transfer via MTP drag&drop, not typing). Refs: [dropbear](https://matt.ucc.asn.au/dropbear/), [Debian pkg](https://packages.debian.org/bullseye/dropbear-bin) |
| **e** adb without login | adbd enabled persistently via setprop (USB + tcp:5555); host init starts it at boot, locked screen OK | **new in v8.** Verify from PC: `adb connect <tablet-ip>:5555` → `adb shell`. Ref: [adb docs](https://developer.android.com/tools/adb) |

## Next steps (in order)

1. **b**: re-run v7 with `--only b` (defaults fixed), verify `wm size` + screenshot.
2. **a**: pair/verify dock speakers in Bluetooth settings first; then paste diagnostics:
   `pactl list cards short; pactl list sinks short; bluetoothctl devices`
   Fix can only work once a `bluez_card.*` exists.
3. **d**: transfer pubkey via MTP → `cat ~/Download/id_ed25519.pub >> ~/.ssh/authorized_keys` → `ssh phablet@<ip>`.
4. **c**: `dmesg | tail` → confirm spam gone.

## Hard rules / gotchas

- **Never `passwd`** — lockscreen PIN is checked vs volatile `/etc/shadow`; reboot → PIN broken. Recovery: empty pad, or `adb shell` → `sudo lxc-attach -n halium -- passwd phablet`. SSH is key-only for this reason.
- Device is **ARM64** (Tab M10, SD625), panel **1920x1200**. Earlier x86_64 assumptions were wrong.
- FS model: `/`, `/opt` ro; `/etc` = tmpfs overlay **lost on reboot**; `~phablet` persistent. Script installs to `~phablet/.local/share/tx605l`; autostart `.desktop` restores units; **re-run after system updates**.
- adb works on Windows without unlocking (needs WinUSB/ADB driver).
- UT has **wget, no curl**.

## Publishing flow

```sh
# after editing scripts/fix-tx605l.sh:
git commit -am ... && git push
git archive --format=tar.gz --prefix=tx605l-fix/ -o /tmp/t.tar.gz HEAD
gh release delete vN --yes --cleanup-tag
gh release create vN+1 /tmp/t.tar.gz ssh-bin/aarch64/* ssh-bin/x86_64/* ssh-lib/aarch64/libtomcrypt.so.1#libtomcrypt.so.1-aarch64 ssh-lib/aarch64/libtommath.so.1#libtommath.so.1-aarch64 ...
python3 -c "import json; print(json.dumps({'files':{'fix-tx605l.sh':{'content':open('scripts/fix-tx605l.sh').read()}}}))" | gh api -X PATCH gists/87b1f7375d87ccccb4d919415d1f43c0 --input -
```
