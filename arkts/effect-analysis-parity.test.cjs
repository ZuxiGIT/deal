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
const { AllocationRoot, Dispatch, ElementStep, KeyStep, UnknownKind } = require('./src/amend/effect-facts.ets');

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
function access(p) {
  const root = p.root instanceof AllocationRoot
    ? `allocation:${coord(p.root.site)}@${p.root.context.map(coord).join(',')}` : coord(p.root);
  return [root, ...p.fields.map(step => step instanceof ElementStep ? 'element'
    : step instanceof KeyStep ? `key:${step.name}` : coord(step))].join('/');
}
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
  return { closure, program, check, root, actual };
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

test('a nominal return exposes its allocation and only the reference field it stores', () => {
  const { closure, root, program, check, actual } = parity(`class Row { value: number; }
    class State { current: Row; sequence: number; }
    function make(row: Row): State { return { sequence: Date.now(), current: row }; }`, 'make');
  const literal = root.body.statements[0].expr;
  const current = literal.properties[1];
  const field = program.statements[1].fields[0];
  const [returned] = actual.returns;
  assert.ok(returned.root instanceof AllocationRoot);
  assert.equal(returned.root.site, literal);
  assert.deepEqual(returned.root.context, []);
  assert.ok(actual.escapes.has(returned));
  assert.equal(check.selections.properties.get(current), field);
  const [occurrence] = closure.occurrencesTargeting(field).filter(item => item.kind === 'property');
  assert.equal(occurrence.node, current);
  assert.equal(occurrence.target, field);
  const alias = [...actual.aliases].find(fact => fact.at === current);
  assert.equal(alias.slot.root, returned.root);
  assert.deepEqual(alias.slot.fields, [field]);
  const [borrowed] = alias.targets;
  assert.equal(borrowed.root, root.params[0]);
  assert.ok(actual.escapes.has(borrowed));
  assert.equal(actual.escapes.size, 2);
  assert.equal(actual.writes.size, 0, 'initialization is not an explicit field write');
  assert.equal(actual.unknowns.size, 0);
});

test('a read still records its fresh slot when the initialized scalar has no origin', () => {
  const { root, program, actual } = parity(`class State { score: number; }
    function score(): number { let state: State = { score: 1 }; return state.score; }`, 'score');
  const slot = [...actual.reads].find(p => p.root instanceof AllocationRoot);
  assert.equal(slot.root.site, root.body.statements[0].initializer);
  assert.deepEqual(slot.fields, [program.statements[0].fields[0]]);
  for (const key of ['writes', 'escapes', 'returns', 'unknowns']) assert.equal(actual[key].size, 0, key);
});

test('nested call-site contexts separate allocations at the same checked literal', () => {
  const { root, program, actual } = parity(`class Row { value: number; } class State { current: Row; }
    function wrap(row: Row): State { return { current: row }; }
    function forward(row: Row): State { return wrap(row); }
    function run(row: Row, other: Row): number {
      let first = forward(row);
      let second = forward(other);
      let kept = first;
      second.current.value = 2;
      return kept.current.value;
    }`, 'run');
  const [first, second, kept] = root.body.statements;
  const literal = program.statements[2].body.statements[0].expr;
  const inner = program.statements[3].body.statements[0].expr;
  const variableAlias = node => [...actual.aliases].find(fact => fact.at === node);
  const [left] = variableAlias(first).targets;
  const [right] = variableAlias(second).targets;
  assert.notEqual(left.root, right.root);
  assert.equal(left.root.site, literal);
  assert.equal(right.root.site, literal);
  assert.deepEqual(left.root.context, [first.initializer, inner]);
  assert.deepEqual(right.root.context, [second.initializer, inner]);
  assert.deepEqual([...variableAlias(kept).targets], [left]);
  const [returned] = actual.returns;
  const [written] = actual.writes;
  const field = program.statements[0].fields[0];
  assert.deepEqual(returned.fields, [field]);
  assert.equal(returned.root, root.params[0]);
  assert.ok(actual.reads.has(returned));
  assert.deepEqual(written.fields, [field]);
  assert.equal(written.root, root.params[1]);
  assert.equal(actual.unknowns.size, 0);
});

test('fresh outer stores do not escape their new values; descendant writes retain borrowed identity', () => {
  const { root, program, actual } = parity(`class Row { value: number; } class State { current: Row; }
    function update(row: Row, replacement: Row): void {
      let state: State = { current: row };
      state.current = replacement;
      state.current.value = state.current.value + 1;
    }`, 'update');
  const literal = root.body.statements[0].initializer;
  const [outer, original, injected] = actual.writes;
  assert.ok(outer.root instanceof AllocationRoot);
  assert.equal(outer.root.site, literal);
  assert.deepEqual(outer.fields, [program.statements[1].fields[0]]);
  assert.equal(original.root, root.params[0]);
  assert.equal(injected.root, root.params[1]);
  assert.deepEqual(original.fields, [program.statements[0].fields[0]]);
  assert.deepEqual(injected.fields, original.fields);
  assert.ok(actual.reads.has(original));
  assert.ok(actual.reads.has(injected));
  assert.equal(actual.escapes.size, 0);
  assert.equal(actual.unknowns.size, 0);
});

test('a store into an already escaped fresh outer exposes its newly stored reference', () => {
  const { root, actual } = parity(`class Row { value: number; }
    class Fresh { current: Row; } class Borrowed { child: Fresh; }
    function publish(borrowed: Borrowed, old: Row, next: Row): void {
      let fresh: Fresh = { current: old };
      borrowed.child = fresh;
      fresh.current = next;
    }`, 'publish');
  const [borrowed, fresh] = actual.writes;
  assert.equal(borrowed.root, root.params[0]);
  assert.ok(fresh.root instanceof AllocationRoot);
  assert.deepEqual([...actual.escapes].map(p => p.root), [fresh.root, root.params[1], root.params[2]]);
  assert.equal(actual.unknowns.size, 0);
});

test('eager arithmetic and comparisons traverse operands but have no result origins', () => {
  const { program, actual } = parity(`class State { score: number; valid: boolean; } ${clock}
    function write(state: State, delta: number): void {
      state.score = -(state.score + clock()) * delta / 2 % 9 - 1;
      state.valid = (state.score <= delta) === (clock() > 0);
    }`, 'write');
  const [score, valid] = program.statements[0].fields;
  assert.deepEqual([...actual.writes].map(p => p.fields[0]), [score, valid]);
  assert.ok([...actual.reads].some(p => p.fields[0] === score));
  assert.equal(actual.calls.size, 2);
  assert.equal(actual.escapes.size, 0);
  assert.equal(actual.returns.size, 0);
  assert.equal(actual.unknowns.size, 0);
});

test('branch joins preserve each reaching alias without writing through a returned branch', () => {
  const { root, actual } = parity(`class Row { value: number; }
    function update(first: Row, second: Row, flag: boolean, early: boolean): Row {
      let chosen = first;
      if (flag) { if (early) { return first; } chosen = second; }
      chosen.value = 7;
      return chosen;
    }`, 'update');
  assert.equal(actual.unknowns.size, 0);
  assert.deepEqual(new Set([...actual.writes].filter(p => p.fields.length === 1).map(p => p.root)),
    new Set(root.params.slice(0, 2)));
  assert.deepEqual(new Set([...actual.returns].map(p => p.root)), new Set(root.params.slice(0, 2)));
});

test('an early return inside a branch cannot feed effects into its successor', () => {
  const { root, actual } = parity(`class Row { value: number; }
    function update(first: Row, second: Row, early: boolean): Row {
      let chosen = first;
      if (early) { chosen = second; return chosen; }
      chosen.value = 7;
      return chosen;
    }`, 'update');
  assert.equal(actual.unknowns.size, 0);
  assert.deepEqual([...actual.writes].filter(p => p.fields.length === 1).map(p => p.root), [root.params[0]]);
  assert.deepEqual(new Set([...actual.returns].map(p => p.root)), new Set(root.params.slice(0, 2)));
});

test('string iteration keeps element origins and early exits without losing loop effects', () => {
  const { root, actual } = parity(`function scan(text: string, stop: string): string {
      let found = "";
      for (let ch of text) {
        if (ch === stop) { return ch; }
        if (ch === "+" || ch === "-") { continue; }
        found = ch;
        if (!(ch === "0")) { break; }
      }
      return found;
    }`, 'scan');
  assert.equal(actual.unknowns.size, 0);
  assert.ok([...actual.reads].some(p => p.root === root.params[0] && p.fields[0] instanceof ElementStep));
  assert.ok([...actual.returns].some(p => p.root === root.params[0] && p.fields[0] instanceof ElementStep));
});

test('writes through a loop element retain the borrowed state origin', () => {
  const { root, actual } = parity(`class Row { value: number; } class State { rows: Row[]; }
    function update(state: State, stop: boolean): void {
      for (let row of state.rows) {
        if (stop) { break; }
        row.value = 7;
      }
    }`, 'update');
  assert.equal(actual.unknowns.size, 0);
  assert.equal(actual.writes.size, 1);
  const [write] = actual.writes;
  assert.equal(write.root, root.params[0]);
  assert.deepEqual(write.fields.map(step => step.name), ['rows', '[]', 'value']);
});

test('a loop carries heap writes into later iterations and keeps the zero-trip path', () => {
  const { root, actual } = parity(`class Row { value: number; } class State { current: Row; }
    function update(state: State, replacement: Row, again: boolean): void {
      while (again) {
        state.current.value = 7;
        state.current = replacement;
      }
      state.current.value = 9;
    }`, 'update');
  assert.equal(actual.unknowns.size, 0);
  assert.ok([...actual.writes].some(p => p.root === root.params[0] && p.fields.length === 2));
  assert.ok([...actual.writes].some(p => p.root === root.params[1] && p.fields.length === 1));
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

function provenanceFanout(stages) {
  const steps = Array.from({ length: stages }, (_, i) => `let p${i + 1} = double(p${i});`).join('\n');
  return `class Node { left: Node; right: Node; stamp: number; }
    function double(node: Node): Node { node.left = node.right; return node.left; }
    function run(p0: Node): Node {
      p0.stamp = Date.now();
      ${steps}
      return p${stages};
    }`;
}

test('borrowed path fanout has exact seven-channel parity below the work limit', () => {
  const { actual } = parity(provenanceFanout(4), 'run');
  assert.equal(actual.returns.size, 16);
  assert.equal(actual.unknowns.size, 0);
});

test('aggregate provenance work is bounded before a clean eight-stage fanout completes', () => {
  const { closure, root, program } = checked(provenanceFanout(8), 'run');
  const actual = summarizeEffects(closure, file, root);
  assert.ok(actual.unknowns.size > 0);
  assert.ok([...actual.unknowns].every(u => u.kind === UnknownKind.ANALYSIS_LIMIT));
  assert.ok([...actual.writes].some(p => p.root === root.params[0] && p.fields[0] === program.statements[0].fields[2]));
  assert.ok([...actual.calls].some(c => c.intrinsic === IntrinsicOperation.DATE_NOW));
  assert.ok([...actual.calls].some(c => c.candidates[0] === program.statements[1]));
  assert.ok(actual.reads.size > 0 && actual.aliases.size > 0 && actual.escapes.size > 0);
  assert.equal(actual.returns.size, 0);
  const publishedTargets = [...actual.aliases].reduce((count, alias) => count + alias.targets.size, 0);
  assert.ok(publishedTargets < 32768, `copied ${publishedTargets} alias targets`);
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

test('an abrupt nominal initializer cuts off later fields and cannot return or escape the allocation', () => {
  const source = `class State { before: number; after: number; }
    class Product { last: number; middle: number; first: number; }
    function stop(error: Error): never { throw error; }
    function fail(error: Error): number { return stop(error); }
    function run(state: State, error: Error): Product {
      return { first: state.before = Date.now(), middle: fail(error), last: state.after = 2 };
    }`;
  const { closure, root, program } = checked(source, 'run');
  const literal = root.body.statements[0].expr;
  const actual = summarizeEffects(closure, file, root);
  assert.deepEqual([...actual.unknowns].map(u => [u.at, u.kind]), [[literal, UnknownKind.UNSUPPORTED]]);
  assert.deepEqual([...actual.writes].map(p => p.fields[0]), [program.statements[0].fields[0]]);
  assert.equal(actual.returns.size, 0);
  assert.deepEqual([...actual.escapes].map(p => p.root), [root.params[1]]);

  // Frozen JVM reaches no later initializer either, but still publishes the literal root.
  const frozen = oracle('run', source);
  const allocation = `allocation:${coord(literal)}@`;
  assert.ok(frozen.includes(`returns|${allocation}`));
  assert.ok(frozen.includes(`escapes|${allocation}`));
  assert.ok(frozen.includes(`aliases|${coord(literal)}|${allocation}|${allocation}`));
  assert.deepEqual(project(actual).filter(line => !line.startsWith('unknowns|')),
    frozen.filter(line => !line.includes(allocation)));
});

test('an abrupt eager operand cuts off the right operand and enclosing store', () => {
  const source = `class State { before: number; after: number; }
    function stop(error: Error): never { throw error; }
    function fail(error: Error): number { return stop(error); }
    function run(state: State, error: Error): void {
      state.after = ((state.before = Date.now()) + fail(error)) + (state.after = 2);
    }`;
  const { closure, root, program } = checked(source, 'run');
  const assignment = root.body.statements[0].expr;
  const actual = summarizeEffects(closure, file, root);
  assert.deepEqual([...actual.unknowns].map(u => [u.at, u.kind]), [
    [assignment.value.left, UnknownKind.UNSUPPORTED],
    [assignment.value, UnknownKind.UNSUPPORTED],
    [assignment, UnknownKind.UNSUPPORTED],
  ]);
  assert.deepEqual([...actual.writes].map(p => p.fields[0]), [program.statements[0].fields[0]]);
  assert.deepEqual([...actual.escapes].map(p => p.root), [root.params[1]]);
  const frozen = oracle('run', source);
  const divergent = `writes|${coord(root.params[0])}/${coord(program.statements[0].fields[1])}`;
  assert.ok(frozen.includes(divergent), 'frozen walker records the enclosing store');
  assert.deepEqual(project(actual).filter(line => !line.startsWith('unknowns|')),
    frozen.filter(line => line !== divergent));
});

test('an abrupt index operand marks the interrupted index and member accesses partial', () => {
  const source = `class Row { score: number; }
    function stop(error: Error): never { throw error; }
    function fail(row: Row, error: Error): number { row.score = Date.now(); return stop(error); }
    function run(rows: Row[], row: Row, error: Error): number {
      rows[fail(row, error)].score;
      row.score = 2;
      return row.score;
    }`;
  const { closure, root, program } = checked(source, 'run');
  const actual = summarizeEffects(closure, file, root);
  const member = root.body.statements[0].expr;
  const index = member.obj;
  const [field] = program.statements[0].fields;
  const elementPath = `${coord(root.params[0])}/element`;
  const scorePath = `${elementPath}/${coord(field)}`;
  const frozen = oracle('run', source);
  const divergent = [
    `aliases|${coord(index)}|${elementPath}|${elementPath}`,
    `reads|${elementPath}`,
    `reads|${scorePath}`,
  ];
  for (const fact of divergent) assert.ok(frozen.includes(fact), fact);
  assert.ok(frozen.every(line => !line.startsWith('unknowns|')));
  assert.deepEqual(project(actual).filter(line => !line.startsWith('unknowns|')),
    frozen.filter(line => !divergent.includes(line)));
  assert.deepEqual([...actual.unknowns].map(u => [u.at, u.kind]), [
    [index, UnknownKind.UNSUPPORTED],
    [member, UnknownKind.UNSUPPORTED],
  ]);
  const [write] = actual.writes;
  assert.equal(actual.writes.size, 1);
  assert.equal(write.root, root.params[1]);
  assert.deepEqual(write.fields, [field]);
  assert.deepEqual([...actual.escapes].map(p => p.root), [root.params[2]]);
  assert.equal(actual.returns.size, 0);
});

test('a callee that can return or throw preserves the caller successor', () => {
  const { root, actual } = parity(`class State { timestamp: number; }
    function maybe(flag: boolean, error: Error): void { if (flag) { return; } throw error; }
    function run(flag: boolean, error: Error, state: State): void {
      maybe(flag, error); state.timestamp = Date.now();
    }`, 'run');
  assert.equal(actual.unknowns.size, 0);
  assert.equal(actual.writes.size, 1);
  assert.equal([...actual.writes][0].root, root.params[2]);
});

test('a partial non-never callee does not hide a potentially reached caller successor', () => {
  const { closure, root, program } = checked(`class State { timestamp: number; }
    function maybe(error: Error): void { try { throw error; } catch (caught) { return; } throw error; }
    function run(error: Error, state: State): void { maybe(error); state.timestamp = Date.now(); }`, 'run');
  const actual = summarizeEffects(closure, file, root);
  assert.deepEqual([...actual.unknowns].map(u => [u.at, u.kind]), [
    [program.statements[1].body.statements[0], UnknownKind.UNSUPPORTED],
  ]);
  assert.equal(actual.writes.size, 1);
  assert.equal([...actual.writes][0].root, root.params[1]);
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
      try { if (flag) { Date.now(); } } catch (error) {} return timer.now();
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

test('checked scalar assertions preserve the operand origin and its read', () => {
  const { root, actual } = parity('function f(value: unknown): number { return value as number; }', 'f');
  const [returned] = actual.returns;
  assert.equal(returned.root, root.params[0]);
  assert.ok(actual.reads.has(returned));
  assert.ok(actual.escapes.has(returned));
  assert.equal(actual.unknowns.size, 0);
});

test('a checked dependency assertion preserves a returned alias and a placeholder invents no origin', () => {
  const { root, program, actual } = parity(`class Dependency { state: number; }
    function keep(dep: Dependency): Dependency { return dep; }
    function run(raw: unknown): number {
      let dep = keep(raw as Dependency);
      let placeholder = (undefined as unknown) as Dependency;
      return dep.state;
    }`, 'run');
  const [dep, placeholder] = root.body.statements;
  const operandAssertion = dep.initializer.args[0];
  const assertionAlias = [...actual.aliases].find(fact => fact.at === operandAssertion);
  assert.equal(assertionAlias.slot.root, root.params[0]);
  assert.ok([...actual.aliases].some(fact => fact.at === dep && fact.targets.has(assertionAlias.slot)));
  assert.ok(![...actual.aliases].some(fact => fact.at === placeholder || fact.at === placeholder.initializer));
  const [returned] = actual.returns;
  assert.equal(returned.root, root.params[0]);
  assert.deepEqual(returned.fields, [program.statements[0].fields[0]]);
  assert.ok(actual.reads.has(returned));
  assert.equal(actual.unknowns.size, 0);
});

test('an assertion with an abrupt operand preserves reached effects but has no result', () => {
  const source = `class Dependency { state: number; }
    function stop(error: Error): never { throw error; }
    function fail(error: Error): unknown { return stop(error); }
    function run(error: Error): Dependency { return fail(error) as Dependency; }`;
  const { closure, root } = checked(source, 'run');
  const actual = summarizeEffects(closure, file, root);
  assert.deepEqual([...actual.unknowns].map(u => [u.at, u.kind]), [
    [root.body.statements[0].expr, UnknownKind.UNSUPPORTED],
  ]);
  assert.deepEqual([...actual.escapes].map(p => p.root), [root.params[0]]);
  assert.equal(actual.returns.size, 0);
  assert.deepEqual(project(actual).filter(line => !line.startsWith('unknowns|')), oracle('run', source));
});

test('a checked nullable scalar narrowing branch preserves its origin', () => {
  const { root, actual } = parity(`function f(value: number | null): number {
    if (value !== null) { return value; } return 0;
  }`, 'f');
  assert.equal(actual.unknowns.size, 0);
  assert.deepEqual([...actual.returns].map(p => p.root), [root.params[0]]);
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

test('literal, eager-operand, and assertion syntax edges are stamped before analysis', () => {
  const { closure, root } = checked(`class Product { value: number; revision: number; }
    function make(raw: unknown): Product {
      return { value: -(raw as number) + Date.now(), revision: 1 };
    }`, 'make');
  const literal = root.body.statements[0].expr;
  const [property, revision] = literal.properties;
  const binary = property.value;
  const unary = binary.left;
  const assertion = unary.expr;
  const clean = project(summarizeEffects(closure, file, root));
  for (const [node, key, replacement] of [
    [literal, 'properties', [revision, property]],
    [property, 'key', revision.value],
    [property, 'name', revision.name],
    [property, 'value', revision.value],
    [binary, 'left', revision.value],
    [binary, 'op', ast.BinaryOp.COALESCE],
    [binary, 'right', revision.value],
    [binary.right.callee, 'field', 'other'],
    [binary.right.callee.obj, 'name', 'Other'],
    [unary, 'op', ast.UnaryOp.TYPEOF],
    [unary, 'expr', revision.value],
    [assertion, 'value', revision.value],
    [assertion, 'target', new ast.NamedType(assertion.target.span, 'number')],
  ]) {
    const original = node[key];
    node[key] = replacement;
    const actual = summarizeEffects(closure, file, root);
    assert.deepEqual(project(actual), [`unknowns|${coord(root)}|UNRESOLVED_TYPE`], `${coord(node)}.${key}`);
    node[key] = original;
    assert.deepEqual(project(summarizeEffects(closure, file, root)), clean);
  }
});

test('in-place member and binding selector edits invalidate the checked literal', () => {
  const { closure, root, program } = checked(`class Row { value: number; }
    class State { left: Row; right: Row; }
    class Box { r: Row; }
    function make(s: State): Box { return { r: s.left }; }`, 'make');
  const member = root.body.statements[0].expr.properties[0].value;
  const clean = summarizeEffects(closure, file, root);
  assert.ok([...clean.reads].some(p => p.fields[0] === program.statements[1].fields[0]));
  for (const [node, key, replacement] of [
    [member, 'field', 'right'],
    [member.obj, 'name', 'other'],
    [root.params[0], 'name', 'other'],
    [root.params[0].type, 'name', 'Box'],
    [root.returnType, 'name', 'Row'],
    [program.statements[1].fields[0], 'name', 'replaced'],
    [program.statements[1].fields[0].type, 'name', 'Box'],
    [program.statements[2], 'name', 'Other'],
  ]) {
    const original = node[key];
    node[key] = replacement;
    assert.deepEqual(project(summarizeEffects(closure, file, root)),
      [`unknowns|${coord(root)}|UNRESOLVED_TYPE`], `${coord(node)}.${key}`);
    node[key] = original;
  }
  assert.deepEqual(project(summarizeEffects(closure, file, root)), project(clean));
});

test('in-place edits to checked assertion targets and nested annotations invalidate provenance', () => {
  const { closure, root, program } = checked(`class A { x: number; } class B { x: number; }
    function read(raw: unknown): number {
      let callback: ((p: readonly A[]) => A | null) = raw as ((p: readonly A[]) => A | null);
      return (raw as A).x;
    }`, 'read');
  const [variable, returned] = root.body.statements;
  const simpleTarget = returned.expr.obj.target;
  const callbackTarget = variable.initializer.target;
  const [param] = callbackTarget.params;
  const array = param.type;
  const nullable = callbackTarget.returnType;
  const clean = summarizeEffects(closure, file, root);
  assert.ok([...clean.reads].some(p => p.fields[0] === program.statements[0].fields[0]));
  for (const [node, key, replacement] of [
    [simpleTarget, 'name', 'B'],
    [callbackTarget, 'isAsync', true],
    [callbackTarget, 'params', []],
    [param, 'type', simpleTarget],
    [array, 'elementType', simpleTarget],
    [array, 'readonly', false],
    [array.elementType, 'name', 'B'],
    [nullable, 'innerType', simpleTarget],
    [nullable, 'undefinedMember', true],
    [variable.typeAnnotation.returnType.innerType, 'name', 'B'],
  ]) {
    const original = node[key];
    node[key] = replacement;
    assert.deepEqual(project(summarizeEffects(closure, file, root)),
      [`unknowns|${coord(root)}|UNRESOLVED_TYPE`], `${coord(node)}.${key}`);
    node[key] = original;
  }
  assert.deepEqual(project(summarizeEffects(closure, file, root)), project(clean));
});

test('import syntax and borrowed provider declarations are checked before analysis', () => {
  const { closure, root, program } = checked(`import * as host from "host.d.deal";
    function run(raw: unknown): host.Dep { host.terminate(); return raw as host.Dep; }`, 'run',
  { 'host.d.deal': 'export class Dep {} export function terminate(): void;' });
  const provider = closure.programOf('host.d.deal').statements[1].declaration;
  const target = root.body.statements[1].expr.target;
  for (const [node, key, replacement] of [
    [program.statements[0], 'alias', 'other'],
    [program.statements[0], 'modulePath', 'other.d.deal'],
    [target, 'moduleName', 'other'],
    [target, 'typeName', 'Other'],
    [provider, 'name', 'other'],
    [provider.returnType, 'name', 'never'],
  ]) {
    const original = node[key];
    node[key] = replacement;
    assert.deepEqual(project(summarizeEffects(closure, file, root)),
      [`unknowns|${coord(root)}|UNRESOLVED_TYPE`], `${coord(node)}.${key}`);
    node[key] = original;
  }
});

test('lazy operators retain effects of the potentially reached right operand', () => {
  for (const source of [
    'function f(flag: boolean): boolean { return flag && Date.now() > 0; }',
    'function f(n: number | null): number { return n ?? Date.now(); }',
  ]) {
    const { actual } = parity(source, 'f');
    assert.equal(actual.unknowns.size, 0);
    assert.equal([...actual.calls][0].intrinsic, IntrinsicOperation.DATE_NOW);
  }
});

test('nonnominal object literals remain explicitly unsupported', () => {
  const { closure, root } = checked('function f(): Record<string, unknown> { return { ["time"]: Date.now() }; }', 'f');
  const actual = summarizeEffects(closure, file, root);
  assert.deepEqual([...actual.unknowns].map(u => [u.at, u.kind]), [
    [root.body.statements[0].expr, UnknownKind.UNSUPPORTED],
  ]);
  assert.equal(actual.calls.size, 0);
  assert.equal(actual.returns.size, 0);
});

test('invalid module shape and checker errors cannot produce an analysis input', () => {
  for (const source of ['let leaked = 1; function f(): number { return leaked; }',
    'function clock(): number { return Date.now(1); }']) {
    const { closure, diagnostics } = checkSource(source);
    assert.equal(closure, null);
    assert.ok(diagnostics.some(d => d.severity === 'error'));
  }
});
