# CardputerZero OS

A console-first Raspberry Pi OS image for the CardputerZero handheld, built with
[pi-gen](https://github.com/RPI-Distro/pi-gen) on Debian trixie. The device boots
to a splash screen, a login prompt, and a full-screen themed launcher on the
320×170 panel (53×14 text console) — no desktop required.

This repository is the development home of CardputerZero OS: board support,
the launcher and its `cz-*` tools, the image build, and the host-side test
suite all live here.

## What's in the image

The launcher (`cz-menu-theme`, started by `cz` after login) is the front door
to everything. Full shortcut reference: [docs/KEYMAP.md](docs/KEYMAP.md).

| Key | Function |
|-----|----------|
| 1 | Camera — native `cz-minicam` viewfinder/stills (`cz-camera` prefers it; M5's CameraApp remains the fallback) |
| 2 | Music — our own player (`cz-music`): Browse / Recent / Playing views, per-folder recent with resume, cmus as the audio engine |
| 3 | News — our own RSS/Atom reader (`cz-news`), unread state and offline cache |

The USB 4G dongle is kept off the default route: a NetworkManager dispatcher
(`/etc/NetworkManager/dispatcher.d/50-cz-usbwan-metric`) raises any USB WAN
link's metric to 900, so WiFi (600) wins whenever it is up. `dji4g route add`
still installs its explicit metric-50 route when 4G is wanted.
| 4 | Notes — Pocket Notes (notes + todo, `cz-pocket`) and voice recorder (`cz-record`) |
| 5 | Calendar — opens `cz-cal` directly (month grid, events from `~/calendar/*.ics`); ESC lands in its submenu |
| 6 | System — audio, display, screen timeout, hostname, calculator, IR (`cz-ir`), power |
| 7 | CLI — tmux session; `Alt+B` returns to the launcher |
| 8 | Network — WiFi, wired Ethernet tool, Net Recon, SSH client, DJI 4G dongle |
| 9 | Files — web-based file transfer over WiFi only, server on demand, folder browsing on the panel (`cz-files`) |
| 0 | Logout |

Global keys: `Alt+P` / `Alt+M` switch between panel and monitor at the kernel
level (works even when userspace looks frozen); the panel blanks after an idle
timeout and wakes with any key, then `TAB`+`ENTER` to resume.

## Repository layout

| Path | Contents |
|------|----------|
| `stage2/05-cardputerzero/` | Board support: kernel modules, device-tree overlay, console/panel setup |
| `stage2/06-cpz-features/` | Launcher, `cz-*` tools, vendored third-party sources (with `UPSTREAM` pins) |
| `export-image/` | Image export, sizing and trimming |
| `tests/` | Host-side shell test suite (no device needed for most) |
| `docs/` | Design notes, keymap, versioning, diagnostics |
| `config.example` | Build configuration template |
| `build-local.sh` | Wrapper that builds stages 0-2 only, the way CI does |
| `preflight.sh` | Pre-build sanity check — silence means good |

## Building an image

On a Debian-based host (see `depends` for the full tool list):

```bash
cp config.example config   # then edit: hostname, locale, WiFi country, ...
./preflight.sh             # must print nothing
sudo ./build.sh
```

`sudo ./build.sh` builds every `stage*` directory, which includes upstream
pi-gen's desktop stages 3-5: Firefox, Chromium, GIMP, KiCad and LibreOffice
arrive through the `rpd-*` meta-packages and are wasted on a console image
(stage2 exports the only artifact either way). Use `build-local.sh` instead
to build just stages 0-2, the way CI does:

```bash
sudo ./build-local.sh
```

It sets `STAGE_LIST` rather than touching the stages, so no `SKIP` files are
created and there is nothing to clean up. `config`, `VERSION`, `preflight.sh`
and the `work/` cache behave exactly as a direct `build.sh` run.

Before a build is reported finished, `export-image/05-finalise` decompresses the
archive it just wrote (`xz`/`pigz` CRC checks, `unzip -t`) and discards the
output. A corrupt archive is deleted and the build fails with a non-zero exit
*before* retention runs, so earlier good images in `deploy/` are never replaced
or pruned by a bad build.

Finished images land in `deploy/` as
`cardputerzero-<version>-console-<hash>-lite.img.xz`. The version comes from
the tracked `VERSION` file; bump rules are in
[docs/VERSIONING.md](docs/VERSIONING.md). The build cache (`work/`) is
version-independent, so a version bump does not force a full rebuild.

## Documentation

- [docs/KEYMAP.md](docs/KEYMAP.md) — every launcher shortcut and global key
- [docs/VERSIONING.md](docs/VERSIONING.md) — image versioning and bump rules
- [docs/CARDPUTERZERO-IMAGE-DESIGN.md](docs/CARDPUTERZERO-IMAGE-DESIGN.md) — board/image design notes
- [docs/hdmi-behaviour.md](docs/hdmi-behaviour.md) — dual-display (panel + monitor) behaviour
- [docs/verify-image.md](docs/verify-image.md) — verifying a built or flashed image
- [docs/dji4g-diagnostics.md](docs/dji4g-diagnostics.md) — DJI 4G dongle diagnostics
- [docs/upstream-pi-gen.md](docs/upstream-pi-gen.md) — the original pi-gen build reference

## Upstream and licenses

Based on [RPI-Distro/pi-gen](https://github.com/RPI-Distro/pi-gen)
(BSD-3-Clause, see `LICENSE`). Vendored third-party components keep their own
licenses and exact upstream commit pins in `UPSTREAM` files next to their
sources under `stage2/06-cpz-features/files/`.

`cz-pocket` launches [cvwong/pocket-note](https://github.com/cvwong/pocket-note)
(MIT, © New-Kringster), a curses notes + todo app vendored verbatim. The
framebuffer/Pillow version is deliberately not shipped — it would paint over
fbcon and race the menu's key reads — so the terminal UI (v2.0.0) is used, the
same console-only call made for `cz-recon`. The commit pin, blob hashes and
reasoning are in `stage2/06-cpz-features/files/cz-pocket-src/UPSTREAM`.

`cz-music`'s Recent list, resume and view carousel are a behaviour port of
[bigbag/cardputer_adv_player](https://github.com/bigbag/cardputer_adv_player)
(© 2026 Pavel Liashkov). That project is ESP32 firmware for the Cardputer-ADV, so
only its model is reimplemented in Python — cmus stays the audio engine.
**Its licence is "MIT + NO CLAUDE" (MITNC-1.0), not plain MIT**: it excludes
Anthropic-operated systems, expressly allows independent users their own tools,
and requires the notice and that exclusion to flow down into derivatives. The
complete text ships in `stage2/06-cpz-features/files/cz-music-src/LICENSE`, with
the pin and the adaptations in `cz-music-src/UPSTREAM`. Do not relabel it MIT.
