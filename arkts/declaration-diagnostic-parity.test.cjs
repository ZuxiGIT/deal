const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
require('./host-loader.cjs');
const { projectInput, diagnosticBytes } = require('./host-run.cjs');
const { compileProjectJson, inspectProjectJson } = require('./src/project/compile.ets');
const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');

const fixtures = [
  { name: 'declaration entry fails before main validation', entry: 'src/entry.d.deal',
    sources: { 'src/entry.d.deal': '\n1 + 2;\n' }, codes: ['E7001'] },
  { name: 'relative declaration cannot export an executable body',
    sources: { 'src/main.deal': 'import * as p from "./dep"; export function main(): void {}',
      'src/dep.d.deal': 'export function read(): number { return 1; }' }, codes: ['E7001'] },
  { name: 'registered declaration fails before main validation',
    externals: { api: { declaration: 'host/api.d.deal' } },
    sources: { 'src/main.deal': 'import * as api from "api";',
      'host/api.d.deal': '1 + 2;\nexport function read(): number { return 1; }' },
    codes: ['E7001', 'E7001'] },
  { name: 'module shape failures precede declaration checks',
    externals: { api: { declaration: 'host/api.d.deal' } },
    sources: { 'src/main.deal': 'import * as api from "api"; export function main(): void {}',
      'host/api.d.deal': '1 + 2;\nexport function read(): number;\nimport * as peer from "./peer";',
      'host/peer.d.deal': 'export function read(): number;' }, codes: ['E1048'] },
  { name: 'valid registered declaration leaves main validation intact',
    externals: { api: { declaration: 'host/api.d.deal' } },
    sources: { 'src/main.deal': 'import * as api from "api";',
      'host/api.d.deal': 'export function read(): number;' }, codes: ['E2012'] },
];

for (const fixture of fixtures) {
  test(fixture.name, t => {
    const project = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-declaration-diagnostics-'));
    t.after(() => fs.rmSync(project, { recursive: true, force: true }));
    fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
      languageVersion: '1.6', backend: 'js', moduleRoots: ['src'], externals: fixture.externals || {},
    }));
    for (const [file, text] of Object.entries(fixture.sources)) {
      const target = path.join(project, file);
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.writeFileSync(target, text);
    }
    const entry = path.join(project, fixture.entry || 'src/main.deal');
    const output = path.join(project, 'out');
    const diagnostic = path.join(project, 'diagnostics.json');
    const args = ['compile', entry, '--backend', 'js', '--output', output,
      '--diagnostics-json', diagnostic];
    const compile = (command, prefix) => {
      const result = spawnSync(command, [...prefix, ...args], { cwd: root, encoding: 'utf8', timeout: 120000 });
      if (result.error) throw result.error;
      assert.equal(result.status, 1, result.stderr);
      assert.ok(!fs.existsSync(output), 'rejected project publishes no artifacts');
      const bytes = fs.readFileSync(diagnostic);
      fs.rmSync(diagnostic);
      return bytes;
    };
    const expected = compile('java', ['-cp', classes, 'deal.Main']);
    assert.deepEqual(JSON.parse(expected).diagnostics.map(item => item.code), fixture.codes);
    const actual = compile(process.execPath, [path.join(root, 'arkts/host-run.cjs')]);
    assert.deepEqual(actual, expected, 'compiler diagnostics match frozen JVM bytes');
    const report = inspectProjectJson(JSON.stringify(projectInput(entry, output)));
    assert.equal(JSON.parse(report).internalError, null);
    assert.equal(JSON.parse(report).modules, null);
    assert.equal(diagnosticBytes(report), expected.toString('utf8'), 'inspection preserves the same diagnostics');
  });
}

test('partial external source map falls back for a prototype-named specifier', () => {
  const descriptor = {
    languageVersion: '1.6', moduleRootText: 'src', outputRoot: 'out', entryModule: 'main',
    modules: { main: 'import * as host from "constructor";' },
    sourceFiles: { main: 'src/main.deal' },
    externals: { constructor: '1 + 2;' },
  };
  const expected = compileProjectJson(JSON.stringify(descriptor));
  const input = JSON.stringify({ ...descriptor, externalSourceFiles: {} });
  assert.equal(compileProjectJson(input), expected);
  assert.equal(inspectProjectJson(input), expected);
  const report = JSON.parse(expected);
  assert.equal(report.internalError, null);
  assert.equal(report.modules, null);
  assert.deepEqual(report.diagnostics.diagnostics.map(item => item.code), ['E7001']);
  assert.equal(report.diagnostics.files[0].file, 'constructor.d.deal');
});
