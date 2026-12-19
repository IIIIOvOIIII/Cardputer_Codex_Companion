#!/usr/bin/env python3
from __future__ import annotations

import argparse
import html
import gzip
import io
import os
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "firmware/main/product/web_assets.hpp"


def document_bytes(release_base_url: str = "") -> bytes:
    document_html = (ROOT / "web/src/index.html").read_text()
    css = (ROOT / "web/src/style.css").read_text()
    js = "\n".join(
        (
            (ROOT / "web/src/device_api.js").read_text(),
            (ROOT / "web/src/app.js").read_text(),
        )
    )
    document_html = document_html.replace(
        "__PUBLIC_RELEASE_BASE_URL__",
        html.escape(release_base_url.rstrip("/"), quote=True),
    )
    document = document_html.replace("<!--STYLE-->", f"<style>{css}</style>")
    document = document.replace("<!--SCRIPT-->", f"<script>{js}</script>")
    return document.encode("utf-8")


def render(release_base_url: str = "") -> str:
    # Pre-compress once so the device sends straight from flash without a runtime buffer.
    buffer = io.BytesIO()
    with gzip.GzipFile(fileobj=buffer, mode="wb", mtime=0, compresslevel=9) as archive:
        archive.write(document_bytes(release_base_url))
    payload = buffer.getvalue()
    chunks = [payload[i:i+32] for i in range(0, len(payload), 32)]
    body = "\n".join('    "' + "".join(f"\\x{byte:02x}" for byte in chunk) + '"' for chunk in chunks)
    return (
        "#pragma once\n\n"
        "#include <cstddef>\n\n"
        "inline constexpr char kProductWebHtml[] =\n"
        f"{body};\n"
        "inline constexpr std::size_t kProductWebHtmlSize = "
        "sizeof(kProductWebHtml) - 1;\n"
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    parser.add_argument(
        "--release-base-url",
        default=os.environ.get("PUBLIC_RELEASE_BASE_URL", ""),
    )
    args = parser.parse_args()
    expected = render(args.release_base_url)
    if args.check:
        return 0 if OUTPUT.exists() and OUTPUT.read_text() == expected else 1
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_text(expected)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
