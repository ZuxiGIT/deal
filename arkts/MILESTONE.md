# ArkTS DEAL compiler: JavaScript backend

The native compiler lives in `src/`. Messenger synchronizes these sources into
its HAR and calls `compileProjectJson` and the Deal UI frontend on an ArkTS worker.
The JVM compiler is a frozen, read-only reference for external development tests.
Do not change JVM behavior, existing expectations, or comparison rules to admit
an ArkTS divergence. Other output backends remain owned by the JVM compiler.

## Host comparisons

`host-loader.cjs` erases TypeScript-compatible syntax for host tooling. It executes
the same compiler algorithms under Node; it neither verifies Ark runtime behavior
nor supplies a messenger runtime fallback. It is never packaged in the HAP.
Set `DEAL_TYPESCRIPT` to an SDK TypeScript package when automatic discovery is
unavailable.

From the DEAL repository root:

```sh
javac --release 25 -proc:none -cp build -d build/test-classes tools/LexerDumpMain.java tools/ParserDumpMain.java tools/CheckDumpMain.java arkts/test-tools/FrontendOracle.java
ARKTS_COMPILER=arkts/host-run.cjs tools/parity-js.sh compare
node --test arkts/parity.test.cjs
```

The dump helpers and compiler classes must be built from the frozen reference.
Deal UI comparisons also require the unchanged `UiDumpMain` test class and UI
compiler classes used by `tools/ui-dump-jvm.sh`.

The frontend-only oracle collects the frozen lexer, parser, resolver and checker
phase results, as production orchestration does. It uses an isolated module
resolver with the six standard modules; filesystem project imports are exercised
separately by live project comparisons. CLI dump transport removes exactly the
JVM printer's final newline; artifact and structured-diagnostic comparisons do
not normalize compiler output. Deal UI comparisons use the existing canonicalizer
for the reference's process-dependent action identities.

## Native builds and runtime checks

Build the messenger project through `arkui-hvigor` after synchronizing its compiler
with `tools/sync-compiler.py`. `--check` detects drift without writing files.
`arkts/run.sh` remains the existing device-backed parity transport; device runtime
checks require a connected compatible device. Host comparisons and successful HAP
builds do not establish device execution or UI behavior.
