const assert = require('node:assert/strict');
const test = require('node:test');
require('./host-loader.cjs');
const { DiagnosticTransportV3 } = require('./src/diagnostics/diagnostic-transport-v3.ets');
const { DiagnosticStructuredOutput } = require('./src/diagnostics/diagnostic-structured-output.ets');
const { CompilerDiagnostic } = require('./src/diagnostics/compiler-diagnostic.ets');
const { DiagnosticRange, RangeOrigin } = require('./src/diagnostics/range.ets');
const { DiagnosticFacts, ResolutionContext } = require('./src/diagnostics/diagnostic-facts.ets');
const { DiagnosticOccurrence } = require('./src/diagnostics/diagnostic-occurrence.ets');
const { OperationalDiagnostic } = require('./src/diagnostics/operational-diagnostic.ets');

const root = '/work/project';
const file = root + '/src/main.deal';

test('accepted v3 report is exact canonical minified bytes', () => {
  assert.equal(DiagnosticTransportV3.accepted(),
    '{"diagnostics":[],"files":[],"status":"accepted","version":3}');
  assert.equal(DiagnosticTransportV3.toCompilerJson([], new Map(), [], true, root),
    '{"diagnostics":[],"files":[],"status":"accepted","version":3}');
});

test('source revision matches the frozen JVM UTF-16 digest vector', () => {
  const source = 'export function main(): number {return 42;}';
  assert.equal(DiagnosticOccurrence.sourceRevision(
    '/tmp/arkts-messenger-poc-parity.8eT29nbq/cases/targeted-v16/minimal/project/src/main.deal', source),
  '9a95c538d70c16589d438927a5f69633c58d5301e3f8ebac280f6091c52fa09e');
});

test('rejected v3 report retains source snapshot, context and canonical bytes', () => {
  const source = 'export function main(): number {return 42;}';
  const diagnostic = new CompilerDiagnostic('E2011', 'error',
    "Entry module 'main' must have non-async signature '(): void'",
    new DiagnosticRange(file, 1, 1, 1, 44, 0, 43, 43, RangeOrigin.SOURCE), null);
  assert.equal(DiagnosticTransportV3.toCompilerJson([diagnostic],
    new Map([[file, source]]), [], true, root),
  '{"context":[{"file":0,"start":0,"text":"export function main(): number {return 42;}"}],'
  + '"diagnostics":[{"code":"E2011","context":0,"message":"Entry module \'main\' must have non-async signature \'(): void\'",'
  + '"range":{"at":[1,1,1,44],"file":0,"offset":[0,43]},"responsibility":"SOURCE_CONTRACT","severity":"error"}],'
  + '"files":[{"file":"src/main.deal","revision":"d5b36597edbe70865ab648fd1371c2194f0d32f638376e12574dc90d0b428c9c",'
  + '"snapshot":"current"}],"status":"rejected","version":3}');
});

test('producer facts and bounded evidence serialize without invention', () => {
  const source = 'import * as x from "std/x";\nexport function main(): void {}\n';
  const diagnostic = new CompilerDiagnostic('E2003', 'error',
    "Module not found: 'std/x'. Attempted: /work/project/src/std/x.deal",
    new DiagnosticRange(file, 1, 1, 1, 24, 0, 23, 23, RangeOrigin.SOURCE), null, null,
    new DiagnosticFacts('module.search-exhausted', 'module.resolve',
      'readable module candidate', 'no candidate found', ['Inspect configured module roots.'],
      undefined, undefined, undefined, undefined, undefined, undefined, undefined, undefined,
      new ResolutionContext('std/x', 'bare', ['/work/project/src/std/x.deal'], 1, false)));
  const report = JSON.parse(DiagnosticTransportV3.toCompilerJson([diagnostic],
    new Map([[file, source]]), [], true, root));
  assert.deepEqual(report.diagnostics[0].evidence, {
    resolution: {
      specifier: 'std/x', mode: 'bare',
      attempted: { items: ['/work/project/src/std/x.deal'] }
    }
  });
  assert.equal(report.diagnostics[0].reason, 'module.search-exhausted');
  assert.equal(report.diagnostics[0].operation, 'module.resolve');
  assert.deepEqual(report.diagnostics[0].guidance, ['Inspect configured module roots.']);
  assert.equal(report.diagnostics[0].context, 0);
});

test('absent producer facts stay absent and long excerpts stay bounded', () => {
  const source = 'a'.repeat(600);
  const diagnostic = new CompilerDiagnostic('E1001', 'error', 'Unrecognized character',
    new DiagnosticRange(file, 1, 501, 1, 502, 500, 501, 1, RangeOrigin.SOURCE), null);
  const report = JSON.parse(DiagnosticTransportV3.toCompilerJson([diagnostic],
    new Map([[file, source]]), [], true, root));
  const value = report.diagnostics[0];
  assert.deepEqual(Object.keys(value).sort(),
    ['code', 'context', 'message', 'range', 'responsibility', 'severity']);
  assert.equal(report.context[0].start, 420);
  assert.equal(report.context[0].text.length, 180);
  assert.equal(report.context[0].primaryTruncated, undefined);
});

test('canonical report ordering matches the JVM key and keeps exact repeats once', () => {
  const source = 'export function main(): number {return 42;}';
  const late = new CompilerDiagnostic('E3001', 'error', 'late',
    new DiagnosticRange(file, 1, 43, 1, 44, 42, 43, 1, RangeOrigin.SOURCE), null);
  const early = new CompilerDiagnostic('E1001', 'error', 'early',
    new DiagnosticRange(file, 1, 1, 1, 2, 0, 1, 1, RangeOrigin.SOURCE), null);
  const report = JSON.parse(DiagnosticTransportV3.toCompilerJson([late, early, early],
    new Map([[file, source]]), [], true, root));
  assert.deepEqual(report.diagnostics.map(value => value.message), ['early', 'late']);
});

test('standalone v3 serialization preserves supplied phase order and repeated diagnostics', () => {
  const late = new CompilerDiagnostic('E3001', 'error', 'late',
    new DiagnosticRange(file, 1, 43, 1, 44, 42, 43, 1, RangeOrigin.SOURCE), null);
  const early = new CompilerDiagnostic('E1001', 'error', 'early',
    new DiagnosticRange(file, 1, 1, 1, 2, 0, 1, 1, RangeOrigin.SOURCE), null);
  const report = JSON.parse(DiagnosticStructuredOutput.toV3Json([late, early, early],
    null, null, null));
  assert.deepEqual(report.files, []);
  assert.deepEqual(report.diagnostics.map(value => value.message), ['late', 'early', 'early']);
});

test('multi-file references retain the snapshot selected by canonical reindexing', () => {
  const a = root + '/a.deal', b = root + '/b.deal';
  const diagnostics = [
    new CompilerDiagnostic('E1001', 'error', 'synthetic', DiagnosticRange.synthetic(a), null),
    new CompilerDiagnostic('E1001', 'error', 'source',
      new DiagnosticRange(b, 1, 1, 1, 2, 0, 1, 1, RangeOrigin.SOURCE), null),
  ];
  const report = JSON.parse(DiagnosticTransportV3.toCompilerJson(diagnostics,
    new Map([[a, 'a'], [b, 'b']]), [], true, root));
  assert.deepEqual(report.files.map(item => item.file), ['b.deal', 'a.deal']);
  assert.equal(report.files[report.context[0].file].file, 'b.deal');
  assert.equal(report.context[0].text, 'b');
  assert.equal(report.files[report.diagnostics[1].range.file].file, 'b.deal');
});

test('operational failures produce failed status with a real failure entry', () => {
  const failure = new OperationalDiagnostic('publication.stage', 'PUBLICATION',
    'PUBLICATION', 'COMPILER_CONTRACT', 'cannot publish');
  const report = JSON.parse(DiagnosticTransportV3.toCompilerJson([], new Map(),
    [failure], true, root));
  assert.equal(report.status, 'failed');
  assert.deepEqual(report.failures, [{
    reason: 'publication.stage', responsibility: 'COMPILER_CONTRACT', message: 'cannot publish'
  }]);
});

test('legacy v1 serializer remains the default for existing callers', () => {
  const diagnostic = new CompilerDiagnostic('E1001', 'error', 'Unrecognized character',
    new DiagnosticRange(file, 1, 1, 1, 2, 0, 1, 1, RangeOrigin.SOURCE), null);
  const text = DiagnosticStructuredOutput.toJson([diagnostic]);
  assert.match(text, /^\{\n  "version": 1,\n/);
  assert.match(text, /"code": "E1001"/);
  assert.doesNotMatch(text, /"status"/);
});
