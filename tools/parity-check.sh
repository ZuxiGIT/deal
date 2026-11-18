#!/bin/bash
# Parser parity harness: byte-identical AST dumps between the reference JVM
# parser and the ArkTS parser (the checkDump s-expression format, see
# arkts/src/compiler.ets and tools/ParserDumpMain.java).
#
# Modes:
#   record  run the JVM parser over test/parity/checker/cases and store goldens
#           under test/parity/checker/golden/
#   check   run the ArkTS parser dump through ARKTS_RUNNER and diff against the
#           goldens (runner wiring pending, see arkts/run.sh)
#
# Environment:
#   ARKTS_RUNNER  command prefix for the ArkTS parse dump; receives
#                 "<file>" "<source>" as arguments and prints the dump to
#                 stdout. Default "arkts/run.sh" placeholder.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CASES="$ROOT/test/parity/checker/cases"
GOLDEN="$ROOT/test/parity/checker/golden"
ARKTS_RUNNER="${ARKTS_RUNNER:-$ROOT/arkts/run.sh}"

usage() {
  echo "usage: $0 record|check [case-name ...]" >&2
  exit 2
}

record_case() {
  local name="$1" case_file="$2"
  local out
  out="$("$ROOT/tools/check-dump-jvm.sh" "$name.deal" "$(cat "$case_file")")"
  local code=$?
  if [ "$code" -ne 0 ]; then
    echo "FAIL $name: jvm dump exited $code" >&2
    return 1
  fi
  printf '%s' "$out" > "$GOLDEN/$name.txt"
  echo "RECORDED $name"
}

check_case() {
  local name="$1" case_file="$2"
  local out
  out="$($ARKTS_RUNNER check "$name.deal" "$(cat "$case_file")")"
  local code=$?
  if [ "$code" -ne 0 ]; then
    echo "FAIL $name: arkts dump exited $code" >&2
    return 1
  fi
  # The ark runtime's console.log appends one trailing newline; the JVM dump
  # prints none. Strip exactly one trailing newline for byte parity.
  out="${out%$'\n'}"
  local tmp
  tmp="$(mktemp)"
  printf '%s' "$out" > "$tmp"
  if ! diff -u "$GOLDEN/$name.txt" "$tmp" >&2; then
    rm -f "$tmp"
    echo "FAIL $name: dump differs from golden" >&2
    return 1
  fi
  rm -f "$tmp"
  echo "PASS $name"
}

MODE="${1:-}"
[ "$MODE" = "record" ] || [ "$MODE" = "check" ] || usage
shift || true

[ -d "$CASES" ] || { echo "no corpus at $CASES" >&2; exit 1; }
[ "$MODE" = "record" ] && mkdir -p "$GOLDEN"

names=()
if [ "$#" -gt 0 ]; then
  names=("$@")
else
  for f in "$CASES"/*.deal; do
    names+=("$(basename "$f" .deal)")
  done
fi

failed=0
for name in "${names[@]}"; do
  case_file="$CASES/$name.deal"
  [ -f "$case_file" ] || { echo "FAIL $name: unknown case" >&2; failed=1; continue; }
  case "$MODE" in
    record) record_case "$name" "$case_file" || failed=1 ;;
    check) check_case "$name" "$case_file" || failed=1 ;;
  esac
done

if [ "$failed" -ne 0 ]; then
  echo "parity-check: FAILURES" >&2
  exit 1
fi
echo "parity-check: all cases passed"
