const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const ast = require('./src/ast/nodes.ets');
const { SyntaxSource } = require('./src/parser/syntax-source.ets');
const { spellType } = require('./src/parser/type-spelling.ets');
const { ParseResult } = require('./src/parser/parser.ets');
const { DiagnosticStructuredOutput } = require('./src/diagnostics/diagnostic-structured-output.ets');

// Current JVM production classes, not the old frozen reference. The external
// FragmentSyntax.java is the actual embedding implementation, never a copy.
const classes = process.env.DEAL_SYNTAX_JVM_CLASSES;
const fragment = process.env.DEAL_FRAGMENT_SYNTAX_JAVA;
assert.ok(classes && fragment, 'Set DEAL_SYNTAX_JVM_CLASSES and DEAL_FRAGMENT_SYNTAX_JAVA');
const work = fs.mkdtempSync('/tmp/opencode/deal-fragment-syntax-parity-');
const out = path.join(work, 'classes');
const empty = path.join(work, 'empty');
fs.mkdirSync(out); fs.mkdirSync(empty);
process.once('exit', () => fs.rmSync(work, { recursive: true, force: true }));
const built = spawnSync('javac', ['--release', '21', '-proc:none', '-implicit:none', '-sourcepath', empty,
  '-cp', classes, '-d', out, fragment, path.join(__dirname, 'test-tools/FragmentSyntaxOracle.java')], { encoding: 'utf8' });
assert.equal(built.status, 0, built.stderr);
const file = 'fragment.deal';
function oracle(source, mode = 'syntax') {
  const fixture = path.join(work, 'input.deal');
  fs.writeFileSync(fixture, source);
  const run = spawnSync('java', ['-cp', [out, classes].join(path.delimiter), 'FragmentSyntaxOracle', mode, fixture], { encoding: 'utf8', timeout: 30000 });
  assert.equal(run.status, 0, run.stderr);
  return run.stdout;
}
const geometry = s => [s.file, s.startLine, s.startColumn, s.endLine, s.endColumn, s.startScalarOffset, s.endScalarOffset];
function compare(source, mode = 'syntax') {
  const parsed = SyntaxSource.parse(source, file);
  assert.deepEqual(parsed.diagnostics(), []);
  const types = [], expressions = [], declarations = [];
  for (const statement of parsed.parsed.program.statements) {
    const node = statement instanceof ast.ExportDeclaration ? statement.declaration : statement;
    if (node instanceof ast.VariableDeclaration) {
      if (node.typeAnnotation) types.push(spellType(node.typeAnnotation));
      if (node.initializer) expressions.push(parsed.initializerSource(node.initializer));
      if (mode === 'types') declarations.push(`let ${node.name}: ${spellType(node.typeAnnotation)};`);
    } else if (node instanceof ast.ClassDeclaration) {
      for (const field of node.fields) types.push(spellType(field.type));
    } else if (node instanceof ast.FunctionDeclaration) {
      for (const param of node.params) types.push(spellType(param.type));
      types.push(spellType(node.returnType));
    } else assert.fail(`Unexpected statement ${node.constructor.name}`);
  }
  const envelopes = [...parsed.parsed.expressionEnvelopes()].map(([node, span]) => [geometry(node.span), geometry(span)])
    .sort((a,b) => a[1][5] - b[1][5]);
  assert.deepEqual([types, expressions, envelopes, declarations.join('\n')], JSON.parse(oracle(source, mode)));
  return parsed;
}

const expressions = {
  'unresolved bare identifier': 'unknownValue',
  'outer parentheses, nested comments': '(( /*before*/ missing /*after*/ ))',
  'postfix member, index, call': '(missing /*inside*/).field[(index)]( (argument) )',
  'binary, unary, coalescing': '(!(flag) ? (left + right) : (fallback ?? 2))',
  'assignment, update': '(target = (++counter))',
  'array and computed/shorthand object keys': '([{[(key)]: (value), shorthand}])',
  'assertion': '(missing as missingModule.Row)',
  'instanceof': '(missing instanceof missingModule.Row)',
  'await': '(await missing((argument)))',
  'arrow with contextual parameter': '((value): Missing => (value))',
  'async arrow': '(async (value: Missing): Promise<Missing> => (value))',
  'function expression': '(function(value: Missing): Missing { return (value); })',
  'nested templates, CRLF, astral': '(`🛰️ ${ ( /*a*/ `nested\r\n${((missing /*b*/))}` ) }\r\nend`)',
  'string spelling and line continuation': '("a\\u0041🛰️\\\r\nb")',
  'line comment and CRLF': '(missing // 🛰️\r\n + (other))',
};
for (const [name, expression] of Object.entries(expressions)) test(name, () => {
  const source = `// 🛰️ before\r\nlet value: Unresolved = /* outside */ ${expression} /* outside */;`;
  const parsed = compare(source);
  assert.equal(parsed.initializerSource(parsed.parsed.program.statements[0].initializer), expression);
});

const types = {
  named: 'Unresolved', qualified: 'absent . Row',
  recordString: 'Record < string , string >', recordUnknown: 'Record<string,unknown>',
  nullable: 'Row | null | undefined', reverseNullish: 'undefined | null | Row',
  arrays: 'readonly (readonly (absent.Row | null)[])[][]',
  nullableArray: '(readonly Row[]) | undefined',
  arrayFunction: '((value: Row) => void)[]',
  nestedFunction: '(mapper: (row: absent.Row) => Promise<readonly Row[]>, key: (string | null)) => Promise<(Row | undefined)[]>',
  asyncFunction: '() => Promise<never>', syncFunction: '() => void',
};
for (const [name, type] of Object.entries(types)) test(`type: ${name}`, () => compare(`let field: ${type};`, 'types'));
test('async declaration return annotation is inner; function-valued parameters own their wrappers', () => {
  const parsed = compare('export async function load(cb: (x: Missing) => Promise<Missing>): Promise<readonly Missing[]> { return cb(missing); }');
  const fn = parsed.parsed.program.statements[0].declaration;
  assert.equal(spellType(fn.returnType), 'readonly (Missing)[]');
  assert.equal(spellType(fn.params[0].type), '(x: Missing) => Promise<Missing>');
});
test('identity, detached publication, absent and foreign initializers', () => {
  const source = 'let first = ((same)); let second = (same); let absent: Missing;';
  const parsed = compare(source);
  const first = parsed.parsed.program.statements[0].initializer;
  const second = parsed.parsed.program.statements[1].initializer;
  const map = parsed.parsed.expressionEnvelopes();
  assert.equal(map.size, 2);
  assert.equal(source.slice(first.span.startScalarOffset, first.span.endScalarOffset), 'same');
  const foreign = SyntaxSource.parse(source, file).parsed.program.statements[0].initializer;
  const fabricated = new ast.IdentifierExpr(first.span, 'same');
  assert.throws(() => parsed.initializerSource(foreign), /Not an initializer/);
  assert.throws(() => parsed.initializerSource(fabricated), /Not an initializer/);
  assert.throws(() => parsed.initializerSource(null), /Not an initializer/);
  assert.equal(map.has(foreign), false);
  const publication = new ParseResult(parsed.parsed.program, [], map);
  map.get(first).startScalarOffset = 0; // Host-only mutation past ArkTS readonly.
  map.clear();
  assert.equal(publication.expressionEnvelopes().size, 2);
  assert.notEqual(publication.expressionEnvelopes().get(first).startScalarOffset, 0);
  assert.equal(parsed.parsed.expressionEnvelopes().size, 2);
  assert.equal(parsed.initializerSource(first), '((same))');
  assert.equal(parsed.initializerSource(second), '(same)');
  const nested = SyntaxSource.parse('let value = (receiver).field; function f(): void { let local = (missing); }', file);
  const receiver = nested.parsed.program.statements[0].initializer.obj;
  const local = nested.parsed.program.statements[1].body.statements[0];
  assert.throws(() => nested.initializerSource(receiver), /Not an initializer/);
  nested.parsed.program.statements.push(local);
  assert.throws(() => nested.initializerSource(local.initializer), /Not an initializer/);
  const bounds = parsed.parsed.initializerEnvelope(first);
  bounds.endScalarOffset = 0;
  assert.equal(parsed.initializerSource(first), '((same))');
});

for (const [name, source] of Object.entries({
  'unterminated call': 'let field = call(1;',
  'missing initializer': 'let field = ;',
  'invalid union': 'let field: A | B;',
  'invalid lexical escape': 'let field = "\\q";',
  'template empty interpolation': 'let field = `head${ }tail`;',
})) test(`negative: ${name}`, () => {
  const parsed = SyntaxSource.parse(source, file);
  const diagnostics = parsed.diagnostics();
  assert.ok(diagnostics.length > 0);
  assert.equal(DiagnosticStructuredOutput.toV3Json(diagnostics, null, null, null), oracle(source, 'diagnostics'));
  diagnostics.length = 0;
  parsed.parsed.diagnostics.length = 0;
  assert.throws(() => parsed.initializerSource(parsed.parsed.program.statements[0]?.initializer), /successful syntax parse/);
});

// Explicit valid JVM cases outside the bounded parser prerequisite. Assert the
// exact current failure; do not rewrite valid source into accepted substitutes.
for (const [name, source, expected, failures] of [
  ['optional chain', 'let field = (missing?.value);', '(missing?.value)', [['E1037', 21, 22], ['E1007', 22, 27]]],
  ['trailing argument comma', 'let field = missing(1,);', 'missing(1,)', [['E1055', 22, 23]]],
  ['binary radix', 'let field = 0b101;', '0b101', [['E1053', 13, 17]]],
]) test(`BLOCKED inherited grammar: ${name}`, () => {
  assert.deepEqual(JSON.parse(oracle(source))[1], [expected]);
  const parsed = SyntaxSource.parse(source, file);
  assert.deepEqual(parsed.diagnostics().map(d => [d.code, d.range.startScalarOffset, d.range.endScalarOffset]), failures);
  assert.throws(() => parsed.initializerSource(parsed.parsed.program.statements[0]?.initializer), /successful syntax parse/);
});

test('BLOCKED inherited geometry: grouped assertion target loses closing delimiter in JVM and ArkTS', () => {
  const source = 'let field = missing as (Row | null);';
  const parsed = SyntaxSource.parse(source, file);
  assert.deepEqual(parsed.diagnostics(), []);
  const initializer = parsed.parsed.program.statements[0].initializer;
  const incomplete = source.slice(initializer.span.startScalarOffset, initializer.span.endScalarOffset);
  assert.equal(incomplete, 'missing as (Row | null');
  assert.deepEqual(JSON.parse(oracle(source))[1], [incomplete]);
  // Neither extending the canonical span nor returning a broken expression is allowed.
  assert.throws(() => parsed.initializerSource(initializer), /exact source geometry/);
});
