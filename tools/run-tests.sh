#!/usr/bin/env bash
# run-tests.sh: run the Office API and msxml checks against a Wine build, in a
# throwaway prefix, on the 64-bit and (for msxml) 32-bit sides.
#
#   tools/run-tests.sh [BUILD_DIR]      (default: build-merged)
#
# The prefix is created under $TMPDIR (or /tmp), one per build, and reused.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
B="$(cd "${1:-$HERE/build-merged}" && pwd)"
tmp="${TMPDIR:-/tmp}"
export WINEPREFIX="$tmp/office-tests-pfx-$(basename "$B")"
export WINESERVER="$B/server/wineserver" WINEDEBUG=-all
export WINEDLLOVERRIDES="mscoree,mshtml="   # no Mono/Gecko install prompts
exe="$tmp/office-api-check.exe"
x86_64-w64-mingw32-gcc -O2 -Wall -o "$exe" "$HERE/tools/office-api-check.c" || exit 1

failures=0
check() {  # check NAME PASS_REGEX COMMAND...
  local name=$1 want=$2 out
  shift 2
  out=$("$B/wine" "$@" 2>&1 | tr -d '\r')
  if grep -qE "$want" <<<"$out"; then
    echo "PASS $name"
  else
    echo "FAIL $name"
    sed 's/^/     /' <<<"$out"
    failures=$((failures + 1))
  fi
}
winpath() { echo "Z:${1//\//\\}"; }

check "Office APIs (64-bit)" '^all checks passed' "$exe"
for bits in 64 32; do
  if [ $bits = 64 ]; then cs='C:\windows\system32\cscript.exe'; else cs='C:\windows\syswow64\cscript.exe'; fi
  check "msxml XSD patterns ($bits-bit)" '^all checks passed' \
    "$cs" //nologo "$(winpath "$HERE/tools/msxml-xsd-pattern-check.js")"
  check "msxml inherited namespaces ($bits-bit)" '^4\. after replaceChild, //appv:Extensions matches: 1$' \
    "$cs" //nologo "$(winpath "$HERE/tools/msxml-namespace-check.js")"
done
"$WINESERVER" -k 2>/dev/null
echo "$failures failure(s)"
[ "$failures" = 0 ]
