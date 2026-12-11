"""Build the standalone Linux relay from the same server as the source install."""

from __future__ import annotations

import argparse
from pathlib import Path
import sys
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from shared.version import VERSION


def build(output: Path) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    with ZipFile(output, "w", compression=ZIP_DEFLATED) as package:
        # Keep the product package initializers and their engine imports out of
        # the archive. The relay server itself uses only the standard library.
        for namespace in ("shared", "shared/main", "shared/main/live", "deploy", "deploy/relay"):
            package.writestr(f"{namespace}/__init__.py", "")
        for source in (
            "shared/main/live/relay_server.py",
            "deploy/relay/manager.py",
            "deploy/relay/soundsible-managed-relay.service",
            "deploy/relay/soundsible-managed-relay-update.service",
            "deploy/relay/soundsible-managed-relay-update.timer",
        ):
            package.write(ROOT / source, source)
        package.writestr("__main__.py", "from deploy.relay.manager import main\nraise SystemExit(main())\n")
        package.writestr("relay-version", VERSION + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    build(parser.parse_args().out)
