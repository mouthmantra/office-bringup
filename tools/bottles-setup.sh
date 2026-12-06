#!/usr/bin/env bash
# bottles-setup.sh: install our merged Wine build (dist-merged) as a Bottles runner
# and set up the Office bottle for it, with the settings Office needs on this Wine.
#
#   tools/bottles-setup.sh --check   # show what would change, change nothing
#   tools/bottles-setup.sh --apply   # do it (Bottles and Office must be closed)
#
# What --apply changes (everything it touches in the bottle is backed up first,
# to backups/bottle-<name>-<time>/):
#   1. copies dist-merged (tools/build-wine.sh) to Bottles' runners/<RUNNER>, with
#      wine-mono (from dist-merged, or else from a Soda runner: same version);
#   2. bottle.yml: Runner -> RUNNER, Windows -> win10, a registry rule "Office on
#      Wine" (re-applied by Bottles after component changes), and file extensions
#      for the Word, Excel and PowerPoint programs (used by Add Desktop Entry);
#   3. user.reg: the same values as the rule, written now:
#      - Office\16.0\Common\Graphics\EnableWinCompBackEnd "_all"=0: keep licensed
#        Office off Windows.UI.Composition (stubbed: no caret, broken menus)
#      - Office\16.0\Common\Graphics "DisableAnimations"=1
#      - Wine\X11 Driver "UseXIM"="N" (no ibus XIM round trip per key)
#      - Control Panel\Desktop UserPreferencesMask: client-area animations off
#   4. copies Proton's prebuilt ICU 68 DLLs into system32/syswow64 (Office's
#      react-native-win32.dll needs them through icu.dll).
set -euo pipefail
H=$(cd "$(dirname "$0")/.." && pwd)
BD=${BD:-$HOME/.var/app/com.usebottles.bottles/data/bottles}
RUNNER=${RUNNER:-office-wine-20261206}
BOTTLE=${BOTTLE:--Hi}
SODA=${SODA:-$BD/runners/soda-11.0-39-experimental-x86_64-msxmlfix}
RUNNER_SRC=${RUNNER_SRC:-$H/dist-merged}
B=$BD/bottles/$BOTTLE
mode=${1:-}
case "$mode" in --check|--apply) ;; *) sed -n '2,8p' "$0"; exit 2;; esac

[ -x "$RUNNER_SRC/bin/wine" ] || { echo "no $RUNNER_SRC/bin/wine: run tools/build-wine.sh"; exit 1; }
[ -f "$H/icu68/x86_64-windows/icuuc68.dll" ] || { echo "no icu68/: run tools/build-wine.sh"; exit 1; }
[ -f "$B/bottle.yml" ] || { echo "no bottle at $B"; exit 1; }
mono=$( (ls "$RUNNER_SRC"/share/wine/mono/wine-mono-*.msi "$SODA"/share/wine/mono/wine-mono-*.msi 2>/dev/null || true) | head -1)
[ -n "$mono" ] || { echo "no wine-mono in $RUNNER_SRC or $SODA"; exit 1; }

# Refuse while Bottles or anything in this bottle runs: Bottles rewrites bottle.yml
# and wineserver rewrites user.reg on exit, which would undo the edits.
busy=$(BOTTLE_DIR=$B python3 -I - <<'EOF'
import os
bottle = os.path.realpath(os.environ['BOTTLE_DIR'])
me = {str(os.getpid()), str(os.getppid())}
for pid in filter(str.isdigit, os.listdir('/proc')):
    if pid in me:
        continue
    try:
        cmd = open(f'/proc/{pid}/cmdline', 'rb').read().replace(b'\0', b' ').decode(errors='replace')
        env = open(f'/proc/{pid}/environ', 'rb').read().split(b'\0')
    except OSError:
        continue
    prefix = next((e[11:].decode(errors='replace') for e in env if e.startswith(b'WINEPREFIX=')), '')
    if '/app/bin/bottles' in cmd or (prefix and os.path.realpath(prefix) == bottle) or bottle in cmd:
        print(pid, cmd[:100])
EOF
)
if [ -n "$busy" ]; then echo "Close Bottles and Office first. Still running:"; echo "$busy"; exit 1; fi

if [ "$mode" = --apply ]; then
  bk=$H/backups/bottle-${BOTTLE#-}-$(date +%Y%m%d-%H%M%S)
  mkdir -p "$bk"
  cp -a "$B"/bottle.yml "$B"/user.reg "$B"/system.reg "$B"/userdef.reg "$bk"/
  echo "backup: $bk"
fi

export H BD RUNNER B mode
python3 -I - <<'EOF'
import os, re, yaml
H, BD, RUNNER, B, mode = (os.environ[k] for k in ('H', 'BD', 'RUNNER', 'B', 'mode'))
apply = mode == '--apply'

RULE_KEYS = r'''REGEDIT4

[HKEY_CURRENT_USER\Software\Microsoft\Office\16.0\Common\Graphics\EnableWinCompBackEnd]
"_all"=dword:00000000

[HKEY_CURRENT_USER\Software\Microsoft\Office\16.0\Common\Graphics]
"DisableAnimations"=dword:00000001

[HKEY_CURRENT_USER\Software\Wine\X11 Driver]
"UseXIM"="N"

[HKEY_CURRENT_USER\Control Panel\Desktop]
"UserPreferencesMask"=hex:30,00,02,80,10,00,00,00
'''
RULE = {
    'name': 'Office on Wine',
    'description': 'Keep licensed Office on D3D (no Windows.UI.Composition), no XIM, no animations',
    'keys': RULE_KEYS,
    'triggers': ['components'],
    'run_once': False,
}
EXTENSIONS = {
    'Word': ['docx', 'doc', 'docm', 'dotx', 'dotm'],
    'Excel': ['xlsx', 'xls', 'xlsm', 'xltx', 'xltm'],
    'PowerPoint': ['pptx', 'ppt', 'pptm', 'ppsx', 'potx'],
}

# --- bottle.yml
path = os.path.join(B, 'bottle.yml')
cfg = yaml.safe_load(open(path))
changes = []
if cfg.get('Runner') != RUNNER:
    changes.append(f"Runner: {cfg.get('Runner')} -> {RUNNER}"); cfg['Runner'] = RUNNER
if cfg.get('Windows') != 'win10':
    changes.append(f"Windows: {cfg.get('Windows')} -> win10"); cfg['Windows'] = 'win10'
rules = [r for r in (cfg.get('Registry_Rules') or []) if r.get('name') != RULE['name']]
if (cfg.get('Registry_Rules') or []) != rules + [RULE]:
    changes.append(f"Registry_Rules: add/update '{RULE['name']}'")
cfg['Registry_Rules'] = rules + [RULE]
for prog in (cfg.get('External_Programs') or {}).values():
    ext = EXTENSIONS.get(prog.get('name'))
    if ext and prog.get('file_extensions') != ext:
        changes.append(f"{prog['name']}: file_extensions -> {', '.join(ext)}")
        prog['file_extensions'] = ext
print('bottle.yml:'); [print('  ' + c) for c in changes or ['(no change)']]
if apply and changes:
    with open(path + '.new', 'w') as f:
        class Dumper(yaml.SafeDumper):
            pass
        def text(dumper, s):   # multi-line strings (the rule's .reg text) as literal blocks
            return dumper.represent_scalar('tag:yaml.org,2002:str', s, style='|' if '\n' in s else None)
        Dumper.add_representer(str, text)
        yaml.dump(cfg, f, Dumper=Dumper, indent=4, default_flow_style=False, allow_unicode=True, sort_keys=True)
    os.replace(path + '.new', path)

# --- user.reg (Wine's text format; keys are relative to HKCU, backslashes doubled)
VALUES = [
    (r'Software\\Microsoft\\Office\\16.0\\Common\\Graphics\\EnableWinCompBackEnd', '"_all"', 'dword:00000000'),
    (r'Software\\Microsoft\\Office\\16.0\\Common\\Graphics', '"DisableAnimations"', 'dword:00000001'),
    (r'Software\\Wine\\X11 Driver', '"UseXIM"', '"N"'),
    (r'Control Panel\\Desktop', '"UserPreferencesMask"', 'hex:30,00,02,80,10,00,00,00'),
]
path = os.path.join(B, 'user.reg')
lines = open(path, encoding='utf-8', errors='surrogateescape').read().split('\n')
print('user.reg:')
for key, name, data in VALUES:
    head = f'[{key}]'
    i = next((n for n, l in enumerate(lines) if l == head or l.startswith(head + ' ')), None)
    if i is None:
        print(f'  new key {key}: {name}={data}')
        while lines and lines[-1] == '': lines.pop()
        lines += ['', f'{head} 1796590000', f'{name}={data}']
        continue
    j = i + 1
    while j < len(lines) and not lines[j].startswith('['):
        if lines[j].startswith(name + '='):
            break
        j += 1
    if j < len(lines) and lines[j].startswith(name + '='):
        old = lines[j]
        k = j + 1
        while old.endswith('\\') and k < len(lines):     # continued hex lines
            old = old[:-1] + lines[k].strip(); del lines[k]
        if old == f'{name}={data}':
            print(f'  {key}: {name} already {data}'); continue
        print(f'  {key}: {name} {old.split("=", 1)[1][:40]} -> {data}')
        lines[j] = f'{name}={data}'
    else:
        k = i + 1
        while k < len(lines) and lines[k].startswith('#'): k += 1
        print(f'  {key}: add {name}={data}')
        lines.insert(k, f'{name}={data}')
if apply:
    with open(path + '.new', 'w', encoding='utf-8', errors='surrogateescape') as f:
        f.write('\n'.join(lines).rstrip('\n') + '\n')
    os.replace(path + '.new', path)
EOF

dest=$BD/runners/$RUNNER
echo "runner: $RUNNER_SRC -> $dest (+ $(basename "$mono"))$([ -e "$dest" ] && echo ' [exists: left as is]')"
echo "ICU 68: icuuc68/icuin68/icudt68 -> drive_c/windows/system32 + syswow64"
[ "$mode" = --apply ] || { echo "(check only: nothing changed)"; exit 0; }

if [ ! -e "$dest" ]; then
  cp -a --reflink=auto "$RUNNER_SRC" "$dest.partial"
  rm -rf "$dest.partial/include"
  mkdir -p "$dest.partial/share/wine/mono"
  [ -f "$dest.partial/share/wine/mono/$(basename "$mono")" ] || cp -a --reflink=auto "$mono" "$dest.partial/share/wine/mono/"
  mv "$dest.partial" "$dest"
  echo "runner installed: $dest ($("$dest/bin/wine" --version))"
fi
for f in icuuc68 icuin68 icudt68; do
  for a in x86_64-windows:system32 i386-windows:syswow64; do
    dst=$B/drive_c/windows/${a#*:}/$f.dll
    rm -f "$dst"
    cp "$H/icu68/${a%%:*}/$f.dll" "$dst"
  done
done
echo "done. Next, in Bottles: open the bottle, sign in to Office, then Add Desktop Entry for Word, Excel, PowerPoint."
