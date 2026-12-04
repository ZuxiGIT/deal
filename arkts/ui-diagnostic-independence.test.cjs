const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const api = require('./src/dealui/generate-ui.ets');
const { UiChecker } = require('./src/dealui/checker.ets');
const { UiParser } = require('./src/dealui/parser.ets');
const { InspectionDiagnostics } = require('./src/dealui/inspection-diagnostics.ets');
const { UiDiagnostic } = require('./src/dealui/diagnostic.ets');

const viewPath = '/app/view.dealui';
const dealPath = '/app/app.deal';
const packSpecifier = './platform-ui.dealui-pack';
const deal = 'export class State { message: string; }';
const pack = `export class Empty {}
export class TextProps { value: string; }
export class FrameProps { title: string; }
export component Root(props: Empty): View { children optional; }
export component Text(props: TextProps): View;
export component Frame(props: FrameProps): View { children optional; }
export component Other(props: Empty): View { children optional; }
export component Child(props: Empty): View { parent required Other; }`;
const view = body => `import * as app from "./app";
import * as ui from "${packSpecifier}";
// @ui-root
export view Main(state: app.State): View {
 ui.Root() {
${body}
 }
}`;
const args = (source, logic = deal, uiPack = pack) =>
  [viewPath, source, dealPath, logic, packSpecifier, uiPack, new Map()];
const inspect = (...input) => {
  const result = JSON.parse(api.inspectUiWire(...args(...input)));
  assert.equal(result.internalError, null);
  assert.equal(result.truncated, false);
  return result;
};
const codes = result => result.diagnostics.map(diagnostic => diagnostic.code);
const invalidHelper = view('Part(state: state)\nui.Text(value: state.status)') + `
view Part(state: app.State): View {
 ui.Text(value: state.first)
 ui.Text(value: state.second)
}`;
const missingProp = view('ui.Frame() { ui.Text(value: state.first) }\nui.Text(value: state.second)');
const parentViolations = view('ui.Child()\nui.Child()');

const assertAt = (diagnostic, source, text) => {
  const prefix = source.slice(0, source.indexOf(text));
  const lines = prefix.split('\n');
  assert.equal(diagnostic.range.file, viewPath);
  assert.equal(diagnostic.range.startLine, lines.length);
  assert.equal(diagnostic.range.startColumn, lines.at(-1).length + 1);
};

test('invalid helper cardinality blocks its traversal, not independent root errors', () => {
  const result = inspect(invalidHelper);
  assert.deepEqual(codes(result), ['UI2037', 'UI2024']);
  assert.equal(result.diagnostics[0].actual, '2 root nodes');
  assert.equal(result.diagnostics[1].actual, 'status');
  assertAt(result.diagnostics[0], invalidHelper, 'view Part');
  assertAt(result.diagnostics[1], invalidHelper, 'state.status');
  assert.equal(api.inspectUiWire(...args(invalidHelper)), api.inspectUiWire(...args(invalidHelper)));
});

test('unavailable helper calls do not check invalid arguments or children', () => {
  const source = invalidHelper.replace('Part(state: state)', 'Part(wrong: missing.value) { ui.Text(value: missing.child) }');
  const result = inspect(source);
  assert.deepEqual(codes(result), ['UI2037', 'UI2024']);
  assert.equal(result.diagnostics[1].actual, 'status');
});

test('empty and repeated helper roots block only their dependent traversal', () => {
  for (const body of ['', 'ForEach(state.rows, row: app.Row, key: row.id) { ui.Text(value: missing.value) }']) {
    const source = view('Part(state: state)\nui.Text(value: state.status)')
      + `\nview Part(state: app.State): View { ${body} }`;
    assert.deepEqual(codes(inspect(source)), ['UI2037', 'UI2024']);
  }
});

test('multiple invalid helpers each report their own cardinality', () => {
  const source = invalidHelper + '\nview Empty(): View {}';
  const result = inspect(source);
  assert.deepEqual(codes(result), ['UI2037', 'UI2037', 'UI2024']);
  assert.notDeepEqual(result.diagnostics[0].range, result.diagnostics[1].range);
});

test('missing parent prop preserves known child lexical scope and following sibling', () => {
  const result = inspect(missingProp);
  assert.deepEqual(codes(result), ['UI2028', 'UI2024', 'UI2024']);
  assert.deepEqual(result.diagnostics.map(diagnostic => diagnostic.actual), ['absent', 'first', 'second']);
  assertAt(result.diagnostics[0], missingProp, 'ui.Frame');
  assertAt(result.diagnostics[1], missingProp, 'state.first');
  assertAt(result.diagnostics[2], missingProp, 'state.second');
});

test('unknown parent props do not create unknown-field cascades but retain children', () => {
  const source = view('ui.Frame(title: "ok", extra: missing.value) { ui.Text(value: state.first) }\nui.Text(value: state.second)');
  assert.deepEqual(codes(inspect(source)), ['UI2029', 'UI2024', 'UI2024']);
});

test('known invalid parent is retained for child parent-contract checks', () => {
  const source = view('ui.Frame() { ui.Child()\nui.Child() }');
  const result = inspect(source);
  assert.deepEqual(codes(result), ['UI2028', 'UI2049', 'UI2049']);
  assert.deepEqual(result.diagnostics.slice(1).map(diagnostic => diagnostic.actual), ['ui.Frame', 'ui.Frame']);
  const acceptedParent = pack.replace('parent required Other;', 'parent required Frame;');
  assert.deepEqual(codes(inspect(source, deal, acceptedParent)), ['UI2028']);
});

test('distinct parent violations are collected at both call locations', () => {
  const result = inspect(parentViolations);
  assert.deepEqual(codes(result), ['UI2049', 'UI2049']);
  assert.deepEqual(result.diagnostics.map(diagnostic => diagnostic.expected), ['ui.Other', 'ui.Other']);
  assert.deepEqual(result.diagnostics.map(diagnostic => diagnostic.actual), ['ui.Root', 'ui.Root']);
  assertAt(result.diagnostics[0], parentViolations, 'ui.Child()');
  assert.equal(result.diagnostics[1].range.startLine, result.diagnostics[0].range.startLine + 1);
});

test('parent violations do not stop nested children, branches, loops or helper scopes', () => {
  const source = view(`ui.Child() { ui.Child() }
When(true) { ui.Child() } Else { ui.Child() }
ForEach(state.rows, row: app.Row, key: row.id) { ui.Child() }
Part()`)
    + '\nview Part(): View { ui.Child() }';
  const uiPack = pack.replace('parent required Other;', 'children optional; parent required Other;');
  const logic = 'export class Row { id: number; }\nexport class State { rows: Row[]; }';
  const result = inspect(source, logic, uiPack);
  assert.deepEqual(codes(result), Array(6).fill('UI2049'));
  assert.deepEqual(result.diagnostics.map(diagnostic => diagnostic.actual),
    ['ui.Root', 'ui.Child', 'ui.Root', 'ui.Root', 'ui.Root', 'ui.Root']);
});

test('unknown parents and invalid loop prerequisites still prune dependent children', () => {
  for (const body of [
    'ui.Missing() { ui.Text(value: missing.child) }',
    'ForEach(state.message, row: app.Row, key: row.id) { ui.Text(value: missing.child) }',
  ]) {
    const result = inspect(view(body + '\nui.Text(value: state.status)'));
    assert.deepEqual(codes(result), [body.startsWith('ui.') ? 'UI2012' : 'UI2014', 'UI2024']);
    assert.equal(result.diagnostics[1].actual, 'status');
  }
});

test('pruned helper and incomplete props cannot establish unreachable actions', () => {
  const logic = deal + '\nexport class Go {}\n// @ui-update\nexport function go(state: State, action: Go): State { return state; }';
  for (const source of [invalidHelper, missingProp]) {
    const result = inspect(source, logic);
    assert.ok(!codes(result).some(code => ['UI2005', 'UI2006', 'UI2007', 'UI2008'].includes(code)));
  }
});

test('legacy generation still fails once at the original first diagnostic', () => {
  for (const [source, code] of [[invalidHelper, 'UI2037'], [missingProp, 'UI2028'], [parentViolations, 'UI2049']]) {
    const result = JSON.parse(api.generateUiWire(...args(source)));
    assert.deepEqual(codes(result), [code]);
    assert.equal(result.source, null);
    assert.equal(result.checked, null);
    assert.equal(result.internalError, null);
    assert.ok(api.generateUiDump(...args(source)).startsWith('==DIAGNOSTIC==\n' + code + '\n'));
    assert.throws(() => api.generateUi(...args(source)), error => error instanceof UiDiagnostic && error.code === code);
  }
});

test('unavailable views do not leak into later inspection or strict checks', () => {
  const checker = new UiChecker();
  const parsedDeal = checker.parseDeal(dealPath, deal);
  const packs = new Map([[packSpecifier, UiParser.parsePack(dealPath + '.pack', pack)]]);
  const first = new InspectionDiagnostics();
  checker.diagnose(viewPath, UiParser.parseViews(viewPath, invalidHelper), dealPath, parsedDeal, packs, first);
  assert.deepEqual(codes(first), ['UI2037', 'UI2024']);
  const valid = UiParser.parseViews(viewPath, view('Part(state: state)')
    + '\nview Part(state: app.State): View { ui.Text(value: state.message) }');
  const second = new InspectionDiagnostics();
  checker.diagnose(viewPath, valid, dealPath, parsedDeal, packs, second);
  assert.deepEqual(codes(second), []);
  assert.equal(checker.check(viewPath, valid, dealPath, parsedDeal, packs).rootStateType, 'State');
});

test('production ListGroup prop failure preserves NumberListItem child and sibling diagnostics', () => {
  const uiPack = fs.readFileSync(path.resolve(__dirname, '../../embedding/ui/platform.dealui-pack'), 'utf8');
  const source = view('ui.ListGroup(title: 42) { ui.NumberListItem(title: "Total", value: state.first) }\nui.Text(text: state.second)').replace('ui.Root()', 'ui.Column()');
  const result = inspect(source, deal, uiPack);
  assert.deepEqual(codes(result), ['UI2031', 'UI2024', 'UI2024']);
  assert.deepEqual(result.diagnostics.map(diagnostic => diagnostic.actual), ['number', 'first', 'second']);
  assertAt(result.diagnostics[1], source, 'state.first');
  assertAt(result.diagnostics[2], source, 'state.second');
  assert.deepEqual(codes(JSON.parse(api.generateUiWire(...args(source, deal, uiPack)))), ['UI2031']);
});

test('multiple known props fail independently before safe children', () => {
  const uiPack = pack + '\nexport class PanelProps { title: string; count: number; }\nexport component Panel(props: PanelProps): View { children optional; }';
  for (const title of ['42', 'state.title']) {
    const source = view(`ui.Panel(title: ${title}, count: state.count) { ui.Text(value: state.first) }\nui.Text(value: state.second)`);
    const result = inspect(source, deal, uiPack);
    assert.deepEqual(codes(result), [title === '42' ? 'UI2031' : 'UI2024', 'UI2024', 'UI2024', 'UI2024']);
    assert.deepEqual(result.diagnostics.slice(1).map(diagnostic => diagnostic.actual), ['count', 'first', 'second']);
  }
  const source = view('ui.Panel(count: state.count, extra: missing.value) { ui.Text(value: state.first) }');
  assert.deepEqual(codes(inspect(source, deal, uiPack)), ['UI2028', 'UI2029', 'UI2024', 'UI2024']);
});

test('unavailable prop values suppress dependent checks without dropping safe props or children', () => {
  const uiPack = pack + '\nexport class PanelProps { label: string; count: number; }\nexport component Panel(props: PanelProps): View { accessibility label; children optional; }';
  const source = view('ui.Panel(label: state.label, count: state.count) { ui.Text(value: state.first) }');
  assert.deepEqual(codes(inspect(source, deal, uiPack)), ['UI2024', 'UI2024', 'UI2024']);
  const logic = 'export class Broken { value: ; }\nexport class State { item: Broken; message: string; }';
  const blocked = inspect(view('ui.Panel(label: state.item.value, count: state.count) { ui.Text(value: state.first) }'), logic, uiPack);
  assert.deepEqual(blocked.diagnostics.filter(diagnostic => diagnostic.code === 'UI2024').map(diagnostic => diagnostic.actual), ['count', 'first']);
  assert.ok(!codes(blocked).includes('UI2031'));
  assert.ok(!codes(blocked).includes('UI2032'));
});

const duplicateUpdates = count => deal + '\nexport class Go {}' + Array.from({ length: count }, (_, index) =>
  `\n// @ui-update\nexport function go${index}(state: State, action: Go): State { return state; }`).join('');

test('duplicate update handlers do not stop independent missing-field checks', () => {
  const source = view('ui.Text(value: state.missing)');
  const logic = duplicateUpdates(2);
  const result = inspect(source, logic);
  assert.deepEqual(codes(result), ['UI2033', 'UI2024']);
  assert.equal(result.diagnostics[0].range.file, dealPath);
  assert.equal(result.diagnostics[0].range.startLine, 6);
  assert.equal(result.diagnostics[1].actual, 'missing');
  assertAt(result.diagnostics[1], source, 'state.missing');
  assert.deepEqual(codes(JSON.parse(api.generateUiWire(...args(source, logic)))), ['UI2033']);
  assert.ok(api.generateUiDump(...args(source, logic)).startsWith('==DIAGNOSTIC==\nUI2033\n'));
  assert.throws(() => api.generateUi(...args(source, logic)), error => error instanceof UiDiagnostic && error.code === 'UI2033');
});

test('all duplicate handlers stay unavailable without fabricated absence or reachability errors', () => {
  for (const body of ['ui.Text(value: state.message)', 'ui.Button(onClick: action app.Go {})']) {
    const uiPack = pack + '\nexport class ButtonProps { onClick: Action; }\nexport component Button(props: ButtonProps): View { event onClick; }';
    const result = inspect(view(body), duplicateUpdates(3), uiPack);
    assert.deepEqual(codes(result), ['UI2033', 'UI2033']);
  }
  const checker = new UiChecker();
  const module = checker.parseDeal(dealPath, duplicateUpdates(3));
  const collected = new InspectionDiagnostics();
  checker.collectedDiagnostics = collected;
  try {
    assert.equal(UiChecker.handlers(module.handlers, 'ui-update', checker).has('Go'), false);
    assert.deepEqual(codes(collected), ['UI2033', 'UI2033']);
  } finally {
    checker.collectedDiagnostics = null;
  }
});

test('ambiguous policies cannot establish dependent return or state mismatches', () => {
  const logic = deal + '\nexport class Go {}\nexport class Other {}'
    + '\n// @ui-effect-policy\nexport function first(state: State, action: Go): EffectCommand { return {operation: "skip"}; }'
    + '\n// @ui-effect-policy\nexport function second(state: Other, action: Go): Other { return state; }';
  assert.deepEqual(codes(inspect(view('ui.Text(value: state.missing)'), logic)), ['UI2033', 'UI2024']);
  assert.deepEqual(codes(inspect(view('ui.Text(value: state.message)'), logic)), ['UI2033']);
});

test('damaged component syntax and invalid helper arguments still block their children', () => {
  const malformed = view('ui.Frame(title: ) { ui.Text(value: state.first) }\nui.Text(value: state.second)');
  assert.deepEqual(codes(inspect(malformed)), ['UI1007', 'UI2024']);
  const badHelper = view('Part(state: 42)\nui.Text(value: state.second)')
    + '\nview Part(state: app.State): View { ui.Text(value: state.first) }';
  assert.deepEqual(codes(inspect(badHelper)), ['UI2031', 'UI2024']);
});

test('accepted source and dump bytes remain exact across inspection', () => {
  const directory = path.resolve(__dirname, '../test/parity-ui/cases/kanban');
  const read = file => fs.readFileSync(file, 'utf8');
  const framework = new Map(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session']
    .map(name => [name, read(path.resolve(__dirname, '../../ui/ui', name + '.deal'))]));
  const input = [directory + '/view.dealui', read(directory + '/view.dealui'), directory + '/app.deal',
    read(directory + '/app.deal'), packSpecifier, read(directory + '/pack.dealui-pack'), framework];
  const wire = api.generateUiWire(...input);
  const dump = api.generateUiDump(...input);
  assert.deepEqual(codes(JSON.parse(wire)), []);
  assert.deepEqual(JSON.parse(api.inspectUiWire(...input)), { diagnostics: [], internalError: null, truncated: false });
  assert.equal(api.generateUiWire(...input), wire);
  assert.equal(api.generateUiDump(...input), dump);
});

test('conditional handler aliasing merges branch origins before borrowed writes', () => {
  const logic = `export class Child {x:number;}
export class State {child:Child;}
export class Go {}
// @ui-update
export function update(state:State, action:Go):State {
  let alias:State = state;
  true ? (alias = state) : (alias = {child: {x: 0}});
  alias.child.x = 2;
  return state;
}`;
  const result = JSON.parse(api.generateUiWire(...args(view('ui.Text(value: "x")'), logic)));
  assert.deepEqual(codes(result), ['UI2050']);
  assert.equal(result.diagnostics[0].message,
    "UI handler parameter 'state' is borrowed immutable: writes through a borrowed value");
});
