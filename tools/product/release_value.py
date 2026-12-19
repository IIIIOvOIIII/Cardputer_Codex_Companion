"""Read the checked-in product manifest without evaluating shell input."""
import json
from pathlib import Path
import sys

if __name__ == "__main__":
    value = json.loads((Path(__file__).resolve().parents[2] / "release/product-release.json").read_text())
    for key in sys.argv[1].split("."):
        value = value[key]
    if not isinstance(value, str) or not value:
        raise SystemExit("release value is empty")
    print(value)
