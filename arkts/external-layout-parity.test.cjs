const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
require('./host-loader.cjs');
const { projectInput } = require('./host-run.cjs');
const { inspectProjectJson, compileProjectJson } = require('./src/project/compile.ets');

const root = path.resolve(__dirname, '..');
const classes = frozenJvmClasses();
const experience = 'export class Experience { id: string; title: string; origin: string; attempts: number; }';
const value = '{id:"one", title:"Title", origin:"local", attempts:0}';
const embedding = { embedding: { declaration: 'host/embedding.d.deal' } };
const metadata = specifier => `module.exports = { Experience: { $kind: "class", $classname: "@$external/${specifier}/Experience" } };`;

test('private declaration layouts are registered in discovery and declaration order', t => {
  compareProject(t, {
    'src/main.deal': 'import * as other from "other"; import * as api from "api"; export function main(): void {}',
    'host/api.d.deal': 'class Hidden { rows: boolean[][]; } export class Public { nested: Hidden; }',
    'host/other.d.deal': 'export class Other { values: number[]; }',
    'host/unused.d.deal': 'export class Unused { value: string; }',
  }, {
    api: { declaration: 'host/api.d.deal' },
    other: { declaration: 'host/other.d.deal' },
    unused: { declaration: 'host/unused.d.deal' },
  });
});

test('a registered private declaration class is not importable', t => {
  compareProject(t, {
    'src/main.deal': 'import * as api from "api"; export function main(): void { let leak: api.Hidden; }',
    'host/api.d.deal': 'class Hidden { value: number; } export class Public { nested: Hidden; }',
  }, { api: { declaration: 'host/api.d.deal' } }, 1);
});

for (const [name, declaration] of Object.entries({
  'duplicate export then private': 'export class Public { value: number; } class Public { secret: string; }',
  'duplicate private then export': 'class Public { secret: string; } export class Public { value: number; }',
  'unknown private field': 'class Hidden { value: Missing; } export class Public { nested: Hidden; }',
  'void private field': 'class Hidden { value: void; } export class Public { nested: Hidden; }',
  'never private field': 'class Hidden { value: never[]; } export class Public { nested: Hidden; }',
  'duplicate private field': 'class Hidden { value: number; value: string; } export class Public { nested: Hidden; }',
})) test('reject malformed declaration: ' + name, t => {
  compareProject(t, {
    'src/main.deal': 'import * as api from "api"; export function main(): void {}',
    'host/api.d.deal': declaration,
  }, { api: { declaration: 'host/api.d.deal' } }, 1);
});

test('declaration and implementation checking both retain diagnostics', t => {
  compareProject(t, {
    'src/main.deal': 'import * as api from "api"; export function main(): void { let value: Missing; }',
    'host/api.d.deal': 'class Hidden { value: Absent; } export class Public { nested: Hidden; }',
  }, { api: { declaration: 'host/api.d.deal' } }, 1);
});

for (const provider of ['declaration', 'implementation']) {
  test(`direct descriptor resolves a relative ${provider} import from a declaration with or without an explicit edge`, () => {
    const descriptor = {
      languageVersion: '1.6', entryModule: 'main', moduleRootText: 'src', outputRoot: 'out',
      modules: { main: 'import * as api from "host/api"; export function main(): void {}' },
      sourceFiles: { main: 'src/main.deal' },
      externals: {
        'host/api': 'import * as types from "./types"; export class Public { nested: types.Row; }',
      },
    };
    const types = 'export class Row { value: number; }';
    const target = provider === 'declaration' ? 'host/types' : 'types';
    if (provider === 'declaration') {
      descriptor.externals[target] = types;
    } else {
      descriptor.modules[target] = types;
      descriptor.sourceFiles[target] = 'src/types.deal';
    }
    const resolved = { ...descriptor, resolvedImportTargets: {
      main: { 'host/api': 'host/api' }, 'host/api': { './types': target },
    } };
    for (const run of [compileProjectJson, inspectProjectJson]) {
      const actual = run(JSON.stringify(descriptor));
      assert.equal(actual, run(JSON.stringify(resolved)));
      assert.equal(JSON.parse(actual).diagnostics.status, 'accepted');
      assert.equal(JSON.parse(actual).internalError, null);
    }
  });
}

function run(command, args, cwd) {
  const result = spawnSync(command, args, { cwd, encoding: 'utf8', timeout: 120000,
    maxBuffer: 64 * 1024 * 1024 });
  if (result.error) throw result.error;
  return result;
}

function compareProject(t, sources, externals, status = 0, runtimeOutput = null) {
  const directory = fs.mkdtempSync('/tmp/opencode/deal-external-layout-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  for (const [file, source] of Object.entries(sources)) {
    if (file.startsWith('runtime/')) continue;
    const target = path.join(directory, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, source);
  }
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'], externals,
  }));
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  const args = ['compile', path.join(directory, 'src/main.deal'), '--backend', 'js',
    '--output', output, '--diagnostics-json', diagnostics];
  function compile(command, prefix) {
    fs.rmSync(output, { recursive: true, force: true });
    fs.rmSync(diagnostics, { force: true });
    const result = run(command, [...prefix, ...args], root);
    const artifacts = {};
    if (fs.existsSync(output)) {
      for (const file of fs.readdirSync(output, { recursive: true }).sort()) {
        const target = path.join(output, file);
        if (fs.statSync(target).isFile()) artifacts[file] = fs.readFileSync(target);
      }
    }
    assert.ok(fs.existsSync(diagnostics), 'missing compiler report: ' + result.stderr);
    // Host fixture modules follow the emitted require paths. Snapshot compiler
    // artifacts before installing fixtures, so no compiler output is rewritten.
    if (runtimeOutput !== null && result.status === 0) {
      for (const [file, source] of Object.entries(sources)) {
        if (!file.startsWith('runtime/')) continue;
        const target = path.join(output, file.substring('runtime/'.length));
        assert.ok(!fs.existsSync(target), 'fixture must not replace emitted artifact');
        fs.mkdirSync(path.dirname(target), { recursive: true });
        fs.writeFileSync(target, source);
      }
    }
    const runtime = runtimeOutput === null || result.status !== 0 ? null
      : run(process.execPath, [path.join(output, 'main.js')], directory);
    return { status: result.status, diagnostics: fs.readFileSync(diagnostics), artifacts, runtime };
  }
  const expected = compile('java', ['-cp', classes, 'deal.Main']);
  assert.equal(expected.status, status, 'frozen JVM status: ' + expected.diagnostics.toString());
  const actual = compile(process.execPath, [path.join(__dirname, 'host-run.cjs')]);
  assert.equal(actual.status, expected.status, 'compiler status');
  assert.deepEqual(actual.diagnostics, expected.diagnostics, 'diagnostic bytes');
  assert.deepEqual(actual.artifacts, expected.artifacts, 'all JS/runtime/source-map bytes');
  if (status === 1) {
    const descriptor = JSON.stringify(projectInput(path.join(directory, 'src/main.deal'), output));
    const inspected = inspectProjectJson(descriptor);
    assert.equal(inspected, compileProjectJson(descriptor), 'inspection and compile reject identically');
    const report = JSON.parse(inspected);
    assert.equal(report.internalError, null);
    assert.equal(report.modules, null);
  }
  if (runtimeOutput !== null) {
    for (const result of [expected.runtime, actual.runtime]) {
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout, runtimeOutput);
      assert.equal(result.stderr, '');
    }
    assert.equal(actual.runtime.stdout, expected.runtime.stdout, 'runtime stdout bytes');
  }
  return JSON.parse(actual.diagnostics);
}

test('external Experience parameter write/read resolves its nominal declaration layout', t => {
  compareProject(t, {
    'src/main.deal': 'import * as host from "embedding"; '
      + 'export function update(row: host.Experience): number { row.attempts = row.attempts + 1; return row.attempts; } '
      + 'export function main(): void {}',
    'host/embedding.d.deal': experience,
  }, embedding);
});

test('external Experience construction/write/read executes with the host declaration ABI', t => {
  compareProject(t, {
    'src/main.deal': 'import * as host from "embedding"; '
      + `export function main(): void { let row: host.Experience = ${value}; row.attempts = 2; `
      + 'console.log(row.id + ":" + row.title + ":" + row.origin + ":" + String(row.attempts)); }',
    'host/embedding.d.deal': experience,
    'runtime/embedding.js': metadata('embedding'),
  }, embedding, 0, 'one:Title:local:2\n');
});

test('host-returned Experience retains identity across field writes and return', t => {
  compareProject(t, {
    'src/main.deal': 'import * as host from "embedding"; '
      + 'export function update(row: host.Experience): host.Experience { row.attempts = row.attempts + 1; return row; } '
      + 'export function main(): void { let row: host.Experience = host.read(); let result: host.Experience = update(row); '
      + 'console.log(String(result.attempts)); console.log(String(host.same(row, result))); }',
    'host/embedding.d.deal': experience + ' export function read(): Experience; '
      + 'export function same(a: Experience, b: Experience): number;',
    'runtime/embedding.js': metadata('embedding')
      + '\nmodule.exports.read = () => ({$kind:"class", $classname:"@$external/embedding/Experience", '
      + 'id:"host", title:"Host", origin:"remote", attempts:3});\n'
      + 'module.exports.same = (a, b) => a === b ? 1 : 0;',
  }, embedding, 0, '4\n1\n');
});

test('external field writes revalidate the complete required host layout', t => {
  compareProject(t, {
    'src/main.deal': 'import * as host from "embedding"; '
      + `export function main(): void { let row: host.Experience = ${value}; host.damage(row); `
      + 'try { row.attempts = 2; console.log("unexpected"); } catch (error) { console.log("rejected"); } }',
    'host/embedding.d.deal': experience + ' export function damage(row: Experience): void;',
    'runtime/embedding.js': metadata('embedding') + '\nmodule.exports.damage = row => { delete row.title; };',
  }, embedding, 0, 'rejected\n');
});

test('slash and dotted external specifiers keep distinct same-spelled class layouts', t => {
  compareProject(t, {
    'src/main.deal': 'import * as a from "host/left"; import * as b from "host.right"; '
      + 'export function main(): void { let first: a.Experience = {attempts:1}; '
      + 'let second: b.Experience = {attempts:"one"}; first.attempts = 2; second.attempts = "two"; '
      + 'console.log(String(first.attempts)); console.log(second.attempts); }',
    'host/slash.d.deal': 'export class Experience { attempts: number; }',
    'host/dot.d.deal': 'export class Experience { attempts: string; }',
    'runtime/host/left.js': metadata('host/left'),
    'runtime/host/right.js': metadata('host.right'),
  }, { 'host/left': { declaration: 'host/slash.d.deal' }, 'host.right': { declaration: 'host/dot.d.deal' } },
  0, '2\ntwo\n');
});

test('a same-spelled local class cannot mask the external declaring layout', t => {
  compareProject(t, {
    'src/main.deal': 'import * as host from "embedding"; class Experience { attempts: string; } '
      + 'export function main(): void { let local: Experience = {attempts:"local"}; '
      + `let remote: host.Experience = ${value}; remote.attempts = 8; local.attempts = "changed"; `
      + 'console.log(String(remote.attempts)); console.log(local.attempts); }',
    'host/embedding.d.deal': experience,
    'runtime/embedding.js': metadata('embedding'),
  }, embedding, 0, '8\nchanged\n');
});

test('compiled provider field writes use shared declaring layouts', t => {
  compareProject(t, {
    'src/main.deal': 'import * as data from "./data"; '
      + 'export function main(): void { let row: data.Experience = data.read(); row.attempts = 9; '
      + 'console.log(String(row.attempts)); }',
    'src/data.deal': experience + ` export function read(): Experience { return ${value}; }`,
  }, {}, 0, '9\n');
});

test('external fields referencing another provider use the declaring annotation context', t => {
  compareProject(t, {
    'src/main.deal': 'import * as api from "host/api"; import * as types from "host/types"; '
      + 'export function update(box: api.Box): number { box.item.attempts = 2; return box.item.attempts; } '
      + `export function main(): void { let row: types.Experience = ${value}; `
      + 'let box: api.Box = {item:row}; box.item = row; console.log(String(update(box))); }',
    'host/api.d.deal': 'import * as types from "./types"; export class Box { item: types.Experience; }',
    'host/types.d.deal': experience,
    'runtime/host/api.js': 'module.exports = {Box: {$kind:"class", $classname:"@$external/host/api/Box"}};',
    'runtime/host/types.js': metadata('host/types'),
  }, { 'host/api': { declaration: 'host/api.d.deal' }, 'host/types': { declaration: 'host/types.d.deal' } },
  0, '2\n');
});

test('same-shaped external classes reject provider crossing with declaration evidence', t => {
  const report = compareProject(t, {
    'src/main.deal': 'import * as a from "host/a"; import * as b from "host/b"; '
      + `export function main(): void { let row: a.Experience = ${value}; let other: b.Experience = row; }`,
    'host/a.d.deal': experience,
    'host/b.d.deal': experience,
  }, { 'host/a': { declaration: 'host/a.d.deal' }, 'host/b': { declaration: 'host/b.d.deal' } }, 1);
  assert.equal(report.diagnostics[0].reason, 'type.class-provider');
  assert.ok(report.diagnostics[0].notes.length >= 2);
});

for (const [name, literal] of [
  ['missing required field', '{id:"one", title:"Title", origin:"local"}'],
  ['unknown field', '{id:"one", title:"Title", origin:"local", attempts:0, extra:true}'],
  ['wrong field type', '{id:"one", title:"Title", origin:"local", attempts:"zero"}'],
]) {
  test(`external construction ${name} retains exact shape diagnostics and notes`, t => {
    const report = compareProject(t, {
      'src/main.deal': `import * as host from "embedding"; export function main(): void { let row: host.Experience = ${literal}; }`,
      'host/embedding.d.deal': experience,
    }, embedding, 1);
    assert.ok(report.diagnostics.length > 0);
    assert.ok(report.diagnostics[0].evidence.construction.declarationRange);
    if (name !== 'unknown field') assert.ok(report.diagnostics[0].notes.length > 0);
  });
}
