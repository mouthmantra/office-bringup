#!/usr/bin/env bash
# word-hang-bt.sh: launch Word, wait until it freezes, then save a winedbg
# backtrace of every Word thread and screenshots of its windows.
#
#   tools/word-hang-bt.sh OUTFILE [BUILD_DIR]
#
# Two kinds of freeze are caught: a thread stuck on Wine's loader lock (Wine
# logs 'loader_section" wait timed out'), and a Word window that stops
# answering messages (tools/window-check.c, run every 15 seconds; its reports
# go to OUTFILE.windows).
#
# By default Word runs on a private, invisible display (Xvfb :97), never on the
# user's screen. HANG_DISPLAY=:0 runs it on that existing display instead: that
# is the user's own screen, so ask them first.
#
# A watchdog stops everything in the prefix after HANG_LIMIT seconds (default
# 480, or 180 on a real display), even if this script is killed.
# Needs ntdll-debugger-breakin-skip-loader.mypatch in the build, or winedbg's
# break-in thread queues on the same stuck lock.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
out=$1
B="$(cd "${2:-$HERE/build-merged}" && pwd)"
export WINEPREFIX="$HERE/prefix-bleeding" WINESERVER="$B/server/wineserver"

# HANG_SCREEN sets the hidden screen size; HANG_WM=openbox runs a window manager
# on it, closer to a desktop session than bare Xvfb.
#
# HANG_COMPOSITOR=weston instead runs a headless Weston with Xwayland on the
# Intel GPU through Mesa: the same graphics path as the user's GNOME session,
# still invisible.
xvfb_pid= wm_pid=
if [ -n "${HANG_DISPLAY:-}" ]; then
  export DISPLAY=$HANG_DISPLAY
  limit=${HANG_LIMIT:-180}
else
  export DISPLAY=:97
  unset WAYLAND_DISPLAY
  limit=${HANG_LIMIT:-480}
  if [ "${HANG_COMPOSITOR:-}" = weston ]; then
    wlog="$out.weston.log"
    size=${HANG_SCREEN:-5120x2880}
    __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json \
      weston --backend=headless --renderer=gl --xwayland --width="${size%x*}" --height="${size#*x}" \
             --socket=wayland-hidden --idle-time=0 > "$wlog" 2>&1 &
    xvfb_pid=$!
    for _ in $(seq 100); do grep -q 'display :' "$wlog" && break; sleep 0.2; done
    DISPLAY=$(grep -oE 'display :[0-9]+' "$wlog" | head -1 | awk '{print $2}')
    export __GLX_VENDOR_LIBRARY_NAME=mesa
    sleep 1
  elif ! xdpyinfo -display "$DISPLAY" >/dev/null 2>&1; then
    Xvfb "$DISPLAY" -screen 0 "${HANG_SCREEN:-1920x1080}x24" -nolisten tcp +extension GLX >/dev/null 2>&1 &
    xvfb_pid=$!
    for _ in $(seq 50); do xdpyinfo -display "$DISPLAY" >/dev/null 2>&1 && break; sleep 0.1; done
  fi
  if [ -n "${HANG_WM:-}" ]; then
    "$HANG_WM" >/dev/null 2>&1 & wm_pid=$!
    sleep 1
  fi
fi

# The watchdog runs in its own session, so it still fires if this script, or
# the shell that started it, is killed first.
setsid -f bash -c 'echo $$ > "$1"; sleep "$2"; "$3" -k' _ "$out.watchdog" "$limit" "$WINESERVER"
cleanup() {
  "$WINESERVER" -k 2>/dev/null
  [ -s "$out.watchdog" ] && kill "$(cat "$out.watchdog")" 2>/dev/null
  [ -n "$wm_pid" ] && kill "$wm_pid" 2>/dev/null
  [ -n "$xvfb_pid" ] && kill "$xvfb_pid" 2>/dev/null
}
trap cleanup EXIT
start=$SECONDS
elapsed() { echo $((SECONDS - start)); }

dbg() { WINEDEBUG=-all "$B/wine" winedbg "$@" 2>&1 | tr -d '\r'; }
checker="${TMPDIR:-/tmp}/window-check.exe"
x86_64-w64-mingw32-gcc -O2 -Wall -o "$checker" "$HERE/tools/window-check.c" -luser32 || exit 1
check_windows() {
  local t; t=$(elapsed)
  WINEDEBUG=-all "$B/wine" "$checker" WINWORD.EXE 2>/dev/null | tr -d '\r' | sed "s/^/[${t}s] /" >> "$out.windows"
}

(WINE_BUILD="$B" "$HERE/run-office.sh" word >/dev/null 2>&1 &)
sleep 3
log=$(ls -t "$HERE"/logs/WINWORD-*.log | head -1)
echo "log $log (display $DISPLAY, XMODIFIERS=${XMODIFIERS:-unset}, limit ${limit}s)"
: > "$out.windows"

# Leave 60 seconds of the limit for screenshots and backtraces.
reason= next=20
while [ "$(elapsed)" -lt $((limit - 60)) ]; do
  grep -q 'loader_section" wait timed out' "$log" && { reason="loader lock"; break; }
  if [ "$(elapsed)" -ge $next ]; then
    check_windows
    next=$(( $(elapsed) + 15 ))
    grep -q ' HUNG ' "$out.windows" && { reason="window not answering"; break; }
  fi
  sleep 1
done
check_windows
echo "--- windows (s since launch) ---"; cat "$out.windows"

# On the user's own display only Word's windows are captured, never the screen.
if [ -n "${HANG_DISPLAY:-}" ]; then
  SHOTS_ROOT=0 "$HERE/tools/office-shots.sh" "$(dirname "$out")" "$(basename "$out")"
else
  { xwd -root -silent -display "$DISPLAY" 2>/dev/null | convert xwd:- "$out.png" 2>/dev/null ||
    "$HERE/tools/office-shots.sh" "$(dirname "$out")" "$(basename "$out")-win"; } && echo "screenshot taken"
fi
grep -m1 'loader_section" wait timed out' "$log"
[ -n "$reason" ] || { echo "no freeze within $(elapsed)s"; exit 1; }
echo "freeze at $(elapsed)s: $reason"

# Word's process id and thread ids, from winedbg's process and thread lists.
pid=$(dbg --command "info process" | awk "/'WINWORD.EXE'/ {gsub(/[^0-9a-f]/, \"\", \$1); print \$1; exit}")
dbg --command "info thread" | awk -v pid="$pid" '
  /^ *[0-9a-f]+ / { inword = ($1 == pid) ; next }
  inword && /^\t/ { print $1 }' > "$out.tids"
echo "WINWORD pid $pid, $(wc -l < "$out.tids") threads"
{ sed 's/^/bt 0x/' "$out.tids"; echo detach; } > "$out.cmds"
budget=$((limit - $(elapsed) - 10))
timeout "$budget" "$B/wine" winedbg --file "$out.cmds" "0x$pid" 2>&1 | tr -d '\r' > "$out"
echo "winedbg rc=$?, $(grep -c '^Backtrace' "$out") backtraces in $out"
