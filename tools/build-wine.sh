#!/usr/bin/env bash
# build-wine.sh: build the Office Wine runner from scratch.
#
#   tools/build-wine.sh [--source-only] [--skip-source] [-j N]
#
# 1. Fetches Valve's Proton Wine at the pinned commit (shallow, one commit).
# 2. Applies wine/soda-replay.patch (Soda's userpatches replayed onto that commit)
#    and then patches/series (our fixes), in order.
# 3. Regenerates the files Proton keeps out of git, as Proton's own build does:
#    server protocol headers, Vulkan thunks (downloads Khronos vk.xml/video.xml),
#    syscall tables, configure.
# 4. Configures, builds and installs a relocatable runner tree into dist-merged/,
#    adds wine-mono, and puts Proton's prebuilt ICU 68 DLLs in icu68/ (used by
#    tools/bottles-setup.sh and run-office.sh).
#
# Directories (inside the repository, ignored by git): wine-merged/ (source),
# build-merged/ (objects), dist-merged/ (runner), icu68/; override with SRC, BUILD,
# DEST and ICU in the environment.
#   --source-only   stop after step 3
#   --skip-source   reuse an existing, already patched wine-merged/ (steps 4 only)
set -euo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
SRC=${SRC:-$R/wine-merged} BUILD=${BUILD:-$R/build-merged} DEST=${DEST:-$R/dist-merged} ICU=${ICU:-$R/icu68}

WINE_URL=https://github.com/ValveSoftware/wine
WINE_COMMIT=66fd96e326cbc1ca2eb2a09b09b12deaf01f963e   # Proton bleeding-edge, 2026-12-05
PROTON_URL=https://github.com/ValveSoftware/Proton
PROTON_COMMIT=373b001cc5072816d17faec35f2ef1ad9f201385 # experimental-bleeding-edge-11.0-487819-20261205
MONO_VERSION=10.4.1
MONO_SHA256=071f4b2887e1c97a11d791ff3d65be9429eed6dec4c2708888bfd546ba358e23
ICU_x86_64_SHA256=5fc3a5cf3af42d96f11c59db3033401ebd9488a2807175dd1931c873ca9a3387
ICU_x86_SHA256=baca946cfcd542ef6db86193660dfd65040673ce293ee46ad9442fdd3286b640
ICU_LICENSE_SHA256=01edac20612b1e590c1c1cfb02b7218c6adc7b0a944eda7a1e03aeee10725aed

source_only=0 skip_source=0 jobs=$(nproc)
while [ $# -gt 0 ]; do
  case "$1" in
    --source-only) source_only=1 ;;
    --skip-source) skip_source=1 ;;
    -j) jobs=$2; shift ;;
    -j*) jobs=${1#-j} ;;
    *) sed -n '2,20p' "$0"; exit 2 ;;
  esac
  shift
done

die() { echo "build-wine: $*" >&2; exit 1; }
fetch() { # URL SHA256 FILE
  curl -fL --retry 3 -o "$3.part" "$1"
  echo "$2  $3.part" | sha256sum -c --quiet - || { rm -f "$3.part"; die "checksum mismatch for $1"; }
  mv "$3.part" "$3"
}

if [ "$skip_source" = 0 ]; then
  [ -e "$SRC" ] && die "$SRC exists; remove it, or use --skip-source to build it as it is"
  echo "== fetching Proton Wine $WINE_COMMIT"
  git init -q "$SRC"
  git -C "$SRC" fetch -q --depth 1 "$WINE_URL" "$WINE_COMMIT"
  git -C "$SRC" checkout -q FETCH_HEAD
  echo "== applying the Soda layer"
  git -C "$SRC" apply --binary "$R/wine/soda-replay.patch"
  echo "== applying our patches"
  while read -r p; do
    case "$p" in ''|'#'*) continue ;; esac
    echo "   $p"
    git -C "$SRC" apply "$R/patches/$p.mypatch"
  done < "$R/patches/series"
  echo "== regenerating generated sources"
  (cd "$SRC" && tools/make_requests)
  mkdir -p "$BUILD/.cache"
  (cd "$SRC" && XDG_CACHE_HOME="$BUILD/.cache" dlls/winevulkan/make_vulkan)
  (cd "$SRC" && tools/make_specfiles)
  (cd "$SRC" && autoreconf -fi)
fi
[ -x "$SRC/configure" ] || die "no $SRC/configure"
[ "$source_only" = 1 ] && { echo "source ready in $SRC"; exit 0; }

echo "== configuring"
mkdir -p "$BUILD"
cc=gcc x64=x86_64-w64-mingw32-gcc x86=i686-w64-mingw32-gcc
if command -v ccache > /dev/null; then cc="ccache $cc" x64="ccache $x64" x86="ccache $x86"; fi
(cd "$BUILD" && "$SRC/configure" --prefix="$DEST" --enable-archs=x86_64,i386 --with-mingw \
    --disable-tests --without-oss --without-capi --without-netapi --without-ffmpeg \
    CC="$cc" x86_64_CC="$x64" i386_CC="$x86")
echo "== building"
make -C "$BUILD" -j"$jobs"
make -C "$BUILD" -j"$jobs" install
rm -rf "$DEST/include"

echo "== runner extras"
mkdir -p "$DEST/share/wine/mono"
mono=$DEST/share/wine/mono/wine-mono-$MONO_VERSION-x86.msi
[ -f "$mono" ] || fetch "https://dl.winehq.org/wine/wine-mono/$MONO_VERSION/wine-mono-$MONO_VERSION-x86.msi" "$MONO_SHA256" "$mono"
mkdir -p "$ICU/x86_64-windows" "$ICU/i386-windows"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fetch "$PROTON_URL/raw/$PROTON_COMMIT/icu/icu-6.8.2-x86_64.tar.xz" "$ICU_x86_64_SHA256" "$tmp/x86_64.tar.xz"
fetch "$PROTON_URL/raw/$PROTON_COMMIT/icu/icu-6.8.2-x86.tar.xz" "$ICU_x86_SHA256" "$tmp/x86.tar.xz"
fetch "$PROTON_URL/raw/$PROTON_COMMIT/icu/LICENSE" "$ICU_LICENSE_SHA256" "$ICU/LICENSE"
tar -xJf "$tmp/x86_64.tar.xz" -C "$ICU/x86_64-windows"
tar -xJf "$tmp/x86.tar.xz" -C "$ICU/i386-windows"
echo "runner ready: $DEST ($("$DEST/bin/wine" --version))"
echo "next: tools/bottles-setup.sh --check"
