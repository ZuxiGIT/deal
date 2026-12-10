const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { UiCheckedSource } = require('./src/dealui/checked-source.ets');
const { UiChecker } = require('./src/dealui/checker.ets');
const { UiDealGenerator } = require('./src/dealui/generator.ets');
const { generateUi, generateUiChecked, UiGenerationSources } = require('./src/dealui/generate-ui.ets');
const { compileProjectJson } = require('./src/project/compile.ets');

const core = process.env.DEAL_UI_CHECKPOINT_CORE_CLASSES;
const ui = process.env.DEAL_UI_CHECKPOINT_UI_CLASSES;
assert.ok(core && ui, 'Set DEAL_UI_CHECKPOINT_CORE_CLASSES and DEAL_UI_CHECKPOINT_UI_CLASSES');
const frameworkRoot = process.env.DEAL_UI_ROOT || path.resolve(__dirname, '../../ui');
const framework = new Map(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session']
  .map(name => [name, fs.readFileSync(path.join(frameworkRoot, 'ui', name + '.deal'), 'utf8')]));
const view = 'import * as app from "./app";\nimport * as ui from "./test.dealui-pack";\n'
  + '// @ui-root\nexport view Main(state: app.State): View { ui.Button() }';
const pack = 'export class Props {}\nexport component Button(props: Props): View {}\n';
const app = 'export class State { value: number; }\n'
  + 'export function initialState(): State { return {value: 3}; }\n';
const bridgePattern = /^export function bridge(?:PayloadNumber|FrameVisibility|FrameSample)\([^\n]*\n/gm;

function inputs(selected = framework, sessionId = 'ui/session.deal') {
  const modules = new Map([...selected.keys()].map(name => [name, `ui/${name}.deal`]));
  modules.set('session', sessionId);
  const sources = new Map([['app.deal', app]]);
  for (const [name, text] of selected) sources.set(modules.get(name), text);
  const targets = new Map([...sources.keys()].map(file => [file, new Map()]));
  targets.get('ui/reconcile.deal').set('./core', 'ui/core.deal');
  return { modules, sources, targets };
}

function generate(inventory, { digest = false, optIn, viewSource = view, packSource = pack } = {}) {
  const { modules, sources, targets } = inventory;
  const context = new UiGenerationSources(sources, targets, modules, new Map(), digest ? new Map() : null, optIn);
  const result = generateUiChecked('app.dealui', viewSource, 'app.deal', './test.dealui-pack', packSource, context);
  assert.deepEqual(result.diagnostics, []);
  return result.generated;
}

function compileHost(generated, directory) {
  fs.mkdirSync(directory, { recursive: true });
  const report = JSON.parse(compileProjectJson(JSON.stringify({
    languageVersion: '1.6', moduleRootText: 'src', outputRoot: directory, entryModule: 'generated',
    modules: { app: app + generated.augmentation, generated: generated.source },
    sourceFiles: { app: path.join(directory, 'app.deal'), generated: path.join(directory, 'generated.deal') }, externals: {},
  })));
  assert.equal(report.internalError, null);
  assert.equal(report.diagnostics.status, 'accepted', JSON.stringify(report.diagnostics));
  for (const artifact of report.modules) fs.writeFileSync(path.join(directory, artifact.sourcePath), artifact.js);
  fs.mkdirSync(path.join(directory, 'deal'));
  fs.copyFileSync(path.join(__dirname, '../deal/runtime.js'), path.join(directory, 'deal/runtime.js'));
  return require(path.join(directory, 'generated.js'));
}

function activeBridgeLines(source) {
  return Array.from(source.matchAll(bridgePattern), match => match[0]);
}

test('session bridges have an explicit independent opt-in; legacy and digest-only output bytes remain unchanged', () => {
  for (const digestEnabled of [false, true]) {
    const inventory = inputs();
    const previous = generate(inventory, { digest: digestEnabled });
    assert.equal(/bridgeSchemaDigest\(\): string \{ return "[0-9a-f]{64}"; \}/.test(previous.source), digestEnabled);
    const next = generate(inventory, { digest: digestEnabled, optIn: true });
    assert.equal(activeBridgeLines(previous.source).length, 0);
    assert.equal(activeBridgeLines(next.source).length, 3);
    assert.equal(next.source.replace(bridgePattern, ''), previous.source);
    assert.equal(next.augmentation, previous.augmentation);
    const nonOptedIn = generate(inventory, { digest: digestEnabled, optIn: false });
    assert.equal(nonOptedIn.source, previous.source);
    assert.equal(nonOptedIn.augmentation, previous.augmentation);
  }
  const legacy = generateUi('app.dealui', view, 'app.deal', app, './test.dealui-pack', pack, framework);
  assert.equal(activeBridgeLines(legacy.source).length, 0);
  assert.equal(generate(inputs(), { optIn: true }).source.replace(bridgePattern, '')
    .replace('export function checkHandlerCount(): number { return 0; }\n', ''), legacy.source);
});

// The same executable probe runs against both complete generated entries.
// Project only the public frame fields (nominal provider identity differs
// between the JVM module and the native compiler's flattened source).
function observe(entry) {
  const visibility = entry.bridgeFrameVisibility.$f;
  const sample = entry.bridgeFrameSample.$f;
  const payload = entry.bridgePayloadNumber.$f;
  const clock = current => [current.visible, current.previous, current.delta];
  const frame = [];
  let current = visibility(false);
  frame.push(clock(current));
  const hidden = sample(current, 100);
  assert.equal(hidden, current);
  frame.push(clock(hidden));
  current = visibility(true);
  frame.push(clock(current));
  for (const now of [100, 116.5, 116.5, 90, 93]) {
    current = sample(current, now);
    frame.push(clock(current));
  }
  current = visibility(false);
  frame.push(clock(sample(current, 1000)));
  current = visibility(true);
  frame.push(clock(sample(current, 2000)));
  const failure = fn => {
    try { fn(); } catch (error) { return [error.$dealCode ?? error.name, error.message]; }
    assert.fail('expected the bridge to reject the input');
  };
  const invalidTime = [];
  for (const visible of [false, true]) {
    for (const now of [-1, NaN, Infinity, -Infinity]) invalidTime.push(failure(() => sample(visibility(visible), now)));
  }
  const numbers = ['0', '-0', '  \t\n-12.5\r ', '123', '0.125', '2e3', '2E-3', '1e+2']
    .map(text => payload(text));
  const invalidNumbers = ['', ' ', '+1', '.1', '1.', '01', '-01', '1e', '1e+', '0x10', 'NaN', 'Infinity',
    '1 2', '1abc', '\u00a01', '"1"', 'null', 'true', '[]', '{}', '1e999']
    .map(text => failure(() => payload(text)));
  return { frame, invalidTime, numbers, invalidNumbers };
}

test('actual JVM-generated exports and host compiled opt-in exports agree on frame behavior and numeric payload grammar', t => {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-ui-session-bridges-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const classes = path.join(scratch, 'classes');
  const empty = path.join(scratch, 'empty');
  const fixture = path.join(scratch, 'jvm');
  fs.mkdirSync(classes); fs.mkdirSync(empty); fs.mkdirSync(fixture);
  const jvm = [core, ui].join(path.delimiter);
  execFileSync('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', jvm,
    '-d', classes, path.join(__dirname, 'test-tools/UiSessionBridgeOracle.java')]);
  for (const [file, text] of [['app.deal', app], ['app.dealui', view], ['test.dealui-pack', pack]]) {
    fs.writeFileSync(path.join(fixture, file), text);
  }
  execFileSync('java', ['-cp', [classes, jvm].join(path.delimiter), 'UiSessionBridgeOracle', fixture, frameworkRoot]);
  const jvmSource = fs.readFileSync(path.join(fixture, 'generated.deal'), 'utf8');
  const generated = generate(inputs(), { optIn: true });
  assert.deepEqual(activeBridgeLines(generated.source), activeBridgeLines(jvmSource).map(line => line.replaceAll('session.', '')));
  fs.mkdirSync(path.join(fixture, 'ui'));
  for (const [name, text] of framework) fs.writeFileSync(path.join(fixture, 'ui', name + '.deal'), text);
  fs.writeFileSync(path.join(fixture, 'deal.json'), '{"languageVersion":"1.6","moduleRoots":["."]}');
  const output = path.join(fixture, 'out');
  execFileSync('java', ['-Ddeal.home=' + path.resolve(__dirname, '..'), '-cp', core, 'deal.Main',
    'compile', path.join(fixture, 'generated.deal'), '--backend', 'js', '--output', output], { timeout: 30000 });
  const expected = observe(require(path.join(output, 'generated.js')));
  const actual = observe(compileHost(generated, path.join(scratch, 'native')));
  assert.deepEqual(actual, expected);
  assert.deepEqual(actual.frame, [[false, -1, -1], [false, -1, -1], [true, -1, -1],
    [true, 100, 0], [true, 116.5, 16.5], [true, 116.5, 0], [true, 90, 0], [true, 93, 3], [false, -1, -1], [true, 2000, 0]]);
  assert.deepEqual(actual.numbers, [0, -0, -12.5, 123, 0.125, 2000, 0.002, 100]);
});

test('selected session implementation supplies behavior; missing or incompatible exports cannot bind to another module', t => {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-ui-session-provider-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const selected = new Map(framework);
  const original = selected.get('session');
  selected.set('session', original.replace('return value;', 'return value + 1;')
    .replace('previous:-1,delta:-1', 'previous:-2,delta:-3'));
  const entry = compileHost(generate(inputs(selected, 'alternate/session.deal'), { optIn: true }), scratch);
  assert.equal(entry.bridgePayloadNumber.$f('12'), 13);
  assert.equal(entry.bridgeFrameVisibility.$f(false).delta, -3);
  for (const [bad, name] of [
    [original.replace('export function payloadNumber', 'function payloadNumber'), 'payloadNumber'],
    [original.replace('export function frameVisibility', 'function frameVisibility'), 'frameVisibility'],
    [original.replace('now: number', 'now: number | undefined').replace('if (!Number.isFinite(now)', 'if (now === undefined) { return current; } if (!Number.isFinite(now)'), 'frameSample'],
  ]) {
    selected.set('session', bad);
    const inventory = inputs(selected, 'alternate/session.deal');
    inventory.sources.set('ui/session.deal', original);
    inventory.targets.set('ui/session.deal', new Map());
    assert.throws(() => generate(inventory, { optIn: true }), new RegExp('Invalid checked session bridge target: alternate/session.deal -> ' + name));
    assert.equal(activeBridgeLines(generate(inventory).source).length, 0);
  }
});

test('direct opt-in rejects any framework bytes that differ from checked parser input', () => {
  const { modules, sources, targets } = inputs();
  const sessionId = modules.get('session');
  const parserSources = new Map([...sources].map(([id, source]) => [id, UiChecker.parserSource(source)]));
  const checked = UiCheckedSource.check(parserSources, targets);
  assert.deepEqual(checked.diagnostics, []);
  const canon = UiDealGenerator.frameworkFromCheckedSource(checked.context, modules);
  const supported = generate({ modules, sources, targets }, { optIn: true });
  // Changing the caller's input map after checking cannot replace its proof.
  parserSources.set(sessionId, canon.get('session').replace('return value;', 'return value + 1;'));
  for (const [name, text] of [['session', canon.get('session') + '\n// @ui-update\n'], ['session', parserSources.get(sessionId)],
    ['core', canon.get('core') + '\n// stale core\n']]) {
    const mismatched = new Map(canon);
    mismatched.set(name, text);
    const generator = new UiDealGenerator(supported.checked, mismatched);
    assert.throws(() => generator.generateCheckedSession(checked.context, new Map(), null, modules),
      { message: 'Inconsistent checked framework source: ' + modules.get(name) });
  }
  const direct = new UiDealGenerator(supported.checked, canon)
    .generateCheckedSession(checked.context, new Map(), null, modules);
  assert.equal(direct.source, supported.source);
});

test('opt-in rejects directive masking that would change data in a selected framework template', t => {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-ui-session-mask-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const inventory = inputs();
  const raw = inventory.sources.get('ui/session.deal').replace('JSON.parse(text)',
    'JSON.parse(text === `payload\n// @ui-update\n` ? "11" : "22")');
  inventory.sources.set('ui/session.deal', raw);
  assert.notEqual(UiChecker.parserSource(raw), raw);
  const unopted = generate(inventory, { digest: true });
  assert.ok(unopted.source.includes('`payload\n// @ui-update\n`'));
  assert.throws(() => generate(inventory, { optIn: true }),
    { message: 'Unsupported masked framework source: ui/session.deal' });
  // Compile the actual non-opted-in entry with a test-only export to show the
  // raw template data is valid and determines the parsed value.
  const entry = compileHost({ ...unopted, source: unopted.source
    + 'export function probeMask(text: string): number { return payloadNumber(text); }\n' }, scratch);
  assert.equal(entry.probeMask.$f('payload\n// @ui-update\n'), 11);
  assert.equal(entry.probeMask.$f('payload\n//  ui-update\n'), 22);
});

test('opt-in rejects a local parameter that would capture the flattened member call', t => {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-ui-session-shadow-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const inventory = inputs();
  inventory.sources.set('ui/core.deal', framework.get('core') + '\nexport function selectedValue(): number { return 11; }\n');
  inventory.sources.set('ui/session.deal', 'import * as core from "./core";\n\n' + framework.get('session')
    + '\nexport function probeShadow(selectedValue: () => number): string { return `🛰 ${core.selectedValue()}`; }\n'
    + 'export function probeShadowResult(): string { return probeShadow((): number => 22); }\n');
  inventory.targets.get('ui/session.deal').set('./core', 'ui/core.deal');
  const unopted = generate(inventory);
  assert.throws(() => generate(inventory, { optIn: true }),
    { message: 'Potential shadowing of flattened framework member: ui/session.deal -> selectedValue' });
  // Legacy qualifier stripping captures the parameter and changes 11 to 22.
  const entry = compileHost({ ...unopted, source: unopted.source
    + 'export function probeShadowLegacy(): string { return probeShadowResult(); }\n' }, scratch);
  assert.equal(entry.probeShadowLegacy.$f(), '🛰 22');
});

test('opt-in verifies the actual core qualifier rewrites, including in nested interpolation', t => {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-ui-session-qualifier-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const nested = '`🛰 ${`inner ${core.bridgeMarker()}`} / core.bridgeMarker()`';
  const canonical = inputs();
  canonical.sources.set('ui/core.deal', framework.get('core') + '\nexport function bridgeMarker(): number { return 11; }\n');
  canonical.sources.set('ui/session.deal', 'import * as core from "./core";\n\n' + framework.get('session')
    + '\nexport function bridgeProbe(node: core.ViewNode): string { return ' + nested + '; }\n');
  canonical.targets.get('ui/session.deal').set('./core', 'ui/core.deal');
  const valid = generate(canonical, { optIn: true });
  assert.ok(valid.source.includes('function bridgeProbe(node: ViewNode): string { return '
    + '`🛰 ${`inner ${bridgeMarker()}`} / core.bridgeMarker()`'));
  assert.equal(compileHost(valid, scratch).bridgePayloadNumber.$f('12'), 12);

  // Both snippets check successfully before flattening, with a binding named
  // core that selects a data field rather than the checked core namespace.
  for (const [returnType, expression, stripped] of [['number', 'core.value', 'value'],
    ['string', '`🛰 ${`inner ${core.value}`}`', '`🛰 ${`inner ${value}`}`']]) {
    const local = inputs();
    local.sources.set('ui/session.deal', framework.get('session')
      + '\nclass BridgeData { value: number; }\n'
      + `export function bridgeProbe(core: BridgeData, value: number): ${returnType} { return ${expression}; }\n`);
    const unopted = generate(local);
    assert.ok(unopted.source.includes(`{ return ${stripped}; }`));
    assert.throws(() => generate(local, { optIn: true }), /Unsupported flattened framework core reference: session at offset/);
  }

  const viewBinding = {
    viewSource: view.replace('state: app.State', 'core: app.State').replace('ui.Button()', 'ui.Button(value: core.value)'),
    packSource: pack.replace('class Props {}', 'class Props { value: number; }'),
  };
  assert.ok(generate(inputs(), viewBinding).source.includes('numberProp("value", value)'));
  assert.throws(() => generate(inputs(), { ...viewBinding, optIn: true }), /Unsupported flattened view binding: core/);
});
