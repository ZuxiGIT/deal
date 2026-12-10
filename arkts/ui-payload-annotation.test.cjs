const assert = require('node:assert/strict');
const test = require('node:test');
require('./host-loader.cjs');
const { UiParser } = require('./src/dealui/parser.ets');
const { EventContract } = require('./src/dealui/model.ets');
const { UiDiagnostic } = require('./src/dealui/diagnostic.ets');

const file = 'events.dealui-pack';
const pack = contracts => `export component Picker(props: Props): View { ${contracts} }`;
const legacyType = type => type === null ? null : [type.name, type.optional, type.dimensions];

test('pack retains authored type windows independently of the legacy lossy payload types', () => {
  const nested = 'vendor /* 😀 . ] ) */ . Row\t[ /* inner */ ] // between layers\r\n [ ]\r[] | /* optional */ null';
  const qualified = 'vendor . Row';
  const source = 'pack version "😀";\r\n/* prefix 😀 */\r\n' + pack(
    'event dismiss;\r\n'
    + 'event choose(payload: /* leading */ ' + nested + ' /* trailing */ );\r\n'
    + 'event select(payload:\t' + qualified + ');\r\n'
    + 'event rename(payload: string); event clear(payload: number | null);\r\n'
    + 'event batch(payload: number[][] /* trailing */); event refresh;');
  const parsed = UiParser.parsePack(file, source);
  const events = parsed.components.get('Picker').contracts;
  assert.ok(events.every(contract => contract instanceof EventContract));
  assert.deepEqual(events.map(e => [e.prop, e.payloadAnnotation, legacyType(e.payload)]), [
    ['dismiss', null, null],
    ['choose', nested, ['vendor.Row', true, 1]],
    ['select', qualified, ['vendor.Row', false, 0]],
    ['rename', 'string', ['string', false, 0]],
    ['clear', 'number | null', ['number', true, 0]],
    ['batch', 'number[][]', ['number', false, 1]],
    ['refresh', null, null],
  ]);
  assert.equal(parsed.source, source);
});

test('event annotation capture leaves the legacy grammar and diagnostic token unchanged', () => {
  for (const [text, code, expected, actual, offset] of [
    ['', 'UI1007', '', ')', 0],
    ['number[', 'UI1009', ']', ')', 7],
    ['readonly number[]', 'UI1009', ')', 'number', 9],
    ['number | undefined', 'UI1009', 'null', 'undefined', 9],
    ['(number | null)[]', 'UI1007', '', '(', 0],
    ['Record<string, string>', 'UI1009', ')', '<', 6],
  ]) {
    const declaration = pack('event choose(payload: ' + text + ');');
    const column = declaration.indexOf('payload: ') + 'payload: '.length + offset + 1;
    assert.throws(() => UiParser.parsePack(file, declaration), error => {
      assert.ok(error instanceof UiDiagnostic, text);
      assert.deepEqual([error.code, error.file, error.line, error.column, error.expected, error.actual],
        [code, file, 1, column, expected, actual], text);
      return true;
    });
  }
});
