const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { generateUiChecked, generateUi, UiGenerationSources } = require('./src/dealui/generate-ui.ets');
const { UiDiagnostic } = require('./src/dealui/diagnostic.ets');
const { compileProjectJson } = require('./src/project/compile.ets');

const frameworkRoot = process.env.DEAL_UI_ROOT || path.resolve(__dirname, '../../ui');
const framework = new Map(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session']
  .map(name => [name, fs.readFileSync(path.join(frameworkRoot, 'ui', name + '.deal'), 'utf8')]));
const pack = 'export class Props { onClick?: Action; }\n'
  + 'export component Button(props: Props): View { event onClick; }';
const view = body => `import * as app from "./app";
import * as ui from "./test.dealui-pack";
// @ui-root
export view Main(state: app.State): View { ${body} }`;
const state = 'export class State { value: number; }\n'
  + 'export function initialState(): State { return {value: 3}; }\n';
const handler = '// @ui-update\n'
  + 'export function update(state: State, action: Go): State { return state; }\n';
const defaultView = view('ui.Button(onClick: action app.Go {})');
const completion = '// @ui-effect\n'
  + 'export async function finish(state: State, action: Go): Promise<Done> { throw {name:"Unused",message:"Not invoked"}; }\n'
  + '// @ui-update\nexport function apply(state: State, action: Done): State { return state; }\n';
const checkLines = source => source.split('\n').filter(line => /^export function check(?:HandlerCount|Action_)/.test(line));

function context(app, dependencies = [], imports = [], declarations = []) {
  const frameworkModules = new Map([...framework.keys()].map(name => [name, `ui/${name}.deal`]));
  const sources = new Map([['app.deal', app], ...dependencies]);
  for (const [name, text] of framework) sources.set(frameworkModules.get(name), text);
  const targets = new Map([...sources.keys()].map(id => [id, new Map()]));
  targets.get('ui/reconcile.deal').set('./core', 'ui/core.deal');
  for (const [from, raw, target] of imports) targets.get(from).set(raw, target);
  return new UiGenerationSources(sources, targets, frameworkModules, new Map(declarations));
}

function generate(inputs, source = defaultView) {
  return generateUiChecked('app.dealui', source, 'app.deal', './test.dealui-pack', pack, inputs);
}

function compile(app, result, externals = {}) {
  const report = JSON.parse(compileProjectJson(JSON.stringify({
    languageVersion: '1.6', moduleRootText: 'src', outputRoot: 'out', entryModule: 'entry',
    modules: { app: app.replaceAll('// @ui-', '//  ui-') + result.augmentation, entry: result.source },
    sourceFiles: { app: 'app.deal', entry: 'entry.deal' }, externals,
  })));
  assert.equal(report.internalError, null);
  assert.equal(report.diagnostics.status, 'accepted', JSON.stringify(report.diagnostics));
  assert.ok(report.modules);
}

test('zero handlers generates the count only; legacy generation is unaffected', () => {
  const body = view('ui.Button()');
  const result = generate(context(state), body);
  assert.deepEqual(result.diagnostics, []);
  const generated = result.generated;
  const legacy = generateUi('app.dealui', body, 'app.deal', state, './test.dealui-pack', pack, framework);
  const lines = checkLines(generated.source);
  assert.deepEqual(lines, ['export function checkHandlerCount(): number { return 0; }']);
  assert.equal(generated.source.replace(lines[0] + '\n', ''), legacy.source);
  assert.equal(generated.augmentation, legacy.augmentation);
  compile(state, generated);
});

// Every flattened unit can contain a core edge, not just reconcile. The
// alternate provider has a member absent from the canonical core, so both
// the checked source and the flattened provider choice are observable.
for (const module of ['store', 'actions', 'effects', 'interaction', 'reconcile', 'session']) {
  test(`flattened ${module} requires the same checked core provider`, () => {
    const inputs = context(state, [['alternate/core.deal', framework.get('core')
      + '\nexport function frameworkMarker(): number { return 11; }\n']]);
    const id = inputs.frameworkModules.get(module);
    let source = inputs.sources.get(id);
    if (module !== 'reconcile') source = 'import * as core from "./core";\n\n' + source;
    inputs.sources.set(id, source
      + '\nexport function frameworkConsumer(): number { return core.frameworkMarker(); }\n');
    inputs.importTargets.get(id).set('./core', 'alternate/core.deal');
    const body = view('ui.Button()');
    assert.throws(() => generate(inputs, body), error => error.message ===
      `Inconsistent flattened framework import: ${id} -> ./core resolves to alternate/core.deal, expected ui/core.deal`);
    inputs.frameworkModules.set('core', 'alternate/core.deal');
    // Reconcile already has an import even when the added edge is elsewhere.
    inputs.importTargets.get('ui/reconcile.deal').set('./core', 'alternate/core.deal');
    const result = generate(inputs, body);
    assert.deepEqual(result.diagnostics, []);
    assert.match(result.generated.source, /function frameworkConsumer\(\): number \{ return frameworkMarker\(\); \}/);
    compile(state, result.generated);
  });
}

test('checked but unsupported framework imports refuse the flattened layout', () => {
  const inputs = context(state, [['extra.deal', 'export function value(): number { return 4; }']]);
  const id = inputs.frameworkModules.get('session');
  inputs.sources.set(id, 'import * as extra from "./extra";\n\n' + inputs.sources.get(id));
  inputs.importTargets.get(id).set('./extra', 'extra.deal');
  assert.throws(() => generate(inputs, view('ui.Button()')),
    /Unsupported flattened framework import: ui\/session.deal -> \.\/extra/);
});

test('flattened namespace references require adjacent tokens on both sides of the dot', () => {
  const inputs = context(state);
  const core = inputs.frameworkModules.get('core');
  inputs.sources.set(core, inputs.sources.get(core)
    + '\nexport function frameworkMarker(): number { return 11; }\n');
  const id = inputs.frameworkModules.get('reconcile');
  const reconcile = inputs.sources.get(id);
  const body = view('ui.Button()');
  const adjacent = 'export function frameworkConsumer(node: core.ViewNode): string {\n'
    + '  return `${core.frameworkMarker()}`;\n}\n';
  inputs.sources.set(id, reconcile + '\n' + adjacent);
  const result = generate(inputs, body);
  assert.deepEqual(result.diagnostics, []);
  assert.match(result.generated.source, /function frameworkConsumer\(node: ViewNode\)/);
  assert.match(result.generated.source, /\$\{frameworkMarker\(\)\}/);
  compile(state, result.generated);

  const variants = [
    'export function frameworkConsumer(): number { return core .frameworkMarker(); }',
    'export function frameworkConsumer(): number { return core/* before */.frameworkMarker(); }',
    'export function frameworkConsumer(): number { return core. frameworkMarker(); }',
    'export function frameworkConsumer(): number { return core.// after\nframeworkMarker(); }',
    'export function frameworkConsumer(): number { return (core).frameworkMarker(); }',
    adjacent.replace('core.ViewNode', 'core./* type */ViewNode'),
    adjacent.replace('core.frameworkMarker', 'core /* template */ .frameworkMarker'),
  ];
  for (const variant of variants) {
    inputs.sources.set(id, reconcile + '\n' + variant + '\n');
    assert.throws(() => generate(inputs, body),
      /Unsupported flattened framework namespace reference: ui\/reconcile\.deal:\d+:\d+ \(core\)/,
      variant);
  }
});

test('completion sampling respects presence, outer qualifiers, and required siblings', () => {
  const app = state + 'export class Go {}\n'
    + 'export class Leaf { note?: string | null; next?: Leaf; value: unknown; }\n'
    + 'export class Done { first: Leaf; second: Leaf; rows: (string | null)[]; '
    + 'empty: string[] | null; maybe: readonly string[] | undefined; both: null | undefined; }\n'
    + handler + completion;
  const result = generate(context(app));
  assert.deepEqual(result.diagnostics, []);
  assert.deepEqual(checkLines(result.generated.source), [
    'export function checkHandlerCount(): number { return 2; }',
    'export function checkAction_0(): UiAction { return {slot: -1, nominal0: {}}; }',
    'export function checkAction_1(): UiAction { return {slot: -1, nominal1: '
      + '{first: {value: null}, second: {value: null}, rows: [], empty: null, maybe: undefined, both: null}}; }',
  ]);
  compile(app, result.generated);
});

test('required recursion fails without emitting fabricated actions', () => {
  const app = state + 'export class Go {}\nexport class Done { next: Done; }\n' + handler + completion;
  assert.throws(() => generate(context(app)), error => error instanceof UiDiagnostic
    && error.code === 'UI2053' && error.message === 'Synthetic event has a required recursive type'
    && error.file === 'app.deal' && error.line === 1 && error.column === 1);
});

test('external construction uses the explicit defining declaration and entry import', () => {
  const external = 'export class Payload { value: string; }';
  const app = 'import * as host from "host/payload";\n' + state
    + 'export class Go {}\nexport class Done { payload: host.Payload; }\n' + handler + completion;
  const units = [['deps/payload.d.deal', external]];
  const targets = [['app.deal', 'host/payload', 'deps/payload.d.deal']];
  const input = context(app, units, targets, [['deps/payload.d.deal', 'host/payload']]);
  const result = generate(input);
  assert.deepEqual(result.diagnostics, []);
  assert.match(result.generated.source, /^import \* as UiModule_[a-f0-9]{16} from "host\/payload";/);
  assert.match(checkLines(result.generated.source)[2], /payload: \{value: "12"\}/);
  compile(app, result.generated, { 'host/payload': external });
  assert.throws(() => generate(context(app, units, targets)), error =>
    error instanceof UiDiagnostic && error.code === 'UI2053'
    && error.message === 'Missing nominal declaration: deps/payload.d.deal');
  const missing = generate(context(app));
  assert.equal(missing.generated, null);
  assert.ok(missing.diagnostics.some(d => d.code === 'E2003' && d.range.file === 'app.deal'));
});

test('entry declaration inventory must name supplied, distinct declaration providers', () => {
  const units = [['a.d.deal', 'export class A {}'], ['b.d.deal', 'export class B {}']];
  assert.throws(() => context(state, units, [], [['missing.d.deal', 'host/a']]),
    /Invalid supplied entry declaration import/);
  assert.throws(() => context(state, units, [], [['a.d.deal', 'host/a'], ['b.d.deal', 'host/a']]),
    /Invalid supplied entry declaration import/);
});

test('core body diagnostics are returned intact instead of legacy generation fallback', () => {
  const app = state + 'export class Go {}\n' + handler.replace('return state;', 'return 7;');
  const result = generate(context(app));
  assert.equal(result.generated, null);
  assert.ok(result.diagnostics.some(d => d.severity === 'error' && d.range.file === 'app.deal'
    && d.range.startLine === 5 && d.range.endScalarOffset > d.range.startScalarOffset));
});
