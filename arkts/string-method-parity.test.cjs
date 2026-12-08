const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
require('./host-loader.cjs');
const { compileProjectJson, inspectProjectJson } = require('./src/project/compile.ets');
const { lowerModule } = require('./src/semantic/lowerer.ets');
const { CheckedModuleInput, CheckedModuleKind } = require('./src/semantic/checked-input.ets');
const { ModuleId } = require('./src/semantic/ir/ids.ets');
const { SemanticIdAllocator } = require('./src/semantic/ir/id-allocator.ets');
const { SemanticProfile } = require('./src/semantic/ir/module-tail.ets');
const { ContractSnapshotCanonicalizer } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { NameResolver } = require('./src/checker/name-resolver.ets');
const { TypeChecker } = require('./src/checker/type-checker.ets');
const { IntrinsicOperation } = require('./src/checker/intrinsic-operation.ets');
const { CallExpr, MemberAccessExpr } = require('./src/ast/nodes.ets');

const root = path.resolve(__dirname, '..');
const classes = frozenJvmClasses();
const methods = ['startsWith', 'endsWith', 'includes'];
function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000,
  });
  if (result.error) throw result.error;
  return result;
}
function artifacts(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true })
    .filter(file => fs.statSync(path.join(directory, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(directory, file))]));
}
function parity(source, status, stdout) {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-string-method-parity-'));
  try {
    const entry = path.join(work, 'src/main.deal');
    const output = path.join(work, 'out');
    const diagnostics = path.join(work, 'diagnostics.json');
    fs.mkdirSync(path.dirname(entry), { recursive: true });
    fs.writeFileSync(entry, source);
    fs.writeFileSync(path.join(work, 'deal.json'), JSON.stringify({
      languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
    }));
    const args = ['compile', entry, '--backend', 'js', '--output', output,
      '--diagnostics-json', diagnostics];
    let expected;
    for (const [command, prefix] of [['java', ['-cp', classes, 'deal.Main']],
      [process.execPath, [path.join(__dirname, 'host-run.cjs')]]]) {
      const compile = invoke(command, [...prefix, ...args]);
      const files = artifacts(output);
      assert.equal(compile.status, status, compile.stderr);
      const result = { status: compile.status, diagnostics: fs.readFileSync(diagnostics), files };
      if (status === 0) {
        assert.ok(files['main.js']);
        assert.ok(files['main.deal.map.json']);
        const run = invoke(process.execPath, [path.join(output, 'main.js')]);
        result.runtime = [run.status, run.signal, run.stdout, run.stderr];
        assert.equal(run.status, 0, run.stderr);
        if (stdout !== undefined) assert.equal(run.stdout, stdout);
      } else {
        assert.deepEqual(files, {});
      }
      if (expected === undefined) expected = result;
      else assert.deepEqual(result, expected, 'raw diagnostics, artifacts/maps and runtime');
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });
    }
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

for (const method of methods) {
  test(`${method} defaults and numeric/UTF-16 boundaries match frozen JVM bytes and runtime`, () => {
    const search = method === 'endsWith' ? 'B' : 'A';
    const positions = ['-99', '-1.9', '-0.5', '0', '1.9', '2', '3', '4', '99',
      'Number("NaN")', 'Number("Infinity")', 'Number("-Infinity")'];
    let body = '';
    for (const position of positions) {
      body += `if ("A😀B".${method}("${search}", ${position})) {console.log("hit");}`
        + 'else {console.log("miss");}\n';
      body += `if ("A😀B".${method}("", ${position})) {console.log("empty");}\n`;
    }
    body += `if ("A😀B".${method}("${search}")) {console.log("default");}\n`;
    body += `if ("".${method}("")) {console.log("empty-default");}\n`;
    body += `if ("A😀B".${method}("😀", ${method === 'endsWith' ? 3 : 1})) {console.log("utf16");}\n`;
    // Parsed strings retain isolated surrogate units without embedding invalid
    // Unicode scalars in the source/IR carrier.
    body += String.raw`const high: string = JSON.parse("\"\\ud83d\"");` + '\n';
    body += `if ("A😀B".${method}(high, ${method === 'endsWith' ? 2 : 1})) {console.log("surrogate");}\n`;
    parity('export function main(): void {\n' + body + '}', 0);
  });

  test(`${method} receiver and arguments evaluate once in source order`, () => {
    const source = `
function receiver(): string {console.log("receiver"); return "abc";}
function search(): string {console.log("search"); return "b";}
function position(): number {console.log("position"); return ${method === 'endsWith' ? 2 : 1};}
export function main(): void {
  if ((receiver().${method})(search(), position())) {console.log("yes");}
}`;
    parity(source, 0, 'receiver\nsearch\nposition\nyes\n');
  });

  for (const [name, expression] of [
    ['zero arity', `"abc".${method}()`],
    ['excess arity', `"abc".${method}("a", 0, 1)`],
    ['wrong search', `"abc".${method}(1)`],
    ['wrong position', `"abc".${method}("a", "0")`],
    ['parenthesized wrong position', `("abc".${method})("a", "0")`],
    ['unknown argument', `"abc".${method}(value)`],
    ['wrong result', `"abc".${method}("a") + 1`],
    ['direct only', `"abc".${method}`],
    ['unknown receiver', `value.${method}("a")`],
    ['nullable receiver', `maybe.${method}("a")`],
  ]) {
    test(`${method} ${name} retains frozen diagnostics`, () => {
      parity('function f(value: unknown, maybe: string | null): void {let result = '
        + expression + ';} export function main(): void {}', 1);
    });
  }
}

test('narrowed receivers and contextual JSON arguments use declared string/number contracts', () => {
  parity(`function f(value: unknown): void {
    if (typeof value === "string") {
      if (value.startsWith(JSON.parse("\\\"a\\\""), JSON.parse("0"))) {console.log("context");}
      if (value.endsWith("c") && value.includes("b")) {console.log("narrowed");}
    }
  } export function main(): void {f("abc");}`, 0, 'context\nnarrowed\n');
});

test('receiver argument evaluation precedes a later argument failure', () => {
  parity(`function receiver(): string {console.log("receiver"); return "abc";}
    function search(): string {console.log("search"); return "a";}
    function fail(): number {console.log("position"); throw {name: "STOP", message: "stop"};}
    export function main(): void {
      try {receiver().startsWith(search(), fail());}
      catch (error) {console.log("caught");}
    }`, 0, 'receiver\nsearch\nposition\ncaught\n');
});

test('unsupported JavaScript string member and namespace forms remain rejected', () => {
  parity('export function main(): void {"abc".padStart(4, " ");}', 1);
  parity('export function main(): void {String.startsWith("abc", "a");}', 1);
});

test('checking publishes exact operation identities before lowering', () => {
  const source = 'function f(s: string): void {s.startsWith("a");s.endsWith("b", 2);s.includes("c");'
    + 's.startsWith("a", 0);s.endsWith("b");s.includes("c", 1);}';
  const lexed = new Lexer(source, 'main').tokenize();
  const parsed = new Parser(lexed.tokens, 'main', lexed.directiveEvents).parse();
  const resolver = new NameResolver('main', null);
  const symbols = resolver.resolve(parsed.program);
  const checked = TypeChecker.check('main', symbols, resolver, parsed.program);
  assert.deepEqual(checked.diagnostics, []);
  assert.deepEqual([...checked.selections.intrinsics.values()], [
    IntrinsicOperation.STRING_STARTS_WITH, IntrinsicOperation.STRING_ENDS_WITH,
    IntrinsicOperation.STRING_INCLUDES, IntrinsicOperation.STRING_STARTS_WITH,
    IntrinsicOperation.STRING_ENDS_WITH, IntrinsicOperation.STRING_INCLUDES,
  ]);
  for (const [call] of checked.selections.intrinsics) {
    assert.ok(call instanceof CallExpr);
    assert.ok(call.callee instanceof MemberAccessExpr);
    // Lowering must consume the selection, not resolve the member spelling again.
    call.callee.field = 'not-an-operation';
  }
  const module = new ModuleId('main');
  const lowered = lowerModule(new CheckedModuleInput(module, 'main.deal', parsed.program,
    checked, [], [], CheckedModuleKind.IMPLEMENTATION), SemanticProfile.DEAL_V1_6_BINARY64,
    '', '', new SemanticIdAllocator([module]));
  assert.deepEqual(lowered.diagnostics, []);
  const operations = lowered.unit.ops.filter(op => op.kind.name === 'STDLIB_CALL');
  assert.deepEqual(operations.map(op => op.payload.function.name), [
    'STRING_STARTS_WITH', 'STRING_ENDS_WITH_POSITION', 'STRING_CONTAINS',
    'STRING_STARTS_WITH_POSITION', 'STRING_ENDS_WITH', 'STRING_INCLUDES_POSITION',
  ]);
  for (const op of operations) {
    const positioned = op.payload.function.name.endsWith('_POSITION');
    assert.deepEqual(op.operandTypes.map(type => type.canonicalSpecText()),
      positioned ? ['string', 'string', 'number'] : ['string', 'string']);
    assert.equal(op.resultType.canonicalSpecText(), 'boolean');
    assert.equal(op.failurePolicy.name, 'NO_DEAL_FAILURE');
    const canonical = JSON.parse(ContractSnapshotCanonicalizer.serialize(op.contract));
    assert.equal(canonical.payload.function, op.payload.function.name);
    assert.equal(canonical.payload.effectCapability, 'STDLIB_SEMANTICS');
    const boundaries = lowered.unit.ops.filter(child => child.kind.name === 'BOUNDARY'
      && child.origin.parentOpId === op.opId);
    assert.equal(boundaries.filter(child => child.payload.kind.name === 'STDLIB_PARAMETER').length,
      op.operands.length);
    assert.equal(boundaries.filter(child => child.payload.kind.name === 'STDLIB_RETURN').length, 1);
  }
});

test('inspection remains diagnostic-only for the admitted predicates', () => {
  const descriptor = JSON.stringify({ languageVersion: '1.6', moduleRootText: 'src',
    outputRoot: 'out', modules: { main: 'export function main(): void {"abc".startsWith("a");}' },
    sourceFiles: { main: '/app/src/main.deal' }, externals: {} });
  const result = JSON.parse(compileProjectJson(descriptor));
  assert.equal(result.internalError, null);
  assert.deepEqual(result.diagnostics.diagnostics, []);
  assert.ok(result.modules[0].js.includes('.startsWith('));
  const inspected = JSON.parse(inspectProjectJson(descriptor));
  assert.deepEqual(inspected.diagnostics, result.diagnostics);
  assert.equal(inspected.modules, null);
  assert.equal(inspected.internalError, null);
});
