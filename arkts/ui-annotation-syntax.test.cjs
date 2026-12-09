const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const { Parser } = require('./src/parser/parser.ets');
const { spellType } = require('./src/parser/type-spelling.ets');
const { NameResolver } = require('./src/checker/name-resolver.ets');
const { parseUiAnnotation } = require('./src/dealui/annotation-syntax.ets');

const core = process.env.DEAL_UI_ANNOTATION_CORE_CLASSES;
const ui = process.env.DEAL_UI_ANNOTATION_UI_CLASSES;
const evidence = process.env.DEAL_UI_ANNOTATION_EVIDENCE;
assert.ok(core && ui && evidence, 'Set DEAL_UI_ANNOTATION_{CORE_CLASSES,UI_CLASSES,EVIDENCE} to the current JVM lane');
const work = fs.mkdtempSync(path.join(evidence, 'ui-annotation-'));
const classes = path.join(work, 'classes');
const empty = path.join(work, 'empty-sourcepath');
fs.mkdirSync(classes); fs.mkdirSync(empty);
const jvm = [core, ui].join(path.delimiter);
function command(program, args) {
  const result = spawnSync(program, args, { encoding: 'utf8', timeout: 30000 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  return result.stdout;
}
command('javac', ['--release', '25', '-proc:none', '-implicit:none', '-sourcepath', empty,
  '-cp', jvm, '-d', classes, path.join(__dirname, 'test-tools/UiAnnotationOracle.java')]);
function oracle(mode, name, source) {
  const file = path.join(work, name + (mode === 'views' ? '.dealui' : '.deal'));
  fs.writeFileSync(file, source);
  const raw = command('java', ['-cp', [classes, jvm].join(path.delimiter), 'UiAnnotationOracle', mode, file]);
  fs.writeFileSync(file + '.jvm.json', raw);
  return JSON.parse(raw);
}
const project = t => [t.name, t.optional, t.undefined, t.dimensions,
  t.readonlyLayers, t.nullableElements, t.undefinedElements];
const scalar = (name, optional = false, missing = false) => [name, optional, missing, 0, [], [], []];
const facts = d => [d.code, d.severity, d.message, geometry(d.range), d.facts.reason,
  d.notes.map(n => [n.message, geometry(n.range)])];
const geometry = s => [s.file, s.startLine, s.startColumn, s.endLine, s.endColumn, s.startScalarOffset, s.endScalarOffset];
const save = (name, data) => fs.writeFileSync(path.join(work, name + '.arkts.json'), JSON.stringify(data));

const positives = [
  ['plain', 'boolean', scalar('boolean')],
  ['qualified', 'models . Row', scalar('models.Row')],
  ['sameSpelling', 'models.unknown | null | undefined', scalar('models.unknown', true, true)],
  ['unresolved', 'Contact | undefined', scalar('Contact', false, true)],
  ['builtinError', 'Error | null', scalar('Error', true)],
  ['contextual', 'async.from | null', scalar('async.from', true)],
  ['stringRecord', 'Record < string , string > | undefined', scalar('Record<string, string>', false, true)],
  ['unknownRecord', 'Record<string, unknown> | null', scalar('Record<string, unknown>', true)],
  ['absorbs', 'null | (unknown | undefined)', scalar('unknown')],
  ['onlyNullish', 'undefined | null', scalar('null', false, true)],
  ['reverseNullish', 'null | undefined', scalar('undefined', true)],
  ['simpleRank', 'readonly string[][]', ['string', false, false, 2, [false, true], [false, false], [false, false]]],
  ['allLayers', 'readonly (((readonly (models.Row | null)[] | undefined)[] | null | undefined)[])[] | null',
    ['models.Row', true, false, 4, [true, false, false, true], [true, false, true, false], [false, true, true, false]]],
  ['observer', '(readonly (readonly (number | null)[] | undefined)[]) | null | undefined',
    ['number', true, true, 2, [true, true], [true, false], [false, true]]],
  ['unknownLayer', 'readonly ((unknown | null | undefined)[] | undefined)[] | null',
    ['unknown', true, false, 2, [false, true], [false, false], [false, true]]],
  ['nominalLayer', 'readonly ((models.Row | null | undefined)[] | undefined)[] | null',
    ['models.Row', true, false, 2, [false, true], [true, false], [true, true]]],
  ['readonlyGrouping', 'readonly (readonly Contact[])',
    ['Contact', false, false, 1, [true], [false], [false]]],
  ['nullArray', 'readonly null[][] | undefined', ['null', false, true, 2, [false, true], [false, false], [false, false]]],
  ['undefinedArray', 'undefined[] | null', ['undefined', true, false, 1, [false], [false], [false]]],
  ['callback', '(row: models.Row, onDone: (row: next.Row,) => Promise<void>,) => Promise<readonly (next.Row | null)[]>',
    scalar('(row: models.Row, onDone: (row: next.Row) => Promise<void>) => Promise<readonly ((next.Row) | null)[]>')],
  ['nestedReturn', '() => ((result: unknown | undefined) => (never))',
    scalar('() => (result: (unknown) | undefined) => never')],
  ['callbackLayers', 'readonly (((async: providers.Input) => Promise<never>) | undefined)[] | null',
    ['(async: providers.Input) => Promise<never>', true, false, 1, [true], [false], [true]]],
];

test('current public JVM parseViews and isolated projection agree on every TypeRef field', () => {
  const source = 'export view Review(\r\n' + positives.map(([name, text]) => `  ${name}: ${text}`).join(',\r\n')
    + ',\r\n): View {}';
  const reference = oracle('views', 'admitted', source);
  const actual = positives.map(([name, text, expected]) => {
    const result = parseUiAnnotation(text, `${name}.deal`);
    assert.deepEqual(result.diagnostics, [], name);
    assert.ok(result.type, name);
    const type = project(result.type);
    assert.deepEqual(type, expected, name);
    return [name, type];
  });
  save('admitted', actual);
  assert.deepEqual(['views', [['Review', actual]]], reference);
  assert.equal(actual[19][1][0], '(row: models.Row, onDone: (row: next.Row) => Promise<void>) => Promise<readonly ((next.Row) | null)[]>');
});

test('authored AST spans and qualifier snapshots stay intact after validation', () => {
  const source = '/* 🛰️ */\r\nreadonly (vendor.Row | undefined)[] // end';
  const file = 'source.dealui';
  const parsed = Parser.parseTypeAnnotation(source, file);
  assert.equal(spellType(parsed.type), 'readonly ((vendor.Row) | undefined)[]');
  assert.deepEqual(geometry(parsed.type.span), [file, 2, 1, 2, 35, 11, 46]);
  assert.deepEqual(NameResolver.validateTypeShape(parsed.type), []);
  assert.equal(spellType(parsed.type), 'readonly ((vendor.Row) | undefined)[]');
  const result = parseUiAnnotation(source, file);
  const snapshot = project(result.type);
  result.type.readonlyLayers[0] = false;
  result.type.undefinedElements.pop();
  assert.deepEqual(project(result.type), snapshot);
  assert.deepEqual(snapshot, ['vendor.Row', false, false, 1, [true], [false], [true]]);
});

// The current JVM has no standalone type entry. Its public core parser sees
// a fixture field; compare actual annotations' physical ranges after removing
// the explicit prefix, not its unrelated class recovery diagnostics.
const prefix = 'class Fixture { field:\r\n';
function normalizedCoreDiagnostic(d, file) {
  const normalize = ([, l, c, el, ec, start, end]) => [file, l - 1, c, el - 1, ec,
    start - prefix.length, end - prefix.length];
  const [code, severity, msg, span, reason, notes] = d;
  return [code, severity, msg, normalize(span), reason, notes.map(([text, range]) => [text, normalize(range)])];
}

const malformed = [
  ['qualifiedName', '/* 😀 */ vendor.', 'E1032', "Expected type name after '.'", null],
  ['overqualified', '/* 😀 */ vendor.Row.More', 'E1058', 'Type names admit at most one module or class qualifier component', '.More'],
  ['readonlyScalar', '  readonly number', 'E1031', 'readonly requires an array type', 'readonly'],
  ['arrayCloser', '/* 😀 */ Contact[ )', 'E1031', "Expected ']' in array type", ')'],
  ['groupCloser', '/* 😀 */ (Contact ]', 'E1015', "Expected ')' after type", ']'],
  ['arbitraryUnion', '  Contact | string', 'E1030', 'Arbitrary unions are not supported; only null/undefined may widen a base type', 'string'],
  ['intersection', 'Contact & Record<string, unknown>', 'E1042', 'Intersection types are not supported; choose one declared type', '&'],
  ['literalBoolean', 'true | null', 'E1042', 'Literal types are not supported; use string, number or boolean', 'true'],
  ['literalNumber', '- 5', 'E1042', 'Literal types are not supported; use string, number or boolean', '-'],
  ['literalString', '"sample"', 'E1042', 'Literal types are not supported; use string, number or boolean', '"sample"'],
  ['tuple', '[number, string]', 'E1042', 'Tuple types are not supported; choose an array or nominal class', '['],
  ['inlineObject', '{item: number}', 'E1042', 'Inline object types are not supported; declare a nominal class with fields', '{'],
  ['promiseData', 'Promise<readonly Contact[]>', 'E1042', 'Promise<T> is not a data type; use it only as an async result annotation', 'Promise'],
  ['promiseNested', '(row: Contact) => Promise<Promise<Contact>>', 'E1042', 'Promise<T> is not a data type; use it only as an async result annotation', 'Promise<Contact>>'],
  ['arrayGeneric', 'Array<Contact>', 'E1042', 'Array<T> is not supported; spell array types T[]', 'Array'],
  ['recordInvalid', 'Record<number, string>', 'E1042', 'Only Record<string, unknown> and Record<string, string> are supported', 'Record'],
  ['recordMissingComma', 'Record<string string>', 'E1032', "Expected ',' in Record type", 'string>'],
  ['optionalArm', '(row?: Contact) => number', 'E1008', "Expected ':' after parameter name in function type", '?'],
  ['defaultArm', '(row: Contact = sample, other: Contact) => void', 'E1015', "Expected ')' after type", ':'],
  ['hole', '(first: Contact,, last: Contact) => number', 'E1029', 'Expected parameter name in function type', ', last'],
  ['missingType', '(row: , cursor: Contact) => number', 'E1032', 'Expected type name', ', cursor'],
  ['missingColon', '(row: Contact, cursor,) => number', 'E1008', "Expected ':' after parameter name in function type", ',)'],
  ['rest', '(row: Contact, ...rest: Contact[]) => never', 'E1047', 'Rest parameters are not supported (function types carry no rest arm)', '...'],
  ['parenVoid', '() => Promise<(void)>', 'E1032', 'Parenthesized void is not a data type', '(void'],
  ['lexBeforeSyntax', '(/* 😀 */ true | string) @', 'E1001', "Unrecognized character: '@'", '@'],
];

for (const [name, text, code, message, marker] of malformed) test(`core syntax rejects ${name} without publishing recovery`, () => {
  const source = text + (marker === null ? ' ]' : '');
  const file = `${name}.annotation`;
  const parsed = Parser.parseTypeAnnotation(source, file);
  const result = parseUiAnnotation(source, file);
  assert.equal(parsed.type, null);
  assert.equal(result.type, null);
  const actual = parsed.diagnostics.map(facts);
  save(name, actual);
  const reference = oracle('syntax', name, prefix + source + '\r\n; }');
  assert.deepEqual(actual[0].slice(0, 3), [code, 'error', message]);
  const offset = source.indexOf(marker ?? ']');
  assert.deepEqual(actual[0][3].slice(0, 3), [file, 1, offset + 1]);
  assert.equal(actual[0][3][5], offset);
  assert.deepEqual(actual[0], normalizedCoreDiagnostic(reference[0], file));
  assert.deepEqual(result.diagnostics.map(facts), actual);
});

const shape = [
  ['voidData', 'void', 'void', ['E3005']],
  ['neverArray', 'readonly never[][]', 'readonly never[][]', ['E3005']],
  ['resultQualifier', '() => Promise<never | undefined>', '() => Promise<never | undefined>', ['E3005']],
  ['duplicateNullish', 'null | (Contact | null)', 'null | (unknown | null)', ['E3005']],
  ['duplicateUnknown', 'unknown | undefined | undefined', 'unknown | undefined | undefined', ['E3005']],
  ['duplicateNullOnly', 'null | null', 'null | null', ['E3005']],
  ['duplicateThenType', '(first: void, first: app.Row, Error: number) => never',
    '(first: void, first: unknown, Error: number) => never', ['E2002', 'E2008', 'E3005']],
  ['illegalBindBeforeType', '(first: never[], $name: app.Row, $name: string) => void',
    '(first: never[], $name: unknown, $name: string) => void', ['E2008', 'E2008', 'E2002', 'E3005']],
  ['nestedOrder', '(callback: (key: app.Row, key: number) => void | null, Object: boolean) => never',
    '(callback: (key: unknown, key: number) => void | null, Object: boolean) => never', ['E2008', 'E2002', 'E3005']],
  ['stopAtFirstBrokenType', '(first: void, later: (key: number, key: number) => never) => void',
    '(first: void, later: (key: number, key: number) => never) => void', ['E3005']],
];

for (const [name, authored, erased, codes] of shape) test(`closed shape reproduces current core ordering: ${name}`, () => {
  const leading = '/* 😀 */\r\n  ';
  const file = `${name}.annotation`;
  const text = leading + authored;
  const parsed = Parser.parseTypeAnnotation(text, file);
  assert.ok(parsed.type);
  assert.deepEqual(parsed.diagnostics, []);
  const result = parseUiAnnotation(text, file);
  assert.equal(result.type, null);
  const actual = result.diagnostics.map(facts);
  save(name, actual);
  const reference = oracle('shape', name, prefix + leading + erased + '\r\n; }');
  assert.deepEqual(actual.map(d => d[0]), codes);
  assert.deepEqual(actual, reference.map(d => normalizedCoreDiagnostic(d, file)));
  assert.deepEqual(NameResolver.validateTypeShape(parsed.type).map(facts), actual);
});

test('UI1007 wraps the first reason at the UI annotation start, not the core error position', () => {
  const text = '(item: void, item: number) => void';
  const reference = oracle('views', 'ui-boundary', `view Review(\r\n  item: ${text}\r\n): View {}`);
  assert.deepEqual(reference.slice(0, 3), ['error', 'UI1007', "Duplicate parameter 'item'"]);
  assert.deepEqual(reference[3].slice(1), [2, 9, 2, 9]);
  assert.equal(reference[4], '(');
  const result = parseUiAnnotation(text, 'annotation');
  assert.equal(result.type, null);
  assert.deepEqual(result.diagnostics.map(d => [d.code, d.range.startColumn]), [['E2002', 14], ['E3005', 8]]);
});

test('standalone input rejects empty, EOF recovery, lexical recovery and valid prefixes with tails', () => {
  for (const [source, code, offset] of [
    ['', 'E1032', 0], ['/* 🛰️ */\r\n', 'E1032', 11], ['(row: number) =>', 'E1032', 16],
    ['Row[', 'E1031', 4], ['number /*', 'E1004', 7], ['number @', 'E1001', 7],
    ['number;', 'E1032', 6], ['number undefined', 'E1032', 7], ['number, string', 'E1032', 6],
    ['number = 1', 'E1032', 7], ['number; other: string', 'E1032', 6], ['number }', 'E1032', 7],
    ['Custom<number>', 'E1032', 6], ['() => Promise<number>=', 'E1032', 21],
  ]) {
    const parsed = Parser.parseTypeAnnotation(source, 'whole-type');
    assert.equal(parsed.type, null, source);
    const first = parsed.diagnostics[0];
    assert.deepEqual([first.code, first.range.startScalarOffset], [code, offset], source);
    assert.equal(parseUiAnnotation(source, 'whole-type').type, null, source);
  }
});

test('legacy parser retains old function-type comma and boolean-name recovery behavior', () => {
  const { Lexer } = require('./src/lexer/lexer.ets');
  const source = 'let callback: (item: number,) => false;';
  const lexed = new Lexer(source, 'legacy.deal').tokenize();
  const legacy = new Parser(lexed.tokens, 'legacy.deal', lexed.directiveEvents).parse();
  assert.deepEqual(legacy.diagnostics.map(d => d.code), ['E1054']);
  assert.equal(spellType(legacy.program.statements[0].typeAnnotation), '(item: number) => false');
  const strict = Parser.parseTypeAnnotation('(item: number,) => false', 'current.deal');
  assert.equal(strict.type, null);
  assert.equal(strict.diagnostics[0].code, 'E1042');
});
