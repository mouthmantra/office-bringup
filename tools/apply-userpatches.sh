#!/usr/bin/env bash
# apply-userpatches.sh: replay wine-tkg userpatches onto a Wine source tree in the
# order wine-tkg applies them (C-locale glob order), stopping at the first patch
# that needs a hand.
#
#   apply-userpatches.sh SRC PATCHDIR [--skip FILE] [--from NAME | --after NAME] [--log FILE]
#
#   SRC       Wine source tree, a git checkout (for example a worktree)
#   PATCHDIR  folder of *.mypatch files
#   --skip    file of patch names to leave out, one per line ('#' starts a comment)
#   --from    start at this patch
#   --after   start after this patch (resume once the patch that stopped a run
#             has been finished by hand)
#   --log     append one line per patch: STATUS NAME [details]
#
# Each patch is applied with `git apply --3way`, so patches that carry index
# lines get a real three-way merge against the file version they were written
# for. If git can't apply it, GNU patch tries with the fuzz wine-tkg allows (2).
# A patch that only applies in reverse is already in the tree and is passed over.
# Sections for server_protocol.h and server/request_*.h are dropped: they are
# regenerated from protocol.def by tools/make_requests afterwards. Changes are
# staged with `git add -A` after each patch, because --3way needs the index to
# match the files; nothing is committed.
#
# Statuses: CLEAN (applies as written, maybe at an offset), 3WAY (context had
# changed and git merged it), FUZZ (GNU patch needed fuzz: check those hunks),
# UPSTREAM, SKIP. The run stops at CONFLICT (markers left in the files listed)
# or FAILED (nothing applied).
set -euo pipefail

src=$1 dir=$2
shift 2
skip_file="" from="" after="" log=/dev/null
while [ $# -gt 0 ]; do
  case "$1" in
    --skip) skip_file=$2; shift ;;
    --from) from=$2; shift ;;
    --after) after=$2; shift ;;
    --log) log=$2; shift ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

export LC_ALL=C
export GENERATED='^diff --git a/(include/wine/server_protocol\.h|server/request_handlers\.h|server/request_trace\.h) '
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

declare -A skip=()
if [ -n "$skip_file" ]; then
  while read -r name _; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    skip[$name]=1
  done < "$skip_file"
fi

# Drop file sections for generated headers. Only git-format patches touch them,
# so cutting at "diff --git" boundaries is enough.
filter() {
  awk '/^diff --git / { drop = ($0 ~ ENVIRON["GENERATED"]) } !drop' "$1"
}

report() { echo "$*" | tee -a "$log"; }

started=1
[ -n "$from$after" ] && started=0
count=0
for p in "$dir"/*.mypatch; do
  name=$(basename "$p" .mypatch)
  if [ "$started" = 0 ]; then
    if [ "$name" = "$after" ]; then started=1; continue; fi
    [ "$name" = "$from" ] || continue
    started=1
  fi
  if [ -n "${skip[$name]:-}" ]; then
    report "SKIP     $name"
    continue
  fi
  filter "$p" > "$tmp/patch"
  count=$((count + 1))

  if git -C "$src" apply --check --whitespace=nowarn "$tmp/patch" > /dev/null 2>&1; then
    status=CLEAN
  else
    status=3WAY
  fi
  if out=$(git -C "$src" apply -v --3way --whitespace=nowarn "$tmp/patch" 2>&1); then
    git -C "$src" add -A
    report "$(printf '%-8s %s' "$status" "$name")"
    continue
  fi
  if grep -q 'with conflicts' <<<"$out"; then
    report "$(printf '%-8s %s: %s' CONFLICT "$name" "$(grep -E '^U ' <<<"$out" | tr '\n' ' ')")"
    exit 1
  fi

  if patch -d "$src" -p1 -N --fuzz=2 --dry-run -s < "$tmp/patch" > "$tmp/dry" 2>&1; then
    out=$(patch -d "$src" -p1 -N --fuzz=2 --no-backup-if-mismatch < "$tmp/patch" 2>&1)
    git -C "$src" add -A
    notes=$(grep -oE '^patching file .*|Hunk #[0-9]+ succeeded at [0-9]+( with fuzz [0-9]+)?( \(offset -?[0-9]+ lines?\))?' <<<"$out" |
            awk '/^patching file/ { f = $3; next } /fuzz/ { printf "%s %s; ", f, $0 }' || true)
    if [ -n "$notes" ]; then report "$(printf '%-8s %s: %s' FUZZ "$name" "$notes")"
    else report "$(printf '%-8s %s' CLEAN "$name")"; fi
    continue
  fi

  if git -C "$src" apply --check -R "$tmp/patch" > /dev/null 2>&1; then
    report "$(printf '%-8s %s' UPSTREAM "$name")"
    continue
  fi

  report "$(printf '%-8s %s' FAILED "$name")"
  sed 's/^/    /' "$tmp/dry" | head -30
  exit 1
done
echo "done: $count patch(es) applied or checked" >&2
