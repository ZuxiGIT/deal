const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const test = require('node:test');
require('./host-loader.cjs');
const { runCommand } = require('./src/main.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { ScanStatus, TemplateScanner } = require('./src/lexer/template-scanner.ets');
const { frozenJvmClasses, compileAdapters } = require('./test-tools/frozen-jvm.cjs');
const classpath = compileAdapters(frozenJvmClasses());

for (const [name, source] of [
  ['block-comment', '/* open\r\n😀'],
  ['leading-zero', 'let value = 007;'],
  ['string-newline', '"open\nnext'],
  ['string-crlf', "'open\r\nnext"],
  ['string-eof', '"open'],
  ['string-escape-eof', '"open\\'],
  ['template-eof', '`open'],
  ['interpolation-eof', '`text ${value'],
  ['template-newlines', '`one\r\ntwo\nthree\rfour`'],
  ['nested-template-newlines', '`outer ${`inner\r\ntext`} tail`'],
  ['escaped-template-delimiters', '`escaped \\` and \\${raw} end`'],
  ['template-invalid-escape', '`first\n\\xQ0 ${value} \\u{110000}`'],
  ['template-continuations', '`one\\\r\ntwo\\\nthree`'],
]) {
  test(`${name} preserves frozen JVM lexer tokens and diagnostic metadata`, () => {
    const file = name + '.deal';
    const expected = spawnSync('java', ['-cp', classpath,
      'deal.arkts.test.LexerDumpMain', file, source], { encoding: 'utf8', timeout: 120000 });
    assert.ifError(expected.error);
    assert.equal(expected.status, 0, expected.stderr);
    assert.equal(runCommand(['lex', file, source]), expected.stdout.replace(/\n$/, ''));
  });
}

test('legacy lexer defaults retain literal diagnostics without V16 facts or notes', () => {
  for (const source of ['/* open', '"open', '"open\\', '007', '`open', '`text ${value']) {
    const result = new Lexer(source, 'legacy.deal').tokenize();
    assert.ok(result.diagnostics.length > 0, source);
    for (const diagnostic of result.diagnostics) {
      assert.equal(diagnostic.notes.length, 0, source);
      assert.equal(diagnostic.facts.reason, '', source);
    }
  }
});

test('template scanner V16 mode propagates recursively while defaults retain newline stops', () => {
  const source = 'outer ${`inner\r\ntext`} tail`';
  const modern = TemplateScanner.scan(source, 0, true);
  assert.equal(modern.status, ScanStatus.TERMINATED);
  assert.equal(modern.endIndex, source.length);
  assert.deepEqual(modern.segments.map(segment =>
    [segment.start, segment.end, segment.interpolation, segment.unterminated]),
  [[0, 6, false, false], [6, 21, true, false], [22, 27, false, false]]);
  const legacy = TemplateScanner.scan('one\r\ntwo`', 0);
  assert.equal(legacy.status, ScanStatus.TEXT_LINE_TERMINATOR);
  assert.equal(legacy.endIndex, 3);
  assert.equal(TemplateScanner.scan(source, 0).endIndex, 9);
});
