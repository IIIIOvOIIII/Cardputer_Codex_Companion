#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/interop
swiftc -O companion/Sources/ProductContracts/*.swift protocol/product-v2/tests/main.swift -o build/interop/encode
build/interop/encode >build/interop/peers.jsonl
(cd windows-agent && go run internal/codex/testdata/interop.go) >>build/interop/peers.jsonl
json=.tools/esp-idf/components/json/cJSON
cc -I"$json" -c "$json/cJSON.c" -o build/interop/json.o
c++ -std=c++20 -I"$json" -Ifirmware/main protocol/product-v2/tests/check.cpp \
    firmware/main/product/companion_protocol.cpp build/interop/json.o -o build/interop/check
build/interop/check <build/interop/peers.jsonl
