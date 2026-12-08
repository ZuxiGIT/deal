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
  const directory = fs.mkdtempSync('/tmp/opencode/deal-array-method-family-');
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
    const expected = typeof stdout === 'string' ? {status: 0, stdout} : stdout;
    assert.equal(runtime.status, expected.status, runtime.stderr);
    assert.equal(runtime.stdout, expected.stdout, 'explicit callback semantics');
    if (expected.code) assert.ok(runtime.stderr.startsWith('DEAL_ERROR_CODE: ' + expected.code + ' '), runtime.stderr);
  }
  fs.rmSync(output, { recursive: true, force: true });
  fs.rmSync(diagnostics);
  const actual = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
  assert.equal(actual.status, jvm.status, actual.stderr);
  assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics, 'exact diagnostic bytes and metadata');
  assert.deepEqual(snapshot(output), expectedArtifacts, 'all emitted artifact, source-map and runtime bytes');
  if (runtime) {
    installRuntime();
    assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), runtime);
  }
}

test('array callback IR payloads tie operands, descriptors and presence results before publication', t => {
  require('./host-loader.cjs');
  const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
  const { compileProjectJson } = require('./src/project/compile.ets');
  const { projectInput } = require('./host-run.cjs');
  const { validateArrayJoinContracts } = require('./src/semantic/ir/semantic-op.ets');
  const { DescString } = require('./src/semantic/ir/runtime-descriptor.ets');
  const directory = fs.mkdtempSync('/tmp/opencode/deal-array-contract-');
  t.after(() => fs.rmSync(directory, {recursive: true, force: true}));
  fs.mkdirSync(path.join(directory, 'src'));
  const entry = path.join(directory, 'src/main.deal');
  fs.writeFileSync(entry, `export function main(): void {
    let source: readonly number[] = [1]; source.map((value): string => String(value));
    source.some((value): boolean => true); source.every((value): boolean => false);
    source.findIndex((value): boolean => true);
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
  assert.equal(reads.filter(op => op.kind.name === 'ARRAY_HAS').length, 2);
  assert.equal(reads.filter(op => op.kind.name === 'ARRAY_ELEMENT_GET').length, 4);
  for (const op of reads) {
    const index = ops.indexOf(op);
    const receiver = ops.slice(0, index).findLast(candidate => candidate.result?.id === op.payload.arrayValue.id);
    assert.equal(receiver.resultType.canonicalSpecText(), 'readonly[number]');
    assert.equal(op.operandTypes[0].canonicalSpecText(), 'readonly[number]');
    assert.equal(op.failurePolicy.name, op.kind.name === 'ARRAY_HAS' ? 'NO_DEAL_FAILURE' : 'ARRAY_PRESENT_ELEMENT');
    assert.equal(validateArrayJoinContracts(ops, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2'), null);
    const saved = op.resultType;
    op.resultType = DescString.INSTANCE;
    try {
      const failure = validateArrayJoinContracts(ops, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2');
      assert.equal(failure.code, 'E6005');
    } finally { op.resultType = saved; }
  }
});
test('map preserves explicit result, shorter arity, fresh mutable output and readonly receiver parameter', t => {
  parity(t, `export function main(): void {
    let source: number[] = [2, 3]; let view: readonly number[] = source;
    let mapped: string[] = view.map((value, index, all): string => String(value + index + all.length));
    mapped[0] += "!"; mapped.push("last");
    let short = source.map((value: number): number => value * 2);
    console.log(mapped.join(";")); console.log(String(short[1])); console.log(String(source[0]));
  }`, true, '4!;6;last\n6\n2\n');
});
test('captured callback binding is fixed before traversal and length is captured while values stay live', t => {
  parity(t, `export function main(): void {
    let source: number[] = [1, 2]; let seen = "";
    let mapper: (value: number, index: number, all: number[]) => number =
      (value, index, all): number => {
        seen += String(index); mapper = (): number => 99;
        if (index === 0) { all[1] = 8; all.push(7); } return value;
      };
    let result = source.map(mapper);
    console.log(seen); console.log(String(result.length)); console.log(String(result[1]));
    console.log(String(source.length)); console.log(String(mapper(0, 0, source)));
  }`, true, '01\n2\n8\n3\n99\n');
});
test('all callback families propagate the original callback exception and stop traversal', t => {
  parity(t, `export function main(): void {
    let source: number[] = [1, 2, 3]; let seen = "";
    try { source.map((value): number => { seen += String(value); throw {name: "STOP", message: "map"}; }); }
    catch (failure) { let error: Error = failure as Error; console.log(error.message); } console.log(seen); seen = "";
    try { source.some((value): boolean => { seen += String(value); throw {name: "STOP", message: "some"}; }); }
    catch (failure) { let error: Error = failure as Error; console.log(error.message); } console.log(seen); seen = "";
    try { source.every((value): boolean => { seen += String(value); throw {name: "STOP", message: "every"}; }); }
    catch (failure) { let error: Error = failure as Error; console.log(error.message); } console.log(seen); seen = "";
    try { source.findIndex((value): boolean => { seen += String(value); throw {name: "STOP", message: "findIndex"}; }); }
    catch (failure) { let error: Error = failure as Error; console.log(error.message); } console.log(seen);
  }`, true, 'map\n1\nsome\n1\nevery\n1\nfindIndex\n1\n');
});
test('receiver evaluates before callback factory and length snapshot follows factory effects', t => {
  parity(t, `function receiver(source: number[]): number[] { console.log("receiver"); return source; }
  function mapper(source: number[]): (value: number) => number {
    console.log("mapper"); source.push(5); return (value): number => value;
  }
  export function main(): void {
    let source = [1]; let result = receiver(source).map(mapper(source));
    console.log(String(result.length)); console.log(String(result[1]));
  }`, true, 'receiver\nmapper\n2\n5\n');
});
for (const method of ['map', 'findIndex']) {
  test(`${method} emits exact uncaught E8002 runtime diagnostic on missing tail`, t => {
    parity(t, `import * as host from "host";
    export function main(): void {
      let source = [1, 2]; source.${method}((value, index, all): ${method === 'map' ? 'number' : 'boolean'} => {
        console.log(String(index)); host.shrink(all); return ${method === 'map' ? 'value' : 'false'};
      });
    }`, true, {status: 1, stdout: '0\n', code: 'E8002'}, {
      'host.d.deal': 'export function shrink(source: number[]): void;',
    }, {host: {declaration: 'src/host.d.deal'}}, {'host.js': 'exports.shrink = source => { source.length = 1; };'});
  });
}
for (const method of ['map', 'some', 'every', 'findIndex']) {
  const result = method === 'map' ? 'number' : 'boolean';
  test(`${method} emitted runtime preserves uncaught original callback failure`, t => {
    parity(t, `export function main(): void {
      let source = [1, 2]; source.${method}((value): ${result} => {
        console.log(String(value)); throw {name: "STOP", message: "callback"};
      });
    }`, true, {status: 1, stdout: '1\n'});
  });
  const value = method === 'map' ? 'value' : 'true';
  const rejects = {
    'missing argument': `source.${method}();`,
    'extra argument': `source.${method}((value): ${result} => ${value}, 1);`,
    'direct only': `let extracted = source.${method};`,
    'wrong element annotation': `source.${method}((value: string): ${result} => ${method === 'map' ? '1' : 'true'});`,
    'invariant readonly element widening': `source.${method}((value: number, index: number, all: readonly unknown[]): ${result} => ${value});`,
    ...(method === 'map' ? {} : {
      'nonboolean predicate': `source.${method}((value): number => value);`,
      'async predicate': `source.${method}(async function(value): Promise<boolean> { return true; });`,
    }),
    'mutable callback array on readonly receiver': `source.${method}((value: number, index: number, all: number[]): ${result} => ${value});`,
    'readonly receiver param cannot write': `source.${method}((value, index, all): ${result} => { all[0] = 4; return ${value}; });`,
    'excess callback arity': `source.${method}((value: number, index: number, all: readonly number[], extra: number): ${result} => ${value});`,
  };
  for (const [label, body] of Object.entries(rejects)) {
    test(`${method} rejects ${label} with exact frozen diagnostics`, t => {
      parity(t, `function f(source: readonly number[]): void { ${body} } export function main(): void {}`, false);
    });
  }
}
for (const [label, expression] of Object.entries({
  'nonfunction mapper': '1',
  'void mapper': '(value): void => {}',
  'async mapper': 'async (value): number => value',
  'implicit result mapper': '(value) => value',
})) {
  test(`map rejects ${label} without enclosing result inference`, t => {
    parity(t, `function f(source: number[]): void { let result: number[] = source.map(${expression}); }
      export function main(): void {}`, false);
  });
}
for (const result of ['void', 'never']) {
  const body = result === 'never' ? 'throw {name: "STOP", message: "mapper"};' : '';
  for (const form of ['local-function', 'imported-function', 'function-value', 'function-field']) {
    test(`map rejects result-only ${result} mapper through ${form} with frozen diagnostics`, t => {
      const imports = form === 'imported-function'
        ? {'mapper.deal': `export function mapper(value: number): ${result} { ${body} }`} : {};
      const header = form === 'imported-function' ? 'import * as mapper from "./mapper";'
        : form === 'local-function' ? `function mapper(value: number): ${result} { ${body} }`
        : form === 'function-field' ? `class Box { mapper: (value: number) => ${result}; }` : '';
      const argument = form === 'imported-function' ? 'mapper.mapper'
        : form === 'function-field' ? 'box.mapper' : 'mapper';
      const setup = form === 'function-value' ? `let mapper: (value: number) => ${result} = (value): ${result} => { ${body} };`
        : form === 'function-field' ? `let box: Box = {mapper: (value): ${result} => { ${body} }};` : '';
      parity(t, `${header} export function main(): void {
        let source: readonly number[] = [1]; ${setup} source.map(${argument});
      }`, false, undefined, imports);
    });
  }
}

test('never host boundary rejects normal completion and preserves a throwing host through catch', t => {
  parity(t, `import * as host from "host/api";
    function read(): number { host.reject(0x2); }
    export function main(): void { try { read(); }
      catch (failure) { let error = failure as Error; console.log(error.name); } }
  `, true, 'host:2\nE8001\n', {'host.d.deal': 'export function reject(value: number): never;'},
    {'host/api': {declaration: 'src/host.d.deal'}},
    {'host/api.js': 'exports.reject = value => { console.log("host:" + value); return 42; };'});
});
test('never external callable layout invokes the original host field and preserves failure identity', t => {
  parity(t, `import * as host from "host/api";
    function read(box: host.Box): number { box.reject("stop"); }
    export function main(): void { try { read(host.box()); }
      catch (failure) { let error = failure as Error; console.log(error.message); } }
  `, true, 'host:stop\nError: original\n', {'host.d.deal': `export class Box { reject: (message: string) => never; }
    export function box(): Box;`}, {'host/api': {declaration: 'src/host.d.deal'}},
    {'host/api.js': 'exports.Box = {$kind:"class", $classname:"@$external/host/api/Box"}; exports.box = () => ({$kind:"class", $classname:"@$external/host/api/Box", reject: {$kind:"function", $sig:"(string)->never", $f: message => { console.log("host:" + message); throw new Error("original"); }}});'});
});

test('map result is explicit rather than inferred from the enclosing result contract', t => {
  parity(t, `function f(source: readonly number[]): void {
    let output: number[] = source.map((value): string => String(value));
  } export function main(): void {}`, false);
});
test('readonly view is shallow and nominal mapped elements preserve identity', t => {
  parity(t, `import * as left from "./left";
  export function main(): void {
    let row: left.Row = {value: 1}; let source: readonly left.Row[] = [row];
    let output: left.Row[] = source.map((value, index, all): left.Row => { value.value += 3; return all[index]; });
    output.push(row); console.log(String(row.value)); console.log(String(source.length)); console.log(String(output.length));
  }`, true, '4\n1\n2\n', {'left.deal': 'export class Row { value: number; }'});
});
test('same-spelled nominal providers cannot adapt callback elements across invariant arrays', t => {
  parity(t, `import * as left from "./left"; import * as right from "./right";
  function f(source: readonly left.Row[]): void {
    source.map((value: right.Row): right.Row => value);
  } export function main(): void {}`, false, undefined, {
    'left.deal': 'export class Row { value: number; }',
    'right.deal': 'export class Row { value: number; }',
  });
});
test('missing tail after live length shrink skips some/every but map/findIndex raise E8002', t => {
  parity(t, `import * as host from "host";
  export function main(): void {
    let source: number[] = [1, 2, 3]; let seen = "";
    try { source.map((value, index, all): number => { seen += String(index); host.hole(all); return value; }); }
    catch (error) { console.log("map-hole"); } console.log(seen); seen = ""; source = [1, 2, 3];
    try { source.findIndex((value, index, all): boolean => { seen += String(index); host.hole(all); return false; }); }
    catch (error) { console.log("index-hole"); } console.log(seen); seen = ""; source = [1, 2, 3];
    if (!source.some((value, index, all): boolean => { seen += String(index); host.hole(all); return false; })) { console.log(seen); }
    seen = ""; source = [1, 2, 3];
    if (source.every((value, index, all): boolean => { seen += String(index); host.hole(all); return true; })) { console.log(seen); }
  }`, true, 'map-hole\n0\nindex-hole\n0\n0\n0\n', {
    'host.d.deal': 'export function hole(source: number[]): void;',
  }, {host: {declaration: 'src/host.d.deal'}}, {'host.js': 'exports.hole = source => { source.length = 1; };'});
});
test('predicate family returns index or boolean with empty defaults and short circuits', t => {
  parity(t, `export function main(): void {
    let source: readonly number[] = [2, 3, 4]; let seen = "";
    if (source.some((value, index, all): boolean => { seen += String(index); return value === 3; })) { console.log("true"); }
    console.log(seen); seen = "";
    if (!source.every((value): boolean => { seen += String(value); return value < 3; })) { console.log("false"); }
    console.log(seen); seen = "";
    console.log(String(source.findIndex((value, index): boolean => { seen += String(index); return value === 4; })));
    console.log(seen); console.log(String(source.findIndex((value): boolean => false)));
    let empty: number[] = [];
    if (!empty.some((): boolean => true)) { console.log("false"); }
    if (empty.every((): boolean => false)) { console.log("true"); }
    console.log(String(empty.findIndex((): boolean => true))); console.log(String(empty.map((): string => "x").length));
  }`, true, 'true\n01\nfalse\n23\n2\n012\n-1\nfalse\ntrue\n-1\n0\n');
});
