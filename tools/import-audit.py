#!/usr/bin/env python3
"""Find imports that a Wine build cannot satisfy, before the app trips on them.

Two failure modes look different at runtime but come from the same gap:
  - delay import not exported   -> 0xC06D007F from the MSVC delay-load helper
  - normal import not exported  -> Wine's loader patches in a trap, and the
                                   first call dies with "Unimplemented function"
  - import exported as a stub   -> "@ stub" in the .spec: same trap on first call

    import-audit.py PE [PE ...] --wine-build build-wine --wine-src Proton/wine \
                    --prefix prefix-bleeding [--app-dir DIR ...] [--summary]

For each imported DLL the script picks what Wine would load: a DLL next to the
PE or in an --app-dir (native, app-local), then a native DLL in the prefix's
system32 that is not a Wine builtin, else the builtin from the build tree.
Builtin exports are followed through forwarders and checked against the .spec
files for stubs. API-set names (api-ms-win-*, ext-ms-win-*) are not resolved.
"""
import argparse
import os
import re
import subprocess
import sys

IMPORT_HDR = re.compile(r"^\s*offset [0-9a-fA-F]+ (\S+)")
DELAY_HDR = re.compile(r"^\s*grAttrs \S+ offset \S+ (\S+)")
ENTRY = re.compile(r"^\s*[0-9a-fA-F]{8}\s+(\d+)\s+(<by ordinal>|\S+)(?:\s+\(-> ([^)]+)\))?")


def winedump(wd, section, path):
    return subprocess.run([wd, "-j", section, path], capture_output=True,
                          text=True, errors="replace").stdout


def imports(wd, pe):
    """[(kind, dll, [names])] where kind is "import" or "delay".

    By-ordinal entries are named "#<ordinal>"; for named ones the middle
    column is only a hint."""
    out, cur, kind = [], None, None
    for line in winedump(wd, "import", pe).splitlines():
        if line.startswith("Import Table"):
            kind = "import"
            continue
        if line.startswith("Delay Import Table"):
            kind = "delay"
            continue
        if not kind:
            continue
        m = DELAY_HDR.match(line) if kind == "delay" else IMPORT_HDR.match(line)
        if m:
            cur = (kind, m.group(1), [])
            out.append(cur)
            continue
        m = ENTRY.match(line)
        if m and cur:
            cur[2].append("#" + m.group(1) if m.group(2) == "<by ordinal>" else m.group(2))
    return out


def exports(wd, path, cache={}):
    """{name or "#ordinal": forward target or None}"""
    if path not in cache:
        names = {}
        for line in winedump(wd, "export", path).splitlines():
            m = ENTRY.match(line)
            if m:
                names["#" + m.group(1)] = m.group(3)
                if m.group(2) != "<by ordinal>":
                    names[m.group(2)] = m.group(3)
        cache[path] = names
    return cache[path]


def spec_stubs(src, dll, cache={}):
    """Names a builtin's .spec exports as "@ stub" (they trap when called)."""
    stem = dll.lower()[:-4] if dll.lower().endswith(".dll") else dll.lower()
    if stem not in cache:
        stubs = set()
        spec = os.path.join(src, "dlls", stem, stem + ".spec")
        if os.path.exists(spec):
            for line in open(spec, errors="replace"):
                line = line.split("#", 1)[0].strip()
                parts = line.split()
                if len(parts) >= 3 and parts[1] == "stub":
                    stubs.add(parts[-1])
        cache[stem] = stubs
    return cache[stem]


def is_wine_builtin(path):
    with open(path, "rb") as f:
        head = f.read(0x60)
    return b"Wine builtin DLL" in head or b"Wine placeholder DLL" in head


def find_ci(directory, name):
    """Case-insensitive lookup of name inside directory."""
    try:
        for entry in os.listdir(directory):
            if entry.lower() == name.lower():
                return os.path.join(directory, entry)
    except FileNotFoundError:
        pass
    return None


def builtin_path(build, dll):
    base = dll.lower() if "." in dll else dll.lower() + ".dll"
    stem = base[:-4] if base.endswith(".dll") else base
    p = os.path.join(build, "dlls", stem, "x86_64-windows", base)
    return p if os.path.exists(p) else None


def builtin_status(a, wd, dll, name, depth=0):
    """None if the builtin really implements dll!name, else "missing" or "stub"."""
    path = builtin_path(a.wine_build, dll)
    if not path:
        return "missing"
    have = exports(wd, path)
    if name not in have:
        return "missing"
    fwd = have[name]
    if fwd and depth < 4:
        fdll, _, fname = fwd.rpartition(".")
        if not fname.startswith("#"):
            return builtin_status(a, wd, fdll, fname, depth + 1)
        return None
    return "stub" if name in spec_stubs(a.wine_src, dll) else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("pe", nargs="+")
    ap.add_argument("--wine-build", required=True)
    ap.add_argument("--wine-src", required=True)
    ap.add_argument("--prefix", required=True)
    ap.add_argument("--app-dir", action="append", default=[],
                    help="extra folders searched for app-local DLLs")
    ap.add_argument("--summary", action="store_true",
                    help="print only the distinct problems and which PEs hit them")
    a = ap.parse_args()

    wd = os.path.join(a.wine_build, "tools", "winedump", "winedump")
    sys32 = os.path.join(a.prefix, "drive_c", "windows", "system32")
    users = {}  # (status, kind, dll, name) -> {PE basenames}

    for pe in a.pe:
        search = [os.path.dirname(pe)] + a.app_dir
        for kind, dll, names in imports(wd, pe):
            dll_l = dll.lower()
            if dll_l.startswith(("api-ms-", "ext-ms-")):
                continue
            target = next((t for t in (find_ci(d, dll) for d in search) if t), None)
            where = "app-local"
            if not target:
                n = find_ci(sys32, dll)
                if n and not is_wine_builtin(n):
                    target, where = n, "native"
            if target:
                have = exports(wd, target)
                bad = [(n, "missing") for n in names if n not in have]
                label = f"{dll_l} ({where})"
            elif builtin_path(a.wine_build, dll):
                bad = [(n, s) for n in names if (s := builtin_status(a, wd, dll, n))]
                label = f"{dll_l} (builtin)"
            else:
                bad = [("<whole dll>", "missing")]
                label = dll_l
            for n, status in bad:
                users.setdefault((status, kind, label, n), set()).add(os.path.basename(pe))

    for (status, kind, dll, name), pes in sorted(users.items()):
        if a.summary:
            shown = ", ".join(sorted(pes)[:3]) + (" ..." if len(pes) > 3 else "")
            print(f"{status:7} {kind:6} {dll:40} {name:40} {len(pes):3} PE(s): {shown}")
        else:
            print(f"{status:7} {kind:6} {dll:40} {name}")
            for pe in sorted(pes):
                print(f"            used by {pe}")
    print(f"\n{len(users)} problem(s)")
    return 1 if users else 0


if __name__ == "__main__":
    sys.exit(main())
