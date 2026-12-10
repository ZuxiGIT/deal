const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { execFileSync } = require('node:child_process');
require('./host-loader.cjs');
const { checkUiAnnotation } = require('./src/dealui/checked-annotation.ets');
const { UiCheckedSource } = require('./src/dealui/checked-source.ets');
const { TypeArray, TypeNullable, TypeClass, TypeFunc, Types } = require('./src/types/types.ets');
const { TypeChecker } = require('./src/checker/type-checker.ets');

const core = process.env.DEAL_UI_CHECKED_CORE_CLASSES;
const ui = process.env.DEAL_UI_CHECKED_UI_CLASSES;
assert.ok(core && ui, 'Set DEAL_UI_CHECKED_{CORE_CLASSES,UI_CLASSES} to actual JVM oracle classes');
const work = fs.mkdtempSync(path.join(process.env.DEAL_UI_CHECKED_ANNOTATION_EVIDENCE || os.tmpdir(), 'annotation-facts-'));
const classes = path.join(work, 'classes');
const empty = path.join(work, 'empty');
fs.mkdirSync(classes); fs.mkdirSync(empty);
const classpath = [classes, core, ui].join(path.delimiter);
execFileSync('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty,
  '-cp', classpath, '-d', classes, path.join(__dirname, 'test-tools/UiCheckedAnnotationOracle.java')]);
if (!process.env.DEAL_UI_CHECKED_ANNOTATION_EVIDENCE) process.once('exit', () => fs.rmSync(work, { recursive: true, force: true }));

// Compare recursive type structure, not a pretty-print that drops providers or qualifiers.
function spelling(t) {
  if (t instanceof TypeFunc) return `fn(${t.paramTypes.map(spelling).join(',')})->${spelling(t.returnType)}:${t.isAsync}`;
  if (t instanceof TypeNullable) return `nullish(${spelling(t.inner)},${t.admitsNull},${t.admitsUndefined})`;
  if (t instanceof TypeArray) return `array(${spelling(t.element)},${t.readonly})`;
  if (t instanceof TypeClass) {
    const m = t.identity.moduleIdentity;
    const p = m.projectIdentity;
    const provider = p ? `${p.configuredRootText},${p.normalizedRootPath},[${p.relativeModuleComponents.join(', ')}]`
      : m.kind === 'builtin' ? 'builtin' : `external:${m.rawImportSpecifier}`;
    return `class(${t.name},${t.providerModule},${t.identity.className},${provider})`;
  }
  return TypeChecker.typeName(t);
}

const baseSources = new Map([
  ['app.deal', 'import * as a from "host/a"; import * as same from "host/a"; import * as b from "host/b";\n'
    + 'class Private { value: number; } export class State { row: a.Row; }\n'
    + 'export function uiAnnotationFragment(value: State): State { return value; }'],
  ['host/a.d.deal', 'export class Row { value: number; } class Hidden { label: string; }'],
  ['host/b.d.deal', 'export class Row { value: number; }'],
]);
const baseTargets = new Map([
  ['app.deal', new Map([['host/a', 'host/a.d.deal'], ['host/b', 'host/b.d.deal']])],
  ['host/a.d.deal', new Map()], ['host/b.d.deal', new Map()],
]);
function checked(text, sources = baseSources, targets = baseTargets, module = 'app.deal') {
  const before = JSON.stringify([...sources]);
  const edges = JSON.stringify([...targets].map(([id, map]) => [id, [...map]]));
  const result = checkUiAnnotation('annotation', text, module, sources, targets);
  assert.equal(JSON.stringify([...sources]), before);
  assert.equal(JSON.stringify([...targets].map(([id, map]) => [id, [...map]])), edges);
  return result;
}
let sequence = 0;
function oracle(text, sources = baseSources, module = 'app.deal', imports = []) {
  const dir = path.join(work, String(sequence++)); fs.mkdirSync(dir);
  const annotation = path.join(dir, 'annotation.txt'); fs.writeFileSync(annotation, text);
  const args = [module, annotation, String(imports.length), ...imports.flat()];
  let i = 0;
  for (const [id, source] of sources) {
    const file = path.join(dir, `${i++}.deal`); fs.writeFileSync(file, source);
    args.push(id, file);
  }
  const result = execFileSync('java', ['-cp', classpath, 'deal.ui.UiCheckedAnnotationOracle', ...args], { encoding: 'utf8' }).trimEnd();
  fs.writeFileSync(path.join(dir, 'jvm.txt'), result + '\n');
  return result.split('\n');
}
function agree(text, expected = null) {
  const result = checked(text);
  assert.deepEqual(result.diagnostics, [], text);
  assert.ok(result.type, text);
  const actual = spelling(result.type);
  assert.deepEqual(oracle(text), ['TYPE|' + actual], text);
  if (expected !== null) assert.equal(actual, expected, text);
  return result.type;
}

test('lossless nested readonly/nullish arrays, unknown absorption, records and signatures', () => {
  for (const [text, expected] of [
    ['number[][]', 'array(array(number,false),false)'],
    ['readonly ((readonly (number | null)[] | undefined)[])[] | null | undefined',
      'nullish(array(array(nullish(array(nullish(number,true,false),true),false,true),false),true),true,true)'],
    ['readonly (unknown | null | undefined)[]', 'array(unknown,true)'],
    ['Record<string, string> | null', 'nullish(Record<string, string>,true,false)'],
    ['Record<string, unknown>[]', 'array(Record<string, unknown>,false)'],
    ['(value: readonly (a.Row | null)[]) => Promise<readonly (b.Row | undefined)[]>', null],
    ['() => never', 'fn()->never:false'],
    ['undefined | null', null], ['null', 'null'], ['undefined', 'undefined'], ['Error', null],
  ]) agree(text, expected);
});

test('provider identity follows checked aliases and agrees with actual fields, not short names', () => {
  const a = agree('a.Row');
  const same = agree('same.Row');
  const b = agree('b.Row');
  const local = agree('Private');
  assert.ok(Types.equals(a, same));
  assert.equal(a.providerModule, 'host/a.d.deal');
  assert.equal(b.providerModule, 'host/b.d.deal');
  assert.equal(a.name, b.name);
  assert.ok(!Types.equals(a, b));
  assert.ok(!a.identity.equals(b.identity));
  assert.equal(local.providerModule, 'app.deal');
  const base = UiCheckedSource.check(baseSources, baseTargets).context;
  const state = agree('State');
  assert.ok(Types.equals(base.declaration(state).fields[0].type, a));
  assert.equal(base.declaration(local).exported, false);
});

test('real UI import-only annotation context and actual JVM UiCheckedSource.annotation', () => {
  const file = path.join(work, 'pack.dealui-pack');
  const context = file + '.ui-annotation.deal';
  const sources = new Map(baseSources);
  sources.set(context, 'import * as gfx from "host/a"; import * as other from "host/b";');
  const targets = new Map(baseTargets);
  targets.set(context, new Map([['host/a', 'host/a.d.deal'], ['host/b', 'host/b.d.deal']]));
  const imports = [['gfx', 'host/a'], ['other', 'host/b']];
  for (const text of ['gfx.Row', 'readonly (other.Row | null)[]']) {
    const result = checked(text, sources, targets, context);
    assert.deepEqual(result.diagnostics, []);
    assert.deepEqual(oracle(text, baseSources, file, imports), ['TYPE|' + spelling(result.type)]);
  }
  const hidden = checked('gfx.Hidden', sources, targets, context);
  assert.equal(hidden.type, null);
  assert.ok(hidden.diagnostics.some(d => d.facts.reason === 'module.export-missing'));
  assert.deepEqual(oracle('gfx.Hidden', baseSources, file, imports), ['REJECT|true']);
});

test('explicit selections override path coincidence and missing selections fail closed', () => {
  const targets = new Map(baseTargets);
  targets.set('app.deal', new Map([['host/a', 'host/b.d.deal'], ['host/b', 'host/a.d.deal']]));
  const selected = checked('a.Row', baseSources, targets);
  assert.deepEqual(selected.diagnostics, []);
  // JVM resolves the ordinary b edge to the same defining provider chosen here.
  assert.deepEqual(oracle('b.Row'), ['TYPE|' + spelling(selected.type)]);
  targets.get('app.deal').delete('host/a');
  const missingEdge = checked('a.Row', baseSources, targets);
  assert.equal(missingEdge.type, null);
  assert.equal(missingEdge.diagnostics[0].code, 'E2003');
  targets.get('app.deal').set('host/a', 'absent.d.deal');
  const missingProvider = checked('a.Row', baseSources, targets);
  assert.equal(missingProvider.type, null);
  assert.equal(missingProvider.diagnostics[0].code, 'E2003');
  const absent = new Map(baseSources); absent.delete('host/a.d.deal');
  assert.ok(oracle('a.Row', absent).some(line => line.startsWith('D|E2003|')));
  assert.equal(checked('a.Row', absent).type, null);
});

test('invalid type, missing export and unknown alias refuse with checker diagnostics', () => {
  for (const [text, code] of [
    ['a.Hidden', 'E2004'], ['a.Missing', 'E2004'], ['missing.Row', 'E3004'], ['Missing', 'E3004'],
    ['number | string', 'E1030'], ['readonly number', 'E1031'], ['void[]', 'E3005'],
    ['never[]', 'E3005'], ['a.Row | null | null', 'E3005'],
    ['(x: number, x: string) => void', 'E2002'],
  ]) {
    const result = checked(text);
    assert.equal(result.type, null, text);
    assert.equal(result.diagnostics[0].code, code, text);
    assert.ok(oracle(text).some(line => line.startsWith('D|' + code + '|')), text);
    if (code === 'E2004') {
      assert.equal(result.diagnostics[0].facts.reason, 'module.export-missing');
      assert.ok(result.diagnostics[0].notes.length > 0);
    }
  }
  // Data-position restrictions are explicit; JVM FragmentKind.TYPE is a result
  // annotation, so plain void/never require a native data-context control.
  for (const text of ['void', 'never', 'number; export class Injected {}']) {
    const result = checked(text);
    assert.equal(result.type, null, text);
    assert.ok(result.diagnostics.some(d => d.severity === 'error'), text);
  }
});

test('invalid source closure, missing context and result lifetime do not publish guessed types', () => {
  const invalid = new Map(baseSources);
  invalid.set('host/a.d.deal', 'export class Row { value: Missing; }');
  assert.equal(checked('number', invalid).type, null);
  assert.throws(() => checked('number', baseSources, baseTargets, 'absent.deal'), /Missing supplied implementation context/);
  assert.throws(() => checked('number', baseSources, baseTargets, 'host/a.d.deal'), /Missing supplied implementation context/);
  const first = checked('readonly ((value: a.Row) => b.Row)[]');
  const pristine = spelling(first.type);
  first.type.element.paramTypes.pop();
  assert.equal(first.type.element.paramTypes.length, 0);
  assert.equal(spelling(checked('readonly ((value: a.Row) => b.Row)[]').type), pristine);
});
