#!/bin/bash
# Compiles the JVM-side dealui dump main on demand and runs it: prints the
# canonical UiSourceGenerator result for "<view>" "<deal>" "<pack>" "<fwroot>".
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UI="$ROOT/../ui"
CLASSES="$ROOT/build/ui-test-classes"
mkdir -p "$CLASSES"
javac --release 25 -proc:none -cp "$ROOT/../embedding/tools/compiler-js/target/classes:$ROOT/build" \
  -d "$CLASSES" "$UI/tools/UiDumpMain.java" >/dev/null 2>&1
java -cp "$ROOT/build:$CLASSES:$ROOT/../embedding/tools/compiler-js/target/classes" \
  deal.ui.UiDumpMain "$@"
