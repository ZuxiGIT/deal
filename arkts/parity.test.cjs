const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs'), os = require('node:os'), path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { runCommand } = require('./src/main.ets');
const { checkSource } = require('./src/checker/checker-driver.ets');
const { DiagnosticStructuredOutput } = require('./src/diagnostics/diagnostic-structured-output.ets');
const { main: compileHost } = require('./host-run.cjs');
const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(file, 'utf8');
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-native-parity-'));
function run(command, args, input) {
  const result = spawnSync(command, args, { cwd: root, input, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000 });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, result.stderr);
  return result.stdout;
}
for (const [command, directory, klass] of [['lex', 'lexer', 'LexerDumpMain'], ['parse', 'parser', 'ParserDumpMain'], ['check', 'checker', 'CheckDumpMain']]) {
  test(`${directory} corpus matches frozen JVM`, () => {
    const cases = path.join(root, 'test/parity', directory, 'cases');
    for (const name of fs.readdirSync(cases).filter(f => f.endsWith('.deal'))) {
      const source = read(path.join(cases, name));
      assert.equal(runCommand([command, name, source]), run('java', ['-cp', 'build:build/test-classes', 'deal.parity.' + klass, name, source]).replace(/\n$/, ''), name);
    }
  });
}
test('frontend conformance diagnostics match frozen JVM', () => {
  const directory = path.join(root, 'test/conformance/frontend');
  const files = fs.readdirSync(directory, { recursive: true }).filter(f => f.endsWith('.deal')).sort();
  const failures = [];
  for (const name of files) {
    const source = read(path.join(directory, name)).replace(/^\/\/ @(?:spec|description|expected|features):[^\n]*\n?/gm, '');
    const expected = run('java', ['-cp', 'build:build/test-classes', 'deal.arkts.test.FrontendOracle', name, source]);
    let actual;
    try { actual = DiagnosticStructuredOutput.toJson(checkSource(source, name).diagnostics); } catch (error) { actual = 'INTERNAL ERROR: ' + error.stack; }
    if (actual !== expected) {
      failures.push(name);
      const file = path.join(work, name.replaceAll('/', '_'));
      fs.writeFileSync(file + '.jvm', expected); fs.writeFileSync(file + '.arkts', actual);
    }
  }
  assert.equal(failures.length, 0, `${failures.length}/${files.length} mismatches; dumps in ${work}\n${failures.join('\n')}`);
});
function compareProject(name, sources, externals = {}) {
  const directory = path.join(work, name);
  for (const [file, source] of Object.entries(sources)) { const target = path.join(directory, file); fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, source); }
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({ languageVersion: '1.5', backend: 'js', moduleRoots: ['src'], externals }));
  const entry = path.join(directory, 'src/main.deal'), output = path.join(directory, 'out'), diag = path.join(directory, 'diag.json');
  run('java', ['-cp', 'build', 'deal.Main', 'compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diag]);
  const expectedDiagnostics = read(diag);
  const artifacts = () => Object.fromEntries(fs.readdirSync(output, { recursive: true }).filter(f => fs.statSync(path.join(output, f)).isFile()).map(file => [file, read(path.join(output, file))]));
  const expected = artifacts(); fs.rmSync(output, { recursive: true }); fs.rmSync(diag);
  compileHost(['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diag]);
  assert.equal(read(diag), expectedDiagnostics, 'diagnostics');
  const actual = artifacts(); assert.deepEqual(Object.keys(actual).sort(), Object.keys(expected).sort(), 'artifact paths');
  for (const file of Object.keys(expected)) assert.equal(actual[file], expected[file], file);
}
test('nested sibling and parent imports preserve nominal identity and emission', () => compareProject('nested', {
  'src/main.deal': 'import * as sub from "./sub/use"; export function main(): null { let row: sub.Row = sub.make(); return null; }',
  'src/sub/use.deal': 'import * as peer from "./peer"; import * as parent from "../value"; export class Row { value: number; } export function make(): Row { return {value: peer.read() + parent.read()}; }',
  'src/sub/peer.deal': 'export function read(): number { return 1; }', 'src/value.deal': 'export function read(): number { return 2; }',
}));
test('slash host imports and declaration classes preserve JVM ABI', () => compareProject('host-imports', {
  'src/main.deal': 'import * as host from "host/api"; import * as types from "host/types"; export async function load(): Promise<null> { let input: types.Input = {id:"x"}; let source: host.Output = await host.read(input); return null; } export function main(): null { return null; }',
  'host/types.d.deal': 'export class Input { id: string; }',
  'host/api.d.deal': 'import * as types from "./types"; export class Output { input: types.Input; } export function read(input: types.Input): Promise<Output>;',
}, { 'host/api': { declaration: 'host/api.d.deal' }, 'host/types': { declaration: 'host/types.d.deal' } }));
test('Deal UI generation matches frozen JVM', () => {
  const framework = Object.fromEntries(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session'].map(name => [name, read(path.join(root, '../ui/ui', name + '.deal'))]));
  const normalize = text => run('python3', ['tools/ui-parity-canon.py'], text);
  for (const name of fs.readdirSync(path.join(root, 'test/parity-ui/cases'))) {
    const directory = path.join(root, 'test/parity-ui/cases', name), viewPath = directory + '/view.dealui', dealPath = directory + '/app.deal';
    const expected = run('java', ['-cp', 'build:build/ui-test-classes:../embedding/tools/compiler-js/target/classes', 'deal.ui.UiDumpMain', viewPath, dealPath, directory + '/pack.dealui-pack', path.join(root, '../ui')]);
    const actual = runCommand(['generate-ui', name, JSON.stringify({ viewPath, viewSource: read(viewPath), dealPath, dealSource: read(dealPath), packSpecifier: './platform-ui.dealui-pack', packSource: read(directory + '/pack.dealui-pack'), framework })]);
    assert.equal(normalize(actual), normalize(expected), name);
  }
});
