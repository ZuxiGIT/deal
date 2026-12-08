const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');

const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');
function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', timeout: 120000, maxBuffer: 64 * 1024 * 1024,
    env: { ...process.env, DEAL_DIAGNOSTICS_JSON: '1' },
  });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function snapshot(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true }).filter(file =>
    fs.statSync(path.join(directory, file)).isFile()).sort().map(file =>
    [file, fs.readFileSync(path.join(directory, file))]));
}
function parity(t, source, accepted, stdout, imports = {}, externals = {}, runtimeFiles = {}) {
  const directory = fs.mkdtempSync('/tmp/opencode/deal-array-sorted-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  fs.mkdirSync(path.join(directory, 'src'));
  const entry = path.join(directory, 'src/main.deal');
  for (const [file, text] of Object.entries({ 'main.deal': source, ...imports })) {
    const target = path.join(directory, 'src', file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, text);
  }
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'], externals,
  }));
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
  const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
  assert.equal(jvm.status, accepted ? 0 : 1, 'frozen JVM acceptance: ' + jvm.stderr);
  const expectedDiagnostics = fs.readFileSync(diagnostics);
  const expectedArtifacts = snapshot(output);
  function installRuntime() {
    for (const [file, text] of Object.entries(runtimeFiles)) {
      const target = path.join(output, file);
      assert.ok(!fs.existsSync(target), 'host fixture cannot replace an emitted artifact');
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.writeFileSync(target, text);
    }
  }
  if (accepted) installRuntime();
  const runtime = accepted ? invoke(process.execPath, [path.join(output, 'main.js')]) : null;
  if (runtime) {
    const expected = typeof stdout === 'string' ? { status: 0, stdout } : stdout;
    assert.equal(runtime.status, expected.status, runtime.stderr);
    assert.equal(runtime.stdout, expected.stdout, 'explicit sort semantics');
    if (expected.code) assert.ok(runtime.stderr.startsWith('DEAL_ERROR_CODE: ' + expected.code + ' '), runtime.stderr);
  }
  fs.rmSync(output, { recursive: true, force: true });
  fs.rmSync(diagnostics);
  const actual = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
  assert.equal(actual.status, jvm.status, actual.stderr);
  assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics, 'exact diagnostic bytes and metadata');
  assert.deepEqual(snapshot(output), expectedArtifacts, 'all JS, source-map and runtime bytes');
  if (runtime) {
    installRuntime();
    assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), runtime);
  }
}

test('toSorted canonical merge order and short arity preserve stable identity in fresh mutable output', t => {
  parity(t, `class Item { key: number; name: string; }
    export function main(): void {
      let a: Item = {key: 2, name: "a"}; let b: Item = {key: 1, name: "b"};
      let c: Item = {key: 2, name: "c"}; let d: Item = {key: 1, name: "d"};
      let source: readonly Item[] = [a, b, c, d]; let trace = "";
      let result: Item[] = source.toSorted((x, y): number => { trace += x.name + y.name; return x.key-y.key; });
      console.log(trace); console.log(result[0].name + result[1].name + result[2].name + result[3].name);
      if (result[0] === b && result[2] === a) { console.log("identity"); }
      result[0].name = "B"; result.push(a); result[0] = c;
      console.log(source[1].name); console.log(String(source.length)); console.log(String(result.length));
      let ties = source.toSorted((): number => 0); console.log(ties[0].name + ties[1].name);
    }`, true, 'abcdbdadac\nbdac\nidentity\nB\n4\n5\naB\n');
});

test('toSorted evaluates receiver and comparator factory once before dense snapshot; mutation cannot change snapshot', t => {
  parity(t, `function receiver(source: number[]): number[] { console.log("receiver"); return source; }
    function factory(source: number[]): (a: number, b: number) => number {
      console.log("factory"); source.push(0); return (a, b): number => { source[0] = 99; source.push(8); return a-b; };
    }
    export function main(): void {
      let source = [4, 3, 2, 1]; let result = receiver(source).toSorted(factory(source));
      console.log(String(result.length)); console.log(String(result[0])); console.log(String(result[4]));
      console.log(String(source[0]));
      let comparator: (a: number, b: number) => number = (a, b): number => {
        comparator = (): number => -1; return a-b;
      };
      result = [3, 2, 1].toSorted(comparator); console.log(String(result[0]));
    }`, true, 'receiver\nfactory\n5\n0\n4\n99\n1\n');
});

test('toSorted empty and singleton allocate a fresh result without invoking comparator', t => {
  parity(t, `export function main(): void {
    let calls = 0; let empty: number[] = []; let one = [7];
    let a = empty.toSorted((): number => { calls++; return 0; });
    let b = one.toSorted((value): number => { calls++; return value; });
    if (a !== empty && b !== one) { console.log("fresh"); }
    console.log(String(calls)); console.log(String(b[0])); a.push(2); b[0] = 4;
    console.log(String(empty.length)); console.log(String(one[0]));
  }`, true, 'fresh\n0\n7\n0\n7\n');
});

for (const [label, body] of Object.entries({
  'missing comparator': 'source.toSorted();',
  'extra argument': 'source.toSorted((a, b): number => a-b, 0);',
  'extracted member': 'let comparator = source.toSorted;',
  'nonfunction': 'source.toSorted(1);',
  'implicit result': 'source.toSorted((a, b) => a-b);',
  'boolean result': 'source.toSorted((a, b): boolean => true);',
  'void result': 'source.toSorted((a, b): void => {});',
  'never result': 'source.toSorted((a, b): never => { throw {name: "STOP", message: "stop"}; });',
  'async result': 'source.toSorted(async (a, b): number => a-b);',
  'wrong element': 'source.toSorted((a: string, b: string): number => 0);',
  'excess comparator arity': 'source.toSorted((a: number, b: number, extra: number): number => a-b);',
  'readonly cannot regain write authority': 'let mutable: number[] = source; mutable[0] = 0;',
})) {
  test(`toSorted rejects ${label} with frozen diagnostic bytes`, t => {
    parity(t, `function f(source: readonly number[]): void { ${body} } export function main(): void {}`, false);
  });
}

test('toSorted number comparator preserves NaN and signed-zero ties and orders infinities', t => {
  parity(t, `export function main(): void {
    let source = [-0, 0, -0];
    let zeros = source.toSorted((): number => -0);
    console.log(String(1 / zeros[0])); console.log(String(1 / zeros[1])); console.log(String(1 / zeros[2]));
    let ties = [3, 1, 2].toSorted((): number => 0 / 0);
    console.log(String(ties[0])); console.log(String(ties[1])); console.log(String(ties[2]));
    let ordered = [3, 1, 2].toSorted((a, b): number => a < b ? -1 / 0 : a > b ? 1 / 0 : 0);
    console.log(String(ordered[0])); console.log(String(ordered[1])); console.log(String(ordered[2]));
  }`, true, '-Infinity\nInfinity\n-Infinity\n3\n1\n2\n1\n2\n3\n');
});

test('toSorted callback failure preserves destination and uncaught original error', t => {
  parity(t, `export function main(): void {
    let source = [3, 1, 2]; let destination = [9]; let previous = destination; let count = 0;
    try { destination = source.toSorted((a, b): number => {
      count++; throw {name: "STOP", message: "comparator"};
    }); } catch (failure) { console.log((failure as Error).message); }
    if (destination === previous) { console.log("retained"); }
    console.log(String(count)); console.log(String(source[0]));
  }`, true, 'comparator\nretained\n1\n3\n');
  parity(t, `export function main(): void {
    [2, 1].toSorted((): number => { console.log("call"); throw {name: "STOP", message: "comparator"}; });
  }`, true, {status: 1, stdout: 'call\n'});
});

test('toSorted nominal providers remain invariant', t => {
  parity(t, `import * as left from "./left"; import * as right from "./right";
    function f(source: readonly left.Row[]): void {
      source.toSorted((a: right.Row, b: right.Row): number => a.value-b.value);
    } export function main(): void {}`, false, undefined, {
    'left.deal': 'export class Row { value: number; }',
    'right.deal': 'export class Row { value: number; }',
  });
});

test('toSorted readonly outer array is shallow; borrowed readonly inner arrays cannot become writable', t => {
  parity(t, `export function main(): void {
    let inner = [3]; let source: readonly number[][] = [inner];
    let result: number[][] = source.toSorted((): number => 0);
    result[0][0] = 8; result.push([1]); console.log(String(inner[0])); console.log(String(source.length));
  }`, true, '8\n1\n');
  parity(t, `function f(source: readonly (readonly number[])[]): void {
    let result = source.toSorted((): number => 0); result[0][0] = 8;
  } export function main(): void {}`, false);
});

test('toSorted missing host slots become dense undefined; nonoptional holes fail before callbacks', t => {
  parity(t, `import * as host from "host";
    export function main(): void {
      let source: (number | undefined)[] = [3, 2, 1]; host.hole(source); let calls = 0;
      let result = source.toSorted((a, b): number => { calls++; return (a as number)-(b as number); });
      console.log(String(result[0] as number)); console.log(String(result[1] as number));
      if (result[2] === undefined) { console.log("undefined"); }
      console.log(String(calls)); host.dense(result);
      let nums = [3, 2, 1]; host.hole(nums); let old = [9]; let output = old;
      try { output = nums.toSorted((): number => { console.log("unexpected"); return 0; }); }
      catch (failure) { console.log((failure as Error).name); }
      if (output === old) { console.log("retained"); }
    }`, true, '1\n3\nundefined\n1\ndense\nE8001\nretained\n', {
    'host.d.deal': 'export function dense(source: unknown): void; export function hole(source: unknown): void;',
  }, {host: {declaration: 'src/host.d.deal'}}, {
    'host.js': `const rt = require('./deal/runtime.js');
      exports.hole = source => { delete rt.reverseHostGraph(source)[1]; };
      exports.dense = source => { console.log(Object.hasOwn(rt.reverseHostGraph(source), 2) ? 'dense' : 'hole'); };`,
  });
});

test('toSorted reads and validates the whole host snapshot before comparator, permits repair and ignores later corruption', t => {
  parity(t, `import * as host from "host";
    export function main(): void {
      let source = [4, 3, 2, 1]; host.keep(source); host.corrupt(); let calls = 0; let output = [9]; let old = output;
      try { output = source.toSorted((a, b): number => { calls++; return a-b; }); }
      catch (failure) { console.log((failure as Error).name); }
      console.log(String(calls)); if (output === old) { console.log("retained"); }
      host.repair(); output = source.toSorted((a, b): number => { host.corrupt(); return a-b; });
      console.log(String(output[0])); console.log(String(output[3])); host.repair();
      output = source.toSorted((a, b): number => b-a); console.log(String(output[0]));
    }`, true, 'E8003\n0\nretained\n1\n4\n4\n', {
    'host.d.deal': 'export function corrupt(): void; export function keep(source: number[]): void; export function repair(): void;',
  }, {host: {declaration: 'src/host.d.deal'}}, {
    'host.js': `const rt = require('./deal/runtime.js'); let saved;
      exports.keep = source => { saved = rt.reverseHostGraph(source); };
      exports.corrupt = () => { saved[3] = 'bad'; }; exports.repair = () => { saved[3] = 1; };`,
  });
});

test('toSorted frozen host input remains unchanged while returned copy is mutable', t => {
  parity(t, `import * as host from "host";
    export function main(): void {
      let source = [3, 2, 1]; host.freeze(source); let result = source.toSorted((a, b): number => a-b);
      result[0] = 7; result.push(9); console.log(String(source[0])); console.log(String(result[0]));
      console.log(String(result.length)); host.check(source);
    }`, true, '3\n7\n4\nfrozen\n', {
    'host.d.deal': 'export function check(source: number[]): void; export function freeze(source: number[]): void;',
  }, {host: {declaration: 'src/host.d.deal'}}, {
    'host.js': `const rt = require('./deal/runtime.js');
      exports.freeze = source => { Object.freeze(rt.reverseHostGraph(source)); };
      exports.check = source => { console.log(Object.isFrozen(rt.reverseHostGraph(source)) ? 'frozen' : 'mutable'); };`,
  });
});

test('sorting integration composes Array.from map slice concat search case Math and hex bounds', t => {
  parity(t, `export function main(): void {
    let input: readonly string[] | null = null;
    let words: readonly string[] = input ?? "BETA,ALPHA,GAMMA".split(",");
    let normalized = Array.from(words, (word): string => word.toLowerCase());
    let source = normalized.map((word): string => word.slice(0x0)).slice(0x0, Math.min(0x2, words.length)).concat(["gamma"]);
    let ordered = source.toSorted((a, b): number => a < b ? -0x1 : a > b ? 0x1 : 0x0);
    console.log(ordered.join(";")); console.log(source.join(";"));
    console.log(ordered.includes("beta", Math.floor(0.5)) ? "found" : "missing");
    console.log(String(ordered.indexOf("gamma", 0x1))); ordered.push("last");
    console.log(ordered.map((word): string => word.toUpperCase()).join(";"));
  }`, true, 'alpha;beta;gamma\nbeta;alpha;gamma\nfound\n2\nALPHA;BETA;GAMMA;LAST\n');
});

test('sorting integration readonly Records coalescing guarded keys and shallow stable identities', t => {
  parity(t, `export function main(): void {
    let a: Record<string, string> = {key: "b", name: "first"};
    let b: Record<string, string> = {key: "a", name: "second"};
    let c: Record<string, string> = {key: "b", name: "third"};
    let input: readonly Record<string, string>[] | null = null;
    let rows: readonly Record<string, string>[] = input ?? [a, b, c];
    let sorted = Array.from(rows, (row): Record<string, string> => row).slice().concat([]).toSorted((x, y): number => {
      let left = x.key ?? ""; let right = y.key ?? ""; return left < right ? -1 : left > right ? 1 : 0;
    });
    console.log(sorted.map((row): string => row.name ?? "missing").join(";"));
    let key = "NAME".toLowerCase(); let first = sorted[0];
    if (first[key] !== undefined) console.log(first[key].substring(0x1));
    first.name = "changed"; console.log(b.name ?? "missing");
    if (sorted.includes(a)) console.log("identity"); console.log(String(sorted.indexOf(c)));
    sorted[0] = {key: "z"}; sorted.push({key: "x"}); console.log(String(rows.length));
  }`, true, 'second;first;third\necond\nchanged\nidentity\n2\n3\n');
});

test('sorting integration snapshot and comparator captures retain copy chains and ordinary never propagation', t => {
  parity(t, `function reject(): never { throw {name: "STOP", message: "comparator"}; }
    export function main(): void {
      let source = [0x3, 0x1, 0x2]; let calls = 0;
      let copy = source.slice().concat([0x0]);
      let ordered = copy.toSorted((a, b): number => { calls++; copy[0] = 9; source.push(8); return a-b; });
      console.log(ordered.map((value): string => String(value)).join(";")); console.log(String(copy[0])); console.log(String(source.length));
      let old = [7]; let destination = old;
      try { destination = Array.from(source, (value): number => value).slice().toSorted((a, b): number => reject()); }
      catch (failure) { console.log((failure as Error).message); }
      if (destination === old) console.log("retained"); console.log(String(calls));
    }`, true, '0;1;2;3\n9\n8\ncomparator\nretained\n5\n');
});

for (const result of ['never', 'void']) {
  test('sorting integration rejects result-only ' + result + ' comparators after Array.from and copy', t => {
    const body = result === 'never' ? 'throw {name: "STOP", message: "stop"};' : '';
    parity(t, `export function main(): void {
      let source: readonly number[] = [2, 1];
      Array.from(source, (value): number => value).map((value): number => value).slice().concat(source)
        .toSorted((a, b): ${result} => { ${body} });
    }`, false);
  });
}

test('sorting integration admits FOR_EACH copy and typed sort reads together and rejects crossed contracts', t => {
  require('./host-loader.cjs');
  const {ModuleLowerer} = require('./src/semantic/module-lowerer.ets');
  const {compileProjectJson} = require('./src/project/compile.ets');
  const {projectInput} = require('./host-run.cjs');
  const {validateArrayJoinContracts, validateForEachContracts} = require('./src/semantic/ir/semantic-op.ets');
  const {FailurePolicyId} = require('./src/semantic/ir/ir-enums.ets');
  const directory = fs.mkdtempSync('/tmp/opencode/deal-sorting-composition-ir-');
  t.after(() => fs.rmSync(directory, {recursive: true, force: true}));
  fs.mkdirSync(path.join(directory, 'src'));
  const entry = path.join(directory, 'src/main.deal');
  fs.writeFileSync(entry, `export function main(): void {
    let source: readonly number[] = [2, 1];
    let copy = Array.from(source, (value): number => value).slice().concat(source);
    let sorted = copy.toSorted((a, b): number => a-b);
    sorted.includes(1); sorted.indexOf(2);
  }`);
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({languageVersion: '1.6', backend: 'js', moduleRoots: ['src']}));
  const units = [], original = ModuleLowerer.prototype.buildUnit;
  ModuleLowerer.prototype.buildUnit = function (...args) {
    const unit = original.apply(this, args); units.push({unit, bodies: this.bodyTableOf()}); return unit;
  };
  try {
    const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, path.join(directory, 'out')))));
    assert.equal(report.internalError, null); assert.ok(report.modules);
  } finally { ModuleLowerer.prototype.buildUnit = original; }
  const {unit, bodies} = units.find(({unit}) => unit.ops.some(op => op.kind.name === 'FOR_EACH'));
  const ops = unit.ops;
  const validate = () => validateArrayJoinContracts(ops, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2');
  const each = () => validateForEachContracts(ops, bodies, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2');
  assert.equal(validate(), null); assert.equal(each(), null);
  const loop = ops.find(op => op.kind.name === 'FOR_EACH');
  const copies = ops.filter(op => ['ARRAY_SLICE', 'ARRAY_CONCAT', 'ARRAY_SEARCH'].includes(op.kind.name));
  const reads = ops.filter(op => ['ARRAY_HAS', 'ARRAY_ELEMENT_GET'].includes(op.kind.name));
  assert.equal(copies.length, 4); assert.ok(reads.length >= 6);
  for (const op of reads) {
    const payload = op.payload, policy = op.failurePolicy;
    op.failurePolicy = policy === FailurePolicyId.NO_DEAL_FAILURE
      ? FailurePolicyId.ARRAY_PRESENT_ELEMENT : FailurePolicyId.NO_DEAL_FAILURE;
    try { assert.equal(validate().code, 'E6005'); } finally { op.failurePolicy = policy; }
    for (const copy of copies) {
      op.payload = copy.payload;
      try { assert.equal(validate().code, 'E6005'); } finally { op.payload = payload; }
    }
    op.payload = loop.payload;
    try { assert.equal(validate().code, 'E6005'); } finally { op.payload = payload; }
    const producer = ops.find(candidate => candidate.result && candidate.result.id === payload.index.id);
    const descriptor = producer.resultType;
    producer.resultType = op.operandTypes[0];
    try { assert.equal(validate().code, 'E6005'); } finally { producer.resultType = descriptor; }
  }
  for (const copy of copies) {
    const saved = copy.payload; copy.payload = reads[0].payload;
    try { assert.equal(validate().code, 'E6005'); } finally { copy.payload = saved; }
    const iterable = loop.payload; loop.payload = saved;
    try { assert.equal(each().code, 'E6005'); } finally { loop.payload = iterable; }
  }
  assert.equal(validate(), null); assert.equal(each(), null);
});

test('toSorted expanded IR ties typed read payloads, operands, result descriptors and failure policies', t => {
  require('./host-loader.cjs');
  const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
  const { compileProjectJson } = require('./src/project/compile.ets');
  const { projectInput } = require('./host-run.cjs');
  const { validateArrayJoinContracts } = require('./src/semantic/ir/semantic-op.ets');
  const { DescString } = require('./src/semantic/ir/runtime-descriptor.ets');
  const { FailurePolicyId } = require('./src/semantic/ir/ir-enums.ets');
  const { ArrayHasPayload, ArrayElementGetPayload } = require('./src/semantic/ir/kind-payload.ets');
  const directory = fs.mkdtempSync('/tmp/opencode/deal-sorted-contract-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  fs.mkdirSync(path.join(directory, 'src'));
  const entry = path.join(directory, 'src/main.deal');
  fs.writeFileSync(entry, `export function main(): void {
    let source: readonly number[] = [2, 1]; source.toSorted((a, b): number => a-b);
  }`);
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
  }));
  const units = [];
  const original = ModuleLowerer.prototype.buildUnit;
  ModuleLowerer.prototype.buildUnit = function (...args) {
    const unit = original.apply(this, args); units.push(unit); return unit;
  };
  try {
    const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, path.join(directory, 'out')))));
    assert.equal(report.internalError, null);
    assert.ok(report.modules);
  } finally { ModuleLowerer.prototype.buildUnit = original; }
  const ops = units.flatMap(unit => unit.ops);
  const reads = ops.filter(op => ['ARRAY_HAS', 'ARRAY_ELEMENT_GET'].includes(op.kind.name));
  assert.equal(reads.filter(op => op.kind.name === 'ARRAY_HAS').length, 1);
  assert.equal(reads.filter(op => op.kind.name === 'ARRAY_ELEMENT_GET').length, 5);
  const validate = () => validateArrayJoinContracts(ops, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2');
  assert.equal(validate(), null);
  for (const op of reads) {
    assert.equal(op.operandTypes[0].canonicalSpecText(), '[number]');
    assert.equal(op.failurePolicy.name, op.kind.name === 'ARRAY_HAS' ? 'NO_DEAL_FAILURE' : 'ARRAY_PRESENT_ELEMENT');
    const result = op.resultType;
    op.resultType = DescString.INSTANCE;
    try { assert.equal(validate().code, 'E6005'); } finally { op.resultType = result; }
    const policy = op.failurePolicy;
    op.failurePolicy = policy === FailurePolicyId.NO_DEAL_FAILURE
      ? FailurePolicyId.ARRAY_PRESENT_ELEMENT : FailurePolicyId.NO_DEAL_FAILURE;
    try { assert.equal(validate().code, 'E6005'); } finally { op.failurePolicy = policy; }
    const payload = op.payload;
    op.payload = op.kind.name === 'ARRAY_HAS'
      ? new ArrayElementGetPayload(payload.arrayValue, payload.index)
      : new ArrayHasPayload(payload.arrayValue, payload.index);
    try { assert.equal(validate().code, 'E6005'); } finally { op.payload = payload; }
    const operands = op.operands;
    op.operands = [...operands].reverse();
    try { assert.equal(validate().code, 'E6005'); } finally { op.operands = operands; }
  }
});
