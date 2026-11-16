# Parity

The parity suite pins the ArkTS (TypeScript) compiler rewrite to the reference
JVM compiler: for every case, both compilers must produce byte-for-byte
identical js-backend output — the compiled module artifacts, the source-map
sidecars and the `--diagnostics-json` document — with the same exit code.
The JVM compiler is the authority; a divergence in either direction is an
ArkTS parity failure, never a JVM re-record without reason.

- Cases are self-contained projects: `deal.json` (languageVersion "1.5",
  backend "js") plus `src/main.deal`, with the corpus classification headers
  (`// @spec:`, `// @description:`, `// @expected:`, `// @features:`) the
  harness strips before compiling. Compile-error cases pin their exact
  diagnostic code in the header, matching the conformance convention.
- `tools/parity-js.sh record` stores normalized goldens under
  `test/parity/golden/<case>/` (exit code, diagnostics, artifacts); work-root
  paths are rewritten to `<CASE>` so goldens are machine-independent.
  `compare` diffs the two compilers live; `check` diffs the ArkTS compiler
  against the goldens. Goldens exclude `deal/runtime.js` and `std/` — they
  are statically deployed library files, not compiler output.
- Both compilers run with the repo root as CWD on copies under
  `/tmp/deal-parity/<case>`: the compiler bakes absolute source paths into
  the JS artifacts, so identical input location and CWD are part of the
  parity contract.
- Parity is compilation only, not execution: runtime behavior stays with the
  conformance corpus and its JS/LuaJIT/JVM obligations.
- Grow the corpus before implementing each phase; the suite is intended to
  scale onto `test/conformance/frontend` once case discovery matches. Never
  weaken a comparison to let a divergence pass.
