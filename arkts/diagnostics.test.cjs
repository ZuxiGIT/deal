const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const api = require('./src/dealui/generate-ui.ets');
const { UiParser, DamagedUiNode } = require('./src/dealui/parser.ets');
const { UiChecker } = require('./src/dealui/checker.ets');
const { UiDealGenerator } = require('./src/dealui/generator.ets');
const { UiBorrowedValueChecker } = require('./src/dealui/borrow-checker.ets');
const { UiDiagnostic } = require('./src/dealui/diagnostic.ets');
const { InspectionDiagnostics } = require('./src/dealui/inspection-diagnostics.ets');
const { CompilerDiagnostic } = require('./src/diagnostics/compiler-diagnostic.ets');
const { DiagnosticRange, DiagnosticNote } = require('./src/diagnostics/range.ets');
const { inspectDealSyntax } = require('./src/dealui/inspect-deal-syntax.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { ExportDeclaration } = require('./src/ast/nodes.ets');
const viewPath = '/app/view.dealui', dealPath = '/app/app.deal';
const packSpecifier = './platform-ui.dealui-pack';
const pack = `export class Empty {}
export class TextProps { value: string; }
export class ButtonProps { onClick?: Action; }
export component Root(props: Empty): View { children optional; }
export component Text(props: TextProps): View;
export component Button(props: ButtonProps): View { event onClick; }`;
const deal = 'export class Row { id: number; title: string; }\nexport class State { rows: Row[]; message: string; }';
const view = body => `import * as app from "./app";\nimport * as ui from "${packSpecifier}";\n// @ui-root\nexport view Main(state: app.State): View {\n ui.Root() {\n${body}\n }\n}`;
const args = (ui = view('ui.Text(value: state.message)'), logic = deal, uiPack = pack) =>
  [viewPath, ui, dealPath, logic, packSpecifier, uiPack, new Map()];
const inspect = (...input) => JSON.parse(api.inspectUiWire(...args(...input)));
const codes = result => result.diagnostics.map(d => d.code);
const triadView = view(`ui.ForEach(state.rows, row: app.Row, key: row.id) { ui.Text(value: row.title) }
ui.Text(value: state.status)
ui.Text(value: state.message)`);
const triadDeal = deal + '\nfunction remainder(n: number): number { return n % 2; }';

test('triad collects independent parser, DEAL lexer and State diagnostics', () => {
  const result = inspect(triadView, triadDeal);
  assert.equal(result.internalError, null);
  assert.equal(result.truncated, false);
  assert.deepEqual(codes(result), ['UI1014', 'E1001', 'UI2024']);
  assert.deepEqual(result.diagnostics[0].range, { file: viewPath, startLine: 6, startColumn: 1, endLine: 6, endColumn: 2 });
  assert.equal(result.diagnostics[1].range.file, dealPath);
  assert.equal(result.diagnostics[1].range.startLine, 3);
  assert.equal(result.diagnostics[1].range.startColumn, triadDeal.split('\n')[2].indexOf('%') + 1);
  assert.equal(result.diagnostics[2].expected, 'message, rows');
  assert.equal(result.diagnostics[2].actual, 'status');
  assert.deepEqual(Object.keys(result), ['diagnostics', 'internalError', 'truncated']);
  assert.equal(api.inspectUiWire(...args(triadView, triadDeal)), api.inspectUiWire(...args(triadView, triadDeal)));
});

test('recovery skips complete namespaced structural node and keeps valid sibling', () => {
  const diagnostics = new InspectionDiagnostics();
  const module = UiParser.inspectViews(viewPath, triadView, diagnostics).module;
  const children = module.views[0].nodes[0].children;
  assert.equal(children.length, 3);
  assert.ok(children[0] instanceof DamagedUiNode);
  assert.equal(children[1].arguments_.get('value').parts.join('.'), 'state.status');
  assert.equal(children[2].arguments_.get('value').parts.join('.'), 'state.message');
});

test('namespaced When recovery includes Else and does not leak lexical scopes', () => {
  const result = inspect(view('ui.When(true) { ui.Text(value: missing.a) } Else { ui.Text(value: missing.b) }\nui.Text(value: state.status)'));
  assert.deepEqual(codes(result), ['UI1014', 'UI2024']);
});

test('checked-view parser accepts Else When and uses the JVM syntax diagnostics', () => {
  const source = body => `view Main(): View { ${body} }`;
  const module = UiParser.parseViews(viewPath, source('When(first) {} Else When(next) { Box() } Else {} Tail()'));
  const [branch, sibling] = module.views[0].nodes;
  assert.equal(branch.elseNodes[0].condition.parts[0], 'next');
  assert.equal(sibling.name, 'Tail');

  for (const [body, code, message, guidance] of [
    ['When(a) {} Else Box()', 'UI1009', "Expected '{' or 'When' after Else", false],
    ['if (a) {}', 'UI1021', 'Imperative if is not a view node; use When(condition) { ... } Else { ... }', true],
    ['<Box />', 'UI1021', 'JSX is not supported; use a named component invocation', true],
    ['ForEach(rows.filter(), row: Row, key: row.id) {}', 'UI1022', 'ForEach requires a direct collection path; prepare computed collections in DEAL', true],
    ['Box({text: label})', 'UI1023', 'Object-wrapped props are not supported; write Component(prop: value)', true],
    ['Box(label)', 'UI1023', 'Positional arguments are not supported; write Component(prop: value)', true],
    ['Box(text: a, text: b)', 'UI1004', "Duplicate argument 'text'", false],
    ['Box(text: a, text: helper())', 'UI1016', 'Function calls are not supported in view expressions. Compute this value in DEAL and bind a state/row field.', false],
  ]) {
    assert.throws(() => UiParser.parseViews(viewPath, source(body)), error => {
      assert.ok(error instanceof UiDiagnostic);
      assert.equal(error.code, code);
      assert.equal(error.message, message);
      assert.deepEqual(error.facts().guidance, guidance
        ? ['Compute application values in DEAL; bind declared fields or use When/ForEach in the view.'] : []);
      return true;
    });
  }
});

test('multiple independent nodes collect in source traversal order', () => {
  const result = inspect(view('ui.Text(value: state.first)\nui.NoSuch()\nui.Text(value: state.second)'));
  assert.deepEqual(codes(result), ['UI2024', 'UI2012', 'UI2024']);
  assert.deepEqual(result.diagnostics.map(d => d.actual), ['first', '', 'second']);
});

test('bad structural prerequisite stops only its subtree', () => {
  const result = inspect(view('ForEach(state.message, row: app.Row, key: row.id) { ui.Text(value: missing.bad) }\nui.Text(value: state.status)'));
  assert.deepEqual(codes(result), ['UI2014', 'UI2024']);
});

test('invalid UI syntax excludes damaged expression and its children', () => {
  const result = inspect(view('ui.Root(bad: state.message ? "a" : "b") { ui.Text(value: missing.bad) }\nui.Text(value: state.status)'));
  assert.deepEqual(codes(result), ['UI1015', 'UI2024']);
});

test('unmatched delimiters do not produce semantic cascades', () => {
  for (const body of ['ui.Text(value: )', 'ui.Text(value: state.message', 'ui.ForEach(', 'When(', 'ui.Text(value: action app.Go())']) {
    const result = inspect(view(body));
    assert.equal(result.internalError, null, body);
    assert.ok(result.diagnostics.length > 0, body);
    assert.ok(result.diagnostics.every(d => d.code.startsWith('UI10')), JSON.stringify(result));
  }
});

test('damaged State declaration never fabricates unknown State or field', () => {
  for (const logic of ['export class State { message: ; }', 'export class State { message: string; bad: number = 1 % 2; }', 'export class State { message: string;']) {
    const result = inspect(view('ui.Text(value: state.status)'), logic);
    assert.equal(result.internalError, null);
    assert.ok(result.diagnostics.length > 0);
    assert.ok(result.diagnostics.every(d => !['UI2004', 'UI2023', 'UI2024'].includes(d.code)), JSON.stringify(result));
  }
});

test('damaged nested type blocks dependent traversal but preserves unrelated checks', () => {
  const logic = 'export class Broken { value: ; }\nexport class State { item: Broken; message: string; }';
  const result = inspect(view('ui.Text(value: state.item.value)\nui.Text(value: state.status)'), logic);
  assert.equal(result.internalError, null);
  assert.equal(result.diagnostics.filter(d => d.code === 'UI2024').length, 1);
  assert.equal(result.diagnostics.at(-1).actual, 'status');
  assert.ok(!codes(result).includes('UI2023'));
});

test('tainted declarations are excluded rather than reparsed after dropped tokens', () => {
  const diagnostics = new InspectionDiagnostics();
  const syntax = inspectDealSyntax(dealPath, triadDeal, diagnostics);
  assert.equal(syntax.damaged, true);
  assert.equal(syntax.program.statements.length, 2);
  assert.deepEqual(codes(diagnostics), ['E1001']);
  const parsed = new UiChecker().inspectDeal(dealPath, triadDeal, new InspectionDiagnostics());
  assert.ok(parsed.classes.has('State'));
  assert.ok(!parsed.functions.has('remainder'));
});

test('syntax errors in one function retain complete classes and independent diagnostics', () => {
  const result = inspect(view('ui.Text(value: state.status)'), deal + '\nfunction broken(n: number): number { let n: = 1; return n; }');
  assert.equal(result.internalError, null);
  assert.ok(result.diagnostics.some(d => d.code.startsWith('E10')));
  assert.ok(codes(result).includes('UI2024'));
});

test('recovery never reinterprets a bad inner block as outer siblings', () => {
  const result = inspect(view('ui.ForEach(state.rows, row: app.Row, key: row.id) { ui.Text(value: ) ui.Text(value: row.title) }\nui.Text(value: state.status)'));
  assert.deepEqual(codes(result), ['UI1014', 'UI2024']);
});

test('root syntax damage suppresses cardinality cascades', () => {
  const ui = view('ui.Text(value: state.message)').replace('ui.Root() {', 'ui.ForEach() {} ui.Root() {');
  assert.deepEqual(codes(inspect(ui)), ['UI1014']);
});

test('DEAL lexer errors are bounded without parsing dropped-token bodies', () => {
  const logic = deal + Array.from({ length: 40 }, (_, i) => `\nfunction bad${i}(): number { return 1 % 2; }`).join('');
  const result = inspect(undefined, logic);
  assert.equal(result.internalError, null);
  assert.equal(result.diagnostics.length, 32);
  assert.equal(result.truncated, true);
  assert.ok(result.diagnostics.every(d => d.code === 'E1001'));
});

test('extraction collects independent handler declaration diagnostics', () => {
  const logic = deal + '\n// @ui-update\nexport function bad(): State { return {}; }\n// @ui-update\nexport function other(state: State, action: Row): Row { return action; }';
  const result = inspect(view('ui.Text(value: state.status)'), logic);
  assert.deepEqual(codes(result), ['UI2034', 'UI2036', 'UI2024']);
});

test('damaged bodies are never borrow checked', () => {
  const original = UiBorrowedValueChecker.prototype.check;
  let calls = 0;
  UiBorrowedValueChecker.prototype.check = function () { calls++; throw new Error('borrowed damaged body'); };
  try {
    assert.equal(inspect(triadView, triadDeal).internalError, null);
    assert.equal(calls, 0);
  } finally { UiBorrowedValueChecker.prototype.check = original; }
});

test('unreachable handlers are not inferred from omitted damaged UI nodes', () => {
  const logic = deal + '\nexport class Go {}\n// @ui-update\nexport function go(state: State, action: Go): State { return state; }';
  const result = inspect(view('ui.ForEach(state.rows, row: app.Row, key: row.id) { ui.Button(onClick: action app.Go {}) }'), logic);
  assert.deepEqual(codes(result), ['UI1014']);
});

test('checker failure does not fabricate unreachable updates from omitted nodes', () => {
  const logic = deal + '\nexport class Go {}\n// @ui-update\nexport function go(state: State, action: Go): State { return state; }';
  const result = inspect(view('ui.NoSuch(onClick: action app.Go {})\nui.Text(value: state.status)'), logic);
  assert.deepEqual(codes(result), ['UI2012', 'UI2024']);
});

test('32 entries are exact, 33 are explicitly truncated', () => {
  for (const count of [0, 1, 31, 32, 33, 150]) {
    const result = inspect(view(Array.from({ length: count }, (_, i) => `ui.Text(value: state.bad${i})`).join('\n')));
    assert.equal(result.internalError, null);
    assert.equal(result.diagnostics.length, Math.min(count, 32));
    assert.equal(result.truncated, count > 32);
    assert.deepEqual(result.diagnostics.map(d => d.actual), Array.from({ length: Math.min(count, 32) }, (_, i) => `bad${i}`));
  }
});

test('repeated helper traversal is deduplicated without reordering', () => {
  const ui = view('Part(state: state)\nPart(state: state)') + '\nview Part(state: app.State): View { ui.Text(value: state.status) }';
  const result = inspect(ui);
  assert.deepEqual(codes(result), ['UI2024']);
});

test('collector preserves full metadata and deduplicates before truncation', () => {
  const diagnostics = new InspectionDiagnostics();
  const diagnostic = new UiDiagnostic('UI9999', 'message', viewPath, 2, 3, 'wanted', 'got', 4, 5, 'artifact');
  for (let i = 0; i < 100; i++) diagnostics.ui(diagnostic);
  assert.equal(diagnostics.diagnostics.length, 1);
  assert.equal(diagnostics.truncated, false);
  assert.deepEqual(JSON.parse(JSON.stringify(diagnostics.diagnostics[0])), {
    code: 'UI9999', severity: 'error', message: 'message',
    range: { file: viewPath, startLine: 2, startColumn: 3, endLine: 4, endColumn: 5 },
    expected: 'wanted', actual: 'got', repairArtifact: 'artifact', notes: [],
  });
  const range = DiagnosticRange.synthetic(dealPath);
  diagnostics.compiler(new CompilerDiagnostic('E9999', 'error', 'compiler', range, [new DiagnosticNote('detail', range)]));
  assert.equal(diagnostics.diagnostics[1].notes[0].message, 'detail');
  assert.equal(diagnostics.diagnostics[1].notes[0].range.file, dealPath);
});

test('inspection never enters generator, even on accepted source', () => {
  const original = UiDealGenerator.prototype.generateSession;
  UiDealGenerator.prototype.generateSession = function () { throw new Error('must not emit'); };
  try { assert.deepEqual(inspect(), { diagnostics: [], internalError: null, truncated: false }); }
  finally { UiDealGenerator.prototype.generateSession = original; }
});

test('unexpected failures stay operational while preserving collected diagnostics', () => {
  const original = UiChecker.prototype.inspectDeal;
  UiChecker.prototype.inspectDeal = function () { throw new Error('injected internal'); };
  try {
    const result = inspect(triadView);
    assert.deepEqual(codes(result), ['UI1014']);
    assert.equal(result.internalError, 'injected internal');
  } finally { UiChecker.prototype.inspectDeal = original; }
});

test('invalid pack stops dependent checking but keeps independent source diagnostics', () => {
  const result = inspect(triadView, triadDeal, 'export class Bad {');
  assert.equal(result.internalError, null);
  assert.deepEqual(codes(result), ['UI1014', 'E1001', 'UI1007']);
});

test('lexical UI and pack diagnostics retain caller source identities', () => {
  const ui = inspect(view('ui.Text(value: "unterminated)'));
  assert.deepEqual(codes(ui), ['UI1012']);
  assert.equal(ui.diagnostics[0].range.file, viewPath);
  const brokenPack = inspect(undefined, undefined, 'export class Bad { value: %; }');
  assert.deepEqual(codes(brokenPack), ['UI1013']);
  assert.equal(brokenPack.diagnostics[0].range.file, dealPath + '.pack');
});

test('legacy unexpected errors remain internal rather than model diagnostics', () => {
  const original = UiDealGenerator.prototype.generateSession;
  UiDealGenerator.prototype.generateSession = function () { throw new Error('legacy internal'); };
  try {
    const result = JSON.parse(api.generateUiWire(...args()));
    assert.deepEqual(result.diagnostics, []);
    assert.equal(result.internalError, 'legacy internal');
    assert.equal(result.source, null);
    assert.equal(api.generateUiDump(...args()), '==ERROR==\nlegacy internal\n');
  } finally { UiDealGenerator.prototype.generateSession = original; }
});

test('strict wire and dump remain singleton failures for triad', () => {
  const wire = JSON.parse(api.generateUiWire(...args(triadView, triadDeal)));
  assert.equal(wire.source, null);
  assert.equal(wire.augmentation, null);
  assert.equal(wire.checked, null);
  assert.equal(wire.internalError, null);
  assert.deepEqual(codes(wire), ['UI1014']);
  assert.match(api.generateUiDump(...args(triadView, triadDeal)), /^==DIAGNOSTIC==\nUI1014\n/);
  assert.throws(() => api.generateUi(...args(triadView, triadDeal)), error => error instanceof UiDiagnostic && error.code === 'UI1014');
});

test('accepted corpus inspection does not change strict generation bytes', () => {
  const directory = path.resolve(__dirname, '../test/parity-ui/cases/kanban');
  const read = file => fs.readFileSync(file, 'utf8');
  const framework = new Map(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session'].map(name => [name, read(path.resolve(__dirname, '../../ui/ui', name + '.deal'))]));
  const input = [directory + '/view.dealui', read(directory + '/view.dealui'), directory + '/app.deal', read(directory + '/app.deal'), packSpecifier, read(directory + '/pack.dealui-pack'), framework];
  const before = api.generateUiWire(...input);
  assert.equal(JSON.parse(before).diagnostics.length, 0);
  assert.deepEqual(JSON.parse(api.inspectUiWire(...input)), { diagnostics: [], internalError: null, truncated: false });
  assert.equal(api.generateUiWire(...input), before);
});

function originalSyntax(source) {
  const lexed = new Lexer(source, dealPath).tokenize();
  return { lexed, parsed: new Parser(lexed.tokens, dealPath, lexed.directiveEvents).parse() };
}

test('DEAL 1.6 diagnoses object spread at the ellipsis with explicit-field guidance', () => {
  const syntax = body => {
    const source = `// 😀\nfunction copy(state: Row): Row { return ${body}; }`;
    const lexed = new Lexer(source, dealPath, false, true).tokenize();
    assert.deepEqual(lexed.diagnostics, []);
    return {source, diagnostics: new Parser(lexed.tokens, dealPath, lexed.directiveEvents, true).parse().diagnostics};
  };
  for (const body of ['{...state, id: 1}', '{id: 1, ...state}']) {
    const {source, diagnostics} = syntax(body);
    assert.deepEqual(codes({diagnostics}), ['E1042']);
    const [{facts, range}] = diagnostics;
    assert.equal(range.startScalarOffset, source.indexOf('...'));
    assert.equal(source.slice(range.startScalarOffset, range.endScalarOffset), '...');
    assert.equal(facts.reason, 'syntax.subset.object-spread');
    assert.deepEqual(facts.guidance, [
      'Write the intended class/Record fields explicitly, preserving evaluation order and optional-field presence.',
    ]);
  }
  assert.deepEqual(syntax('{id: state.id}').diagnostics, []);
  const invalidKey = syntax('{, id: 1}').diagnostics[0];
  assert.equal(invalidKey.code, 'E1038');
  assert.deepEqual(invalidKey.facts.guidance, []);
  const {source, diagnostics} = syntax('{id: 1');
  assert.equal(diagnostics[0].code, 'E1006');
  assert.deepEqual(diagnostics[0].facts.guidance, ['Close the delimiter opened at the related location.']);
  assert.equal(diagnostics[0].notes[0].range.startScalarOffset, source.indexOf('{id'));
});

function inspectedSyntax(source) {
  const diagnostics = new InspectionDiagnostics();
  const syntax = inspectDealSyntax(dealPath, source, diagnostics);
  return { syntax, diagnostics };
}

function syntaxDiagnostics(source) {
  const original = originalSyntax(source);
  const diagnostics = new InspectionDiagnostics();
  for (const diagnostic of [...original.lexed.diagnostics, ...original.parsed.diagnostics]) diagnostics.compiler(diagnostic);
  return JSON.parse(JSON.stringify(diagnostics.diagnostics));
}

function declarationNames(syntax) {
  return syntax.program.statements.map(statement => (statement instanceof ExportDeclaration ? statement.declaration : statement).name);
}

for (const statement of ['if(true){} else {}', 'try {} catch(e){}', 'let value:number={value:1}.value;']) {
  test(`whole-source parser owns valid statement boundaries: ${statement}`, () => {
    const source = statement + '\n' + deal;
    const original = originalSyntax(source);
    assert.deepEqual(original.lexed.diagnostics, []);
    assert.deepEqual(original.parsed.diagnostics, []);
    const { syntax, diagnostics } = inspectedSyntax(source);
    assert.equal(syntax.damaged, false);
    assert.deepEqual(syntax.program, original.parsed.program);
    assert.deepEqual(diagnostics.diagnostics, []);
    assert.deepEqual(codes(inspect(view('ui.Text(value: state.status)'), source)), ['UI2024']);
  });
}

test('missing statement terminator preserves original E1053 without losing following classes', () => {
  const source = 'let n:number=1\nexport class Row {value:string;}\nexport class State { item:Row;message:string;}';
  const { syntax, diagnostics } = inspectedSyntax(source);
  assert.equal(syntax.damaged, true);
  assert.deepEqual(JSON.parse(JSON.stringify(diagnostics.diagnostics)), syntaxDiagnostics(source));
  assert.deepEqual(codes(diagnostics), ['E1053']);
  assert.deepEqual(declarationNames(syntax), ['State']);
  assert.ok(syntax.damagedClasses.has('Row'));
  const originalState = originalSyntax(source).parsed.program.statements.at(-1);
  assert.deepEqual(syntax.program.statements[0], originalState);
  const result = inspect(view('ui.Text(value: state.item.value)\nui.Text(value: state.status)'), source);
  assert.equal(result.internalError, null);
  assert.deepEqual(codes(result), ['E1053', 'UI2024']);
  assert.equal(result.diagnostics[1].actual, 'status');
});

test('lexical error between declarations taints neither adjacent declaration', () => {
  const source = 'export class State {message:string;}\n%\nfunction unrelated():number{return 1;}';
  const { syntax, diagnostics } = inspectedSyntax(source);
  assert.deepEqual(declarationNames(syntax), ['State', 'unrelated']);
  assert.deepEqual([...syntax.damagedClasses], []);
  assert.deepEqual(JSON.parse(JSON.stringify(diagnostics.diagnostics)), syntaxDiagnostics(source));
  const original = originalSyntax(source).parsed.program;
  assert.deepEqual(syntax.program.statements, original.statements);
  const result = inspect(view('ui.Text(value: state.status)'), source);
  assert.deepEqual(codes(result), ['E1001', 'UI2024']);
  assert.equal(result.internalError, null);
});

test('dangling declaration directives preserve original diagnostics and clean State', () => {
  for (const suffix of ['\n// @jsonable', '\n// @jsonable extra', '\n// @jsonable\n// @jsonable']) {
    const source = 'export class State {message:string;}' + suffix;
    const { syntax, diagnostics } = inspectedSyntax(source);
    assert.deepEqual(JSON.parse(JSON.stringify(diagnostics.diagnostics)), syntaxDiagnostics(source));
    assert.deepEqual(declarationNames(syntax), ['State']);
    assert.equal(syntax.damagedClasses.size, 0);
    const result = inspect(view('ui.Text(value: state.status)'), source);
    assert.deepEqual(result.diagnostics.slice(0, -1), syntaxDiagnostics(source));
    assert.equal(result.diagnostics.at(-1).code, 'UI2024');
    assert.equal(result.internalError, null);
  }
});

test('lexically tainted function is excluded and dropped-token parser cascades are suppressed', () => {
  const source = 'export class State {message:string;}\nfunction broken():number{return 1 % 2;}\nfunction clean():number{return 3;}';
  const { syntax, diagnostics } = inspectedSyntax(source);
  assert.deepEqual(declarationNames(syntax), ['State', 'clean']);
  assert.deepEqual(codes(diagnostics), ['E1001']);
  const original = originalSyntax(source);
  const expected = new InspectionDiagnostics();
  for (const diagnostic of original.lexed.diagnostics) expected.compiler(diagnostic);
  assert.deepEqual(diagnostics.diagnostics, expected.diagnostics);
  assert.deepEqual(syntax.program.statements.at(-1), original.parsed.program.statements.at(-1));
});

test('all excluded class declarations remain unavailable even after parser recovery', () => {
  const cases = [
    'export class Broken { value: ; }\nexport class State {message:string;}',
    'export class Broken { value:string;\nexport class State {message:string;}',
    'export class Broken value:string;\nexport class State {message:string;}',
    'export class Broken {value:string;}\nlet n:number=1\nexport class Other {value:string;}\nexport class State {message:string;}',
  ];
  for (const source of cases) {
    const { syntax, diagnostics } = inspectedSyntax(source);
    const original = originalSyntax(source);
    assert.equal(syntax.damaged, true);
    assert.deepEqual(JSON.parse(JSON.stringify(diagnostics.diagnostics)), syntaxDiagnostics(source));
    const retained = declarationNames(syntax);
    for (const name of ['Broken', ...(source.includes('class Other') ? ['Other'] : []), 'State']) {
      if (!retained.includes(name)) assert.ok(syntax.damagedClasses.has(name), name);
    }
    for (const statement of syntax.program.statements) assert.ok(original.parsed.program.statements.some(node => JSON.stringify(node) === JSON.stringify(statement)));
  }
});

test('partial parsing does not invent errors at compound statement braces', () => {
  for (const statement of ['if(true){} else {}', 'try {} catch(e){}', 'let value:number={value:1}.value;']) {
    const source = statement + '\nlet n:number=1\n' + deal;
    const { diagnostics } = inspectedSyntax(source);
    assert.deepEqual(JSON.parse(JSON.stringify(diagnostics.diagnostics)), syntaxDiagnostics(source));
    assert.deepEqual(codes(diagnostics), ['E1053']);
  }
});

test('syntax taint uses scalar offsets around supplementary characters', () => {
  const source = 'let label:string="😀";\nexport class State {message:string;}\n%\nfunction clean():number{return 1;}';
  const { syntax, diagnostics } = inspectedSyntax(source);
  assert.deepEqual(declarationNames(syntax), ['State', 'clean']);
  assert.deepEqual(JSON.parse(JSON.stringify(diagnostics.diagnostics)), syntaxDiagnostics(source));
  assert.deepEqual(codes(inspect(view('ui.Text(value: state.status)'), source)), ['E1001', 'UI2024']);
});

test('whole-source inspection invokes the original Parser exactly once', () => {
  const original = Parser.prototype.parse;
  let calls = 0;
  Parser.prototype.parse = function () { calls++; return original.call(this); };
  try {
    const source = 'if(true){} else {}\ntry {} catch(e){}\nlet value:number={value:1}.value;\n' + deal;
    assert.equal(inspectedSyntax(source).syntax.damaged, false);
    assert.equal(calls, 1);
  } finally { Parser.prototype.parse = original; }
});

test('whole-source syntax recovery has bounded progress and diagnostic budgets', () => {
  const script = `require('./host-loader.cjs');
    const {inspectDealSyntax}=require('./src/dealui/inspect-deal-syntax.ets');
    const {InspectionDiagnostics}=require('./src/dealui/inspection-diagnostics.ets');
    const prefixes=['export class Bad','function broken()', 'export class Bad {value:', 'if(true){} else', 'try {} catch(e)', 'let value:number={value:1}.value', '// @jsonable'];
    const suffixes=['', ';', '{}', '{', '}', '[]', '(]', '%', '\\nexport class State {message:string;}'];
    for(const prefix of prefixes) for(const suffix of suffixes) {
      const diagnostics=new InspectionDiagnostics();
      inspectDealSyntax('app.deal',prefix+suffix,diagnostics);
      if(diagnostics.diagnostics.length>32) throw Error('budget exceeded');
    }
    const diagnostics=new InspectionDiagnostics();
    inspectDealSyntax('app.deal',Array.from({length:100},()=> '// @jsonable').join('\\n'),diagnostics);
    if(diagnostics.diagnostics.length!==32 || !diagnostics.truncated) throw Error('missing truncation');`;
  const result = spawnSync(process.execPath, ['-e', script], { cwd: __dirname, encoding: 'utf8', timeout: 15000 });
  assert.equal(result.error, undefined, result.error?.message);
  assert.equal(result.status, 0, result.stderr);
});

test('malformed input and recovery have bounded progress in isolated process', () => {
  const script = `require('./host-loader.cjs');
    const { inspectUiWire } = require('./src/dealui/generate-ui.ets');
    const prefixes = ['ui.ForEach', 'ui.When', 'ForEach', 'When', 'ui.Root', '', '}', 'Else'];
    const tails = ['', '(', '()', '(state.rows, row: app.Row, key: row.id)', '{', '{}', '(] {', '() { ui.Text(value: state.bad) } Else {}'];
    for (const prefix of prefixes) for (const tail of tails) {
      const source = ${JSON.stringify(view('BODY'))}.replace('BODY', prefix + tail);
      const result = JSON.parse(inspectUiWire(${JSON.stringify(viewPath)}, source, ${JSON.stringify(dealPath)}, ${JSON.stringify(deal)}, ${JSON.stringify(packSpecifier)}, ${JSON.stringify(pack)}, new Map()));
      if (result.diagnostics.length > 32 || result.internalError !== null) throw Error(JSON.stringify({prefix,tail,result}));
    }`;
  const result = spawnSync(process.execPath, ['-e', script], { cwd: __dirname, encoding: 'utf8', timeout: 15000 });
  assert.equal(result.error, undefined, result.error?.message);
  assert.equal(result.status, 0, result.stderr);
});
