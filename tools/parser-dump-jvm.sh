#!/bin/bash
# Compiles the JVM-side parser dump main on demand and runs it: prints the
# deterministic AST dump of "<file>" "<source>" to stdout. Dev tool.
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLASSES="$ROOT/build/test-classes"

mkdir -p "$CLASSES"
javac --release 25 -proc:none -cp "$ROOT/build" -d "$CLASSES" \
  "$ROOT/tools/LexerDumpMain.java" "$ROOT/tools/ParserDumpMain.java"

java -cp "$ROOT/build:$CLASSES" deal.parity.ParserDumpMain "$@"
