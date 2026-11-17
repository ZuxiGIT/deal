#!/bin/bash
# Compiles the JVM-side lexer dump main on demand and runs it: prints the
# deterministic dump of "<file>" "<source>" to stdout. Dev tool, not a gate.
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLASSES="$ROOT/build/test-classes"

mkdir -p "$CLASSES"
javac --release 25 -proc:none -cp "$ROOT/build" -d "$CLASSES" \
  "$ROOT/tools/LexerDumpMain.java"

java -cp "$ROOT/build:$CLASSES" deal.parity.LexerDumpMain "$@"
