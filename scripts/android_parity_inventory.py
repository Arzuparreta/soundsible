#!/usr/bin/env python3
"""Android parity inventory: i18n keys the web UI reaches and the Android UI never does.

Follows relative imports from ui_web/src/main/main.tsx and ui_web/src/main/mobile/main.tsx
(the reachability `scripts/route_catalog.py` uses for the route contract) and lists, per
web-only file, the `t('...')` keys it uses that no Android-reachable file uses. A hit is a
candidate missing function, not a verdict: layout/shell files and keys built dynamically
(t(cond ? 'a' : 'b')) need a human look.

Usage: python3 scripts/android_parity_inventory.py
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from route_catalog import WEB_ENTRIES, WEB_SRC, reachable  # noqa: E402

KEY = re.compile(r"""\bt\(\s*['"]([a-zA-Z0-9_.]+)['"]""")


def keys(files):
    out = {}
    for path in files:
        for key in KEY.findall(path.read_text()):
            out.setdefault(key, set()).add(str(path.relative_to(WEB_SRC)))
    return out


def main():
    web, android = reachable(WEB_ENTRIES["web"]), reachable(WEB_ENTRIES["android"])
    web_keys, android_keys = keys(web - android), keys(android)
    only = {key: sorted(files) for key, files in web_keys.items() if key not in android_keys}
    by_file = {}
    for key, files in only.items():
        for path in files:
            by_file.setdefault(path, []).append(key)
    print(len(web), len(android), len(web - android), len(only))
    for path in sorted(by_file, key=lambda path: -len(by_file[path])):
        print(f"{len(by_file[path]):4d} {path}: {' '.join(sorted(by_file[path])[:12])}")


if __name__ == "__main__":
    main()
