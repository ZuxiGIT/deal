const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
require('./host-loader.cjs');
const ast = require('./src/ast/nodes.ets');
const types = require('./src/types/types.ets');
const symbols = require('./src/checker/symbols.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { NameResolver } = require('./src/checker/name-resolver.ets');
const { TypeChecker } = require('./src/checker/type-checker.ets');

const classes = frozenJvmClasses();
const work = fs.mkdtempSync('/tmp/opencode/deal-checked-selections-');
const output = path.join(work, 'classes');
const empty = path.join(work, 'empty');
fs.mkdirSync(output); fs.mkdirSync(empty);
process.once('exit', () => fs.rmSync(work, { recursive: true, force: true }));
const compiled = spawnSync('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty,
  '-cp', classes, '-d', output, path.join(__dirname, 'test-tools/CheckedSelectionsOracle.java')],
{ encoding: 'utf8' });
assert.equal(compiled.status, 0, compiled.stderr);
const cp = [output, classes].join(path.delimiter);

// Test adapters resolve parsed module declarations; no synthetic guessed symbols.
class Resolver {
  constructor(sources) { this.sources = sources; this.modules = new Map(); }
  load(file) {
    if (this.modules.has(file)) return this.modules.get(file);
    const lexed = new Lexer(this.sources[file], file, false, true).tokenize();
    const parsed = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse();
    assert.deepEqual(lexed.diagnostics, []);
    assert.deepEqual(parsed.diagnostics, []);
    const resolver = new NameResolver(file, this, null, null);
    const table = resolver.resolve(parsed.program);
    const checked = TypeChecker.check(file, table, resolver, parsed.program);
    assert.deepEqual(checked.diagnostics, []);
    const module = { program: parsed.program, resolver, table, checked };
    this.modules.set(file, module);
    return module;
  }
  resolveModule(file) {
    const m = this.load(file), result = new Map();
    for (const statement of m.program.statements) if (statement instanceof ast.ExportDeclaration) {
      const symbol = m.table.resolve(statement.declaration.name);
      result.set(symbol.name(), symbol instanceof symbols.ClassSymbol ? symbol.classType() : symbol.funcType);
    }
    return result;
  }
  resolveModuleClassSymbols(file) {
    return new Map([...this.load(file).table.symbols()].filter(([, s]) => s instanceof symbols.ClassSymbol));
  }
  resolveModuleFunctionSymbols(file) {
    return new Map([...this.load(file).table.symbols()].filter(([, s]) => s instanceof symbols.FunctionSymbol));
  }
  resolveClassSymbol(name, file) { return this.load(file).table.resolve(name); }
  resolveClassSymbolByIdentity() { return null; }
  isFunctionExportedFromModule() { return false; }
  resolveTypeNodeClassSymbolInModule(node, file) {
    return NameResolver.classSymbolInScope(this.load(file).table, node);
  }
  resolveTypeNodeInModule(node, file) { return this.load(file).resolver.resolveTypeNode(node); }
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
function native(sources) {
  const resolver = new Resolver(sources);
  const checked = resolver.load('main.deal').checked;
  const declarations = new Map();
  for (const m of resolver.modules.values()) for (const [node, symbol] of m.checked.selections.declarations) {
    declarations.set(symbol, node);
  }
  const target = value => {
    if (!(value instanceof symbols.Symbol)) return coordinate(value);
    assert.ok(declarations.has(value), 'selected symbol has an exact declaration object');
    return coordinate(declarations.get(value));
  };
  const lines = [];
  for (const key of ['intrinsics', 'members', 'typeTargets', 'namespaceTargets', 'resolvedAnnotations', 'callees', 'declarations']) {
    for (const [node, value] of checked.selections[key]) {
      lines.push(`${key}|${coordinate(node)}|${key === 'intrinsics' ? value.id : key === 'resolvedAnnotations' ? type(value) : target(value)}`);
    }
  }
  for (const [node, value] of checked.resolvedBindings) {
    assert.equal(checked.identifierSymbol(node), value);
    lines.push(`resolvedBindings|${coordinate(node)}|${target(value)}`);
  }
  for (const key of ['declaredReadTypes', 'assignmentReads', 'typeMap']) {
    for (const [node, value] of checked[key]) lines.push(`${key}|${coordinate(node)}|${type(value)}`);
  }
  return { lines: lines.sort(), checked };
}
function parity(source, imports = {}) {
  const sources = { 'main.deal': source, ...imports };
  const result = spawnSync('java', ['-cp', cp, 'deal.arkts.test.CheckedSelectionsOracle',
    ...Object.entries(sources).flat()], { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 });
  assert.equal(result.status, 0, result.stderr);
  const actual = native(sources);
  assert.deepEqual(actual.lines, result.stdout.split('\n').filter(Boolean));
  return actual.checked;
}

test('seven occurrence maps match frozen JVM identities, not same-spelled names', () => {
  const checked = parity(`import * as left from "left.deal";
import * as right from "right.deal";
class Row { value: number; push: (x: number) => number; }
function use(a: left.Row, b: right.Row, local: Row): void {
  left.read(a); right.read(b); local.push(a.value); b.value = a.value;
  let value = 1;
  { let value = "inner"; console.log(value); }
  let copy = value;
  let fn: (x: number) => number = (x): number => x + copy;
  fn(copy);
}`, {
    'left.deal': 'export class Row { value: number; } export function read(row: Row): number { return row.value; }',
    'right.deal': '// distinct provider\nexport class Row { value: number; } export function read(row: Row): number { return row.value; }',
  });
  for (const key of ['members', 'typeTargets', 'namespaceTargets', 'resolvedAnnotations', 'callees', 'declarations']) {
    assert.ok(checked.selections[key].size > 0, key);
  }
  assert.equal([...checked.selections.intrinsics.values()].filter(op => op.id === 'Array.prototype.push').length, 0);
});

test('sorting integration seven selections retain Array.from copy sort Record and imported never identities', () => {
  const checked = parity(`import * as other from "other.deal";
    function sort(input: readonly Record<string, string>[] | null): Record<string, string>[] {
      let rows: readonly Record<string, string>[] = input ?? [{name: "Alpha"}];
      let copy = Array.from(rows, (row): Record<string, string> => row).map((row): Record<string, string> => row)
        .slice(0x0, Math.min(0x2, rows.length)).concat(rows);
      let sorted = copy.toSorted((a, b): number => {
        let left = (a.name ?? "").toLowerCase(); let right = (b.name ?? "").toUpperCase();
        if (left === "stop") other.reject(); return left < right ? -1 : 0;
      });
      sorted.includes(rows[0]); sorted.indexOf(rows[0]); return sorted;
    }`, {'other.deal': 'export function reject(): never { throw {name: "STOP", message: "stop"}; }'});
  const ids = [...checked.selections.intrinsics.values()].map(operation => operation.id);
  for (const id of ['Array.from', 'Array.prototype.map', 'Array.prototype.slice', 'Array.prototype.concat',
    'Array.prototype.toSorted', 'Array.prototype.includes', 'Array.prototype.indexOf'])
    assert.equal(ids.filter(value => value === id).length, 1, id);
});

test('toSorted publishes seven canonical occurrence maps with readonly nominal comparator context', () => {
  const checked = parity(`import * as left from "left.deal";
    function sort(source: readonly left.Row[]): left.Row[] {
      let captured = 1;
      return source.toSorted((a, b): number => a.value - b.value + captured);
    }`, { 'left.deal': 'export class Row { value: number; }' });
  assert.equal([...checked.selections.intrinsics.values()]
    .filter(op => op.id === 'Array.prototype.toSorted').length, 1);
});

test('same-spelled toSorted class field and import stay ordinary selected declarations', () => {
  const checked = parity(`import * as other from "other.deal";
    class Box { toSorted: (n: number) => number; }
    function f(box: Box): void { box.toSorted(1); other.toSorted(2); }`, {
    'other.deal': 'export function toSorted(n: number): number { return n; }',
  });
  assert.equal(checked.selections.intrinsics.size, 0);
});

test('supported baseline intrinsic sites publish canonical IDs only after selection', () => {
  const checked = parity(`function f(xs: number[], n: number, text: string, value: unknown): void {
  xs.push(n); Math.floor(n); Number.isFinite(value); Number.isNaN(value);
  console.log(String(n)); console.error(text); Number(text); JSON.parse(text);
}`);
  assert.deepEqual([...checked.selections.intrinsics.values()].map(x => x.id).sort(),
    ['Array.prototype.push', 'Math.floor', 'Number.isFinite', 'Number.isNaN', 'console.log',
      'String', 'console.error', 'Number', 'JSON.parse'].sort());
});

test('for-of/catch, inferred lets and arrows retain replacement binding identity', () => {
  parity(`function f(xs: number[], outer: number): void {
  for (let item of xs) { let same = item; outer = outer + same; }
  try { outer++; } catch (caught) { let same = caught; }
  let arrow = (n: number): number => n + outer;
  arrow(outer);
  ((n: number): number => n)(outer);
}`);
});

test('computed keys precede values and storage facts remain distinct from refined reads', () => {
  const checked = parity(`class Row { value: number | null; }
function f(row: Row, values: number[], key: string): void {
  if (row.value !== null) { let refined = row.value; row.value = 2; }
  let record: Record<string, unknown> = { [(key = "next")]: key, plain: values[0] };
  let read = record[key];
}`);
  assert.ok([...checked.declaredReadTypes].some(([node, storage]) =>
    node instanceof ast.MemberAccessExpr && storage instanceof types.TypeNullable
      && checked.typeMap.get(node) instanceof types.TypeNumber));
});

test('Record write sentinels do not leak into published storage value types', () => {
  const checked = native({ 'main.deal': `function f(record: Record<string, unknown>, key: string): void {
    record[key] = 1; record.value = 2;
  }` }).checked;
  const result = spawnSync('java', ['-cp', cp, 'deal.arkts.test.CheckedSelectionsOracle', 'main.deal',
    `function f(record: Record<string, unknown>, key: string): void {
    record[key] = 1; record.value = 2;
  }`], { encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  const expected = result.stdout.split('\n').filter(line => line.startsWith('declaredReadTypes|'));
  const actual = [...checked.declaredReadTypes].map(([node, value]) =>
    `declaredReadTypes|${coordinate(node)}|${type(value)}`).sort();
  assert.deepEqual(actual, expected);
  // The frozen checker does not publish an IndexExpr read for a plain write.
  assert.equal(actual.length, 1);
});

test('array callback family publishes frozen selected intrinsic and contextual signatures', () => {
  const checked = parity(`function f(values: readonly number[]): void {
    values.map((n, index, all): number => n + all[index]);
    values.some((n): boolean => n > 0); values.every((n): boolean => n > 0);
    values.findIndex((n): boolean => n > 0);
  }`);
  assert.deepEqual([...checked.selections.intrinsics.values()].map(operation => operation.id).sort(),
    ['Array.prototype.map', 'Array.prototype.some', 'Array.prototype.every', 'Array.prototype.findIndex'].sort());
});

test('integrated receiver and record intrinsics publish frozen canonical IDs at their decisions', () => {
  const checked = parity(`function f(values: readonly string[], labels: Record<string, string>, text: string): void {
    values.find((value, index, all): boolean => value === text);
    values.filter((value: string): boolean => value !== text);
    values.join(";"); text.trim(); Object.keys(labels); JSON.stringify(labels);
  }`);
  assert.deepEqual([...checked.selections.intrinsics.values()].map(operation => operation.id).sort(), [
    'Array.prototype.find', 'Array.prototype.filter', 'Array.prototype.join',
    'String.prototype.trim', 'Object.keys', 'JSON.stringify',
  ].sort());
});

test('same-spelled module and class callables do not become integrated receiver intrinsics', () => {
  const checked = parity(`import * as helpers from "helpers.deal";
  class Methods { find: (value: string) => boolean; filter: (value: string) => boolean;
    trim: () => string; join: (separator: string) => string; }
  function f(methods: Methods): void {
    methods.find("x"); methods.filter("x"); methods.trim(); methods.join(";");
    helpers.find("x"); helpers.filter("x"); helpers.trim(); helpers.join(";");
  }`, { 'helpers.deal': `export function find(value: string): boolean { return true; }
    export function filter(value: string): boolean { return true; }
    export function trim(): string { return "x"; }
    export function join(separator: string): string { return separator; }` });
  assert.equal(checked.selections.intrinsics.size, 0);
  assert.equal(checked.selections.callees.size, 8);
  assert.equal(checked.selections.members.size, 8);
});

test('record-flow publication preserves storage envelopes distinct from refined read occurrences', () => {
  const checked = parity(`function f(labels: Record<string, string>, values: readonly (string | undefined)[]): void {
    if (labels.name !== undefined) { let member = labels.name; let indexed = labels["name"]; }
    if (values[0] !== undefined) { let value = values[0]; }
    labels.name = "changed"; labels["name"] = "again";
  }`);
  for (const kind of [ast.MemberAccessExpr, ast.IndexExpr]) {
    assert.ok([...checked.declaredReadTypes].some(([node, storage]) =>
      node instanceof kind && storage instanceof types.TypeNullable
        && checked.typeMap.get(node) instanceof types.TypeString));
  }
});

test('readonly annotations and field selections preserve nested descriptors and shallow authority', () => {
  const checked = parity(`class State { readonly labels: Record<string, string>;
    values: readonly (readonly number[])[]; }
  function f(state: State, rows: readonly Record<string, string>[]): void {
    let nested: readonly number[] = state.values[0];
    let labels = state.labels; if (labels.name !== undefined) { let name = labels.name; }
    state.labels.name = "changed"; let row = rows[0]; row.name = "mutable element";
  }`);
  assert.ok([...checked.selections.resolvedAnnotations.values()].some(value =>
    value instanceof types.TypeArray && value.readonly
      && value.element instanceof types.TypeArray && value.element.readonly));
  assert.ok([...checked.declaredReadTypes.values()].some(value =>
    value instanceof types.TypeArray && value.readonly));
});

test('contextual intrinsic callbacks publish the exact replacement parameter and inferred binding objects', () => {
  const checked = parity(`function f(values: readonly string[]): void {
    let result = values.filter((value, index, all): boolean => {
      let copy = value; return all[index] === copy;
    });
    let selected = result.find((value): boolean => value === "x");
  }`);
  const selectedDeclarations = checked.selections.declarations;
  const valueParameters = [...selectedDeclarations].filter(([node]) =>
    node instanceof ast.Parameter && node.name === 'value');
  assert.equal(valueParameters.length, 2);
  for (const [parameter, symbol] of valueParameters) {
    const uses = [...checked.resolvedBindings].filter(([node]) =>
      node.name === 'value' && node.span.startScalarOffset > parameter.span.endScalarOffset);
    assert.ok(uses.some(([, selected]) => selected === symbol), 'callback reads retain parameter object identity');
    assert.ok(symbol.type instanceof types.TypeString);
  }
  const resultDeclaration = [...selectedDeclarations].find(([node]) =>
    node instanceof ast.VariableDeclaration && node.name === 'result');
  const resultUse = [...checked.resolvedBindings].find(([node]) => node.name === 'result');
  assert.equal(resultUse[1], resultDeclaration[1], 'inferred binding replacement is selected, not its precheck placeholder');
});

test('intrinsic selection survives later readonly join IR rejection without widening annotations', () => {
  const checked = parity(`function f(labels: Record<string, string>): void {
    let keys: readonly string[] = Object.keys(labels); keys.join(";");
  }`);
  assert.deepEqual([...checked.selections.intrinsics.values()].map(operation => operation.id).sort(),
    ['Array.prototype.join', 'Object.keys']);
});

test('coalescing arms publish exact binding identities and replacement fallback callback parameters', () => {
  const checked = parity(`function fallback(value: string): string { return value; }
  function f(candidate: ((value: string) => string) | null, values: readonly string[]): void {
    let chosen = candidate ?? fallback; let result = chosen("x");
    const callback: (value: string) => boolean = null ?? ((value): boolean => value === result);
    let selected = values.filter(callback);
  }`);
  const bindings = [...checked.resolvedBindings];
  for (const name of ['candidate', 'fallback', 'chosen', 'callback']) {
    const declaration = [...checked.selections.declarations].find(([node]) => node.name === name);
    assert.ok(declaration, name);
    assert.ok(bindings.some(([node, symbol]) => node.name === name && symbol === declaration[1]), name);
  }
  assert.ok([...checked.selections.callees].some(([node, symbol]) =>
    node.callee instanceof ast.IdentifierExpr && node.callee.name === 'chosen'
      && symbol === bindings.find(([node]) => node.name === 'chosen')[1]));
});

test('coalescing readonly contexts publish storage and refined records without retagging annotations', () => {
  const checked = parity(`function f(input: Record<string, string>[] | null, labels: Record<string, string>): void {
    let rows: readonly Record<string, string>[] = input ?? [{name: "fallback"}];
    let selected = rows.find((row, index, all): boolean => all.length === 1);
    let key = "name";
    if (labels[key] !== undefined) { let text = labels[key] ?? "fallback"; }
    let names = Object.keys(labels); let name = names.find((value): boolean => value === key) ?? key;
  }`);
  assert.ok([...checked.typeMap].some(([node, value]) => node instanceof ast.BinaryExpr
    && node.op === ast.BinaryOp.COALESCE && value instanceof types.TypeArray && value.readonly));
  assert.ok([...checked.declaredReadTypes].some(([node, storage]) =>
    node instanceof ast.IndexExpr && storage instanceof types.TypeNullable
      && checked.typeMap.get(node) instanceof types.TypeString));
});

test('C-style for inferred initializer declarations publish replacement binding identities', () => {
  const checked = parity(`function f(outer: number): void {
    for (let index = outer; index < 2; index += 1) {
      let copy = index; const read = (): number => copy; read();
    }
    for (let pending: number; false;) { pending = 1; let copy = pending; }
  }`);
  for (const name of ['index', 'pending']) {
    const declaration = [...checked.selections.declarations].find(([node]) =>
      node instanceof ast.VariableDeclaration && node.name === name);
    assert.ok(declaration, name);
    assert.ok([...checked.resolvedBindings].filter(([node]) => node.name === name)
      .every(([, symbol]) => symbol === declaration[1]), name + ' binding identity');
  }
});

test('uninitialized class Record and readonly collection declarations keep first-write identities', () => {
  const checked = parity(`class Item { value?: string; }
  function f(input: Record<string, string>[] | null): void {
    let item: Item; item = {value: "ready"};
    let labels: Record<string, string>; labels = {name: "label"};
    let rows: readonly Record<string, string>[]; rows = input ?? [labels];
    if (item.value !== undefined) { let text = item.value; }
    if (labels.name !== undefined) { let text = labels.name; }
    let selected = rows.find((row): boolean => row.name !== undefined);
  }`);
  for (const name of ['item', 'labels', 'rows']) {
    const declaration = [...checked.selections.declarations].find(([node]) =>
      node instanceof ast.VariableDeclaration && node.name === name);
    assert.equal(declaration[0].initializer, null);
    assert.ok([...checked.resolvedBindings].filter(([node]) => node.name === name)
      .every(([, symbol]) => symbol === declaration[1]));
  }
  assert.ok([...checked.declaredReadTypes].some(([node, storage]) =>
    node instanceof ast.MemberAccessExpr && storage instanceof types.TypeNullable
      && checked.typeMap.get(node) instanceof types.TypeString));
});

test('for header Record flow and coalescing callback selections match frozen occurrence coordinates', () => {
  parity(`function f(labels: Record<string, string>, input: readonly string[] | null): void {
    let keys: readonly string[]; keys = input ?? Object.keys(labels);
    for (let index = 0; index < keys.length; index += 1) {
      let key = keys[index]; let value = labels[key] ?? "fallback";
      keys.filter((entry): boolean => entry === value);
    }
  }`);
});

test('unbraced branches retain exact delayed binding selections and readonly coalescing facts', () => {
  const checked = parity(`function f(flag: boolean, labels: Record<string, string>, input: string[] | null): void {
    let rows: readonly string[]; if (flag) rows = input ?? ["fallback"]; else rows = Object.keys(labels);
    let text: string; if (labels.name !== undefined) text = labels.name; else text = "missing";
    for (let index = 0; index < rows.length; index += 1)
      if (flag) if (index === 0) rows.find((value): boolean => value === text); else rows.join(";");
  }`);
  for (const name of ['rows', 'text', 'index']) {
    const declaration = [...checked.selections.declarations].find(([node]) =>
      node instanceof ast.VariableDeclaration && node.name === name);
    assert.ok(declaration);
    assert.ok([...checked.resolvedBindings].filter(([node]) => node.name === name)
      .every(([, symbol]) => symbol === declaration[1]));
  }
});

test('hex loop and computed-key occurrences retain actual binding and storage selection identities', () => {
  parity(`function f(labels: Record<string, string>, input: number[] | null): void {
    let rows: readonly number[]; rows = input ?? [0x2000, 0x1000000000000081];
    let key = String(0x2000); labels[key] = "ready";
    for (let index = 0x0; index < 0x2; index += 0x1)
      if (labels[key] !== undefined) rows.find((value): boolean => value > 0x1);
  }`);
});

test('namespace integration publishes exact IDs with readonly Record and nullable argument occurrences', () => {
  const checked = parity(`function nullable(): number | null { return null; }
  function f(input: number[] | null, data: Record<string, unknown>): void {
    let rows: readonly number[] = input ?? [0x4, 0x9];
    let bound = Math.min(rows.length, Math.ceil(nullable() ?? 1.5));
    for (let index = 0; index < bound; index += 1)
      if (Array.isArray(data.items)) Math.sqrt(rows[index]);
    Math.floor(1.5); Math.abs(-0x2000); Math.max(0x1, 0x2); Math.round(0.5); Math.pow(0x2, 0x3);
  }`);
  const ids = [...checked.selections.intrinsics.values()].map(operation => operation.id);
  for (const id of ['Math.floor', 'Math.ceil', 'Math.sqrt', 'Math.abs', 'Math.min', 'Math.max',
    'Math.round', 'Math.pow', 'Array.isArray']) assert.equal(ids.filter(value => value === id).length, 1, id);
});

test('string predicates publish frozen IDs with namespace positions and refined storage occurrences', () => {
  const checked = parity(`function f(labels: Record<string, string>, input: readonly string[] | null): void {
    let rows: readonly string[] = input ?? ["alpha"];
    if (labels.name !== undefined) {
      let text = labels.name;
      text.startsWith(JSON.parse('"a"'), Math.max(0x0, 0x1));
      text.endsWith("a", Math.min(text.length, 0x5));
      rows.filter((value): boolean => value.includes(text, Math.floor(0.5)));
    }
  }`);
  const ids = [...checked.selections.intrinsics.values()].map(operation => operation.id);
  for (const id of ['String.prototype.startsWith', 'String.prototype.endsWith', 'String.prototype.includes',
    'Math.max', 'Math.min', 'Math.floor', 'Array.prototype.filter', 'JSON.parse'])
    assert.equal(ids.filter(value => value === id).length, 1, id);
});

test('same-spelled predicate fields and imports retain ordinary selected declaration objects', () => {
  const checked = parity(`import * as operations from "operations.deal";
  class Actions { startsWith: (text: string) => boolean; endsWith: (text: string) => boolean;
    includes: (text: string) => boolean; }
  function f(actions: Actions): void {
    actions.startsWith("x"); actions.endsWith("x"); actions.includes("x"); operations.includes("x");
  }`, {'operations.deal': 'export function includes(text: string): boolean { return true; }'});
  assert.equal(checked.selections.intrinsics.size, 0);
  assert.equal(checked.selections.callees.size, 4);
  assert.equal(checked.selections.members.size, 4);
});

test('array family cross-slice selections retain exact readonly callback and Record binding identities', () => {
  const checked = parity(`function f(input: readonly Record<string, string>[] | null): void {
    let rows: readonly Record<string, string>[] = input ?? [{name: "alpha"}];
    let names = rows.map((row, index, all): string => {
      let text = row.name ?? "missing";
      if (text.startsWith("a", Math.max(0x0, -0x1))) return text;
      return all[index].name ?? "missing";
    });
    names.some((text): boolean => text.includes("a", Math.floor(0.5)));
    names.every((text): boolean => text.endsWith("a", Math.min(text.length, 0x5)));
    names.findIndex((text): boolean => text === "alpha");
  }`);
  const ids = [...checked.selections.intrinsics.values()].map(operation => operation.id);
  for (const id of ['Array.prototype.map', 'Array.prototype.some', 'Array.prototype.every', 'Array.prototype.findIndex',
    'String.prototype.startsWith', 'String.prototype.includes', 'String.prototype.endsWith', 'Math.max', 'Math.min', 'Math.floor'])
    assert.equal(ids.filter(value => value === id).length, 1, id);
  const arrayParameters = [...checked.selections.declarations].filter(([node]) =>
    node instanceof ast.Parameter && node.name === 'all');
  assert.equal(arrayParameters.length, 1);
  const [parameter, symbol] = arrayParameters[0];
  assert.ok(symbol.type.readonly);
  for (const [node, selected] of checked.resolvedBindings) if (node.name === 'all') assert.equal(selected, symbol);
  assert.equal(checked.selections.declarations.get(parameter), symbol);
});

test('array family shorter callbacks and loop captures publish exact replacement symbols', () => {
  parity(`function f(): void {
    let callbacks: (() => number)[] = [];
    for (let index = 0x0; index < Math.min(0x3, 0x4); index += 1)
      callbacks.push((): number => index);
    let values = callbacks.map((callback): number => Math.pow(0x2, callback()));
    values.some((): boolean => true); values.every((value): boolean => value > 0);
    values.findIndex((value, index): boolean => value === index);
  }`);
});

test('string extraction publishes exact frozen occurrence maps and inferred result bindings', () => {
  const checked = parity(`function f(text: string, start: number, end: number): void {
    let one = text.substring(start); let two = text.substring(start, end);
    let tail = text.slice(start); let part = text.slice(start, end);
    let pieces = text.split(","); let readonlyPieces: readonly string[] = text.split("");
    let again = pieces[0].substring(0); readonlyPieces.join("|");
  }`);
  assert.deepEqual([...checked.selections.intrinsics.values()].map(operation => operation.id).sort(), [
    'String.prototype.substring', 'String.prototype.substring', 'String.prototype.substring',
    'String.prototype.slice', 'String.prototype.slice', 'String.prototype.split',
    'String.prototype.split', 'Array.prototype.join',
  ].sort());
  for (const name of ['one', 'two', 'tail', 'part', 'pieces', 'readonlyPieces', 'again']) {
    const declaration = [...checked.selections.declarations].find(([node]) =>
      node instanceof ast.VariableDeclaration && node.name === name);
    assert.ok(declaration, name);
    assert.ok([...checked.resolvedBindings].filter(([node]) => node.name === name)
      .every(([, symbol]) => symbol === declaration[1]), name + ' replacement identity');
  }
});

test('same-spelled extraction fields and imports remain ordinary selected callables', () => {
  const checked = parity(`import * as methods from "methods.deal";
  class Methods { substring: (n: number) => string; slice: (n: number) => string;
    split: (separator: string) => string[]; }
  function f(local: Methods): void {
    local.substring(0); local.slice(1); local.split(",");
    methods.substring(0); methods.slice(1); methods.split(",");
  }`, { 'methods.deal': `export function substring(n: number): string { return "x"; }
    export function slice(n: number): string { return "y"; }
    export function split(separator: string): string[] { return [separator]; }` });
  assert.equal(checked.selections.intrinsics.size, 0);
  assert.equal(checked.selections.callees.size, 6);
  assert.equal(checked.selections.members.size, 6);
});

test('extraction integration retains callback symbol identities and declared Record reads across all families', () => {
  const checked = parity(`function f(labels: Record<string, string>, input: string | null): void {
    let key = "name".substring(0x0);
    if (labels[key] !== undefined) {
      let words: readonly string[] = (input ?? labels[key]).split(",");
      let heads = words.map((word, index, all): string => all[index].substring(0x0, Math.min(0x2, word.length)));
      heads.some((word): boolean => word.startsWith("a"));
      heads.every((word): boolean => word.slice(-0x1).endsWith("a"));
      heads.findIndex((word): boolean => word.includes("b", Math.floor(0.5)));
    }
  }`);
  const ids = [...checked.selections.intrinsics.values()].map(operation => operation.id);
  for (const id of ['String.prototype.split', 'String.prototype.slice', 'Array.prototype.map', 'Array.prototype.some',
    'Array.prototype.every', 'Array.prototype.findIndex', 'Math.min', 'Math.floor']) assert.ok(ids.includes(id), id);
  const parameters = [...checked.selections.declarations].filter(([node]) => node instanceof ast.Parameter && node.name === 'all');
  assert.equal(parameters.length, 1);
  const symbol = parameters[0][1]; assert.ok(symbol.type.readonly);
  for (const [node, selected] of checked.resolvedBindings) if (node.name === 'all') assert.equal(selected, symbol);
});

test('extraction integration C-style loop captures retain exact split and computed key occurrences', () => {
  parity(`function f(labels: Record<string, string>): void {
    let key = "name".substring(0x0); let callbacks: (() => string)[] = [];
    if (labels[key] !== undefined) {
      let text = labels[key]; let parts: readonly string[] = text.split(",");
      for (let index = 0x0; index < Math.min(parts.length, 0x2); index += 1)
        callbacks.push((): string => parts[index].slice(0x1));
    }
    callbacks.map((callback): string => callback());
  }`);
});

test('never integration publishes actual imported callee declarations and result-only signatures', () => {
  const checked = parity(`import * as s from "support.deal";
  function read(input: readonly string[] | null): number {
    if (input === null) s.reject("missing");
    let words = input.map((word): string => word.substring(0x0, Math.min(0x2, word.length)));
    return words.findIndex((word): boolean => word.startsWith("a"));
  }
  function indirect(stop: (message: string) => never): number { return stop("indirect"); }`,
  {'support.deal': 'export function reject(message: string): never { throw {name: "STOP", message: message}; }'});
  const terminating = [...checked.typeMap].filter(([node, result]) =>
    node instanceof ast.CallExpr && result instanceof types.TypeNever);
  assert.equal(terminating.length, 2);
  for (const [call] of terminating) {
    assert.ok(checked.typeMap.get(call.callee).returnType instanceof types.TypeNever);
    assert.ok(checked.selections.callees.has(call));
  }
});

test('never integration delayed readonly storage and C-style termination preserve replacement identities', () => {
  parity(`import * as s from "support.deal";
  function read(input: readonly Record<string, string>[] | null): string {
    let rows: readonly Record<string, string>[];
    if (input === null) s.reject("missing"); else rows = input;
    return rows.map((row): string => (row.name ?? "missing").slice(0x1)).join(";");
  }
  function loop(): number { for (;;) { s.reject("loop"); break; } }`,
  {'support.deal': 'export function reject(message: string): never { throw {name: "STOP", message: message}; }'});
});

test('search case integration publishes canonical IDs and exact readonly callback and Record identities', () => {
  const checked = parity(`function f(input: readonly Record<string, string>[] | null): void {
    let rows: readonly Record<string, string>[] = input ?? [{name: "Alpha,BETA"}];
    let result = rows.map((row, index, all): string => {
      let text = row.name ?? "missing";
      text.toLowerCase().indexOf("a", Math.floor(0.5));
      text.toUpperCase().lastIndexOf("A", Math.min(text.length, 0x5));
      return (all[index].name ?? "missing").split(",").join(";");
    });
    result.some((text): boolean => text.indexOf("a") >= 0);
  }`);
  const ids = [...checked.selections.intrinsics.values()].map(operation => operation.id);
  for (const id of ['String.prototype.toLowerCase', 'String.prototype.toUpperCase', 'String.prototype.indexOf',
    'String.prototype.lastIndexOf', 'Array.prototype.map', 'Array.prototype.some', 'Math.min', 'Math.floor'])
    assert.ok(ids.includes(id), id);
  const parameters = [...checked.selections.declarations].filter(([node]) => node instanceof ast.Parameter && node.name === 'all');
  assert.equal(parameters.length, 1); const symbol = parameters[0][1]; assert.ok(symbol.type.readonly);
  for (const [node, selected] of checked.resolvedBindings) if (node.name === 'all') assert.equal(selected, symbol);
});

test('search case integration retains never guard delayed bindings and loop capture identities', () => {
  parity(`import * as support from "support.deal";
  function read(input: string | null): string {
    let words: readonly string[];
    if (input === null) support.reject(); else words = input.split(",");
    let callbacks: (() => number)[] = [];
    for (let index = 0x0; index < Math.min(words.length, 0x2); index += 1)
      callbacks.push((): number => words[index].toLowerCase().lastIndexOf("a", Math.max(index, 0x4)));
    return callbacks.map((callback): string => String(callback())).join(";");
  }`, {'support.deal': 'export function reject(): never { throw {name: "STOP", message: "missing"}; }'});
});

test('Array.from integration publishes exact readonly Record mapper identities and search case operations', () => {
  const checked = parity(`function f(input: readonly Record<string, string>[] | null): void {
    let rows: readonly Record<string, string>[] = input ?? [{name: "Alpha,BETA"}];
    let output = Array.from(rows, (row, index): string => {
      let text = row.name ?? "missing";
      text.toLowerCase().indexOf("a", Math.floor(0.5));
      text.toUpperCase().lastIndexOf("A", Math.min(text.length, 0x5));
      return text.split(",").map((word): string => word.substring(index)).join(";");
    }); Array.isArray(output);
  }`);
  const ids = [...checked.selections.intrinsics.values()].map(operation => operation.id);
  for (const id of ['Array.from', 'Array.isArray', 'Array.prototype.map', 'String.prototype.split',
    'String.prototype.toLowerCase', 'String.prototype.toUpperCase', 'String.prototype.indexOf', 'String.prototype.lastIndexOf'])
    assert.equal(ids.filter(value => value === id).length, 1, id);
  for (const name of ['row', 'index']) {
    const entries = [...checked.selections.declarations].filter(([node]) => node instanceof ast.Parameter && node.name === name);
    assert.equal(entries.length, 1);
    for (const [node, symbol] of checked.resolvedBindings) if (node.name === name) assert.equal(symbol, entries[0][1]);
  }
});

test('Array.from integration never-guard delayed declarations and C-style captures keep exact selections', () => {
  parity(`import * as support from "support.deal";
  function read(input: string | null): string {
    let words: readonly string[]; if (input === null) support.reject(); else words = input.split(",");
    let callbacks: (() => string)[] = [];
    for (let index = 0x0; index < Math.min(words.length, 0x2); index += 1)
      callbacks.push((): string => words[index].toUpperCase());
    return Array.from(callbacks, (callback, index): string => callback().slice(index)).join(";");
  }`, {'support.deal': 'export function reject(): never { throw {name: "STOP", message: "missing"}; }'});
});

test('copy search integration publishes exact array versus string selections and Record callback symbols', () => {
  const checked = parity(`function f(input: readonly Record<string, string>[] | null): void {
    let rows: readonly Record<string, string>[] = input ?? [{name: "Alpha"}];
    let copied = Array.from(rows, (row): Record<string, string> => row).slice(0x0, Math.min(rows.length, 0x2)).concat(rows);
    let names = copied.map((row): string => (row.name ?? "missing").toLowerCase().slice(0x1));
    names.includes("lpha", Math.floor(0.5)); names.indexOf("lpha"); "alpha".indexOf("a");
  }`);
  const ids = [...checked.selections.intrinsics.values()].map(operation => operation.id);
  for (const id of ['Array.from', 'Array.prototype.slice', 'Array.prototype.concat', 'Array.prototype.includes',
    'Array.prototype.indexOf', 'String.prototype.slice', 'String.prototype.indexOf', 'String.prototype.toLowerCase'])
    assert.equal(ids.filter(value => value === id).length, 1, id);
});

test('copy search integration delayed readonly bindings and loop captures retain copy result identities', () => {
  parity(`import * as support from "support.deal";
  function read(input: readonly string[] | null): string {
    let words: readonly string[]; if (input === null) support.reject(); else words = input;
    let callbacks: (() => string)[] = [];
    for (let index = 0x0; index < Math.min(words.length, 0x2); index += 1)
      callbacks.push((): string => words.slice(index).concat(["tail"]).join(";"));
    let rendered = Array.from(callbacks, (callback): string => callback().toLowerCase());
    rendered.includes("alpha;tail"); rendered.indexOf("alpha;tail");
    return rendered.join("|");
  }`, {'support.deal': 'export function reject(): never { throw {name: "STOP", message: "missing"}; }'});
});

test('publication copies occurrence maps without merging structurally equal keys', () => {
  const { CheckedSelections } = require('./src/checker/checked-selections.ets');
  const { IntrinsicOperation } = require('./src/checker/intrinsic-operation.ets');
  const span = ast.Span.synthetic('test.deal');
  const first = new ast.CallExpr(span, new ast.IdentifierExpr(span, 'f'), []);
  const second = new ast.CallExpr(span, new ast.IdentifierExpr(span, 'f'), []);
  const source = new Map([[first, IntrinsicOperation.CONSOLE_LOG], [second, IntrinsicOperation.CONSOLE_ERROR]]);
  const published = new CheckedSelections(source);
  source.clear();
  assert.equal(published.intrinsics.size, 2);
  assert.notEqual(published.intrinsics.get(first), published.intrinsics.get(second));
});
