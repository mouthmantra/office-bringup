#!/usr/bin/env bash
# soda-office-fix.sh: rebuild Soda with the msxml3 namespace fix, install it in
# Bottles, verify the fix, point a bottle at it, and run the Office installer.
#
# Every stage can be skipped, so you can rerun only the part you need.
# Run with --help for the options.

set -euo pipefail

APP=com.usebottles.bottles
BOTTLES="$HOME/.var/app/$APP/data/bottles"
HERE="$(cd "$(dirname "$0")" && pwd)"

# Defaults (override with options)
PATCH="$HERE/msxml3-node-xml-inherited-namespaces.mypatch"
CHECK_JS="$HERE/msxml-namespace-check.js"
USERPATCHES=""            # folder your recipe reads .mypatch files from
RECIPE_DIR=""             # where to run the build command
BUILD_CMD=""              # e.g. "./non-makepkg-build.sh"
ARTIFACT_DIR=""           # where the finished soda-*.tar.xz lands (default: RECIPE_DIR)
RUNNER_ARCHIVE=""         # skip the build and install this archive instead
RUNNER_NAME=""            # name in Bottles (default: <archive folder>-msxmlfix)
BOTTLE_DIR="-Hi"          # bottle folder under bottles/ (your " Hi" bottle)
OFFICE_SETUP="$HOME/Downloads/OfficeSetup.exe"
SKIP_INSTALL=0
SKIP_SWITCH=0
SKIP_OFFICE=0

usage() {
cat <<EOF
Usage: $(basename "$0") [options]

Build (pick one):
  --recipe-dir DIR        Folder to run the build in
  --build-cmd "CMD"       Build command, run inside --recipe-dir
  --userpatches DIR       Copy the patch here before building
                          (default: DIR/wine-tkg-userpatches if it exists)
  --artifact-dir DIR      Where the built soda-*.tar.xz appears (default: recipe dir)
  --runner-archive FILE   Skip building; install this soda-*.tar.xz

Install and test:
  --runner-name NAME      Runner folder name in Bottles (default: <name>-msxmlfix)
  --bottle DIR            Bottle folder name (default: "-Hi")
  --office-setup FILE     OfficeSetup.exe path (default: ~/Downloads/OfficeSetup.exe)
  --patch FILE            Patch file (default: next to this script)
  --check-js FILE         Verification script (default: next to this script)

Skip stages:
  --no-install            Stop after building
  --no-switch             Don't change the bottle's runner
  --no-office             Don't run the Office installer

Example:
  $(basename "$0") --recipe-dir ~/Projects/soda --build-cmd "./build.sh"
  $(basename "$0") --runner-archive ~/Projects/soda/out/soda-11.0-40-x86_64.tar.xz
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --recipe-dir)     RECIPE_DIR="$2"; shift 2 ;;
    --build-cmd)      BUILD_CMD="$2"; shift 2 ;;
    --userpatches)    USERPATCHES="$2"; shift 2 ;;
    --artifact-dir)   ARTIFACT_DIR="$2"; shift 2 ;;
    --runner-archive) RUNNER_ARCHIVE="$2"; shift 2 ;;
    --runner-name)    RUNNER_NAME="$2"; shift 2 ;;
    --bottle)         BOTTLE_DIR="$2"; shift 2 ;;
    --office-setup)   OFFICE_SETUP="$2"; shift 2 ;;
    --patch)          PATCH="$2"; shift 2 ;;
    --check-js)       CHECK_JS="$2"; shift 2 ;;
    --no-install)     SKIP_INSTALL=1; shift ;;
    --no-switch)      SKIP_SWITCH=1; shift ;;
    --no-office)      SKIP_OFFICE=1; shift ;;
    -h|--help)        usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok()   { printf '    \033[32m%s\033[0m\n' "$*"; }
die()  { printf '\n\033[31mError: %s\033[0m\n' "$*" >&2; exit 1; }

# Runs a command inside the Bottles sandbox, so Wine sees the same libraries
# Bottles gives it. Extra arguments arrive as $1, $2, ... in the snippet.
in_bottles() {
  local extra=()
  while [ "${1:-}" = "--fs" ]; do extra+=("--filesystem=$2"); shift 2; done
  local snippet="$1"; shift
  flatpak run "${extra[@]}" --command=bash "$APP" -c "$snippet" bash "$@"
}

bottles_running() { flatpak ps --columns=application 2>/dev/null | grep -qx "$APP"; }

command -v flatpak >/dev/null || die "flatpak not found."
[ -d "$BOTTLES" ] || die "Bottles data folder not found at $BOTTLES."
[ -f "$CHECK_JS" ] || die "Verification script not found: $CHECK_JS"

# 1. Patch and build -------------------------------------------------------
if [ -z "$RUNNER_ARCHIVE" ]; then
  [ -n "$RECIPE_DIR" ] && [ -n "$BUILD_CMD" ] ||
    die "Give --recipe-dir and --build-cmd to build, or --runner-archive to use an existing build."
  [ -d "$RECIPE_DIR" ] || die "Recipe folder not found: $RECIPE_DIR"
  [ -f "$PATCH" ] || die "Patch not found: $PATCH"

  if [ -z "$USERPATCHES" ] && [ -d "$RECIPE_DIR/wine-tkg-userpatches" ]; then
    USERPATCHES="$RECIPE_DIR/wine-tkg-userpatches"
  fi
  [ -n "$USERPATCHES" ] || die "Couldn't find wine-tkg-userpatches; pass --userpatches."
  [ -d "$USERPATCHES" ] || die "Userpatches folder not found: $USERPATCHES"

  step "Adding the msxml3 patch to $USERPATCHES"
  dest="$USERPATCHES/$(basename "$PATCH")"
  if [ -f "$dest" ] && cmp -s "$PATCH" "$dest"; then
    ok "Already there."
  else
    cp "$PATCH" "$dest"; ok "Copied $(basename "$PATCH")."
  fi

  step "Building Soda (this takes a while)"
  stamp="$(mktemp)"
  ( cd "$RECIPE_DIR" && bash -c "$BUILD_CMD" ) || die "The build command failed."

  ARTIFACT_DIR="${ARTIFACT_DIR:-$RECIPE_DIR}"
  RUNNER_ARCHIVE="$(set +o pipefail; find "$ARTIFACT_DIR" -maxdepth 3 -type f -name 'soda-*.tar.xz' \
      ! -name '*-symbols.tar.xz' -newer "$stamp" -printf '%T@ %p\n' 2>/dev/null |
      sort -nr | head -1 | cut -d' ' -f2-)"
  rm -f "$stamp"
  [ -n "$RUNNER_ARCHIVE" ] || die "Build finished, but no new soda-*.tar.xz turned up in $ARTIFACT_DIR. Pass --artifact-dir."
  ok "Built $(basename "$RUNNER_ARCHIVE")."
fi
[ -f "$RUNNER_ARCHIVE" ] || die "Runner archive not found: $RUNNER_ARCHIVE"

if [ "$SKIP_INSTALL" = 1 ]; then
  ok "Stopping after the build (--no-install)."; exit 0
fi

# 2. Install the runner ----------------------------------------------------
step "Installing the runner into Bottles"
# head closes the pipe early; that SIGPIPE is expected, not an error.
top="$(set +o pipefail; tar -tJf "$RUNNER_ARCHIVE" | head -1 | cut -d/ -f1)"
[ -n "$top" ] || die "Couldn't read $RUNNER_ARCHIVE."
RUNNER_NAME="${RUNNER_NAME:-$top-msxmlfix}"
RUNNER_DIR="$BOTTLES/runners/$RUNNER_NAME"

if [ -e "$RUNNER_DIR" ]; then
  ok "Replacing the existing $RUNNER_NAME."
  old="$BOTTLES/temp/$RUNNER_NAME.old.$$"
  mv "$RUNNER_DIR" "$old"
  trap 'rm -rf "$old"' EXIT
fi
tmp="$(mktemp -d "$BOTTLES/temp/runner.XXXXXX")"
tar -xJf "$RUNNER_ARCHIVE" -C "$tmp"
mv "$tmp/$top" "$RUNNER_DIR"
rmdir "$tmp"
[ -x "$RUNNER_DIR/bin/wine" ] || die "Installed runner has no bin/wine."
ok "Installed as $RUNNER_NAME."

# 3. Verify the fix in a throwaway prefix ---------------------------------
step "Checking the msxml fix with the new runner"
cp "$CHECK_JS" "$BOTTLES/temp/msxml-namespace-check.js"
testpfx="$BOTTLES/temp/msxml-check-prefix"
rm -rf "$testpfx"
result="$(in_bottles '
  export WINEPREFIX="$2" WINEDEBUG=-all
  js="Z:${3//\//\\}"   # Windows programs need the Z: form of a Linux path
  "$1/bin/wine" cscript //nologo "$js" 2>/dev/null
  "$1/bin/wineserver" -k 2>/dev/null || true
' "$RUNNER_DIR" "$testpfx" "$BOTTLES/temp/msxml-namespace-check.js" | tr -d '\r')"
rm -rf "$testpfx" "$BOTTLES/temp/msxml-namespace-check.js"
printf '%s\n' "$result" | sed 's/^/    /'

if printf '%s\n' "$result" | grep -q 'xmlns:appv=' &&
   printf '%s\n' "$result" | grep -q 'Extensions matches: 1'; then
  ok "Fix confirmed: the namespace survives the round trip."
else
  die "The new runner still drops the namespace. Check that the patch was applied in the build log."
fi

# 4. Point the bottle at the new runner -----------------------------------
BOTTLE_PATH="$BOTTLES/bottles/$BOTTLE_DIR"
if [ "$SKIP_SWITCH" = 0 ] || [ "$SKIP_OFFICE" = 0 ]; then
  [ -f "$BOTTLE_PATH/bottle.yml" ] || die "Bottle not found: $BOTTLE_PATH"
  if bottles_running; then
    die "Bottles (or something in its sandbox) is still running. Quit it fully and rerun; only one Wine server may use the bottle."
  fi
fi

if [ "$SKIP_SWITCH" = 0 ]; then
  step "Switching bottle \"$BOTTLE_DIR\" to $RUNNER_NAME"
  cp "$BOTTLE_PATH/bottle.yml" "$BOTTLE_PATH/bottle.yml.bak"
  sed -i "s|^Runner: .*|Runner: $RUNNER_NAME|" "$BOTTLE_PATH/bottle.yml"
  grep -q "^Runner: $RUNNER_NAME\$" "$BOTTLE_PATH/bottle.yml" || die "Couldn't update bottle.yml (backup kept as bottle.yml.bak)."
  ok "Done (previous settings saved as bottle.yml.bak)."
fi

if [ "$SKIP_OFFICE" = 1 ]; then
  ok "Skipping the Office installer (--no-office)."; exit 0
fi

# 5. Run the Office installer ---------------------------------------------
[ -f "$OFFICE_SETUP" ] || die "OfficeSetup.exe not found at $OFFICE_SETUP; pass --office-setup."
step "Running the Office installer (leave it alone until it finishes)"
start="$(date +%s)"
log="$BOTTLE_PATH/drive_c/office-install.log"
in_bottles --fs "$(dirname "$OFFICE_SETUP")" '
  export WINEPREFIX="$2" WINEDEBUG=-all
  "$1/bin/wine" "$3" 2> "$4"
  # The Click-to-Run service keeps running after setup closes; stop it so the
  # bottle is free for Bottles again.
  sleep 5
  "$1/bin/wineserver" -k 2>/dev/null || true
' "$RUNNER_DIR" "$BOTTLE_PATH" "$OFFICE_SETUP" "$log" || true

# 6. Report ----------------------------------------------------------------
step "Checking the result"
temp="$BOTTLE_PATH/drive_c/users/$USER/AppData/Local/Temp"
failed=0
if [ -d "$temp" ]; then
  while IFS= read -r f; do
    if iconv -f UTF-16LE -t UTF-8 "$f" 2>/dev/null | grep -qE 'Result.Code": 30088|ErrorCode": 30088'; then
      failed=1; echo "    30088 found in $(basename "$f")"
    fi
  done < <(find "$temp" -maxdepth 1 -name '*.log' -newermt "@$start" 2>/dev/null)
fi
word="$BOTTLE_PATH/drive_c/Program Files/Microsoft Office/root/Office16/WINWORD.EXE"

if [ "$failed" = 0 ] && [ -f "$word" ]; then
  ok "Office installed. Word is at C:\\Program Files\\Microsoft Office\\root\\Office16\\WINWORD.EXE."
elif [ "$failed" = 1 ]; then
  die "The installer still hit 30088. Its logs are in $temp; Wine's output is in $log."
else
  die "The installer exited without installing Word and without a 30088 error. Its logs are in $temp; Wine's output is in $log."
fi
