#!/usr/bin/env bash
# ArkTS compiler runner (device-backed) for the parity harnesses.
#
#   arkts/run.sh compile <file> --backend js --output <out> --diagnostics-json <diag>
#
# Pushes the source to the harness app on the device, runs the ArkTS compile
# pipeline (lex -> parse -> check -> lower -> emit) there, pulls the exact
# artifact bytes back, and materializes them exactly as the JVM compiler's
# file transaction would:
#   <out>/main.js                emitted CommonJS artifact
#   <out>/main.deal.map.json     version-1 source-map sidecar
#   <diag>                       D8 diagnostics document (compile errors)
# Exit code 0 on a compiled project, 1 on diagnostics/defect (like the JVM).
#
# Env:
#   DEAL_SERVER   hdc server ip:port (default: 10.200.0.1:8710)
#   DEAL_TARGET   hdc device key (default: 5SM0125606000469)
#   HDC           hdc binary path
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HDC="${HDC:-/home/huawei/ohos/arkts_agent_kit/.generated/arkweb-build/download-26-beta/ohos_sdk/26/toolchains/hdc}"
SERVER="${DEAL_SERVER:-10.200.0.1:8710}"
TARGET="${DEAL_TARGET:-5SM0125606000469}"
BUNDLE="dev.deal.harness"
SANDBOX="/data/storage/el2/base/haps/entry/files"
OUTPUT="$SANDBOX/output.txt"
SER=(-p -s "$SERVER" -t "$TARGET")

usage() { echo "usage: $0 compile <file> --backend js --output <out> --diagnostics-json <diag>" >&2; exit 2; }

if [ "${1:-}" != "compile" ]; then
  usage
fi
shift
file="$1"
shift
out=""
diag=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --backend) [ "$#" -ge 2 ] || usage; shift 2 ;;
    --output) [ "$#" -ge 2 ] || usage; out="$2"; shift 2 ;;
    --diagnostics-json) [ "$#" -ge 2 ] || usage; diag="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$out" ] && [ -n "$diag" ] || usage
[ -f "$file" ] || { echo "no such file: $file" >&2; exit 2; }

code64="$(base64 -w0 < "$file")"

"$HDC" "${SER[@]}" shell hilog -r >/dev/null 2>&1 || true
"$HDC" "${SER[@]}" shell aa start -b "$BUNDLE" -a EntryAbility \
  --ps cmd compile-js --ps code64 "$code64" \
  --ps source "$file" --ps root "$out" >/dev/null 2>&1
sleep 6
result="$("$HDC" "${SER[@]}" shell hilog -x 2>/dev/null \
  | grep 'DEAL|' | sed 's/^.*DEAL|//' | paste -sd '\n' -)"
if [ -z "$result" ]; then
  sleep 3
  result="$("$HDC" "${SER[@]}" shell hilog -x 2>/dev/null \
    | grep 'DEAL|' | sed 's/^.*DEAL|//' | paste -sd '\n' -)"
fi
if [ -z "$result" ]; then
  echo "compile failed: no harness output captured" >&2
  exit 1
fi

case "$result" in
  '==DIAG=='*)
    diag_body="${result#==DIAG==$'\n'}"
    diag_body="${diag_body%$'\n'}"
    printf '%s' "$diag_body" > "$diag"
    exit 1
    ;;
  'ERROR: compile failed:'*)
    echo "$result" >&2
    exit 1
    ;;
esac

js_body="${result%%$'\n==MAP=='*}"
map_body="${result#*$'\n==MAP=='$'\n'}"
if [ "$map_body" = "$result" ]; then
  echo "compile failed: malformed compile output" >&2
  exit 1
fi
mkdir -p "$out" "$out/deal"
printf '%s' "$js_body" > "$out/main.js"
printf '%s\n' "$map_body" > "$out/main.deal.map.json"
printf '%s\n%s\n%s\n%s' '{' '  "version": 1,' '  "diagnostics": []' '}' > "$diag"
exit 0
