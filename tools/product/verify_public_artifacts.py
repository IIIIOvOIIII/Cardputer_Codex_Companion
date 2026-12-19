#!/usr/bin/env python3
from __future__ import annotations

import argparse
from pathlib import Path
import sys
import json


MANIFEST = json.loads((Path(__file__).resolve().parents[2] / "release/product-release.json").read_text())
ALLOWED = set(MANIFEST["artifacts"].values()) | {
    "CardputerAudioBridge",
    "CardputerCodexMicrophone.driver",
    "CardputerCompanion.app",
    "com.lynx.cardputer-audio-bridge.plist",
}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--dist", type=Path, required=True)
    parser.add_argument("--require-complete", action="store_true")
    arguments = parser.parse_args()
    arguments.dist.mkdir(parents=True, exist_ok=True)
    actual = {entry.name for entry in arguments.dist.iterdir()}
    unexpected = sorted(actual - ALLOWED)
    missing = sorted(ALLOWED - actual) if arguments.require_complete else []
    if unexpected or missing:
        print("public artifact allowlist verification failed", file=sys.stderr)
        for name in unexpected:
            print(f"- unexpected: {name}", file=sys.stderr)
        for name in missing:
            print(f"- missing: {name}", file=sys.stderr)
        return 2
    print(
        "public artifact allowlist verified: "
        f"{len(actual)} approved top-level entries"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
