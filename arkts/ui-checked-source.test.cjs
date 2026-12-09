const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { execFileSync } = require('node:child_process');
require('./host-loader.cjs');
const { UiCheckedSource } = require('./src/dealui/checked-source.ets');
const { TypeClass, TypeFunc, TypeNullable, TypeArray, Types } = require('./src/types/types.ets');
const { TypeChecker } = require('./src/checker/type-checker.ets');

const run = fs.mkdtempSync(path.join(process.env.DEAL_UI_CHECKED_EVIDENCE || '/tmp/opencode', 'facts-'));
const classes = path.join(run, 'classes');
const empty = path.join(run, 'empty');
fs.mkdirSync(classes); fs.mkdirSync(empty);
const oracle = [process.env.DEAL_UI_CHECKED_CORE_CLASSES, process.env.DEAL_UI_CHECKED_UI_CLASSES];
assert.ok(oracle.every(Boolean), 'expected frozen current JVM core and UI classes');
execFileSync('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty,
  '-cp', oracle.join(path.delimiter), '-d', classes, path.join(__dirname, 'test-tools/UiCheckedSourceOracle.java')]);
if (!process.env.DEAL_UI_CHECKED_EVIDENCE) process.once('exit', () => fs.rmSync(run, { recursive: true, force: true }));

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

function check(name, input, edgeEntries = []) {
  const dir = path.join(run, name); fs.mkdirSync(dir);
  const sources = new Map(Object.entries(input));
  const targets = new Map([...sources.keys()].map(file => [file, new Map()]));
  for (const [from, raw, target] of edgeEntries) targets.get(from).set(raw, target);
  const args = [];
  for (const [key, text] of sources) {
    const frozen = path.join(dir, key); fs.mkdirSync(path.dirname(frozen), { recursive: true });
    fs.writeFileSync(frozen, text);
    args.push(key, frozen);
    // Same length-preserving UI source adapter as JVM; part of caller setup.
    sources.set(key, text.replace(/^(\s*)\/\/ @(ui-(?:update|effect|effect-policy|effect-failure))(\s*)$/gm, '$1//  $2$3'));
  }
  const jvm = execFileSync('java', ['-cp', [classes, ...oracle].join(path.delimiter),
    'deal.ui.UiCheckedSourceOracle', ...args], { encoding: 'utf8' });
  fs.writeFileSync(path.join(dir, 'jvm.txt'), jvm);
  const expected = new Map();
  let block;
  for (const line of jvm.trimEnd().split('\n')) {
    if (line.startsWith('F|')) block.push(line);
    else if (line.startsWith('H|')) expected.set(line.split('|').slice(0, 3).join('|'), [line]);
    else if (line.startsWith('C|')) { block = [line]; expected.set(line.split('|').slice(0, 2).join('|'), block); }
  }
  const result = UiCheckedSource.check(sources, targets);
  return { ...result, dir, expected, sources, targets, jvm: jvm.trimEnd().split('\n') };
}

function compareClosure(result, handlers) {
  const { context, expected, dir } = result;
  assert.deepEqual(result.diagnostics, []);
  assert.ok(context);
  const seen = new Set();
  const actual = [];
  const signatures = new Map();
  const visit = t => {
    if (t instanceof TypeNullable) visit(t.inner);
    else if (t instanceof TypeArray) visit(t.element);
    else if (t instanceof TypeFunc) { t.paramTypes.forEach(visit); visit(t.returnType); }
    else if (t instanceof TypeClass) {
      const key = 'C|' + spelling(t);
      if (seen.has(key)) return;
      seen.add(key);
      const decl = context.declaration(t);
      assert.ok(decl, key);
      assert.ok(Types.equals(t, decl.type));
      const block = [key + '|' + decl.exported];
      for (const field of decl.fields) {
        const r = field.span.range();
        block.push(`F|${field.name}|${field.optional}|${field.readonly}|${spelling(field.type)}|${r.file}|${r.startScalarOffset}:${r.endScalarOffset}`);
      }
      assert.deepEqual(block, expected.get(key));
      actual.push(...block);
      decl.fields.forEach(f => visit(f.type));
    }
  };
  for (const [module, name] of handlers) {
    const sig = context.handlerSignature(module, name);
    assert.ok(sig instanceof TypeFunc, name);
    signatures.set(name, sig);
    const key = `H|${module}|${name}`;
    const line = key + '|' + spelling(sig);
    assert.deepEqual([line], expected.get(key));
    actual.push(line);
    visit(sig);
  }
  fs.writeFileSync(path.join(dir, 'arkts.txt'), actual.join('\n') + '\n');
  return signatures;
}

const read = file => fs.readFileSync(file, 'utf8');
const root = process.env.DEAL_UI_CHECKED_FRAMEWORK;
const evidence = process.env.DEAL_UI_CHECK_ACTION_FIXTURES;
assert.ok(root && evidence && process.env.DEAL_UI_CHECKED_GRAPHICS, 'expected real framework, action fixtures and graphics paths');
const framework = {
  'ui/values.deal': read(path.join(root, 'ui/values.deal')),
  'host/storage.d.deal': read(path.join(root, 'ui/host/storage.d.deal')),
  'embedding/graphics.d.deal': read(process.env.DEAL_UI_CHECKED_GRAPHICS)
};
for (const name of ['number', 'completion', 'imported']) test('frozen real closure: ' + name, () => {
  const source = read(path.join(evidence, name, 'app.deal'));
  const result = check(name, { 'app.deal': source, ...framework }, name === 'imported'
    ? [['app.deal', 'embedding/graphics', 'embedding/graphics.d.deal']] : []);
  const handlers = name === 'number' ? ['change'] : ['change', 'complete', 'applyCompletion'];
  const signatures = compareClosure(result, handlers.map(h => ['app.deal', h]));
  if (name !== 'number') {
    assert.equal(signatures.get('complete').isAsync, true);
    assert.ok(Types.equals(signatures.get('complete').returnType, signatures.get('applyCompletion').paramTypes[1]));
  }
});

const contrast = {
  'app.deal': `import * as host from 'cap/motion';
import * as local from './moving';
class State { tick: number; }
export class Move { a: host.Pointer; b: local.Pointer; }
function helper(state: State): State { return state; }
export function move(state: State, action: Move): State { return {tick: action.a.detail.id + action.b.id}; }
`,
  'cap/motion.d.deal': `class Detail { id: number; }
export class Pointer { readonly detail: Detail; point?: string; inner: (string | null)[]; outer: readonly string[] | null; mixed: readonly ((string | undefined)[] | null)[] | undefined; none: null; absent: undefined; both: null | undefined; recurse?: Pointer; }
`,
  'moving/index.deal': 'export class Pointer { id: number; }\n'
};
const contrastEdges = [['app.deal', 'cap/motion', 'cap/motion.d.deal'], ['app.deal', './moving', 'moving/index.deal']];
test('provider, field and layer contrasts, with private forward declarations', () => {
  const result = check('contrast', contrast, contrastEdges);
  const context = result.context;
  const sig = compareClosure(result, [['app.deal', 'move']]).get('move');
  const action = context.declaration(sig.paramTypes[1]);
  const [a, b] = action.fields;
  assert.equal(a.type.name, b.type.name);
  assert.ok(!Types.equals(a.type, b.type));
  assert.ok(!a.type.identity.equals(b.type.identity));
  assert.deepEqual(context.declaration(a.type).fields.map(f => f.name),
    ['detail', 'point', 'inner', 'outer', 'mixed', 'none', 'absent', 'both', 'recurse']);
  assert.equal(context.handlerSignature('app.deal', 'helper'), null);
  assert.equal(context.handlerSignature('app.deal', 'missing'), null);
  const forged = new TypeClass(a.type.name, b.type.identity, a.type.providerModule);
  assert.equal(context.declaration(forged), null);
});

test('facts do not borrow mutable closure input or published type arrays', () => {
  const result = check('lifetime', contrast, contrastEdges);
  const context = result.context;
  assert.ok(context);
  const sig = context.handlerSignature('app.deal', 'move');
  const before = spelling(sig);
  result.sources.clear(); result.targets.get('app.deal').clear();
  sig.paramTypes[1].identity.moduleIdentity.projectIdentity.relativeModuleComponents.push('unowned');
  sig.paramTypes.length = 0;
  assert.equal(spelling(context.handlerSignature('app.deal', 'move')), before);
});

function reject(name, source, edges, code, file) {
  const r = check(name, source, edges);
  assert.equal(r.context, null);
  const diagnostic = r.diagnostics[0];
  assert.equal(diagnostic.code, code);
  assert.equal(diagnostic.range.file, file);
  const lines = r.diagnostics.map(d => `D|${d.code}|${d.message}|${d.range.file}|${d.range.startLine}:${d.range.startColumn}|${d.range.startScalarOffset}:${d.range.endScalarOffset}`);
  fs.writeFileSync(path.join(r.dir, 'arkts.txt'), lines.join('\n') + '\n');
  assert.ok(r.jvm.includes(lines[0]), `${lines[0]} not in ${r.jvm.join('\n')}`);
  return diagnostic;
}

test('missing declaration closure yields checker import diagnostic, no facts', () => {
  reject('missing', { 'app.deal': read(path.join(evidence, 'imported/app.deal')) },
    [['app.deal', 'embedding/graphics', 'embedding/graphics.d.deal']], 'E2003', 'app.deal');
});
test('unknown unused field is diagnosed at defining declaration', () => {
  reject('unknown-field', { 'app.deal': 'export class State { tick: number; }\n',
    'cap/noop.d.deal': 'export class Packet { unused?: AbsentType; }\n' }, [], 'E3004', 'cap/noop.d.deal');
});
test('declaration syntax does not silently admit an executable body', () => {
  reject('executable-declaration', { 'cap/invalid.d.deal': 'export function read(): number { return 7; }\n' }, [], 'E7001', 'cap/invalid.d.deal');
});
test('duplicate fields do not produce an ambiguous declaration', () => {
  const d = reject('duplicate', { 'app.deal': 'export class State { tick: number; tick?: number; }\n' }, [], 'E2002', 'app.deal');
  assert.equal(d.facts.reason, 'declaration.duplicate-field');
  assert.equal(d.notes[0].range.startColumn, 22);
});
const callbackAnnotations = [
  ['field', `export class State { f: (x: number, x: number) => number; }
export function update(state: State): State { return state; }`],
  ['param', 'export function update(f: (x: number, x: number) => number): number { return f(1,2); }']
];
for (const [position, source] of callbackAnnotations) {
  test(`duplicate callback parameters in ${position} annotation reject checked facts`, () => {
    const result = check('duplicate-callback-' + position, { 'app.deal': source });
    const lines = result.diagnostics.map(d => `D|${d.code}|${d.message}|${d.range.file}|${d.range.startLine}:${d.range.startColumn}|${d.range.startScalarOffset}:${d.range.endScalarOffset}`);
    fs.writeFileSync(path.join(result.dir, 'arkts.txt'), JSON.stringify({ contextPresent: result.context !== null, diagnostics: lines }) + '\n');
    assert.deepEqual(result.jvm, [
      position === 'field' ? "D|E2002|Duplicate parameter 'x'|app.deal|1:37|36:45"
        : "D|E2002|Duplicate parameter 'x'|app.deal|1:39|38:47"
    ]);
    assert.equal(result.context === null, true, 'invalid callback signature must not publish a context');
    assert.deepEqual(lines, result.jvm);
    const diagnostic = result.diagnostics[0];
    assert.equal(diagnostic.facts.reason, 'declaration.duplicate-parameter');
    assert.equal(diagnostic.notes[0].message, 'Previous parameter declaration');
    assert.equal(diagnostic.notes[0].range.startScalarOffset, source.indexOf('x: number'));
  });
  test(`distinct callback parameters in ${position} annotation publish checked facts`, () => {
    const result = check('distinct-callback-' + position, {
      'app.deal': source.replace(', x: number', ', y: number')
    });
    const signature = compareClosure(result, [['app.deal', 'update']]).get('update');
    const callback = position === 'field'
      ? result.context.declaration(signature.paramTypes[0]).fields[0].type : signature.paramTypes[0];
    assert.equal(spelling(callback), 'fn(number,number)->number:false');
  });
}

test('wrong nominal in body cannot publish a checked signature', () => {
  reject('wrong-nominal', { ...contrast, 'app.deal': `import * as host from 'cap/motion';
import * as local from './moving';
export function move(state: host.Pointer, action: local.Pointer): host.Pointer { return action; }
` }, contrastEdges, 'E3019', 'app.deal');
});
test('cycles fail with core graph diagnostic and no facts', () => {
  const d = reject('cycle', { 'app.deal': `import * as b from './b';\nexport class State {}\n`,
    'b.d.deal': `import * as a from './app';\nexport class Input {}\n` },
  [['app.deal', './b', 'b.d.deal'], ['b.d.deal', './app', 'app.deal']], 'E2005', 'app.deal');
  assert.equal(d.facts.reason, 'module.import-cycle');
});
