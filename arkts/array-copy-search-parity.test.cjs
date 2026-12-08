const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');
function invoke(command, args) {
  const result = spawnSync(command, args, {cwd: root, encoding: 'utf8', timeout: 120000,
    maxBuffer: 64 * 1024 * 1024, env: {...process.env, DEAL_DIAGNOSTICS_JSON: '1'}});
  if (result.error) throw result.error;
  return {status: result.status, stdout: result.stdout, stderr: result.stderr};
}
function snapshot(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, {recursive: true}).filter(file =>
    fs.statSync(path.join(directory, file)).isFile()).sort().map(file =>
    [file, fs.readFileSync(path.join(directory, file))]));
}
function parity(t, source, accepted, stdout, host) {
  const directory = fs.mkdtempSync('/tmp/opencode/deal-array-copy-search-');
  t.after(() => fs.rmSync(directory, {recursive: true, force: true}));
  fs.mkdirSync(path.join(directory, 'src'));
  const entry = path.join(directory, 'src/main.deal');
  fs.writeFileSync(entry, source);
  if (host) fs.writeFileSync(path.join(directory, 'src/host.d.deal'), host.declaration);
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({languageVersion: '1.6',
    backend: 'js', moduleRoots: ['src'], externals: host ? {host: {declaration: 'src/host.d.deal'}} : {}}));
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
  const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
  assert.equal(jvm.status, accepted ? 0 : 1, 'frozen JVM acceptance: ' + jvm.stderr);
  const expectedDiagnostics = fs.readFileSync(diagnostics);
  const expectedArtifacts = snapshot(output);
  function installRuntime() {
    if (host) {
      assert.ok(!fs.existsSync(path.join(output, 'host.js')));
      fs.writeFileSync(path.join(output, 'host.js'), host.runtime);
    }
  }
  if (accepted) installRuntime();
  const runtime = accepted ? invoke(process.execPath, [path.join(output, 'main.js')]) : null;
  if (runtime) {
    const expected = typeof stdout === 'string' ? {status: 0, stdout} : stdout;
    assert.equal(runtime.status, expected.status, runtime.stderr);
    assert.equal(runtime.stdout, expected.stdout);
    if (expected.code) assert.ok(runtime.stderr.startsWith('DEAL_ERROR_CODE: ' + expected.code + ' '), runtime.stderr);
  }
  fs.rmSync(output, {recursive: true, force: true});
  fs.rmSync(diagnostics);
  const actual = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
  assert.equal(actual.status, jvm.status, actual.stderr);
  assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics, 'exact raw diagnostics and metadata');
  assert.deepEqual(snapshot(output), expectedArtifacts, 'complete JS/map/runtime artifacts');
  if (runtime) {
    installRuntime();
    assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), runtime);
  }
}

test('slice/concat fresh mutable shallow copies and readonly receivers/arguments', t => {
  parity(t, `export function main(): void {
    let nested: number[][] = [[1], [2]]; let view: readonly number[][] = nested;
    let copy: number[][] = view.slice(); copy[0][0] = 7; copy.push([3]);
    let tail: readonly number[][] = [[4]]; let joined: number[][] = view.concat(tail);
    joined.push([5]); joined[1][0] = 9;
    console.log(String(nested[0][0])); console.log(String(nested[1][0]));
    console.log(String(nested.length)); console.log(String(copy.length)); console.log(String(joined.length));
    let source: readonly number[] = [1, 2, 3];
    console.log(String(source.slice(1).length)); console.log(String(source.slice(1, 2)[0]));
    console.log(source.includes(2) ? "true" : "false"); console.log(String(source.indexOf(3)));
  }`, true, '7\n9\n2\n3\n4\n2\n2\ntrue\n2\n');
});

for (const method of ['slice', 'concat', 'includes', 'indexOf']) {
  const cases = {
    'direct only': `let extracted = source.${method};`,
    'extra arguments': `source.${method}(${method === 'concat' ? '[1], [2]' : '1, 2, 3'});`,
    'wrong argument type': `source.${method}("bad");`,
    ...(method === 'slice' ? {} : {'missing argument': `source.${method}();`}),
  };
  for (const [label, body] of Object.entries(cases)) {
    test(`${method} rejects ${label} with frozen exact diagnostics`, t => {
      parity(t, `function f(source: readonly number[]): void { ${body} } export function main(): void {}`, false);
    });
  }
}
for (const body of [
  'let wide: readonly unknown[] = [1]; source.concat(wide);',
  'let other: readonly string[] = ["a"]; source.concat(other);',
  'source.slice(0, undefined);',
  'source.includes(undefined);',
  'source.indexOf(null);',
]) {
  test('invariance and present optional arguments: ' + body, t => {
    parity(t, `function f(source: readonly number[]): void { ${body} } export function main(): void {}`, false);
  });
}

test('receiver and arguments evaluate once in order before length capture, including self-concat', t => {
  parity(t, `export function main(): void {
    let seen: string = "";
    let receiver = (source: number[]): number[] => { seen += "r"; return source; };
    let bound = (source: number[], text: string, value: number): number => { seen += text; source.push(8); return value; };
    let other = (source: number[]): number[] => { seen += "o"; source.push(9); return source; };
    let needle = (source: number[]): number => { seen += "v"; source.push(6); return 6; };
    let source = [1]; let copy = receiver(source).slice(bound(source, "s", 0), bound(source, "e", 3));
    console.log(seen); console.log(String(copy.length)); seen = "";
    let joined = receiver(source).concat(other(source)); console.log(seen); console.log(String(joined.length));
    console.log(String(joined[3])); seen = "";
    console.log(receiver(source).includes(needle(source), bound(source, "f", -2)) ? "true" : "false");
    console.log(seen); seen = "";
    console.log(String(receiver(source).indexOf(needle(source), bound(source, "f", -2)))); console.log(seen);
  }`, true, 'rse\n3\nro\n8\n9\ntrue\nrvf\n6\nrvf\n');
});

test('same-spelled function fields stay ordinary first-class user calls', t => {
  parity(t, `class Box {
    slice: (start: number) => number; concat: (other: number) => number;
    includes: (value: number) => boolean; indexOf: (value: number) => number;
  }
  export function main(): void {
    let box: Box = {slice: (start: number): number => start + 1,
      concat: (other: number): number => other + 2, includes: (value: number): boolean => value === 3,
      indexOf: (value: number): number => value + 4};
    let extracted = box.slice; console.log(String(extracted(1))); console.log(String(box.concat(2)));
    console.log(box.includes(3) ? "true" : "false"); console.log(String(box.indexOf(4)));
  }`, true, '2\n4\ntrue\n8\n');
});

test('optional elements retain present undefined/null rather than treating them as holes', t => {
  parity(t, `export function main(): void {
    let source: (number | null | undefined)[] = [undefined, null, 2];
    let view: readonly (number | null | undefined)[] = source;
    let copy = view.slice(0, 2); let joined = view.concat(copy);
    console.log(String(copy.length)); console.log(String(joined.length));
    console.log(view.includes(undefined) ? "true" : "false"); console.log(String(view.indexOf(undefined)));
    console.log(view.includes(null, 1) ? "true" : "false"); console.log(String(view.indexOf(null, 1)));
  }`, true, '2\n5\ntrue\n0\ntrue\n1\n');
});

for (const method of ['slice', 'concat', 'includes', 'indexOf']) {
  test(`${method} preserves host holes separately from present undefined`, t => {
    const expression = method === 'slice' ? 'source.slice()' : method === 'concat' ? 'source.concat(source)'
      : method === 'includes' ? 'source.includes(undefined)' : 'source.indexOf(undefined)';
    const use = method === 'slice' || method === 'concat'
      ? 'console.log(String(result.length)); console.log(String(result.indexOf(undefined)));' : method === 'includes'
      ? 'console.log(result ? "true" : "false");' : 'console.log(String(result));';
    parity(t, `import * as host from "host";
      export function main(): void {
        let source: (number | undefined)[] = host.source();
        let result = ${expression}; ${use}
      }`, true, method === 'slice' ? '3\n1\n' : method === 'concat'
      ? '6\n1\n' : method === 'includes' ? 'true\n' : '1\n', {
      declaration: 'export function source(): (number | undefined)[];',
      runtime: 'exports.source = () => [, undefined, 3];',
    });
  });
}

for (const method of ['slice', 'concat', 'includes', 'indexOf']) {
  test(`${method} validates live present storage elements with exact E8003`, t => {
    const expression = method === 'slice' ? 'source.slice()' : method === 'concat' ? 'source.concat(source)'
      : `source.${method}(99)`;
    parity(t, `import * as host from "host"; export function main(): void {
      let source = [1, 2]; host.corrupt(source); ${expression};
    }`, true, {status: 1, stdout: '', code: 'E8003'}, {
      declaration: 'export function corrupt(source: number[]): void;',
      runtime: 'exports.corrupt = source => { source[1] = "bad"; };',
    });
  });
}

test('search function elements admit compatible shorter arity through the canonical position adapter', t => {
  parity(t, `export function main(): void {
    let short = (value: number): number => value;
    let source: ((value: number, index: number) => number)[] = [];
    console.log(source.includes(short) ? "true" : "false"); console.log(String(source.indexOf(short)));
  }`, true, 'false\n-1\n');
});

test('search sees holes as undefined but indexOf skips holes with no explicit undefined', t => {
  parity(t, `import * as host from "host"; export function main(): void {
    let source = host.source(); console.log(source.includes(undefined) ? "true" : "false");
    console.log(String(source.indexOf(undefined))); let copy = source.slice();
    console.log(String(copy.indexOf(undefined))); let joined = source.concat(source);
    console.log(String(joined.length)); console.log(String(joined.indexOf(undefined)));
  }`, true, 'true\n-1\n-1\n6\n-1\n', {
    declaration: 'export function source(): (number | undefined)[];', runtime: 'exports.source = () => [, 2, 3];',
  });
});

test('refined element reads keep their declared storage descriptors at copy/search boundaries', t => {
  parity(t, `class Box { values: number[] | undefined; value: number | undefined; }
  export function main(): void {
    let box: Box = {values: [1, 2], value: 2};
    if (box.values !== undefined) { let copy = box.values.slice(); console.log(String(copy.length)); }
    if (box.values !== undefined) { let joined = box.values.concat([3]); console.log(String(joined.length)); }
    if (box.values !== undefined && box.value !== undefined) {
      console.log(box.values.includes(box.value) ? "true" : "false");
    }
    if (box.values !== undefined && box.value !== undefined) { console.log(String(box.values.indexOf(box.value))); }
  }`, true, '2\n3\ntrue\n1\n');
});

test('copy/search operation payloads tie exact operands, descriptors and mutable results before publication', t => {
  require('./host-loader.cjs');
  const {ModuleLowerer} = require('./src/semantic/module-lowerer.ets');
  const {compileProjectJson} = require('./src/project/compile.ets');
  const {projectInput} = require('./host-run.cjs');
  const {validateArrayJoinContracts, SemanticOp, OperationContractSnapshot} = require('./src/semantic/ir/semantic-op.ets');
  const {SemanticOpKind} = require('./src/semantic/ir/semantic-op-kind.ets');
  const {JsEmitterSession} = require('./src/backend/js-emitter.ets');
  const {DescString} = require('./src/semantic/ir/runtime-descriptor.ets');
  const directory = fs.mkdtempSync('/tmp/opencode/deal-array-copy-contract-');
  t.after(() => fs.rmSync(directory, {recursive: true, force: true}));
  fs.mkdirSync(path.join(directory, 'src'));
  const entry = path.join(directory, 'src/main.deal');
  fs.writeFileSync(entry, `export function main(): void {
    let source: readonly number[] = [1]; source.slice(); source.concat(source);
    source.includes(1); source.indexOf(1);
    Array.from(source, (value): number => value);
  }`);
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({languageVersion: '1.6', backend: 'js', moduleRoots: ['src']}));
  const units = [];
  const original = ModuleLowerer.prototype.buildUnit;
  ModuleLowerer.prototype.buildUnit = function (...args) {
    const unit = original.apply(this, args); units.push({unit, bodies: this.bodyTableOf()}); return unit;
  };
  try {
    const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, path.join(directory, 'out')))));
    assert.equal(report.internalError, null); assert.ok(report.modules);
  } finally { ModuleLowerer.prototype.buildUnit = original; }
  const {validateForEachContracts} = require('./src/semantic/ir/semantic-op.ets');
  const {ForEachPayload} = require('./src/semantic/ir/kind-payload.ets');
  const {IterationMode} = require('./src/semantic/ir/ir-enums.ets');
  const {unit, bodies} = units.find(({unit}) => unit.ops.some(op => op.kind.name === 'FOR_EACH'));
  const ops = unit.ops;
  assert.equal(validateForEachContracts(ops, bodies, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2'), null);
  const forEach = ops.find(op => op.kind.name === 'FOR_EACH');
  const copyPayloads = ops.filter(op => ['ARRAY_SLICE', 'ARRAY_CONCAT', 'ARRAY_SEARCH'].includes(op.kind.name));
  for (const copy of copyPayloads) {
    const kind = SemanticOpKind.FOR_EACH;
    const malformed = new SemanticOp(forEach.opId, kind, forEach.origin, forEach.result, forEach.resultType,
      forEach.operands, forEach.operandTypes, copy.payload, forEach.failurePolicy,
      new OperationContractSnapshot(1, kind, forEach.resultType, forEach.operandTypes, null, copy.payload, forEach.failurePolicy, []));
    const broken = ops.map(op => op === forEach ? malformed : op);
    assert.equal(validateForEachContracts(broken, bodies, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2').code, 'E6005');
  }
  const savedMode = forEach.payload.mode;
  forEach.payload.mode = IterationMode.STRING_SCALARS;
  try { assert.equal(validateForEachContracts(ops, bodies, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2').code, 'E6005'); }
  finally { forEach.payload.mode = savedMode; }
  const selected = ops.filter(op => ['ARRAY_SLICE', 'ARRAY_CONCAT', 'ARRAY_SEARCH'].includes(op.kind.name));
  assert.equal(selected.length, 4);
  for (const op of selected) {
    for (const kind of [SemanticOpKind.ARRAY_SLICE, SemanticOpKind.ARRAY_CONCAT, SemanticOpKind.ARRAY_SEARCH]) {
      if (kind === op.kind) continue;
      const contract = new OperationContractSnapshot(1, kind, op.resultType, op.operandTypes,
        null, op.payload, op.failurePolicy, []);
      const malformed = new SemanticOp(op.opId, kind, op.origin, op.result, op.resultType,
        op.operands, op.operandTypes, op.payload, op.failurePolicy, contract);
      const broken = ops.map(candidate => candidate === op ? malformed : candidate);
      assert.equal(validateArrayJoinContracts(broken, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2').code, 'E6005');
      const emit = kind === SemanticOpKind.ARRAY_SLICE ? 'emitArraySlice'
        : kind === SemanticOpKind.ARRAY_CONCAT ? 'emitArrayConcat' : 'emitArraySearch';
      assert.throws(() => JsEmitterSession.prototype[emit].call({}, malformed),
        new RegExp(kind.name + ' requires ' + kind.payloadName + ' \\(producer defect\\)'));
    }
    const wrongPayload = forEach.payload;
    assert.ok(wrongPayload instanceof ForEachPayload);
    const mismatched = new SemanticOp(op.opId, op.kind, op.origin, op.result, op.resultType,
      op.operands, op.operandTypes, wrongPayload, op.failurePolicy,
      new OperationContractSnapshot(1, op.kind, op.resultType, op.operandTypes, null, wrongPayload, op.failurePolicy, []));
    assert.equal(validateArrayJoinContracts(ops.map(candidate => candidate === op ? mismatched : candidate),
      'main', 'canonicalArkTSv16', 'deal.semantic-ir/2').code, 'E6005');
    assert.equal(op.operandTypes[0].canonicalSpecText(), 'readonly[number]');
    assert.equal(op.failurePolicy.name, 'ARRAY_ELEMENT_DESCRIPTOR');
    assert.equal(validateArrayJoinContracts(ops, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2'), null);
    const savedResult = op.resultType; op.resultType = DescString.INSTANCE;
    try { assert.equal(validateArrayJoinContracts(ops, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2').code, 'E6005'); }
    finally { op.resultType = savedResult; }
    const savedOperand = op.operands[0]; op.operands[0] = op.operands[1];
    try { assert.equal(validateArrayJoinContracts(ops, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2').code, 'E6005'); }
    finally { op.operands[0] = savedOperand; }
  }
});

test('saved receiver and needle retain identity when later arguments reassign their original bindings', t => {
  parity(t, `export function main(): void {
    let source = [1, 2]; let needle: number = 2;
    let from = (): number => { source = [9]; needle = 9; return 0; };
    console.log(source.includes(needle, from()) ? "true" : "false");
    console.log(String(source[0])); console.log(String(needle));
    source = [1, 2]; needle = 2; console.log(String(source.indexOf(needle, from())));
    source = [1, 2]; let bound = (): number => { source = [9]; return 1; };
    let copy = source.slice(bound()); console.log(String(copy[0]));
    source = [1, 2]; let other = (): number[] => { source = [9]; return source; };
    let joined = source.concat(other()); console.log(String(joined[0])); console.log(String(joined[2]));
  }`, true, 'true\n9\n9\n1\n2\n1\n9\n');
});

test('search short-circuits and slice bounds avoid validating untouched bad host elements', t => {
  parity(t, `import * as host from "host"; export function main(): void {
    let source = [1, 2]; host.corrupt(source);
    console.log(source.includes(1) ? "true" : "false"); console.log(String(source.indexOf(1)));
    console.log(String(source.slice(0, 1)[0])); console.log(String(source.slice(2).length));
    console.log(source.includes(2, 2) ? "true" : "false"); console.log(String(source.indexOf(2, 2)));
  }`, true, 'true\n0\n1\n0\nfalse\n-1\n', {
    declaration: 'export function corrupt(source: number[]): void;',
    runtime: 'exports.corrupt = source => { source[1] = "bad"; };',
  });
});

test('readonly widening preserves the declared number storage checks rather than retagging unknown', t => {
  parity(t, `import * as host from "host"; export function main(): void {
    let source = [1, 2]; let view: readonly unknown[] = source; host.corrupt(source);
    try { view.slice(); } catch (error) { console.log("slice"); }
    try { view.concat(view); } catch (error) { console.log("concat"); }
    try { view.includes("bad"); } catch (error) { console.log("includes"); }
    try { view.indexOf("bad"); } catch (error) { console.log("indexOf"); }
    console.log(String(source.length));
  }`, true, 'slice\nconcat\nincludes\nindexOf\n2\n', {
    declaration: 'export function corrupt(source: number[]): void;',
    runtime: 'exports.corrupt = source => { source[1] = "bad"; };',
  });
});

test('canonical host getter effects keep slice snapshot length and self-concat per-source length capture', t => {
  parity(t, `import * as host from "host"; export function main(): void {
    let source = host.source(0); host.source(1); let joined = source.concat(source);
    console.log(String(joined.length)); console.log(String(joined[4]));
    source = host.source(0); host.source(1); let copy = source.slice(); console.log(String(copy.length));
    console.log(String(source.length)); console.log(String(copy[1]));
  }`, true, '5\n3\n2\n3\n2\n', {
    declaration: 'export function source(mode: number): number[];',
    runtime: 'let source; exports.source = mode => { if (mode === 0) { source = [1, 2]; return source; } Object.defineProperty(source, "0", {configurable: true, enumerable: true, get() { if (source.length === 2) source.push(3); return 1; }}); return []; };',
  });
});

test('empty copy/search defaults preserve mutable result arrays', t => {
  parity(t, `export function main(): void {
    let source: readonly number[] = []; let copy = source.slice(); let joined = source.concat(source);
    copy.push(3); joined.push(4); console.log(String(source.length)); console.log(String(copy[0]));
    console.log(String(joined[0])); console.log(source.includes(3) ? "true" : "false");
    console.log(String(source.indexOf(3)));
  }`, true, '0\n3\n4\nfalse\n-1\n');
});

test('copy/search checker publishes canonical operation IDs and leaves ordinary function fields unselected', () => {
  require('./host-loader.cjs');
  const {Lexer} = require('./src/lexer/lexer.ets');
  const {Parser} = require('./src/parser/parser.ets');
  const {NameResolver} = require('./src/checker/name-resolver.ets');
  const {TypeChecker} = require('./src/checker/type-checker.ets');
  const text = `class Box { slice: () => number; }
    export function main(): void { let source: readonly number[] = [1];
      source.slice(); source.concat(source); source.includes(1); source.indexOf(1);
      let box: Box = {slice: (): number => 3}; box.slice(); }`;
  const lexed = new Lexer(text, 'main.deal', false, true).tokenize();
  const parsed = new Parser(lexed.tokens, 'main.deal', lexed.directiveEvents, true).parse();
  const resolver = new NameResolver('main.deal', null, null, null);
  const scope = resolver.resolve(parsed.program);
  const checks = TypeChecker.check('main.deal', scope, resolver, parsed.program);
  assert.deepEqual(lexed.diagnostics, []); assert.deepEqual(parsed.diagnostics, []); assert.deepEqual(checks.diagnostics, []);
  assert.deepEqual([...checks.selections.intrinsics.values()].map(operation => operation.id), [
    'Array.prototype.slice', 'Array.prototype.concat', 'Array.prototype.includes', 'Array.prototype.indexOf',
  ]);
});

test('binary64 bounds and SameValueZero versus strict numeric search', t => {
  parity(t, `export function main(): void {
    let source: readonly number[] = [0, 1, 2, 3]; let nan: number = 0 / 0; let inf: number = 1 / 0;
    console.log(String(source.slice(-2.9, inf).length)); console.log(String(source.slice(-inf, -1.9).length));
    console.log(String(source.slice(nan, 2.9).length)); console.log(String(source.slice(3, 1).length));
    console.log(String(source.slice(-0, inf).length)); console.log(String(source.slice(inf).length));
    let values: number[] = [nan, -0, inf];
    console.log(values.includes(nan) ? "true" : "false"); console.log(String(values.indexOf(nan)));
    console.log(values.includes(0) ? "true" : "false"); console.log(String(values.indexOf(0)));
    console.log(values.includes(inf, -1.9) ? "true" : "false"); console.log(String(values.indexOf(inf, nan)));
    console.log(values.includes(nan, inf) ? "true" : "false"); console.log(String(values.indexOf(nan, -inf)));
  }`, true, '2\n3\n2\n0\n4\n0\ntrue\n-1\ntrue\n1\ntrue\n2\nfalse\n-1\n');
});
