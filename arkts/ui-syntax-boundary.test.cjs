const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const { lexUiSyntax, UiSyntaxTokenKind: K, UiSyntaxUnavailable } = require('./src/dealui/syntax-tokens.ets');
const { parseUiSyntaxParameters } = require('./src/dealui/syntax-parameters.ets');
const { parseUiSyntaxViews, UiSyntaxCall, UiSyntaxWhen, UiSyntaxForEach } = require('./src/dealui/syntax-views.ets');
const { uiSyntaxViewFacts } = require('./src/dealui/syntax-view-facts.ets');
const { Literal, PathExpr, Unary, Binary, Has, Action } = require('./src/dealui/model.ets');
const { UiDiagnostic } = require('./src/dealui/diagnostic.ets');
const core = process.env.DEAL_UI_ANNOTATION_CORE_CLASSES;
const ui = process.env.DEAL_UI_ANNOTATION_UI_CLASSES;
const regions = process.env.DEAL_FRAGMENT_REGIONS_JAVA;
const evidence = process.env.DEAL_UI_SYNTAX_EVIDENCE;
assert.ok(core && ui && regions && evidence, 'Current JVM core/UI, FragmentRegions and evidence paths required');
const work = fs.mkdtempSync(path.join(evidence, 'boundary-'));
const classes = path.join(work, 'classes');
const empty = path.join(work, 'empty');
fs.mkdirSync(classes); fs.mkdirSync(empty);
const cp = [classes, core, ui].join(path.delimiter);
function command(program, args) {
  const r = spawnSync(program, args, { encoding: 'utf8', timeout: 30000 });
  assert.ifError(r.error); assert.equal(r.status, 0, r.stderr); assert.equal(r.stderr, '');
  return r.stdout;
}
command('javac', ['--release', '25', '-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', cp, '-d', classes,
  regions, path.join(path.dirname(regions), 'FragmentSyntax.java'), path.join(__dirname, 'test-tools/UiSyntaxBoundaryOracle.java')]);
function oracle(name, source) {
  const file = path.join(work, name + '.dealui');
  fs.writeFileSync(file, source);
  const raw = command('java', ['-cp', cp, 'UiSyntaxBoundaryOracle', file]);
  fs.writeFileSync(file + '.jvm.json', raw);
  return [file, JSON.parse(raw)];
}
const span = s => [s.line, s.column, s.endLine, s.endColumn];
const type = t => [t.name, t.optional, t.undefined, t.dimensions, t.readonlyLayers, t.nullableElements, t.undefinedElements];
const parameters = p => p.parameters.map(x => [x.name, type(x.type)]);
function parse(file, source) {
  const tokens = lexUiSyntax(file, source);
  return parseUiSyntaxParameters(tokens, tokens.findIndex(x => x.at('(')));
}
function error(file, source) {
  try { parse(file, source); } catch (e) {
    assert.ok(e instanceof UiDiagnostic, e.stack);
    return ['error', e.code, e.message, e.file, e.line, e.column, e.endLine, e.endColumn, e.expected, e.actual];
  }
  assert.fail('Expected rejection');
}

test('compiler tokens and root metadata preserve physical UTF-16, CRLF and decoded literal boundaries', () => {
  const source = '/* 🛰 // @ui-root */\r\nimport * as ui from "./p\\u0061ck";\r\n// @ui-root  \r\nexport view Review(x: readonly (models.Row | undefined)[]): View { ui.Section(label: "🛰 // @ui-root") { When(x) { ui.Text(text: "a\\\r\nb") } Else { ui.Empty() } } }';
  const [file, jvm] = oracle('metadata', source);
  assert.equal(jvm[0], 'ok');
  const tokens = lexUiSyntax(file, source);
  assert.equal(tokens.filter(t => t.text === '@ui-root').length, 1);
  assert.deepEqual(span(tokens.find(t => t.text === '@ui-root').span), [3, 1, 3, 13]);
  const module = tokens.find(x => x.kind === K.STRING);
  assert.equal(module.text, jvm[1][0][1]);
  assert.equal(module.raw, '"./p\\u0061ck"');
  const p = parse(file, source);
  assert.deepEqual(parameters(p), jvm[2][0][3]);
  assert.equal(tokens[p.next].text, ':');
  assert.deepEqual(jvm[3].views[0].elements, ['ui.Section', 'ui.Text', 'ui.Empty']);
  assert.equal(jvm[3].views[0].sections, 1);
  for (const token of tokens) assert.equal(source.slice(token.start, token.end), token.raw);
  const continued = tokens.find(x => x.kind === K.STRING && x.text === 'ab');
  assert.equal(continued.span.line, 4); assert.equal(continued.span.endLine, 5);
  assert.equal(continued.span.endColumn, 2);
  assert.equal(tokens.at(-1).start, source.length);
  fs.writeFileSync(file + '.arkts.json', JSON.stringify({ tokens, parameters: parameters(p) }));
});
for (const [name, text] of [
  ['empty', ''], ['trailing', 'x: number,'], ['qualifiers', 'x: readonly ((models.Row | null | undefined)[] | undefined)[] | null, y: unknown | null'],
  ['callbacks', 'x: (fn: () => Promise<number>) => Promise<() => Promise<string> >'],
  ['records', 'x: Record<string, unknown>, y: async.from'],
]) test(`parameter projection: ${name}`, () => {
  const source = `view Review(${text}): View { ui.Box() }`;
  const [file, ref] = oracle(name, source);
  assert.equal(ref[0], 'ok');
  assert.deepEqual(parameters(parse(file, source)), ref[2][0][3]);
});
for (const [name, text] of [
  ['duplicate', 'x: number,\r\n /* 🛰 */ x: models.Row'],
  ['duplicateEmpty', 'x: number, x: )'], ['missingColon', 'x number'], ['emptyType', 'x: '],
  ['union', 'x: number | string'], ['readonly', 'x: readonly number'], ['void', 'x: void'],
  ['delimiter', 'x: number; y: string'], ['holes', 'x: number,,'],
]) test(`singleton UI diagnostic: ${name}`, () => {
  const source = `view Review(${text}): View {}`;
  const [file, ref] = oracle(name, source);
  assert.equal(ref[0], 'error');
  assert.deepEqual(error(file, source), ref);
});
for (const [name, source] of [
  ['stringEscape', 'view Review(): View { ui.Text(text: "\\q") }'],
  ['stringEof', 'view Review(): View { ui.Text(text: "abc'],
  ['commentEof', 'view Review(): View {}\r\n/* 🛰'],
  ['templateEof', 'view Review(): View { ui.Text(text: `abc'],
]) test(`singleton lexical diagnostic: ${name}`, () => {
  const [file, ref] = oracle(name, source);
  assert.deepEqual(error(file, source), ref);
});
for (const [name, text, jvmCode, actualCode] of [
  ['quoted', 'x: "Contact"', 'ok', 'UI1007'], ['gap', 'x: number @', 'ok', 'E1001'],
  ['adjacent', 'x: () => Promise<() => Promise<string>>', 'UI1007', 'UI1007'],
  ['destructuring', 'x: ([value]: number) => void', 'UI1007', 'UI1007'],
]) test(`explicit non-parity boundary: ${name}`, () => {
  const source = `view Review(${text}): View {}`;
  const [file, ref] = oracle(name, source);
  assert.equal(ref[0] === 'ok' ? 'ok' : ref[1], jvmCode);
  const actual = error(file, source);
  assert.equal(actual[1], actualCode);
  assert.notDeepEqual(actual, ref);
  fs.writeFileSync(file + '.arkts.json', JSON.stringify(actual));
});
for (const literal of ['42', '1_2', '0b11', '0o11', '1.', '0xFF', '1e+3', '1e400']) test(`numeric prerequisite blocks ${literal}`, () => {
  const source = `view Review(): View { ui.Text(value: ${literal}) }`;
  const [file, ref] = oracle('numeric-' + literal.replace(/[^a-zA-Z0-9]/g, '_'), source);
  assert.throws(() => lexUiSyntax(file, source), UiSyntaxUnavailable);
  assert.equal(ref[0], literal === '1e400' ? 'error' : 'ok');
});
test('adjacent shift tokens coalesce, spaced tokens do not, template content stays opaque', () => {
  const source = '`// @ui-root` >> > >>> << < /* gap */ <';
  const tokens = lexUiSyntax('tokens.dealui', source);
  assert.deepEqual(tokens.map(x => [x.kind, x.text]), [[K.TEMPLATE, '// @ui-root'], [K.SYMBOL, '>>'], [K.SYMBOL, '>'], [K.SYMBOL, '>>>'], [K.SYMBOL, '<<'], [K.SYMBOL, '<'], [K.SYMBOL, '<'], [K.EOF, '']]);
});

function expression(e) {
  if (e instanceof Literal) return ['literal', e.type, e.value === null ? 'null' : e.value, span(e.span)];
  if (e instanceof PathExpr) return ['path', e.parts, span(e.span)];
  if (e instanceof Unary) return ['unary', e.operator, expression(e.operand), span(e.span)];
  if (e instanceof Binary) return ['binary', e.operator, expression(e.left), expression(e.right), span(e.span)];
  if (e instanceof Has) return ['has', expression(e.path), span(e.span)];
  if (e instanceof Action) return ['action', e.name, fields(e.fields), span(e.span)];
  assert.fail('Unexpected expression');
}
const fields = m => [...m].map(([name, e]) => [name, expression(e)]);
function nodes(body) {
  return body === null ? [] : body.nodes.map(n => {
    if (n instanceof UiSyntaxCall) return ['call', n.name, fields(n.arguments_), span(n.span), span(n.argumentSpan), n.body ? span(n.body.span) : [], nodes(n.body)];
    if (n instanceof UiSyntaxWhen) return ['when', expression(n.condition), span(n.span), nodes(n.thenBody), nodes(n.elseBody)];
    if (n instanceof UiSyntaxForEach) return ['each', expression(n.source), [n.item.name, type(n.item.type)], expression(n.key), span(n.span), span(n.body.span), nodes(n.body)];
    assert.fail('Unexpected node');
  });
}
function viewProjection(file, source) {
  const m = parseUiSyntaxViews(file, source);
  return ['ok', m.imports.map(i => [i.alias, i.specifier, span(i.span)]),
    m.views.map(v => [v.name, v.exported, v.root, parameters(v), span(v.span), span(v.body.span)]),
    { classes: [], imports: [], functions: [], fields: [], viewImports: m.imports.map(i => ({alias: i.alias, module: i.specifier})), views: m.views.map(uiSyntaxViewFacts) },
    m.views.map(v => nodes(v.body))];
}
function viewError(file, source) {
  try { parseUiSyntaxViews(file, source); } catch (e) {
    assert.ok(e instanceof UiDiagnostic, e.stack);
    return ['error', e.code, e.message, e.file, e.line, e.column, e.endLine, e.endColumn, e.expected, e.actual];
  }
  assert.fail('Expected view rejection');
}
for (const [name, source] of [
  ['full', 'import * as ui from "./p\\u0061ck";\r\n// @ui-root\r\nexport view Main(rows: readonly Row[], state: State | null,): View {\r\n ui.Column() { When(has(state) && !state.hidden || state.name === "🛰") { ui.Section(title: "yes") { ui.Section() } } Else { ForEach(rows, row: readonly (Row | undefined)[], key: row.id) { ui.Section() { ui.Text(text: row.name, onTap: action app.Pick { id: row.id flag: true, value: null, },); } } } } ui.Section(); }\r\nview Empty(): View {}'],
  ['precedence', 'view A(): View { C(a: -x + y * z / w - q, b: (x || y) && z, c: x < y === z >= w, d: a !== b, e: a <= b, f: a > b, g: action Run {}) }'],
  ['roots', 'view A(): View { When(x) { a.Section() { b.Section() } } Else { ForEach(rows, row: Row, key: row.id) { b.Box() { b.Section() } } } Box() { Inner() } } view B(): View { Section() { Wrapper() { Section() } } }'],
  ['delimiters', 'view A(): View { Box(value: "}", other: "(") {} ; Box() Box(value: "// @ui-root") }'],
  ['emptyStructural', 'view A(): View { When(true) {} Else {} ForEach(rows, row: Row, key: row.id) {} }'],
  ['elseWhen', 'view A(): View { When(a) { A() } Else When(b) { B() } Else When(c) {} Else { C() } D() }'],
  ['multipleImports', 'import * as a from "a" import * as b from "b" view A(): View { a.Box() }'],
]) test(`complete syntax and FragmentRegions facts: ${name}`, () => {
  const [file, ref] = oracle('view-' + name, source);
  assert.equal(ref[0], 'ok');
  const actual = viewProjection(file, source);
  fs.writeFileSync(file + '.arkts.json', JSON.stringify(actual));
  assert.deepEqual(JSON.parse(JSON.stringify(actual)), ref);
});

test('additional structural delimiter envelopes include empty branches and exclude semicolons from bodies', () => {
  const source = 'view A(): View { When(true) {} Else {} ForEach(rows, row: Row, key: row.id) {} Box() {}; }';
  const m = parseUiSyntaxViews('envelopes.dealui', source);
  const v = m.views[0];
  const text = s => source.slice(s.column - 1, s.endColumn);
  assert.equal(text(v.parameterSpan), '()');
  assert.equal(text(v.body.nodes[0].conditionSpan), '(true)');
  assert.equal(text(v.body.nodes[0].thenBody.span), '{}');
  assert.equal(text(v.body.nodes[0].elseBody.span), '{}');
  assert.equal(text(v.body.nodes[1].argumentSpan), '(rows, row: Row, key: row.id)');
  assert.equal(text(v.body.nodes[2].span), 'Box() {};');
  assert.equal(text(v.body.nodes[2].body.span), '{}');
});
for (const [name, source, code] of [
  ['empty', '', 'UI1001'], ['onlyImport', 'import * as a from "a"', 'UI1001'],
  ['namedImport', 'import { x } from "a" view A(): View {}', 'UI1020'],
  ['defaultImport', 'import x from "a" view A(): View {}', 'UI1020'],
  ['sideEffectImport', 'import "a" view A(): View {}', 'UI1020'],
  ['badHeader', 'export view A(): Other {}', 'UI1009'],
  ['missingBody', 'view A(): View', 'UI1009'], ['missingClose', 'view A(): View { Box()', 'UI1007'],
  ['laterView', 'view A(): View {} view B(): View { Box(value: x +) }', 'UI1007'],
  ['trailing', 'view A(): View {} garbage', 'UI1009'],
  ['if', 'view A(): View { if(x) {} }', 'UI1021'], ['jsx', 'view A(): View { <Box/> }', 'UI1021'],
  ['returnNode', 'view A(): View { return ui.Column() {} }', 'UI1009'],
  ['invalidElse', 'view A(): View { When(a) {} Else Column() }', 'UI1009'],
  ['namespace', 'view A(): View { ui.When(x) {} }', 'UI1014'],
  ['computedEach', 'view A(): View { ForEach(rows.filter(), row: Row, key: row.id) {} }', 'UI1022'],
  ['arrayEach', 'view A(): View { ForEach([], row: Row, key: row.id) {} }', 'UI1022'],
  ['eachType', 'view A(): View { ForEach(rows, row: A | B, key: row.id) {} }', 'UI1007'],
  ['positional', 'view A(): View { Box(x) }', 'UI1023'], ['wrapped', 'view A(): View { Box({x: y}) }', 'UI1023'],
  ['duplicateArg', 'view A(): View { Box(x: y, x: z) }', 'UI1004'],
  ['duplicateArgBad', 'view A(): View { Box(x: y, x: bad()) }', 'UI1016'],
  ['duplicateField', 'view A(): View { Box(x: action Run { x: y, x: z }) }', 'UI1005'],
  ['duplicateFieldBad', 'view A(): View { Box(x: action Run { x: y, x: bad() }) }', 'UI1016'],
  ['actionCall', 'view A(): View { Box(x: action Run()) }', 'UI1009'],
  ...[['x?.y','UI1028'], ['x ?? y','UI1027'], ['x == y','UI1026'], ['x != y','UI1026'], ['x[y]','UI1029'], ['x!','UI1030'], ['x ? y : z','UI1015'], ['x()','UI1016'], ['[]','UI1024'], ['{}','UI1024'], ['`x`','UI1024'], ['x`y`','UI1024'], ['<Row>x','UI1021'], ['typeof x','UI1025'], ['instanceof x','UI1025'], ['x instanceof y','UI1025'], ['x as Row','UI1025'], ['x % y','UI1025'], ['x ** y','UI1025'], ['x & y','UI1025'], ['x | y','UI1025'], ['x << y','UI1025'], ['x >>> y','UI1025'], ['x = y','UI1031'], ['x += y','UI1031'], ['x **= y','UI1031'], ['x &&= y','UI1031'], ['x ??= y','UI1031'], ['x >>>= y','UI1031'], ['x++','UI1031'], ['x--','UI1031']].map(([expr, code], i) => ['expr-' + i, 'view A(): View { Box(value: ' + expr + ') }', code]),
]) test(`complete view singleton diagnostic: ${name}`, () => {
  const [file, ref] = oracle('view-error-' + name, source);
  assert.equal(ref[1], code);
  const actual = viewError(file, source);
  fs.writeFileSync(file + '.arkts.json', JSON.stringify(actual));
  assert.deepEqual(actual, ref);
});
for (const [name, expr] of [['xor', 'x ^ y'], ['tilde', '~x'], ['xorAssign', 'x ^= y']]) test(`unprojected operator fails closed: ${name}`, () => {
  const source = 'view A(): View { Box(value: ' + expr + ') }';
  const [file, ref] = oracle('operator-' + name, source);
  assert.equal(ref[1], name === 'xorAssign' ? 'UI1031' : 'UI1025');
  const actual = viewError(file, source);
  assert.equal(actual[1], 'E1001');
  fs.writeFileSync(file + '.arkts.json', JSON.stringify(actual));
});
for (const literal of ['42', '1_2', '0b11', '0o11', '1.', '0xFF', '1e+3', '1e400']) test(`complete view refuses numeric ${literal}`, () => {
  const source = `view A(): View {} view B(): View { Box(value: ${literal}) }`;
  const [file, ref] = oracle('view-number-' + literal.replace(/[^a-zA-Z0-9]/g, '_'), source);
  assert.equal(ref[0], literal === '1e400' ? 'error' : 'ok');
  assert.throws(() => parseUiSyntaxViews(file, source), UiSyntaxUnavailable);
});
