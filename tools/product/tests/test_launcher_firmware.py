from pathlib import Path
import struct

import pytest

from tools.product.package_launcher_image import pad_launcher_image
from tools.product.verify_launcher_firmware import (
    LAUNCHER_IMAGE_SIZE,
    LAUNCHER_STORAGE_LABEL,
    STORAGE_BOUNDARY,
    STORAGE_PAYLOAD_BYTES,
    validate_launcher_image,
)
from tools.product.verify_launcher_app_size import (
    M5LAUNCHER_CARDPU_PARTITION_SIZE,
    validate_launcher_app_size,
)


def partition_entry(
    partition_type: int,
    subtype: int,
    offset: int,
    size: int,
    label: str,
) -> bytes:
    encoded = label.encode("ascii")
    return struct.pack(
        "<HBBII16sI",
        0x50AA,
        partition_type,
        subtype,
        offset,
        size,
        encoded + b"\0" * (16 - len(encoded)),
        0,
    )


def compatible_launcher_image() -> bytearray:
    image = bytearray(b"\xff" * LAUNCHER_IMAGE_SIZE)
    table = b"".join(
        (
            partition_entry(0, 0x10, 0x20000, 0x300000, "ota_0"),
            partition_entry(
                1,
                0x82,
                STORAGE_BOUNDARY,
                0x1E0000,
                LAUNCHER_STORAGE_LABEL,
            ),
        )
    )
    image[0x8000 : 0x8000 + len(table)] = table
    image[0x20000 : 0x20004] = b"\xe9\x01\x00\x00"
    return image


@pytest.mark.parametrize(
    "mode,marker,copy_size,requested_size",
    [
        ("fresh", b"CCC-INIT", 4096, 0x1E0000),
        ("upgrade", b"", 0, 0x70000),
    ],
)
def test_launcher_sd_310_storage_plan(
    tmp_path: Path, mode: str, marker: bytes, copy_size: int, requested_size: int
) -> None:
    source = tmp_path / "merged.bin"
    source.write_bytes(compatible_launcher_image()[:0x20004])
    output = tmp_path / "launcher.bin"
    pad_launcher_image(source, output, mode=mode)

    image = output.read_bytes()
    assert len(image) == LAUNCHER_IMAGE_SIZE
    assert image[:STORAGE_BOUNDARY] == source.read_bytes().ljust(
        STORAGE_BOUNDARY, b"\xff"
    )
    entries = validate_launcher_image(image, mode=mode)
    assets = next(entry for entry in entries if entry.label == "assets")
    payload = image[assets.offset:]
    assert payload == marker.ljust(STORAGE_PAYLOAD_BYTES, b"\xff")

    # Cardputer SD 3.1.0 readSdInstallImage. Update reuses existing assets
    # regardless of the requested size, so only zero copy preserves slot A.
    empty = payload[:16] in (b"\xff" * 16, bytes(16))
    requested = 0x70000 if empty and assets.size <= 0x500000 else assets.size
    assert requested == requested_size
    assert (0 if empty else len(payload)) == copy_size
    other_mode = "fresh" if mode == "upgrade" else "upgrade"
    with pytest.raises(ValueError, match="storage payload"):
        validate_launcher_image(image, mode=other_mode)


@pytest.mark.parametrize("mode", ["fresh", "upgrade"])
def test_launcher_rejects_unexpected_data_after_marker(mode: str) -> None:
    image = compatible_launcher_image()
    if mode == "fresh":
        image[STORAGE_BOUNDARY : STORAGE_BOUNDARY + 8] = b"CCC-INIT"
    image[-1] = 0
    with pytest.raises(ValueError, match="storage payload"):
        validate_launcher_image(bytes(image), mode=mode)


def test_launcher_image_rejects_content_that_reaches_storage(
    tmp_path: Path,
) -> None:
    source = tmp_path / "oversized.bin"
    source.write_bytes(b"\xff" * (0x620000 + 1))

    with pytest.raises(ValueError, match="storage boundary"):
        pad_launcher_image(source, tmp_path / "launcher.bin", mode="fresh")


def test_launcher_contract_accepts_declared_assets_storage_with_payload() -> None:
    validate_launcher_image(bytes(compatible_launcher_image()), mode="upgrade")


def test_launcher_contract_rejects_non_erased_wifi_configuration() -> None:
    image = compatible_launcher_image()
    image[0x12000] = 0

    with pytest.raises(ValueError, match="Wi-Fi configuration"):
        validate_launcher_image(bytes(image), mode="upgrade")


def test_launcher_contract_rejects_missing_storage_label() -> None:
    image = compatible_launcher_image()
    image[0x8000 + 32 + 12 : 0x8000 + 32 + 19] = b"storage"

    with pytest.raises(ValueError, match="storage partition"):
        validate_launcher_image(bytes(image), mode="upgrade")


def test_launcher_contract_rejects_small_storage_declaration() -> None:
    image = compatible_launcher_image()
    image[0x8000 + 32 + 8 : 0x8000 + 32 + 12] = struct.pack(
        "<I", 0x1D0000
    )

    with pytest.raises(ValueError, match="storage partition"):
        validate_launcher_image(bytes(image), mode="upgrade")


def test_launcher_app_fits_existing_m5launcher_cardpu_partition(
    tmp_path: Path,
) -> None:
    fitting = tmp_path / "fitting.bin"
    fitting.write_bytes(b"\xff" * M5LAUNCHER_CARDPU_PARTITION_SIZE)
    validate_launcher_app_size(fitting)

    oversized = tmp_path / "oversized.bin"
    oversized.write_bytes(
        b"\xff" * (M5LAUNCHER_CARDPU_PARTITION_SIZE + 1)
    )
    with pytest.raises(ValueError, match="M5Launcher cardpu partition"):
        validate_launcher_app_size(oversized)


def test_launcher_build_uses_launcher_assets_partition_contract() -> None:
    root = Path(__file__).resolve().parents[3]
    partition_csv = (root / "firmware/partitions_launcher.csv").read_text()
    package_script = (root / "scripts/package_product_firmware.sh").read_text()
    component_cmake = (root / "firmware/main/CMakeLists.txt").read_text()
    label_header = (
        root / "firmware/main/product/storage_partition_label.hpp"
    ).read_text()
    storage_sources = [
        (root / "firmware/main/product/storage_compatibility.cpp").read_text(),
        (root / "firmware/main/product/pet_store.cpp").read_text(),
        (root / "firmware/main/product/profile_catalog.cpp").read_text(),
    ]

    assert "assets" in partition_csv
    assert "0x620000" in partition_csv
    assert "0x1e0000" in partition_csv
    assert "CARDPUTER_LAUNCHER_BUILD=ON" in package_script
    assert "sdkconfig.launcher.defaults" in package_script
    assert "verify_launcher_app_size.py" in package_script
    assert 'target_compile_options(${COMPONENT_LIB} PRIVATE "-Os")' in (
        component_cmake
    )
    assert "CARDPUTER_STORAGE_PARTITION_LABEL" in component_cmake
    assert '"assets"' in component_cmake
    assert '"storage"' in label_header
    assert all(
        "kProductStoragePartitionLabel" in source
        for source in storage_sources
    )
