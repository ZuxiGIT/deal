const assert = require('node:assert/strict');
const test = require('node:test');
require('./host-loader.cjs');
const { compileProjectJson, inspectProjectJson } = require('./src/project/compile.ets');

const descriptor = source => JSON.stringify({
  languageVersion: '1.6', moduleRootText: 'src', outputRoot: 'out',
  modules: { main: source },
  sourceFiles: { main: '/app/src/main.deal' },
  externals: {},
});
const compile = source => JSON.parse(compileProjectJson(descriptor(source)));

test('v1.6 compilation and inspection share selected-entry diagnostics', () => {
  const input = descriptor('export function main(): number {return 1;}\n');
  const compiled = JSON.parse(compileProjectJson(input));
  const inspected = JSON.parse(inspectProjectJson(input));
  assert.deepEqual(inspected, compiled);
  assert.equal(compiled.diagnostics.diagnostics[0].code, 'E2011');
  assert.deepEqual(compiled.diagnostics.diagnostics[0].range.at, [1, 1, 1, 43]);
  assert.deepEqual(compiled.diagnostics.diagnostics[0].range.offset, [0, 42]);
});

test('the explicitly selected module owns the emitted entry invocation', () => {
  const input = JSON.parse(descriptor('export function main(): void {}'));
  input.entryModule = 'main';
  input.modules.other = 'export function main(): void {}';
  input.sourceFiles.other = '/app/src/other.deal';
  const result = JSON.parse(compileProjectJson(JSON.stringify(input)));
  assert.equal(result.internalError, null);
  const modules = Object.fromEntries(result.modules.map(item => [item.modulePath, item.js]));
  assert.match(modules.main, /if \(\$require.main === \$module\)/);
  assert.doesNotMatch(modules.other, /if \(\$require.main === \$module\)/);
  input.entryModule = 'absent';
  const rejected = JSON.parse(compileProjectJson(JSON.stringify(input)));
  assert.equal(rejected.modules, null);
  assert.match(rejected.internalError, /unknown entry module absent/);
});

test('v1.6 declaration syntax failures retain source snapshots and v3 diagnostics', () => {
  const input = JSON.parse(descriptor('export function main(): void {}'));
  input.projectRoot = '/app';
  input.externals['host/api'] = 'export class Broken {';
  input.externalSourceFiles = { 'host/api': '/app/bindings/api.d.deal' };
  const result = JSON.parse(compileProjectJson(JSON.stringify(input)));
  assert.equal(result.internalError, null);
  assert.equal(result.modules, null);
  assert.equal(result.diagnostics.version, 3);
  assert.equal(result.diagnostics.status, 'rejected');
  assert.equal(result.diagnostics.files[0].file, 'bindings/api.d.deal');
  assert.equal(result.diagnostics.context[0].text, input.externals['host/api']);
  assert.ok(result.diagnostics.diagnostics.length > 0);
});

test('direct String(number) lowers and emits the intrinsic conversion', () => {
  const result = compile('export function convert(): string {return String(13) + ":00";} '
    + 'export function main(): void { convert(); }');
  assert.equal(result.internalError, null);
  assert.deepEqual(result.diagnostics.diagnostics, []);
  assert.equal(result.modules.length, 1);
  assert.match(result.modules[0].js, /String\(\$rt\.numOf\(\$s\d+\)\)/);
});

test('narrowed String(number) admits the refined read before conversion', () => {
  const result = compile('export function convert(x: unknown): string {if (typeof x === "number") '
    + '{return String(x);} return "";} export function main(): void {}');
  assert.equal(result.internalError, null);
  assert.deepEqual(result.diagnostics.diagnostics, []);
  assert.match(result.modules[0].js, /\$rt\.checkType\("number", \$s\d+/);
  assert.match(result.modules[0].js, /String\(\$rt\.numOf\(\$s\d+\)\)/);
});

test('Number(string) lowers and emits the whole-string conversion', () => {
  const result = compile('export function parse(t: string): number {return Number(t);} '
    + 'export function main(): void {}');
  assert.equal(result.internalError, null);
  assert.deepEqual(result.diagnostics.diagnostics, []);
  assert.match(result.modules[0].js, /\$rt\.checkType\("string", \$s\d+/);
  assert.match(result.modules[0].js, /\$s\d+ = Number\(\$s\d+\);/);
});

test('wrong String argument is rejected before lowering', () => {
  const result = compile('export function convert(): string {return String(true);} export function main(): void {}');
  assert.equal(result.internalError, null);
  assert.equal(result.modules, null);
  assert.deepEqual(result.diagnostics.diagnostics.map(d => [d.code, d.message]), [
    ['E5001', 'Function argument type mismatch at position 1: expected number, got boolean'],
  ]);
});

test('direct-only intrinsic values are rejected before lowering', () => {
  const result = compile('export function f(): void { let s = String; } export function main(): void {}');
  assert.equal(result.internalError, null);
  assert.equal(result.modules, null);
  assert.deepEqual(result.diagnostics.diagnostics.map(d => [d.code, d.message]), [
    ['E3001', 'Builtin operations support direct calls only'],
  ]);
});

test('direct console.log and console.error lower and emit builtin calls', () => {
  const result = compile('export function main(): void {console.log(String(13)); '
    + 'console.error("y");}');
  assert.equal(result.internalError, null);
  assert.deepEqual(result.diagnostics.diagnostics, []);
  assert.match(result.modules[0].js, /console\.log\(\$s\d+\);/);
  assert.match(result.modules[0].js, /console\.error\(\$s\d+\);/);
});

test('String and Number wrong arguments carry JVM call mismatch facts', () => {
  const cases = [
    ['export function f(): string {return String(true);} export function main(): void {}',
      'String', '(number) => string', 'number', 'boolean'],
    ['export function f(): number {return Number(true);} export function main(): void {}',
      '', '(string) => number', 'string', 'boolean'],
  ];
  for (const [source, callee, signature, expected, actual] of cases) {
    const result = compile(source);
    assert.equal(result.modules, null);
    const d = result.diagnostics.diagnostics[0];
    assert.deepEqual([d.code, d.reason, d.operation, d.expected, d.actual],
      ['E5001', 'call.argument-type', 'call', expected, actual]);
    assert.deepEqual(d.evidence.call,
      { callee, signature, argumentIndex: 0, expectedCount: 1, actualCount: 1 });
    assert.deepEqual(d.evidence.mismatch, { rule: 'type.exact' });
  }
});

test('builtin arity mismatches use the frozen JVM E5001 facts', () => {
  const cases = [
    ['export function f(): string {return String();} export function main(): void {}',
      'String', '(number) => string'],
    ['export function main(): void {console.log();}',
      'console.log', '(string) => void'],
  ];
  for (const [source, callee, signature] of cases) {
    const result = compile(source);
    assert.equal(result.modules, null);
    const d = result.diagnostics.diagnostics[0];
    assert.deepEqual([d.code, d.reason, d.operation, d.expected, d.actual],
      ['E5001', 'call.argument-count', 'call', '1', '0']);
    assert.deepEqual(d.evidence.call,
      { callee, signature, argumentIndex: -1, expectedCount: 1, actualCount: 0 });
  }
});

test('console.log wrong argument carries JVM call mismatch facts', () => {
  const result = compile('export function main(): void {console.log(13);}');
  assert.equal(result.modules, null);
  const d = result.diagnostics.diagnostics[0];
  assert.deepEqual([d.code, d.reason, d.operation, d.expected, d.actual],
    ['E5001', 'call.argument-type', 'call', 'string', 'number']);
  assert.deepEqual(d.evidence.call,
    { callee: 'console.log', signature: '(string) => void', argumentIndex: 0,
      expectedCount: 1, actualCount: 1 });
  assert.deepEqual(d.evidence.mismatch, { rule: 'type.exact' });
});

test('builtin members used as values keep the direct-only restriction', () => {
  const result = compile('export function f(): void { let f = console.log; } '
    + 'export function main(): void {}');
  assert.equal(result.modules, null);
  const d = result.diagnostics.diagnostics[0];
  assert.deepEqual([d.code, d.reason, d.operation, d.expected, d.actual],
    ['E3001', 'call.builtin-direct-only', 'call.form', 'direct invocation', 'console.log']);
});

test('unsupported console members use the JVM member diagnostic', () => {
  const result = compile('export function main(): void {console.warn("x");}');
  assert.equal(result.modules, null);
  const d = result.diagnostics.diagnostics[0];
  assert.deepEqual([d.code, d.reason, d.operation, d.expected, d.actual],
    ['E3003', 'builtin.unsupported-member', 'member', 'log, error', 'warn']);
  assert.deepEqual(d.difference,
    { reference: 'TYPESCRIPT', kind: 'UNSUPPORTED_API', feature: 'builtin-member' });
});
