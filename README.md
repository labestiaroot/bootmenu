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
  countdown (or immediately if you enable autostart in [USAGE.md](USAGE.md)).
- **Safe hardware controls & rescue mode.** Supports the physical **POWER / STANDBY** button and clean app standby
  handoff so the USB stick is safely unmounted before power-off, waits cleanly for the official software during cold
  boot, includes a rescue bypass file on the stick if you ever need to skip the menu, and offers optional Ethernet
  SSH (`ctl`) plus a read-only browser status monitor (`:8080`) for development.

## Install

1. Download `autoexec.bin` from the [latest release](https://github.com/labestiaroot/bootmenu/releases/latest) (or build from source below).
2. Copy it to the root of a FAT32 USB stick, together with the software you want to run.
3. Plug the stick into your **SP-16** or **DJS-1000** (either before powering on or after the unit has booted).

| Control | Action |
|---|---|
| Turn **SELECT** | choose |
| Push **SELECT** or **PLAY** | start |
| **BACK** | go to the official software (twice: start it) |
| **HOME** | look for apps on the stick again |
| **POWER / STANDBY** | clean hardware shutdown |
| Touch a row | start it |

For all configuration options—autostart, touchscreen calibration, rescue safe mode, Ethernet SSH (`ctl`), and the
read-only browser status monitor (`:8080`)—see **[USAGE.md](USAGE.md)** (also at [docs/usage.md](docs/usage.md)).

## Community software

The menu lists every compatible program it finds in the stick's root folder or in `apps/`: standard 32-bit **armel**
binaries, standalone static ARM binaries, encrypted `.enc` binaries, and folder apps with a shell launcher script.
Programs can show their own name, version, and icon. See [docs/apps.md](docs/apps.md) and [USAGE.md](USAGE.md) for
packaging details, ABI requirements, and configuration flags.

## Building

```bash
tools/build.sh                                 # out/bootmenu (needs Docker)
BOOTMENU_AES_KEY=... tools/build-image.py      # out/autoexec.bin
```

The unit only accepts an image encrypted with its device key, which is **not** part of this repository. Releases
are built by CI with the key stored as a secret. See [docs/development.md](docs/development.md) for development image
options (including SSH setup), local tests, CI, and releases.

## Contributing

Contributions, bug reports, and pull requests are warmly welcome!

1. Build and run the test suite locally before opening a PR (`tools/build.sh`, `tools/test-arm.sh`, and
   `tools/test-launcher.sh`).
2. Keep `README.md`, `USAGE.md`, `docs/`, and `CHANGELOG.md` (`## [Unreleased]`) updated when behavior or options
   change.
3. **Clean-room rule:** Never commit official firmware files, device keys, private LAN IP addresses, or local host
   paths. See [docs/development.md](docs/development.md) for the full developer guide.

## License

GPL-3.0-or-later (see [LICENSE](LICENSE)). The Inter font is under the SIL Open Font License
([fonts/INTER-LICENSE.txt](fonts/INTER-LICENSE.txt)).

This is an independent community project. It is not affiliated with or endorsed by Pioneer DJ or AlphaTheta.
TORAIZ, SP-16 and DJS-1000 are their trademarks, used here only to say which hardware this runs on. No firmware is
included.
