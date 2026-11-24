# Native compiler

Keep `src/` independent of messenger, platform APIs and filesystem implementations.
Port the frozen JVM algorithms faithfully, including identities, allocation order,
source spans, diagnostic ordering and emitted bytes. Fix divergences here; do not
modify the JVM compiler or its existing reference tooling/expectations.

`host-loader.cjs` and `host-run.cjs` are host-only adapters, never runtime fallbacks
or packaged compiler bundles. Keep host syntax erasure distinct from native ArkTS
compile/runtime verification. Test adapters may aggregate public JVM phase results
but must not alter those results. Synchronize messenger copies after source fixes.

`inspectUiWire` is an additive native diagnostic-only extension, not semantic
admission. It may recover at safe syntax boundaries and collect independent
parser/checker diagnostics with a deterministic 32-entry deduplicated limit and
explicit truncation. Skip tainted scopes and prerequisite-dependent checks; never
borrow-check damaged bodies or generate executable output from inspection.
Preserve strict `generateUi`, `generateUiWire` and dump parity, including singleton
failures. Preserve diagnostic metadata and operational internal errors. This
compiler targets dynamic ArkTS 1.1: use `class` and `number`, not static-only
`final` or `int`. Host-loader tests do not establish native SDK verification.

`inspectUiWire` accepts the same seven arguments as `generateUiWire` and returns
JSON containing only `diagnostics`, `internalError` and `truncated`. Collection
order is UI syntax, DEAL syntax/extraction, pack syntax, then reachable UI checker
traversal; exact duplicates keep their first occurrence. Tainted DEAL declarations
are excluded, missing declaration prerequisites block dependent inspection, and
incomplete graphs cannot establish handler reachability or absence. Inspection
never invokes generation or the full project compiler. Run host regressions with
`node --test arkts/diagnostics.test.cjs`; retain frozen UI parity with
`node --test --test-name-pattern='Deal UI generation' arkts/parity.test.cjs`.

`inspectProjectJson(descriptorJson: string): string` shares the existing project
compiler's descriptor and registry check path, returning `profile`, `diagnostics`,
`modules: null` and `internalError` before planning, lowering or emission even for
clean projects. It is diagnostic-only, never admission. Preserve compile report
bytes, diagnostic ordering, early failures and internal-error precedence; do not
filter framework sources or host declarations. Run
`node --test arkts/project-inspection.test.cjs` and
`node --test arkts/parity.test.cjs` for this boundary. Messenger synchronization,
worker integration and native HAP verification belong to the integration caller.
