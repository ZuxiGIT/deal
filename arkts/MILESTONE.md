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
export ARKTS_JVM_CLASSES=/path/to/frozen/classes
NODE_OPTIONS=--max-old-space-size=512 node --test arkts/parity.test.cjs arkts/object-key-parity.test.cjs arkts/native-parity-suite.test.cjs
```

The tests require explicit frozen compiler classes (`DEAL_PARITY_JVM_CLASSES` is
an alias; conflicting selections fail). ArkTS-owned dump adapters compile into a
fresh temporary directory with an empty source path. Deal UI comparisons also
require the unchanged `UiDumpMain` test class and UI compiler classes used by
`tools/ui-dump-jvm.sh`.

The frontend-only oracle collects the frozen lexer, parser, resolver and checker
phase results, including late resolver diagnostics and error stops. Its isolated
resolver rejects imports; filesystem project imports are exercised separately by
live project comparisons. The separate checker-dump adapter parses legacy stdlib
fixture declarations from `6cec38eac1e79984fc3205cd6d3b6c0d5ad87ad4:std/`, with
`std/json.d.deal` from `7525125883f9c2c71c282970f820d305fb4288f1`. These fixed resolver
inputs do not restore production stdlib supply. CLI dump transport removes exactly the
JVM printer's final newline; artifact and structured-diagnostic comparisons do
not normalize compiler output. Deal UI comparisons use the existing canonicalizer
for the reference's process-dependent action identities.

Host artifact publication requires Python 3 with POSIX `fcntl` for JVM-compatible
interprocess locking. An unavailable coordinator reports an operational
`publication.stage` failure (exit 1).

## Internal effect analysis

`src/amend/effect-analysis.ets` takes an exact AST root from a clean supplied-source
closure and rejects changes to the syntax edges it consumes. It models bounded
synchronous control flow, local calls with parameter substitution, nominal
fields, array elements, and a checked subset of scalar intrinsics. Loop joins
retain zero-iteration and break exits; only reaching paths advance execution.
Imported and opaque calls, exception handlers, and other unmodeled syntax retain
unknowns. Syntax and calls share a traversal depth budget. If an operand cannot
complete, the walker skips the pending invocation or store and marks the
expression partial. Completeness does not imply determinism or admission.

Run `node --test arkts/effect-analysis-parity.test.cjs` with `ARKTS_JVM_CLASSES`
set to compare all seven effect channels in the supported cases.

## Native builds and runtime checks

Run `OHOS_SDK=/path/to/sdk node arkts/test-tools/lint-sdk.cjs` for SDK ArkTS 1.1
lint with its constructor-property positive control. Build the messenger project
through `arkui-hvigor` after synchronizing its compiler with
`tools/sync-compiler.py`. `--check` detects drift without writing files.
`arkts/run.sh` remains the existing device-backed parity transport; device runtime
checks require a connected compatible device. Host comparisons and successful HAP
builds do not establish device execution or UI behavior.
