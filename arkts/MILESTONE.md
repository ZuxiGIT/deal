# Milestone: ArkTS DEAL compiler (JS backend)

## Goal

Rewrite the DEAL compiler — the JS-backend path only — in **ArkTS**, so the
on-device compiler runs directly in the Ark runtime's JIT, replacing the
TeaVM-compiled Java artifact (`embedding/tools/compiler-js` → `deal-cli.js`,
~13 MB) and the hidden-WebView staging it needs today.

The JVM compiler stays the reference implementation and keeps owning the
`jvm`, `llvm` and `lua` backends, the native toolchain, and the release gate.

## Parity contract

For every project in the parity corpus, the two compilers must produce
**byte-for-byte identical output** for the `js` backend configuration:

- every emitted artifact in the output directory (`main.js`,
  `main.deal.map.json`, `deal/runtime.js`, `std/*.js`, …) — same paths, same
  bytes, including the source comments, `$sN`/`$gN` local naming, and the
  source-map sidecar;
- the `--diagnostics-json` document — same codes, messages, ranges, and
  ordering (this pins lexer/parser/checker diagnostics as well).

This forces the ArkTS implementation to be a **faithful port of the JVM
algorithms** — parser tables, identifier allocation, canonical ordering and
emission formatting included — not an independent implementation from the
spec. Any cosmetic divergence (identifier numbering, comment text, map
order) is a parity failure.

Pin the environment so baked paths agree: both compilers run with the same
working directory (repo root, which anchors `deal/runtime.js`) on the same
case copy under the fixed work root `/tmp/deal-parity/<case>` (the compiler
bakes absolute source paths into `$rt.checkType(...)` calls and a relative
`Source:` comment into the artifacts).

## Scope

Port, in the JVM package order:

| JVM package | ArkTS module | Notes |
|---|---|---|
| `deal.deal.lexer` | `arkts/src/lexer/` | tokens, Unicode scalar spans, `@jsonable` directive events (E1044) |
| `deal.deal.parser` | `arkts/src/parser/` | AST, directive anchoring, file-directive evaluation |
| `deal.deal.checker` | `arkts/src/checker/` | name resolution, type checker (E1xxx semantics) |
| `deal.deal.semantic` | `arkts/src/semantic/` | lowerer, IR (`CanonicalJson`), release profile (`V1_5_ACTIVE`) |
| `deal.deal.codegen.js` | `arkts/src/backend/` | JS emitter — the byte-parity target |
| `deal.deal.project` | `arkts/src/project/` | manifest parse (E2010/E2012), module roots, stdlib surface |
| `deal.deal.diagnostics` | `arkts/src/diagnostics/` | structured output, JSON document |
| `deal.deal.module` | `arkts/src/module/` | orchestrator, export extraction, module identities |

Out of scope for this milestone: `jvm`/`llvm`/`lua` backends, `native`,
`toolchain`, `amend`/`repair` workspaces (editing protocol), Java-only
release tooling. The corpus is restricted to the js-backend surface; other
backends keep passing their existing Java gates.

## Test suite (parity harness)

`tools/parity-js.sh` with three modes:

- `record` — run the JVM compiler over `test/parity/cases/` and store
  normalized golden artifacts in `test/parity/golden/` (absolute work paths
  rewritten to `<CASE>` so goldens are machine-independent);
- `compare` — run JVM and ArkTS compilers on the same case copies and diff
  artifact directories and diagnostics byte-for-byte (the primary gate);
- `check` — run the ArkTS compiler and diff against the stored golden.

The harness is standalone for now; it is registered in
`tools/gate-manifest.sh` once the ArkTS compiler passes `compare`. Until
then `compare`/`check` fail cleanly via the `arkts/run.sh` placeholder.

Starter cases live in `test/parity/cases/<name>/` (`deal.json` +
`src/main.deal`). The suite is intended to scale onto the full
specification-indexed `test/conformance/frontend` corpus once case
discovery matches.

## Build and run

- **Build (host):** `arkts/build.sh` runs `es2panda --ets-module` on
  `arkts/src/main.ets`; it type-checks the whole module graph and emits the
  entry bytecode. The host build is the syntax/type gate.
- **Run:** the Ark runtime (JIT'd) is on-device; there is no host Ark VM in
  the SDK slice. `arkts/run.sh` is the placeholder launcher — wire an ark VM
  or an on-device harness over hdc here, then point the parity gate's
  `ARKTS_COMPILER` at it.
- The compiler consumes only an in-memory VFS (`arkts/src/vfs.ets`), never a
  real disk: the same shape the current TeaVM bundle uses on-device
  (`write`/`read`/`list`).

## Language feasibility (verified against the API 26 es2panda)

Writing the compiler in ArkTS is **possible** — and it is the *only* path
into the Ark runtime with this toolchain:

- es2panda emits `.abc` only for the `ets` extension; `--extension ts` and
  `--extension js` report `F0011: ... not supported within current build`.
  So a TS source transpiled to JS can only run in ArkWeb (V8, the current
  WebView), never in ark_js_vm — TS→JS does not reach the stated goal.
- Strict ArkTS in this SDK is far more permissive than the historical spec,
  verified by probe:
  - **allowed:** unions of object types, generic classes/methods with
    `extends` constraints, `T | null`, interface hierarchies with
    `instanceof` + `as` narrowing, object literals typed by a declared
    class, `Int`, `Map`/`Set` iteration, abstract classes;
  - **forbidden:** `any` and `unknown` (`ESE153545` — use `Object` plus
    casts, the pattern the app already uses), structural/untyped object
    literals, non-exported types in exported signatures;
  - **quirks:** number-typed indexing depends on the project stdlib config
    (the messenger app indexes with plain `number` today); class names must
    avoid the ArkTS stdlib namespace (`Left`, `Right`, `Box`, `Text`, …).
- The JVM compiler core has no reflection in the js-backend path (the
  `Class.forName`/record-reflection sites sit in the jvm backend and the
  amend protocol, both out of scope), so nothing blocks the port.
- Java-21 shapes translate mechanically: sealed types (46) → interface
  hierarchies; records (266) → classes; pattern-matching sites (3149) →
  `instanceof` chains; `Optional` → `T | null`; `Either` → class hierarchy;
  streams (139) → loops.

## Phases

1. **Harness + golden baseline** (first commit): parity corpus, `record`
   mode against the JVM compiler, committed goldens.
2. **Frontend parity**: lexer + parser + diagnostics-json; `compare` green
   on all compile-error cases.
3. **Semantic parity**: checker + lowerer + IR; diagnostics parity green.
4. **Emitter parity**: js backend byte parity; `compare` green on all
   compile-ok cases.
5. **Integration**: swap the TeaVM `deal-cli.js` for the ArkTS compiler on
   device; the existing `EmbeddingHost` checker lane must pass unchanged.

## Risks

- **ArkTS restrictions** (no `any`/`unknown`, no structural literals) against
  compiler-shaped code. Mitigation: model everything through declared
  interfaces and classes; use `Object` plus casts only at JSON/document
  boundaries, exactly like the existing app code.
- **Byte-level emitter parity** is the hard part, not the frontend — any
  divergence in identifier allocation or formatting fails the gate.
- **Java-only dependencies**: `Path`, `Files`, and collection semantics must
  map onto the in-memory VFS used by the current on-device bundle.
- **Host runner**: until an ark VM launcher exists, only `record` mode and
  the es2panda type-check run on the host; `compare`/`check` need the device
  harness.
