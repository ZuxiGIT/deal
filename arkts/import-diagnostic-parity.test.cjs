const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');

const classes = frozenJvmClasses();
const fixtureRoot = path.join(__dirname, '../test/conformance/frontend/modules');
const host = [process.execPath, path.join(__dirname, 'host-run.cjs')];
const jvm = ['java', '-cp', classes, 'deal.Main'];
const fixtureSource = name => fs.readFileSync(path.join(fixtureRoot, name), 'utf8')
  .replace(/^\/\/ @[^\n]*\n?/gm, '');

function project(t, entry, sources) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-import-diagnostics-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  fs.mkdirSync(path.join(dir, 'src'));
  fs.writeFileSync(path.join(dir, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
  }));
  for (const [file, text] of Object.entries(sources)) {
    fs.writeFileSync(path.join(dir, 'src', file), text);
  }
  return { dir, entry: path.join(dir, 'src', entry) };
}

function rejected(command, input, compiler) {
  const output = path.join(input.dir, compiler + '-out');
  const diagnostics = path.join(input.dir, compiler + '.json');
  const result = spawnSync(command[0], [...command.slice(1), 'compile', input.entry,
    '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics],
  { encoding: 'utf8', timeout: 120000 });
  if (result.error) throw result.error;
  assert.equal(result.status, 1, result.stderr);
  assert.equal(fs.existsSync(output), false, 'a rejected compilation must not publish');
  return fs.readFileSync(diagnostics);
}

for (const [name, companion] of [
  ['import-alias-intrinsic-name-e3008.deal', 'shadow_lib.deal'],
  ['import-alias-shadowed-by-function.deal', 'shadow_lib.deal'],
  ['missing-export.deal', 'module_extra_lib.deal'],
]) {
  test(`${name} matches frozen JVM diagnostic bytes`, t => {
    const input = project(t, name, { [name]: fixtureSource(name), [companion]: fixtureSource(companion) });
    const expected = rejected(jvm, input, 'jvm');
    const actual = rejected(host, input, 'arkts');
    assert.deepEqual(actual, expected);
  });
}

test('class metadata read uses a CLASS observation with its declaration range', t => {
  const declaration = 'class Box { value: number; }';
  const input = project(t, 'main.deal', {
    'main.deal': declaration + ' export function main(): void { let value = Box; }',
  });
  const expected = rejected(jvm, input, 'jvm');
  const actual = rejected(host, input, 'arkts');
  assert.deepEqual(actual, expected);
  const [observation] = JSON.parse(actual).diagnostics[0].evidence.names.observations.items;
  assert.equal(observation.kind, 'CLASS');
  assert.deepEqual(observation.declarationRange.offset, [0, declaration.length]);
});

test('missing qualified type with no exports matches frozen JVM diagnostic bytes', t => {
  const input = project(t, 'main.deal', {
    'main.deal': 'import * as Lib from "./dep"; function use(value: Lib.Hidden): void {} export function main(): void {}',
    'dep.deal': 'class Hidden { value: number; }',
  });
  const expected = rejected(jvm, input, 'jvm');
  const actual = rejected(host, input, 'arkts');
  assert.deepEqual(actual, expected);
  const diagnostic = JSON.parse(actual).diagnostics[0];
  assert.equal(diagnostic.operation, 'module.type');
  assert.deepEqual(diagnostic.evidence.exports.available, { items: [] });
});

test('missing-member export evidence is sorted and bounded independently of message order', t => {
  const names = Array.from({ length: 34 }, (_, index) => 'f' + String(index).padStart(2, '0'));
  const input = project(t, 'main.deal', {
    'main.deal': 'import * as Lib from "./dep"; export function main(): void { Lib.missing(); }',
    'dep.deal': names.slice().reverse().map(name => `export function ${name}(): void {}`).join('\n'),
  });
  const actual = JSON.parse(rejected(host, input, 'arkts')).diagnostics[0];
  const expected = JSON.parse(rejected(jvm, input, 'jvm')).diagnostics[0];
  // The JVM message iterates Map.copyOf keys in process-dependent order. Its
  // structured evidence, including the import range, is deterministic.
  assert.deepEqual(actual.evidence, expected.evidence);
  assert.deepEqual(actual.evidence.exports.available, {
    items: names.slice(0, 32), omitted: 2,
  });
});
