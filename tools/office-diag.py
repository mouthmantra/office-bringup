#!/usr/bin/env python3
"""office-diag.py: summarise what Office itself logged as failing in a run.

Word writes its telemetry events to a tab-separated diagnostics log under
%TEMP%\\Diagnostics\\WINWORD (one JSON "SendEvent" payload per line). This lists
the events that report Activity.Success=false or carry a non-zero error field,
grouped and counted, so runs on different Wine builds can be compared.

    tools/office-diag.py PREFIX [--app WINWORD] [--log FILE] [--all]

With no --log, the newest log for the app in the prefix's Temp folders is used.
--all lists every event name with its count instead of only failures.
"""
import argparse
import collections
import json
from pathlib import Path

ERROR_HINTS = ("error", "hresult", "result", "status")
CLEAN_VALUES = (0, "0", "", None, "Success", "S_OK")


def newest_log(prefix: Path, app: str) -> Path:
    logs = [p for temp in (prefix / "drive_c/users").glob("*/AppData/Local/Temp")
            for p in (temp / "Diagnostics" / app).glob("*.log")]
    if not logs:
        raise SystemExit(f"no {app} diagnostics logs under {prefix}")
    return max(logs, key=lambda p: p.stat().st_mtime)


def events(path: Path):
    with path.open(errors="replace") as file:
        for line in file:
            fields = line.rstrip("\r\n").split("\t")
            if len(fields) < 8:
                continue
            start = fields[7].find("{")
            if start < 0:
                continue
            try:
                data = json.loads(fields[7][start:])
            except ValueError:
                continue
            if isinstance(data, dict):
                yield data


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("prefix", type=Path)
    parser.add_argument("--app", default="WINWORD")
    parser.add_argument("--log", type=Path)
    parser.add_argument("--all", action="store_true")
    args = parser.parse_args()

    path = args.log or newest_log(args.prefix, args.app)
    print(f"# {path}")
    rows = collections.Counter()
    for data in events(path):
        name = str(data.get("EventName", "?"))
        if args.all:
            rows[(name, "")] += 1
            continue
        failed = data.get("Activity.Success") is False
        errors = {k: v for k, v in data.items()
                  if any(h in k.lower() for h in ERROR_HINTS) and v not in CLEAN_VALUES}
        if failed or errors:
            brief = ", ".join(f"{k.split('.')[-1]}={str(v)[:48]}" for k, v in list(errors.items())[:4])
            rows[(name, ("FAILED " if failed else "") + brief)] += 1
    for (name, brief), count in rows.most_common():
        print(f"{count:4} {name}  {brief}".rstrip())


if __name__ == "__main__":
    main()
