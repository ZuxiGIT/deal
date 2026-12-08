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
function parity(t, source, accepted, stdout, imports = {}, externals = {}, runtimeFiles = {}) {
  const directory = fs.mkdtempSync('/tmp/opencode/deal-array-from-');
  t.after(() => fs.rmSync(directory, {recursive: true, force: true}));
  for (const [file, text] of Object.entries({'main.deal': source, ...imports})) {
    const target = path.join(directory, 'src', file);
    fs.mkdirSync(path.dirname(target), {recursive: true}); fs.writeFileSync(target, text);
  }
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'], externals,
  }));
  const output = path.join(directory, 'out'), diagnostics = path.join(directory, 'diagnostics.json');
  const args = ['compile', path.join(directory, 'src/main.deal'), '--backend', 'js', '--output', output,
    '--diagnostics-json', diagnostics];
  const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
  assert.equal(jvm.status, accepted ? 0 : 1, 'frozen acceptance: ' + jvm.stderr);
  const expectedDiagnostics = fs.readFileSync(diagnostics), expectedArtifacts = snapshot(output);
  function installRuntime() {
    for (const [file, text] of Object.entries(runtimeFiles)) {
      const target = path.join(output, file);
      assert.ok(!fs.existsSync(target), 'fixture must not replace emitted artifacts');
      fs.mkdirSync(path.dirname(target), {recursive: true}); fs.writeFileSync(target, text);
    }
  }
  if (accepted) installRuntime();
  const runtime = accepted ? invoke(process.execPath, [path.join(output, 'main.js')]) : null;
  if (runtime) {
    const expected = typeof stdout === 'string' ? {status: 0, stdout} : stdout;
    assert.equal(runtime.status, expected.status, runtime.stderr);
    assert.equal(runtime.stdout, expected.stdout, 'explicit live traversal semantics');
    if (expected.code) assert.ok(runtime.stderr.startsWith('DEAL_ERROR_CODE: ' + expected.code + ' '), runtime.stderr);
  }
  fs.rmSync(output, {recursive: true, force: true}); fs.rmSync(diagnostics);
  const actual = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
  assert.equal(actual.status, jvm.status, actual.stderr);
  assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics, 'exact diagnostic bytes and metadata');
  assert.deepEqual(snapshot(output), expectedArtifacts, 'all JS, source-map and runtime artifact bytes');
  if (runtime) { installRuntime(); assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), runtime); }
}
test('Array.from checker selection and two-argument contextual signature match frozen facts', t => {
  require('./host-loader.cjs');
  const { Lexer } = require('./src/lexer/lexer.ets');
  const { Parser } = require('./src/parser/parser.ets');
  const { NameResolver } = require('./src/checker/name-resolver.ets');
  const { TypeChecker } = require('./src/checker/type-checker.ets');
  const { TypeFunc } = require('./src/types/types.ets');
  const { IntrinsicOperation } = require('./src/checker/intrinsic-operation.ets');
  const work = fs.mkdtempSync('/tmp/opencode/deal-array-from-selections-');
  t.after(() => fs.rmSync(work, {recursive: true, force: true}));
  const output = path.join(work, 'classes'), empty = path.join(work, 'empty');
  fs.mkdirSync(output); fs.mkdirSync(empty);
  const compiled = invoke('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', classes,
    '-d', output, path.join(__dirname, 'test-tools/CheckedSelectionsOracle.java')]);
  assert.equal(compiled.status, 0, compiled.stderr);
  const source = `export function main(): void { let xs: readonly number[] = [1];
    let copy = Array.from(xs, (value, index): string => String(value + index)); Array.isArray(copy); }`;
  const expected = invoke('java', ['-cp', output + path.delimiter + classes,
    'deal.arkts.test.CheckedSelectionsOracle', 'main.deal', source]);
  assert.equal(expected.status, 0, expected.stderr);
  const lexed = new Lexer(source, 'main.deal', false, true).tokenize();
  const parsed = new Parser(lexed.tokens, 'main.deal', lexed.directiveEvents, true).parse();
  assert.deepEqual(lexed.diagnostics, []); assert.deepEqual(parsed.diagnostics, []);
  const resolver = new NameResolver('main.deal', null, null, null), table = resolver.resolve(parsed.program);
  const checked = TypeChecker.check('main.deal', table, resolver, parsed.program);
  assert.deepEqual(checked.diagnostics, []);
  const actual = [...checked.selections.intrinsics].map(([node, op]) =>
    `intrinsics|CallExpr@main.deal:${node.span.startScalarOffset}:${node.span.endScalarOffset}|${op.id}`).sort();
  assert.deepEqual(actual, expected.stdout.split('\n').filter(line => line.startsWith('intrinsics|')));
  const call = [...checked.selections.intrinsics].find(([, operation]) => operation === IntrinsicOperation.ARRAY_FROM)[0];
  const signature = checked.typeMap.get(call.callee);
  assert.ok(signature instanceof TypeFunc);
  assert.equal(signature.paramTypes.length, 2);
  assert.equal(signature.paramTypes[0].readonly, true);
  assert.equal(signature.paramTypes[1].paramTypes.length, 2);
});
test('Array.from canonical live FOR_EACH payload admission rejects malformed contracts', t => {
  require('./host-loader.cjs');
  const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
  const { compileProjectJson } = require('./src/project/compile.ets');
  const { projectInput } = require('./host-run.cjs');
  const { validateForEachContracts } = require('./src/semantic/ir/semantic-op.ets');
  const { IterationMode, FailurePolicyId } = require('./src/semantic/ir/ir-enums.ets');
  const { DescNumber } = require('./src/semantic/ir/runtime-descriptor.ets');
  const { ValueId } = require('./src/semantic/ir/ids.ets');
  const directory = fs.mkdtempSync('/tmp/opencode/deal-array-from-contract-');
  t.after(() => fs.rmSync(directory, {recursive: true, force: true}));
  const entry = path.join(directory, 'src/main.deal'); fs.mkdirSync(path.dirname(entry));
  fs.writeFileSync(entry, `export function main(): void {
    let source: readonly number[] = [1]; Array.from(source, (value): string => String(value)); }`);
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
  const loop = unit.ops.find(op => op.kind.name === 'FOR_EACH');
  const validate = () => validateForEachContracts(unit.ops, bodies, 'main', 'canonicalArkTSv16', 'deal.semantic-ir/2');
  assert.equal(validate(), null);
  assert.equal(loop.payload.mode, IterationMode.ARRAY_VALUES);
  assert.equal(unit.ops.filter(op => op.kind.name === 'LOOP').length, 0, 'not a captured-length map loop');
  assert.equal(unit.ops.filter(op => ['EXPORT_READ', 'STDLIB_CALL'].includes(op.kind.name)).length, 0);
  const producer = unit.ops.find(op => op.result?.id === loop.payload.iterable.id);
  assert.equal(producer.resultType.canonicalSpecText(), 'readonly[number]');
  const call = unit.ops.find(op => op.kind.name === 'CALL');
  assert.equal(call.payload.signature.paramTypes.length, 2);
  function reject(object, property, value) {
    const saved = object[property]; object[property] = value;
    try { assert.equal(validate().code, 'E6005', property); } finally { object[property] = saved; }
  }
  reject(loop.payload, 'mode', IterationMode.STRING_SCALARS);
  reject(loop.payload, 'iterable', new ValueId(999999));
  reject(loop, 'failurePolicy', FailurePolicyId.NO_DEAL_FAILURE);
  reject(loop, 'resultType', DescNumber.INSTANCE);
  reject(loop, 'result', new ValueId(999998));
  reject(loop, 'operands', [loop.payload.iterable]);
  reject(loop, 'operandTypes', [producer.resultType]);
  const bodyOps = bodies.blockOps.get(loop.payload.body);
  bodies.blockOps.delete(loop.payload.body);
  try { assert.equal(validate().code, 'E6005'); } finally { bodies.blockOps.set(loop.payload.body, bodyOps); }
  const block = bodies.opBlocks.get(producer.opId);
  bodies.opBlocks.set(producer.opId, loop.payload.body);
  try { assert.equal(validate().code, 'E6005'); } finally { bodies.opBlocks.set(producer.opId, block); }
  assert.equal(validate(), null);
});
test('Array.from integration readonly Records coalescing split case and search retain exact contracts', t => {
  parity(t, `export function main(): void {
    let input: Record<string, string>[] | null = null;
    let rows: readonly Record<string, string>[] = input ?? [{name: "Alpha,BETA"}, {name: "Gamma"}];
    let names = Array.from(rows, (row, index): string => {
      let text = row.name ?? "missing";
      return text.split(",").map((word): string => word.toLowerCase().substring(0x0, Math.min(0x2, word.length))).join(";");
    });
    names.push("last"); console.log(names.join("|"));
    console.log(String(names.findIndex((text): boolean => text.toUpperCase().indexOf("BE", Math.floor(0.5)) >= 0)));
  }`, true, 'al;be|ga|last\n0\n');
});
test('Array.from integration delayed readonly initialization preserves loop captures and mapper identity', t => {
  parity(t, `import * as support from "./support";
    function read(input: string | null): string {
      let words: readonly string[]; if (input === null) support.reject(); else words = input.split(",");
      let callbacks: (() => string)[] = [];
      for (let index = 0x0; index < Math.min(words.length, 0x2); index += 1)
        callbacks.push((): string => words[index].toUpperCase());
      return Array.from(callbacks, (callback, index): string => callback().slice(index)).join(";");
    } export function main(): void { console.log(read("Alpha,Beta")); }
  `, true, 'ALPHA;ETA\n', {'support.deal': 'export function reject(): never { throw {name: "STOP", message: "missing"}; }'});
});
test('Array.from integration live growth stays distinct from map captured length with search callbacks', t => {
  parity(t, `export function main(): void {
    let source = ["Alpha", "Beta"];
    let copy = Array.from(source, (word, index): string => {
      if (index === 0x0) { source[0x1] = "Gamma"; source.push("Delta"); }
      return word.toLowerCase();
    });
    let snapshot = ["Alpha", "Beta"];
    let mapped = snapshot.map((word, index): string => {
      if (index === 0x0) { snapshot[0x1] = "Gamma"; snapshot.push("Delta"); }
      return word.toLowerCase();
    });
    console.log(copy.join(";")); console.log(mapped.join(";"));
    console.log(String(copy.findIndex((word): boolean => word.lastIndexOf("a", Math.max(0x4, 0x0)) >= 0x4)));
  }`, true, 'alpha;gamma;delta\nalpha;gamma\n0\n');
});
test('Array.from integration bounded live shrink preserves emitted host boundary and callback order', t => {
  parity(t, `import * as host from "host";
    export function main(): void { let words = "Alpha,Beta,Gamma".split(","); let trace = "";
      let copy = Array.from(words, (word, index): string => {
        trace += String(index); if (index === 0x0) host.shrink(words); return word.toUpperCase();
      }); console.log(copy.join(";")); console.log(trace);
    }`, true, 'ALPHA\n0\n', {'host.d.deal': 'export function shrink(words: string[]): void;'},
    {host: {declaration: 'src/host.d.deal'}}, {'host.js': 'exports.shrink = words => { words.length = 1; };'});
});
test('Array.from integration explicit data mapper can terminate via imported never without swallowing failure', t => {
  parity(t, `import * as support from "./support";
    export function main(): void { let words: readonly string[] = "Alpha,Beta,Gamma".split(",");
      try { Array.from(words, (word): string => {
        console.log(word.toLowerCase()); if (word.indexOf("B", 0x0) === 0x0) support.reject(); return word;
      }); } catch (failure) { console.log("caught"); }
    }`, true, 'alpha\nbeta\ncaught\n', {'support.deal': 'export function reject(): never { throw {name: "STOP", message: "missing"}; }'});
});
test('Array.from integration cannot grant mutable nested element authority through readonly source', t => {
  parity(t, `export function main(): void {
    let input: (readonly string[])[] | null = null;
    let source: readonly (readonly string[])[] = input ?? ["Alpha,Beta".split(",")];
    Array.from(source, (words): string => { words[0x0] = words[0x0].toLowerCase(); return words.join(";"); });
  }`, false);
});

for (const arity of [0, 1, 2]) {
  test('Array.from accepts mapper arity ' + arity + ' via canonical adaptation', t => {
    const params = ['value', 'index'].slice(0, arity).join(', ');
    const result = arity === 0 ? '7' : arity === 1 ? 'value * 2' : 'value + index';
    parity(t, `export function main(): void {
      let source: readonly number[] = [2, 3];
      let copy = Array.from(source, (${params}): number => ${result});
      copy[0] += 1; copy.push(9); console.log(copy.map((n): string => String(n)).join(";"));
      console.log(String(source[0])); if (Array.isArray(copy)) { console.log("array"); }
    }`, true, (arity === 0 ? '8;7;9' : arity === 1 ? '5;6;9' : '3;4;9') + '\n2\narray\n');
  });
}
test('Array.from sees captured growth, live replacement and captured mapper binding', t => {
  parity(t, `export function main(): void {
    let source = [1, 2]; let seen = "";
    let mapper: (value: number, index: number) => number = (value, index): number => {
      seen += String(index); mapper = (): number => 99;
      if (index === 0) { source[1] = 8; source.push(7); } return value;
    };
    let copy = Array.from(source, mapper);
    console.log(seen); console.log(copy.map((n): string => String(n)).join(";"));
    console.log(String(mapper(0, 0)));
  }`, true, '012\n1;8;7\n99\n');
});
test('Array.from evaluates source once before callback factory and traverses factory effects', t => {
  parity(t, `function source(xs: number[]): number[] { console.log("source"); return xs; }
    function mapper(xs: number[]): (n: number) => number {
      console.log("mapper"); xs.push(5); return (n): number => n;
    }
    export function main(): void {
      let xs = [1]; let copy = Array.from(source(xs), mapper(xs));
      console.log(String(copy.length)); console.log(String(copy[1]));
    }`, true, 'source\nmapper\n2\n5\n');
});
for (const [label, body, effect, stdout] of [
  ['growth', 'if (index === 0) { host.change(source); }', 'xs.push(3);', '0\n1\n2\n3\n'],
  ['shrink', 'host.change(source);', 'xs.length = 1;', '0\n1\n'],
  ['hole', 'host.change(source);', 'delete xs[1];', '0\n1\n2\n'],
]) {
  test('Array.from uses live host ' + label + ' instead of captured map length', t => {
    parity(t, `import * as host from "host";
      export function main(): void { let source = [1, 2];
        let copy = Array.from(source, (value, index): number => { console.log(String(index)); ${body} return value; });
        console.log(String(copy.length));
      }`, true, stdout, {'host.d.deal': 'export function change(xs: number[]): void;'},
      {host: {declaration: 'src/host.d.deal'}}, {'host.js': `exports.change = xs => { ${effect} };`});
  });
}
test('Array.from preserves callback parameter checks on live invalid host replacement', t => {
  parity(t, `import * as host from "host";
    export function main(): void { let xs = [1, 2];
      Array.from(xs, (value, index): number => { console.log(String(index));
        if (index === 0) { host.change(xs); } return value; });
    }`, true, {status: 1, stdout: '0\n', code: 'E8001'},
    {'host.d.deal': 'export function change(xs: number[]): void;'},
    {host: {declaration: 'src/host.d.deal'}}, {'host.js': 'exports.change = xs => { xs[1] = "bad"; };'});
});
test('Array.from checks source producer failure before evaluating mapper factory', t => {
  parity(t, `import * as host from "host";
    function mapper(): (value: number) => number { console.log("unexpected"); return (value): number => value; }
    export function main(): void { Array.from(host.values(), mapper()); }`,
    true, {status: 1, stdout: '', code: 'E8010'},
    {'host.d.deal': 'export function values(): number[];'}, {host: {declaration: 'src/host.d.deal'}},
    {'host.js': 'exports.values = () => ["bad"];'});
});
test('Array.from stops at the first preexisting hole and treats present undefined as data', t => {
  parity(t, `import * as host from "host";
    export function main(): void {
      let xs = host.values(); let copy = Array.from(xs, (value, index): string => String(index));
      console.log(copy.join(";")); console.log(String(copy.length));
    }`, true, '0\n1\n', {'host.d.deal': 'export function values(): (number | undefined)[];'},
    {host: {declaration: 'src/host.d.deal'}}, {'host.js': 'exports.values = () => { const xs = [undefined, 2, 3]; delete xs[1]; return xs; };'});
});
test('Array.from propagates callback exceptions and stops traversal', t => {
  parity(t, `export function main(): void { let seen = "";
    try { Array.from([1, 2], (value): number => { seen += String(value); throw {name: "STOP", message: "from"}; }); }
    catch (failure) { let error: Error = failure as Error; console.log(error.message); } console.log(seen);
  }`, true, 'from\n1\n');
});
test('Array.from preserves imported never-provider effects inside an explicit data mapper', t => {
  parity(t, `import * as p from "./provider";
    function mapper(value: number, index: number): number {
      console.log(String(index)); if (value === 2) { p.cease("provider"); } return value + 1;
    }
    export function main(): void {
      try { Array.from([1, 2, 3], mapper); } catch (failure) { console.log("caught"); }
    }`, true, '0\n1\nprovider\ncaught\n', {'provider.deal': `export function cease(message: string): never {
      console.log(message); throw {name: "STOP", message: message}; }`});
});
test('Array.from preserves uncaught callback failure bytes', t => {
  parity(t, `export function main(): void { Array.from([1, 2], (value): number => {
    console.log(String(value)); throw {name: "STOP", message: "from"}; }); }`, true, {status: 1, stdout: '1\n'});
});
test('Array.from preserves declared readonly nested-element callback authority', t => {
  parity(t, `export function main(): void {
    let xs: readonly (readonly number[])[] = [[1], [2]];
    let copy = Array.from(xs, (value, index): readonly number[] => value); copy.push([3]);
    console.log(String(copy[1][0])); console.log(String(copy.length));
  }`, true, '2\n3\n');
});
const rejected = {
  'zero call arguments': 'Array.from();',
  'one call argument': 'Array.from(source);',
  'three call arguments': 'Array.from(source, (value): number => value, 1);',
  'three callback parameters': 'Array.from(source, (value: number, index: number, all: readonly number[]): number => value);',
  'wrong element annotation': 'Array.from(source, (value: string): number => 1);',
  'wrong index annotation': 'Array.from(source, (value: number, index: string): number => value);',
  'nonfunction mapper': 'Array.from(source, 1);',
  'void mapper': 'Array.from(source, (value): void => {});',
  'never mapper': 'Array.from(source, (value): never => { throw {name: "STOP", message: "from"}; });',
  'async mapper': 'Array.from(source, async (value): number => value);',
  'implicit mapper result with result context': 'let copy: number[] = Array.from(source, (value) => value);',
  'string source': 'Array.from("abc", (value: string): string => value);',
  'record source': 'Array.from({length: 1}, (value: number): number => value);',
  'null source': 'Array.from(null, (value: number): number => value);',
  'extraction': 'let mapper = Array.from;',
  'parenthesized extraction': 'let mapper = (Array.from);',
  'indirect namespace': 'let array = Array; array.from(source, (value: number): number => value);',
};
for (const [label, body] of Object.entries(rejected)) {
  test('Array.from rejects ' + label + ' with frozen diagnostics', t => {
    parity(t, `export function main(): void { let source: readonly number[] = [1]; ${body} }`, false);
  });
}
test('Array.from rejects an un-narrowed unknown source parameter', t => {
  parity(t, 'function copy(xs: unknown): void { Array.from(xs, (value: number): number => value); } export function main(): void {}', false);
});
test('Array.from accepts an array-narrowed unknown binding', t => {
  parity(t, `export function main(): void { let xs: unknown = [3];
    let copy = Array.from(xs, (value): number => value); console.log(String(copy[0])); }`, true, '3\n');
});
for (const body of [
  'Array.from(source, (value: number[]): number => value[0]);',
  'Array.from(source, (value: readonly unknown[]): number => 1);',
  'Array.from(source, (value): number => { value[0] = 2; return 1; });',
]) test('Array.from rejects readonly element mutability/invariance ' + body, t => {
  parity(t, `export function main(): void { let source: readonly (readonly number[])[] = [[1]]; ${body} }`, false);
});
for (const form of ['local-function', 'imported-function', 'function-value', 'function-field', 'external-function']) {
  for (const result of ['void', 'never']) test('Array.from rejects ' + result + ' mapper via ' + form, t => {
    const body = result === 'never' ? 'throw {name: "STOP", message: "from"};' : '';
    const imports = form === 'imported-function' ? {'mapper.deal': `export function mapper(value: number): ${result} { ${body} }`}
      : form === 'external-function' ? {'mapper.d.deal': `export function mapper(value: number): ${result};`} : {};
    const header = form === 'imported-function' ? 'import * as mapper from "./mapper";'
      : form === 'external-function' ? 'import * as mapper from "mapper";'
      : form === 'local-function' ? `function mapper(value: number): ${result} { ${body} }`
      : form === 'function-field' ? `class Box { mapper: (value: number) => ${result}; }` : '';
    const argument = ['imported-function', 'external-function'].includes(form) ? 'mapper.mapper'
      : form === 'function-field' ? 'box.mapper' : 'mapper';
    const setup = form === 'function-value' ? `let mapper: (value: number) => ${result} = (value): ${result} => { ${body} };`
      : form === 'function-field' ? `let box: Box = {mapper: (value): ${result} => { ${body} }};` : '';
    parity(t, `${header} export function main(): void { ${setup} Array.from([1], ${argument}); }`, false,
      undefined, imports, form === 'external-function' ? {mapper: {declaration: 'src/mapper.d.deal'}} : {});
  });
}
for (const [label, source, imports] of [
  ['local namespace', 'function f(): void { let Array = 1; Array.from([1], (value): number => value); }', {}],
  ['parameter namespace', 'function f(Array: unknown): void { Array.from([1], (value): number => value); }', {}],
  ['imported namespace', 'import * as Array from "./ops"; function f(): void { Array.from([1], (value): number => value); }',
    {'ops.deal': 'export function from(xs: readonly number[], mapper: (value: number) => number): number[] { return []; }'}],
]) test('Array.from rejects reserved ' + label, t => parity(t, source + ' export function main(): void {}', false, undefined, imports));
test('same-spelled methods and ordinary imported from retain identity', t => {
  parity(t, `import * as ops from "./ops"; class Box { from: (n: number) => number; }
    export function main(): void { let box: Box = {from: (n): number => n + 1};
      console.log(String(box.from(2))); console.log(String(ops.from(2))); }
  `, true, '3\n4\n', {'ops.deal': 'export function from(n: number): number { return n + 2; }'});
});
