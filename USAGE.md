# Boot Menu — Complete Usage Guide (`bootmenu`)

A clean-room, USB-only community boot menu for the **Pioneer DJ TORAIZ SP-16** (`EP085_Main_R`) and **DJS-1000** (`EP113_Main_R`). Put `autoexec.bin` on a FAT32 USB stick, plug it in, and choose whether to run the unit's official software, community apps, official software mods (`LD_PRELOAD`), or diagnostic tools—with zero writes to internal NAND/eMMC flash.

> **Related Docs:** [App Packaging & `.note.appinfo` Reference](docs/apps.md) · [Build, Tests, Image & CI](docs/development.md)

---

## 1. Quick Start & USB Stick Layout

```text
<stick>/
  autoexec.bin              # Encrypted boot menu ISO9660 image (required)
  bootmenu.conf             # Optional menu, autostart, touch, SSH, and HTTP settings
  myapp                     # Standalone ARM binary in stick root (listed as "myapp")
  myapp.ini                 # Optional settings for myapp
  other.enc                 # Binary encrypted with the unit's key
  EP085_Main_R              # Optional copy of official app (under any file name)
  EP085_Main_R-gui/         # Optional /root/gui resource overlay
  apps/
    <id>/                   # Folder app: executable <id> or app.ini (exe=...)
      app.ini
      ...
  bootmenu-ssh/
    authorized_keys         # Additional SSH public keys (dev images with dropbearmulti)
  SP16_SAFE_MODE            # Optional empty file (or bootmenu.disable) to bypass the menu
  bootmenu.last             # Written automatically: last launched entry id (e.g. myapp@stick)
  bootmenu.log              # Written automatically: boot, apps, errors, and stick-pull logs
  bootmenu.prev.log         # Previous boot session's log (rotated once per fresh boot)
```

### Row Badges in the Menu
- **`INSTALLED · PERSISTENT`** — The official software installed in internal flash (always the first row, showing the detected firmware release).
- **`LIVE USB`** — Community binaries or scripts running from the USB stick.
- **`ENCRYPTED`** — Programs encrypted with the device's AES-256-CBC sector cipher and decrypted into volatile RAM on launch.
- **`LAST`** — The default entry remembered in `bootmenu.last`.

### Cold Boot vs Hot-Plug (`wait_for_official`)
When the USB stick is already inserted at power-on on either the **TORAIZ SP-16** or **DJS-1000**, `launcher.sh` waits by default (`wait_official=1`) for the unit's start-up scripts (`rcS`, `rc.local`, `apl_start`) and official software (`EP085_Main_R` / `EP113_Main_R`) to start and open `/dev/subucom_spi0.1` (`90 s`, up to `300 s` while init scripts are still running) before taking over—preventing both from drawing on the screen or reading the panel simultaneously. Once running, `bootmenu` also waits up to `official_wait_ms` (default `8000` ms) for the official app to release audio, panel, and framebuffer devices after `SIGTERM`. Set `wait_official=0` in `bootmenu.conf` to skip the cold-boot wait if desired (for example, on custom test rigs or hot-plug workflows).

---

## 2. Hardware Controls & Safe Power-Off (`POWER/STANDBY`)

| Control | Action in Menu |
| :--- | :--- |
| Turn **SELECT** (or first screen encoder) | Move selection up / down |
| Push **SELECT** or press **PLAY** | Launch highlighted entry |
| **BACK** | First press jumps to the official software row; second press launches it |
| **HOME** | Rescan the USB stick for new or updated apps |
| **Touchscreen** | Tap a row to launch it |
| **POWER / STANDBY** (`SP-16` & `DJS-1000`) | Cleanly unmounts the stick and puts the unit in standby |

### Physical `POWER` Button (`rc=9`) & App Standby Handoff (`rc=76`)
- **Menu `POWER` button (`rc=9`):** On the SP-16, `bootmenu` monitors the front-panel SPI frame (`/dev/subucom_spi0.1`, `128 B @ 3 ms`) on **`RX[5] bit 4`** (active-LOW, `17`-frame / `~51 ms` debounce). Pressing `POWER` displays `"Powering off…"`, sends the Sub-MCU standby handshake (`TX[102]=1` HardMute + `TX[103]=1` Standby, `>= 12 ms` flush), and exits with **`rc=9`**. `launcher.sh` then runs `standby_unmount_stick()`—stopping periodic log flushing (`stop_flush`) and the HTTP `:8080` bridge (`stop_http`), flushing `bootmenu.log`, syncing, and unmounting the FAT32 stick cleanly—before invoking `bootmenu --standby` (keeping the X11 cursor hidden) and falling back to `poweroff`/`halt` if `--standby` returns, **without** restarting `EP085_Main_R`.
- **App standby handoff (`rc=76`, `v1.3.0`):** Apps with persistent data on the stick receive `BOOTMENU_STANDBY_READY` (a receipt path in RAM). After saving all data and closing devices, writing that receipt and exiting with status `76` triggers `launcher.sh`'s checked standby sequence: releasing app storage binds (`after_app standby`) and calling `standby_unmount_stick()` (`stop_flush` and `stop_http` before `flush_log`, `sync`, and non-lazy `umount`), then signaling `bootmenu --standby`. Power is **never** cut while the stick is still mounted; if anything stays busy, the unit remains powered on and reports the reason in the menu.

---

## 3. `bootmenu.conf` Complete Reference

Place an optional `bootmenu.conf` at the root of the FAT32 stick.

> **Strict Syntax Rules:**
> 1. **Comments must be on their own lines** starting with `#` (do **not** use inline `#` comments at the end of a `key=value` line).
> 2. **Do not put spaces around `=`** (e.g., write `http=1`, never `http = 1`), as BusyBox `ash` `read_conf()` parses launcher keys strictly.

### Example `bootmenu.conf`

```ini
# Bootmenu configuration
# Comments must be on their own lines (no inline comments).

# --- Menu (bootmenu binary) ---
default=last
timeout=0
scan_root=1
show_official=1
official_wait_ms=8000
# Optional raw resistive touch calibration override: rawLeft,rawRight,rawTop,rawBottom
# touch_cal=946,75,101,882

# --- Startup (launcher.sh) ---
# Set autostart=1 to launch 'default' directly without showing the menu
autostart=0
# Set wait_official=0 to skip waiting for the official software during cold boot
wait_official=1

# --- Network / SSH (Dropbear) ---
ssh=1
ssh_port=22
ssh_ip=169.254.16.16
ssh_netmask=255.255.0.0
ssh_dhcp=0

# --- Read-only HTTP status bridge ---
http=1
http_port=8080
```

### Menu Keys (Read by `bootmenu`)

| Key | Default | Values / Description |
| :--- | :--- | :--- |
| `default` | `last` | Entry selected by default: `last` (reads `bootmenu.last`), `none` (no auto-launch), `official`, or an explicit app ID (`myapp@stick`, `myapp@embedded`). |
| `timeout` | `8` | Countdown in seconds before `default` launches automatically. Set `0` to wait indefinitely for user input. |
| `scan_root` | `1` | `1` scans the stick root next to `autoexec.bin` as well as `apps/`; `0` scans only `apps/`. |
| `show_official` | `1` | `1` shows the installed official software row first; `0` hides it (aliases: `show_stock`). |
| `official_wait_ms` | `8000` | Maximum milliseconds to wait for the official app to release audio/panel/fb after `SIGTERM` (minimum `500`; alias: `stock_wait_ms`). |
| `touch_cal` | `940,72,87,866` | Optional resistive touch bounds `rawLeft,rawRight,rawTop,rawBottom`. Requires `abs(left - right) >= 100` and `abs(bottom - top) >= 100`; otherwise ignored and logged. |

### Launcher, Network & HTTP Keys (Read by `launcher.sh`)

| Key | Default | Values / Description |
| :--- | :--- | :--- |
| `autostart` | `0` | `1` skips drawing the menu and launches `default` directly via `--resolve default`. Returns to the menu if the app exits or if `default` cannot be resolved. |
| `wait_official` | `1` | `1` waits during cold boot for the unit's init scripts and official app to open the panel before taking over (`90 s`, up to `300 s` while boot scripts run). Set `0` to skip waiting. |
| `ssh` | `1` | `1` starts Dropbear SSH if `dropbearmulti` is embedded in `autoexec.bin` and at least one public key exists; `0` disables SSH. |
| `ssh_port` | `22` | TCP port (or `ip:port`) for Dropbear SSH (defaults to `0.0.0.0:<port>`). |
| `ssh_ip` | `169.254.16.16` | Link-local IPv4 alias added on `eth0:16`. Set `none` to skip adding an alias. |
| `ssh_netmask` | `255.255.0.0` | Netmask for the `eth0:16` alias. |
| `ssh_dhcp` | `0` | `1` attempts DHCP if `udhcpc` is present (note: stock SP-16 lacks `udhcpc`). |
| `http` | `0` | `1` starts the read-only HTTP status/log/framebuffer viewer and keeps `eth0:16` up even when `ssh=0`. |
| `http_port` | `8080` | TCP port (`1..65535`) for the read-only HTTP status bridge. |

---

## 4. Session Supervisor, Stick Watcher & Userspace Guardian

`bootmenu` protects the hardware and keeps sessions recoverable using three layered mechanisms:

### 4.1 Detached Runner / Supervisor (`/tmp/bootmenu/run.sh`)
`autoexec.sh` invokes `launcher.sh`, which stages binaries to `/tmp/bootmenu`, detaches a persistent supervisor (`run.sh`) via `setsid`/`nohup`, and returns `0` immediately so `udev` does not block or kill the session.
- **State Machine:** Cycles cleanly between `menu`, `run`, `app`, `official`, and `idle` (controllable remotely via `ctl`).
- **128 MB RAM Disk (`/tmp/bootmenu/run`):** Stock `/tmp` on the SP-16 is under `10 MiB`. `launcher.sh` mounts a `128 MiB` `tmpfs` at `/tmp/bootmenu/run` to stage `run_from=ram` apps, decrypted `.enc` apps, embedded apps, `preload=` shared libraries, `ctl update` uploads, and HTTP bridge assets—so running apps stay independent of the USB stick.
- **Renderer Fallback Cascade:** Tries `gl-fb` (Vivante GPU direct to `/dev/fb0`) → `gl-x11` (skipped on DJS-1000) → `cpu --fallback` (software rasterizer to X11) → headless `--resolve default` (or `official` after a crash) if no screen backend can draw.
- **Crash Recovery:** When an app exits normally, the menu returns. If an app crashes (`rc != 0`) in under `5 s`, the menu reappears with an on-screen error banner pointing to `bootmenu.log`.

### 4.2 Stick & Network Watcher (`WATCHER_PID`)
A background `1 s` loop monitors both the USB block device node and `/proc/mounts`:
- **Instant Hot-Unplug Recovery:** Pulling the USB stick sets `$STAGE/gone`, terminates the active child (`SIGTERM`, waits `3 s`, then `SIGKILL`), unmounts bind mounts (`/root/data`, `/root/gui`), writes post-pull diagnostics to RAM (`end.log`, appended to `bootmenu.log` on next insertion), and restores `EP085_Main_R` / `EP113_Main_R` immediately.
- **Link Resilience:** Every `5 s`, if `ssh` or `http` is enabled and `eth0:16` disappeared, the watcher re-adds `ssh_ip`.

### 4.3 Safe Mode Rescue Bypass (`SP16_SAFE_MODE`)
If a misconfigured `bootmenu.conf` or `autostart=1` entry causes trouble, create an empty file named **`SP16_SAFE_MODE`** (or **`bootmenu.disable`**) at the root of the USB stick. `image/autoexec.sh` checks for both files before starting `launcher.sh`, logs the bypass, and exits `0` immediately—leaving the official software untouched.

### 4.4 Userspace App Guardian Pattern (Folder Apps with `exe=`)
For heavy real-time apps (such as DAWs or synth hosts), you can wrap your binary with a non-RT userspace **guardian script** (`#!/bin/sh`) via `apps/<id>/app.ini` (`exe=guardian.sh`, `run_from=stick`) instead of touching kernel watchdogs:

```ini
# apps/myapp/app.ini
name=My Real-Time App
exe=guardian.sh
run_from=stick
data=myapp-data
```

Recommended guardian behavior on the SP-16:
- **Never touch `/dev/watchdog`:** The stock kernel compiles `CONFIG_WATCHDOG_NOWAYOUT`; opening `/dev/watchdog` arms an irrevocable hardware reset timer if the daemon stalls or closes without writing `'V'`.
- **Stay non-RT (`renice 10`):** Supervise the child PID in userspace via `wait`, keeping RT priorities free for audio/MIDI threads.
- **Respect exit codes `0` and `9`:** On clean exit (`rc=0`) or hardware `POWER` standby (`rc=9`), exit immediately with the same code so `launcher.sh` either returns to the menu or runs `poweroff`.
- **Bound crash loops:** Track restarts in a sliding time window (e.g., max `5` restarts per `30 s`) and log to a capped RAM file (`/tmp/.../guardian.log`)—never write logs to NAND (`/mnt/emmc` or `/root`).

> **Hardware Survival Rules for Custom Apps:**
> - **GPIO (`H-05`):** Never call `read()` or `gpio_direction_input()` on `/dev/gpiodrv` pins `{5, 93, 126, 133, 134}` — pin `93` (`SABRESD_POWER_OFF`) cuts unit power immediately.
> - **Backlight (`INV-MS-BL`):** Never write to `/sys/class/backlight/backlight/*` (Kernel Oops). Use `/dev/backlight` `ioctl(..., 0x40047000, &level)` or read-only inspection of `pwm-backlight.1`.
> - **Watchdog (`INV-MS-WDG`):** Never open `/dev/watchdog` from user apps or wrapper scripts.

---

## 5. Apps: Installing, Formats & `app.ini` Reference

### Where `bootmenu` Looks for Apps
1. `<stick>/<file>` — directly next to `autoexec.bin` (when `scan_root=1`), optional `<stick>/<id>.ini`.
2. `<stick>/apps/<file>` — standalone file inside `apps/`, optional `<stick>/apps/<id>.ini`.
3. `<stick>/apps/<id>/` — folder app containing an executable named `<id>` or an `app.ini` with `exe=...`.

*(File extensions `.bin`, `.elf`, `.app`, and `.enc` are stripped when forming the app `<id>`.)*

### Supported Formats
1. **32-bit ARM `armel` ELFs (`softfp`, `<= GLIBC_2.13`)** — Native userland ABI of the SP-16 / DJS-1000.
2. **Static `armhf` ELFs (no `PT_INTERP`)** — e.g., binaries built with `musl -static`. Dynamically linked `armhf` binaries and other architectures are skipped with a reason in `bootmenu.log`.
3. **Explicit POSIX `#!/bin/sh` Scripts (Folder Apps Only)** — Declare `exe=my-launcher.sh` inside `apps/<id>/app.ini`. Scripts default to `run_from=stick`. Stray `.sh` files outside `app.ini` are ignored.
4. **Encrypted Binaries (`.enc`)** — Encrypted with the unit's sector cipher via `tools/encrypt-app.py` and decrypted into volatile RAM at launch (`ENCRYPTED` badge).
5. **Official Application Copies + GUI Overlays** — Copy `EP085_Main_R` (SP-16) or `EP113_Main_R` (DJS-1000) onto the stick under any name (`tools/extract-upd.py`), optionally with `<id>-gui/` overlaid onto `/root/gui`. Unit settings are copied once into `<id>-data/` so internal NAND settings are never modified.
6. **Official Software Mods (`exe=official`)** — Run the installed official app with a custom `LD_PRELOAD` library copied to RAM (`preload=libmymod.so`), optionally guarded by `needs_official=1.60` or `official_md5=...`.

### `app.ini` / `<id>.ini` Keys

| Key | Description |
| :--- | :--- |
| `name` | Display name in the menu (overrides `.note.appinfo` ELF note). |
| `description` | Subtitle shown on the entry row. |
| `exe` | Folder `app.ini` only: relative path to executable, POSIX `#!/bin/sh` script, or `official`. |
| `args` | Extra CLI arguments passed to the executable. |
| `data` | Stick folder bind-mounted over `/root/data` (default `<id>-data`; `none` = disable redirect, default for `exe=official`). |
| `conf` | Config file on stick whose `key=value` lines export as `<PREFIX><KEY>=value` (default `<id>.conf`). |
| `prefix` | Env var prefix used with `conf=` (default `<ID>_` uppercased). |
| `run_from` | `ram` (copy to `128 MiB` RAM disk before running; default for binaries) or `stick` (default for `#!/bin/sh` scripts). |
| `accent` | Hex highlight color `#rrggbb`. |
| `hidden` | `1` hides the entry from the menu (still launchable via `ctl run <id>`). |
| `gui` | Relative folder laid over `/root/gui` (default `<id>-gui/` if present; `none` disables). |
| `env` | Repeatable `KEY=value` (up to `8`); `${STICK}` and `${APP_DIR}` are expanded automatically. |
| `preload` | With `exe=official`: shared library copied to RAM and injected via `LD_PRELOAD`. |
| `needs_official` | With `exe=official`: required official release string (e.g., `1.60` or `1.22`). |
| `official_md5` | With `exe=official`: exact 32-char MD5 required for the installed official binary. |

### Runtime Environment Passed to Every App
Every launched app runs as `root` with `/root/data` redirected to the stick (keeping NAND untouched) and receives:
- `BOOTMENU_STICK` — Mount path of the USB stick (e.g., `/media/usb1/sda1`).
- `BOOTMENU_APP_DIR` — Directory containing the launched app.
- `BOOTMENU_APP_ID` — App identifier.
- `BOOTMENU_UNIT` — `sp16` or `djs1000`.
- Any `<PREFIX><KEY>` variables from `conf=` and all `env=` lines.

### Examples

**Native `armel` app with `LV2_PATH` & `conf=`:**
```ini
name=My Groovebox
description=Custom DAW (armel)
exe=mygroovebox
data=mygroovebox-data
conf=mygroovebox.conf
prefix=MYGB_
run_from=ram
accent=#ff8a3d
env=LV2_PATH=${STICK}/plugins/lv2
```

**POSIX shell tool / diagnostic launcher (`#!/bin/sh`):**
```ini
name=Megasonda SP-16
description=Hardware Cartography & Audit
exe=run-megasonda.sh
data=none
run_from=stick
accent=#00d4aa
```

**Official software `LD_PRELOAD` mod:**
```ini
name=My Official Mod
exe=official
preload=libmymod.so
needs_official=1.60
env=MYMOD_SETTINGS=${STICK}/mymod/settings.txt
```

To embed a custom name, version, and RGBA8 icon directly inside an ELF binary via `.note.appinfo` (`AINF`), see [docs/apps.md](docs/apps.md).

---

## 6. Remote Control: SSH (`ctl`) & Read-Only HTTP Bridge (`:8080`)

### SSH & `ctl` (Development Images)
Images built with `--ssh-dropbear` and `--ssh-keys` (see [docs/development.md](docs/development.md)) run Dropbear SSH on the LINK Ethernet port (`169.254.16.16:22`, key-only auth; extra keys can be placed in `<stick>/bootmenu-ssh/authorized_keys`):

```sh
ssh root@169.254.16.16 ctl status
```

> **Modern Dropbear Requirement (`>= 2020.79`):** `launcher.sh` invokes Dropbear with `-D "$KEYS"` (`authorized_keys` directory) and generates an `ed25519` host key (`dropbearkey -t ed25519`). You **must** embed a modern Dropbear binary (`>= 2020.79`, e.g., `v2024.86`) compiled for `armel` that supports `-D <authorized_keys_dir>` and `ed25519`. **Legacy stock `Dropbear v0.52` rejects `-D` and fails to start SSH** (and lacks `ed25519`); `tools/build-image.py --ssh-dropbear` validates this at packaging time.
>
> **OpenSSH `>= 9.0` File Transfers:** Dropbear does not include `sftp-server`. OpenSSH `>= 9.0` clients (which default to SFTP) must pass legacy SCP mode (`scp -O file root@169.254.16.16:/path/`) or stream binaries directly via `ssh root@169.254.16.16 ctl update`.

| Command | Action |
| :--- | :--- |
| `ctl status` | Shows runner PID/state, active child, official app PID, SSH/HTTP PIDs, `bootmenu.last`, Ethernet carrier, and IPs. |
| `ctl list` | Lists all discovered entries exactly as the menu sees them. |
| `ctl menu` | Stops the running app and returns to the graphical boot menu. |
| `ctl run ID` | Launches `ID` (`id@stick` or `id@embedded`) immediately without showing the menu. |
| `ctl start` | Re-launches the last entry from `bootmenu.last`. |
| `ctl official` | Stops the running app and restores the official software. |
| `ctl stop` | Stops the running app and keeps the runner in `idle` state. |
| `ctl update [ID] < BIN` | Uploads an ELF over stdin into the `128 MiB` RAM disk, atomically replaces `<ID>` on the stick, and launches it. |
| `ctl log [N]` / `ctl follow` | Prints the last `N` lines (default `100`) or tails `bootmenu.log`. |

### Read-Only HTTP Status Bridge (`http=1`)
Setting `http=1` (opt-in, `0` by default) in `bootmenu.conf` starts a read-only HTTP viewer on `http://169.254.16.16:8080` (configurable via `http_port=`):
- **`/` (`index.html`)** — Live status, log viewer, and RGB565 framebuffer canvas.
- **`/cgi-bin/status.cgi`** — JSON/text session and unit status.
- **`/cgi-bin/log.cgi`** — Tail of `bootmenu.log` (`1..500` lines).
- **`/cgi-bin/fb0.cgi`** — Raw `/dev/fb0` capture (`768,000 B`) when BusyBox provides the `httpd` applet.

If the unit's BusyBox lacks the `httpd` applet (as on stock SP-16 BusyBox `1.20.2`), `launcher.sh` automatically falls back to a POSIX `nc` HTTP/1.0 server (`X-Server: nc-fallback`), serving status and logs while returning `404` on `/cgi-bin/fb0.cgi`.

---

## 7. The DJS-1000

The same `autoexec.bin` runs on the SP-16 and the DJS-1000: the two share the board, the screen, and the key. The menu tells them apart by the official application installed (`EP085_Main_R` or `EP113_Main_R`) and shows the model in its header. The controls are the same: the rotary selector or the first knob under the screen chooses, its push or PLAY starts, BACK and HOME work as above. The DJS-1000's power key works in the menu too: it puts the unit in standby as the official software does.

What differs on the DJS-1000:

- **The official software is started as the unit starts it.** Before the menu stops it, the environment and the signal settings the unit gave it are read from `/proc`. When it starts again (BACK twice, or pulling the stick), it gets them back, and the stick is announced to it again. Started from the USB hook as it is, it would run in `udev`'s environment and not see the stick.
- **With the stick in at power-on**, the menu waits for the unit to start its official software (`90 s`, up to `300 s` while boot scripts run) and open the panel, then stops it, so the two never draw over each other or read controls at the same time (unless `wait_official=0` is set in `bootmenu.conf`).
- **The panel.** The menu turns every pad and button lamp off and keeps the outputs muted while it is shown. A program started from it clears that request itself once its audio runs. The link keeps running when the menu exits, as the official software expects it.
- **Touch** uses the SP-16's mapping until verified on a unit. Raw touch coordinates are logged in `bootmenu.log`.

`--unit sp16` or `--unit djs1000` (or `BOOTMENU_UNIT`) overrides the detection for development.

---

## 8. Troubleshooting & Logs

- **Nothing happens when plugging in the stick on SP-16:** Confirm the stick is **FAT32** and `autoexec.bin` is in the root directory. If a cold-boot stick encounters timing issues during early `rcS`, try hot-plugging after `EP085_Main_R` finishes booting or check `bootmenu.log` (`bootmenu.prev.log` holds the previous boot session's log).
- **Stuck in a broken `autostart=1` loop:** Create an empty `SP16_SAFE_MODE` (or `bootmenu.disable`) file on the stick root, plug it in to verify normal stock boot, then fix `bootmenu.conf` and remove the flag file.
- **App doesn't appear in the list:** Check `bootmenu.log` on the stick. Common causes: built for `armhf` with dynamic linking (must be `armel <= glibc 2.13` or `armhf` static with no `PT_INTERP`), stray `.sh` script without an `app.ini`, or missing `scan_root=1` for root-level binaries.
- **Touch coordinates misaligned:** Tap the screen while in the menu, inspect the raw touch values printed to `bootmenu.log`, and set `touch_cal=rawLeft,rawRight,rawTop,rawBottom` in `bootmenu.conf`.
- **Missing logs after pulling the stick:** Post-pull teardown happens after the FAT32 stick is removed, so `launcher.sh` stores them in RAM (`end.log`) and flushes them into `bootmenu.log` on the next stick insertion.
- **Standby refused ("Could not unmount the boot stick"):** Check `bootmenu.log` to see if an external process held a file open on the stick. Both `rc=76` and `rc=9` call `standby_unmount_stick()` (`stop_flush` and `stop_http` before `umount`) so `:8080` and the log flusher never hold the FAT32 stick busy.
- **SSH fails to start (`dropbear exited at start`):** Verify the embedded `dropbearmulti` is a modern `armel` build (`>= 2020.79`, e.g. `v2024.86`) supporting `-D` and `ed25519` rather than legacy stock `Dropbear v0.52`, and that at least one public key is present in `authorized_keys`.
