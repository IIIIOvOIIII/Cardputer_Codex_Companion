#!/usr/bin/env python3
"""Reject public firmware containing USB test commands or key-level logging."""

import argparse
from pathlib import Path

FORBIDDEN = (
    b"HIL MIC ",
    b"HIL G0 ",
    b"HIL HID ",
    b"keyboard key=",
    b"sent keyboard report mod=",
)


def check_image(path: Path) -> None:
    image = path.read_bytes()
    if not image or any(marker in image for marker in FORBIDDEN):
        raise ValueError(f"{path.name} failed release input privacy check")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("images", nargs="+", type=Path)
    for path in parser.parse_args().images:
        try:
            check_image(path)
        except ValueError as error:
            parser.error(str(error))
        print(f"{path.name} passed release input privacy check")


if __name__ == "__main__":
    main()
