#!/usr/bin/env bash
# office-shots.sh: list the mapped Wine windows and save a PNG of the screen and
# of each titled window.
#
#   tools/office-shots.sh OUTDIR [LABEL]
#
# Proton's Wine sets WM_CLASS to "steam_proton" for every window, so windows are
# found by class in the X tree rather than by executable name. SHOTS_ROOT=0
# skips the whole-screen capture (use it on the user's own display).
set -uo pipefail
out=$1 label=${2:-$(date +%H%M%S)}
mkdir -p "$out"
[ "${SHOTS_ROOT:-1}" = 1 ] && import -silent -window root "$out/$label-screen.png"
xwininfo -root -tree | grep -F '("steam_proton" "steam_proton")' |
while read -r id rest; do
  title=$(sed -nE 's/^"(.*)": \(".*$/\1/p' <<<"$rest")
  [ -n "$title" ] || continue
  info=$(xwininfo -id "$id" 2>/dev/null) || continue
  grep -q 'Map State: IsViewable' <<<"$info" || continue
  geom=$(sed -nE 's/^ *-geometry (.*)$/\1/p' <<<"$info")
  file="$out/$label-$id.png"
  import -silent -window "$id" "$file" 2>/dev/null || file="(capture failed)"
  printf '%s  %-14s %s  %s\n' "$id" "$geom" "$title" "$file"
done
