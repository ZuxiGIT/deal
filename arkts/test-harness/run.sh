#!/usr/bin/env bash
# DEAL compiler parity harness (device + host previewer).
#
# Device flow: builds the ArkTS compiler into a .hap (SDK 26, same toolchain
# as the messenger app), installs it on the device, runs one parity command
# over a pushed .deal source, pulls the result back, and diffs it against the
# JVM golden.
#
# Flow (per case):
#   hdc file send <case.deal>  <sandbox>/files/input.deal
#   hdc shell aa start -a EntryAbility -b <bundle> -p cmd <cmd> -p source input.deal
#   hdc file recv <sandbox>/files/output.txt <local>
#   diff <local> test/parity/<cmd>/golden/<case>.txt
#
# Env:
#   DEAL_SERVER    hdc server ip:port (default: 10.200.0.1:8710)
#   DEAL_TARGET    hdc device key (default: 5SM0125606000469)
#   CMD            lex | parse | check   (default: check)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HARNESS="$ROOT/arkts/test-harness"
COMPILER_SRC="$ROOT/arkts/src"
HARNESS_COMPILER="$HARNESS/entry/src/main/ets/compiler"
BUNDLE="dev.deal.harness"
HAP_STEM="test-harness"
UNSIGNED_HAP="$HARNESS/out/$HAP_STEM-unsigned.hap"
SIGNED_HAP="$HARNESS/out/$HAP_STEM-signed.hap"
SANDBOX="/data/storage/el2/base/haps/entry/files"
HDC="${HDC:-/home/huawei/ohos/arkts_agent_kit/.generated/arkweb-build/download-26-beta/ohos_sdk/26/toolchains/hdc}"
SERVER="${DEAL_SERVER:-10.200.0.1:8710}"
TARGET="${DEAL_TARGET:-5SM0125606000469}"
CMD="${CMD:-check}"
KIT_BIN="${KIT_BIN:-/home/huawei/ohos/arkts_agent_kit/.venv/bin}"

SER=(-p -s "$SERVER" -t "$TARGET")

usage() { echo "usage: $0 build | install | run <case> | check <case>" >&2; exit 2; }

parity_dir() {
  case "$CMD" in
    lex) echo lexer ;;
    parse) echo parser ;;
    check) echo checker ;;
    *) echo "unknown CMD: $CMD" >&2; exit 2 ;;
  esac
}

PARITY_DIR="$(parity_dir)"

build() {
  rm -rf "$HARNESS_COMPILER"
  mkdir -p "$HARNESS_COMPILER"
  cp -r "$COMPILER_SRC"/. "$HARNESS_COMPILER"/
  "$KIT_BIN/arkui-hvigor" "$HARNESS" --mode release -d "$HARNESS/out"
  # Signing profile must be configured for $BUNDLE (see embedding-demos/ohos/messenger/REDESIGN.md).
  (
    cd "$HARNESS/out"
    "$KIT_BIN/arkui-sign" "$HAP_STEM-unsigned.hap" --mode release
  )
}

install() {
  "$HDC" "${SER[@]}" uninstall "$BUNDLE" >/dev/null 2>&1 || true
  "$KIT_BIN/arkui-device-cli" install-hap --server "$SERVER" --target "$TARGET" "$SIGNED_HAP"
}

run_case() {
  local case_name="$1" case_file="$2"
  local code code64
  code="$(cat "$case_file")"
  code64="$(printf '%s' "$code" | base64 -w0)"
  "$HDC" "${SER[@]}" shell hilog -r >/dev/null 2>&1 || true
  "$HDC" "${SER[@]}" shell aa start -b "$BUNDLE" -a EntryAbility --ps cmd "$CMD" --ps code64 "$code64"
  sleep 3
  "$HDC" "${SER[@]}" shell hilog -x 2>/dev/null | grep 'DEAL|' | sed 's/^.*DEAL|//' > "$HARNESS/out/$case_name.out.tmp"
  printf '%s' "$(cat "$HARNESS/out/$case_name.out.tmp")" > "$HARNESS/out/$case_name.out"
  rm -f "$HARNESS/out/$case_name.out.tmp"
  cat "$HARNESS/out/$case_name.out"
}

MODE="${1:-}"
shift || true
case "$MODE" in
  build) build ;;
  install) install ;;
  run)
    case_file="$ROOT/test/parity/$PARITY_DIR/cases/${1}.deal"
    [[ -f "$case_file" ]] || { echo "unknown case: $1" >&2; exit 1; }
    run_case "$1" "$case_file"
    ;;
  check)
    case_file="$ROOT/test/parity/$PARITY_DIR/cases/${1}.deal"
    golden="$ROOT/test/parity/$PARITY_DIR/golden/${1}.txt"
    [[ -f "$case_file" ]] || { echo "unknown case: $1" >&2; exit 1; }
    run_case "$1" "$case_file" > /dev/null
    if diff -u "$golden" "$HARNESS/out/${1}.out"; then
      echo "PASS $1"
    else
      echo "FAIL $1" >&2
      exit 1
    fi
    ;;
  *) usage ;;
esac
