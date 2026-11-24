#!/usr/bin/env node
// Host-side ArkTS DEAL compiler benchmark (proxy for the on-device compile
// worker pool). Exercises the canonical algorithms under Node through
// host-loader.cjs, over the same generated-project corpus as the JVM
// tools/benchmark-compiler.py, and reports end-to-end compileProjectJson
// throughput plus a per-op contract-digest microbenchmark.
//
// This is measurement tooling only: it never changes compiler output and is
// never bundled into messenger. Native Ark runtime verification is separate.
//
// Usage:
//   OHOS_SDK=... node arkts/tools/benchmark.cjs [--iters N] [--cases a,b,c] [--no-digest]
const fs = require('node:fs');
const path = require('node:path');
const { performance } = require('node:perf_hooks');
require(path.join(__dirname, '..', 'host-loader.cjs'));

const { compileProjectJson } = require('../src/project/compile.ets');
const { ContractSnapshotCanonicalizer } = require('../src/semantic/ir/contract-canonicalizer');
const { OperationContractSnapshot } = require('../src/semantic/ir/semantic-op');
const { SemanticOpKind } = require('../src/semantic/ir/semantic-op-kind');
const { FailurePolicyId } = require('../src/semantic/ir/ir-enums');
const { BinaryPayload } = require('../src/semantic/ir/kind-payload');
const { BinarySelector } = require('../src/semantic/ir/selectors');
const { DescNumber } = require('../src/semantic/ir/runtime-descriptor');

function parseArgs(argv) {
  const args = { iters: 5, cases: null, digest: true };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--iters') args.iters = parseInt(argv[++i], 10);
    else if (argv[i] === '--cases') args.cases = argv[++i].split(',');
    else if (argv[i] === '--no-digest') args.digest = false;
  }
  return args;
}

const CASES = [
  { name: 'tiny', modules: 1, functions: 1, statements: 3 },
  { name: 'functions-100', modules: 1, functions: 100, statements: 3 },
  { name: 'functions-300', modules: 1, functions: 300, statements: 3 },
  { name: 'body-500', modules: 1, functions: 1, statements: 500 },
  { name: 'modules-30', modules: 30, functions: 10, statements: 3 },
  { name: 'classes-100', modules: 1, functions: 100, statements: 3 },
];

function buildProject(name, modulesCount, functions, statements) {
  const modules = {};
  const sourceFiles = {};
  for (let module = 0; module < modulesCount; module++) {
    const lines = [];
    if (module + 1 < modulesCount) {
      lines.push(`import * as next from "./m${module + 1}";`);
    }
    if (name === 'classes-100') {
      for (let i = 0; i < functions; i++) {
        lines.push(`export class C${i} { x:number; text:string; }`);
      }
    }
    for (let fn = 0; fn < functions; fn++) {
      lines.push(`export function f${fn}(x:number):number { let value:number=x;`);
      for (let s = 0; s < statements; s++) lines.push('value = value + 1;');
      lines.push('return value; }');
    }
    if (module === 0) {
      lines.push('export function main():null { let n:number=f0(0); return null; }');
    }
    const id = `m${module}`;
    modules[id] = lines.join('\n');
    sourceFiles[id] = `${id}.deal`;
  }
  return { moduleRootText: 'src', outputRoot: 'out', modules, sourceFiles, externals: {} };
}

function median(values) {
  const sorted = values.slice().sort((a, b) => a - b);
  return sorted[Math.floor(sorted.length / 2)];
}

function timeCompile(descriptor) {
  const json = JSON.stringify(descriptor);
  const start = performance.now();
  const raw = compileProjectJson(json);
  const elapsed = performance.now() - start;
  const result = JSON.parse(raw);
  if (result.internalError) throw new Error(result.internalError);
  return elapsed;
}

function buildDigestSnapshot() {
  const kind = SemanticOpKind.BINARY;
  const payload = new BinaryPayload(BinarySelector.NUMBER_ADD, DescNumber.INSTANCE, null);
  const snapshot = new OperationContractSnapshot(OperationContractSnapshot.VERSION, kind,
    DescNumber.INSTANCE, [DescNumber.INSTANCE, DescNumber.INSTANCE], payload.selector,
    payload, FailurePolicyId.NO_DEAL_FAILURE, []);
  return snapshot;
}

function timeDigest(snapshot, iterations) {
  const start = performance.now();
  for (let i = 0; i < iterations; i++) {
    ContractSnapshotCanonicalizer.digest(snapshot);
  }
  return (performance.now() - start) / iterations;
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  const cases = args.cases ? CASES.filter(c => args.cases.includes(c.name)) : CASES;
  const results = [];

  for (const c of cases) {
    const descriptor = buildProject(c.name, c.modules, c.functions, c.statements);
    // Warmup: first invocation pays JIT/loader costs.
    timeCompile(descriptor);
    const samples = [];
    for (let i = 0; i < args.iters; i++) samples.push(timeCompile(descriptor));
    const ms = median(samples);
    const perSec = 1000 / ms;
    results.push({ case: c.name, modules: c.modules, functions: c.functions,
      statements: c.statements, medianMs: Number(ms.toFixed(2)), compilesPerSec: Number(perSec.toFixed(2)) });
  }

  if (args.digest) {
    const snapshot = buildDigestSnapshot();
    const msPerDigest = timeDigest(snapshot, 20000);
    results.push({ case: 'contract-digest', modules: 0, functions: 0, statements: 0,
      medianMs: Number((msPerDigest * 1).toFixed(6)), compilesPerSec: Number((1000 / msPerDigest).toFixed(0)) });
  }

  console.log(JSON.stringify(results, null, 2));
}

main();
