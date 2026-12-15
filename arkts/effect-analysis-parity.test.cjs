const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
require('./host-loader.cjs');
const ast = require('./src/ast/nodes.ets');
const { SuppliedSourceClosure } = require('./src/project/supplied-source-closure.ets');
const { IntrinsicOperation } = require('./src/checker/intrinsic-operation.ets');
const { summarizeEffects } = require('./src/amend/effect-analysis.ets');
const { Dispatch, UnknownKind } = require('./src/amend/effect-facts.ets');

let cp;
function oracle(root, source) {
  if (cp === undefined) {
    const classes = frozenJvmClasses();
    const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-effect-oracle-'));
    process.once('exit', () => fs.rmSync(work, { recursive: true, force: true }));
    const output = path.join(work, 'classes');
    const empty = path.join(work, 'empty');
    fs.mkdirSync(output);
    fs.mkdirSync(empty);
    const compiled = spawnSync('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty,
      '-cp', classes, '-d', output, path.join(__dirname, 'test-tools/EffectAnalysisOracle.java')],
    { encoding: 'utf8' });
    assert.equal(compiled.status, 0, compiled.stderr);
    cp = [output, classes].join(path.delimiter);
  }
  const result = spawnSync('java', ['-cp', cp, 'deal.arkts.test.EffectAnalysisOracle', root, source],
    { encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  return result.stdout.split('\n').filter(Boolean);
}

const file = 'main.deal';
function checkSource(source, imports = {}) {
  const sources = new Map([[file, source], ...Object.entries(imports)]);
  const targets = new Map([...sources.keys()].map(name => [name, new Map()]));
  for (const name of Object.keys(imports)) targets.get(file).set(name, name);
  return SuppliedSourceClosure.check(sources, targets);
}
function checked(source, name, imports) {
  const { closure, diagnostics } = checkSource(source, imports);
  assert.deepEqual(diagnostics, []);
  assert.ok(closure);
  const { program, checked: check } = closure.moduleOf(file);
  const root = program.statements.find(node => node instanceof ast.FunctionDeclaration && node.name === name);
  assert.ok(root, name);
  return { closure, program, check, root };
}

// Compare all seven channels as sets. Coordinates bridge independent frontend
// objects; exact object identities are asserted separately below.
const coord = node => `${node.constructor.name}@${node.span.file}:${node.span.startScalarOffset}:${node.span.endScalarOffset}`;
const access = p => [coord(p.root), ...p.fields.map(coord)].join('/');
function project(summary) {
  const lines = [];
  for (const key of ['reads', 'writes', 'escapes', 'returns']) {
    for (const p of summary[key]) lines.push(`${key}|${access(p)}`);
  }
  for (const a of summary.aliases) {
    lines.push(`aliases|${coord(a.at)}|${access(a.slot)}|${[...a.targets].map(access).sort().join(',')}`);
  }
  for (const u of summary.unknowns) lines.push(`unknowns|${coord(u.at)}|${UnknownKind[u.kind]}`);
  for (const c of summary.calls) {
    lines.push(`calls|${Dispatch[c.dispatch]}|${c.complete}|${c.intrinsic?.id ?? ''}|${c.candidates.map(coord).sort().join(',')}`);
  }
  return lines.sort();
}
function parity(source, name) {
  const { closure, program, check, root } = checked(source, name);
  const actual = summarizeEffects(closure, file, root);
  assert.deepEqual(project(actual), oracle(name, source));
  return { program, check, root, actual };
}

const clock = 'function clock(): number { return Date.now(); }';

test('Date.now is a complete memory summary, not a determinism proof', () => {
  const { check, root, actual } = parity(clock, 'clock');
  const call = root.body.statements[0].expr;
  assert.equal(check.selections.intrinsics.get(call), IntrinsicOperation.DATE_NOW);
  assert.equal(actual.calls.size, 1);
  const [target] = actual.calls;
  assert.equal(target.intrinsic, IntrinsicOperation.DATE_NOW);
  assert.equal(target.complete, true);
  for (const key of ['reads', 'writes', 'escapes', 'returns', 'aliases', 'unknowns']) {
    assert.equal(actual[key].size, 0, key);
  }
});

for (const value of ['1', 'Date.now()', 'clock()']) test(`exact state field write from ${value}`, () => {
  const { program, root, actual } = parity(`class State { timestamp: number; } ${clock}
    function stamp(state: State): void { state.timestamp = ${value}; }`, 'stamp');
  assert.equal(actual.unknowns.size, 0);
  assert.equal(actual.writes.size, 1);
  const [written] = actual.writes;
  assert.equal(written.root, root.params[0]);
  assert.equal(written.fields.length, 1);
  assert.equal(written.fields[0], program.statements[0].fields[0]);
  assert.equal(actual.escapes.size, 0);
  if (value === 'clock()') {
    const direct = [...actual.calls].find(target => target.dispatch === Dispatch.STATIC);
    assert.equal(direct.candidates[0], program.statements[1]);
  }
});

test('direct call substitutes actual parameter origins; same-spelled fields stay distinct', () => {
  const { program, root, actual } = parity(`class First { timestamp: number; }
    class Second { timestamp: number; }
    function helper(state: First): void { state.timestamp = 1; }
    function stamp(state: First, other: Second): void { helper(state); other.timestamp = 2; }`, 'stamp');
  assert.equal(actual.unknowns.size, 0);
  const writes = [...actual.writes];
  assert.equal(writes.length, 2);
  assert.equal(writes[0].root, root.params[0]);
  assert.equal(writes[0].fields[0], program.statements[0].fields[0]);
  assert.notEqual(writes[0].root, program.statements[2].params[0]);
  assert.equal(writes[1].root, root.params[1]);
  assert.equal(writes[1].fields[0], program.statements[1].fields[0]);
});

test('callable field retains exact dynamic candidate, unresolved call, and escaping origins', () => {
  const { program, root, actual } = parity(`class Timer { now: (timer: Timer) => number; }
    function tick(timer: Timer): number { return timer.now(timer); }`, 'tick');
  const [target] = actual.calls;
  assert.equal(actual.calls.size, 1);
  assert.equal(target.dispatch, Dispatch.DYNAMIC);
  assert.equal(target.complete, false);
  assert.equal(target.intrinsic, null);
  assert.equal(target.candidates[0], program.statements[0].fields[0]);
  const [unknown] = actual.unknowns;
  assert.equal(actual.unknowns.size, 1);
  assert.equal(unknown.at, root.body.statements[0].expr);
  assert.equal(unknown.kind, UnknownKind.UNRESOLVED_CALL);
  assert.equal(actual.escapes.size, 2);
});

test('straight-line bindings preserve aliases, returned origins, and abrupt lexical returns', () => {
  const { root, actual } = parity(`class Row { value: number; }
    function f(row: Row): Row { let alias = row; { return alias; } row.value = 2; }`, 'f');
  assert.equal(actual.unknowns.size, 0);
  assert.equal(actual.writes.size, 0);
  const [returned] = actual.returns;
  assert.equal(returned.root, root.params[0]);
  assert.ok(actual.escapes.has(returned));
});

test('a borrowed field store retains prior slot origins and the newly stored alias', () => {
  const { root, actual } = parity(`class Row { value: number; } class State { current: Row; }
    function update(state: State, row: Row): void { state.current = row; state.current.value = 1; }`, 'update');
  assert.equal(actual.unknowns.size, 0);
  assert.equal(actual.writes.size, 3);
  assert.ok([...actual.writes].some(path => path.root === root.params[0] && path.fields.length === 2));
  assert.ok([...actual.writes].some(path => path.root === root.params[1] && path.fields.length === 1));
  assert.ok([...actual.escapes].some(path => path.root === root.params[1] && path.fields.length === 0));
});

test('mutating recursion keeps the selected call, writes, and the analysis-limit unknown', () => {
  const { root, actual } = parity(`class State { timestamp: number; }
    function repeat(state: State): void { state.timestamp = 1; repeat(state); }`, 'repeat');
  const [target] = actual.calls;
  assert.equal(target.candidates[0], root);
  assert.equal(actual.writes.size, 1);
  assert.deepEqual([...actual.unknowns].map(u => [u.at, u.kind]), [[root, UnknownKind.ANALYSIS_LIMIT]]);
});

test('nested blocks across local calls reach a combined analysis limit rather than exhausting the stack', () => {
  const chain = (count, blocks) => Array.from({ length: count }, (_, i) => {
    const body = i + 1 < count ? `step${i + 1}();` : 'Date.now();';
    return `function step${i}(): void { ${'{'.repeat(blocks)}${body}${'}'.repeat(blocks)} }`;
  }).join('\n');
  for (const [count, blocks] of [[31, 400], [31, 16]]) {
    const { closure, root } = checked(chain(count, blocks), 'step0');
    const actual = summarizeEffects(closure, file, root);
    assert.ok(actual.unknowns.size > 0);
    assert.ok([...actual.unknowns].every(u => u.kind === UnknownKind.ANALYSIS_LIMIT));
    assert.equal([...actual.calls].some(c => c.intrinsic === IntrinsicOperation.DATE_NOW), false);
    if (blocks === 16) assert.ok(actual.calls.size > 0, 'budget spans multiple calls');
  }
  const { actual } = parity(chain(8, 16), 'step0');
  assert.equal(actual.unknowns.size, 0);
  assert.ok([...actual.calls].some(c => c.intrinsic === IntrinsicOperation.DATE_NOW));
});

test('a local never body retains its earlier write and throw, not either caller successor', () => {
  const { program, root, actual } = parity(`class State { before: number; after: number; }
    function stop(state: State, error: Error): never { state.before = 1; throw error; state.after = 2; }
    function run(state: State, error: Error): void { stop(state, error); state.after = Date.now(); }`, 'run');
  const [written] = actual.writes;
  assert.equal(actual.writes.size, 1);
  assert.equal(written.root, root.params[0]);
  assert.equal(written.fields[0], program.statements[0].fields[0]);
  assert.equal(actual.calls.size, 1);
  assert.ok([...actual.escapes].some(p => p.root === root.params[1] && p.fields.length === 0));
  assert.equal(actual.returns.size, 0);
  assert.equal(actual.unknowns.size, 0);
});

test('an opaque never call retains its reached argument effects and unknown, but not successors', () => {
  const { closure, root, program } = checked(`class State { before: number; after: number; }
    function stop(halt: (n: number) => never, state: State): void {
      halt(state.before = Date.now()); state.after = 2;
    }`, 'stop');
  const actual = summarizeEffects(closure, file, root);
  const [written] = actual.writes;
  assert.equal(actual.writes.size, 1);
  assert.equal(written.root, root.params[1]);
  assert.equal(written.fields[0], program.statements[0].fields[0]);
  const [evaluated, halt] = actual.calls;
  assert.equal(actual.calls.size, 2);
  assert.equal(evaluated.intrinsic, IntrinsicOperation.DATE_NOW);
  assert.equal(halt.dispatch, Dispatch.DYNAMIC);
  assert.equal(halt.complete, false);
  assert.deepEqual(halt.candidates, [root.params[0]]);
  assert.deepEqual([...actual.unknowns].map(u => [u.at, u.kind]), [
    [root.body.statements[0].expr, UnknownKind.UNRESOLVED_CALL],
  ]);
});

test('a throwing argument preserves earlier evaluation and marks the JVM divergence partial', () => {
  const source = `class State { before: number; after: number; }
    function reject(error: Error): never { throw error; }
    function value(error: Error): number { return reject(error); }
    function consume(a: number, b: number, c: number): number { return c; }
    function run(state: State, error: Error): void {
      state.after = consume(state.before = Date.now(), value(error), state.after = 2);
    }`;
  const { closure, root, program } = checked(source, 'run');
  const actual = summarizeEffects(closure, file, root);
  const assignment = root.body.statements[0].expr;
  assert.deepEqual([...actual.unknowns].map(u => [u.at, u.kind]), [
    [assignment.value, UnknownKind.UNSUPPORTED],
    [assignment, UnknownKind.UNSUPPORTED],
  ]);
  // The frozen summary retains the enclosing call and store on this path.
  const frozen = oracle('run', source);
  assert.ok(frozen.includes(`calls|STATIC|true||${coord(program.statements[3])}`));
  assert.ok(frozen.includes(`writes|${coord(root.params[0])}/${coord(program.statements[0].fields[1])}`));
  assert.ok(frozen.every(line => !line.startsWith('unknowns|')));
  // The target address is evaluated, but only the first argument's store executes.
  assert.equal(actual.writes.size, 1);
  assert.equal([...actual.writes][0].fields[0], program.statements[0].fields[0]);
  assert.ok([...actual.reads].some(p => p.root === program.statements[3]));
  const [clock, value, reject] = actual.calls;
  assert.equal(actual.calls.size, 3);
  assert.equal(clock.intrinsic, IntrinsicOperation.DATE_NOW);
  assert.deepEqual(value.candidates, [program.statements[2]]);
  assert.deepEqual(reject.candidates, [program.statements[1]]);
  assert.equal(actual.returns.size, 0);
});

test('a partial non-never callee does not hide a potentially reached caller successor', () => {
  const { closure, root, program } = checked(`class State { timestamp: number; }
    function maybe(flag: boolean, error: Error): void { if (flag) { return; } throw error; }
    function run(flag: boolean, error: Error, state: State): void {
      maybe(flag, error); state.timestamp = Date.now();
    }`, 'run');
  const actual = summarizeEffects(closure, file, root);
  assert.deepEqual([...actual.unknowns].map(u => [u.at, u.kind]), [
    [program.statements[1].body.statements[0], UnknownKind.UNSUPPORTED],
  ]);
  assert.equal(actual.writes.size, 1);
  assert.equal([...actual.writes][0].root, root.params[2]);
});

test('an imported never declaration keeps its checked call target without analyzing the provider', () => {
  const { closure, root } = checked(`import * as host from "host.d.deal";
    class State { timestamp: number; }
    function stop(state: State): void { host.terminate(); state.timestamp = Date.now(); }`, 'stop',
    { 'host.d.deal': 'export function terminate(): never;' });
  const actual = summarizeEffects(closure, file, root);
  const [target] = actual.calls;
  assert.equal(actual.calls.size, 1);
  assert.equal(target.dispatch, Dispatch.STATIC);
  assert.deepEqual(target.candidates, [closure.programOf('host.d.deal').statements[0].declaration]);
  assert.ok([...actual.unknowns].some(u => u.at === root.body.statements[0].expr
    && u.kind === UnknownKind.UNRESOLVED_CALL));
  assert.equal(actual.writes.size, 0);
  assert.equal(actual.returns.size, 0);
});

test('unsupported reached nodes fail closed without erasing a subsequent dynamic call', () => {
  const { closure, root } = checked(`class Timer { now: () => number; }
    function run(timer: Timer, flag: boolean): number {
      if (flag) { Date.now(); } return timer.now();
    }`, 'run');
  const { unknowns } = summarizeEffects(closure, file, root);
  assert.deepEqual([...unknowns].map(u => [u.at, u.kind]), [
    [root.body.statements[0], UnknownKind.UNSUPPORTED],
    [root.body.statements[1].expr, UnknownKind.UNRESOLVED_CALL],
  ]);
});

test('a builtin Error parameter is a value; its synthetic fields are outside the exact-field slice', () => {
  const { root, actual } = parity('function keep(error: Error): Error { return error; }', 'keep');
  assert.equal(actual.unknowns.size, 0);
  assert.equal([...actual.returns][0].root, root.params[0]);
  const field = checked('function name(error: Error): string { return error.name; }', 'name');
  assert.deepEqual(field.check.diagnostics, []);
  const summary = summarizeEffects(field.closure, file, field.root);
  assert.deepEqual([...summary.unknowns].map(u => [u.at, u.kind]), [
    [field.root.body.statements[0].expr, UnknownKind.UNSUPPORTED],
  ]);
});

test('contextual assertions and narrowing control flow remain explicitly unsupported', () => {
  for (const [source, select] of [
    ['function f(value: unknown): number { return value as number; }', root => root.body.statements[0].expr],
    ['function f(value: number | null): number { if (value !== null) { return value; } return 0; }',
      root => root.body.statements[0]],
  ]) {
    const { closure, root } = checked(source, 'f');
    const summary = summarizeEffects(closure, file, root);
    assert.deepEqual([...summary.unknowns].map(u => [u.at, u.kind]), [[select(root), UnknownKind.UNSUPPORTED]]);
  }
});

test('a same-spelled, foreign root cannot acquire a complete summary', () => {
  const valid = checked(clock, 'clock');
  const foreign = checked(clock, 'clock');
  const summary = summarizeEffects(valid.closure, file, foreign.root);
  assert.deepEqual([...summary.unknowns].map(u => [u.at, u.kind]), [[foreign.root, UnknownKind.UNRESOLVED_TYPE]]);
});

test('mutated checked syntax cannot suppress original effects behind a foreign return', () => {
  const { closure, root } = checked('function stamp(): void { Date.now(); }', 'stamp');
  const foreign = checked('function stamp(): void { return; }', 'stamp').root.body.statements[0];
  const before = summarizeEffects(closure, file, root);
  assert.equal(before.unknowns.size, 0);
  assert.equal(before.calls.size, 1);
  root.body.statements.unshift(foreign);
  assert.equal(closure.programOf(file).statements[0].body.statements[0], foreign);
  const rejected = summarizeEffects(closure, file, root);
  assert.deepEqual([...rejected.unknowns].map(u => [u.at, u.kind]), [[root, UnknownKind.UNRESOLVED_TYPE]]);
  assert.equal(rejected.calls.size, 0);
  root.body.statements.shift();
  assert.deepEqual(project(summarizeEffects(closure, file, root)), project(before));
});

test('checked array edges are matched in order, even after child effects would be skipped', () => {
  const { closure, root } = checked('function stamp(): void { Date.now(); return; }', 'stamp');
  root.body.statements.reverse();
  const summary = summarizeEffects(closure, file, root);
  assert.deepEqual([...summary.unknowns].map(u => [u.at, u.kind]), [[root, UnknownKind.UNRESOLVED_TYPE]]);
});

test('invalid module shape and checker errors cannot produce an analysis input', () => {
  for (const source of ['let leaked = 1; function f(): number { return leaked; }',
    'function clock(): number { return Date.now(1); }']) {
    const { closure, diagnostics } = checkSource(source);
    assert.equal(closure, null);
    assert.ok(diagnostics.some(d => d.severity === 'error'));
  }
});
