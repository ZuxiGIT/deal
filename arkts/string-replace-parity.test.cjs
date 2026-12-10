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
  const work = fs.mkdtempSync('/tmp/opencode/deal-string-replace-');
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
        const run = invoke(process.execPath, [path.join(output, 'main.js')]);
        actual.runtime = { status: run.status, signal: run.signal, stdout: run.stdout, stderr: run.stderr };
        assert.equal(run.status, 0, run.stderr);
        if (stdout !== undefined) assert.equal(run.stdout, stdout);
      } else {
        assert.deepEqual(files, {});
      }
      if (expected === undefined) expected = actual;
      else assert.deepEqual(actual, expected, 'raw diagnostics, JS/map/runtime artifacts and execution');
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });
    }
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

test('replace follows ECMAScript substitutions, empty searches and UTF-16 units', () => {
  const replacements = ['[$&]', "$`", "$'", '$$', 'pre$&post', '$1-$<x>-$', '${x}', '$'];
  let body = '';
  for (const replacement of replacements) {
    body += `console.log(${JSON.stringify('abcabc')}.replace(${JSON.stringify('b')}, `
      + `${JSON.stringify(replacement)}));\n`;
  }
  body += `console.log(${JSON.stringify('abcabc')}.replace(${JSON.stringify('q')}, `
    + `${JSON.stringify('[$&]')}));\n`;
  body += `console.log("".replace("", ${JSON.stringify('<$&>')}));\n`;
  body += `console.log(${JSON.stringify('abc')}.replace("", ${JSON.stringify('<$&>')}));\n`;
  body += `console.log(${JSON.stringify('abc')}.replace("", ${JSON.stringify("$`|$'")}));\n`;
  body += 'let high: string = JSON.parse("\\"\\\\ud83d\\"");\n';
  body += 'let low: string = JSON.parse("\\"\\\\ude00\\"");\n';
  body += `console.log(String(${JSON.stringify('A😀B')}.replace(high, "X").length));\n`;
  body += `if (${JSON.stringify('A😀B')}.replace(high, "X") === "AX" + low + "B") `
    + '{console.log("high-surrogate");}\n';
  body += `console.log(${JSON.stringify('A😀B')}.replace(high + low, "😀"));\n`;
  body += `console.log(${JSON.stringify('A😀B')}.replace("😀", low));\n`;
  parity(main(body), 0);
});

test('replace evaluates receiver, search and replacement once in source order', () => {
  parity(`function receiver(): string { console.log("receiver"); return "abc"; }
    function search(): string { console.log("search"); return "b"; }
    function replacement(): string { console.log("replacement"); return "X"; }
    export function main(): void {
      console.log((receiver().replace)(search(), replacement()));
    }`, 0, 'receiver\nsearch\nreplacement\naXc\n');
});

test('replace exceptions stop later argument evaluation', () => {
  parity(`function receiver(fail: boolean): string {
      console.log("receiver"); if (fail) throw {name: "stop", message: "receiver"}; return "abc";
    }
    function search(fail: boolean): string {
      console.log("search"); if (fail) throw {name: "stop", message: "search"}; return "b";
    }
    function replacement(): string {
      console.log("replacement"); throw {name: "stop", message: "replacement"};
    }
    export function main(): void {
      try { receiver(true).replace(search(false), replacement()); } catch (e) { console.log("caught"); }
      try { receiver(false).replace(search(true), replacement()); } catch (e) { console.log("caught"); }
      try { receiver(false).replace(search(false), replacement()); } catch (e) { console.log("caught"); }
    }`, 0, 'receiver\ncaught\nreceiver\nsearch\ncaught\nreceiver\nsearch\nreplacement\ncaught\n');
});

for (const [name, expression] of [
  ['zero arity', '"abc".replace()'],
  ['one argument', '"abc".replace("a")'],
  ['excess arity', '"abc".replace("a", "b", "c")'],
  ['wrong search', '"abc".replace(1, "b")'],
  ['wrong replacement', '"abc".replace("a", 1)'],
  ['parenthesized wrong replacement', '("abc".replace)("a", 1)'],
  ['wrong result', '"abc".replace("a", "b") + 1'],
  ['direct only', '"abc".replace'],
  ['unknown receiver', 'value.replace("a", "b")'],
  ['nullable receiver', 'maybe.replace("a", "b")'],
]) {
  test(`replace ${name} retains frozen diagnostics`, () => {
    parity('function f(value: unknown, maybe: string | null): void {let result = '
      + expression + ';} export function main(): void {}', 1);
  });
}

test('checked selection and lowering publish STRING_REPLACE with typed boundaries', () => {
  const source = 'function f(s: string): void {let result: string = s.replace("a", "b");}';
  const lexed = new Lexer(source, 'main.deal').tokenize();
  const parsed = new Parser(lexed.tokens, 'main.deal', lexed.directiveEvents).parse();
  const resolver = new NameResolver('main.deal', null, null, null);
  const table = resolver.resolve(parsed.program);
  const checked = TypeChecker.check('main.deal', table, resolver, parsed.program);
  assert.deepEqual([...lexed.diagnostics, ...parsed.diagnostics, ...checked.diagnostics], []);
  assert.deepEqual([...checked.selections.intrinsics.values()], [IntrinsicOperation.STRING_REPLACE]);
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
  assert.deepEqual(operations.map(op => op.payload.function.name), ['STRING_REPLACE']);
  const op = operations[0];
  assert.deepEqual(op.operandTypes.map(type => type.canonicalSpecText()),
    ['string', 'string', 'string']);
  assert.equal(op.resultType.canonicalSpecText(), 'string');
  assert.equal(op.failurePolicy.name, 'NO_DEAL_FAILURE');
  const canonical = JSON.parse(ContractSnapshotCanonicalizer.serialize(op.contract));
  assert.equal(canonical.payload.function, 'STRING_REPLACE');
  assert.equal(canonical.payload.effectCapability, 'STDLIB_SEMANTICS');
  const cells = lowered.unit.ops.filter(child => child.origin.parentOpId === op.opId);
  const parameters = cells.filter(child => child.payload.kind?.name === 'STDLIB_PARAMETER');
  const returns = cells.filter(child => child.payload.kind?.name === 'STDLIB_RETURN');
  assert.deepEqual(parameters.map(child => child.payload.input), op.payload.args);
  assert.deepEqual(parameters.map(child => child.payload.descriptor.canonicalSpecText()),
    ['string', 'string', 'string']);
  assert.equal(returns.length, 1);
  assert.equal(returns[0].payload.input, op.result);
  assert.equal(returns[0].payload.descriptor.canonicalSpecText(), 'string');
});

test('narrowed receivers and contextual JSON arguments use string contracts', () => {
  parity(`function f(value: unknown): void {
    if (typeof value === "string") {
      console.log(value.replace(JSON.parse("\\\"a\\\""), JSON.parse("\\\"b\\\"")));
    }
  } export function main(): void {f("a-a");}`, 0, 'b-a\n');
});

test('existing string conformance sources compile and run identically', () => {
  for (const file of ['receiver-intrinsics.deal', 'transform-helpers.deal']) {
    const source = fs.readFileSync(path.join(root,
      'test/conformance/backend-runtime/stdlib/string', file), 'utf8');
    parity(source, 0);
  }
});

test('inspection remains diagnostic-only for replace', () => {
  const descriptor = JSON.stringify({ languageVersion: '1.6', moduleRootText: 'src',
    outputRoot: 'out', modules: {
      main: 'export function main(): void {"a-b-c".replace("-", ":");}'
    }, sourceFiles: { main: '/app/src/main.deal' }, externals: {} });
  const result = JSON.parse(compileProjectJson(descriptor));
  assert.equal(result.internalError, null);
  assert.deepEqual(result.diagnostics.diagnostics, []);
  assert.ok(result.modules[0].js.includes('.replace('));
  const inspected = JSON.parse(inspectProjectJson(descriptor));
  assert.deepEqual(inspected.diagnostics, result.diagnostics);
  assert.equal(inspected.modules, null);
  assert.equal(inspected.internalError, null);
});
