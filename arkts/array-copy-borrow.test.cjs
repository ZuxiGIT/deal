const assert = require('node:assert/strict');
const test = require('node:test');
require('./host-loader.cjs');
const {generateUiWire, inspectUiWire, generateUiDump} = require('./src/dealui/generate-ui.ets');
const pack = 'export class Empty {} export class ButtonProps {onClick:Action;} '
  + 'export component Root(props:Empty):View{children optional;} export component Button(props:ButtonProps):View{event onClick;}';
const view = 'import * as app from "./app"; import * as ui from "./platform-ui.dealui-pack";\n'
  + '// @ui-root\nexport view Main(state:app.State):View{ui.Root(){ui.Button(onClick:action app.Go {})}}';
const framework = new Map(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session'].map(name => [name, '']));
function source(body, extra = '') {
  return 'export class Child{x:number;} export class State{children:Child[];matrix:number[][];values:number[];} export class Go{} '
    + extra + '\n// @ui-update\nexport function update(state:State,action:Go):State{' + body + 'return state;}';
}
function wires(logic) {
  const args = ['/app/view.dealui', view, '/app/app.deal', logic, './platform-ui.dealui-pack', pack, framework];
  return [JSON.parse(inspectUiWire(...args)), JSON.parse(generateUiWire(...args))];
}
for (const [name, body] of Object.entries({
  direct: 'let copied=state.children;copied[0].x=7;',
  slice: 'let copied=state.children.slice();copied[0].x=7;',
  concat: 'let copied=state.children.concat([]);copied[0].x=7;',
  'argument-only': 'let fresh:Child[]=[];let copied=fresh.concat(state.children);copied[0].x=7;',
  'receiver-and-argument': 'let copied=state.children.concat(state.children);copied[0].x=7;',
  'chained-copies': 'let copied=state.children.slice().concat([]).slice();copied[0].x=7;',
  'nested-array': 'let copied=state.matrix.slice();copied[0][0]=7;',
  'argument-nested-array': 'let fresh:number[][]=[];let copied=fresh.concat(state.matrix);copied[0][0]=7;',
  'nested-push': 'let copied=state.matrix.slice();copied[0].push(7);',
  'aliased-element': 'let copied=state.children.slice();let child=copied[0];child.x=7;',
})) {
  test('shallow copy retains borrowed inner references: ' + name, () => {
    const [inspection, wire] = wires(source(body));
    assert.equal(inspection.internalError, null); assert.equal(wire.internalError, null);
    assert.deepEqual(inspection.diagnostics.map(item => item.code), ['UI2050']);
    assert.deepEqual(wire.diagnostics, inspection.diagnostics);
    assert.equal(wire.source, null);
  });
}
for (const [name, body] of Object.entries({
  'slice-outer-replace-and-push': 'let copied=state.children.slice();copied[0]={x:7};copied.push({x:8});',
  'concat-outer-replace-and-push': 'let copied=state.children.concat([]);copied[0]={x:7};copied.push({x:8});',
  'argument-copy-outer-replace-and-push': 'let fresh:Child[]=[];let copied=fresh.concat(state.children);copied[0]={x:7};copied.push({x:8});',
  'primitive-elements': 'let copied=state.values.slice();copied[0]=7;copied.push(8);',
  'primitive-nested-copy': 'let copied=state.matrix.slice();let inner=copied[0].slice();inner[0]=7;inner.push(8);',
  'nested-copy-outer-replace': 'let copied=state.matrix.slice();copied[0]=[7];copied.push([8]);',
  'fresh-only-inner-mutable': 'let fresh:Child[]=[{x:1}];let copied=fresh.slice();copied[0].x=7;',
})) {
  test('fresh outer ownership stays mutable: ' + name, () => {
    const [inspection, wire] = wires(source(body));
    assert.deepEqual(inspection, {diagnostics: [], internalError: null, truncated: false});
    assert.equal(wire.internalError, null); assert.deepEqual(wire.diagnostics, []);
    assert.equal(typeof wire.source, 'string');
  });
}
test('copy integration nested borrowed receiver and concat arguments retain fresh outer replacement authority', () => {
  const unsafe = [
    'let copied=state.matrix.slice().concat([]);copied[0][0]=7;',
    'let fresh:number[][]=[];let copied=fresh.concat(state.matrix.slice());copied[0].push(7);',
    'let copied=state.children.slice().concat(state.children);let child=copied[0];child.x=7;',
  ];
  for (const body of unsafe) {
    const [inspection, wire] = wires(source(body));
    assert.deepEqual(inspection.diagnostics.map(item => item.code), ['UI2050']);
    assert.deepEqual(wire.diagnostics, inspection.diagnostics); assert.equal(wire.source, null);
  }
  for (const body of [
    'let fresh:number[][]=[];let copied=fresh.concat(state.matrix.slice());copied[0]=[7];copied.push([8]);',
    'let copied=state.children.slice().concat(state.children);copied[0]={x:7};copied.push({x:8});',
  ]) {
    const [inspection, wire] = wires(source(body));
    assert.deepEqual(inspection.diagnostics, []); assert.deepEqual(wire.diagnostics, []);
    assert.equal(typeof wire.source, 'string');
  }
});

test('copy integration corrected UI authority retains exact negative dump bytes and separate safe metadata', t => {
  const fs = require('node:fs'), path = require('node:path'), {spawnSync} = require('node:child_process');
  const {frozenJvmClasses} = require('./test-tools/frozen-jvm.cjs');
  const corrected = process.env.COALESCING_CORRECTED_UI_CLASSES || '/tmp/opencode/deal-ui-coalescing-safety-verify/classes';
  const uiRoot = process.env.COALESCING_UI_ROOT || '/home/huawei/ohos/deal/embedding-demos/dependencies/deal-ui';
  const adapter = process.env.ARKTS_UI_ADAPTER_CLASSES || '/tmp/opencode/deal-ui-coalescing-safety-verify/test-classes';
  const frameworkBytes = new Map([...framework.keys()].map(name => [name, fs.readFileSync(path.join(uiRoot, 'ui', name + '.deal'), 'utf8')]));
  const work = fs.mkdtempSync('/tmp/opencode/deal-copy-ui-integration-');
  t.after(() => fs.rmSync(work, {recursive: true, force: true}));
  const cases = [
    ['let copied=state.children.slice();copied[0].x=7;', false],
    ['let fresh:Child[]=[];let copied=fresh.concat(state.children);copied[0].x=7;', false],
    ['let copied=state.matrix.slice();copied[0][0]=7;', false],
    ['let copied=state.children.slice();copied[0]={x:7};copied.push({x:8});', true],
    ['let fresh:Child[]=[];let copied=fresh.concat(state.children);copied[0]={x:7};copied.push({x:8});', true],
  ];
  for (const [body, safe] of cases) {
    const logic = source(body), vp = path.join(work, 'view.dealui'), dp = path.join(work, 'app.deal'), pp = path.join(work, 'pack.dealui-pack');
    fs.writeFileSync(vp, view); fs.writeFileSync(dp, logic); fs.writeFileSync(pp, pack);
    const expected = spawnSync('java', ['-cp', [adapter, corrected, frozenJvmClasses()].join(path.delimiter),
      'deal.ui.UiDumpMain', vp, dp, pp, uiRoot], {encoding: 'utf8', timeout: 120000});
    assert.equal(expected.status, 0, expected.stderr);
    const actual = generateUiDump(vp, view, dp, logic, './platform-ui.dealui-pack', pack, frameworkBytes);
    if (!safe) assert.equal(actual, expected.stdout, 'raw corrected UI negative dump bytes');
    else {
      assert.ok(actual.startsWith('==SOURCE==\n')); assert.ok(expected.stdout.startsWith('==SOURCE==\n'));
      const checked = dump => dump.slice(dump.indexOf('==CHECKED==\n'));
      assert.equal(checked(actual), checked(expected.stdout), 'safe checked metadata; full source parity is not claimed');
    }
  }
});

test('copy helper summaries preserve nested provenance without borrowing the fresh outer', () => {
  const extra = 'function copy(source:Child[]):Child[]{return source.slice();}';
  const [inspection, wire] = wires(source('let copied=copy(state.children);copied[0].x=7;', extra));
  assert.deepEqual(inspection.diagnostics.map(item => item.code), ['UI2050']);
  assert.deepEqual(wire.diagnostics, inspection.diagnostics);
  const [safe] = wires(source('let copied=copy(state.children);copied[0]={x:7};copied.push({x:8});', extra));
  assert.deepEqual(safe.diagnostics, []);
});
