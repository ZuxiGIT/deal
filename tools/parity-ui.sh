#!/bin/bash
# Deal UI (generateUi) parity harness: the JVM UiSourceGenerator golden vs the
# ArkTS dealui frontend running on the device. The JVM's action nominal
# numbering is randomized per process (the JDK immutable-collection salt), so
# both dumps are canonicalized (tools/ui-parity-canon.py) before diffing.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CASES="$ROOT/test/parity-ui/cases"
GOLDEN="$ROOT/test/parity-ui/golden"
ARKTS_RUNNER="${ARKTS_RUNNER:-$ROOT/arkts/run.sh}"

usage() { echo "usage: $0 check [case-name ...]" >&2; exit 2; }

MODE="${1:-}"
[ "$MODE" = "check" ] || usage
shift || true

names=()
if [ "$#" -gt 0 ]; then
  names=("$@")
else
  for d in "$CASES"/*/; do
    names+=("$(basename "$d")")
  done
fi

failed=0
for name in "${names[@]}"; do
  [ -d "$CASES/$name" ] || { echo "FAIL $name: unknown case" >&2; failed=1; continue; }
  golden="$GOLDEN/$name/dump.txt"
  [ -f "$golden" ] || { echo "FAIL $name: no golden recorded" >&2; failed=1; continue; }
  actual="$("$ARKTS_RUNNER" generate-ui "$CASES/$name")"
  if [ -z "$actual" ]; then
    echo "FAIL $name: no ArkTS output" >&2
    failed=1
    continue
  fi
  actual="${actual%$'\n'}"
  printf '%s\n' "$actual" | python3 "$ROOT/tools/ui-parity-canon.py" > /tmp/ui-parity-actual.txt
  python3 "$ROOT/tools/ui-parity-canon.py" < "$golden" > /tmp/ui-parity-golden.txt
  if diff -u /tmp/ui-parity-golden.txt /tmp/ui-parity-actual.txt > /tmp/ui-parity.diff; then
    echo "PASS $name"
  else
    echo "FAIL $name" >&2
    head -20 /tmp/ui-parity.diff >&2
    failed=1
  fi
done

if [ "$failed" -ne 0 ]; then
  echo "parity-ui: FAILURES" >&2
  exit 1
fi
echo "parity-ui: all cases passed"
