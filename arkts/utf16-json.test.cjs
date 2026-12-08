const assert = require('node:assert/strict');
const test = require('node:test');
require('./host-loader.cjs');
const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
const { DiagnosticJson } = require('./src/diagnostics/diagnostic-json.ets');

test('canonical diagnostic JSON retains UTF-16 data and escapes only lone surrogate units', () => {
  const cases = [
    ['', '""'], ['😀', '"😀"'], ['\ud83d', '"\\ud83d"'], ['\ude00', '"\\ude00"'],
    ['\ud83d\ud83d\ude00\ude00', '"\\ud83d😀\\ude00"'],
    ['\ud83dx\ude00', '"\\ud83dx\\ude00"'],
    ['\u0000\n\t"\\', '"\\u0000\\n\\t\\"\\\\"'],
  ];
  for (const [value, expected] of cases) {
    assert.equal(CanonicalJson.serializeText(CanonicalJson.str(value)), expected);
    assert.equal(DiagnosticJson.encode(value), expected);
  }
  assert.equal(CanonicalJson.serializeText(CanonicalJson.obj([
    CanonicalJson.e('\ud83d', CanonicalJson.str('😀')),
  ])), '{"\\ud83d":"😀"}');
});
