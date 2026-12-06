#!/usr/bin/env bash
# run-office.sh: launch a Microsoft 365 app with the self-built Proton
# bleeding-edge Wine (build-wine/) against the cloned prefix (prefix-bleeding/).
#
#   ./run-office.sh word                  # Word, Wine's own D3D, default logging
#   ./run-office.sh excel --dxvk          # use the DXVK DLLs Bottles put in the prefix
#   ./run-office.sh word --debug +seh,+tid,+loaddll
#   WINE_BUILD=build-merged ./run-office.sh word   # build with Soda's patches
#
# Each run writes its log to logs/<app>-<timestamp>.log and prints the path.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
BUILD="${WINE_BUILD:-$HERE/build-wine}"
export WINEPREFIX="${WINEPREFIX:-$HERE/prefix-bleeding}"
export WINESERVER="$BUILD/server/wineserver"
WINE="$BUILD/wine"
OFFICE='C:\Program Files\Microsoft Office\root\Office16'

usage() {
  sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
  echo "Apps: word excel powerpoint outlook onenote access publisher"
}

app=""
dxvk=0
debug="${WINEDEBUG:-}"
args=()
while [ $# -gt 0 ]; do
  case "$1" in
    word) app=WINWORD ;;
    excel) app=EXCEL ;;
    powerpoint|ppt) app=POWERPNT ;;
    outlook) app=OUTLOOK ;;
    onenote) app=ONENOTE ;;
    access) app=MSACCESS ;;
    publisher) app=MSPUB ;;
    --dxvk) dxvk=1 ;;
    --debug) debug="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; args+=("$@"); break ;;
    *) args+=("$1") ;;
  esac
  shift
done
[ -n "$app" ] || { usage >&2; exit 2; }
[ -x "$WINE" ] || { echo "No Wine build at $BUILD" >&2; exit 1; }

# Bottles ran this before every launch: Click-to-Run needs the package
# locker folder group-writable, or the app stalls at startup.
sh "$WINEPREFIX/drive_c/microsoft365-pre-launch.sh"

# Proton's icu.dll forwards to prebuilt ICU 68 (ubrk_open -> icuuc68.ubrk_open_68).
# Link those DLLs into the prefix, as the proton script does on every launch;
# Office's react-native-win32.dll delay-loads ICU functions through icu.dll.
if [ -d "$HERE/icu68" ]; then
  for f in icuin68 icuuc68 icudt68; do
    ln -sfn "$HERE/icu68/x86_64-windows/$f.dll" "$WINEPREFIX/drive_c/windows/system32/$f.dll"
    ln -sfn "$HERE/icu68/i386-windows/$f.dll" "$WINEPREFIX/drive_c/windows/syswow64/$f.dll"
  done
fi

# The prefix carries DXVK as native d3d11/dxgi overrides. Unless asked,
# force Wine's builtin Direct3D so the baseline doesn't depend on DXVK.
if [ "$dxvk" = 0 ]; then
  export WINEDLLOVERRIDES="d3d8,d3d9,d3d10core,d3d11,d3d12,d3d12core,dxgi=b${WINEDLLOVERRIDES:+;$WINEDLLOVERRIDES}"
fi
[ -n "$debug" ] && export WINEDEBUG="$debug"

mkdir -p "$HERE/logs"
log="$HERE/logs/$app-$(date +%Y%m%d-%H%M%S).log"
echo "Log: $log"
exec "$WINE" "$OFFICE\\$app.EXE" "${args[@]}" >"$log" 2>&1
