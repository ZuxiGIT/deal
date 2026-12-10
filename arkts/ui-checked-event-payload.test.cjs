const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { execFileSync } = require('node:child_process');
require('./host-loader.cjs');
const { checkUiEventPayload } = require('./src/dealui/checked-event-payload.ets');
const { UiDiagnostic } = require('./src/dealui/diagnostic.ets');
const { TypeChecker } = require('./src/checker/type-checker.ets');
const { TypeArray, TypeClass, TypeNullable, Types } = require('./src/types/types.ets');

const core = process.env.DEAL_UI_CHECKED_CORE_CLASSES;
const ui = process.env.DEAL_UI_CHECKED_UI_CLASSES;
assert.ok(core && ui, 'Set DEAL_UI_CHECKED_{CORE_CLASSES,UI_CLASSES} to actual JVM oracle classes');
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'event-payload-'));
process.once('exit', () => fs.rmSync(work, { recursive: true, force: true }));
const classes = path.join(work, 'classes');
const empty = path.join(work, 'empty');
fs.mkdirSync(classes); fs.mkdirSync(empty);
const classpath = [classes, core, ui].join(path.delimiter);
execFileSync('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', classpath,
  '-d', classes, ...['UiCheckedAnnotationOracle', 'UiEventPayloadOracle']
    .map(name => path.join(__dirname, `test-tools/${name}.java`))], { timeout: 30000 });

const pointer = 'export class Pointer { phase: string; id: number; x: number; y: number; }\n'
  + 'export class Sample { label?: string; }\nclass Private {}\n';
const packImports = new Map([['graphics', 'embedding/graphics'], ['same', 'embedding/graphics'],
  ['other', 'other/graphics']]);
const declarations = new Map([['embedding/graphics.d.deal', pointer], ['other/graphics.d.deal', pointer]]);
const app = 'export class State {}\nexport class Observe { value: unknown; }\n'
  + '// @ui-update\nexport function observe(state: State, action: Observe): State { return state; }\n';

function fixture(t) {
  const root = fs.mkdtempSync(path.join(work, 'case-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const pack = path.join(root, 'controls.dealui-pack');
  const module = pack + '.ui-annotation.deal';
  const imports = [...packImports].map(([alias, specifier]) => `import * as ${alias} from "${specifier}";\n`).join('');
  const sources = new Map([...declarations, [module, imports]]);
  const targets = new Map([...declarations.keys()].map(id => [id, new Map()]));
  targets.set(module, new Map([...packImports.values()].map(specifier => [specifier, specifier + '.d.deal'])));
  for (const [id, text] of declarations) {
    const file = path.join(root, id);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, text);
  }
  fs.writeFileSync(path.join(root, 'app.deal'), app);
  return { root, pack, module, imports, sources, targets };
}

function jvm(name, args) {
  return execFileSync('java', ['-cp', classpath, `deal.ui.${name}`, ...args],
    { encoding: 'utf8', timeout: 30000 }).trimEnd();
}

function jvmAnnotation(ctx, annotation, imported = packImports, supplied = declarations) {
  const file = path.join(ctx.root, 'annotation.txt');
  fs.writeFileSync(file, annotation);
  return jvm('UiCheckedAnnotationOracle', [ctx.pack, file, String(imported.size), ...[...imported].flat(),
    ...[...supplied.keys()].flatMap(id => [id, path.join(ctx.root, id)])]);
}

function jvmIngress(ctx, annotation) {
  const value = annotation === null ? 'null' : 'payload';
  fs.writeFileSync(path.join(ctx.root, 'controls.dealui'), 'import * as app from "./app"; import * as ui from "./controls";\n'
    + '// @ui-root\nexport view Root(state: app.State): View { ui.Control(onValue: action app.Observe { value: '
    + value + ' }) }\n');
  fs.writeFileSync(ctx.pack, ctx.imports + 'export class Props { onValue: Action; }\n'
    + 'export component Control(props: Props): View { event onValue'
    + (annotation === null ? '' : `(payload: ${annotation})`) + '; }\n');
  return jvm('UiEventPayloadOracle', [ctx.root, ...[...declarations.keys()].flatMap(id =>
    [id.slice(0, -7), path.join(ctx.root, id)])]);
}

function checked(ctx, annotation) {
  const unitsBefore = [...ctx.sources];
  const edgesBefore = [...ctx.targets].map(([file, edges]) => [file, [...edges]]);
  try {
    return checkUiEventPayload(ctx.pack, annotation, ctx.module, ctx.sources, ctx.targets);
  } finally {
    assert.deepEqual([...ctx.sources], unitsBefore);
    assert.deepEqual([...ctx.targets].map(([file, edges]) => [file, [...edges]]), edgesBefore);
  }
}

function spelling(t) {
  if (t instanceof TypeArray) return `array(${spelling(t.element)},${t.readonly})`;
  if (t instanceof TypeNullable) return `nullish(${spelling(t.inner)},${t.admitsNull},${t.admitsUndefined})`;
  if (t instanceof TypeClass) {
    const p = t.identity.moduleIdentity.projectIdentity;
    return `class(${t.name},${t.providerModule},${t.identity.className},${p.configuredRootText},`
      + `${p.normalizedRootPath},[${p.relativeModuleComponents.join(', ')}])`;
  }
  return TypeChecker.typeName(t);
}

function agrees(ctx, annotation, kind) {
  const result = checked(ctx, annotation);
  assert.deepEqual(result.diagnostics, [], annotation);
  const payload = result.payload;
  assert.equal(payload.kind, kind, annotation);
  assert.equal(jvmIngress(ctx, annotation), `KIND|${kind}|${kind === 'json'}`, annotation);
  if (annotation === null) assert.equal(payload.type, null);
  else assert.equal(`TYPE|${spelling(payload.type)}`, jvmAnnotation(ctx, annotation), annotation);
  return payload.type;
}

test('no payload and exact scalar ingress agree with JVM exports', t => {
  const ctx = fixture(t);
  agrees(ctx, null, 'none');
  for (const kind of ['number', 'boolean', 'string']) agrees(ctx, kind, kind);
});

test('JSON ingress retains nested array qualifiers and exact non-scalar types', t => {
  const ctx = fixture(t);
  const type = agrees(ctx, 'readonly ((readonly (number | null)[])[] | null)[] | null', 'json');
  assert.equal(spelling(type), 'nullish(array(nullish(array(array(nullish(number,true,false),true),false),true,false),true),true,false)');
  for (const text of ['boolean | null', 'null', 'Record<string, string>', 'unknown | undefined',
    'readonly (unknown | undefined)[]', 'graphics.Sample']) agrees(ctx, text, 'json');
});

test('nominal event types follow selected defining providers, not pack aliases or class names', t => {
  const ctx = fixture(t);
  const pointer = agrees(ctx, 'graphics.Pointer', 'json');
  const same = agrees(ctx, 'same.Pointer', 'json');
  const other = agrees(ctx, 'other.Pointer', 'json');
  assert.equal(pointer.providerModule, 'embedding/graphics.d.deal');
  assert.equal(other.providerModule, 'other/graphics.d.deal');
  assert.equal(pointer.name, other.name);
  assert.ok(Types.equals(pointer, same));
  assert.ok(!Types.equals(pointer, other));
  ctx.targets.get(ctx.module).set('embedding/graphics', 'other/graphics.d.deal');
  const redirected = checked(ctx, 'graphics.Pointer');
  assert.deepEqual(redirected.diagnostics, []);
  assert.ok(Types.equals(redirected.payload.type, other));
  assert.equal(`TYPE|${spelling(redirected.payload.type)}`, jvmAnnotation(ctx, 'other.Pointer'));
});

test('undefined ingress fails like JVM for the root and every array layer', t => {
  const ctx = fixture(t);
  for (const text of ['undefined', 'number | undefined', 'undefined | null', 'undefined[]',
    '(number | undefined)[][]', 'readonly ((number[] | undefined)[])[]']) {
    const expected = 'JSON event ingress cannot represent undefined';
    assert.equal(jvmIngress(ctx, text), `D|UI2053|${expected}`, text);
    assert.throws(() => checked(ctx, text), error => error instanceof UiDiagnostic
      && error.code === 'UI2053' && error.message === expected && error.file === ctx.pack, text);
  }
});

test('invalid annotations and missing selected declarations do not publish payload facts', t => {
  const ctx = fixture(t);
  for (const [annotation, code] of [['number | string', 'E1030'], ['graphics.Private', 'E2004']]) {
    const result = checked(ctx, annotation);
    assert.equal(result.payload, null, annotation);
    assert.equal(result.diagnostics[0].code, code, annotation);
  }
  assert.equal(jvmAnnotation(ctx, 'graphics.Private'), 'REJECT|true');
  const edges = ctx.targets.get(ctx.module);
  edges.delete('embedding/graphics');
  const missingEdge = checked(ctx, 'graphics.Pointer');
  assert.equal(missingEdge.payload, null);
  assert.equal(missingEdge.diagnostics[0].code, 'E2003');
  edges.set('embedding/graphics', 'missing.d.deal');
  const missingProvider = checked(ctx, 'graphics.Pointer');
  assert.equal(missingProvider.payload, null);
  assert.equal(missingProvider.diagnostics[0].code, 'E2003');
  // The JVM resolves the ordinary path itself. Give it no provider bytes and
  // verify that its real import-only checked annotation also refuses the type.
  const absent = new Map(declarations);
  absent.delete('embedding/graphics.d.deal');
  assert.match(jvmAnnotation(ctx, 'graphics.Pointer', packImports, absent), /^REJECT\|/);
  const noContext = { ...ctx, module: 'absent.deal' };
  assert.throws(() => checked(noContext, 'number'), /Missing supplied implementation context/);
});
