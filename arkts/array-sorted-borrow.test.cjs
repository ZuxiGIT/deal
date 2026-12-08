const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
require('./host-loader.cjs');
const { generateUiDump, generateUiWire, inspectUiWire } = require('./src/dealui/generate-ui.ets');

// Explicit corrected UI2b reference; never compile or modify that oracle here.
const uiClasses = process.env.ARKTS_CORRECTED_UI_CLASSES;
const uiAdapters = process.env.ARKTS_UI_ADAPTER_CLASSES;
const uiRoot = process.env.ARKTS_UI_ROOT;
assert.ok(uiClasses && uiAdapters && uiRoot, 'explicit corrected UI2b, adapter and framework paths required');
const compilerClasses = frozenJvmClasses();
const framework = new Map(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session']
  .map(name => [name, fs.readFileSync(path.join(uiRoot, 'ui', name + '.deal'), 'utf8')]));
const pack = 'export class Empty {} export class ButtonProps {onClick:Action;} '
  + 'export component Root(props:Empty):View{children optional;} '
  + 'export component Button(props:ButtonProps):View{event onClick;}';
const view = 'import * as app from "./app"; import * as ui from "./platform-ui.dealui-pack";\n'
  + '// @ui-root\nexport view Main(state:app.State):View{ui.Root(){ui.Button(onClick:action app.Go {})}}';
const cases = {
  'sorting integration receiver and concat argument elements stay borrowed': ['let fresh:Child[]=[];let copy=fresh.concat(state.items.slice()).toSorted(function(a:Child,b:Child):number{return a.x-b.x;}).slice();copy[0].x=4;', false],
  'sorting integration concat receiver elements stay borrowed': ['let fresh:Child[]=[];let copy=state.items.slice().concat(fresh).toSorted(function(a:Child,b:Child):number{return 0;});copy[0].x=4;', false],
  'sorting integration comparator nested elements after concat': ['let fresh:number[][]=[];fresh.concat(state.rows.slice()).toSorted(function(a:number[],b:number[]):number{a.push(7);return 0;});', false],
  'sorting integration comparator captured borrowed receiver': ['let copy=state.items.slice().concat([]);copy.toSorted(function(a:Child,b:Child):number{state.items[0].x=4;return 0;});', false],
  'sorting integration mutable outer across copy sort chains': ['let fresh:Child[]=[];let copy=fresh.concat(state.items.slice()).toSorted(function(a:Child,b:Child):number{return a.x-b.x;}).slice().concat([]);copy[0]={x:4};copy.push({x:5});', true],
  'sorting integration nested array outer remains mutable': ['let fresh:number[][]=[];let copy=fresh.concat(state.rows).toSorted(function(a:number[],b:number[]):number{return 0;});copy[0]=[4];copy.push([5]);', true],
  'borrowed nested element': ['let copy=state.items.toSorted(function(a:Child,b:Child):number{return a.x-b.x;});copy[0].x=4;', false],
  'borrowed nested array': ['let copy=state.rows.toSorted(function(a:number[],b:number[]):number{return 0;});copy[0][0]=4;', false],
  'inline comparator mutation': ['state.items.toSorted(function(a:Child,b:Child):number{a.x=4;return 0;});', false],
  'named comparator mutation': ['state.items.toSorted(change);', false],
  'fresh mutable outer slot': ['let copy=state.items.toSorted(function(a:Child,b:Child):number{return a.x-b.x;});copy[0]={x:4};copy.push({x:5});', true],
  'copied inner remains borrowed in comparator': ['let copy=state.items.toSorted(function(a:Child,b:Child):number{return 0;});copy.toSorted(function(a:Child,b:Child):number{b.x=4;return 0;});', false],
};
for (const [label, [body, accepted]] of Object.entries(cases)) {
  test('toSorted UI2b ownership: ' + label, t => {
    const directory = fs.mkdtempSync('/tmp/opencode/deal-sorted-borrow-');
    t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
    const logic = 'export class Child{x:number;} export class State{items:Child[];rows:number[][];} export class Go{} '
      + 'export function initialState():State{return {items:[{x:1}],rows:[[1]]};} '
      + 'function change(a:Child,b:Child):number{a.x=4;return 0;} '
      + '\n// @ui-update\nexport function update(state:State,action:Go):State{' + body + 'return state;}';
    const viewPath = path.join(directory, 'view.dealui');
    const dealPath = path.join(directory, 'app.deal');
    const packPath = path.join(directory, 'pack.dealui-pack');
    fs.writeFileSync(viewPath, view); fs.writeFileSync(dealPath, logic); fs.writeFileSync(packPath, pack);
    const jvm = spawnSync('java', ['-cp', [uiAdapters, uiClasses, compilerClasses].join(':'),
      'deal.ui.UiDumpMain', viewPath, dealPath, packPath, uiRoot], { encoding: 'utf8', timeout: 120000 });
    assert.equal(jvm.status, 0, jvm.stderr);
    const args = [viewPath, view, dealPath, logic, './platform-ui.dealui-pack', pack, framework];
    const wire = JSON.parse(generateUiWire(...args));
    const inspection = JSON.parse(inspectUiWire(...args));
    assert.equal(wire.internalError, null);
    assert.equal(inspection.internalError, null);
    assert.equal(inspection.truncated, false);
    assert.deepEqual(inspection.diagnostics, wire.diagnostics);
    const dump = generateUiDump(...args);
    if (accepted) {
      assert.deepEqual(wire.diagnostics, []);
      assert.ok(wire.source);
      assert.ok(dump.startsWith('==SOURCE==\n'));
      assert.ok(jvm.stdout.startsWith('==SOURCE==\n'), 'corrected UI2b positive admission');
    } else {
      assert.deepEqual(wire.diagnostics.map(item => item.code), [label === 'named comparator mutation' ? 'UI2051' : 'UI2050']);
      assert.equal(wire.source, null);
      assert.equal(dump, jvm.stdout, 'strict corrected UI2b diagnostic dump bytes');
    }
  });
}
