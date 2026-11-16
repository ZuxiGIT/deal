#!/bin/bash
# Builds the ArkTS compiler modules with es2panda (the ArkTS frontend).
# The host build type-checks the whole module graph and emits the bytecode
# entry; running it requires the Ark runtime (on-device) — see MILESTONE.md.
set -e

ROOT="$(cd "$(dirname "$0")" && pwd)"
ESP="${ES2PANDA:-/home/huawei/ohos/arkts_agent_kit/.generated/arkweb-build/download-26-beta/ohos_sdk/26/ets/static/build-tools/ets2panda/bin/es2panda}"
OUT="$ROOT/build"

rm -rf "$OUT"
mkdir -p "$OUT"

# --ets-module resolves the cross-file imports (./options, ./compiler, ...);
# es2panda type-checks every imported module and emits the entry bytecode.
"$ESP" --ets-module --output "$OUT/main.abc" "$ROOT/src/main.ets"

echo "arkts build ok: $OUT/main.abc"
