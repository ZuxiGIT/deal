const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
const { compileProjectJson } = require('./src/project/compile.ets');
const { projectInput } = require('./host-run.cjs');
const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { parseDump, lexDump } = require('./src/compiler.ets');

const classes = process.env.DEAL_SYNTAX_JVM_CLASSES;
assert.ok(classes, 'Set DEAL_SYNTAX_JVM_CLASSES to fresh v1.6 production classes');
const root = path.resolve(__dirname, '..');
const work = fs.mkdtempSync('/tmp/opencode/deal-optional-production-');
const retained = process.env.DEAL_OPTIONAL_CHAIN_EVIDENCE;
const adapters = path.join(work, 'classes');
const empty = path.join(work, 'empty');
fs.mkdirSync(adapters);
fs.mkdirSync(empty);
process.once('exit', () => fs.rmSync(work, { recursive: true, force: true }));
function invoke(command, args) {
  const r = spawnSync(command, args, { cwd: root, encoding: 'utf8', timeout: 120000, maxBuffer: 64 * 1024 * 1024 });
  if (r.error) throw r.error;
  return { status: r.status, stdout: r.stdout, stderr: r.stderr };
}
const compiled = invoke('javac', ['--release', '21', '-proc:none', '-implicit:none', '-sourcepath', empty,
  '-cp', classes, '-d', adapters, ...['AsyncEntryIrOracle', 'ParserDumpMain', 'LexerDumpMain', 'DumpOutput']
    .map(name => path.join(__dirname, 'test-tools', name + '.java'))]);
assert.equal(compiled.status, 0, compiled.stderr);
const oracle = (main, ...args) => invoke('java', ['-cp', [adapters, classes].join(path.delimiter), main, ...args]);

test('optional token, decimal exclusion, exact wrappers, and legacy tokenization', () => {
  const file = 'syntax.deal';
  const src = '// 🛰️\r\nlet a = (x /* keep */)?.b?.[(k)]?.(1); let b = (x?.b)?.c; let c = true?.3:4;';
  const jvmLex = oracle('deal.arkts.test.LexerDumpMain', file, src);
  const jvmAst = oracle('deal.arkts.test.ParserDumpMain', file, src);
  assert.equal(jvmLex.status, 0, jvmLex.stderr);
  assert.equal(jvmAst.status, 0, jvmAst.stderr);
  // The Java CLI dump appends a record terminator; the library returns records.
  assert.equal(lexDump(src, file) + '\n', jvmLex.stdout);
  assert.equal(parseDump(src, file) + '\n', jvmAst.stdout);
  const legacy = new Lexer('x?.b', file).tokenize().tokens;
  assert.deepEqual(legacy.map(token => token.type.name), ['IDENTIFIER', 'QUESTION', 'DOT', 'IDENTIFIER', 'EOF']);
});

function project(name, files) {
  const dir = path.join(work, name);
  const output = path.join(dir, 'out');
  const report = path.join(dir, 'diagnostics.json');
  const entry = path.join(dir, 'src/main.deal');
  fs.mkdirSync(path.dirname(entry), { recursive: true });
  for (const [file, text] of Object.entries(files)) fs.writeFileSync(path.join(dir, 'src', file), text);
  fs.writeFileSync(path.join(dir, 'deal.json'), '{"languageVersion":"1.6","backend":"js","moduleRoots":["src"]}\n');
  const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', report];
  function collect(lane, execute) {
    fs.rmSync(output, { recursive: true, force: true });
    fs.rmSync(report, { force: true });
    const run = lane === 'jvm' ? oracle('deal.Main', ...args)
      : invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
    const diagnostics = fs.readFileSync(report, 'utf8');
    const files = fs.existsSync(output) ? Object.fromEntries(fs.readdirSync(output, { recursive: true }).sort()
      .filter(file => fs.statSync(path.join(output, file)).isFile())
      .map(file => [file, fs.readFileSync(path.join(output, file))])) : null;
    const execution = run.status === 0 && execute ? execute(output) : null;
    save(`${lane}-compile.json`, JSON.stringify(run));
    save(`${lane}-diagnostics.json`, diagnostics);
    if (files !== null) for (const [file, bytes] of Object.entries(files)) save(`${lane}-out/${file}`, bytes);
    if (execution !== null) save(`${lane}-execution.json`, JSON.stringify(execution));
    return { status: run.status, diagnostics, files, execution };
  }
  function save(file, content) {
    if (retained) {
      const target = path.join(retained, name, file);
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.writeFileSync(target, content);
    }
  }
  for (const [file, text] of Object.entries(files)) save(file, text);
  return { output, entry, collect, save };
}
function runEntry(out) { return invoke(process.execPath, [path.join(out, 'main.js')]); }
function runNever(out) {
  const main = runEntry(out);
  assert.deepEqual(main, { status: 0, stdout: '', stderr: '' });
  return invoke(process.execPath, ['-e', `
    const entry = require(${JSON.stringify(path.join(out, 'main.js'))});
    const runtime = require(${JSON.stringify(path.join(out, 'deal/runtime.js'))});
    runtime.invokeAsyncExport(entry,'run','number').then(result => console.log(JSON.stringify(result)))
      .catch(error => { console.error(error); process.exitCode = 1; });`]);
}
const corpus = path.join(root, 'test/conformance/backend-runtime');
function fixture(file) { return fs.readFileSync(path.join(corpus, file)); }
const positives = {
  'member-index-call-delete': { files: {
    'main.deal': fixture('classes/optional-chaining.deal'),
    'same_name_sibling_a.deal': fixture('classes/same_name_sibling_a.deal'),
    'same_name_sibling_b.deal': fixture('classes/same_name_sibling_b.deal'),
  }, stdout: '' },
  'never-and-async-export': { files: { 'main.deal': fixture('functions/never.deal') },
    execute: runNever, stdout: '{"$ok":true,"$value":17}\n' },
  'typed-receiver-operations': { files: { 'main.deal': `function mark(n: number): number { console.log(String(n)); return n; }
function withArray(a: number[] | null): void { console.log(String(a?.push(mark(7)) ?? -1)); }
function withString(a: string | null): void { console.log(\`🛰️ \${a?.slice(1) ?? "skip"}\`); }
export function main(): void {
  withArray([1]); withArray(null); withString("a𝄞bc"); withString(null);
  console.log(String(true?.3:4));
}` }, stdout: '7\n2\n-1\n🛰️ 𝄞bc\n🛰️ skip\n0.3\n' },
  'flow-skip-assignment': { files: { 'main.deal': `function observe(fn: ((n: number) => void) | null): void {
  let value: number = 4;
  fn?.(value = 7);
  console.log(String(value));
}
export function main(): void { observe(null); observe((n: number): void => { console.log(String(n)); }); }` },
    stdout: '4\n7\n7\n' },
  'pop-present-empty-and-skipped-index': { files: { 'main.deal': `function index(): number { console.log("index"); return 0; }
function remove(rows: number[][] | null | undefined): void {
  let value: number | undefined = rows?.[index()].pop();
  console.log(String(value ?? -1));
  console.log(value === undefined ? "true" : "false");
}
export function main(): void {
  let xs: number[] = [13];
  remove([xs]);
  console.log(String(xs.length));
  remove([xs]);
  remove(null);
  remove(undefined);
}` }, stdout: 'index\n13\nfalse\n0\nindex\n-1\ntrue\n-1\ntrue\n-1\ntrue\n' },
  'splice-saved-receiver-and-skipped-arguments': { files: { 'main.deal': `function bound(label: string, value: number): number { console.log(label); return value; }
function remove(input: number[] | null | undefined): void {
  let xs: number[] | null | undefined = input;
  let replacement = [31, 37];
  let cut: number[] | undefined = xs?.splice(bound("start", (xs = replacement).length - 1), bound("count", 1));
  console.log(String(cut?.length ?? -1));
  console.log(cut === undefined ? "true" : "false");
  if (cut !== undefined && cut.length > 0) { console.log(String(cut[0])); cut.push(89); }
  console.log(String(cut?.length ?? -1));
  console.log(String(xs?.length ?? -1));
  console.log(String(replacement.length));
}
export function main(): void {
  let original = [13, 17, 19];
  remove(original);
  console.log(String(original.length));
  console.log(String(original[1]));
  remove([]);
  remove(null);
  remove(undefined);
}` }, stdout: 'start\ncount\n1\nfalse\n17\n2\n2\n2\n2\n19\nstart\ncount\n0\nfalse\n0\n2\n2\n-1\ntrue\n-1\n-1\n2\n-1\ntrue\n-1\n-1\n2\n' },
};
for (const [name, { files, execute = runEntry, stdout }] of Object.entries(positives)) test(`optional production: ${name}`, () => {
  const p = project(name, files);
  const expected = p.collect('jvm', execute);
  const actual = p.collect('arkts', execute);
  assert.equal(expected.status, 0, expected.diagnostics);
  assert.equal(actual.status, 0, actual.diagnostics);
  assert.deepEqual(expected.execution, { status: 0, stdout, stderr: '' });
  assert.deepEqual(actual.execution, expected.execution);
  assert.equal(actual.diagnostics, expected.diagnostics);
  assert.deepEqual(actual.files, expected.files);
});

const negative = {
  assignment: ['E1033', 'export function main(): void { let xs: number[] = [1]; (xs?.[0]) = 2; }'],
  update: ['E1033', 'export function main(): void { let xs: number[] = [1]; ++xs?.[0]; xs?.[0]--; }'],
  'array-delete': ['E3017', 'function fail(xs: number[] | null): void { delete xs?.[0]; }'],
  'length-delete': ['E3017', 'function fail(xs: number[] | null): void { delete xs?.length; }'],
  'required-delete': ['E4004', 'class Row { value: number; } function fail(x: Row | null): void { delete x?.value; }'],
  'readonly-delete': ['E3017', 'class Row { readonly value?: number; } function fail(x: Row | null): void { delete x?.value; }'],
  'broken-grouped-chain': ['E3003', 'class Row { child: Row; value: number; } function fail(x: Row | null): number { return (x?.child).value; }'],
  'async-call': ['E3014', 'async function later(): Promise<number> { return 1; } export function main(): void { later?.(); }'],
  'async-await': ['E1042', 'async function later(): Promise<number> { return 1; } export async function fail(): Promise<number> { return await later?.(); }'],
  'void-data': ['E3001', 'function done(): void {} export function main(): void { let v = done?.(); }'],
  'short-circuit-result-not-number': ['E5003', 'function fail(xs: number[] | undefined): number { return xs?.[0]; }'],
  'pop-extra-argument': ['E5001', 'function fail(xs: number[] | null): void { xs?.pop(1); }'],
  'splice-missing-delete-count': ['E5001', 'function fail(xs: number[] | undefined): void { xs?.splice(0); }'],
  'splice-insertion': ['E5001', 'function fail(xs: number[] | null): void { xs?.splice(0, 1, 7); }'],
  'splice-start-type': ['E5001', 'function fail(xs: number[] | null): void { xs?.splice("x", 1); }'],
  'splice-count-type': ['E5001', 'function fail(xs: number[] | undefined): void { xs?.splice(0, undefined); }'],
  'pop-readonly': ['E3017', 'function fail(xs: readonly number[] | null): void { xs?.pop(); }'],
  'splice-readonly': ['E3017', 'function fail(xs: readonly number[] | undefined): void { xs?.splice(0, 1); }'],
  'skipped-write-not-definite': ['E3001', 'function fail(fn: ((n: number) => void) | null): number { let v: number; fn?.(v = 1); return v; }'],
};
for (const [name, [code, source]] of Object.entries(negative)) test(`optional rejection: ${name}`, () => {
  const p = project(name, { 'main.deal': source });
  const expected = p.collect('jvm');
  const actual = p.collect('arkts');
  assert.equal(expected.status, 1);
  assert.ok(JSON.parse(expected.diagnostics).diagnostics.some(d => d.code === code), expected.diagnostics);
  assert.deepEqual(actual, expected);
});

for (const [name, type, expression, opener] of [
  ['optional-index', 'number[] | null', 'a?.[0', 42],
  ['index-after-optional-index', 'number[][] | null', 'a?.[0][0', 47],
  ['ordinary-index', 'number[]', 'a[0', 33],
]) test(`unclosed postfix index: ${name}`, () => {
  const p = project(`unclosed-${name}`, { 'main.deal':
    `function f(a: ${type}): void { ${expression}; }\nexport function main(): void {}\n` });
  const expected = p.collect('jvm');
  const actual = p.collect('arkts');
  assert.equal(expected.status, 1);
  assert.equal(expected.files, null);
  const diagnostics = JSON.parse(expected.diagnostics).diagnostics;
  assert.deepEqual(diagnostics.map(d => d.code), ['E1035']);
  assert.equal(diagnostics[0].reason, 'syntax.unclosed-delimiter');
  assert.deepEqual(diagnostics[0].range.offset, [opener + 2, opener + 3]);
  assert.deepEqual(diagnostics[0].notes.map(n => [n.message, n.range.offset]), [
    ['Unclosed delimiter opened here', [opener, opener + 1]],
  ]);
  assert.deepEqual(actual, expected);
});

for (const [name, selector] of Object.entries({
  pop: 'pop() ?? 0',
  splice: 'splice(0, 1).length',
})) test(`independent supported operation: ${name}`, () => {
  const p = project(`supported-${name}`, { 'main.deal': `function observe(x: number[]): void {
  console.log(String(x.${selector}));
  console.log(String(x.length));
}
export function main(): void { observe([1]); }` });
  const expected = p.collect('jvm', runEntry);
  const actual = p.collect('arkts', runEntry);
  assert.equal(expected.status, 0, expected.diagnostics);
  assert.deepEqual(expected.execution, { status: 0, stdout: '1\n0\n', stderr: '' });
  assert.deepEqual(actual, expected);
});

test('independent supported operation: replace', () => {
  const p = project('supported-replace', { 'main.deal': `function observe(x: string): void {
  console.log(x.replace("a", "b"));
}
export function main(): void { observe("a"); }` });
  const expected = p.collect('jvm', runEntry);
  const actual = p.collect('arkts', runEntry);
  assert.equal(expected.status, 0, expected.diagnostics);
  assert.deepEqual(expected.execution, { status: 0, stdout: 'b\n', stderr: '' });
  assert.deepEqual(actual, expected);
});

for (const [name, [type, selector, parameter, value]] of Object.entries({
  toFixed: ['number', 'toFixed(2)', '1', '1.00'],
})) test(`independent unsupported operation: ${name}`, () => {
  const p = project(`unsupported-${name}`, { 'main.deal': `function observe(x: ${type}): void {
  console.log(x.${selector});
}
export function main(): void { observe(${parameter}); }` });
  const expected = p.collect('jvm', runEntry);
  const actual = p.collect('arkts', runEntry);
  assert.deepEqual(expected.execution, { status: 0, stdout: value + '\n', stderr: '' });
  assert.equal(actual.status, 1);
  assert.equal(actual.files, null);
  assert.deepEqual(JSON.parse(actual.diagnostics).diagnostics.map(d => [d.code, d.message]), [
    ['E3003', `Member '${name}' is unavailable on ${type}; choose a supported member`],
  ]);
});

for (const [name, source] of Object.entries({
  'raw-ir': `function read(xs: number[] | null): number | undefined { return xs?.[0]; }
export function main(): void { console.log(String(read(null) ?? 9)); }`,
  'raw-removal-ir': `function pop(xs: number[] | null): number | undefined { return xs?.pop(); }
function splice(xs: number[] | undefined): number[] | undefined { return xs?.splice(0, 1); }
export function main(): void { console.log(String(pop(null) ?? splice(undefined)?.length ?? 9)); }`,
})) test(`optional conditional raw IR through validated production lowering: ${name}`, () => {
  const p = project(name, { 'main.deal': source });
  const expected = oracle('deal.arkts.test.AsyncEntryIrOracle', p.entry, p.output);
  assert.equal(expected.status, 0, expected.stderr);
  const make = ModuleLowerer.prototype.buildUnit;
  const units = [];
  ModuleLowerer.prototype.buildUnit = function (...args) {
    const unit = make.apply(this, args);
    units.push(unit);
    return unit;
  };
  try {
    const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(p.entry, p.output))));
    assert.equal(report.internalError, null);
    assert.ok(report.modules);
  } finally { ModuleLowerer.prototype.buildUnit = make; }
  const id = value => value === null ? null : JSON.parse(CanonicalJson.serializeText(canonical.semanticIdJson(value)));
  const actual = units.flatMap(unit => unit.ops.map(op => {
    const block = unit.bodyTable.opBlocks.get(op.opId) || null;
    const span = op.origin.span;
    return { module: unit.moduleId.path, opId: id(op.opId), result: id(op.result),
      operands: op.operands.map(id), contract: CanonicalJson.serializeText(canonical.toJson(op.contract)),
      parent: id(op.origin.parentOpId), block: id(block),
      blockIndex: block === null ? null : unit.bodyTable.blockOps.get(block).indexOf(op.opId),
      sourceId: op.origin.sourceId, span: [span.startLine, span.startColumn,
        span.endLine, span.endColumn, span.startScalarOffset, span.endScalarOffset] };
  }));
  p.save('jvm-ir.jsonl', expected.stdout);
  p.save('arkts-ir.jsonl', actual.map(row => JSON.stringify(row)).join('\n') + '\n');
  assert.deepEqual(actual, expected.stdout.trim().split('\n').map(JSON.parse));
});
