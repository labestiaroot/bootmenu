# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[semantic versioning](https://semver.org/). Releases are built from the `v<version>` tags.

## [Unreleased]

### Added
- Image builder validation for `--ssh-dropbear`: checks that the bundled Dropbear binary supports modern features
  (`ed25519` keys and multi-key directory loading) and rejects outdated `v0.5x` builds early during packaging.
- Hardware **POWER / STANDBY** button support in the menu: pressing the power button stops background services,
  unmounts the USB stick cleanly, completes the unit's standby handshake, and powers off without restarting the
  official software.
- Rescue safe mode: placing an empty bypass file at the root of the USB stick skips the boot menu and leaves the
  official software untouched.
- Optional touchscreen calibration override in `bootmenu.conf` for units with shifted or worn resistive touch panels.
- Support for standalone static ARM binaries alongside standard `armel` programs, plus folder apps powered by a shell
  launcher script.
- Opt-in autostart mode (`autostart=1` in `bootmenu.conf`) to launch the last-used app immediately without showing the
  menu, returning to the menu if the app exits.
- Opt-in cold-boot wait toggle (`wait_official=0` in `bootmenu.conf`) to skip waiting for the official software during
  startup when desired (cold-boot waiting remains enabled by default on both SP-16 and DJS-1000).
- Opt-in read-only browser status monitor (`http=1`, port `8080` by default, disabled out of the box) over
  USB/Ethernet, serving live device status, recent logs, and a framebuffer preview even when SSH is disabled.

### Fixed
- Cleanly stop and wait for the browser status monitor before unmounting the USB stick in both power-off and app
  standby routes so the FAT32 volume is never left busy.
- Rotate `bootmenu.log` to `bootmenu.prev.log` once per fresh boot session when a log from a previous session exists.
- Stage `ctl update` uploads and unpacked embedded apps in the larger RAM staging area instead of `/tmp` so larger
  binaries fit reliably.
- Improve Dropbear SSH reliability and cleanup: bind explicitly to IPv4, scope SSH teardown to the menu's own SSH
  process, and use exact path matching when checking mounted filesystems.
- Fix configuration parsing in `bootmenu.conf` when checking multiple key aliases under BusyBox `ash`.
- Verify `/dev/backlight` identity (major:minor `156:0`) via `fstat()` before issuing the brightness `ioctl`, so the
  command can never collide with `/dev/din_midi` (`155:0`).
- Tighten `--hide-cursor` process discovery with bounded `NUL`-delimited `/proc` command-line matching on both the
  bootmenu executable name and the exact `--hide-cursor` argument.
- Harden `ctl update` with atomic USB staging plus read-back checksum verification (`sha256sum`, `md5sum`, or `cksum`
  fallback) before replacing the target binary, leaving the original intact when verification fails.
- Resolve the ShellCheck `SC2034` warning on `FAITHFUL_RESTART` in `image/launcher.sh` so all shell scripts pass
  `shellcheck -S warning` cleanly.

### Changed
- Run folder-app launcher scripts through `/bin/sh` consistently across both isolated mount-namespace and fallback
  mount modes.
- Updated `README.md`, `USAGE.md`, `docs/usage.md`, and `docs/development.md` for standby handoff, cold-boot timing,
  the browser status monitor, modern Dropbear SSH packaging, and contributor guidelines.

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
