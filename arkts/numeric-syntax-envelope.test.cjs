const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Token } = require('./src/lexer/token.ets');
const { DiagnosticStructuredOutput } = require('./src/diagnostics/diagnostic-structured-output.ets');
const { compileProjectJson } = require('./src/project/compile.ets');
const { lexUiSyntax, UiSyntaxUnavailable } = require('./src/dealui/syntax-tokens.ets');

const classes = process.env.DEAL_SYNTAX_JVM_CLASSES;
assert.ok(classes, 'Set DEAL_SYNTAX_JVM_CLASSES to fresh v1.6 production classes');
const work = fs.mkdtempSync('/tmp/opencode/deal-numeric-envelope-');
test.after(() => fs.rmSync(work, { recursive: true, force: true }));
const empty = path.join(work, 'empty');
fs.mkdirSync(empty);
function command(program, args) {
  const result = spawnSync(program, args, { timeout: 30000 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr.toString());
  assert.equal(result.stderr.length, 0, result.stderr.toString());
  return result.stdout;
}
command('javac', ['--release', '21', '-proc:none', '-implicit:none', '-sourcepath', empty,
  '-cp', classes, '-d', work, path.join(__dirname, 'test-tools/SyntaxTokenOracle.java')]);
const file = 'fragment.deal';
function compare(label, source) {
  const actual = Lexer.scanSyntax(source, file);
  const expected = command('java', ['-cp', [work, classes].join(path.delimiter), 'SyntaxTokenOracle', file, source]);
  const envelopes = actual.envelopes.map(t => [t.type.name, t.lexeme, t.line, t.column, t.start, t.end]);
  const diagnostics = DiagnosticStructuredOutput.toV3Json(actual.diagnostics, null, null, null);
  const observed = Buffer.from(JSON.stringify(envelopes) + '\n' + diagnostics);
  const retained = process.env.DEAL_NUMERIC_ENVELOPE_EVIDENCE;
  if (retained) {
    fs.writeFileSync(path.join(retained, `${label}.deal`), source);
    fs.writeFileSync(path.join(retained, `${label}.arkts`), observed);
    fs.writeFileSync(path.join(retained, `${label}.jvm`), expected);
  }
  assert.deepEqual(observed, expected);
  return actual;
}

for (const [label, spelling] of [
  ['integer', '1_234'], ['fraction', '12_3.4_5'], ['leading-point', '.1_2'], ['trailing-point', '1_2.'],
  ['exponent', '1_2.3_4E+0_1'], ['negative-exponent', '1.e-2'], ['huge-exponent', '1e100000'],
  ['binary', '0b10_1'], ['binary-upper', '0B101'], ['octal', '0o7_1'], ['octal-upper', '0O17'],
  ['hex', '0Xf_F'], ['hex-lower', '0xff'], ['huge-binary', '0b1' + '0'.repeat(1024)],
]) test(`numeric envelope: ${label}`, () => {
  const prefix = '/* 🛰️ */\r\n/* 🛰️ */ let field = ((';
  const { envelopes, diagnostics } = compare(label, prefix + spelling + '));');
  assert.deepEqual(diagnostics, []);
  const [token] = envelopes.filter(t => t.type.name === 'NUMBER_LITERAL');
  assert.ok(!(token instanceof Token));
  assert.deepEqual([token.lexeme, token.line, token.column, token.start, token.end],
    [spelling, 2, prefix.split('\n')[1].length + 1, prefix.length, prefix.length + spelling.length]);
});

for (const [label, source, expected] of [
  ['empty', '', [['EOF', '']]],
  ['point-boundaries', '1..member 1..3 0x1.member', [['NUMBER_LITERAL', '1.'], ['DOT', '.'],
    ['IDENTIFIER', 'member'], ['NUMBER_LITERAL', '1.'], ['NUMBER_LITERAL', '.3'],
    ['NUMBER_LITERAL', '0x1'], ['DOT', '.'], ['IDENTIFIER', 'member'], ['EOF', '']]],
  ['question-dot-digit', 'true?.3:4', [['TRUE', 'true'], ['QUESTION', '?'], ['NUMBER_LITERAL', '.3'],
    ['COLON', ':'], ['NUMBER_LITERAL', '4'], ['EOF', '']]],
  ['comment-boundary', '1./* 🛰️ */+0B1', [['NUMBER_LITERAL', '1.'], ['PLUS', '+'], ['NUMBER_LITERAL', '0B1'], ['EOF', '']]],
  ['radix-exponent-letter', '0x1e+2', [['NUMBER_LITERAL', '0x1e'], ['PLUS', '+'], ['NUMBER_LITERAL', '2'], ['EOF', '']]],
  ['signed-zero-spelling', '-0b0', [['MINUS', '-'], ['NUMBER_LITERAL', '0b0'], ['EOF', '']]],
  ['rejected-bigint', '1_2n 0B1_0n 0o7n 0XFFn', ['1_2n', '0B1_0n', '0o7n', '0XFFn']
    .map(x => ['REJECTED_BIGINT', x]).concat([['EOF', '']])],
  ['opaque', '/* 00__2 */ "0b2" `🛰️ ${0o8}` // 1e+',
    [['STRING_LITERAL', '"0b2"'], ['TEMPLATE_LITERAL', '🛰️ ${0o8}'], ['EOF', '']]],
]) test(`numeric boundaries: ${label}`, () => {
  const { envelopes, diagnostics } = compare(label, source);
  assert.deepEqual(diagnostics, []);
  assert.deepEqual(envelopes.map(t => [t.type.name, t.lexeme]), expected);
  assert.equal(envelopes.at(-1).end, source.length);
  for (const token of envelopes) {
    const raw = token.type.name === 'TEMPLATE_LITERAL' ? '`' + token.lexeme + '`' : token.lexeme;
    assert.equal(source.slice(token.start, token.end), raw);
  }
});

for (const [label, marked, reason, actual, width = 1] of [
  ['binary-invalid', '0b10«2', 'radix', 'U+0032'],
  ['octal-invalid', '0O«8', 'radix', 'U+0038'],
  ['hex-leading-separator', '0X«_A', 'radix', 'U+005F'],
  ['binary-double-separator', '0b1«__0', 'radix', 'U+005F'],
  ['octal-trailing-separator', '0o7«_', 'radix', 'U+005F'],
  ['integer-separator', '1«__2', 'component', 'U+005F'],
  ['integer-suffix', '12«foo', 'component', 'U+0066'],
  ['java-float-suffix', '12«f', 'component', 'U+0066'],
  ['fraction-separator', '1.«_2', 'component', 'U+005F'],
  ['leading-point-separator', '.1«__2', 'component', 'U+005F'],
  ['exponent-leading-separator', '1e+«_2', 'exponent', 'U+005F'],
  ['exponent-trailing-separator', '1e2«_', 'exponent', 'U+005F'],
  ['exponent-no-digits', '1e+«', 'exponent', 'U+003B'],
  ['multiple-dot', '1.2«.3', 'decimal-point', 'U+002E'],
  ['leading-zero', '«0_1', 'leading-zero', 'U+0030'],
  ['radix-no-digits', '0b«', 'radix', 'U+003B'],
  ['radix-astral', '0o«🛰️', 'radix', 'U+1F6F0', 2],
  ['bigint-suffix-tail', '0b10«nfoo', 'radix', 'U+006E'],
  ['bigint-fraction', '1.0«n', 'component', 'U+006E'],
  ['bigint-exponent', '1e2«n', 'component', 'U+006E'],
]) test(`numeric lexical rejection: ${label}`, () => {
  const prefix = '// 🛰️ prefix\r\nlet bad = ';
  const source = prefix + marked.replace('«', '') + ';\r\nlet recovered = next;';
  const { envelopes, diagnostics } = compare(label, source);
  const first = diagnostics[0];
  assert.equal(first.code, 'E1002');
  assert.equal(first.facts.reason, 'syntax.number.' + reason);
  assert.equal(first.facts.actual, actual);
  const start = prefix.length + marked.indexOf('«');
  const note = first.notes[0].range;
  assert.deepEqual([note.startScalarOffset, note.endScalarOffset], [start, start + width]);
  assert.deepEqual(envelopes.slice(-6).map(t => t.lexeme), ['let', 'recovered', '=', 'next', ';', '']);
});

for (const [label, spelling, reasons] of [
  ['exponent-eof', '1e+', ['exponent']], ['radix-eof', '0B', ['radix']],
  ['multiple-errors', '00__2._3E+_4tail', ['leading-zero', 'exponent', 'component']],
  ['exponent-and-suffix', '1e+a', ['exponent', 'component']],
]) test(`numeric diagnostic ordering: ${label}`, () => {
  const source = '// 🛰️ prefix\r\nlet bad = ' + spelling;
  const { diagnostics } = compare(label, source);
  assert.deepEqual(diagnostics.map(d => d.facts.reason), reasons.map(r => 'syntax.number.' + r));
  if (label.endsWith('eof')) {
    const note = diagnostics[0].notes[0].range;
    assert.deepEqual([note.startScalarOffset, note.endScalarOffset], [source.length, source.length]);
    assert.equal(diagnostics[0].facts.actual, 'end of input');
  }
});

// No shared mode state; exercise real production admission after scanning each input.
for (const [expression, codes] of [
  ['0b101', []], ['0B1_010', []], ['0o17', ['E1053']], ['1_000', ['E1053']], ['1.', ['E1034']],
  ['1.e2', ['E3003']], ['`a ${0b1}`', []], ['0xF_F', []], ['1e2', []],
]) test(`envelope scan leaves executable compilation unchanged: ${expression}`, () => {
  const source = `export function main(): void { let n = ${expression}; }`;
  const descriptor = JSON.stringify({ languageVersion: '1.6', entryModule: 'main', moduleRootText: 'src',
    outputRoot: 'out', modules: { main: source }, sourceFiles: { main: '/app/src/main.deal' }, externals: {} });
  const before = compileProjectJson(descriptor);
  assert.deepEqual(Lexer.scanSyntax(source, file).diagnostics, []);
  assert.equal(compileProjectJson(descriptor), before);
  const report = JSON.parse(before);
  assert.equal(report.internalError, null);
  assert.deepEqual(report.diagnostics.diagnostics.map(d => d.code), codes);
  if (codes.length) assert.equal(report.modules, null);
  else assert.equal(report.modules.length, 1);
});

test('strict UI token projection still refuses numbers after the grammar is available', () => {
  for (const spelling of ['1', '0xF_F', '1_000', '0b101', '1.', '1e400', '0o8', '0xFFn']) {
    const view = `view Review(): View { ui.Text(value: ${spelling}) }`;
    Lexer.scanSyntax(view, 'review.dealui');
    assert.throws(() => lexUiSyntax('review.dealui', view), UiSyntaxUnavailable);
  }
});
