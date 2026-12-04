# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[semantic versioning](https://semver.org/). Releases are built from the `v<version>` tags.

## [Unreleased]

### Added
- `tools/build-image.py`: preflight check on `--ssh-dropbear` rejecting legacy `v0.5x` Dropbear binaries or builds
  lacking `-D <authorized_keys_dir>` / `ed25519` support early during image packaging.
- Physical POWER button handling with Sub-MCU Standby ACK handshake (`rc=9`): pressing POWER/STANDBY exits the menu
  with `rc=9`, stops log flushing and the HTTP bridge before unmounting the stick cleanly, invokes `bootmenu --standby`,
  and falls back safely to `poweroff`/`halt` without restarting the official software.
- Rescue safe mode flag on the USB stick: creating `SP16_SAFE_MODE` or `bootmenu.disable` at the root of the stick
  bypasses the boot menu and leaves the official software untouched.
- Optional resistive touchscreen calibration override (`touch_cal=rawLeft,rawRight,rawTop,rawBottom`) in
  `bootmenu.conf`.
- Static **armhf** executables (with no dynamic interpreter, e.g. `musl -static`) alongside armel, and explicit POSIX
  `#!/bin/sh` launcher scripts via `exe=` in folder `app.ini` (defaulting `run_from=stick`; stray `.sh` files outside
  `app.ini` remain ignored).
- Opt-in `autostart=1` in `bootmenu.conf` to launch the default entry directly without showing the menu, returning to
  the menu when the app exits or if no default entry resolves.
- Opt-in `wait_official=0` in `bootmenu.conf` to skip `wait_for_official()` cold-boot waiting when desired (cold-boot
  wait remains active by default on both SP-16 and DJS-1000).
- Opt-in read-only HTTP status bridge (`http=1`, `http_port=8080` in `bootmenu.conf`, off by default) via BusyBox
  `httpd` with automatic POSIX `nc` fallback (`X-Server: nc-fallback`), serving `index.html`, `/cgi-bin/status.cgi`,
  `/cgi-bin/log.cgi`, and `/cgi-bin/fb0.cgi`, and keeping `eth0:16` up even when `ssh=0`.

### Fixed
- Stop and wait for the HTTP bridge (`stop_http`) before unmounting the USB stick in both standby routes (`rc=76` and
  `rc=9`) so `:8080` never keeps the FAT32 mountpoint busy.
- Rotate `bootmenu.log` to `bootmenu.prev.log` once per fresh boot session when a prior launcher session is present.
- Stage `ctl update` uploads and unpacked embedded apps in the 128 MB `$STAGE/run` RAM disk instead of the small
  `/tmp` filesystem.
- Bind Dropbear explicitly to IPv4 (`0.0.0.0:<port>` when no address is given), scope SSH teardown to
  `$STAGE/dropbear.pid`, and match `/proc/mounts` paths literally with `grep -qF`.
- Fix POSIX `sh` / BusyBox `ash` multi-pattern key matching in `read_conf()` when `|`-separated patterns are passed.

### Changed
- `launch_app()` executes `BM_SCRIPT=1` folder-app scripts under `/bin/sh` in both mount-namespace (`unshare -m`) and
  global bind-mount modes.
- Documentation sync across `README.md`, `USAGE.md`, `docs/usage.md`, and `docs/development.md` for `v1.3.0` checked
  standby handoff (`rc=76` / `standby_unmount_stick()`), cold-boot `wait_official` / `official_wait_ms`, HTTP `:8080`
  status bridge, modern Dropbear (`>= 2020.79` `-D` / `ed25519`) + `scp -O`, and `## Contributing` workflow.

## [1.3.0] - 2026-11-29

### Added
- A standby handoff for apps (`docs/apps.md`): an app with its data on the stick gets a receipt path in
  `BOOTMENU_STANDBY_READY`. When it has saved everything, it writes the receipt and exits with status 76. The menu then
  releases the app's storage, copies its log to the stick, syncs and unmounts the stick, and only then puts the unit in
  standby. The power is never cut with the stick mounted. If anything stays busy, the unit stays on and the menu says
  why. freesp16 0.2.1 uses it for its POWER key and AUTO STANDBY.

## [1.2.1] - 2026-11-28

### Fixed
- SP-16: with the stick in at power-on, the menu no longer starts before the official software. It waits for the
  unit to start it, as on the DJS-1000, then stops it; the official software no longer starts over the menu, with both
  drawing on the screen and reading the buttons and encoders. On both units the menu also waits until the official
  software has opened the panel, and for as long as the unit's start-up scripts still run (300 s at most).

## [1.2.0] - 2026-11-27

### Added
- The DJS-1000: the same `autoexec.bin` runs on it, tells the unit by its installed official application and shows
  the model in the header. Its panel layout and POWER key are read, and its lamps are off while the menu is shown.
  Its official software is started again in the environment and with the signal settings the unit gave it, with the
  stick announced to it again, and the menu waits for it when the stick is in at power-on.
- Mods of the official software: a folder app with `exe=official` starts the installed official application with
  a library loaded first (`preload=`), optionally only on one release (`needs_official=`) or build
  (`official_md5=`). A row that cannot start on the unit says why.
- `env=` lines in an app's settings, with `${STICK}` and `${APP_DIR}`, and `BOOTMENU_UNIT` for every program.
- A screen drawn by the CPU (`--render cpu`) when the GPU cannot draw the menu. On the DJS-1000
  it comes right after the framebuffer, since the GPU's X11 window stays black there.

### Fixed
- The X server's cursor no longer shows over the menu or the programs it starts.
- When the menu's last screen fallback crashes instead of failing, the default entry still starts without a screen.
- Ejecting the stick from the official software no longer waits about 10 s: the session keeps nothing open on it.
  The official software's own output is no longer written to `bootmenu.log`.

## [1.1.0] - 2026-11-24

### Added
- Programs encrypted with the unit's key (the cipher of `autoexec.bin`) are listed under their file name with an
  ENCRYPTED label and decrypted into RAM when started; `tools/encrypt-app.py` makes them, `bootmenu --decrypt`
  decrypts one.
- The official application (`EP085_Main_R`) on the stick, plain or encrypted and under any file name, is recognised
  by its content and runs as the installed one does (in `/root/pdj`), with a copy of the unit's settings on the stick.
- A program's own screen resources: an `<id>-gui/` folder beside it (or `gui=`) is laid over a RAM copy of the
  unit's `/root/gui` while it runs, so a modified official application shows its new images. `tools/extract-upd.py`
  takes the application and its resources out of an update file.

### Fixed
- Pulling the stick always brings back the official software: the stick watcher stops the program, undoes the mounts
  and starts the official software itself, instead of waiting for the runner, which could stay stuck behind a program
  that did not end. Each bind mount is undone exactly once.
- The screen is bright again when the menu starts after the official software's screen saver dimmed it: once the
  official software is gone, the menu sets the backlight to its LCD BRIGHTNESS setting, as the official software
  does when it starts. Apps started with `ctl run` get the same (`bootmenu --wake-backlight`).

### Changed
- What happens after the stick is pulled is logged in RAM and added to `bootmenu.log` at the next insertion.
- Programs from the stick run from a RAM disk of their own instead of `/tmp`, which is too small on the unit for
  larger programs (they ran from the stick instead).

## [1.0.0] - 2026-11-22

First public release.

### Added
- Boot menu on the unit's screen (OpenGL ES 2), started from a USB stick through the unit's own autoexec hook.
- Lists the official software (always first, with its firmware version) and every compatible armel program on
  the stick, beside `autoexec.bin` or in `apps/`.
- Shows an app's own name, version and icon when the program carries an app-info note.
- SELECT encoder, push, PLAY, BACK, HOME and the touch screen; instant selection.
- Remembers the last choice and starts it after a countdown (configurable in `bootmenu.conf`).
- Returns to the menu when an app quits, and shows why when it fails at start.
- Pulling the stick brings the official software back at once.
- Apps keep their data on the stick: nothing is written to the unit's internal memory.
