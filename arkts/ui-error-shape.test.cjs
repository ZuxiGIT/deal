const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const test = require('node:test');
require('./host-loader.cjs');
const { generateUiWire } = require('./src/dealui/generate-ui.ets');
const { compileProjectJson } = require('./src/project/compile.ets');

// Supply the current Deal UI checkout without rewriting its framework sources.
const frameworkRoot = process.env.DEAL_UI_ROOT || path.resolve(__dirname, '../../ui');
const framework = new Map(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session']
  .map(name => [name, fs.readFileSync(path.join(frameworkRoot, 'ui', name + '.deal'), 'utf8')]));
const pack = `export class Props { onClick?: Action; }
export component Button(props: Props): View { event onClick; }`;
const view = body => `import * as app from "./app";
import * as ui from "./test.dealui-pack";
// @ui-root
export view Main(state: app.State): View { ${body} }`;
const state = `export class State { count: number; }
export function initialState(): State { return { count: 0 }; }`;
const logic = `${state}
export class Go {}
export class Done {}
export class EffectCommand { operation: string; key: string; delayMillis: number; cancellationMode: string; }
// @ui-update
export function go(state: State, action: Go): State { return { count: state.count + 1 }; }
// @ui-update
export function done(state: State, action: Done): State { return state; }
// @ui-effect
export async function effect(state: State, action: Go): Promise<Done> { return {}; }
// @ui-effect-policy
export function policy(state: State, action: Go): EffectCommand {
  return { operation: "start", key: "test", delayMillis: 0, cancellationMode: "none" };
}
// @ui-effect-failure
export function failure(state: State, action: Go, message: string): Done { return {}; }`;

function generate(deal, body = 'ui.Button(onClick: action app.Go {})') {
  const result = JSON.parse(generateUiWire('/app/src/view.dealui', view(body), '/app/src/app.deal',
    deal, './test.dealui-pack', pack, framework));
  assert.equal(result.internalError, null);
  assert.deepEqual(result.diagnostics, []);
  assert.equal(typeof result.source, 'string');
  return result;
}

function compile(deal, generated, runner = 'export function main(): void {}', entryModule = 'runner') {
  assert.ok(generated.source.endsWith('export function main(): void { return; }\n'));
  const modules = { app: deal + generated.augmentation, generated: generated.source, runner };
  return JSON.parse(compileProjectJson(JSON.stringify({
    languageVersion: '1.6', moduleRootText: 'src', outputRoot: 'out', entryModule, modules,
    sourceFiles: Object.fromEntries(Object.keys(modules).map(name => [name, '/app/src/' + name + '.deal'])),
    externals: {},
  })));
}

function accepted(result) {
  assert.equal(result.internalError, null);
  assert.equal(result.profile, 'DEAL_V1_6');
  assert.equal(result.diagnostics.version, 3);
  assert.equal(result.diagnostics.status, 'accepted', JSON.stringify(result.diagnostics));
  assert.deepEqual(result.diagnostics.diagnostics, []);
  assert.equal(result.modules.length, 3);
}

function execute(t, result, entryModule = null) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-ui-error-shape-'));
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  for (const artifact of result.modules) {
    const target = path.join(directory, artifact.sourcePath);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, artifact.js);
  }
  fs.mkdirSync(path.join(directory, 'deal'), { recursive: true });
  fs.copyFileSync(path.join(__dirname, '../deal/runtime.js'), path.join(directory, 'deal/runtime.js'));
  const args = entryModule === null ? ['-e', `
    const rt = require('./deal/runtime.js');
    rt.invokeAsyncExport(require('./runner.js'), 'check', 'void').then(result => {
      if (!result.$ok) { console.error(JSON.stringify(result)); process.exitCode = 1; }
    });
  `] : [entryModule + '.js'];
  const run = spawnSync(process.execPath, args, { cwd: directory, encoding: 'utf8', timeout: 30000 });
  assert.ifError(run.error);
  assert.equal(run.status, 0, run.stderr);
  assert.equal(run.stderr, '');
  return run.stdout;
}

test('all generated action guards emit v1.6 Error fields and compile with current framework bytes', () => {
  const generated = generate(logic);
  const guards = [...generated.source.matchAll(/throw \{ name: "(UI300[124])", message: "([^"]+)" \}/g)]
    .map(match => [match[1], match[2]]);
  assert.deepEqual(guards, [
    ['UI3004', 'Malformed nominal action'],
    ['UI3002', 'Missing nominal action'],
    ['UI3002', 'Missing nominal action'],
    ['UI3001', 'Unknown closed action'],
    ['UI3002', 'Missing nominal action'],
    ['UI3002', 'Missing action'],
    ['UI3002', 'Missing action'],
  ]);
  assert.doesNotMatch(generated.source, /throw\s*\{\s*code:/);
  accepted(compile(logic, generated));
  // The empty action set takes the generator's separate unconditional UI3001 arm.
  const noActions = generate(state, 'ui.Button()');
  assert.match(noActions.source, /\n  throw \{ name: "UI3001", message: "Unknown closed action" \};\n/);
  accepted(compile(state, noActions));
});

test('unmodified generated source is a valid selected v1.6 entry and executes successfully', t => {
  const generated = generate(logic);
  const result = compile(logic, generated, 'export function main(): void {}', 'generated');
  accepted(result);
  const artifact = result.modules.find(module => module.modulePath === 'generated');
  assert.match(artifact.js, /if \(\$require.main === \$module\)/);
  assert.equal(execute(t, result, 'generated'), '');
});

test('generated failures are nominal Errors with preserved name, message and rethrow identity', t => {
  const deal = logic;
  const generated = generate(deal);
  const runner = `import * as app from "./app";
import * as ui from "./generated";
function report(e: unknown): void {
  if (e instanceof Error) {
    console.log(e.name + ":" + e.message);
    try { throw e; } catch (again) { if (again === e) { console.log("same Error"); } else { console.log("different Error"); } }
  } else { console.log("not an Error"); }
}
export function main(): void {}
export async function check(): Promise<void> {
  let state: app.State = app.initialState();
  let action: ui.UiAction = { slot: 0, nominal0: {} };
  let next: app.State = ui.nextState(state, action);
  console.log(String(next.count));
  let completed: ui.UiAction = await ui.bridgeEffect0(state, action);
  ui.validateAction(completed);
  console.log("completion accepted");
  let malformed: ui.UiAction = { slot: -1 };
  try { ui.validateAction(malformed); } catch (e) { report(e); }
  let ambiguous: ui.UiAction = { slot: 0, nominal0: {}, nominal1: {} };
  try { ui.validateAction(ambiguous); } catch (e) { report(e); }
  try { await ui.bridgeEffect0(state, malformed); } catch (e) { report(e); }
  try { ui.bridgeEffectFailure0(state, malformed, "failed"); } catch (e) { report(e); }
}`;
  const result = compile(deal, generated, runner);
  accepted(result);
  assert.equal(execute(t, result), '1\ncompletion accepted\n'
    + 'UI3004:Malformed nominal action\nsame Error\n'.repeat(2)
    + 'UI3002:Missing action\nsame Error\n'.repeat(2));
});

test('obsolete code-only Error literals remain rejected by the v1.6 descriptor', () => {
  const deal = logic;
  const generated = generate(deal);
  const obsolete = { ...generated, source: generated.source.replace(/throw \{ name: "UI300([124])"/g, 'throw { code: "UI300$1"') };
  const result = compile(deal, obsolete);
  assert.equal(result.internalError, null);
  assert.equal(result.profile, 'DEAL_V1_6');
  assert.equal(result.diagnostics.status, 'rejected');
  assert.equal(result.modules, null);
  assert.deepEqual(result.diagnostics.diagnostics.map(d => d.code), Array(7).fill(['E4001', 'E4002']).flat());
});
