const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { after, before, test } = require('node:test');
require('./host-loader.cjs');
const { UiDiagnostic } = require('./src/dealui/diagnostic.ets');
const { uiDiagnosticToV3Json } = require('./src/dealui/diagnostic-json.ets');
const { parseUiSyntaxViews } = require('./src/dealui/syntax-views.ets');
const { UiSyntaxUnavailable } = require('./src/dealui/syntax-tokens.ets');
const { CompilerDiagnostic } = require('./src/diagnostics/compiler-diagnostic.ets');
const { CallContext, CauseContext, ConstructionContext, CycleContext, CycleEdge,
  DiagnosticFacts, ExportContext, LanguageDifference, LoweringContext, NameCandidate, NameContext,
  NameObservation, Operand, OperatorContext, PathSegment, ResolutionContext, SyntaxContext,
  SyntaxInsertion, ToolContext, ToolOutput, TypeComponent, TypeMismatch,
} = require('./src/diagnostics/diagnostic-facts.ets');
const { DiagnosticExcerpt } = require('./src/diagnostics/diagnostic-excerpt.ets');
const { MissingSymbol } = require('./src/diagnostics/diagnostic-missing-symbol.ets');
const { DiagnosticOccurrence, SnapshotKind } = require('./src/diagnostics/diagnostic-occurrence.ets');
const { DiagnosticNote, DiagnosticRange, RangeOrigin } = require('./src/diagnostics/range.ets');

let work, classpath;
function run(command, args) {
  const result = spawnSync(command, args, { encoding: 'utf8', timeout: 30000 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  return result.stdout;
}
before(() => {
  const core = process.env.DEAL_UI_DIAGNOSTIC_CORE_CLASSES;
  const ui = process.env.DEAL_UI_DIAGNOSTIC_UI_CLASSES;
  assert.ok(core && ui, 'Set DEAL_UI_DIAGNOSTIC_CORE_CLASSES and DEAL_UI_DIAGNOSTIC_UI_CLASSES to current JVM builds');
  work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-ui-diagnostic-v3-'));
  const classes = path.join(work, 'classes'), empty = path.join(work, 'empty');
  fs.mkdirSync(classes);
  fs.mkdirSync(empty);
  classpath = [classes, core, ui].join(path.delimiter);
  run('javac', ['--release', '25', '-proc:none', '-implicit:none', '-sourcepath', empty,
    '-cp', classpath, '-d', classes, path.join(__dirname, 'test-tools/UiDiagnosticV3Oracle.java')]);
});
after(() => {
  if (work) fs.rmSync(work, { recursive: true, force: true });
});
function oracle(...args) {
  return run('java', ['-cp', classpath, 'UiDiagnosticV3Oracle', ...args]);
}
function rejection(file, source) {
  let diagnostic;
  assert.throws(() => parseUiSyntaxViews(file, source), error => {
    diagnostic = error;
    return error instanceof UiDiagnostic;
  });
  return diagnostic;
}

const expr = value => `export view Main(): View { ui.Text(value: ${value}) }`;
for (const [name, source, code] of [
  ['import', 'import { Text } from "ui"; view Main(): View {}', 'UI1020'],
  ['node', 'view Main(): View { if (flag) {} }', 'UI1021'],
  ['foreach', 'view Main(): View { ForEach(rows ?? fallback, item: Row, key: item.id) {} }', 'UI1022'],
  ['invocation-decoded', 'view Main(): View { ui.Text("x\\u0061😀") }', 'UI1023'],
  ['invocation-empty', 'view Main(): View { ui.Text("") }', 'UI1023'],
  ['template', expr('`value ${state.text}`'), 'UI1024'],
  ['operator', expr('left >>> right'), 'UI1025'],
  ['coercing-equality', expr('left == right'), 'UI1026'],
  ['coalescing-crlf', '// 😀\r\n' + expr('left ?? right'), 'UI1027'],
  ['coalescing-cr', '// 😀\r' + expr('left ?? right'), 'UI1027'],
  ['optional-chain', expr('state.maybe?.name'), 'UI1028'],
  ['indexing', expr('rows[position]'), 'UI1029'],
  ['postfix', expr('selected!'), 'UI1030'],
  ['assignment', expr('count >>>= next'), 'UI1031'],
  ['identifier', expr('value + )'), 'UI1007'],
  ['expected-token', 'view Main(): Other {}', 'UI1009'],
  ['conditional', expr('flag ? yes : no'), 'UI1015'],
  ['function-call', expr('makeText()'), 'UI1016'],
  ['eof', 'view Main(): View', 'UI1009'],
  ['empty', '', 'UI1001'],
  ['bad-escape', expr('"\\q"'), 'UI1012'],
  ['long-template', expr('`' + 'x'.repeat(280) + '`'), 'UI1024'],
  ['excerpt-boundary', '/*' + 'x'.repeat(300) + '*/ ' + expr('left ?? right') + ' // ' + 'x'.repeat(260), 'UI1027'],
]) {
  test(`strict rejection v3 equals JVM bytes: ${name}`, () => {
    const file = path.join(work, name + '.dealui');
    fs.writeFileSync(file, source);
    const failure = rejection(file, source);
    const expected = oracle('parse', work, file);
    assert.equal(failure.code, code);
    assert.equal(uiDiagnosticToV3Json(failure, work), expected);
  });
}

test('serialization retains the consumed source despite later observations', () => {
  const source = expr('left ?? right');
  const file = path.join(work, 'snapshot.dealui');
  fs.writeFileSync(file, source);
  const expected = oracle('parse', work, file);
  const failure = rejection(file, source);
  const observed = failure.sources();
  observed.set(file, 'changed caller copy');
  fs.writeFileSync(file, 'changed file');
  failure.withSources(new Map([[file, 'changed subsequent observation']]));
  assert.equal(uiDiagnosticToV3Json(failure, work), expected);
});

test('relative project roots are rejected; an explicitly resolved root matches JVM bytes', () => {
  const relativeRoot = 'project';
  const absoluteRoot = path.resolve(work, relativeRoot);
  const file = path.join(absoluteRoot, 'root.dealui');
  const source = expr('left ?? right');
  fs.mkdirSync(absoluteRoot);
  fs.writeFileSync(file, source);
  const failure = rejection(file, source);
  for (const root of [relativeRoot, '.', '']) {
    assert.throws(() => uiDiagnosticToV3Json(failure, root), /projectRoot must be absolute/);
  }
  const expected = oracle('parse', absoluteRoot, file);
  assert.equal(JSON.parse(expected).files[0].file, 'root.dealui');
  assert.equal(uiDiagnosticToV3Json(failure, absoluteRoot), expected);
});

test('UI-owned facts are retained independently of the caller and getter', () => {
  const source = expr('left ?? right');
  const file = path.join(work, 'facts.dealui');
  fs.writeFileSync(file, source);
  const failure = rejection(file, source);
  const facts = failure.facts();
  failure.withFacts(facts);
  facts.syntax.expectedKinds.length = 0;
  failure.facts().guidance.length = 0;
  assert.equal(uiDiagnosticToV3Json(failure, work), oracle('parse', work, file));
});

test('numeric prerequisite failure is not an authored UI diagnostic', () => {
  assert.throws(() => parseUiSyntaxViews('app.dealui', expr('left ?? 42')), UiSyntaxUnavailable);
});

test('explicit registered responsibility and unregistered fallback match JVM', () => {
  const expected = JSON.parse(oracle('registry')).diagnostics;
  for (const diagnostic of expected) {
    const failure = new UiDiagnostic(diagnostic.code, 'classification', '', 1, 1);
    const report = JSON.parse(uiDiagnosticToV3Json(failure));
    assert.deepEqual(report.files, []);
    assert.deepEqual(report.diagnostics, [diagnostic]);
  }
});

test('retained compiler batch preserves order, repeats, warnings, notes and cause indexes', () => {
  const file = path.join(work, 'app.deal'), provider = path.join(work, 'provider.deal');
  const range = (file, start) => new DiagnosticRange(file, 1, start + 1, 1, start + 2,
    start, start + 1, 1, RangeOrigin.SOURCE);
  const late = range(file, 3), early = range(file, 0);
  const first = new CompilerDiagnostic('E1037', 'error', 'first', late,
    [new DiagnosticNote('provider', range(provider, 0))], [],
    new DiagnosticFacts('test.producer', 'parse.expression', 'expression', 'token', ['guidance']))
    .withOccurrence(new DiagnosticOccurrence('original-revision', 'root', null));
  const warning = new CompilerDiagnostic('E1037', 'warning', 'warning', early, []);
  const last = new CompilerDiagnostic('E1037', 'error', 'last', early, [new DiagnosticNote('related', late)])
    .withOccurrence(new DiagnosticOccurrence('original-revision', 'dependent', 'root'));
  const batch = [first, warning, warning, last];
  const failure = UiDiagnostic.compilerBatch(batch, file, 'abcd').withSources(new Map([[provider, 'x']]));
  const expected = oracle('batch', work);
  assert.equal(uiDiagnosticToV3Json(failure, work), expected);
  batch.length = 0;
  first.notes.length = 0;
  first.facts.guidance.push('changed');
  first.occurrence.sourceRevisions.set(provider, 'changed');
  assert.equal(uiDiagnosticToV3Json(failure, work), expected);
  const returned = failure.compilerDiagnostics();
  returned[0].notes.length = 0;
  returned[0].facts.guidance.length = 0;
  returned[0].occurrence.sourceRevisions.set(provider, 'changed again');
  returned.length = 0;
  const actual = uiDiagnosticToV3Json(failure, work);
  assert.equal(actual, expected);
  assert.equal(JSON.parse(actual).diagnostics[3].cause, 0);
});

// Transport-only fixture covering each nested fact carrier, including fields
// that the core wire projection intentionally does not expose.
function richDiagnostic(file, provider) {
  const at = new DiagnosticRange(file, 1, 2, 1, 3, 1, 2, 1, RangeOrigin.SOURCE);
  const related = new DiagnosticRange(provider, 1, 1, 1, 2, 0, 1, 1, RangeOrigin.SOURCE);
  const facts = new DiagnosticFacts('test.producer', 'test.operation', 'number', 'string', ['guidance'],
    [new PathSegment('FIELD', 'value')])
    .withCall(new CallContext('apply', '(number) => void', related, 0, 'value', 1, 1, related))
    .withOperator(new OperatorContext('+', [new Operand('left', 'number', at)], ['number + number']))
    .withMismatch(new TypeMismatch('type.exact', [new TypeComponent('FUNCTION_PARAMETER', 0)],
      'number', 'string', false))
    .withSyntax(new SyntaxContext('statement', ['SEMICOLON'], 'ID', 'x', 1, false,
      new SyntaxInsertion(1, ';')))
    .withNames(new NameContext([new NameCandidate('value', 'variable', 'number', related, 2, 1)], 2, true,
      [new NameObservation('value', 'variable', 'OUT_OF_SCOPE', related)], 3))
    .withConstruction(new ConstructionContext('State', provider, related, 'value', false, related, related))
    .withExports(new ExportContext('app', 'State', ['Row'], 2, true, at))
    .withResolution(new ResolutionContext('app', 'bare', [provider], 2, true))
    .withCycle(new CycleContext([new CycleEdge(file, provider, at)], 2, true))
    .withTool(new ToolContext('compile', 'compiler', null, 'TIMED_OUT', 17,
      new ToolOutput('partial', 20, 7, true), new ToolOutput('error', 5, 5, false)))
    .withLowering(new LoweringContext(file, 'capability', 'rule', 'DEAL_V1_6', '1', 'source'))
    .withCause(new CauseContext('reason', 'operation', at, 'previous'))
    .withLanguageDifference(new LanguageDifference('TYPESCRIPT', 'RESTRICTION', 'feature'));
  return new CompilerDiagnostic('E1037', 'error', 'rich specimen', at,
    [new DiagnosticNote('provider', related)], [new MissingSymbol('class', 'State', 'app', ['constraint'])], facts,
    DiagnosticExcerpt.fromSource(file, 'abcd', at),
    new DiagnosticOccurrence('revision', 'rich', null, SnapshotKind.REJECTED_CANDIDATE,
      new Map([[provider, 'provider-revision']])));
}

function mutateEvidence(d) {
  // Exercise all mutable collection types, including nested element records.
  d.notes[0].range.startColumn = 99;
  d.notes.length = 0;
  d.range.endColumn = 99;
  d.missingSymbols[0].constraints.push('changed');
  d.missingSymbols[0].name = 'changed';
  d.facts.guidance.length = 0;
  d.facts.path[0].name = 'changed';
  d.facts.call.parameterRange.startColumn = 99;
  d.facts.operator.operands[0].range.startColumn = 99;
  d.facts.operator.operands.length = 0;
  d.facts.operator.acceptedCombinations.length = 0;
  d.facts.mismatch.path[0].index = 9;
  d.facts.syntax.expectedKinds.length = 0;
  d.facts.syntax.insertion.utf16Offset = 99;
  d.facts.names.candidates[0].distance = 99;
  d.facts.names.candidates.length = 0;
  d.facts.names.observations[0].declarationRange.startColumn = 99;
  d.facts.names.observations.length = 0;
  d.facts.construction.annotationRange.startColumn = 99;
  d.facts.exports.available.length = 0;
  d.facts.resolution.attempted.length = 0;
  d.facts.cycle.edges[0].importRange.startColumn = 99;
  d.facts.cycle.edges.length = 0;
  d.facts.tool.deadlineSeconds = 99;
  d.facts.tool.stdout.text = 'changed';
  d.facts.tool.stderr.byteCount = 99;
  d.facts.lowering.validatorRule = 'changed';
  d.facts.cause.range.startColumn = 99;
  d.facts.languageDifference.feature = 'changed';
  d.excerpt.text = 'changed';
  d.occurrence.sourceRevisions.set('new.deal', 'changed');
}

test('retained compiler evidence is independent at both ownership boundaries', () => {
  const file = path.join(work, 'rich.deal'), provider = path.join(work, 'provider.deal');
  const original = richDiagnostic(file, provider);
  const failure = UiDiagnostic.compilerBatch([original], file, 'abcd');
  const expected = richDiagnostic(file, provider);
  const wire = uiDiagnosticToV3Json(failure, work);
  assert.deepEqual(failure.compilerDiagnostics(), [expected]);
  mutateEvidence(original);
  assert.deepEqual(failure.compilerDiagnostics(), [expected], 'capture must isolate all nested evidence');
  assert.equal(uiDiagnosticToV3Json(failure, work), wire);
  mutateEvidence(failure.compilerDiagnostics()[0]);
  assert.deepEqual(failure.compilerDiagnostics(), [expected], 'getter must not expose retained evidence');
  assert.equal(uiDiagnosticToV3Json(failure, work), wire);
  assert.equal(failure.compilerDiagnostics()[0].facts.tool.deadlineSeconds, 17);
});
