const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { generateUiChecked, UiGenerationSources } = require('./src/dealui/generate-ui.ets');
const { compileProjectJson } = require('./src/project/compile.ets');
const { UiChecker } = require('./src/dealui/checker.ets');

const core = process.env.DEAL_UI_CHECKPOINT_CORE_CLASSES;
const ui = process.env.DEAL_UI_CHECKPOINT_UI_CLASSES;
assert.ok(core && ui, 'Set DEAL_UI_CHECKPOINT_CORE_CLASSES and DEAL_UI_CHECKPOINT_UI_CLASSES');
const frameworkRoot = process.env.DEAL_UI_ROOT || path.resolve(__dirname, '../../ui');
const framework = new Map(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session']
  .map(name => [name, fs.readFileSync(path.join(frameworkRoot, 'ui', name + '.deal'), 'utf8')]));
const graphics = 'export class Shape { tag: string; x?: number; color?: string; shapes?: Shape[]; }';
const pointer = 'export class Pointer { phase: string; id: number; x: number; y: number; }';
const touchGraphics = graphics + '\n' + pointer;
const app = `import * as graphics from "embedding/graphics";
export class State { width: number; height: number; shapes: graphics.Shape[]; }
export class Frame { delta: number; }
export function initialState(): State { return {width:200,height:120,shapes:[{tag:"rect",x:2,color:"#3366ff"}]}; }
// @ui-update
export function frame(state: State, action: Frame): State {
  return {width:state.width,height:state.height,shapes:[{tag:"group",shapes:[{tag:"rect",x:action.delta}]}]};
}
`;
const view = 'import * as app from "./app"; import * as ui from "./surface.dealui-pack";\n'
  + '// @ui-root\nexport view Main(state: app.State): View { ui.Surface(width: state.width, height: state.height, shapes: state.shapes, onFrame: action app.Frame {delta: payload}) }';
const pack = 'import * as drawing from "embedding/graphics";\n'
  + 'export class SurfaceProps { width: number; height: number; shapes: drawing.Shape[]; onFrame?: Action; }\n'
  + 'export component Surface(props: SurfaceProps): View { event onFrame(payload: number); capability "renderer.Surface"; }';

function inputs(application = app) {
  const modules = new Map([...framework.keys()].map(name => [name, `ui/${name}.deal`]));
  const sources = new Map([['app.deal', application], ['provider/graphics.d.deal', graphics]]);
  for (const [name, text] of framework) sources.set(modules.get(name), text);
  const targets = new Map([...sources.keys()].map(id => [id, new Map()]));
  targets.get('ui/reconcile.deal').set('./core', 'ui/core.deal');
  targets.get('app.deal').set('embedding/graphics', 'provider/graphics.d.deal');
  return { modules, sources, targets, declarations: new Map([['provider/graphics.d.deal', 'embedding/graphics']]) };
}
function generate(inventory = inputs(), { enabled = true, session = false, typedEvents = false, viewSource = view, packSource = pack } = {}) {
  const { modules, sources, targets, declarations } = inventory;
  const context = typedEvents
    ? new UiGenerationSources(sources, targets, modules, declarations, null, session, enabled, true)
    : new UiGenerationSources(sources, targets, modules, declarations, null, session, enabled);
  const result = generateUiChecked('app.dealui', viewSource, 'app.deal', './surface.dealui-pack', packSource, context);
  assert.deepEqual(result.diagnostics, []);
  assert.ok(result.generated);
  return result.generated;
}
function compileNative(generated, directory, application = app, externals = { 'embedding/graphics': graphics }) {
  fs.mkdirSync(directory, { recursive: true });
  const report = JSON.parse(compileProjectJson(JSON.stringify({ languageVersion: '1.6', moduleRootText: 'src',
    outputRoot: directory, entryModule: 'generated', modules: { app: UiChecker.parserSource(application) + generated.augmentation, generated: generated.source },
    sourceFiles: { app: path.join(directory, 'app.deal'), generated: path.join(directory, 'generated.deal') }, externals })));
  assert.equal(report.internalError, null);
  assert.equal(report.diagnostics.status, 'accepted', JSON.stringify(report.diagnostics));
  for (const artifact of report.modules) fs.writeFileSync(path.join(directory, artifact.sourcePath), artifact.js);
  fs.mkdirSync(path.join(directory, 'deal'));
  fs.copyFileSync(path.join(__dirname, '../deal/runtime.js'), path.join(directory, 'deal/runtime.js'));
  installGraphics(directory, externals);
  return require(path.join(directory, 'generated.js'));
}
// The declaration is class-only; the production runtime supplies the class
// plans and constructors; the host supplies only the declared class metadata.
function installGraphics(directory, externals) {
  if (!externals['embedding/graphics']) return;
  fs.mkdirSync(path.join(directory, 'embedding'), { recursive: true });
  const classes = { Shape: { $kind: 'class', $classname: '@$external/embedding/graphics/Shape' } };
  if (externals['embedding/graphics'].includes('class Pointer')) {
    classes.Pointer = { $kind: 'class', $classname: '@$external/embedding/graphics/Pointer' };
  }
  fs.writeFileSync(path.join(directory, 'embedding/graphics.js'), 'module.exports = ' + JSON.stringify(classes) + ';\n');
}
function observe(entry) {
  let state = entry.bridgeInitialState.$f();
  const root = entry.initial.$f(state, entry.initialStore.$f());
  const result = [];
  function read(tree) {
    result.push(Array.from(tree.props, p => [p.name, p.kind, p.stringValue, p.numberValue, p.booleanValue, p.actionSlot]));
  }
  read(root.tree);
  for (const delta of [0, 16.5, 32]) {
    const action = entry.action_0.$f(root.tree.props[3].actionBindings, delta);
    state = entry.nextState.$f(state, action);
    read(entry.transitionFromCandidate.$f(state, root.tree, root.store, action).tree);
  }
  return result;
}
function helperLines(source) {
  return source.match(/function viewProp[^\n]*\n(?:  [^\n]*\n)+\}/g) || [];
}
function compileOracle(scratch) {
  const classes = path.join(scratch, 'classes');
  const empty = path.join(scratch, 'empty');
  fs.mkdirSync(classes); fs.mkdirSync(empty);
  const jvm = [core, ui].join(path.delimiter);
  execFileSync('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', jvm, '-d', classes,
    path.join(__dirname, 'test-tools/UiRendererPropsOracle.java')]);
  return [classes, jvm].join(path.delimiter);
}

for (const capture of [false, true]) test(capture
  ? 'aliased application state capture and structured Surface props execute like JVM generation'
  : 'frame-only Surface uses actual JVM typed JSON prop helper and executes matching frame transitions', t => {
  const viewSource = capture ? view.replace('as app from', 'as logic from')
    .replace('app.State', 'logic.State').replace('app.Frame', 'logic.Frame')
    .replace('delta: payload', 'delta: payload + state.width') : view;
  // The JVM emitter itself preserves an aliased state annotation without
  // importing that alias. Compare execution against the same authored view
  // using the JVM's supported canonical app alias, not rewritten output.
  const jvmView = capture ? view.replace('delta: payload', 'delta: payload + state.width') : view;
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-renderer-props-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const fixture = path.join(scratch, 'jvm');
  fs.mkdirSync(fixture);
  const jvm = compileOracle(scratch);
  for (const [name, text] of [['app.deal', app], ['app.dealui', jvmView], ['surface.dealui-pack', pack], ['graphics.d.deal', graphics]]) {
    fs.writeFileSync(path.join(fixture, name), text);
  }
  execFileSync('java', ['-cp', jvm, 'UiRendererPropsOracle', fixture, frameworkRoot, 'embedding/graphics', 'graphics.d.deal']);
  const jvmSource = fs.readFileSync(path.join(fixture, 'generated.deal'), 'utf8');
  const generated = generate(inputs(), { viewSource });
  if (capture) {
    assert.match(generated.source, /let state: app\.State = bindings\.state as app\.State;/);
    assert.match(jvmSource, /let state: app\.State = bindings\.state as app\.State;/);
  }
  assert.match(generated.source, /^import \* as UiModule_b30887c5985ec9ac from "embedding\/graphics";/);
  assert.deepEqual(helperLines(generated.source), helperLines(jvmSource).map(text => text.replaceAll('core.', '')));
  assert.match(generated.source, /viewProp0_shapes\(state.shapes\)/);
  assert.match(generated.source, /payloadType_0\(\): string \{ return "number"; \}/);
  assert.equal(generated.augmentation, '');
  const legacy = generate(inputs(), { enabled: false, viewSource });
  assert.match(legacy.source, /tokenProp\("shapes", state.shapes\)/);
  if (capture) assert.match(legacy.source, /let state: logic\.State = bindings\.state as logic\.State;/);
  assert.equal(helperLines(legacy.source).length, 0);
  assert.equal(generate(inputs(), { enabled: true, session: true, viewSource }).source.replace(/^export function bridge(?:PayloadNumber|FrameVisibility|FrameSample)\([^\n]*\n/gm, ''), generated.source);
  fs.mkdirSync(path.join(fixture, 'ui'));
  for (const [name, text] of framework) fs.writeFileSync(path.join(fixture, 'ui', name + '.deal'), text);
  fs.writeFileSync(path.join(fixture, 'deal.json'), JSON.stringify({ languageVersion: '1.6', moduleRoots: ['.'], externals: { 'embedding/graphics': { declaration: 'graphics.d.deal' } } }));
  const output = path.join(fixture, 'out');
  execFileSync('java', ['-Ddeal.home=' + path.resolve(__dirname, '..'), '-cp', core, 'deal.Main', 'compile', path.join(fixture, 'generated.deal'), '--backend', 'js', '--output', output], { timeout: 60000 });
  installGraphics(output, { 'embedding/graphics': graphics });
  const expected = observe(require(path.join(output, 'generated.js')));
  const actual = observe(compileNative(generated, path.join(scratch, 'native')));
  assert.deepEqual(actual, expected);
  assert.deepEqual(actual.map(props => JSON.parse(props[2][2])), [
    [{tag:'rect',x:2,color:'#3366ff'}],
    ...(capture ? [200,216.5,232] : [0,16.5,32]).map(x => [{tag:'group',shapes:[{tag:'rect',x}]}]),
  ]);
  assert.deepEqual(actual[0].map(p => [p[0], p[1]]), [['width','number'],['height','number'],['shapes','json'],['onFrame','action']]);
});

const touchApp = app + `
export class Touch { phase: string; id: number; x: number; y: number; }
// @ui-update
export function touch(state: State, action: Touch): State {
  return {width:state.width,height:state.height,shapes:[{tag:action.phase,x:action.x,shapes:[{tag:"point",x:action.y},{tag:"id",x:action.id}]}]};
}
`;
const touchPack = pack.replace('onFrame?: Action;', 'onFrame?: Action; onPointer?: Action;')
  .replace('event onFrame(payload: number);', 'event onFrame(payload: number); event onPointer(payload: drawing /* annotation */ . Pointer);');
const touchView = view.replace('delta: payload})', 'delta: payload}, onPointer: action app.Touch {phase: payload.phase, id: payload.id, x: payload.x + state.width, y: -payload.y})');
function touchInputs(application = touchApp) {
  const inventory = inputs(application);
  inventory.sources.set('provider/graphics.d.deal', touchGraphics);
  return inventory;
}
function observeTouch(entry) {
  let state = entry.bridgeInitialState.$f();
  let transition = entry.initial.$f(state, entry.initialStore.$f());
  const observed = [];
  for (const sample of [{phase:'down',id:3,x:12.5,y:8}, {phase:'move',id:3,x:0,y:19.25}, {phase:'up',id:3,x:27,y:4}]) {
    const prop = transition.tree.props[4];
    const payload = entry.decodePayload_1.$f(JSON.stringify(sample));
    const action = entry.action_1.$f(prop.actionBindings, payload);
    state = entry.nextState.$f(state, action);
    transition = entry.transitionFromCandidate.$f(state, transition.tree, transition.store, action);
    observed.push({action: [action.nominal1.phase, action.nominal1.id, action.nominal1.x, action.nominal1.y],
      shapes: JSON.parse(transition.tree.props[2].stringValue), revision: transition.store.lifecycle.revision,
      slot: prop.actionSlot});
  }
  return observed;
}

test('typed Surface touch JSON roundtrips through real JVM and ArkTS generated sessions', t => {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-typed-touch-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const fixture = path.join(scratch, 'jvm');
  fs.mkdirSync(fixture);
  for (const [name, text] of [['app.deal', touchApp], ['app.dealui', touchView], ['surface.dealui-pack', touchPack], ['graphics.d.deal', touchGraphics]]) {
    fs.writeFileSync(path.join(fixture, name), text);
  }
  const jvm = compileOracle(scratch);
  execFileSync('java', ['-cp', jvm, 'UiRendererPropsOracle', fixture, frameworkRoot, 'embedding/graphics', 'graphics.d.deal']);
  const generated = generate(touchInputs(), { viewSource: touchView, packSource: touchPack, typedEvents: true });
  const jvmSource = fs.readFileSync(path.join(fixture, 'generated.deal'), 'utf8');
  for (const source of [generated.source, jvmSource]) {
    const alias = source.match(/import \* as (\w+) from "embedding\/graphics";/)[1];
    assert.ok(source.includes(`action_1(bindings: Record<string, unknown>, payload: ${alias}.Pointer)`));
    assert.ok(source.includes(`decodePayload_1(text: string): ${alias}.Pointer { return JSON.parse(text); }`));
    assert.match(source, /payloadType_1\(\): string \{ return "json"; \}/);
    assert.match(source, /phase: payload\.phase, id: payload\.id, x: \(payload\.x \+ state\.width\), y: -\(payload\.y\)/);
    assert.match(source, /payloadType_0\(\): string \{ return "number"; \}/);
    assert.doesNotMatch(source, /decodePayload_0/);
  }
  assert.equal(generated.augmentation, '');
  fs.mkdirSync(path.join(fixture, 'ui'));
  for (const [name, text] of framework) fs.writeFileSync(path.join(fixture, 'ui', name + '.deal'), text);
  fs.writeFileSync(path.join(fixture, 'deal.json'), JSON.stringify({ languageVersion: '1.6', moduleRoots: ['.'], externals: { 'embedding/graphics': { declaration: 'graphics.d.deal' } } }));
  const output = path.join(fixture, 'out');
  execFileSync('java', ['-Ddeal.home=' + path.resolve(__dirname, '..'), '-cp', core, 'deal.Main', 'compile', path.join(fixture, 'generated.deal'), '--backend', 'js', '--output', output], { timeout: 60000 });
  installGraphics(output, { 'embedding/graphics': touchGraphics });
  const expected = observeTouch(require(path.join(output, 'generated.js')));
  const actual = observeTouch(compileNative(generated, path.join(scratch, 'native'), touchApp, { 'embedding/graphics': touchGraphics }));
  assert.deepEqual(actual, expected);
  assert.deepEqual(actual, [['down',3,212.5,-8], ['move',3,200,-19.25], ['up',3,227,-4]].map((action, i) => ({
    action, shapes: [{tag:action[0],x:action[2],shapes:[{tag:'point',x:action[3]},{tag:'id',x:action[1]}]}], revision: i+1, slot: 1,
  })));
});

test('typed events are independent of structured props and session bridges; frame output stays identical', () => {
  for (const enabled of [false, true]) for (const session of [false, true]) {
    assert.equal(generate(inputs(), {enabled, session, typedEvents:true}).source,
      generate(inputs(), {enabled, session}).source);
  }
  const scalarView = touchView.replace('shapes: state.shapes, ', '');
  const scalarPack = touchPack.replace('shapes: drawing.Shape[];', '');
  const generated = generate(touchInputs(), {enabled:false, typedEvents:true, viewSource:scalarView, packSource:scalarPack});
  assert.match(generated.source, /decodePayload_1\(text: string\): UiModule_\w+\.Pointer/);
  assert.doesNotMatch(generated.source, /viewProp0_shapes|bridgePayloadNumber/);
});

test('typed event generation rejects missing and mismatched annotation facts', () => {
  const opts = {typedEvents:true, viewSource:touchView, packSource:touchPack};
  assert.throws(() => generate(inputs(touchApp), opts), /Unsupported event payload annotation/);
  assert.throws(() => generate(touchInputs(), {...opts, viewSource:touchView.replace('payload.x + state.width', 'payload.phase')}), /Event expression does not match the checked action field/);
  assert.throws(() => generate(touchInputs(), {...opts, viewSource:touchView.replace('payload.x + state.width', 'payload.z')}), /Unsupported event expression/);
  const inventory = touchInputs();
  inventory.declarations.delete('provider/graphics.d.deal');
  assert.throws(() => generate(inventory, opts), /Missing structured renderer pack provider/);
  assert.throws(() => generate(touchInputs(), {...opts, packSource:touchPack.replace('event onPointer(payload:', 'event onPointer(payload: number); event onPointer(payload:')}), /Duplicate event contract/);

  const action = 'export class Touch { point: graphics.Pointer; }\n'
    + '// @ui-update\nexport function touch(state: State, action: Touch): State { return state; }';
  const twoProviders = touchInputs(app + action);
  twoProviders.sources.set('other/graphics.d.deal', pointer);
  twoProviders.targets.set('other/graphics.d.deal', new Map());
  twoProviders.declarations.set('other/graphics.d.deal', 'other/graphics');
  const wholePayload = touchView.replace(/phase: payload.phase.*y: -payload.y/, 'point: payload');
  const right = generate(twoProviders, {...opts, viewSource:wholePayload});
  assert.match(right.source, /point: payload/);
  const wrong = touchPack.replace('export class SurfaceProps',
    'import * as other from "other/graphics";\nexport class SurfaceProps').replace('drawing /* annotation */ . Pointer', 'other.Pointer');
  assert.throws(() => generate(twoProviders, {...opts, viewSource:wholePayload, packSource:wrong}),
    /Event expression does not match the checked action field: point/);
});

test('typed event generation retains authored payload layers and leaves payload-less events decoder-free', () => {
  const application = app + 'export class Touch { points: number[][] | null; }\n'
    + '// @ui-update\nexport function touch(state: State, action: Touch): State { return state; }';
  const viewSource = touchView.replace(/phase: payload.phase.*y: -payload.y/, 'points: payload');
  const packSource = touchPack.replace('drawing /* annotation */ . Pointer', 'number[][] | null');
  const generated = generate(inputs(application), {typedEvents:true, viewSource, packSource});
  assert.match(generated.source, /action_1\(bindings: Record<string, unknown>, payload: number\[\]\[\] \| null\)/);
  assert.match(generated.source, /decodePayload_1\(text: string\): number\[\]\[\] \| null \{ return JSON.parse\(text\); \}/);
  const noPayload = generate(inputs(application), {typedEvents:true, viewSource:viewSource.replace('points: payload', 'points: null'),
    packSource:packSource.replace('event onPointer(payload: number[][] | null)', 'event onPointer')});
  assert.match(noPayload.source, /action_1\(bindings: Record<string, unknown>\): UiAction/);
  assert.match(noPayload.source, /payloadType_1\(\): string \{ return "none"; \}/);
  assert.doesNotMatch(noPayload.source, /decodePayload_1/);
});

test('opted-in generation rejects duplicate pack fields at the same occurrence as the JVM pack parser', t => {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-renderer-duplicate-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const jvm = compileOracle(scratch);
  const fixture = path.join(scratch, 'surface.dealui-pack');
  for (const [first, second] of [['[]', '[][]'], ['[][]', '[]'], ['[]', '[]']]) {
    const packSource = pack.replace('shapes: drawing.Shape[];',
      `shapes: drawing.Shape${first};\n  shapes: drawing.Shape${second};`);
    fs.writeFileSync(fixture, packSource);
    const jvmDiagnostic = execFileSync('java', ['-cp', jvm, 'UiRendererPropsOracle', 'parse-pack', fixture],
      { encoding: 'utf8' }).trimEnd();
    assert.equal(jvmDiagnostic, "UI1010\nDuplicate field 'shapes'\n3:3 3:8");
    assert.throws(() => generate(inputs(), { packSource }), failure => {
      assert.equal(failure.file, 'app.deal.pack');
      assert.equal([failure.code, failure.message,
        `${failure.line}:${failure.column} ${failure.endLine}:${failure.endColumn}`].join('\n'), jvmDiagnostic);
      return true;
    });
    const legacy = generate(inputs(), { enabled: false, packSource });
    assert.equal(legacy.source, generate(inputs(), { enabled: false }).source);
    assert.equal(legacy.augmentation, '');
  }
});

test('same short class names cannot replace the selected provider or missing entry import', () => {
  const inventory = inputs();
  inventory.sources.set('other/graphics.d.deal', graphics);
  inventory.targets.set('other/graphics.d.deal', new Map());
  inventory.declarations.set('other/graphics.d.deal', 'other/graphics');
  assert.throws(() => generate(inventory, { packSource: pack.replace('embedding/graphics', 'other/graphics') }), /Renderer expression does not match the checked pack annotation/);
  inventory.declarations.delete('provider/graphics.d.deal');
  assert.throws(() => generate(inventory), /Missing structured renderer pack provider/);
  inventory.declarations.set('other/graphics.d.deal', 'embedding/graphics');
  assert.throws(() => generate(inventory), /Inconsistent structured renderer declaration import/);
});

test('ordinary scalar arrays, local nominals and nullish values are typed using core facts', t => {
  const application = `export class Label { text: string; }\nexport class State { numbers: number[]; label: Label | null; }\nexport function initialState(): State { return {numbers:[1,2.5],label:null}; }`;
  const viewSource = view.replace(/ui.Surface\(.*\)/, 'ui.Surface(numbers: state.numbers, label: state.label)');
  const packSource = 'import * as app from "./app"; export class Props { numbers: number[]; label: app.Label | null; } export component Surface(props: Props): View {}';
  const inventory = inputs(application);
  inventory.targets.get('app.deal').clear();
  const generated = generate(inventory, { viewSource, packSource });
  assert.match(generated.source, /function viewProp0_numbers\(value: number\[\]\)/);
  assert.match(generated.source, /function viewProp0_label\(value: app.Label \| null\)/);
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-renderer-local-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const entry = compileNative(generated, scratch, application, {});
  const props = entry.initial.$f(entry.bridgeInitialState.$f(), entry.initialStore.$f()).tree.props;
  assert.deepEqual(Array.from(props, p => [p.kind, p.stringValue]), [['json','[1,2.5]'],['json','null']]);
});

test('undefined outer values and undefined array elements refuse rather than guessing a nullable JSON value', () => {
  const viewSource = view.replace(/ui.Surface\(.*\)/, 'ui.Surface(values: state.values)');
  const packSource = 'export class Props { values: number[] | null; } export component Surface(props: Props): View {}';
  for (const annotation of ['number[] | undefined', '(number | undefined)[]']) {
    const inventory = inputs(`export class State { values: ${annotation}; }`);
    inventory.targets.get('app.deal').clear();
    assert.throws(() => generate(inventory, { viewSource, packSource }), /Renderer props cannot encode undefined/);
  }
  const inventory = inputs('export class State { values?: number[]; }');
  inventory.targets.get('app.deal').clear();
  assert.throws(() => generate(inventory, { viewSource, packSource }), /Renderer props cannot encode undefined/);
  const wrongLayer = inputs('export class State { values: (number | null)[]; }');
  wrongLayer.targets.get('app.deal').clear();
  assert.throws(() => generate(wrongLayer, { viewSource, packSource }), /Renderer expression does not match the checked pack annotation/);
});

const embeddingRoot = process.env.DEAL_EMBEDDING_ROOT || path.resolve(__dirname, '../../embedding');
const platformPack = fs.readFileSync(path.join(embeddingRoot, 'ui/platform.dealui-pack'), 'utf8');
const platformGraphics = fs.readFileSync(path.join(embeddingRoot, 'api/graphics.d.deal'), 'utf8');
const guardedApp = 'export class State { labels: string[]; selected: number; flag: boolean; }\n'
  + 'export function initialState(): State { return {labels:["One","Two"],selected:1,flag:true}; }';
const select = 'ui.Select(selected: state.selected, labels: state.labels)';
const emptyColumn = 'ui.Column()';
function guardedView(condition, yes = select, no = emptyColumn) {
  return 'import * as app from "./app"; import * as ui from "./surface.dealui-pack";\n'
    + '// @ui-root\nexport view Main(state: app.State): View {\n'
    + `  ui.Column() { When(${condition}) { ${yes} } Else { ${no} } }\n}`;
}
function platformInputs(application) {
  const inventory = inputs(application);
  inventory.targets.get('app.deal').clear();
  inventory.sources.set('provider/graphics.d.deal', platformGraphics);
  return inventory;
}

for (const [name, condition, nullable, selectInElse] of [
  ['boolean guard', 'state.flag', false, false],
  ['non-null then arm', 'state.labels !== null', true, false],
  ['non-null else arm', 'state.labels === null', true, true],
]) test(`guarded Select labels: ${name} agrees with the frozen JVM`, t => {
  const application = nullable ? guardedApp.replace('labels: string[]', 'labels: string[] | null') : guardedApp;
  const viewSource = selectInElse ? guardedView(condition, emptyColumn, select) : guardedView(condition);
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-renderer-when-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const fixture = path.join(scratch, 'jvm');
  fs.mkdirSync(fixture);
  for (const [file, text] of [['app.deal', application], ['app.dealui', viewSource],
    ['surface.dealui-pack', platformPack], ['graphics.d.deal', platformGraphics]]) {
    fs.writeFileSync(path.join(fixture, file), text);
  }
  const jvm = compileOracle(scratch);
  execFileSync('java', ['-cp', jvm, 'UiRendererPropsOracle', fixture, frameworkRoot, 'embedding/graphics', 'graphics.d.deal']);
  const jvmSource = fs.readFileSync(path.join(fixture, 'generated.deal'), 'utf8');
  const generated = generate(platformInputs(application), { viewSource, packSource: platformPack, session: true });
  assert.deepEqual(helperLines(generated.source), helperLines(jvmSource).map(text => text.replaceAll('core.', '')));
  assert.match(generated.source, /function viewProp\d+_labels\(value: string\[\]\)/);
  fs.mkdirSync(path.join(fixture, 'ui'));
  for (const [module, text] of framework) fs.writeFileSync(path.join(fixture, 'ui', module + '.deal'), text);
  fs.writeFileSync(path.join(fixture, 'deal.json'), JSON.stringify({ languageVersion: '1.6', moduleRoots: ['.'],
    externals: { 'embedding/graphics': { declaration: 'graphics.d.deal' } } }));
  const output = path.join(fixture, 'out');
  execFileSync('java', ['-Ddeal.home=' + path.resolve(__dirname, '..'), '-cp', core, 'deal.Main', 'compile',
    path.join(fixture, 'generated.deal'), '--backend', 'js', '--output', output], { timeout: 60000 });
  const externals = { 'embedding/graphics': platformGraphics };
  installGraphics(output, externals);
  const entries = [require(path.join(output, 'generated.js')),
    compileNative(generated, path.join(scratch, 'native'), application, externals)];
  for (const entry of entries) {
    const state = entry.bridgeInitialState.$f();
    const render = () => entry.initial.$f(state, entry.initialStore.$f()).tree.children[0];
    const displayed = render();
    assert.equal(displayed.component, 'ui.Select');
    assert.equal(displayed.structural, `Main/0/0/${selectInElse ? 'else' : 'then'}/0`);
    assert.deepEqual(Array.from(displayed.props, prop => [prop.name, prop.kind, prop.stringValue, prop.numberValue]), [
      ['selected', 'number', '', 1], ['labels', 'json', '["One","Two"]', 0],
    ]);
    if (nullable) state.labels = null;
    else state.flag = false;
    assert.equal(render().component, 'ui.Column');
  }
});

const guardedActionApp = guardedApp.replace('flag: boolean;', 'flag: boolean; extra: number | null;')
  .replace('flag:true', 'flag:true,extra:2') + `
export class Choose { index: number; }
// @ui-update
export function choose(state: State, action: Choose): State {
  return {labels:state.labels, selected:action.index, flag:state.flag, extra:null};
}
`;
const selectAction = select.replace(/\)$/, ', onChange: action app.Choose {index: payload + state.extra})');

test('guarded Select event uses the checked capture in typed and scalar dispatch, like the frozen JVM', t => {
  const viewSource = guardedView('state.extra !== null', selectAction);
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-renderer-when-action-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const fixture = path.join(scratch, 'jvm');
  fs.mkdirSync(fixture);
  for (const [file, text] of [['app.deal', guardedActionApp], ['app.dealui', viewSource],
    ['surface.dealui-pack', platformPack], ['graphics.d.deal', platformGraphics]]) {
    fs.writeFileSync(path.join(fixture, file), text);
  }
  const jvm = compileOracle(scratch);
  execFileSync('java', ['-cp', jvm, 'UiRendererPropsOracle', fixture, frameworkRoot, 'embedding/graphics', 'graphics.d.deal']);
  const capture = /index: \(payload \+ \(state\.extra as number\)\)/;
  assert.match(fs.readFileSync(path.join(fixture, 'generated.deal'), 'utf8'), capture);
  fs.mkdirSync(path.join(fixture, 'ui'));
  for (const [name, text] of framework) fs.writeFileSync(path.join(fixture, 'ui', name + '.deal'), text);
  fs.writeFileSync(path.join(fixture, 'deal.json'), JSON.stringify({ languageVersion: '1.6', moduleRoots: ['.'],
    externals: { 'embedding/graphics': { declaration: 'graphics.d.deal' } } }));
  const output = path.join(fixture, 'out');
  execFileSync('java', ['-Ddeal.home=' + path.resolve(__dirname, '..'), '-cp', core, 'deal.Main', 'compile',
    path.join(fixture, 'generated.deal'), '--backend', 'js', '--output', output], { timeout: 60000 });
  const externals = { 'embedding/graphics': platformGraphics };
  installGraphics(output, externals);

  function dispatch(entry) {
    const state = entry.bridgeInitialState.$f();
    const initial = entry.initial.$f(state, entry.initialStore.$f());
    const select = initial.tree.children[0];
    const event = select.props.find(prop => prop.name === 'onChange');
    assert.equal(event.kind, 'action');
    const slot = event.actionSlot;
    assert.equal(entry[`payloadType_${slot}`].$f(), 'number');
    const action = entry[`action_${slot}`].$f(event.actionBindings, 3);
    const next = entry.nextState.$f(state, action);
    const after = entry.transitionFromCandidate.$f(next, initial.tree, initial.store, action);
    return [select.structural, slot, action.nominal0.index, next.selected, after.tree.children[0].component];
  }
  const expected = dispatch(require(path.join(output, 'generated.js')));
  assert.deepEqual(expected, ['Main/0/0/then/0', 0, 5, 5, 'ui.Column']);
  for (const typedEvents of [true, false]) {
    const generated = generate(platformInputs(guardedActionApp), {viewSource, packSource: platformPack, session: true, typedEvents});
    assert.match(generated.source, capture);
    assert.deepEqual(dispatch(compileNative(generated, path.join(scratch, typedEvents ? 'typed' : 'scalar'),
      guardedActionApp, externals)), expected);
  }
});

test('guarded Select event facts do not escape into a sibling or the opposite arm', () => {
  const guarded = guardedView('state.extra !== null', selectAction);
  const reversed = guardedView('state.extra === null', emptyColumn, selectAction);
  for (const typedEvents of [true, false]) {
    const opts = {packSource: platformPack, typedEvents};
    const narrowed = generate(platformInputs(guardedActionApp), {...opts, viewSource: reversed});
    assert.match(narrowed.source, /index: \(payload \+ \(state\.extra as number\)\)/);
    for (const [body, operand] of [
      [guarded.replace('Else { ui.Column() }', `Else { ${selectAction} }`), 'number and null'],
      [guarded.replace('Else { ui.Column() }', `Else { ui.Column() } ${selectAction}`), 'number and number | null'],
    ]) {
      assert.throws(() => generate(platformInputs(guardedActionApp), {...opts, viewSource: body}),
        error => error.code === 'UI2053' && error.file === 'app.dealui' && error.line === 4
          && error.column === body.split('\n')[3].lastIndexOf('+ state.extra') + 1
          && error.message.includes(operand));
    }
  }
});

test('When rejects boolean[] in UI checking instead of generating an invalid DEAL if', () => {
  const application = guardedApp.replace('flag: boolean', 'flag: boolean[]').replace('flag:true', 'flag:[true]');
  const viewSource = guardedView('state.flag');
  for (const enabled of [false, true]) {
    assert.throws(() => generate(platformInputs(application), { viewSource, packSource: platformPack, enabled }),
      error => error.code === 'UI2032' && error.file === 'app.dealui' && error.line === 4
        && error.column === 22 && error.expected === 'boolean' && error.actual === 'boolean[]');
  }
});

test('When rejects nullable booleans and array-valued logical operands', () => {
  const nullable = guardedApp.replace('flag: boolean', 'flag: boolean | null');
  const array = guardedApp.replace('flag: boolean', 'flag: boolean[]').replace('flag:true', 'flag:[true]');
  for (const [application, condition] of [[nullable, 'state.flag'], [array, '!state.flag'], [array, 'true && state.flag']]) {
    for (const enabled of [false, true]) {
      assert.throws(() => generate(platformInputs(application), { viewSource: guardedView(condition), packSource: platformPack, enabled }),
        error => error.code === 'UI2032' && error.file === 'app.dealui' && error.line === 4);
    }
  }
});

test('loops, calls to other views and pack token references remain explicitly unsupported in structured renderer mode', () => {
  const appSource = 'export class State { values: number[]; flag: boolean; }';
  const inventory = inputs(appSource);
  inventory.targets.get('app.deal').clear();
  const packSource = 'export class Props { values: number[]; } export class BoxProps {}\n'
    + 'export component Box(props: BoxProps): View { children optional; } '
    + 'export component Surface(props: Props): View {}';
  const call = 'ui.Surface(values: state.values)';
  const loop = view.replace(/ui.Surface\(.*\)/,
    `ui.Box() { ForEach(state.values, value: number, key: value) { ${call} } }`);
  assert.ok(generate(inventory, { viewSource: loop, packSource, enabled: false }));
  assert.throws(() => generate(inventory, { viewSource: loop, packSource }),
    error => error.code === 'UI2053' && /do not support loops or calls to other views/.test(error.message));
  const helper = view.replace(/ui.Surface\(.*\)/, 'Child(state: state)')
    + `\nview Child(state: app.State): View { ${call} }`;
  assert.ok(generate(inventory, { viewSource: helper, packSource, enabled: false }));
  assert.throws(() => generate(inventory, { viewSource: helper, packSource }),
    error => error.code === 'UI2053' && /require a single state view/.test(error.message));
  const tokenPack = 'export class Props { value: string; } export token label: string = "text"; export component Surface(props: Props): View {}';
  const tokenView = view.replace(/ui.Surface\(.*\)/, 'ui.Surface(value: ui.label)');
  assert.ok(generate(inventory, { viewSource: tokenView, packSource: tokenPack, enabled: false }));
  assert.throws(() => generate(inventory, { viewSource: tokenView, packSource: tokenPack }),
    /do not support pack token references/);
});

test('selected core must export the actual JSON prop factory', () => {
  const inventory = inputs();
  inventory.sources.set('ui/core.deal', framework.get('core').replace('export function jsonProp', 'function jsonProp'));
  assert.throws(() => generate(inventory), /Missing checked core.jsonProp renderer factory/);
});
