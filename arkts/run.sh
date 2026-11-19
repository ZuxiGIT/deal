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

# Reassembles the chunked DEAL| log transport: a DEAL| line starts a new
# output line, a DEAL+| line continues the previous chunk.
capture_deal_text() {
  "$HDC" "${SER[@]}" shell hilog -x 2>/dev/null \
    | grep -E 'DEAL\+?\|' \
    | sed -e 's/^.*DEAL+|/\x01/' -e 's/^.*DEAL|/\x02/' \
    | awk 'BEGIN{started=0}
        {
          if (substr($0,1,1) == "\x01") { printf "%s", substr($0,2); next }
          if (substr($0,1,1) == "\x02") { if (started) printf "\n"; printf "%s", substr($0,2); started=1 }
        }'
}

SER=(-p -s "$SERVER" -t "$TARGET")

usage() { echo "usage: $0 compile <file> --backend js --output <out> --diagnostics-json <diag> | generate-ui <case-dir>" >&2; exit 2; }

if [ "${1:-}" = "generate-ui" ]; then
  case_dir="$2"
  [ -d "$case_dir" ] || { echo "no such case dir: $case_dir" >&2; exit 2; }
  python3 - "$case_dir" <<'PYEOF' > /tmp/deal-ui-desc.json
import json, os, sys
case_dir = sys.argv[1]
desc = {
  'viewPath': case_dir + '/view.dealui',
  'viewSource': open(case_dir + '/view.dealui').read(),
  'dealPath': case_dir + '/app.deal',
  'dealSource': open(case_dir + '/app.deal').read(),
  'packSpecifier': './platform-ui.dealui-pack',
  'packSource': open(case_dir + '/pack.dealui-pack').read(),
  'framework': {}
}
for n in ['core','store','actions','effects','interaction','reconcile','session']:
    desc['framework'][n] = open('/home/huawei/ohos/deal/ui/ui/%s.deal' % n).read()
print(json.dumps(desc))
PYEOF
  code64="$(base64 -w0 < /tmp/deal-ui-desc.json)"
  "$HDC" "${SER[@]}" shell hilog -r >/dev/null 2>&1 || true
  "$HDC" "${SER[@]}" shell aa start -b "$BUNDLE" -a EntryAbility     --ps cmd generate-ui --ps code64 "$code64" >/dev/null 2>&1
  sleep 8
  result="$(capture_deal_text)"
  if [ -z "$result" ]; then
    sleep 3
    result="$(capture_deal_text)"
  fi
  if [ -z "$result" ]; then
    echo "generate-ui failed: no harness output captured" >&2
    exit 1
  fi
  printf '%s' "$result"
  exit 0
fi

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

# Multi-module project: bundle every src/*.deal of the case directory into
# the project descriptor and run the compile-project seam.
siblings="$(find "$(dirname "$file")" -maxdepth 1 -name '*.deal' ! -name 'main.deal' 2>/dev/null | sort)"
manifest="$(dirname "$(dirname "$file")")/deal.json"
has_ext=0
if [ -f "$manifest" ]; then
  python3 -c "import json,sys; m=json.load(open('$manifest')); sys.exit(0 if (m.get('externals') or {}).keys() else 1)" 2>/dev/null && has_ext=1 || true
fi
if [ -n "$siblings" ] || [ "$has_ext" = 1 ]; then
  descriptor="{\"moduleRootText\":\"src\",\"outputRoot\":\"$out\",\"modules\":{"
  descriptor="$descriptor\"main\":$(python3 -c "import json,sys; print(json.dumps(open('$file').read()))")"
  sf="{\"main\":$(python3 -c "import json,sys; print(json.dumps('$file'))")"
  for f in $siblings; do
    descriptor="$descriptor,"
    modpath="$(basename "$f" .deal)"
    descriptor="$descriptor\"$modpath\":$(python3 -c "import json,sys; print(json.dumps(open('$f').read()))")"
    sf="$sf,\"$modpath\":$(python3 -c "import json,sys; print(json.dumps('$f'))")"
  done
  descriptor="$descriptor},\"sourceFiles\":$sf}"
  case_root="$(dirname "$(dirname "$file")")"
  extjson="{}"
  if [ -f "$manifest" ]; then
    extjson="$(python3 -c "
import json,sys
try:
    m = json.load(open('$manifest'))
except Exception:
    sys.exit(0)
exts = m.get('externals') or {}
out = {}
for spec, entry in exts.items():
    decl = entry.get('declaration') if isinstance(entry, dict) else entry
    path = '$case_root/' + decl
    try:
        out[spec] = open(path).read()
    except Exception:
        pass
print(json.dumps(out))
")"
  fi
  descriptor="$descriptor,\"externals\":$extjson}"
  project64="$(printf '%s' "$descriptor" | base64 -w0)"
  "$HDC" "${SER[@]}" shell hilog -r >/dev/null 2>&1 || true
  "$HDC" "${SER[@]}" shell aa start -b "$BUNDLE" -a EntryAbility \
    --ps cmd compile-project --ps code64 "$project64" >/dev/null 2>&1
  sleep 6
  result="$(capture_deal_text)"
  if [ -z "$result" ]; then
    sleep 3
    result="$(capture_deal_text)"
  fi
  if [ -z "$result" ]; then
    echo "compile failed: no harness output captured" >&2
    exit 1
  fi
  mkdir -p "$out" "$out/deal"
  printf '%s' "$result" > /tmp/deal-project-result.json
  python3 - "$out" "$diag" <<'EOF'
import json, os, sys
out, diag = sys.argv[1], sys.argv[2]
raw = open('/tmp/deal-project-result.json').read()
start = raw.index('"diagnostics":') + len('"diagnostics":')
depth = 0
end = start
for idx in range(start, len(raw)):
    c = raw[idx]
    if c == '{': depth += 1
    elif c == '}':
        depth -= 1
        if depth == 0:
            end = idx + 1
            break
doc = json.loads(raw)
diag_doc = json.loads(raw[start:end])
errs = [d for d in diag_doc.get('diagnostics', []) if d.get('severity') == 'error']
with open(diag, 'w') as f:
    f.write(raw[start:end])
if doc.get('internalError') is not None:
    sys.stderr.write(doc['internalError'] + '\n')
    sys.exit(2)
if errs or doc.get('modules') is None:
    sys.exit(1)
for m in doc['modules']:
    path = os.path.join(out, m['modulePath'].replace('.', '/') + '.js')
    with open(path, 'w') as f:
        f.write(m['js'])
    with open(path[:-3] + '.deal.map.json', 'w') as f:
        f.write(m.get('mapJson') or '')
EOF
  code=$?
  if [ "$code" = 2 ]; then exit 1; fi
  exit "$code"
fi

"$HDC" "${SER[@]}" shell hilog -r >/dev/null 2>&1 || true
"$HDC" "${SER[@]}" shell aa start -b "$BUNDLE" -a EntryAbility \
  --ps cmd compile-js --ps code64 "$code64" \
  --ps source "$file" --ps root "$out" >/dev/null 2>&1
sleep 6
result="$(capture_deal_text)"
if [ -z "$result" ]; then
  sleep 3
  result="$(capture_deal_text)"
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
