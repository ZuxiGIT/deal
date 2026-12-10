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
function generate(inventory = inputs(), { enabled = true, session = false, viewSource = view, packSource = pack } = {}) {
  const { modules, sources, targets, declarations } = inventory;
  const context = new UiGenerationSources(sources, targets, modules, declarations, null, session, enabled);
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
  fs.writeFileSync(path.join(directory, 'embedding/graphics.js'), 'module.exports = {Shape: {$kind: "class", $classname: "@$external/embedding/graphics/Shape"}};\n');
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

test('branch and token contexts are explicitly unsupported, even when legacy generation accepts them', () => {
  const appSource = 'export class State { values: number[]; flag: boolean; }';
  const inventory = inputs(appSource);
  inventory.targets.get('app.deal').clear();
  const packSource = 'export class Props { values: number[]; } export component Surface(props: Props): View {}';
  const call = 'ui.Surface(values: state.values)';
  const branch = view.replace(/ui.Surface\(.*\)/, `When(state.flag) { ${call} } Else { ${call} }`);
  assert.ok(generate(inventory, { viewSource: branch, packSource, enabled: false }));
  assert.throws(() => generate(inventory, { viewSource: branch, packSource }), /do not support branches, loops, or calls to other views/);
  const tokenPack = 'export class Props { value: string; } export token label: string = "text"; export component Surface(props: Props): View {}';
  const tokenView = view.replace(/ui.Surface\(.*\)/, 'ui.Surface(value: ui.label)');
  assert.ok(generate(inventory, { viewSource: tokenView, packSource: tokenPack, enabled: false }));
  assert.throws(() => generate(inventory, { viewSource: tokenView, packSource: tokenPack }), /do not support pack token references/);
});

test('selected core must export the actual JSON prop factory', () => {
  const inventory = inputs();
  inventory.sources.set('ui/core.deal', framework.get('core').replace('export function jsonProp', 'function jsonProp'));
  assert.throws(() => generate(inventory), /Missing checked core.jsonProp renderer factory/);
});
