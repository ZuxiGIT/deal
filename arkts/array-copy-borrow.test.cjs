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
  'borrowed-pop': 'state.values.pop();',
  'borrowed-splice': 'state.values.splice(0,1);',
  'pop-inner-alias': 'let copied=state.children.slice();let child=copied.pop() as Child;child.x=7;',
  'splice-inner-alias': 'let copied=state.children.slice();let removed=copied.splice(0,1);removed[0].x=7;',
  'pop-nested-array': 'let copied=state.matrix.slice();let row=copied.pop() as number[];row.push(7);',
  'splice-nested-array': 'let copied=state.matrix.slice();let removed=copied.splice(0,1);removed[0].push(7);',
  'splice-rebound-borrowed-receiver': 'let xs=state.values;xs.splice((xs=[8]).length-1,1);',
  'splice-rebound-removed-alias': 'let xs=state.children.slice();let cut=xs.splice((xs=[{x:8}]).length-1,1);cut[0].x=7;',
  'alias-push-pop': 'let owned:Child[]=[];let alias=owned;alias.push(state.children[0]);let child=owned.pop() as Child;child.x=7;',
  'alias-push-splice': 'let owned:Child[]=[];let alias=owned;alias.push(state.children[0]);let removed=owned.splice(0,1);removed[0].x=7;',
  'alias-rebound-push-pop': 'let owned:Child[]=[];let alias=owned;alias.push(state.children[0]);alias=[{x:8}];let child=owned.pop() as Child;child.x=7;',
  'splice-argument-alias-push': 'let owned:Child[]=[{x:8}];let alias=owned;let cut=owned.splice(alias.push(state.children[0])-1,1);cut[0].x=7;',
  'alias-push-in-branch': 'let owned:Child[]=[{x:8}];let alias=owned;if(state.values.length>0){alias.push(state.children[0]);}let child=owned.pop() as Child;child.x=7;',
  'alias-index-pop': 'let owned:Child[]=[{x:8}];let alias=owned;alias[0]=state.children[0];let child=owned.pop() as Child;child.x=7;',
  'alias-index-splice': 'let owned:Child[]=[{x:8}];let alias=owned;alias[0]=state.children[0];let cut=owned.splice(0,1);cut[0].x=7;',
  'shared-site-through-shadow': 'let owned:Child[]=[{x:8}];{let owned:Child[]=owned;let alias=owned;alias.push(state.children[0]);}let child=owned.pop() as Child;child.x=7;',
  'alias-index-saved-before-index': 'let owned:Child[]=[{x:8}];let alias=owned;alias[(alias=[{x:9}]).length-1]=state.children[0];let child=owned.pop() as Child;child.x=7;',
  'alias-index-saved-before-rhs': 'let owned:Child[]=[{x:8}];let alias=owned;alias[0]=(alias=[state.children[0]])[0];let cut=owned.splice(0,1);cut[0].x=7;',
  'borrowed-index-saved-before-index': 'let alias=state.children;alias[(alias=[{x:8}]).length-1]={x:9};',
  'index-rebind-current-pop': 'let owned:Child[]=[{x:8}];let alias=owned;alias[(alias=[{x:10}]).length-1]=state.children[0];let child=alias.pop() as Child;child.x=7;',
  'index-rebind-current-splice': 'let owned:Child[]=[{x:8}];let alias=owned;alias[(alias=[{x:10}]).length-1]=state.children[0];let cut=alias.splice(0,1);cut[0].x=7;',
  'index-rebind-borrowed-current': 'let alias:Child[]=[{x:8}];alias[(alias=state.children).length-1]={x:9};',
  'rhs-rebind-borrowed-current': 'let alias:Child[]=[{x:8}];alias[0]=(alias=state.children)[0];',
  'index-and-rhs-rebind-intermediate-site': 'let alias:Child[]=[{x:8}];let middle:Child[]=[{x:9}];alias[(alias=middle).length-1]=(alias=state.children.slice())[0];let child=middle.pop() as Child;child.x=7;',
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
  'pop-fresh-array': 'let copied=state.values.slice();copied.pop();',
  'splice-fresh-array': 'let copied=state.children.slice();let removed=copied.splice(0,1);removed[0]={x:7};removed.push({x:8});',
  'splice-rebound-owned-receiver': 'let xs=[8];xs.splice((xs=state.values).length-1,1);',
  'alias-push-fresh-pop': 'let owned:Child[]=[];let alias=owned;alias.push({x:8});let child=owned.pop() as Child;child.x=7;',
  'alias-push-fresh-splice': 'let owned:Child[]=[];let alias=owned;alias.push({x:8});let cut=owned.splice(0,1);cut[0].x=7;',
  'alias-rebound-before-push': 'let owned:Child[]=[{x:8}];let alias=owned;alias=[];alias.push(state.children[0]);let child=owned.pop() as Child;child.x=7;',
  'owned-rebound-after-push': 'let owned:Child[]=[];let alias=owned;alias.push(state.children[0]);owned=[{x:8}];let cut=owned.splice(0,1);cut[0].x=7;',
  'non-alias-push': 'let owned:Child[]=[{x:8}];let other:Child[]=[];other.push(state.children[0]);let child=owned.pop() as Child;child.x=7;',
  'splice-rebound-fresh-removed': 'let owned:Child[]=[{x:8}];let cut=owned.splice((owned=state.children).length-1,1);cut[0].x=7;',
  'pop-fresh-after-shadow-block': 'let owned:Child[]=[{x:8}];{let owned:Child[]=[];let alias=owned;alias.push(state.children[0]);}let child=owned.pop() as Child;child.x=7;',
  'splice-fresh-after-shadow-branch': 'let owned:Child[]=[{x:8}];if(state.values.length>0){let owned:Child[]=[];let alias=owned;alias.push(state.children[0]);}let cut=owned.splice(0,1);cut[0].x=7;',
  'pop-fresh-after-alias-index': 'let owned:Child[]=[{x:8}];let alias=owned;alias[0]={x:9};let child=owned.pop() as Child;child.x=7;',
  'splice-fresh-after-non-alias-index': 'let owned:Child[]=[{x:8}];let other:Child[]=[{x:9}];other[0]=state.children[0];let cut=owned.splice(0,1);cut[0].x=7;',
  'splice-fresh-after-index-rebind': 'let owned:Child[]=[{x:8}];let alias=owned;alias[(alias=[state.children[0]]).length-1]={x:9};let cut=owned.splice(0,1);cut[0].x=7;',
  'index-rebind-fresh-current-pop': 'let owned:Child[]=[{x:8}];let alias=owned;alias[(alias=[{x:10}]).length-1]={x:9};let child=alias.pop() as Child;child.x=7;',
  'index-rebind-fresh-current-splice': 'let owned:Child[]=[{x:8}];let alias=owned;alias[(alias=[{x:10}]).length-1]={x:9};let cut=alias.splice(0,1);cut[0].x=7;',
  'index-rebind-unrelated-array': 'let owned:Child[]=[{x:8}];let alias=owned;let other:Child[]=[{x:9}];alias[(other=state.children).length-1]={x:10};let child=alias.pop() as Child;child.x=7;',
  'rhs-rebind-fresh-current': 'let owned:Child[]=[{x:8}];let alias=owned;alias[0]=(alias=[{x:10}])[0];let cut=alias.splice(0,1);cut[0].x=7;',
})) {
  test('fresh outer ownership stays mutable: ' + name, () => {
    const [inspection, wire] = wires(source(body));
    assert.deepEqual(inspection, {diagnostics: [], internalError: null, truncated: false});
    assert.equal(wire.internalError, null); assert.deepEqual(wire.diagnostics, []);
    assert.equal(typeof wire.source, 'string');
  });
}
// The UI parser remains legacy. Optional-chain production support must not
// silently admit removal expressions that this borrow walker cannot analyze.
for (const [name, body] of Object.entries({
  'fresh-pop': 'let xs:Child[]=[{x:8}];xs?.pop();',
  'borrowed-splice': 'let xs=state.children.slice();xs?.splice(0,1);',
})) {
  test('legacy UI rejects optional removal syntax: ' + name, () => {
    const [inspection, wire] = wires(source(body));
    assert.equal(inspection.internalError, null); assert.equal(wire.internalError, null);
    assert.deepEqual(inspection.diagnostics.map(item => item.code), ['E1037', 'E1007']);
    assert.deepEqual(wire.diagnostics.map(item => item.code), ['E1037']);
    assert.equal(wire.source, null);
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
