#!/bin/bash
# Compiles the JVM-side checker dump main on demand and runs it: prints the
# deterministic diagnostics dump of "<file>" "<source>" to stdout. Dev tool.
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLASSES="$ROOT/build/test-classes"

mkdir -p "$CLASSES"
javac --release 25 -proc:none -cp "$ROOT/build" -d "$CLASSES" \
  "$ROOT/tools/LexerDumpMain.java" "$ROOT/tools/ParserDumpMain.java" \
  "$ROOT/tools/CheckDumpMain.java"

java -cp "$ROOT/build:$CLASSES" deal.parity.CheckDumpMain "$@"
