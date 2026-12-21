const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs'), os = require('node:os'), path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { runCommand } = require('./src/main.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { NameResolver } = require('./src/checker/name-resolver.ets');
const { TypeChecker } = require('./src/checker/type-checker.ets');
const { ModuleNotFoundException } = require('./src/checker/module-resolver.ets');
const { frozenJvmClasses, compileAdapters } = require('./test-tools/frozen-jvm.cjs');
const jvmClasses = frozenJvmClasses();
const adapterClasspath = compileAdapters(jvmClasses);
const { DiagnosticStructuredOutput } = require('./src/diagnostics/diagnostic-structured-output.ets');
const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(file, 'utf8');
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-native-parity-'));
function run(command, args, input) {
  const result = spawnSync(command, args, { cwd: root, input, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000 });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, result.stderr);
  return result.stdout;
}
function frontendDiagnostics(source, file) {
  const lexed = new Lexer(source, file, false, true).tokenize();
  const diagnostics = lexed.diagnostics.slice();
  const hasErrors = () => diagnostics.some(item => item.severity === 'error');
  if (hasErrors()) return diagnostics;
  const parsed = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse();
  diagnostics.push(...parsed.diagnostics);
  if (hasErrors()) return diagnostics;
  const resolver = new NameResolver(file, {
    resolveModule(modulePath) { throw new ModuleNotFoundException('Module not found: ' + modulePath); },
    resolveModuleClassSymbols() { return new Map(); },
    resolveModuleFunctionSymbols() { return new Map(); },
    resolveClassSymbol() { return null; },
    resolveClassSymbolByIdentity() { return null; },
    resolveTypeNodeClassSymbolInModule() { return null; },
    resolveTypeNodeInModule() { return null; },
    isFunctionExportedFromModule() { return false; },
  }, null, null);
  const symbols = resolver.resolve(parsed.program);
  return diagnostics.concat(TypeChecker.check(file, symbols, resolver, parsed.program).diagnostics);
}
function mismatch(name, actual, expected, failures) {
  if (actual === expected) return;
  const file = path.join(work, name.replaceAll('/', '_'));
  fs.writeFileSync(file + '.jvm', expected);
  fs.writeFileSync(file + '.arkts', actual);
  failures.push(name);
}
for (const [command, directory, klass] of [['lex', 'lexer', 'LexerDumpMain'], ['parse', 'parser', 'ParserDumpMain'], ['check', 'checker', 'CheckDumpMain']]) {
  test(`${directory} corpus matches frozen JVM`, () => {
    const cases = path.join(root, 'test/parity', directory, 'cases');
    const failures = [];
    for (const name of fs.readdirSync(cases).filter(f => f.endsWith('.deal')).sort()) {
      const source = read(path.join(cases, name));
      mismatch(directory + '/' + name, runCommand([command, name, source]),
        run('java', ['-cp', adapterClasspath, 'deal.arkts.test.' + klass, name, source]).replace(/\n$/, ''), failures);
    }
    assert.equal(failures.length, 0, `mismatches; raw dumps in ${work}\n${failures.join('\n')}`);
  });
}
test('frontend conformance diagnostics match frozen JVM', () => {
  const directory = path.join(root, 'test/conformance/frontend');
  const files = fs.readdirSync(directory, { recursive: true }).filter(f => f.endsWith('.deal')).sort();
  const failures = [];
  for (const name of files) {
    const source = read(path.join(directory, name)).replace(/^\/\/ @(?:spec|description|expected|features):[^\n]*\n?/gm, '');
    const expected = run('java', ['-cp', adapterClasspath, 'deal.arkts.test.FrontendOracle', name, source]);
    let actual;
    try { actual = DiagnosticStructuredOutput.toV3Json(frontendDiagnostics(source, name), null, null, null); } catch (error) { actual = 'INTERNAL ERROR: ' + error.stack; }
    mismatch(name, actual, expected, failures);
  }
  assert.equal(failures.length, 0, `${failures.length}/${files.length} mismatches; dumps in ${work}\n${failures.join('\n')}`);
});
test('object literal repair diagnostics match frozen JVM', () => {
  const file = 'object-literal-repair.deal';
  for (const literal of ['{...state, id: 1}', '{id: 1, ...state}', '{, id: 1}', '{id: 1']) {
    const source = `// 😀\nfunction copy(state: Row): Row { return ${literal}; }`;
    const expected = run('java', ['-cp', adapterClasspath, 'deal.arkts.test.FrontendOracle', file, source]);
    const actual = DiagnosticStructuredOutput.toV3Json(frontendDiagnostics(source, file), null, null, null);
    assert.equal(actual, expected, literal);
  }
});

test('function, delimiter and import repair diagnostics match frozen JVM', () => {
  const file = 'syntax-repair.deal';
  for (const body of [
    'function f() { return 1; } export class Later {}',
    'let f = function() { return 1; };',
    'async function f(): Promise<number>;',
    'async /*\n*/ function f(): Promise<number> { return 1; }',
    'let f = async /*\n*/ function(): Promise<number> { return 1; };',
    'function f(arg): number { return 1; }',
    'function : number { return 1; }',
    'function f: number { return 1; }',
    'function f(arg: number: number { return arg; }',
    'function f(): void { return;',
    'class Row { value: number;',
    'function f(): number { return (1 + 2; }',
    'function f(): number[] { return [1, 2; }',
    'function f(): Record<string, unknown> { return {["a": 1}; }',
    'class Row { value number; }',
    'function f(): Record<string, unknown> { return {value 1}; }',
    'import * foo from "./app";',
    'import * as ;',
    'import * as foo "./app";',
    'import * as foo from foo;',
    'function f(): void { try { return; } }',
    'function f(): void { (1 + 2) = 3; }',
  ]) {
    const source = '// 😀\r\n' + body;
    const expected = run('java', ['-cp', adapterClasspath, 'deal.arkts.test.FrontendOracle', file, source]);
    const actual = DiagnosticStructuredOutput.toV3Json(frontendDiagnostics(source, file), null, null, null);
    assert.equal(actual, expected, body);
  }
});

function compareProject(name, sources, externals = {}, expectedStatus = 0) {
  const directory = path.join(work, name);
  for (const [file, source] of Object.entries(sources)) { const target = path.join(directory, file); fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, source); }
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({ languageVersion: '1.6', backend: 'js', moduleRoots: ['src'], externals }));
  const entry = path.join(directory, 'src/main.deal'), output = path.join(directory, 'out'), diag = path.join(directory, 'diag.json');
  const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diag];
  const jvm = spawnSync('java', ['-cp', jvmClasses, 'deal.Main', ...args], { cwd: root, encoding: 'utf8', timeout: 120000 });
  if (jvm.error) throw jvm.error;
  const expectedDiagnostics = read(diag);
  const artifacts = () => fs.existsSync(output) ? Object.fromEntries(fs.readdirSync(output, { recursive: true }).filter(f => fs.statSync(path.join(output, f)).isFile()).map(file => [file, fs.readFileSync(path.join(output, file))])) : {};
  const expected = artifacts(); fs.rmSync(output, { recursive: true, force: true }); fs.rmSync(diag);
  const host = spawnSync(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args], { cwd: root, encoding: 'utf8', timeout: 120000 });
  if (host.error) throw host.error;
  assert.equal(host.status, jvm.status, 'exit status');
  assert.equal(host.status, expectedStatus, 'expected project status');
  assert.ok(read(diag) === expectedDiagnostics, 'diagnostics bytes');
  const actual = artifacts(); assert.deepEqual(Object.keys(actual).sort(), Object.keys(expected).sort(), 'artifact paths');
  const failures = [];
  for (const file of Object.keys(expected)) {
    if (!actual[file].equals(expected[file])) {
      const target = path.join(directory, file.replaceAll('/', '_'));
      fs.writeFileSync(target + '.jvm', expected[file]);
      fs.writeFileSync(target + '.arkts', actual[file]);
      failures.push(file);
    }
  }
  assert.equal(failures.length, 0, `artifact byte mismatches in ${directory}: ${failures.join(', ')}`);
}
test('nested sibling and parent imports preserve nominal identity and emission', () => compareProject('nested', {
  'src/main.deal': 'import * as sub from "./sub/use"; export function main(): void { let row: sub.Row = sub.make(); }',
  'src/sub/use.deal': 'import * as peer from "./peer"; import * as parent from "../value"; export class Row { value: number; } export function make(): Row { return {value: peer.read() + parent.read()}; }',
  'src/sub/peer.deal': 'export function read(): number { return 1; }', 'src/value.deal': 'export function read(): number { return 2; }',
}));
test('slash host imports and declaration classes preserve JVM ABI', () => compareProject('host-imports', {
  'src/main.deal': 'import * as host from "host/api"; import * as types from "host/types"; export async function load(): Promise<null> { let input: types.Input = {id:"x"}; let source: host.Output = await host.read(input); return null; } export function main(): void {}',
  'host/types.d.deal': 'export class Input { id: string; }',
  'host/api.d.deal': 'import * as types from "./types"; export class Output { input: types.Input; } export function read(input: types.Input): Promise<Output>;',
}, { 'host/api': { declaration: 'host/api.d.deal' }, 'host/types': { declaration: 'host/types.d.deal' } }));
test('slash host declaration plans seed every implementation artifact', () => compareProject('host-plans', {
  'src/main.deal': 'import * as child from "./child"; export function main(): void { child.run(); }',
  'src/child.deal': 'import * as host from "platform/api"; export function run(): void { let input: host.Input = {id:"x"}; let result: number = host.read(input); }',
  'host/api.d.deal': 'export class Input { id: string; } export class Output { input: Input; } export function read(input: Input): number;',
}, { 'platform/api': { declaration: 'host/api.d.deal' } }));
test('cross-module class crossing retains both declaration locations and exact reports', () => compareProject('class-crossing', {
  'src/main.deal': 'import * as a from "./a"; import * as b from "./b"; export function main(): void { let input: a.Row = a.make(); let result: b.Row = input; }',
  'src/a.deal': 'export class Row { value: number; } export function make(): Row { return {value:1}; }',
  'src/b.deal': 'export class Row { value: number; }',
}, {}, 1));
test('host class crossing retains declaration locations across external resolvers', () => compareProject('host-class-crossing', {
  'src/main.deal': 'import * as a from "host/a"; import * as b from "host/b"; export function main(): void { let input: a.Row = {value:1}; let result: b.Row = input; }',
  'host/a.d.deal': 'export class Row { value: number; }',
  'host/b.d.deal': 'export class Row { value: number; }',
}, { 'host/a': { declaration: 'host/a.d.deal' }, 'host/b': { declaration: 'host/b.d.deal' } }, 1));
test('Deal UI generation matches frozen JVM', () => {
  const framework = Object.fromEntries(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session'].map(name => [name, read(path.join(root, '../ui/ui', name + '.deal'))]));
  const normalize = text => run('python3', ['tools/ui-parity-canon.py'], text);
  for (const name of fs.readdirSync(path.join(root, 'test/parity-ui/cases'))) {
    const directory = path.join(root, 'test/parity-ui/cases', name), viewPath = directory + '/view.dealui', dealPath = directory + '/app.deal';
    const expected = run('java', ['-cp', jvmClasses + ':build/ui-test-classes:../embedding/tools/compiler-js/target/classes', 'deal.ui.UiDumpMain', viewPath, dealPath, directory + '/pack.dealui-pack', path.join(root, '../ui')]);
    const actual = runCommand(['generate-ui', name, JSON.stringify({ viewPath, viewSource: read(viewPath), dealPath, dealSource: read(dealPath), packSpecifier: './platform-ui.dealui-pack', packSource: read(directory + '/pack.dealui-pack'), framework })]);
    assert.equal(normalize(actual), normalize(expected), name);
  }
});
