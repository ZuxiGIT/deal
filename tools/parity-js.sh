#!/bin/bash
# Byte-for-byte parity harness between the reference JVM DEAL compiler and the
# ArkTS (TypeScript) rewrite — js backend only.
#
# Modes:
#   record   run the JVM compiler over test/parity/cases and store normalized
#            golden artifacts under test/parity/golden/
#   compare  run the JVM and ArkTS compilers on the same case copies and diff
#            exit codes, diagnostics documents and artifact directories
#   check    run the ArkTS compiler and diff against the stored golden
#
# Environment:
#   ARKTS_COMPILER  command prefix for the ArkTS compiler (defaults to
#                   "arkts/run.sh" until the ark VM / device runner is wired)
#
# Both compilers run with the repo root as CWD (the JVM compiler anchors
# deal/runtime.js there) on copies under /tmp/deal-parity/<case>, so the
# absolute source paths baked into the JS artifacts agree. Both write to the
# same <case>/out directory name — the emitted source maps bake the relative
# output path into their "generated" field — and golden files rewrite the
# work root to <CASE> to stay machine-independent.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CASES="$ROOT/test/parity/cases"
GOLDEN="$ROOT/test/parity/golden"
WORK="/tmp/deal-parity"
ARKTS_COMPILER="${ARKTS_COMPILER:-arkts/run.sh}"
JAVA_COMPILER=(java -cp "$ROOT/build" deal.Main)

usage() {
  echo "usage: $0 record|compare|check [case-name ...]" >&2
  exit 2
}

# Corpus classification headers are harness metadata, not DEAL source; both
# compilers receive the identical stripped source, so line numbers agree.
strip_headers() {
  find "$1" -name '*.deal' -print0 | while IFS= read -r -d '' f; do
    sed -i '/^\/\/ @\(spec\|description\|expected\|features\):/d' "$f"
  done
}

# Runs one compiler; writes artifacts to <case>/out and the diagnostics
# document to <diag-file>; returns the compiler exit code.
run_compiler() {
  local case_dir="$1" diag_file="$2" backend="$3"
  rm -rf "$case_dir/out" "$diag_file"
  if [ "$backend" = "jvm" ]; then
    "${JAVA_COMPILER[@]}" compile "$case_dir/src/main.deal" \
      --backend js --output "$case_dir/out" --diagnostics-json "$diag_file" \
      >/dev/null 2>&1
  else
    $ARKTS_COMPILER compile "$case_dir/src/main.deal" \
      --backend js --output "$case_dir/out" --diagnostics-json "$diag_file" \
      >/dev/null 2>&1
  fi
}

# Rewrites the work-root absolute path to <CASE> in the given files/dirs.
normalize() {
  local root="$1"
  shift
  for p in "$@"; do
    [ -f "$p" ] && sed -i "s|$root|<CASE>|g" "$p"
    if [ -d "$p" ]; then
      find "$p" -type f -print0 | while IFS= read -r -d '' f; do
        sed -i "s|$root|<CASE>|g" "$f"
      done
    fi
  done
}

# Artifact diff excluding the statically deployed runtime/std modules. Absent
# output directories (compile-error cases) count as empty and therefore equal.
artifacts_diff() {
  local a="$1" b="$2"
  mkdir -p "$a" "$b"
  diff -rq --exclude=runtime.js --exclude=std "$a" "$b" >/dev/null 2>&1
}

record_case() {
  local name="$1" case_dir="$WORK/$name"
  run_compiler "$case_dir" "$case_dir/diag.json" jvm
  local code=$?
  local gold="$GOLDEN/$name"
  rm -rf "$gold" && mkdir -p "$gold"
  echo "$code" > "$gold/exit.txt"
  [ -f "$case_dir/diag.json" ] && cp "$case_dir/diag.json" "$gold/diag.json"
  if [ -d "$case_dir/out" ]; then
    cp -r "$case_dir/out" "$gold/out"
    rm -rf "$gold/out/deal/runtime.js" "$gold/out/std"
  fi
  normalize "$case_dir" "$gold/diag.json" "$gold/out"
  echo "RECORDED $name (exit $code)"
}

compare_case() {
  local name="$1" case_dir="$WORK/$name"
  run_compiler "$case_dir" "$case_dir/diag-jvm.json" jvm
  local jvm_code=$?
  mv "$case_dir/out" "$case_dir/out-jvm" 2>/dev/null || true
  run_compiler "$case_dir" "$case_dir/diag-arkts.json" arkts
  local arkts_code=$?
  mv "$case_dir/out" "$case_dir/out-arkts" 2>/dev/null || true
  if [ "$jvm_code" -ne "$arkts_code" ]; then
    echo "FAIL $name: exit code jvm=$jvm_code arkts=$arkts_code" >&2
    return 1
  fi
  if [ ! -f "$case_dir/diag-jvm.json" ] || [ ! -f "$case_dir/diag-arkts.json" ]; then
    echo "FAIL $name: missing diagnostics document" >&2
    return 1
  fi
  if ! diff -q "$case_dir/diag-jvm.json" "$case_dir/diag-arkts.json" >/dev/null 2>&1; then
    echo "FAIL $name: diagnostics differ" >&2
    diff -u "$case_dir/diag-jvm.json" "$case_dir/diag-arkts.json" >&2 || true
    return 1
  fi
  if ! artifacts_diff "$case_dir/out-jvm" "$case_dir/out-arkts"; then
    echo "FAIL $name: js artifacts differ" >&2
    diff -r --exclude=runtime.js --exclude=std "$case_dir/out-jvm" "$case_dir/out-arkts" >&2 || true
    return 1
  fi
  echo "PASS $name"
}

check_case() {
  local name="$1" case_dir="$WORK/$name"
  local gold="$GOLDEN/$name"
  [ -d "$gold" ] || { echo "FAIL $name: no golden recorded" >&2; return 1; }
  run_compiler "$case_dir" "$case_dir/diag-arkts.json" arkts
  local arkts_code=$?
  local expected_code
  expected_code="$(cat "$gold/exit.txt")"
  if [ "$arkts_code" -ne "$expected_code" ]; then
    echo "FAIL $name: exit code golden=$expected_code arkts=$arkts_code" >&2
    return 1
  fi
  normalize "$case_dir" "$case_dir/diag-arkts.json" "$case_dir/out"
  local tmp="$case_dir/golden-check"
  rm -rf "$tmp" && mkdir -p "$tmp"
  [ -f "$gold/diag.json" ] && cp "$gold/diag.json" "$tmp/diag.json"
  [ -d "$gold/out" ] && cp -r "$gold/out" "$tmp/out"
  if [ ! -f "$tmp/diag.json" ] || [ ! -f "$case_dir/diag-arkts.json" ]; then
    echo "FAIL $name: missing diagnostics document" >&2
    return 1
  fi
  if ! diff -q "$tmp/diag.json" "$case_dir/diag-arkts.json" >/dev/null 2>&1; then
    echo "FAIL $name: diagnostics differ from golden" >&2
    diff -u "$tmp/diag.json" "$case_dir/diag-arkts.json" >&2 || true
    return 1
  fi
  if ! artifacts_diff "$tmp/out" "$case_dir/out"; then
    echo "FAIL $name: js artifacts differ from golden" >&2
    diff -r --exclude=runtime.js --exclude=std "$tmp/out" "$case_dir/out" >&2 || true
    return 1
  fi
  echo "PASS $name"
}

MODE="${1:-}"
[ "$MODE" = "record" ] || [ "$MODE" = "compare" ] || [ "$MODE" = "check" ] || usage
shift || true

[ -d "$CASES" ] || { echo "no corpus at $CASES" >&2; exit 1; }
mkdir -p "$WORK"
[ "$MODE" = "record" ] && mkdir -p "$GOLDEN"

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
  if [ ! -d "$CASES/$name" ]; then
    echo "FAIL $name: unknown case" >&2
    failed=1
    continue
  fi
  case_dir="$WORK/$name"
  rm -rf "$case_dir" && mkdir -p "$case_dir"
  cp -r "$CASES/$name/." "$case_dir/"
  strip_headers "$case_dir"
  [ -f "$case_dir/src/main.deal" ] || { echo "FAIL $name: missing src/main.deal" >&2; failed=1; continue; }
  [ -f "$case_dir/deal.json" ] || { echo "FAIL $name: missing deal.json" >&2; failed=1; continue; }
  case "$MODE" in
    record) (cd "$ROOT" && record_case "$name") || failed=1 ;;
    compare) (cd "$ROOT" && compare_case "$name") || failed=1 ;;
    check) (cd "$ROOT" && check_case "$name") || failed=1 ;;
  esac
done

if [ "$failed" -ne 0 ]; then
  echo "parity: FAILURES" >&2
  exit 1
fi
echo "parity: all cases passed"
