# Boot menu

A community boot menu for the Pioneer DJ TORAIZ SP-16 and DJS-1000. Put it on a USB stick, plug the stick in, and
choose what the unit runs: its official software, or community software from the stick.

![The boot menu](docs/screenshot.png)

- **Runs from the stick only.** Nothing is installed and nothing is written to the unit's internal memory. Pull the
  stick and the official software comes back.
- **Launches community software.** Any compatible program copied next to `autoexec.bin` shows up in the list,
  plain or encrypted with the unit's key, under its file name. Updating it means copying a new file.
- **One stick for both units.** The same `autoexec.bin` runs on the SP-16 and the DJS-1000. It tells them apart
  by the official software installed and shows the model in its header.
- **Runs mods of the official software.** An entry can start the installed official software with a library of
  its own loaded first, such as the DJS-1000 mods (see [docs/apps.md](docs/apps.md)).
- **Runs the official software from the stick.** A copy of the official application (`EP085_Main_R` or
  `EP113_Main_R`), under any file name and plain or encrypted, runs from the stick without replacing the installed one.
- **Built for the hardware.** It starts while the official software is still shutting down and draws on the GPU,
  so the menu is on screen quickly and reacts immediately to the SELECT encoder. Without a working GPU it draws on the CPU instead.
- **Remembers your choice.** The last app you started becomes the default and starts on its own after a short
  countdown (or immediately with `autostart=1`).
- **Safe hardware controls & rescue mode.** Supports the physical **POWER/STANDBY** button handshake (`rc=9`),
  the `v1.3.0` checked app standby handoff (`BOOTMENU_STANDBY_READY`, `rc=76`, clean FAT32 unmount), cold-boot wait
  (`wait_official=1` / `official_wait_ms`), an `SP16_SAFE_MODE` / `bootmenu.disable` bypass file on the stick, and an
  optional SSH (`ctl`) + read-only HTTP `:8080` status bridge for development.

## Install

1. Download `autoexec.bin` from the [latest release](https://github.com/labestiaroot/bootmenu/releases/latest) (or build from source below).
2. Copy it to the root of a FAT32 USB stick, together with the software you want to run.
3. Plug the stick into your **SP-16** or **DJS-1000** (cold boot waits for the official app by default via `wait_official=1`; hot-plugging after boot works as well).

| Control | Action |
|---|---|
| Turn **SELECT** | choose |
| Push **SELECT** or **PLAY** | start |
| **BACK** | go to the official software (twice: start it) |
| **HOME** | look for apps on the stick again |
| **POWER / STANDBY** | clean hardware shutdown |
| Touch a row | start it |

Full settings (`bootmenu.conf`, `autostart`, supervisor/guardian patterns, SSH `ctl`, HTTP `:8080`) are documented in
**[USAGE.md](USAGE.md)** (mirrored in [docs/usage.md](docs/usage.md)).

## Community software

The menu lists every compatible program it finds in the stick's root folder or in `apps/`: 32-bit ARM **armel**
(`glibc 2.13` or older), static **armhf** (`musl -static`, no `PT_INTERP`), encrypted `.enc` binaries, and folder apps
with explicit POSIX `#!/bin/sh` launcher scripts (`exe=` in `app.ini`). Programs can show their own name, version,
and icon. [docs/apps.md](docs/apps.md) and [USAGE.md](USAGE.md) explain how to package and configure apps.

## Building

```bash
tools/build.sh                                 # out/bootmenu (needs Docker)
BOOTMENU_AES_KEY=... tools/build-image.py      # out/autoexec.bin
```

The unit only accepts an image encrypted with its device key, which is **not** part of this repository. Releases
are built by CI with the key stored as a secret. Development images using `--ssh-dropbear` require a modern `armel`
Dropbear (`>= 2020.79`, e.g. `v2024.86`) supporting `-D` and `ed25519`—`tools/build-image.py` rejects legacy `v0.5x`
builds during packaging. See [docs/development.md](docs/development.md) for tests, CI and releases.

## Contributing

Contributions and pull requests are welcome:

1. Build and run the full test suite locally before opening a PR:
   ```bash
   tools/build.sh
   tools/test-arm.sh
   tools/test-launcher.sh
   ```
2. Keep documentation (`README.md`, `USAGE.md`, `docs/`) and `CHANGELOG.md` (`## [Unreleased]`) in sync with code changes.
3. **Clean-room rule:** Never commit official firmware files, device AES keys (filenames or key bytes), private LAN
   IPs, or local host paths. See [docs/development.md](docs/development.md) for layout and release details.

## License

GPL-3.0-or-later (see [LICENSE](LICENSE)). The Inter font is under the SIL Open Font License
([fonts/INTER-LICENSE.txt](fonts/INTER-LICENSE.txt)).

This is an independent community project. It is not affiliated with or endorsed by Pioneer DJ or AlphaTheta.
TORAIZ, SP-16 and DJS-1000 are their trademarks, used here only to say which hardware this runs on. No firmware is
included.
