const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
require('./host-loader.cjs');
const ast = require('./src/ast/nodes.ets');
const types = require('./src/types/types.ets');
const symbols = require('./src/checker/symbols.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { NameResolver } = require('./src/checker/name-resolver.ets');
const { TypeChecker } = require('./src/checker/type-checker.ets');
const { IntrinsicOperation } = require('./src/checker/intrinsic-operation.ets');
const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
const { lowerModule } = require('./src/semantic/lowerer.ets');
const { CheckedModuleInput, CheckedModuleKind } = require('./src/semantic/checked-input.ets');
const { ModuleId } = require('./src/semantic/ir/ids.ets');
const { SemanticIdAllocator } = require('./src/semantic/ir/id-allocator.ets');
const { SemanticProfile } = require('./src/semantic/ir/module-tail.ets');
const { ContractSnapshotCanonicalizer } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { compileProjectJson, inspectProjectJson } = require('./src/project/compile.ets');
const { DescNumber, DescString } = require('./src/semantic/ir/runtime-descriptor.ets');
const { StdlibCallPayload } = require('./src/semantic/ir/kind-payload.ets');

const root = path.resolve(__dirname, '..');
const classes = frozenJvmClasses();
const searchMethods = ['indexOf', 'lastIndexOf'];
const caseMethods = ['toLowerCase', 'toUpperCase'];
const main = body => `export function main(): void { ${body} }`;
function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000,
  });
  if (result.error) throw result.error;
  return { status: result.status, signal: result.signal, stdout: result.stdout, stderr: result.stderr };
}
function artifacts(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true })
    .filter(file => fs.statSync(path.join(directory, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(directory, file))]));
}
function parity(source, status, stdout) {
  const work = fs.mkdtempSync('/tmp/opencode/deal-string-search-case-');
  try {
    const entry = path.join(work, 'src/main.deal');
    const output = path.join(work, 'out');
    const diagnostics = path.join(work, 'diagnostics.json');
    fs.mkdirSync(path.dirname(entry), { recursive: true });
    fs.writeFileSync(entry, source);
    fs.writeFileSync(path.join(work, 'deal.json'), JSON.stringify({
      languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
    }));
    const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
    let expected;
    for (const [command, prefix] of [['java', ['-cp', classes, 'deal.Main']],
      [process.execPath, [path.join(__dirname, 'host-run.cjs')]]]) {
      const compile = invoke(command, [...prefix, ...args]);
      assert.equal(compile.status, status, compile.stderr);
      const files = artifacts(output);
      const actual = { status: compile.status, diagnostics: fs.readFileSync(diagnostics), files };
      if (status === 0) {
        assert.ok(files['main.js']);
        assert.ok(files['main.deal.map.json']);
        actual.runtime = invoke(process.execPath, [path.join(output, 'main.js')]);
        assert.equal(actual.runtime.status, 0, actual.runtime.stderr);
        if (stdout !== undefined) assert.equal(actual.runtime.stdout, stdout);
      } else assert.deepEqual(files, {});
      if (expected === undefined) expected = actual;
      else assert.deepEqual(actual, expected, 'raw diagnostics, JS/map/runtime artifacts and execution');
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });
    }
  } finally { fs.rmSync(work, { recursive: true, force: true }); }
}

for (const method of searchMethods) {
  test(`${method} defaults, NaN/infinities/fractions, empty search and UTF-16 positions`, () => {
    const positions = ['-99', '-1.9', '-0.5', '-0', '0', '1.9', '2', '3', '4', '99',
      'Number("NaN")', 'Number("Infinity")', 'Number("-Infinity")'];
    let body = String.raw`let high: string = JSON.parse("\"\\ud83d\""); let low: string = JSON.parse("\"\\ude00\"");`;
    for (const position of positions) {
      for (const search of ['"A"', '"😀"', '"B"', '""', 'high', 'low', '"absent"']) {
        body += `console.log(String("A😀BA😀B".${method}(${search}, ${position})));`;
      }
      body += `console.log(String("".${method}("", ${position})));`;
    }
    body += `console.log(String("A😀BA😀B".${method}("😀"))); console.log(String("".${method}("")));`;
    parity(main(body), 0);
  });
  test(`${method} evaluates receiver/search/position once, including parenthesized calls`, () => {
    parity(`class State { trace: string; }
      function receiver(s: State): string { s.trace += "r"; return "abcabc"; }
      function search(s: State): string { s.trace += "s"; return "b"; }
      function position(s: State): number { s.trace += "p"; return 2; }
      ` + main(`let s: State = {trace: ""}; console.log(String((receiver(s).${method})(search(s), position(s)))); console.log(s.trace);`),
    0, (method === 'indexOf' ? '4\n' : '1\n') + 'rsp\n');
  });
  test(`${method} exceptions stop later argument evaluation`, () => {
    parity(`class State { trace: string; }
      function receiver(s: State, fail: boolean): string { s.trace += "r"; if (fail) throw {name: "stop", message: "receiver"}; return "abc"; }
      function search(s: State, fail: boolean): string { s.trace += "s"; if (fail) throw {name: "stop", message: "search"}; return "b"; }
      function position(s: State): number { s.trace += "p"; throw {name: "stop", message: "position"}; }
      ` + main(`let s: State = {trace: ""}; try { receiver(s, true).${method}(search(s, false), position(s)); } catch (e) { console.log(s.trace); }
      s.trace = ""; try { receiver(s, false).${method}(search(s, true), position(s)); } catch (e) { console.log(s.trace); }
      s.trace = ""; try { receiver(s, false).${method}(search(s, false), position(s)); } catch (e) { console.log(s.trace); }`), 0, 'r\nrs\nrsp\n');
  });
  for (const [label, args] of Object.entries({ zero: '', many: '"a", 0, 1',
    'search-number': '1', 'search-null': 'null', 'search-undefined': 'undefined',
    'search-boolean': 'true', 'search-array': '[]', 'search-unknown': 'value',
    'position-string': '"a", "0"', 'position-null': '"a", null',
    'position-undefined': '"a", undefined', 'position-boolean': '"a", true',
    'position-array': '"a", []', 'position-unknown': '"a", value' })) {
    test(`${method} rejects ${label} without coercion`, () => {
      parity(`function f(text: string, value: unknown): void { text.${method}(${args}); } ` + main(''), 1);
    });
  }
}

for (const method of caseMethods) {
  test(`${method} pinned Unicode casing includes length changes, final sigma, Turkish I and astrals`, () => {
    const samples = ['', 'AbC 123', 'Iİıi', 'ßẞﬃ', 'ΟΣ ΟΣΑ ΟΣ\u0301 ΑΣ\u2019', 'ÅÉǅ',
      '𐐀𐐨😀', 'ᾀΐ', '\u{1c89}\u{1c8a}'];
    const body = samples.map(text => `let text${samples.indexOf(text)} = ${JSON.stringify(text)};`
      + `console.log(text${samples.indexOf(text)}.${method}());`
      + `console.log(String(text${samples.indexOf(text)}.${method}().length));`).join('\n');
    // These are pinned JVM semantics, including characters whose mapping differs
    // from the JavaScript host's Unicode version; artifact parity also checks the helper call.
    parity(main(body), 0);
  });
  test(`${method} receiver executes once and throw propagates`, () => {
    parity(`function receiver(fail: boolean): string { console.log("receiver"); if (fail) throw {name: "stop", message: "receiver"}; return "AbC"; }
      ` + main(`console.log((receiver(false).${method})()); try { receiver(true).${method}(); } catch (e) {console.log("caught");}`),
    0, `receiver\n${method === 'toLowerCase' ? 'abc' : 'ABC'}\nreceiver\ncaught\n`);
  });
  for (const args of ['1', '"tr"', 'undefined', 'null', '0, 1']) {
    test(`${method} rejects arguments ${args}`, () => parity(main(`"abc".${method}(${args});`), 1));
  }
}
for (const method of [...searchMethods, ...caseMethods]) {
  const args = searchMethods.includes(method) ? '"a"' : '';
  for (const [label, expression] of Object.entries({ detached: `text.${method}`,
    'nullable-receiver': `maybe.${method}(${args})`, 'unknown-receiver': `value.${method}(${args})`,
    'number-receiver': `n.${method}(${args})`, 'namespace-call': `String.${method}(${args})`,
    'uncontextualized-json-receiver': `JSON.parse("1").${method}(${args})` })) {
    test(`${method} ${label} retains frozen diagnostics`, () => {
      parity(`function f(text: string, maybe: string | null, value: unknown, n: number): void {let result = ${expression};} ` + main(''), 1);
    });
  }
}

test('contextual JSON search/positions and narrowed receivers retain declared contracts', () => {
  parity(`function run(text: string | null, value: unknown): void {
    if (text !== null) { console.log(String(text.indexOf(JSON.parse("\\\"b\\\""), JSON.parse("1")))); console.log(text.toLowerCase()); }
    if (typeof value === "string") {console.log(String(value.lastIndexOf("B"))); console.log(value.toUpperCase());}
  } ` + main('let text: string = JSON.parse("\\\"Abc\\\""); run(text, "aB");'), 0, '1\nabc\n1\nAB\n');
});
test('JSON reconstruction failures are not string/number coercions', () => {
  parity(main(`try { "abc".indexOf(JSON.parse("1")); } catch (e) { let error = e as Error; console.log(error.name); }
    try { "abc".lastIndexOf("b", JSON.parse("\\\"bad\\\"")); } catch (e) { let error = e as Error; console.log(error.name); }
    try { let text: string = JSON.parse("1"); text.toLowerCase(); } catch (e) { let error = e as Error; console.log(error.name); }`), 0, 'E8001\nE8001\nE8001\n');
});
test('captured receivers and arguments retain source-order values across closure mutation', () => {
  parity(`function run(): void {
    let text = "AbcAbc"; let search = "b"; let position = 1;
    let receiver = (): string => { console.log("receiver"); return text; };
    let needle = (): string => { console.log("search"); text = "changed"; return search; };
    let offset = (): number => { console.log("position"); search = "changed"; return position; };
    console.log(String(receiver().indexOf(needle(), offset())));
    text = "AbcAbc"; search = "b"; position = 5;
    console.log(String(receiver().lastIndexOf(needle(), offset())));
    text = "İß"; console.log(receiver().toLowerCase()); console.log(receiver().toUpperCase());
  } ` + main('run();'), 0,
  'receiver\nsearch\nposition\n1\nreceiver\nsearch\nposition\n4\nreceiver\ni̇ß\nreceiver\nİSS\n');
});
test('isolated surrogate units are preserved by pinned case conversion', () => {
  parity(main(String.raw`let text: string = JSON.parse("\"\\ud83dA\\ude00\"");
    let lower = text.toLowerCase(); let upper = text.toUpperCase();
    console.log(String(lower.length)); console.log(String(upper.length));
    console.log(String(lower.indexOf("a"))); console.log(String(upper.lastIndexOf("A")));
    if (lower.substring(0, 1) === upper.substring(0, 1)) console.log("same-high");
    if (lower.substring(2) === upper.substring(2)) console.log("same-low");`), 0,
  '3\n3\n1\n1\nsame-high\nsame-low\n');
});
test('search results are numbers and case results are strings, without coercion', () => {
  parity(main('let text: string = "abc".indexOf("a"); let number: number = "abc".toLowerCase();'), 1);
  parity(main('let text: string = "abc".lastIndexOf("a"); let number: number = "abc".toUpperCase();'), 1);
});
test('ordinary function fields and same-named functions are not String intrinsics', () => {
  parity(`class Methods { indexOf: (text: string) => number; lastIndexOf: (text: string) => number;
    toLowerCase: () => string; toUpperCase: () => string; }
    function indexOf(text: string): number { return 7; }
    function lastIndexOf(text: string): number { return 8; }
    function toLowerCase(): string { return "lower"; }
    function toUpperCase(): string { return "upper"; }
    ` + main(`let methods: Methods = {indexOf: indexOf, lastIndexOf: lastIndexOf, toLowerCase: toLowerCase, toUpperCase: toUpperCase};
    console.log(String(methods.indexOf("x"))); console.log(String(methods.lastIndexOf("x"))); console.log(methods.toLowerCase()); console.log(methods.toUpperCase());`),
  0, '7\n8\nlower\nupper\n');
});

function check(source) {
  const lexed = new Lexer(source, 'main.deal').tokenize();
  const parsed = new Parser(lexed.tokens, 'main.deal', lexed.directiveEvents).parse();
  const resolver = new NameResolver('main.deal', null, null, null);
  const table = resolver.resolve(parsed.program);
  const checked = TypeChecker.check('main.deal', table, resolver, parsed.program);
  assert.deepEqual([...lexed.diagnostics, ...parsed.diagnostics, ...checked.diagnostics], []);
  return { parsed, checked };
}
const aliases = { ArrayTypeNode: 'ArrayType', FunctionTypeNode: 'FunctionType' };
const coordinate = node => `${aliases[node.constructor.name] || node.constructor.name}@${node.span.file}:${node.span.startScalarOffset}:${node.span.endScalarOffset}`;
function type(t) {
  if (t instanceof types.TypeClass) return `class@${t.providerModule}:${t.name}`;
  if (t instanceof types.TypeArray) return `${t.readonly ? 'readonly-' : ''}array(${type(t.element)})`;
  if (t instanceof types.TypeNullable) return `nullable(${type(t.inner)},${t.admitsNull},${t.admitsUndefined})`;
  if (t instanceof types.TypeFunc) return `func(${t.paramTypes.map(type).join(',')})->${type(t.returnType)}:${t.isAsync}`;
  return TypeChecker.typeName(t);
}
function fullMaps(checked) {
  const declarations = new Map([...checked.selections.declarations].map(([node, symbol]) => [symbol, node]));
  const target = value => {
    if (!(value instanceof symbols.Symbol)) return coordinate(value);
    assert.ok(declarations.has(value));
    return coordinate(declarations.get(value));
  };
  const lines = [];
  for (const key of ['intrinsics', 'members', 'typeTargets', 'namespaceTargets', 'resolvedAnnotations', 'callees', 'declarations']) {
    for (const [node, value] of checked.selections[key]) {
      lines.push(`${key}|${coordinate(node)}|${key === 'intrinsics' ? value.id : key === 'resolvedAnnotations' ? type(value) : target(value)}`);
    }
  }
  for (const [node, value] of checked.resolvedBindings) lines.push(`resolvedBindings|${coordinate(node)}|${target(value)}`);
  for (const key of ['declaredReadTypes', 'assignmentReads', 'typeMap']) {
    for (const [node, value] of checked[key]) lines.push(`${key}|${coordinate(node)}|${type(value)}`);
  }
  return lines.sort();
}
test('all occurrence-checked maps and canonical operation IDs match frozen JVM', () => {
  const work = fs.mkdtempSync('/tmp/opencode/deal-string-search-selections-');
  try {
    const output = path.join(work, 'classes'), empty = path.join(work, 'empty');
    fs.mkdirSync(output); fs.mkdirSync(empty);
    const compiled = invoke('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty,
      '-cp', classes, '-d', output, path.join(__dirname, 'test-tools/CheckedSelectionsOracle.java')]);
    assert.equal(compiled.status, 0, compiled.stderr);
    for (const source of [
      `function f(s: string): void { s.indexOf("a"); s.indexOf("a", 1); s.lastIndexOf("b"); s.lastIndexOf("b", 2); s.toLowerCase(); (s.toUpperCase)(); }`,
      `function f(s: string | null, value: unknown): void { if (s !== null) {s.indexOf(JSON.parse("\\\"a\\\""), JSON.parse("0")); s.toLowerCase();} if (typeof value === "string") {value.lastIndexOf("a"); value.toUpperCase();} }`,
      `class Methods { indexOf: (s: string) => number; lastIndexOf: (s: string) => number; toLowerCase: () => string; toUpperCase: () => string; }
       function toLowerCase(): string {return "ordinary";} function f(m: Methods): void {m.indexOf("a"); m.lastIndexOf("a"); m.toLowerCase(); m.toUpperCase(); toLowerCase();}`,
    ]) {
      const { checked } = check(source);
      const expected = invoke('java', ['-cp', [output, classes].join(path.delimiter),
        'deal.arkts.test.CheckedSelectionsOracle', 'main.deal', source]);
      assert.equal(expected.status, 0, expected.stderr);
      assert.deepEqual(fullMaps(checked), expected.stdout.split('\n').filter(Boolean));
    }
  } finally { fs.rmSync(work, { recursive: true, force: true }); }
});

test('selected search/case lowering is spelling-independent with canonical typed boundaries', () => {
  const { parsed, checked } = check('function f(s: string): void {s.indexOf("a"); s.indexOf("b", 1); s.lastIndexOf("a"); s.lastIndexOf("b", 2); s.toLowerCase(); s.toUpperCase();}');
  assert.deepEqual([...checked.selections.intrinsics.values()], [
    IntrinsicOperation.STRING_INDEX_OF, IntrinsicOperation.STRING_INDEX_OF,
    IntrinsicOperation.STRING_LAST_INDEX_OF, IntrinsicOperation.STRING_LAST_INDEX_OF,
    IntrinsicOperation.STRING_TO_LOWER_CASE, IntrinsicOperation.STRING_TO_UPPER_CASE,
  ]);
  for (const [call] of checked.selections.intrinsics) {
    assert.ok(call instanceof ast.CallExpr && call.callee instanceof ast.MemberAccessExpr);
    call.callee.field = 'not-an-intrinsic';
  }
  const module = new ModuleId('main');
  const lowered = lowerModule(new CheckedModuleInput(module, 'main.deal', parsed.program,
    checked, [], [], CheckedModuleKind.IMPLEMENTATION), SemanticProfile.DEAL_V1_6_BINARY64,
  '', '', new SemanticIdAllocator([module]));
  assert.deepEqual(lowered.diagnostics, []);
  const operations = lowered.unit.ops.filter(op => op.payload instanceof StdlibCallPayload);
  assert.deepEqual(operations.map(op => op.payload.function.name), [
    'STRING_INDEX_OF', 'STRING_INDEX_OF', 'STRING_LAST_INDEX_OF', 'STRING_LAST_INDEX_OF',
    'STRING_TO_LOWER_CASE', 'STRING_TO_UPPER_CASE',
  ]);
  for (const op of operations) {
    const search = op.payload.function.name.endsWith('INDEX_OF');
    assert.deepEqual(op.operandTypes.map(t => t.canonicalSpecText()), search ? ['string', 'string', 'number'] : ['string']);
    assert.equal(op.resultType.canonicalSpecText(), search ? 'number' : 'string');
    assert.equal(op.failurePolicy.name, 'NO_DEAL_FAILURE');
    const canonical = JSON.parse(ContractSnapshotCanonicalizer.serialize(op.contract));
    assert.equal(canonical.payload.function, op.payload.function.name);
    assert.equal(canonical.payload.effectCapability, 'STDLIB_SEMANTICS');
    const cells = lowered.unit.ops.filter(child => child.origin.parentOpId === op.opId);
    const parameters = cells.filter(child => child.payload.kind?.name === 'STDLIB_PARAMETER');
    const returns = cells.filter(child => child.payload.kind?.name === 'STDLIB_RETURN');
    assert.deepEqual(parameters.map(child => child.payload.input), op.payload.args);
    assert.deepEqual(parameters.map(child => child.payload.descriptor.canonicalSpecText()),
      op.operandTypes.map(t => t.canonicalSpecText()));
    assert.equal(returns.length, 1);
    assert.equal(returns[0].payload.input, op.result);
    assert.equal(returns[0].payload.descriptor.canonicalSpecText(), op.resultType.canonicalSpecText());
  }
});

test('emitter enforces closed search/case signatures and matching parameter/return cells', () => {
  const descriptor = JSON.stringify({ languageVersion: '1.6', moduleRootText: 'src', outputRoot: 'out',
    modules: { main: main('"abc".indexOf("a"); "abc".lastIndexOf("b", 2); "ABC".toLowerCase(); "abc".toUpperCase();') },
    sourceFiles: { main: '/app/src/main.deal' }, externals: {} });
  const original = ModuleLowerer.prototype.buildUnit;
  const names = ['STRING_INDEX_OF', 'STRING_LAST_INDEX_OF', 'STRING_TO_LOWER_CASE', 'STRING_TO_UPPER_CASE'];
  function compile(name, mutate) {
    let found = false;
    ModuleLowerer.prototype.buildUnit = function (...args) {
      const unit = original.apply(this, args);
      for (const op of unit.ops.filter(op => op.payload instanceof StdlibCallPayload && op.payload.function.name === name)) {
        found = true;
        const cells = unit.ops.filter(child => child.origin.parentOpId === op.opId);
        mutate(op, cells.filter(child => child.payload.kind?.name === 'STDLIB_PARAMETER'),
          cells.filter(child => child.payload.kind?.name === 'STDLIB_RETURN'));
      }
      return unit;
    };
    try { const report = JSON.parse(compileProjectJson(descriptor)); assert.ok(found); return report; }
    finally { ModuleLowerer.prototype.buildUnit = original; }
  }
  const clean = JSON.parse(compileProjectJson(descriptor));
  assert.equal(clean.internalError, null);
  assert.match(clean.modules[0].js, /\$rt\.stringChangeCase\([^\n]+, false\)/);
  assert.match(clean.modules[0].js, /\$rt\.stringChangeCase\([^\n]+, true\)/);
  for (const name of names) {
    for (const [mutate, message] of [
      [(op) => { op.resultType = name.endsWith('INDEX_OF') ? DescString.INSTANCE : DescNumber.INSTANCE; }, /disagrees with its closed catalog signature/],
      [(op) => { op.payload.args.pop(); }, /disagrees with its closed catalog signature/],
      [(op, parameters) => { parameters[0].payload.input = op.result; }, /parameter cell disagrees with argument/],
      [(op, parameters) => { parameters[0].payload.descriptor = DescNumber.INSTANCE; }, /parameter cell disagrees with argument/],
      [(op, parameters, returns) => { returns[0].payload.input = op.payload.args[0]; }, /return cell disagrees with its closed catalog signature/],
    ]) {
      const report = compile(name, mutate);
      assert.equal(report.modules, null);
      assert.match(report.internalError, message);
    }
  }
  const inspected = JSON.parse(inspectProjectJson(descriptor));
  assert.deepEqual(inspected.diagnostics, clean.diagnostics);
  assert.equal(inspected.modules, null);
  assert.equal(inspected.internalError, null);
});
