# Microsoft 365 on Linux, through Wine and Bottles

A Wine build and the tooling around it to run Microsoft 365 desktop apps (Click-to-Run)
on Linux, in a [Bottles](https://usebottles.com) bottle. Word is the benchmark; PowerPoint
is next.

Not affiliated with Microsoft, Valve, or the Bottles/Soda projects. You need your own
Microsoft 365 subscription.

## Status (2026-12-06)

| | |
|---|---|
| Word | Works: Microsoft-account sign-in, licensing, editing; text caret and menus fixed; typing latency fine. |
| Bottles | Runner installs as a normal Bottles runner; registry settings kept as a bottle registry rule; launchers via "Add Desktop Entry". |
| PowerPoint | Starts in the test prefix; in Bottles, a black window after sign-in and license acceptance (open). |
| Excel, Outlook, OneNote | Untested. |

Details, causes and dead ends: [docs/findings.md](docs/findings.md).

## How the Wine build is made

```
Proton Wine 66fd96e3 (Valve, bleeding-edge)
 + wine/soda-replay.patch     Soda's userpatches (Bottles' Soda runner), replayed onto it
 + patches/series             our fixes, in order
 + Wine's generators          server headers, Vulkan thunks, syscall tables, configure
 = the runner (tools/build-wine.sh)
```

`tools/build-wine.sh` reproduces the exact source tree we test, byte for byte, and
builds a relocatable runner tree in `dist-merged/`, with wine-mono and Proton's
prebuilt ICU 68 DLLs (downloads are pinned by SHA-256).

## Build

We build in a Debian sid container (distrobox). On Fedora Silverblue, distrobox comes
from `rpm-ostree install distrobox` (reboot afterwards); Fedora's toolbox with Fedora
packages should work too but is untested.

```bash
distrobox create --name wine-build --image docker.io/library/debian:sid
distrobox enter wine-build
sudo apt-get install -y --no-install-recommends build-essential git curl ca-certificates xz-utils \
  gcc-mingw-w64-x86-64 gcc-mingw-w64-i686 binutils-mingw-w64 bison flex autoconf gettext perl python3 \
  pkg-config ccache libgnutls28-dev libpulse-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  libx11-dev libxcomposite-dev libxcursor-dev libxfixes-dev libxi-dev libxrandr-dev libxinerama-dev \
  libxext-dev libxrender-dev libxxf86vm-dev libgl-dev libegl-dev libvulkan-dev libwayland-dev \
  libxkbcommon-dev libxkbregistry-dev libsdl2-dev libudev-dev libusb-1.0-0-dev libdbus-1-dev \
  libkrb5-dev libpcsclite-dev libfontconfig-dev libfreetype-dev libgcrypt20-dev libcups2-dev
tools/build-wine.sh
```

The sign-in window also needs `python3`, PyGObject and the WebKit2GTK 4.1 typelib where
Wine runs (`python3-gi gir1.2-webkit2-4.1` on Debian); Bottles' GNOME runtime has them.

## Install into Bottles

Bottles (Flatpak) and the bottle must be closed. The bottle must already have Office
installed (see [docs/handoff-2026-12-05.md](docs/handoff-2026-12-05.md) for how ours
was installed with the Soda runner) and programs named Word, Excel and PowerPoint.

```bash
BOTTLE=<bottle folder> tools/bottles-setup.sh --check   # shows what would change
BOTTLE=<bottle folder> tools/bottles-setup.sh --apply
```

It backs up the bottle's config and registry to `backups/`, then:
- installs `dist-merged` as the runner `office-wine-20261206` (with wine-mono);
- sets the bottle to that runner and Windows 10, adds the registry rule
  "Office on Wine", and file types for Word, Excel and PowerPoint;
- writes the registry values now: `EnableWinCompBackEnd\_all=0` (keeps licensed Office
  off Windows.UI.Composition, which Wine only stubs), `UseXIM=N`, animations off;
- copies the ICU 68 DLLs into the bottle.

Then, in Bottles: start Word, sign in, accept the license, and use **Add Desktop Entry**
for Word, Excel and PowerPoint. For Office's own Open/Save dialogs to see ~/Documents:

```bash
flatpak override --user --filesystem=xdg-documents com.usebottles.bottles
```

## Layout

| Path | |
|---|---|
| `wine/soda-replay.patch` | The Soda layer (see [wine/README.md](wine/README.md)). |
| `patches/` | Our Wine patches; `series` is the order. `unused/` were for plain Proton Wine. |
| `tools/build-wine.sh` | Fetch, patch, generate, build, install the runner. |
| `tools/bottles-setup.sh` | Install the runner into Bottles and set up the Office bottle. |
| `run-office.sh` | Run an Office app from a local build against a test prefix (`prefix-bleeding/`). |
| `tools/apply-userpatches.sh`, `tools/soda-skip.txt` | How the Soda layer was produced. |
| `tools/run-tests.sh`, `tools/office-api-check.c`, `tools/msxml-*-check.js` | API and msxml regression checks. |
| `tools/word-hang-bt.sh`, `tools/office-diag.py`, `tools/office-shots.sh`, `tools/import-audit.py`, `tools/window-check.c`, `tools/layered-child-race.c` | Diagnostics used during the bring-up. |
| `tools/legacy/soda-office-fix.sh` | First approach: rebuild Soda with the msxml fix. |
| `docs/` | Findings and the original hand-off notes. |

## License and credits

Wine and patches to it are under the GNU LGPL 2.1 or later ([LICENSE](LICENSE)); the
rest of this repository is released under the same terms.

- [Wine](https://www.winehq.org) and Valve's [Proton](https://github.com/ValveSoftware/Proton) Wine.
- [Soda](https://github.com/bottlesdevs/wine) by the Bottles developers: the
  userpatches in `wine/soda-replay.patch` are their work (Soda credits Wine4Office for
  parts of its authentication and HTTP/JSON code).
- ICU 68 DLLs (Unicode license) and wine-mono are downloaded at build time, not
  redistributed here.
