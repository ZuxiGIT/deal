const assert = require('node:assert/strict');
const test = require('node:test');
require('./host-loader.cjs');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { ClassDeclaration, FunctionDeclaration } = require('./src/ast/nodes.ets');
const { UiBorrowedValueChecker } = require('./src/dealui/borrow-checker.ets');
const { generateUiWire, inspectUiWire } = require('./src/dealui/generate-ui.ets');

const pack = 'export class Empty {} export class ButtonProps {onClick:Action;} '
  + 'export component Root(props:Empty):View{children optional;} '
  + 'export component Button(props:ButtonProps):View{event onClick;}';
const view = 'import * as app from "./app"; import * as ui from "./platform-ui.dealui-pack";\n'
  + '// @ui-root\nexport view Main(state:app.State):View{ui.Root(){ui.Button(onClick:action app.Go {})}}';
function source(body, callback = '(x:State)=>void', change = 'value.x=4;', extra = '') {
  return 'export class Child{x:number;} export class State{x:number;child:Child;} export class Go{} '
    + `function change(value:${callback === '(x:State)=>void' ? 'State' : callback === '(x:Child)=>void' ? 'Child' : 'number'}):void{${change}} ${extra} `
    + `function apply(state:State,cb:${callback}):void{${body}}\n`
    + '// @ui-update\nexport function update(state:State,action:Go):State{apply(state,change);return state;}';
}
function borrowed(logic) {
  const file = '/app/app.deal';
  const lexed = new Lexer(logic, file, false, true).tokenize();
  assert.deepEqual(lexed.diagnostics, []);
  const parsed = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse();
  assert.deepEqual(parsed.diagnostics, []);
  const classes = new Map();
  const functions = new Map();
  for (const declaration of parsed.program.statements) {
    const node = declaration.declaration || declaration;
    if (node instanceof ClassDeclaration) classes.set(node.name, node);
    if (node instanceof FunctionDeclaration) functions.set(node.name, node);
  }
  new UiBorrowedValueChecker(file, classes, functions).check(new Set(['update']));
}
const args = logic => ['/app/view.dealui', view, '/app/app.deal', logic,
  './platform-ui.dealui-pack', pack, new Map()];
const cases = {
  direct: source('cb(state??state);'),
  'inferred-alias': source('let chosen=state??state;cb(chosen);'),
  'nested-nullish': source('cb(null??(undefined??(state??state)));'),
  'nullable-alias': source('let value:State|null=state;cb(value??state);'),
  'fresh-fallback': source('cb(state??{x:0,child:{x:1}});'),
  'borrowed-fallback': source('cb(null??state);'),
  'function-valued-callee': source('(cb??cb)(state??state);'),
  'function-fallback-callee': source('(null??cb)(null??state);'),
  'nested-reference-field': source('cb((state??state).child);', '(x:Child)=>void', 'value.x=4;'),
  'inferred-field-alias': source('let chosen=state??state;cb(chosen.child);', '(x:Child)=>void', 'value.x=4;'),
};
for (const [name, logic] of Object.entries(cases)) {
  test('borrowed coalescing rejects: ' + name, () => {
    assert.throws(() => borrowed(logic), error => error.code === 'UI2051'
      && error.message === "UI handler parameter 'state' is borrowed immutable: value is passed to helper 'apply' which may mutate it");
    const wire = JSON.parse(generateUiWire(...args(logic)));
    const inspection = JSON.parse(inspectUiWire(...args(logic)));
    assert.equal(wire.internalError, null);
    assert.equal(inspection.internalError, null);
    assert.equal(inspection.truncated, false);
    assert.deepEqual(wire.diagnostics.map(item => item.code), ['UI2051']);
    assert.deepEqual(inspection.diagnostics, wire.diagnostics);
    const control = JSON.parse(generateUiWire(...args(logic.replace(/function apply[^\n]+/, 'function apply(state:State,cb:(x:State)=>void):void{cb(state);}'))));
    assert.deepEqual(wire.diagnostics, control.diagnostics, 'canonical borrowed-boundary metadata');
    assert.equal(wire.source, null);
  });
}
for (const [name, logic] of Object.entries({
  'fresh-only': source('let fresh:State={x:0,child:{x:1}};cb(fresh??fresh);'),
  'nullish-fresh': source('let fresh:State={x:0,child:{x:1}};cb(null??fresh);'),
  'fresh-nested': source('let fresh:State={x:0,child:{x:1}};cb((fresh??fresh).child);', '(x:Child)=>void', 'value.x=4;'),
  'primitive-projection': source('cb((state??state).x);', '(x:number)=>void', ''),
  'primitive-inferred-alias': source('let chosen=state??state;cb(chosen.x);', '(x:number)=>void', ''),
  'primitive-nullish': source('cb(state.x??0);', '(x:number)=>void', ''),
})) {
  test('borrowed coalescing keeps safe analysis: ' + name, () => {
    assert.doesNotThrow(() => borrowed(logic));
    const inspection = JSON.parse(inspectUiWire(...args(logic)));
    assert.deepEqual(inspection, { diagnostics: [], internalError: null, truncated: false });
    // No generation assertion: an empty framework is deliberately insufficient to generate a UI.
  });
}
