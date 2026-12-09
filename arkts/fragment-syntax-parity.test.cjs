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
const { parseDump } = require('./src/compiler.ets');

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
  '-cp', classes, '-d', out, fragment, ...['FragmentSyntaxOracle.java', 'ParserDumpMain.java', 'DumpOutput.java']
    .map(name => path.join(__dirname, 'test-tools', name))], { encoding: 'utf8' });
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
  'optional member, index, call': '((missing /*inside*/)?.field?.[(index)]?.((argument)))',
  'optional grouped chain break': '((missing?.field)?.[index].value)',
  'optional template': '(`🛰️ ${((missing?.field) ?? 2)}`)',
  'decimal conditional without spaces': '(true?.3:4)',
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
  ['binary radix', 'let field = 0b101;', '0b101', [['E1053', 13, 17]]],
]) test(`BLOCKED inherited grammar: ${name}`, () => {
  assert.deepEqual(JSON.parse(oracle(source))[1], [expected]);
  const parsed = SyntaxSource.parse(source, file);
  assert.deepEqual(parsed.diagnostics().map(d => [d.code, d.range.startScalarOffset, d.range.endScalarOffset]), failures);
  assert.throws(() => parsed.initializerSource(parsed.parsed.program.statements[0]?.initializer), /successful syntax parse/);
});

// Expected ranges are computed from authored fixture segments, not either parser.
function authoredGeometry(source, text, diagnostic = false) {
  const start = source.indexOf(text);
  assert.ok(start >= 0, text);
  const end = start + text.length;
  const at = offset => {
    const lines = source.slice(0, offset).split(/\r\n|\r|\n/);
    return [lines.length, lines.at(-1).length + 1];
  };
  // AST span end columns are inclusive; diagnostic end columns are exclusive.
  return [file, ...at(start), ...at(diagnostic ? end : end - 1), start, end];
}

function observedTargets(node) {
  if (node instanceof ast.AssertionExpr || node instanceof ast.InstanceofExpr) {
    const op = node instanceof ast.AssertionExpr ? 'as' : 'instanceof';
    return [[op, geometry(node.span), geometry(node.target.span), spellType(node.target)], ...observedTargets(node.value)];
  }
  if (node instanceof ast.BinaryExpr) return [...observedTargets(node.left), ...observedTargets(node.right)];
  if (node instanceof ast.CallExpr) return observedTargets(node.callee);
  if (node instanceof ast.MemberAccessExpr) return observedTargets(node.obj);
  if (node instanceof ast.IndexExpr) return observedTargets(node.array);
  if (node instanceof ast.TemplateLiteralExpr) return node.parts.flatMap(observedTargets);
  return [];
}

const templateAssertion = 'missing as (Row /* 🛰️ */\r\n| null)';
const templateInstanceof = 'missing instanceof ((pkg . Row))';
const grouped = [
  ['assertion', 'missing as (Row | null)', [
    ['as', 'missing as (Row | null)', 'Row | null', '(Row) | null'],
  ]],
  ['instanceof', 'missing instanceof (Row)', [
    ['instanceof', 'missing instanceof (Row)', 'Row', 'Row'],
  ]],
  ['nested assertion', '(missing) as ((Row /* inner ) */) /* outer */)', [
    ['as', '(missing) as ((Row /* inner ) */) /* outer */)', 'Row', 'Row'],
  ]],
  ['nested instanceof', 'missing instanceof ((pkg . Row /* ) */))', [
    ['instanceof', 'missing instanceof ((pkg . Row /* ) */))', 'pkg . Row', 'pkg.Row'],
  ]],
  ['grouped type with suffix', 'missing as (Row | null) /* gap */ [] | undefined', [
    ['as', 'missing as (Row | null) /* gap */ [] | undefined', 'Row | null) /* gap */ [] | undefined', '(((Row) | null)[]) | undefined'],
  ]],
  ['ungrouped type with suffix', 'missing as Row /* gap */ [] | undefined', [
    ['as', 'missing as Row /* gap */ [] | undefined', 'Row /* gap */ [] | undefined', '((Row)[]) | undefined'],
  ]],
  ['ungrouped instanceof control', 'missing instanceof pkg . Row', [
    ['instanceof', 'missing instanceof pkg . Row', 'pkg . Row', 'pkg.Row'],
  ]],
  ['group before array suffix', 'missing as (Row /* ) */)[]', [
    ['as', 'missing as (Row /* ) */)[]', 'Row /* ) */)[]', '(Row)[]'],
  ]],
  ['grouped assertion before postfix chain', '(missing as (Row)).field[(index)](argument)', [
    ['as', 'missing as (Row)', 'Row', 'Row', '(missing as (Row))'],
  ]],
  ['grouped instanceof before equality', '(missing instanceof (Row)) === false', [
    ['instanceof', 'missing instanceof (Row)', 'Row', 'Row', '(missing instanceof (Row))'],
  ]],
  ['grouped instanceof ends equality', 'left === missing instanceof (Row)', [
    ['instanceof', 'missing instanceof (Row)', 'Row', 'Row'],
  ]],
  ['both operators in nested templates, CRLF and UTF-16', '`🛰️ head\r\n${' + templateAssertion + '} ${`nested ${' + templateInstanceof + '}`} tail`', [
    ['as', templateAssertion, 'Row /* 🛰️ */\r\n| null', '(Row) | null'],
    ['instanceof', templateInstanceof, 'pkg . Row', 'pkg.Row'],
  ]],
];

// Optional byte-for-byte evidence retention; no effect on assertions or class selection.
function retainGrouped(label, source, jvm, arkts, parsed) {
  const directory = process.env.DEAL_GROUPED_SYNTAX_EVIDENCE;
  if (!directory) return;
  const output = path.join(directory, label.replaceAll(/[^a-z0-9]+/g, '-'));
  fs.writeFileSync(output + '.deal', source);
  fs.writeFileSync(output + '.jvm.json', jvm);
  fs.writeFileSync(output + '.arkts.json', JSON.stringify(arkts));
  fs.writeFileSync(output + '.jvm-diagnostics.json', oracle(source, 'diagnostics'));
  fs.writeFileSync(output + '.arkts-diagnostics.json', DiagnosticStructuredOutput.toV3Json(parsed.diagnostics(), null, null, null));
}

function observeGrouped(source) {
  const parsed = SyntaxSource.parse(source, file);
  const diagnostics = parsed.diagnostics();
  const bindings = parsed.parsed.program.statements.map(node => {
    assert.ok(node instanceof ast.VariableDeclaration && node.initializer);
    let projection = '';
    if (!diagnostics.length) {
      try {
        projection = parsed.initializerSource(node.initializer);
      } catch (error) {
        projection = { rejected: error.message };
      }
    }
    return [node.name, projection, geometry(node.initializer.span), observedTargets(node.initializer)];
  });
  return { parsed, observed: [bindings, diagnostics.map(d => [d.code, d.message, d.range])] };
}

for (const [label, expression, targets] of grouped) test(`grouped target: ${label}`, () => {
  const source = `// 🛰️ before\r\nlet field = /* outside */ ${expression} /* after ) */;`;
  const { parsed, observed } = observeGrouped(source);
  const jvm = oracle(source, 'grouped');
  retainGrouped(label, source, jvm, observed, parsed);
  const astRows = targets.map(([op, expr, type, spelling]) =>
    [op, authoredGeometry(source, expr), authoredGeometry(source, type), spelling]);
  assert.deepEqual(observed, [[['field', expression, authoredGeometry(source, expression), astRows]], []]);
  assert.deepEqual(JSON.parse(jvm), [[['field', expression, authoredGeometry(source, expression),
    astRows.map((row, i) => [...row, targets[i][4] ?? targets[i][1]])]], []]);
  compare(source); // Full expression-envelope table agrees; no change to projection checks.
});

for (const [label, operator, rhs, priorSpan] of [
  ['missing closing as', 'as', '(Row', '(Row'],
  ['missing outer closing as', 'as', '((Row)', '((Row'],
  ['missing closing instanceof', 'instanceof', '(Row', '(Row'],
  ['missing outer closing instanceof', 'instanceof', '((Row)', '((Row'],
]) test(`malformed grouped target: ${label}`, () => {
  const source = `// 🛰️ before\r\nlet field = missing ${operator} ${rhs} /* ) */;\r\nlet recovered = (later);`;
  const { parsed, observed } = observeGrouped(source);
  const jvm = oracle(source, 'grouped');
  retainGrouped(label, source, jvm, observed, parsed);
  const targetGeometry = authoredGeometry(source, 'Row');
  const expressionGeometry = authoredGeometry(source, `missing ${operator} ${priorSpan}`);
  const [rangeFile, startLine, startColumn, endLine, endColumn, startScalarOffset, endScalarOffset] = authoredGeometry(source, ';', true);
  const jvmRange = { file: rangeFile, startLine, startColumn, endLine, endColumn, startScalarOffset, endScalarOffset,
    scalarLength: 1, origin: 'SOURCE' };
  const diagnostic = ['E1015', "Expected ')' after type"];
  const recovered = ['recovered', '', authoredGeometry(source, 'later'), []];
  assert.deepEqual(JSON.parse(jvm), [[['field', '', expressionGeometry,
    [[operator, expressionGeometry, targetGeometry, 'Row', '']]], recovered], [[...diagnostic, jvmRange]]]);
  assert.deepEqual(observed[0], [['field', '', expressionGeometry,
    [[operator, expressionGeometry, targetGeometry, 'Row']]], recovered]);
  const [actual] = parsed.diagnostics();
  assert.equal(parsed.diagnostics().length, 1);
  assert.deepEqual([actual.code, actual.message, geometry(actual.range)],
    [...diagnostic, [rangeFile, startLine, startColumn, endLine, endColumn, startScalarOffset, endScalarOffset]]);
  for (const binding of parsed.parsed.program.statements) {
    assert.throws(() => parsed.initializerSource(binding.initializer), /successful syntax parse/);
  }
});

function compareCommaParse(label, source, sourceFile = file) {
  const run = spawnSync('java', ['-cp', [out, classes].join(path.delimiter),
    'deal.arkts.test.ParserDumpMain', sourceFile, source], { encoding: 'utf8', timeout: 30000 });
  assert.equal(run.status, 0, run.stderr);
  const parsed = SyntaxSource.parse(source, sourceFile);
  const dump = parseDump(source, sourceFile);
  const diagnostics = DiagnosticStructuredOutput.toV3Json(parsed.diagnostics(), null, null, null);
  const jvmDiagnostics = sourceFile === file ? oracle(source, 'diagnostics') : null;
  const directory = process.env.DEAL_COMMA_SYNTAX_EVIDENCE;
  if (directory) {
    const base = path.join(directory, label);
    fs.writeFileSync(base + '.deal', source);
    fs.writeFileSync(base + '.arkts.dump', dump + '\n');
    fs.writeFileSync(base + '.jvm.dump', run.stdout);
    fs.writeFileSync(base + '.arkts-diagnostics.json', diagnostics);
    if (jvmDiagnostics !== null) fs.writeFileSync(base + '.jvm-diagnostics.json', jvmDiagnostics);
  }
  assert.equal(dump + '\n', run.stdout);
  if (jvmDiagnostics !== null) assert.equal(diagnostics, jvmDiagnostics);
  return parsed;
}

const trailingExpressions = {
  'argument': 'missing(1,)',
  'empty-argument-control': 'missing()',
  'postfix': '(missing /* callee */)(one, other(2,), /* ) */\r\n ).field[(key)]',
  'nested-templates': '(`🛰️ ${`inner ${missing(other(1,), "🛰️", /* ) */\r\n  )}`} tail`)',
  'function-expression': 'function(value: number, /* 🛰️ */): number { return value; }',
  'async-function-expression': 'async function(value: number,): Promise<number> { return value; }',
  'arrow': '(one: number, two: number, // 🛰️\r\n ): number => one + two',
  'async-arrow': 'async (x: number,): Promise<number> => x',
  'arrow-with-grouped-function-result': '(x,): ((k: number,) => number) => (k,): number => x',
  'grouped-function-target': 'missing as ((x: number,) => string)',
  'array-control': '[1, 2,]',
  'object-control': '{ a: 1, }',
};
for (const [label, expression] of Object.entries(trailingExpressions)) test(`trailing comma: ${label}`, () => {
  const source = label === 'argument' ? 'let field = missing(1,);'
    : `// 🛰️ prefix\r\nlet field = /* before */ ${expression} /* after */;`;
  compareCommaParse(label, source);
  const parsed = compare(source);
  const initializer = parsed.parsed.program.statements[0].initializer;
  assert.equal(parsed.initializerSource(initializer), expression);
  assert.deepEqual(geometry(parsed.parsed.initializerEnvelope(initializer)), authoredGeometry(source, expression));
});

for (const [label, type, spelling, nodeText] of [
  ['function-type', '(value: number,) => string', '(value: number) => string'],
  ['nested-function-type', '(cb: (x: pkg.Row, /* 🛰️ */\r\n ) => string, name: string,) => Promise<pkg.Row>',
    '(cb: (x: pkg.Row) => string, name: string) => Promise<pkg.Row>'],
  ['array-function-type', '((x: number,) => string)[]', '((x: number) => string)[]', '(x: number,) => string)[]'],
  ['empty-function-type-control', '() => number', '() => number'],
]) test(`trailing comma: ${label}`, () => {
  const source = `// 🛰️ prefix\r\nlet field: ${type} /* after */;`;
  compareCommaParse(label, source);
  const parsed = compare(source, 'types');
  const annotation = parsed.parsed.program.statements[0].typeAnnotation;
  assert.equal(spellType(annotation), spelling);
  assert.deepEqual(geometry(annotation.span), authoredGeometry(source, nodeText ?? type));
});

test('trailing comma: declarations share parameter syntax, including declaration files', () => {
  const parameters = 'one: number, two: string, /* 🛰️ ) */\r\n ';
  const implementation = `export function take(${parameters}): number { return one; }`;
  compareCommaParse('declaration', implementation);
  compare(implementation);
  const declaration = `export function take(${parameters}): number;`;
  const parsed = compareCommaParse('external-declaration', declaration, 'host.d.deal');
  assert.deepEqual(parsed.diagnostics(), []);
  const fn = parsed.parsed.program.statements[0].declaration;
  assert.equal(fn.isExternal, true);
  assert.deepEqual(fn.params.map(p => [p.name, spellType(p.type)]), [['one', 'number'], ['two', 'string']]);
});

test('trailing comma: contextual expression parameters are still untyped in the AST', () => {
  for (const [label, expression] of [
    ['contextual-arrow', '(arg,): number => arg'],
    ['contextual-function', 'function(arg,): number { return arg; }'],
  ]) {
    const source = `let field: (value: number,) => number = ${expression};`;
    compareCommaParse(label, source);
    const parsed = compare(source);
    const value = parsed.parsed.program.statements[0].initializer;
    assert.equal(value.params.length, 1);
    assert.equal(value.params[0].type, null);
    assert.equal(parsed.initializerSource(value), expression);
  }
});

test('malformed function type: missing colon before trailing comma', () => {
  const source = 'let f: (x: number, y,) => number;\nlet recovered = next;';
  const parsed = compareCommaParse('type-missing-colon', source);
  assert.deepEqual(parsed.diagnostics().map(d => [d.code, d.message, geometry(d.range)]),
    [['E1008', "Expected ':' after parameter name in function type", [file, 1, 21, 1, 22, 20, 21]]]);
  const [binding, recovered] = parsed.parsed.program.statements;
  assert.equal(parsed.parsed.program.statements.length, 2);
  assert.equal(binding.name, 'f');
  assert.equal(spellType(binding.typeAnnotation), '(x: number) => number');
  assert.equal(recovered.name, 'recovered');
  assert.equal(recovered.initializer.name, 'next');
  assert.throws(() => parsed.initializerSource(recovered.initializer), /successful syntax parse/);
});

// Expected anchors come from marked fixture tokens. The marks are test-only;
// neither parser receives them. A retained closer does not make a hole valid.
for (const [label, marked, codes] of [
  ['argument-comma-only', 'let bad = missing(«,);', ['E1037']],
  ['argument-leading-hole', 'let bad = missing(«,1,);', ['E1037']],
  ['argument-double-at-end', 'let bad = missing(1,«,);', ['E1037']],
  ['argument-holes', 'let bad = missing(1,«, /* 🛰️ */\r\n «,2,);', ['E1037', 'E1037']],
  ['nested-argument-holes', 'let bad = missing(other(«,«,),«,);', ['E1037', 'E1037', 'E1037']],
  ['argument-unclosed', 'let bad = missing(1,«;', ['E1037', 'E1010']],
  ['type-comma-only', 'let bad: («,) => number = later;', ['E1029']],
  ['type-leading-hole', 'let bad: («,x: number,) => number = later;', ['E1029']],
  ['type-holes', 'let bad: (x: number,«, /* 🛰️ */\r\n «,y: string,) => number = later;', ['E1029', 'E1029']],
  ['type-missing-annotation', 'let bad: (x: «,y: number,) => number = later;', ['E1032']],
  ['declaration-comma-only', 'function bad(«,): number { return 1; }', ['E1029']],
  ['declaration-hole', 'function bad(x: number,«,y: string,): number { return x; }', ['E1029']],
  ['function-expression-holes', 'let bad = function(a: number,«,«,b: number,): number { return a; };', ['E1029', 'E1029']],
  ['arrow-hole', 'let bad = (x: number,«,): number => x;', ['E1029']],
  ['arrow-comma-only', 'let bad = («,): number => 0;', ['E1037']],
  ['arrow-line-break-still-rejected', 'let bad = (x: number,): number /* 🛰️\r\n */ «=> x;', ['E1007']],
]) test(`malformed comma list: ${label}`, () => {
  const pieces = marked.split('«');
  const prefix = '// 🛰️ prefix\r\n';
  const source = prefix + pieces.join('') + '\r\nlet recovered = next;';
  const expected = [];
  let offset = prefix.length + pieces[0].length;
  for (const piece of pieces.slice(1)) {
    const token = piece.startsWith('=>') ? '=>' : piece[0];
    const at = index => {
      const lines = source.slice(0, index).split(/\r\n|\r|\n/);
      return [lines.length, lines.at(-1).length + 1];
    };
    expected.push([file, ...at(offset), ...at(offset + token.length), offset, offset + token.length]);
    offset += piece.length;
  }
  if (label === 'argument-unclosed') expected.push(expected[0]);
  const parsed = compareCommaParse(label, source);
  assert.deepEqual(parsed.diagnostics().map(d => [d.code, geometry(d.range)]),
    codes.map((code, index) => [code, expected[index]]));
  const recovered = parsed.parsed.program.statements.at(-1);
  assert.equal(recovered.name, 'recovered');
  assert.throws(() => parsed.initializerSource(recovered.initializer), /successful syntax parse/);
});
