# Development

## Layout

| | |
|---|---|
| `src/` | the menu, C99: start-up and loop (`main.c`), OpenGL ES (`gfx.c`) or the CPU (`soft.c`), the screen (`ui.c`), the unit (`unit.c`), app discovery (`apps.c`), encrypted programs (`crypt.c`), panel input (`panel.c`), the LCD backlight (`backlight.c`) |
| `image/` | the scripts inside `autoexec.bin`: `autoexec.sh` (logs, then runs `launcher.sh`) and `launcher.sh` (runs the menu, then the chosen app) |
| `toolchain/` | the build container: Debian's armel cross GCC with a glibc 2.13 sysroot |
| `tools/` | build, image, tests |
| `fonts/` | Inter subsets, baked into `src/gen/font_atlas.h` by `tools/make-font-atlas.py` (needs Pillow) |

## Build and test

```bash
tools/build.sh            # out/bootmenu; builds the toolchain image the first time (a few minutes)
tools/test-arm.sh         # the armel build under qemu: discovery, compatibility check, app-info note, encrypted programs, choices
tools/test-launcher.sh    # the scripts end to end in a container standing in for the unit (needs busybox-static)
tools/host-run.sh STICK   # a native build in a window on a Linux PC (Mesa), to see the screen
```

Both tests encrypt their test programs with a throwaway key (`tools/encrypt-app.py`, needs `python3-cryptography`).

The version comes from `VERSION`. Builds that are not on the matching tag report `<version>-dev+<commit>`.

## The image

```bash
BOOTMENU_AES_KEY='<the key line>' tools/build-image.py        # out/autoexec.bin
tools/build-image.py --key <key-file> --app path/to/app        # embed an app (optional)
tools/build-image.py --key <key-file> --ssh-dropbear dropbearmulti --ssh-keys ~/.ssh/id_ed25519.pub   # dev image
```

The device key is never committed (`*.key` is ignored). The key can come from `--key FILE`, `BOOTMENU_AES_KEY`
(the line itself) or `BOOTMENU_AES_KEY_FILE`.

When `--ssh-dropbear` is passed, `tools/build-image.py` runs an `armel` + Dropbear preflight check and rejects
legacy `v0.5x` binaries (such as stock `Dropbear v0.52`, which lacks `-D <authorized_keys_dir>`) or builds without
`ed25519` support early during image packaging. Use a modern `armel` `dropbearmulti` (`>= 2020.79`, e.g. `v2024.86`).
Over SSH, OpenSSH `>= 9.0` clients should use `scp -O` or `ssh root@169.254.16.16 ctl update`, as Dropbear ships
without `sftp-server`.

See [usage.md](usage.md) for `bootmenu.conf` options (`autostart=1`, `wait_official=`, `official_wait_ms=`,
`touch_cal=`, opt-in read-only `http=1` on `http_port=8080`, `ctl`, and `SP16_SAFE_MODE`), [apps.md](apps.md) for
supported binary/script formats and the `BOOTMENU_STANDBY_READY` (`rc=76`) handoff.

## Contributing

1. Branch from `main`, keep changes focused, and update the relevant docs (`README.md`, `USAGE.md`, `docs/usage.md`,
   `docs/apps.md`, `docs/development.md`, `CHANGELOG.md`) in the same PR.
2. Run the full local verification suite before opening a PR:
   - `tools/build.sh` (cross-compile `out/bootmenu` + `glibc 2.13` check)
   - `tools/test-arm.sh` (`qemu-arm` discovery, ELF ABI, `.note.appinfo`, encrypted apps, `--exec`)
   - `tools/test-launcher.sh` (end-to-end `autoexec.sh` / `launcher.sh` container suite)
3. **Clean-room rule:** Zero official firmware binaries, zero device AES keys (filenames or bytes), zero private
   RFC 1918 LAN IPs, and zero local host paths may be committed to the repository.

## CI and releases

- **CI** (`.github/workflows/ci.yml`, every push and pull request): shell and Python checks, the armel build with
  the glibc 2.13 check, the qemu tests, the launcher tests, and an image packaging check with a throwaway key.
  The built binary is kept as an artifact.
- **Release** (`.github/workflows/release.yml`, on a `v*` tag): checks that the tag matches `VERSION` and that
  `CHANGELOG.md` has that section, builds and tests, encrypts `autoexec.bin` with the `BOOTMENU_AES_KEY` secret,
  and publishes a GitHub release with `autoexec.bin`, `bootmenu-armel`, `SHA256SUMS` and the changelog section
  as notes.

One-time setup: in the repository settings, create the environment **release** and add the secret
**BOOTMENU_AES_KEY** (the first line of the device key file).

To release:

1. Move the `Unreleased` entries in `CHANGELOG.md` under a new `## [X.Y.Z] - date` heading.
2. Write `X.Y.Z` to `VERSION` and commit.
3. `git tag vX.Y.Z && git push origin main vX.Y.Z`
