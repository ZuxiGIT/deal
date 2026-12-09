const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { compileProjectJson, compileProjectWithCheckpointJson, inspectProjectJson } = require('./src/project/compile.ets');
const { renderCheckpointInventory } = require('./src/dealui/checkpoint-inventory.ets');
const { projectInput } = require('./host-run.cjs');

const compilerRoot = path.resolve(__dirname, '..');
const core = process.env.DEAL_UI_CHECKPOINT_CORE_CLASSES;
const ui = process.env.DEAL_UI_CHECKPOINT_UI_CLASSES;
assert.ok(core && ui, 'Set DEAL_UI_CHECKPOINT_{CORE_CLASSES,UI_CLASSES} to the actual JVM oracle classes');
const jvm = [core, ui].join(path.delimiter);

function checkProject(project) {
  const entry = path.join(project, 'src/main.deal');
  const output = path.join(project, 'output');
  const expected = spawnSync('java', ['-Ddeal.home=' + compilerRoot, '-cp', jvm,
    'deal.ui.UiCheckpointCompiler', entry, output, path.join(project, 'diagnostics.json')],
  { encoding: 'utf8', timeout: 60000 });
  assert.ifError(expected.error);
  assert.equal(expected.status, 0, expected.stdout + expected.stderr);
  const descriptor = projectInput(entry, output);
  assert.equal(descriptor.diagnosticsJson, undefined);
  const input = JSON.stringify(descriptor);
  const legacy = compileProjectJson(input);
  const compiled = JSON.parse(compileProjectWithCheckpointJson(input));
  assert.equal(compiled.internalError, null);
  assert.equal(compiled.diagnostics.status, 'accepted');
  assert.ok(compiled.modules.length > 0);
  const { checkpointSchemaJs, ...ordinary } = compiled;
  assert.equal(JSON.stringify(ordinary), legacy, 'no change to legacy report or artifacts');
  assert.equal(compiled.modules.some(m => m.sourcePath === 'checkpoint-schema.js'), false);
  assert.equal(compileProjectJson(input), legacy);
  assert.equal(Object.hasOwn(JSON.parse(inspectProjectJson(input)), 'checkpointSchemaJs'), false);
  const oracle = fs.readFileSync(path.join(output, 'checkpoint-schema.js'), 'utf8');
  assert.equal(checkpointSchemaJs, oracle);
  return oracle;
}

function makeProject(t, files, externals = {}) {
  const project = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-ui-checkpoint-'));
  t.after(() => fs.rmSync(project, { recursive: true, force: true }));
  for (const [relative, source] of Object.entries(files)) {
    const file = path.join(project, relative);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, source);
  }
  fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'], externals,
  }));
  return project;
}

test('JVM checkpoint bytes agree for layouts and op-only descriptors in dependency order', t => {
  const project = makeProject(t, {
    'src/model.deal': `export class State {
  nested: (number | null)[][];
  maybe?: string | null;
  onlyUndefined: string | undefined;
  labels: Record<string, string>;
  callback: (values: readonly boolean[]) => string[];
}
function map(values: readonly boolean[]): string[] { return []; }
export function initial(): State { return {nested: [], onlyUndefined: undefined, labels: {}, callback: map}; }
`,
    'src/main.deal': `import * as model from './model';
export function main(): void {
  let state: model.State = model.initial();
  let opOnly: readonly (boolean | undefined)[] = [];
  let dictionary: Record<string, unknown> = {};
}
`,
  });
  const checkpoint = checkProject(project);
  assert.match(checkpoint, /"elements":\["\[\?number\]","\?number","boolean","string","!boolean","unknown"\]/);
  assert.match(checkpoint, /"records":\["record","record\[string\]"\]/);
  assert.match(checkpoint, /"descriptor":"\(readonly\[boolean\]\)->\[string\]"/);
});

test('checkpoint projection requires a lowered implementation project', () => {
  assert.throws(() => renderCheckpointInventory(new Map(), new Map()), /requires a lowered implementation project/);
});

test('checkpoint schema follows discovery order and includes private host layouts', t => {
  const project = makeProject(t, {
    'src/main.deal': `import * as second from 'host/second';
import * as first from 'host/first';
class State { rows: boolean[]; }
export function main(): void { let state: State = {rows: []}; }
`,
    'first.d.deal': 'class Hidden { rows: (number | null)[][]; } export class First { nested: Hidden; }\n',
    'second.d.deal': 'export class Second { rows: string[][]; }\n',
    'unused.d.deal': 'export class Unused { rows: number[]; }\n',
  }, {
    'host/first': { declaration: 'first.d.deal' },
    'host/second': { declaration: 'second.d.deal' },
    'host/unused': { declaration: 'unused.d.deal' },
  });
  const checkpoint = checkProject(project);
  assert.match(checkpoint, /"elements":\["\[string\]","string","\[\?number\]","\?number","boolean","unknown"\]/);
  assert.match(checkpoint, /"@\$external\/host\/first\/Hidden":\[/);
  assert.match(checkpoint, /"descriptor":"@\$external\/host\/first\/Hidden"/);
  assert.doesNotMatch(checkpoint, /Unused|@@\$external/);
});

test('rejected and malformed projects do not publish a schema', () => {
  const rejected = JSON.stringify({
    languageVersion: '1.6', moduleRootText: 'src', outputRoot: 'out', entryModule: 'main',
    modules: { main: 'export function main(): void { let value: Missing; }' },
    sourceFiles: { main: 'src/main.deal' }, externals: {},
  });
  for (const input of [rejected, '{']) {
    const report = compileProjectWithCheckpointJson(input);
    assert.equal(report, compileProjectJson(input));
    assert.equal(Object.hasOwn(JSON.parse(report), 'checkpointSchemaJs'), false);
    assert.equal(JSON.parse(report).modules, null);
  }
});

test('the opt-in schema does not shadow a compiled implementation', () => {
  const input = JSON.stringify({
    languageVersion: '1.6', moduleRootText: 'src', outputRoot: 'out', entryModule: 'checkpoint-schema',
    modules: { 'checkpoint-schema': 'export function main(): void {}' },
    sourceFiles: { 'checkpoint-schema': 'src/checkpoint-schema.deal' }, externals: {},
  });
  assert.equal(JSON.parse(compileProjectJson(input)).diagnostics.status, 'accepted');
  const checkpoint = JSON.parse(compileProjectWithCheckpointJson(input));
  assert.equal(checkpoint.modules, null);
  assert.match(checkpoint.internalError, /checkpoint-schema.js conflicts with an implementation artifact/);
  assert.equal(Object.hasOwn(checkpoint, 'checkpointSchemaJs'), false);
});
