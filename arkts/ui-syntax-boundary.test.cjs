const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const { lexUiSyntax, UiSyntaxTokenKind: K, UiSyntaxUnavailable } = require('./src/dealui/syntax-tokens.ets');
const { parseUiSyntaxParameters } = require('./src/dealui/syntax-parameters.ets');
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
