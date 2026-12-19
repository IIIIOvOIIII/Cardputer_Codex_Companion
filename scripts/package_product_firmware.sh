#!/usr/bin/env bash
set -euo pipefail
umask 077

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
idf_python="$(
  find "${repo_root}/.tools/espressif/python_env" \
    -path '*/bin/python' -print | sort | tail -n 1
)"
factory_output="${repo_root}/dist/cardputer_codex_companion-full.bin"
factory_versioned="${repo_root}/dist/$(python3 "${repo_root}/tools/product/release_value.py" artifacts.firmware_factory)"
factory_app="${repo_root}/dist/cardputer_codex_companion.bin"
factory_app_versioned="${repo_root}/dist/$(python3 "${repo_root}/tools/product/release_value.py" artifacts.firmware_app_versioned)"
launcher_version="$(python3 "${repo_root}/tools/product/release_value.py" firmware.launcher_version)"
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --launcher-only ) ]]; then
  echo "usage: $0 [--launcher-only]" >&2
  exit 2
fi

test -x "${idf_python}"
(
  cd "${repo_root}/firmware"
  ../scripts/phase0/idf.sh \
    -B build-launcher \
    -D CARDPUTER_ENABLE_HIL=OFF \
    -D CARDPUTER_LAUNCHER_BUILD=ON \
    -D SDKCONFIG="${repo_root}/firmware/build-launcher/sdkconfig" \
    -D SDKCONFIG_DEFAULTS="sdkconfig.defaults;sdkconfig.launcher.defaults" \
    -D PROJECT_VER="${launcher_version}" \
    build
)
python3 "${repo_root}/tools/product/verify_launcher_app_size.py" \
  --image \
  "${repo_root}/firmware/build-launcher/cardputer_codex_companion.bin"
for mode in fresh upgrade; do
  python3 "${repo_root}/tools/product/package_launcher_image.py" \
    --build-dir "${repo_root}/firmware/build-launcher" \
    --output "${repo_root}/dist/Cardputer-Codex-Companion-${launcher_version}-launcher-${mode}.bin" \
    --mode "${mode}" \
    --idf-python "${idf_python}" \
    --expected-version "${launcher_version}"
done
if [[ ${1:-} == --launcher-only ]]; then exit 0; fi

python3 "${repo_root}/tools/product/merge_product_image.py" \
  --build-dir "${repo_root}/firmware/build" \
  --output "${factory_output}" \
  --idf-python "${idf_python}"
/bin/cp \
  "${repo_root}/firmware/build/cardputer_codex_companion.bin" \
  "${factory_app}"
/bin/cp "${factory_output}" "${factory_versioned}"
/bin/cp "${factory_app}" "${factory_app_versioned}"
/bin/chmod 0600 "${factory_app}" "${factory_versioned}" "${factory_app_versioned}"
printf 'Factory image: %s\n' "${factory_versioned}"
