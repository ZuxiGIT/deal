const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
require('./host-loader.cjs');
const ast = require('./src/ast/nodes.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { NameResolver } = require('./src/checker/name-resolver.ets');
const { TypeChecker } = require('./src/checker/type-checker.ets');
const { IntrinsicOperation } = require('./src/checker/intrinsic-operation.ets');
const { lowerModule } = require('./src/semantic/lowerer.ets');
const { CheckedModuleInput, CheckedModuleKind } = require('./src/semantic/checked-input.ets');
const { ModuleId } = require('./src/semantic/ir/ids.ets');
const { SemanticIdAllocator } = require('./src/semantic/ir/id-allocator.ets');
const { SemanticProfile } = require('./src/semantic/ir/module-tail.ets');
const { ContractSnapshotCanonicalizer } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { compileProjectJson, inspectProjectJson } = require('./src/project/compile.ets');
const { StdlibCallPayload } = require('./src/semantic/ir/kind-payload.ets');

const root = path.resolve(__dirname, '..');
const classes = frozenJvmClasses();
const main = body => `export function main(): void {\n${body}\n}`;

function invoke(command, args, options = {}) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000, ...options,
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

// The JVM compiler is the authority: both lanes must produce the same raw
// diagnostics JSON, JS/map artifacts and execution record. `expectedRuntime`
// pins verdicts (E8001 aborts compilation-free execution with status 1).
function parity(source, status, expectedRuntime = { status: 0 }) {
  const work = fs.mkdtempSync('/tmp/opencode/deal-number-to-fixed-');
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
      const actual = { status: compile.status, diagnostics: fs.readFileSync(diagnostics), files };
      if (status === 0) {
        assert.ok(files['main.js']);
        assert.ok(files['main.deal.map.json']);
        const run = invoke(process.execPath, [path.join(output, 'main.js')],
          expectedRuntime.env === undefined ? {} : { env: { ...process.env, ...expectedRuntime.env } });
        actual.runtime = { status: run.status, signal: run.signal, stdout: run.stdout, stderr: run.stderr };
        assert.equal(run.status, expectedRuntime.status, run.stderr);
        if (expectedRuntime.stdout !== undefined) assert.equal(run.stdout, expectedRuntime.stdout);
        if (expectedRuntime.stderr !== undefined) assert.match(run.stderr, expectedRuntime.stderr);
      } else {
        assert.deepEqual(files, {});
      }
      if (expected === undefined) expected = actual;
      else assert.deepEqual(actual, expected, 'raw diagnostics, JS/map/runtime artifacts and execution');
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });
    }
    return expected;
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

test('toFixed follows ECMAScript rounding, signed zero and non-finite spelling', () => {
  const numbers = ['1.25', '2.55', '2.5', '1.005', '0', '-0', '0.0001', '-0.001', '123456789.987654321',
    '1000000000000000128', '1e21', '1e20', '5e-324', '1/0', '-1/0', '0/0'];
  const precisions = [0, 1, 2, 5, 20, 100];
  let body = '';
  for (const number of numbers) {
    for (const precision of precisions) {
      body += `console.log((${number}).toFixed(${precision}));\n`;
    }
  }
  parity(main(body), 0);
});

test('toFixed admits the complete 0-100 integral digit range', () => {
  let body = '';
  for (let digits = 0; digits <= 100; digits++) {
    body += `console.log((1.5).toFixed(${digits}));\n`;
  }
  body += 'console.log((1.5).toFixed(0));\nconsole.log((1.5).toFixed(100));\n';
  parity(main(body), 0);
});

test('toFixed rejects out-of-range and non-integral digits with E8001', () => {
  const result = parity(main(`try {
  (1.25).toFixed(101);
} catch (e) {
  let error = e as Error;
  console.log(error.name);
  console.log(error.message);
}`), 0, { status: 0, stdout: 'E8001\nexpected integral digits in 0–100\n' });
  assert.equal(result.runtime.status, 0);
});

test('toFixed E8001 leaves the destination unchanged', () => {
  parity(`export function main(): void {
  let saved: string = "saved";
  try { saved = (1.25).toFixed(101); } catch (e) { console.log(saved); }
  console.log(saved);
}`, 0, { status: 0, stdout: 'saved\nsaved\n' });
});

test('toFixed E8001 runtime diagnostic facts match the JVM', () => {
  const result = parity(`export function main(): void {
  console.log((7).toFixed(101));
}`, 0, {
    status: 1,
    env: { DEAL_DIAGNOSTICS_JSON: '1' },
    stderr: /^DEAL_ERROR_CODE: E8001 expected integral digits in 0–100 at .*:2:15\nDEAL_RUNTIME_DIAGNOSTIC: .*"code":"E8001".*"numericOperand":"0x1\.94p6".*"numericParameter":"digits".*"numericConstraint":"integer-in-0-100".*\n?$/,
  });
  assert.equal(result.runtime.stdout, '');
});

test('toFixed E8001 aborts with the exact source location', () => {
  const aborted = parity(`export function main(): void {
  let saved: string = "saved";
  saved = (1.25).toFixed(101);
  console.log(saved);
}`, 0, { status: 1, stderr: /^DEAL_ERROR_CODE: E8001 expected integral digits in 0–100 at .*:3:11\n?$/ });
  assert.equal(aborted.runtime.stdout, '');
});

test('toFixed evaluates receiver then digits once in source order', () => {
  parity(`function receiver(): number { console.log("receiver"); return 1.25; }
function digits(): number { console.log("digits"); return 1; }
export function main(): void {
  console.log((receiver().toFixed)(digits()));
}`, 0, { status: 0, stdout: 'receiver\ndigits\n1.3\n' });
});

test('toFixed stops after a throwing receiver or digits argument', () => {
  parity(`function receiver(fail: boolean): number {
    console.log("receiver"); if (fail) throw {name: "stop", message: "receiver"}; return 1.25;
  }
  function digits(fail: boolean): number {
    console.log("digits"); if (fail) throw {name: "stop", message: "digits"}; return 1;
  }
  export function main(): void {
    try { receiver(true).toFixed(digits(false)); } catch (e) { console.log("caught"); }
    try { receiver(false).toFixed(digits(true)); } catch (e) { console.log("caught"); }
    console.log(receiver(false).toFixed(digits(false)));
  }`, 0, { status: 0, stdout: 'receiver\ncaught\nreceiver\ndigits\ncaught\nreceiver\ndigits\n1.3\n' });
});

for (const [name, expression] of [
  ['zero arity', '(1).toFixed()'],
  ['excess arity', '(1).toFixed(1, 2)'],
  ['wrong digits', '(1).toFixed(true)'],
  ['string receiver', '"1".toFixed(2)'],
  ['direct only', '(1).toFixed'],
  ['unknown receiver', 'value.toFixed(2)'],
  ['nullable receiver', 'maybe.toFixed(2)'],
]) {
  test(`toFixed ${name} retains frozen diagnostics`, () => {
    parity('function f(value: unknown, maybe: number | null): void {let result = '
      + expression + ';} export function main(): void {}', 1);
  });
}

test('checked selection and lowering publish NUMBER_TO_FIXED with typed boundaries', () => {
  const source = 'function f(n: number): void {let result: string = n.toFixed(2);}';
  const lexed = new Lexer(source, 'main.deal').tokenize();
  const parsed = new Parser(lexed.tokens, 'main.deal', lexed.directiveEvents).parse();
  const resolver = new NameResolver('main.deal', null, null, null);
  const table = resolver.resolve(parsed.program);
  const checked = TypeChecker.check('main.deal', table, resolver, parsed.program);
  assert.deepEqual([...lexed.diagnostics, ...parsed.diagnostics, ...checked.diagnostics], []);
  assert.deepEqual([...checked.selections.intrinsics.values()], [IntrinsicOperation.NUMBER_TO_FIXED]);
  for (const [call] of checked.selections.intrinsics) {
    assert.ok(call instanceof ast.CallExpr);
    assert.ok(call.callee instanceof ast.MemberAccessExpr);
    // Lowering must consume the selection, not resolve the member spelling again.
    call.callee.field = 'not-an-intrinsic';
  }
  const module = new ModuleId('main');
  const lowered = lowerModule(new CheckedModuleInput(module, 'main.deal', parsed.program,
    checked, [], [], CheckedModuleKind.IMPLEMENTATION), SemanticProfile.DEAL_V1_6_BINARY64,
  '', '', new SemanticIdAllocator([module]));
  assert.deepEqual(lowered.diagnostics, []);
  const operations = lowered.unit.ops.filter(op => op.payload instanceof StdlibCallPayload);
  assert.deepEqual(operations.map(op => op.payload.function.name), ['NUMBER_TO_FIXED']);
  const op = operations[0];
  assert.deepEqual(op.operandTypes.map(type => type.canonicalSpecText()),
    ['number', 'number']);
  assert.equal(op.resultType.canonicalSpecText(), 'string');
  assert.equal(op.failurePolicy.name, 'NUMBER_FIXED_DIGITS');
  const canonical = JSON.parse(ContractSnapshotCanonicalizer.serialize(op.contract));
  assert.equal(canonical.payload.function, 'NUMBER_TO_FIXED');
  assert.equal(canonical.payload.effectCapability, 'STDLIB_SEMANTICS');
  const cells = lowered.unit.ops.filter(child => child.origin.parentOpId === op.opId);
  const parameters = cells.filter(child => child.payload.kind?.name === 'STDLIB_PARAMETER');
  const returns = cells.filter(child => child.payload.kind?.name === 'STDLIB_RETURN');
  assert.deepEqual(parameters.map(child => child.payload.input), op.payload.args);
  assert.deepEqual(parameters.map(child => child.payload.descriptor.canonicalSpecText()),
    ['number', 'number']);
  assert.equal(returns.length, 1);
  assert.equal(returns[0].payload.input, op.result);
  assert.equal(returns[0].payload.descriptor.canonicalSpecText(), 'string');
});

test('existing number conformance sources compile and run identically', () => {
  for (const file of ['number-predicates-math.deal', 'number-to-fixed-digits.deal']) {
    const source = fs.readFileSync(path.join(root,
      'test/conformance/backend-runtime/arithmetic', file), 'utf8');
    parity(source, 0, { status: file === 'number-to-fixed-digits.deal' ? 1 : 0 });
  }
});

test('inspection remains diagnostic-only for toFixed', () => {
  const descriptor = JSON.stringify({ languageVersion: '1.6', moduleRootText: 'src',
    outputRoot: 'out', modules: {
      main: 'export function main(): void {console.log((1.25).toFixed(2));}'
    }, sourceFiles: { main: '/app/src/main.deal' }, externals: {} });
  const result = JSON.parse(compileProjectJson(descriptor));
  assert.equal(result.internalError, null);
  assert.deepEqual(result.diagnostics.diagnostics, []);
  assert.ok(result.modules[0].js.includes('$rt.numberToFixed('));
  const inspected = JSON.parse(inspectProjectJson(descriptor));
  assert.deepEqual(inspected.diagnostics, result.diagnostics);
  assert.equal(inspected.modules, null);
  assert.equal(inspected.internalError, null);
});
