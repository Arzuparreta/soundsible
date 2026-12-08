#!/usr/bin/env python3
"""Turn an iPhone crash report (.ips) into a readable stack, on Linux.

iOS already names the system's frames in the report it writes. What it leaves
bare are the app's own frames — ``Soundsible + 0x17ba0`` — because the phone
never has the app's debug symbols. CI uploads them with every build
(``soundsible-ios-dsym``: ``Soundsible.app.dSYM`` plus ``Soundsible.symbols.txt``,
a symbol table demangled on the macOS runner), and this script joins the two:

* function names come from ``Soundsible.symbols.txt`` (nearest symbol at or
  below the address), so no ``swift-demangle`` is needed here;
* file and line come from the dSYM through ``llvm-symbolizer``, when it is
  installed.

The report and the symbols must come from the same build. The script compares
the UUID the report records for the app binary with the dSYM's and says so
loudly when they differ: symbols from another build name the wrong functions.

    scripts/ios_symbolicate.py crash.ips --symbols path/to/unzipped-dsym-artifact
    scripts/ios_symbolicate.py crash.ips              # system frames only
"""

from __future__ import annotations

import argparse
import bisect
import json
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

APP_NAME = "Soundsible"
# Where the linker places __TEXT in an arm64 iOS executable. Read from the dSYM
# when llvm-objdump is available; this is the fallback.
DEFAULT_TEXT_VMADDR = 0x100000000


@dataclass
class Symbols:
    dwarf: Path | None
    uuid: str | None
    text_vmaddr: int
    addresses: list[int]
    names: list[str]

    def name_for(self, address: int) -> str | None:
        index = bisect.bisect_right(self.addresses, address) - 1
        if index < 0:
            return None
        return f"{self.names[index]} + {address - self.addresses[index]}"


def load_report(path: Path) -> tuple[dict, dict]:
    text = path.read_text()
    header_line, _, body_text = text.partition("\n")
    header = json.loads(header_line)
    if not body_text.strip():
        raise SystemExit(f"{path}: not a JSON crash report (.ips) with a body")
    return header, json.loads(body_text)


def _run(*args: str) -> str | None:
    if shutil.which(args[0]) is None:
        return None
    result = subprocess.run(args, capture_output=True, text=True, check=False)
    return result.stdout if result.returncode == 0 else None


def load_symbols(directory: Path) -> Symbols:
    dwarf_candidates = list(directory.glob(f"**/{APP_NAME}.app.dSYM/Contents/Resources/DWARF/{APP_NAME}"))
    dwarf = dwarf_candidates[0] if dwarf_candidates else None

    uuid = None
    text_vmaddr = DEFAULT_TEXT_VMADDR
    if dwarf is not None:
        out = _run("llvm-dwarfdump", "--uuid", str(dwarf))
        if out:
            match = re.search(r"UUID: ([0-9A-Fa-f-]{36}) \(arm64\)", out) or re.search(r"UUID: ([0-9A-Fa-f-]{36})", out)
            uuid = match.group(1).lower() if match else None
        out = _run("llvm-objdump", "--macho", "--private-headers", str(dwarf))
        if out:
            match = re.search(r"segname __TEXT\s+vmaddr (0x[0-9a-fA-F]+)", out)
            if match:
                text_vmaddr = int(match.group(1), 16)

    addresses: list[int] = []
    names: list[str] = []
    table = next(iter(directory.glob(f"**/{APP_NAME}.symbols.txt")), None)
    if table is not None:
        # `nm -n` piped through `swift-demangle`: "0000000100004a20 T Soundsible.PlayerModel.play() -> ()"
        for line in table.read_text(errors="replace").splitlines():
            parts = line.split(" ", 2)
            if len(parts) == 3 and parts[1].lower() in {"t", "s"}:
                try:
                    addresses.append(int(parts[0], 16))
                except ValueError:
                    continue
                names.append(parts[2])
    return Symbols(dwarf, uuid, text_vmaddr, addresses, names)


def source_lines(symbols: Symbols, addresses: list[int]) -> dict[int, str]:
    """File:line for each address, from the dSYM, if llvm-symbolizer exists."""
    if symbols.dwarf is None or not addresses or shutil.which("llvm-symbolizer") is None:
        return {}
    result = subprocess.run(
        ["llvm-symbolizer", f"--obj={symbols.dwarf}", "--no-demangle", "--relativenames"],
        input="\n".join(hex(a) for a in addresses) + "\n",
        capture_output=True,
        text=True,
        check=False,
    )
    lines: dict[int, str] = {}
    # One block per address: (function, file:line:column) pairs for each inlined
    # frame, then a blank line. The innermost location is the first pair.
    blocks = result.stdout.strip("\n").split("\n\n")
    for address, block in zip(addresses, blocks):
        rows = block.splitlines()
        if len(rows) >= 2 and not rows[1].startswith("??"):
            lines[address] = rows[1]
    return lines


def describe_frame(frame: dict, images: list[dict], symbols: Symbols | None, located: dict[int, str]) -> str:
    image = images[frame["imageIndex"]] if frame.get("imageIndex") is not None else {}
    image_name = image.get("name") or Path(image.get("path", "?")).name
    offset = frame.get("imageOffset", 0)
    if frame.get("symbol"):
        return f"{image_name}  {frame['symbol']} + {frame.get('symbolLocation', 0)}"
    if image_name == APP_NAME and symbols is not None:
        address = symbols.text_vmaddr + offset
        name = symbols.name_for(address) or f"0x{offset:x}"
        where = located.get(address)
        return f"{image_name}  {name}" + (f"  ({where})" if where else "")
    return f"{image_name}  + 0x{offset:x}"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("report", type=Path, help="The .ips file (scripts/ios_device.sh crashes pulls them)")
    parser.add_argument("--symbols", type=Path, help="Directory holding the unzipped soundsible-ios-dsym artifact")
    parser.add_argument("--all-threads", action="store_true", help="Print every thread, not just the crashed one")
    args = parser.parse_args()

    header, body = load_report(args.report)
    images = body.get("usedImages", [])
    app_image = next((image for image in images if image.get("name") == APP_NAME), None)
    report_uuid = (app_image or {}).get("uuid", "").lower() or None

    symbols = load_symbols(args.symbols) if args.symbols else None

    print(f"{header.get('app_name')} {header.get('app_version')} ({header.get('build_version')})"
          f" on {header.get('os_version')}, {header.get('timestamp')}")
    exception = body.get("exception", {})
    termination = body.get("termination", {})
    print(f"Exception: {exception.get('type')} ({exception.get('signal')})  codes {exception.get('codes')}")
    if termination:
        print(f"Termination: {termination.get('namespace')} {termination.get('indicator')}")
    # Swift's fatalError/precondition messages and NSException reasons land here.
    for key in ("asi", "lastExceptionBacktrace"):
        if body.get(key):
            print(f"{key}: {json.dumps(body[key])[:2000]}")

    if symbols is not None:
        if symbols.uuid and report_uuid and symbols.uuid != report_uuid:
            print(f"\nWARNING: the report's binary is {report_uuid} but the dSYM is {symbols.uuid}."
                  " These symbols belong to another build; the names below are wrong.", file=sys.stderr)
        elif symbols.uuid is None:
            print("\n(note: could not read the dSYM UUID — install llvm to verify it matches)", file=sys.stderr)
        if not symbols.addresses:
            print("(note: no Soundsible.symbols.txt found; app frames stay as offsets)", file=sys.stderr)

    threads = body.get("threads", [])
    faulting = body.get("faultingThread")
    order = list(range(len(threads))) if args.all_threads else ([faulting] if faulting is not None else [])

    app_addresses: list[int] = []
    if symbols is not None:
        for index in order:
            for frame in threads[index].get("frames", []):
                image = images[frame["imageIndex"]] if frame.get("imageIndex") is not None else {}
                if image.get("name") == APP_NAME and not frame.get("symbol"):
                    app_addresses.append(symbols.text_vmaddr + frame.get("imageOffset", 0))
    located = source_lines(symbols, sorted(set(app_addresses))) if symbols else {}

    for index in order:
        thread = threads[index]
        label = " (crashed)" if index == faulting else ""
        queue = f", queue {thread['queue']}" if thread.get("queue") else ""
        print(f"\nThread {index}{label}{queue}")
        for number, frame in enumerate(thread.get("frames", [])):
            print(f"  {number:2d}  {describe_frame(frame, images, symbols, located)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
