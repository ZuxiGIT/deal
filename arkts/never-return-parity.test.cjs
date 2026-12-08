const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');

const root = path.resolve(__dirname, '..');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const classpath = frozenJvmClasses();
const provider = `export function cease(message: string): never {
  console.log(message);
  throw {name:"CEASE",message:message};
}`;
const cases = {
  'imported-arbitrary-name': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(value: string): number { if (value === "ok") { return 1; } p.cease("bad"); }
export function main(): void { try { console.log(String(domain("bad"))); } catch (e) { console.log("caught"); } }`,
  },
  'function-value-wrapper': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(stop: (message: string) => never): number { stop("indirect"); }
export function main(): void { try { domain(p.cease); } catch (e) { console.log("caught"); } }`,
  },
  'parenthesized-callee': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(): number { (p.cease)("wrapped"); }
export function main(): void { try { domain(); } catch (e) { console.log("caught"); } }`,
  },
  'local-function-value': {
    'main.deal': `function domain(): number {
  const halt: () => never = function(): never { throw {name:"HALT",message:"halt"}; };
  halt();
}
export function main(): void { try { domain(); } catch (e) { console.log("caught"); } }`,
  },
  'return-never': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(): number { return p.cease("return"); }
export function main(): void { try { domain(); } catch (e) { console.log("caught"); } }`,
  },
  'branch-completeness': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(flag: boolean): number { if (flag) { return 7; } else { p.cease("branch"); } }
export function main(): void { console.log(String(domain(true))); try { domain(false); } catch (e) { console.log("caught"); } }`,
  },
  'guard-narrowing': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
class Item { value: number; }
function domain(item: Item | null): number { if (item === null) { p.cease("missing"); } return item.value; }
export function main(): void { console.log(String(domain({value:3}))); try { domain(null); } catch (e) { console.log("caught"); } }`,
  },
  'try-catch-complete': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(): number { try { p.cease("try"); } catch (e) { console.log("catch"); return 8; } }
export function main(): void { console.log(String(domain())); }`,
  },
  'try-catch-later-return': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(): number { try { p.cease("try"); } catch (e) { console.log("catch"); } console.log("after"); return 8; }
export function main(): void { console.log(String(domain())); }`,
  },
  'field-function-value-never': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
class Halt { stop: (message: string) => never; }
function domain(wrapper: Halt): number { wrapper.stop("field"); }
export function main(): void { try { domain({stop:p.cease}); } catch (e) { console.log("caught"); } }`,
  },
  'catch-never': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(flag: boolean): number { try { if (flag) { return 9; } throw {name:"X",message:"x"}; } catch (e) { p.cease("catch"); } }
export function main(): void { console.log(String(domain(true))); try { domain(false); } catch (e) { console.log("caught"); } }`,
  },
  'unreachable-side-effects': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function argument(): string { console.log("argument"); return "call"; }
function domain(): number { p.cease(argument()); console.log("unreachable"); }
export function main(): void { try { domain(); } catch (e) { console.log("caught"); } }`,
  },
  'await-never': {
    'provider.deal': `export async function cease(): Promise<never> { throw {name:"ASYNC",message:"async"}; }`,
    'main.deal': `import * as p from "./provider";
export async function domain(): Promise<number> { await p.cease(); }
export function main(): void {}`,
  },
  'external-never-signature': {
    noRuntime: true,
    'host.d.deal': `export function terminate(message: string): never;`,
    'main.deal': `import * as host from "host/api";
export function domain(): number { host.terminate("host"); }
export function main(): void {}`,
  },
  'external-invalid-never-field': {
    reject: true,
    'host.d.deal': `export class Box { value: never; }`,
    'main.deal': `import * as host from "host/api";
export function main(): void {}`,
  },
  'external-function-value-never': {
    noRuntime: true,
    'host.d.deal': `export function terminate(message: string): never;`,
    'main.deal': `import * as host from "host/api";
function domain(stop: (message: string) => never): number { stop("host"); }
export function main(): void {}`,
  },
  'void-same-name': {
    reject: true,
    'provider.deal': `export function cease(message: string): void { throw {name:"VOID",message:message}; }`,
    'main.deal': `import * as p from "./provider";
function domain(): number { p.cease("void"); }
export function main(): void {}`,
  },
  'wrong-provider': {
    reject: true,
    'provider.deal': provider,
    'other.deal': `export function cease(message: string): void { console.log(message); }`,
    'main.deal': `import * as p from "./provider";
import * as other from "./other";
function domain(): number { other.cease("void"); }
export function main(): void {}`,
  },
  'namespace-mask': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
class Mask { cease: (message: string) => void; }
function domain(p: Mask): number { p.cease("void"); }
export function main(): void {}`,
  },
  'try-catch-falls-through': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(): number { try { p.cease("try"); } catch (e) { console.log("catch"); } }
export function main(): void {}`,
  },
  'partial-branch': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(flag: boolean): number { if (flag) { p.cease("branch"); } }
export function main(): void {}`,
  },
  'never-function-fallthrough': {
    reject: true,
    'main.deal': `function halt(): never { console.log("not terminating"); }
export function main(): void {}`,
  },
  'never-value-return': {
    reject: true,
    'main.deal': `function halt(): never { return 1; }
export function main(): void {}`,
  },
  'never-expression-arrow': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
export function main(): void { const halt: () => number = (): number => p.cease("arrow"); try { halt(); } catch (e) { console.log("caught"); } }`,
  },
  'never-data-annotation': {
    reject: true,
    'main.deal': `function domain(value: never): void {}
export function main(): void {}`,
  },
  'never-data-use': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
export function main(): void { const value: number = p.cease("data"); }`,
  },
  'finally-is-rejected': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(): number { try { p.cease("try"); } catch (e) { return 1; } finally { console.log("cleanup"); } }
export function main(): void {}`,
  },
  'never-inferred-array': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
export function main(): void { const values = [p.cease("array")]; }`,
  },
  'never-record-field': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
export function main(): void { const values = {value:p.cease("record")}; }`,
  },
  'never-assignment': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
export function main(): void { let value: number = 0; value = p.cease("assign"); }`,
  },
  'void-arrow-never': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
export function main(): void { const halt: () => void = (): void => p.cease("arrow"); try { halt(); } catch (e) { console.log("caught"); } }`,
  },
  'literal-loop-never': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(): number { while (true) { p.cease("loop"); break; } }
export function main(): void { try { domain(); } catch (e) { console.log("caught"); } }`,
  },
  'short-circuit-never': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
function domain(flag: boolean): number { flag && p.cease("lazy"); }
export function main(): void {}`,
  },
};

Object.assign(cases, {
  'integrated-never-coalescing-left-is-not-data': {
    reject: true, 'provider.deal': provider,
    'main.deal': 'import * as p from "./provider"; export function main(): void { let value = p.cease("left") ?? "fallback"; }',
  },
  'integrated-never-coalescing-right-is-not-data': {
    reject: true, 'provider.deal': provider,
    'main.deal': 'import * as p from "./provider"; export function main(): void { let value: string | null = null; let result = value ?? p.cease("right"); }',
  },
  'integrated-imported-reject-guard-read': {
    'provider.deal': 'export function reject(message: string): never { throw {name: "STOP", message: message}; }',
    'main.deal': `import * as s from "./provider";
      class Box { readonly words: readonly string[]; }
      function read(box: Box | null): string {
        if (box === null) s.reject("missing");
        return box.words.map((word): string => word.substring(0x0, Math.min(0x2, word.length))).join(";");
      }
      export function main(): void { console.log(read({words: "alpha,beta".split(",")}));
        try { read(null); } catch (failure) { console.log("caught"); } }`,
  },
  'integrated-delayed-readonly-record-first-write': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
      function read(input: readonly Record<string, string>[] | null): string {
        let rows: readonly Record<string, string>[];
        if (input === null) p.cease("missing"); else rows = input;
        return rows.map((row): string => (row.name ?? "missing").slice(0x1)).join(";");
      } export function main(): void { console.log(read([{name: "alpha"}])); }`,
  },
  'integrated-cfor-never-before-unreachable-transfer': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
      function read(): number { for (;;) { p.cease("loop"); break; } }
      export function main(): void { try { read(); } catch (failure) { console.log("caught"); } }`,
  },
  'integrated-catch-delayed-binding-is-not-assigned-by-never-path': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
      function read(): number { let value: number; try { p.cease("stop"); value = 0x1; }
        catch (failure) {} return value; } export function main(): void {}`,
  },
  'integrated-catch-fallthrough-after-array-callback': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
      function read(): number { try { [0x1].map((value): string => { p.cease("callback"); }); }
        catch (failure) { console.log("caught"); } } export function main(): void {}`,
  },
  'integrated-callback-explicit-data-result-may-terminate': {
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
      export function main(): void { let words: readonly string[] = "alpha,beta".split(",");
        try { words.map((word): string => { if (word.startsWith("a", Math.floor(0.5))) p.cease(word); return word; }); }
        catch (failure) { console.log("caught"); } }`,
  },
  'integrated-wrong-result-is-not-never-bottom': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
      export function main(): void { let row: Record<string, string> = {name: "alpha"}; row.name = p.cease("data"); }`,
  },
  'integrated-delayed-capture-before-assignment': {
    reject: true,
    'provider.deal': provider,
    'main.deal': `import * as p from "./provider";
      function read(): void { let words: readonly string[];
        let callback = (): number => words.length; p.cease("stop"); words = "a,b".split(","); }
      export function main(): void {}`,
  },
  'integrated-await-never-caught-then-data-return': {
    asyncResult: true,
    'provider.deal': 'export async function cease(): Promise<never> { throw {name: "STOP", message: "async"}; }',
    'main.deal': `import * as p from "./provider";
      export async function domain(): Promise<number> { let words: readonly string[];
        try { await p.cease(); } catch (failure) { words = "alpha,beta".split(","); }
        return words.findIndex((word): boolean => word.endsWith("ta")); }
      export function main(): void {}`,
  },
});

function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000,
  });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}

function runAsync(output) {
  const script = `const rt = require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
const entry = require(${JSON.stringify(path.join(output, 'main.js'))});
rt.invokeAsyncExport(entry, 'domain', 'number').then(result => {
  if (result.$ok || !result.$error) process.exitCode = 1;
  else console.log('caught async');
});`;
  return invoke(process.execPath, ['-e', script]);
}

function runAsyncResult(output) {
  return invoke(process.execPath, ['-e', `const rt = require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
    const entry = require(${JSON.stringify(path.join(output, 'main.js'))});
    rt.invokeAsyncExport(entry, 'domain', 'number').then(result => {
      if (!result.$ok || result.$value !== 1) process.exitCode = 1;
      console.log(JSON.stringify(result));
    });`]);
}

function artifacts(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true })
    .filter(file => fs.statSync(path.join(directory, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(directory, file), 'utf8')]));
}

test('never remains result-only in the checked type and descriptor algebras', () => {
  const { TypeNever, TypeVoid, TypeUnknown, TypeNumber, TypeArray, TypeFunc, Types } = require('./src/types/types.ets');
  const { RuntimeDescriptor, DescNever, DescArray, DescFunc } = require('./src/semantic/ir/runtime-descriptor.ets');
  assert.equal(Types.isAssignable(TypeNever.INSTANCE, TypeUnknown.INSTANCE), false);
  assert.equal(Types.isAssignable(TypeNever.INSTANCE, TypeNumber.INSTANCE), false);
  assert.equal(Types.isAssignable(TypeNever.INSTANCE, TypeVoid.INSTANCE), false);
  assert.equal(Types.isAssignable(TypeNever.INSTANCE, TypeNever.INSTANCE), true);
  assert.throws(() => new TypeArray(TypeNever.INSTANCE));
  assert.throws(() => new TypeFunc([TypeNever.INSTANCE], TypeVoid.INSTANCE, false));
  assert.equal(new TypeFunc([], TypeNever.INSTANCE, false).returnType, TypeNever.INSTANCE);
  assert.equal(RuntimeDescriptor.parseResultText('never'), DescNever.INSTANCE);
  assert.equal(RuntimeDescriptor.parseCanonicalText('()->never').canonicalSpecText(), '()->never');
  for (const text of ['never', '[never]', '(never)->number', '?never', '()->[never]']) {
    assert.throws(() => RuntimeDescriptor.parseCanonicalText(text), text);
  }
  assert.throws(() => new DescArray(DescNever.INSTANCE));
  assert.throws(() => new DescFunc([DescNever.INSTANCE], DescNever.INSTANCE));
});

test('never integration UNREACHABLE contracts retain completion and frozen construct coverage', () => {
  const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
  const { ContractSnapshotCanonicalizer } = require('./src/semantic/ir/contract-canonicalizer.ets');
  const { ConstructKind } = require('./src/semantic/ir/construct-kind.ets');
  const { compileProjectJson } = require('./src/project/compile.ets');
  const units = [], original = ModuleLowerer.prototype.buildUnit;
  ModuleLowerer.prototype.buildUnit = function (...args) {
    const unit = original.apply(this, args); units.push(unit); return unit;
  };
  try {
    const report = JSON.parse(compileProjectJson(JSON.stringify({languageVersion: '1.6',
      moduleRootText: 'src', outputRoot: 'out', modules: {main: `function stop(): never {
        throw {name: "STOP", message: "stop"}; } function run(): number { stop(); }
        export function main(): void { try { run(); } catch (failure) {} }`},
      sourceFiles: {main: '/app/src/main.deal'}, externals: {}})));
    assert.equal(report.internalError, null); assert.ok(report.modules);
  } finally { ModuleLowerer.prototype.buildUnit = original; }
  const unreachable = units.flatMap(unit => unit.ops).filter(op => op.kind.name === 'UNREACHABLE');
  assert.ok(unreachable.length > 0);
  for (const op of unreachable) {
    const contract = JSON.parse(ContractSnapshotCanonicalizer.serialize(op.contract));
    assert.ok(contract.payload.completion); assert.equal(contract.resultType, null);
    assert.match(op.contract.canonicalDigest, /^[a-f0-9]{64}$/);
    assert.equal(op.payload.completion.constructor.name, 'ValueId');
  }
  assert.ok(ConstructKind.RETURN_EXPRESSION_STATEMENT.mappedOpKinds.some(kind => kind.name === 'UNREACHABLE'));
});

test('never integration canonical finally rejection matches raw frozen parser bytes without enabling legacy grammar', () => {
  const { compileAdapters } = require('./test-tools/frozen-jvm.cjs');
  const { runCommand } = require('./src/main.ets');
  const { Lexer } = require('./src/lexer/lexer.ets');
  const { Parser } = require('./src/parser/parser.ets');
  const cp = compileAdapters(classpath);
  for (const source of ['try {} finally {}', 'try {} catch (failure) {} finally {}']) {
    const expected = invoke('java', ['-cp', cp, 'deal.arkts.test.ParserDumpMain', 'finally.deal', source]);
    assert.equal(expected.status, 0, expected.stderr);
    assert.equal(runCommand(['parse', 'finally.deal', source]) + '\n', expected.stdout);
    const lexed = new Lexer(source, 'legacy.deal').tokenize();
    const legacy = new Parser(lexed.tokens, 'legacy.deal', lexed.directiveEvents).parse();
    assert.ok(legacy.diagnostics.length > 0);
    assert.ok(!legacy.diagnostics.some(diagnostic => diagnostic.code === 'E1042'));
  }
});

for (const [name, files] of Object.entries(cases)) {
  test('never return frozen JVM parity: ' + name, t => {
    if (!fs.existsSync(path.join(classpath, 'deal/Main.class'))) {
      t.skip('Set DEAL_PARITY_JVM_CLASSES or ARKTS_JVM_CLASSES to frozen JVM classes');
      return;
    }
    const project = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-never-return-'));
    try {
      const entry = path.join(project, 'src/main.deal');
      const output = path.join(project, 'out');
      const diagnostics = path.join(project, 'diagnostics.json');
      fs.mkdirSync(path.dirname(entry), { recursive: true });
      for (const [file, source] of Object.entries(files)) {
        if (file !== 'reject' && file !== 'noRuntime' && file !== 'asyncResult') fs.writeFileSync(path.join(project, 'src', file), source);
      }
      fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
        languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
        ...(files['host.d.deal'] ? { externals: { 'host/api': { declaration: 'src/host.d.deal' } } } : {}),
      }));
      const args = ['compile', entry, '--backend', 'js', '--output', output,
        '--diagnostics-json', diagnostics];
      const jvm = invoke('java', ['-cp', classpath, 'deal.Main', ...args]);
      assert.equal(jvm.status, files.reject ? 1 : 0, 'frozen JVM fixture expectation: ' + jvm.stderr);
      const expectedDiagnostics = fs.readFileSync(diagnostics, 'utf8');
      const expectedArtifacts = artifacts(output);
      const expectedRuntime = files.reject || files.noRuntime ? null : invoke(process.execPath, [path.join(output, 'main.js')]);
      if (expectedRuntime !== null) assert.equal(expectedRuntime.status, 0, expectedRuntime.stderr);
      const expectedAsyncResult = files.asyncResult ? runAsyncResult(output) : null;
      if (expectedAsyncResult !== null) assert.equal(expectedAsyncResult.status, 0, expectedAsyncResult.stderr);
      const expectedAsync = name === 'await-never' ? runAsync(output) : null;
      if (expectedAsync !== null) {
        assert.equal(expectedAsync.status, 0, expectedAsync.stderr);
        assert.equal(expectedAsync.stdout, 'caught async\n');
      }
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics);
      const arkts = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(arkts.status, jvm.status, 'exit status: ' + arkts.stderr);
      assert.equal(fs.readFileSync(diagnostics, 'utf8'), expectedDiagnostics, 'raw diagnostic bytes');
      assert.deepEqual(artifacts(output), expectedArtifacts, 'JS/map/runtime bytes');
      if (expectedRuntime !== null) {
        assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), expectedRuntime, 'runtime behavior');
      }
      if (expectedAsync !== null) assert.deepEqual(runAsync(output), expectedAsync, 'async catch behavior');
      if (expectedAsyncResult !== null) assert.deepEqual(runAsyncResult(output), expectedAsyncResult, 'async catch data return');
    } finally {
      fs.rmSync(project, { recursive: true, force: true });
    }
  });
}
