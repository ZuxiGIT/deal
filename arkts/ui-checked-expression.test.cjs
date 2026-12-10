const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { execFileSync } = require('node:child_process');
require('./host-loader.cjs');
const { checkUiExpression } = require('./src/dealui/checked-expression.ets');
const { checkUiAnnotation } = require('./src/dealui/checked-annotation.ets');
const { TypeArray, TypeNullable, TypeClass, TypeFunc, TypeNumber, Types } = require('./src/types/types.ets');
const { TypeChecker } = require('./src/checker/type-checker.ets');

const core = process.env.DEAL_UI_CHECKED_CORE_CLASSES;
const ui = process.env.DEAL_UI_CHECKED_UI_CLASSES;
assert.ok(core && ui, 'Set DEAL_UI_CHECKED_{CORE_CLASSES,UI_CLASSES} to actual JVM oracle classes');
const work = fs.mkdtempSync(path.join(process.env.DEAL_UI_CHECKED_EXPRESSION_EVIDENCE || os.tmpdir(), 'expression-facts-'));
const classes = path.join(work, 'classes');
const empty = path.join(work, 'empty');
fs.mkdirSync(classes); fs.mkdirSync(empty);
const classpath = [classes, core, ui].join(path.delimiter);
execFileSync('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', classpath,
  '-d', classes, path.join(__dirname, 'test-tools/UiCheckedExpressionOracle.java')]);
if (!process.env.DEAL_UI_CHECKED_EXPRESSION_EVIDENCE) process.once('exit', () => fs.rmSync(work, { recursive: true, force: true }));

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

const moduleId = 'app.deal';
const sources = new Map([
  [moduleId, 'import * as a from "host/a"; import * as same from "host/a"; import * as b from "host/b";\n'
    + 'class Child { name: string; }\n'
    + 'export class State { count: number; title: string; items: readonly a.Row[];\n'
    + ' optional?: string; required: string | undefined; child: Child | null; maybeChild?: Child | null;\n'
    + ' textRecord: Record<string, string>; unknownRecord: Record<string, unknown>; error: Error;\n'
    + ' callback: (rows: readonly (a.Row | null)[]) => Promise<readonly (b.Row | undefined)[]>; }\n'
    + 'function uiExpressionFragment(): number { return 1; }'],
  ['host/a.d.deal', 'class Hidden {} export class Row { value: number; hidden: Hidden; }'],
  ['host/b.d.deal', 'export class Row { value: string; }'],
]);
const targets = new Map([
  [moduleId, new Map([['host/a', 'host/a.d.deal'], ['host/b', 'host/b.d.deal']])],
  ['host/a.d.deal', new Map()], ['host/b.d.deal', new Map()],
]);
const stateScope = [['state', 'State']];
function scope(annotations, units = sources, edges = targets, module = moduleId) {
  return new Map(annotations.map(([name, annotation]) => {
    const result = checkUiAnnotation('scope', annotation, module, units, edges);
    assert.deepEqual(result.diagnostics, [], annotation);
    assert.ok(result.type, annotation);
    return [name, result.type];
  }));
}
function checked(text, variables = scope(stateScope), units = sources, edges = targets, module = moduleId) {
  const before = JSON.stringify([...units]);
  const imports = JSON.stringify([...edges].map(([id, map]) => [id, [...map]]));
  const bindings = JSON.stringify([...variables]);
  const result = checkUiExpression('expression', text, module, units, edges, variables);
  assert.equal(JSON.stringify([...units]), before);
  assert.equal(JSON.stringify([...edges].map(([id, map]) => [id, [...map]])), imports);
  assert.equal(JSON.stringify([...variables]), bindings);
  return result;
}
let sequence = 0;
function oracle(text, annotations = stateScope, units = sources, module = moduleId) {
  const dir = path.join(work, String(sequence++)); fs.mkdirSync(dir);
  const fragment = path.join(dir, 'expression.txt'); fs.writeFileSync(fragment, text);
  const args = [module, fragment, String(annotations.length), ...annotations.flat()];
  let i = 0;
  for (const [id, source] of units) {
    const file = path.join(dir, `${i++}.deal`); fs.writeFileSync(file, source); args.push(id, file);
  }
  const output = execFileSync('java', ['-cp', classpath, 'deal.ui.UiCheckedExpressionOracle', ...args], { encoding: 'utf8' }).trimEnd();
  fs.writeFileSync(path.join(dir, 'jvm.txt'), output + '\n');
  return output.split('\n');
}
function agree(text, expected, annotations = stateScope, optional = null) {
  const result = checked(text, scope(annotations));
  assert.deepEqual(result.diagnostics, [], text);
  assert.ok(result.type, text);
  const actual = spelling(result.type);
  assert.deepEqual(oracle(text, annotations), [`TYPE|${actual}|${result.selectedFieldOptional}`], text);
  if (expected !== null) assert.equal(actual, expected, text);
  assert.equal(result.selectedFieldOptional, optional, text);
  return result.type;
}
function reject(text, code, annotations = stateScope) {
  const result = checked(text, scope(annotations));
  assert.equal(result.type, null, text);
  assert.equal(result.selectedFieldOptional, null);
  assert.equal(result.diagnostics[0].code, code, text);
  assert.ok(oracle(text, annotations).includes(`D|${code}|${result.diagnostics[0].facts.reason}`), text);
}

test('actual return operand types, primitive operators, checked fields and records', () => {
  for (const [text, expected, optional] of [
    ['((state.count + 1))', 'number', null], ['state.title + "!"', 'string', null],
    ['state.title.length', 'number', null], ['state.items.length', 'number', null],
    ['state.optional', 'nullish(string,false,true)', true],
    ['state.required', 'nullish(string,false,true)', false],
    ['state.textRecord.entry', 'nullish(string,false,true)', null],
    ['state.unknownRecord.entry', 'unknown', null], ['state.error.message', 'string', false],
    ['state.callback', null, false], ['state.items', null, false], ['state.maybeChild', null, true],
    ['null', 'null', null], ['undefined', 'undefined', null], ['!false', 'boolean', null],
  ]) agree(text, expected, stateScope, optional);
});

test('scope spelling and result preserve exact providers recursively', () => {
  const a = agree('row', null, [['row', 'a.Row']]);
  const same = agree('row', null, [['row', 'same.Row']]);
  const b = agree('row', null, [['row', 'b.Row']]);
  assert.ok(Types.equals(a, same));
  assert.ok(!Types.equals(a, b));
  assert.equal(a.providerModule, 'host/a.d.deal');
  assert.equal(b.providerModule, 'host/b.d.deal');
  agree('row.value', 'number', [['row', 'a.Row']], false);
  agree('row.value', 'string', [['row', 'b.Row']], false);
  agree('value', null, [['value', 'readonly ((value: a.Row | null) => Promise<readonly (b.Row | undefined)[]>)[]']]);
  agree('value', null, [['value', 'readonly ((readonly (number | null)[] | undefined)[])[] | null | undefined']]);
  agree('value', 'nullish(undefined,true,false)', [['value', 'null | undefined']]);
  agree('value.message', 'string', [['value', 'Error']], false);
  agree('value', 'number', [['value', 'number']]);
  agree('value', 'boolean', [['value', 'boolean']]);
  const swapped = new Map(targets);
  swapped.set(moduleId, new Map([['host/a', 'host/b.d.deal'], ['host/b', 'host/a.d.deal']]));
  const vars = scope([['row', 'a.Row']], sources, swapped);
  const selected = checked('row', vars, sources, swapped);
  assert.ok(Types.equals(selected.type, b));
  assert.deepEqual(oracle('row', [['row', 'b.Row']]), [`TYPE|${spelling(selected.type)}|null`]);
});

test('scope spelling skips a preceding binding while retaining exact nominal identity', () => {
  // The JVM fragment chooses the first checked namespace in declaration order.
  // Put the usable alias first there; the adapter independently sorts aliases
  // and must skip a, not select the unrelated b.Row with the same short name.
  const units = new Map(sources);
  units.set(moduleId, sources.get(moduleId).replace(
    'import * as a from "host/a"; import * as same from "host/a";',
    'import * as same from "host/a"; import * as a from "host/a";'));
  for (const [text, annotation, expected, optional] of [
    ['row.value + a', 'a.Row', 'number', null],
    ['row', 'readonly ((value: a.Row | null) => Promise<readonly (a.Row | undefined)[]>)[]', null, null],
  ]) {
    const bindings = [['row', annotation], ['a', 'number']];
    const vars = scope(bindings, units);
    const result = checked(text, vars, units);
    assert.deepEqual(result.diagnostics, [], text);
    assert.ok(result.type, text);
    const actual = spelling(result.type);
    assert.deepEqual(oracle(text, bindings, units), [`TYPE|${actual}|${optional}`], text);
    if (expected !== null) assert.equal(actual, expected, text);
    else assert.ok(Types.equals(result.type, vars.get('row')));
    const reversed = checked(text, new Map([...vars].reverse()), units);
    assert.deepEqual(reversed.diagnostics, [], text);
    assert.ok(Types.equals(result.type, reversed.type), text);
  }
  // Its own binding does not shadow the annotation of the current parameter.
  agree('a.value', 'number', [['a', 'a.Row']], false);
});

test('short-circuit flow is checked inside one expression; presence does not narrow', () => {
  agree('state.child !== null && state.child.name === "yes"', 'boolean');
  reject('state.maybeChild !== null && state.maybeChild.name === "yes"', 'E3003');
  agree('state.maybeChild !== null && state.maybeChild !== undefined && state.maybeChild.name === "yes"', 'boolean');
  agree('Object.hasOwn(state, "optional")', 'boolean');
  reject('Object.hasOwn(state, "optional") && state.optional.length > 0', 'E3003');
  reject('state.child.name', 'E3003');
  reject('state.missing', 'E4002');
  reject('1 + "1"', 'E3010');
  reject('1 && true', 'E3007');
  reject('1 === "1"', 'E3006');
  reject('missing', 'E2001');
});

test('standalone syntax has its own coordinates and rejects incomplete or multiple expressions', () => {
  for (const text of ['', '/* empty */', '1 +', '1; 2', '(1', 'state.', '1 2']) {
    const result = checked(text);
    assert.equal(result.type, null, text);
    assert.ok(result.diagnostics.some(d => d.severity === 'error'), text);
    assert.ok(result.diagnostics.every(d => d.range.file === 'expression'), text);
  }
  for (const text of ['\n  (state.count) // trailing', '/* leading */ ("😀") // trailing']) {
    const result = checked(text);
    assert.deepEqual(result.diagnostics, [], text);
    assert.ok(result.type, text);
  }
});

test('invalid contexts fail closed and results are independent of input lifetime', () => {
  for (const name of ['state.child', 'state row', '1', 'return', 'undefined']) {
    assert.throws(() => checked('1', new Map([[name, TypeNumber.INSTANCE]])), /Invalid expression scope binding/);
  }
  const vars = scope([['row', 'a.Row']]);
  const hidden = checked('row.hidden', vars).type;
  assert.ok(hidden instanceof TypeClass);
  assert.throws(() => checked('value', new Map([['value', hidden]])), /no accessible source spelling/);
  const bad = new Map(sources); bad.set('host/a.d.deal', 'export class Row { value: Missing; }');
  assert.equal(checked('1', new Map(), bad).type, null);
  assert.throws(() => checked('1', new Map(), sources, targets, 'absent.deal'), /Missing supplied implementation context/);
  assert.throws(() => checked('1', new Map(), sources, targets, 'host/a.d.deal'), /Missing supplied implementation context/);
  const callbacks = scope([['f', '(value: a.Row) => b.Row']]);
  const result = checked('f', callbacks);
  const pristine = spelling(result.type);
  result.type.paramTypes.pop();
  assert.equal(spelling(callbacks.get('f')), pristine);
  assert.equal(spelling(checked('f', callbacks).type), pristine);
  const row = checked('row', vars).type;
  row.identity.moduleIdentity.projectIdentity.relativeModuleComponents.pop();
  assert.ok(Types.equals(checked('row', vars).type, vars.get('row')));
  const lexical = checked('uiExpressionFragment_', new Map());
  assert.equal(lexical.type, null);
  assert.equal(lexical.diagnostics[0].code, 'E2001');
});
