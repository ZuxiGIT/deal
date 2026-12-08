const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const root = path.resolve(__dirname, '..');
const classes = frozenJvmClasses();
const work = fs.mkdtempSync('/tmp/opencode/deal-typed-record-');
process.once('exit', () => fs.rmSync(work, { recursive: true, force: true }));

function snapshot(directory) {
  const files = {};
  if (!fs.existsSync(directory)) return files;
  function walk(relative) {
    for (const entry of fs.readdirSync(path.join(directory, relative), { withFileTypes: true })) {
      const child = path.join(relative, entry.name);
      if (entry.isDirectory()) walk(child);
      else files[child] = fs.readFileSync(path.join(directory, child));
    }
  }
  walk('');
  return files;
}

function parity(name, source, status, stdout) {
  test(name, () => {
    const directory = path.join(work, name);
    fs.mkdirSync(path.join(directory, 'src'), { recursive: true });
    const entry = path.join(directory, 'src/main.deal');
    const output = path.join(directory, 'out');
    const diagnostics = path.join(directory, 'diagnostics.json');
    fs.writeFileSync(entry, source + '\n');
    fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({
      languageVersion: '1.6', backend: 'js', moduleRoots: ['src']
    }));
    const results = {};
    for (const side of ['jvm', 'arkts']) {
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });
      const args = ['compile', entry, '--backend', 'js', '--output', output,
        '--diagnostics-json', diagnostics];
      const compiled = side === 'jvm'
        ? spawnSync('java', ['-cp', classes, 'deal.Main', ...args], { cwd: root, encoding: 'utf8' })
        : spawnSync('node', ['arkts/host-run.cjs', ...args], { cwd: root, encoding: 'utf8' });
      assert.equal(compiled.error, undefined);
      assert.notEqual(compiled.status, 2, compiled.stderr);
      const runtime = compiled.status === 0
        ? spawnSync('node', ['main.js'], { cwd: output, encoding: 'utf8' }) : null;
      results[side] = {
        status: compiled.status,
        diagnostics: fs.existsSync(diagnostics) ? fs.readFileSync(diagnostics) : null,
        files: snapshot(output),
        runtime: runtime === null ? null : { status: runtime.status, stdout: runtime.stdout, stderr: runtime.stderr }
      };
    }
    assert.equal(results.jvm.status, status, results.jvm.diagnostics?.toString());
    assert.equal(results.arkts.status, results.jvm.status, results.arkts.diagnostics?.toString());
    assert.deepEqual(results.arkts.diagnostics, results.jvm.diagnostics, 'unnormalized diagnostic transport');
    assert.deepEqual(results.arkts.files, results.jvm.files, 'all emitted bytes, including source maps and runtime');
    assert.deepEqual(results.arkts.runtime, results.jvm.runtime, 'runtime behavior');
    if (stdout !== undefined) {
      assert.equal(results.arkts.runtime.status, 0);
      assert.equal(results.arkts.runtime.stdout, stdout);
    }
  });
}

parity('string-values', `
function identity(data: Record<string, string>): Record<string, string> { return data; }
export function main(): void {
  let data: Record<string, string> = { name: "Ada" };
  data.name = "Grace";
  let key: string = "extra";
  data[key] = "value";
  let value: string | undefined = identity(data)[key];
  console.log(value as string);
  console.log(data.absent === undefined ? "undefined" : "present");
}`, 0, 'value\nundefined\n');

parity('computed-literal', `export function main(): void {
  let key: string = "x";
  let data: Record<string, string> = { [key]: "ok" };
  console.log(data.x as string);
}`, 0, 'ok\n');

parity('json-context', `export function main(): void {
  let data: Record<string, string> = JSON.parse("{\\"name\\":\\"Ada\\"}");
  console.log(data.name as string);
  console.log(JSON.stringify(data) as string);
}`, 0, 'Ada\n{"name":"Ada"}\n');

parity('unknown-values', `class Item { name: string; }
function label(): string { return "callable"; }
export function main(): void {
  let item: Item = { name: "nominal" };
  let data: Record<string, unknown> = { number: 42, item: item, fn: label };
  console.log(String(data.number as number));
  console.log((data.item as Item).name);
  let fn = data.fn as () => string;
  console.log(fn());
}`, 0, '42\nnominal\ncallable\n');

for (const [name, body] of [
  ['invariant-to-unknown', 'let a: Record<string, string> = {}; let b: Record<string, unknown> = a;'],
  ['invariant-to-string', 'let a: Record<string, unknown> = {}; let b: Record<string, string> = a;'],
  ['literal-wrong-value', 'let a: Record<string, string> = { x: 1 };'],
  ['member-wrong-value', 'let a: Record<string, string> = {}; a.x = 1;'],
  ['index-wrong-value', 'let a: Record<string, string> = {}; a["x"] = undefined;'],
  ['read-is-optional', 'let a: Record<string, string> = {}; let s: string = a.x;'],
]) parity(name, `export function main(): void { ${body} }`, 1);

parity('narrowed-unknown-write', `function store(value: unknown): void {
  let data: Record<string, string> = {};
  if (typeof value === "string") { data.x = value; console.log(data.x as string); }
}
export function main(): void { store("checked"); }`, 0, 'checked\n');

parity('unnarrowed-unknown-write', `function store(value: unknown): void {
  let data: Record<string, string> = {};
  data.x = value;
}
export function main(): void { store("checked"); }`, 1);

parity('class-field-array-function-position', `class State { labels: Record<string, string>; }
function make(): Record<string, string> { return { title: "ready" }; }
export function main(): void {
  let state: State = { labels: make() };
  let list: Record<string, string>[] = [state.labels, { title: "next" }];
  let get: () => Record<string, string> = make;
  console.log(list[1].title as string);
  console.log(get().title as string);
}`, 0, 'next\nready\n');

parity('guarded-record-member', `export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  if (data.x !== undefined) { console.log(data.x); }
}`, 0, 'checked\n');

for (const [name, guard, read] of [
  ['literal-index', 'data["x"] !== undefined', 'data["x"]'],
  ['member-index-identity', 'data.x !== undefined', 'data["x"]'],
  ['index-member-identity', 'data["x"] !== undefined', 'data.x'],
  ['binding-index', 'data[key] !== undefined', 'data[key]'],
  ['typeof-property', 'typeof data[key] === "string"', 'data[key]'],
  ['negated-property', '!(data[key] === undefined)', 'data[key]'],
  ['short-circuit-property', 'data[key] !== undefined && data[key] === "checked"', 'data[key]'],
]) parity('guard-' + name, `export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  let key: string = "x";
  if (${guard}) { console.log(${read}); }
}`, 0, 'checked\n');

parity('guard-alias', `export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  const present = data.x !== undefined;
  const copied = present;
  if (copied) { console.log(data.x); }
}`, 0, 'checked\n');

for (const [name, effect] of [
  ['key-reassignment', 'key = "missing";'],
  ['call', 'noop();'],
  ['alias-write', 'alias.x = "changed";'],
  ['delete', 'delete alias.x;'],
  ['hasOwn-call', 'Object.hasOwn(data, "x");'],
]) parity('guard-invalidated-' + name, `function noop(): void {}
export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  let alias: Record<string, string> = data;
  let key: string = "x";
  if (data[key] !== undefined) { ${effect} console.log(data[key]); }
}`, 1);

parity('guard-invalidated-await', `async function pause(): Promise<void> {}
export async function main(): Promise<void> {
  let data: Record<string, string> = { x: "checked" };
  if (data.x !== undefined) { await pause(); console.log(data.x); }
}`, 1);

parity('guard-captured-key-mutation', `export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  let key: string = "x";
  const mutate = (): void => { key = "missing"; };
  if (data[key] !== undefined) { mutate(); console.log(data[key]); }
}`, 1);

parity('guard-shadowed-key', `export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  let key: string = "x";
  if (data[key] !== undefined) { let key: string = "missing"; console.log(data[key]); }
}`, 1);

parity('guard-alias-permanently-invalidated', `export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  const present = data.x !== undefined;
  data.x = "changed";
  if (present) { console.log(data.x); }
}`, 1);

parity('guard-wrong-branch', `export function main(): void {
  let data: Record<string, string> = {};
  if (data.x === undefined) { console.log(data.x); }
}`, 1);

parity('guard-presence-does-not-narrow', `export function main(): void {
  let data: Record<string, string> = {};
  if (Object.hasOwn(data, "x")) { console.log(data.x); }
}`, 1);

parity('guard-parameter-subject', `function read(data: Record<string, string>, key: string): void {
  if (data[key] !== undefined) { console.log(data[key]); }
}
export function main(): void { read({ x: "checked" }, "x"); }`, 0, 'checked\n');

parity('guard-unknown-typeof', `export function main(): void {
  let data: Record<string, unknown> = { x: "checked" };
  if (typeof data.x === "string") { console.log(data["x"]); }
}`, 0, 'checked\n');

parity('guard-array-subject', `export function main(): void {
  let values: (string | undefined)[] = ["checked"];
  let key: number = 0;
  if (values[key] !== undefined) { console.log(values[key]); }
}`, 0, 'checked\n');

parity('guard-class-subject', `class Item { value?: string; }
export function main(): void {
  let item: Item = { value: "checked" };
  if (item.value !== undefined) { console.log(item.value); }
}`, 0, 'checked\n');

parity('guard-nominal-property', `class Item { name: string; }
export function main(): void {
  let item: Item = { name: "checked" };
  let data: Record<string, unknown> = { x: item };
  if (data.x instanceof Item) { console.log(data.x.name); }
}`, 0, 'checked\n');

parity('guard-storage-write-not-refined', `export function main(): void {
  let data: Record<string, unknown> = { x: "checked" };
  if (typeof data.x === "string") { data.x = 1; }
  console.log(String(data.x as number));
}`, 0, '1\n');

parity('guard-ternary', `export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  console.log(data.x !== undefined ? data.x : "missing");
}`, 0, 'checked\n');

parity('guard-or-continuation', `function read(data: Record<string, string>): void {
  if (data.x === undefined || data.x === "skip") { return; }
  console.log(data.x);
}
export function main(): void { read({ x: "checked" }); }`, 0, 'checked\n');

parity('guard-loop-body', `export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  while (data.x !== undefined) { console.log(data.x); break; }
}`, 0, 'checked\n');

parity('guard-key-shadow-keeps-outer', `export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  let key: string = "x";
  if (data[key] !== undefined) {
    { let key: string = "other"; }
    console.log(data[key]);
  }
}`, 0, 'checked\n');

parity('guard-call-preserves-binding-runtime-check', `export function main(): void {
  let key: unknown = "x";
  let data: Record<string, string> = { x: "checked" };
  const mutate = (): void => { key = 1; };
  if (typeof key === "string") {
    mutate();
    try { let value = data[key]; }
    catch (error) { console.log("invalid key"); }
  }
}`, 0, 'invalid key\n');

for (const [name, body] of [
  ['receiver-shadow', 'if (data.x !== undefined) { let data: Record<string, string> = {}; console.log(data.x); }'],
  ['key-alias-not-same-identity', 'let other: string = key; if (data[key] !== undefined) { console.log(data[other]); }'],
  ['alias-call-invalidated', 'const yes = data.x !== undefined; noop(); if (yes) { console.log(data.x); }'],
  ['alias-key-invalidated', 'const yes = data[key] !== undefined; key = "other"; if (yes) { console.log(data[key]); }'],
  ['alias-false-branch', 'const yes = data.x !== undefined; if (!yes) { console.log(data.x); }'],
  ['condition-effect-order', 'if (data.x !== undefined && noopBoolean()) { console.log(data.x); }'],
  ['loop-entry-invalidates-property', 'if (data.x !== undefined) { while (noopBoolean()) { console.log(data.x); } }'],
  ['property-refinement-not-captured', 'if (data.x !== undefined) { const later = (): void => { console.log(data.x); }; }'],
  ['typed-write-still-invariant', 'if (data.x !== undefined) { let wide: Record<string, unknown> = data; }'],
]) parity('guard-reject-' + name, `function noop(): void {}
function noopBoolean(): boolean { return true; }
export function main(): void {
  let data: Record<string, string> = { x: "checked" };
  let key: string = "x";
  ${body}
}`, 1);

for (const [effectName, effect] of [
  ['call', 'noop();'],
  ['write', 'data.x = "new";'],
]) {
  parity('unreachable-try-return-' + effectName, `function noop(): void {}
function read(data: Record<string, string>): void {
  if (data.x !== undefined) {
    try { return; ${effect} } catch (error) { console.log(data.x); }
  }
}
export function main(): void { read({ x: "checked" }); }`, 0, '');

  parity('unreachable-try-throw-' + effectName, `function noop(): void {}
function read(data: Record<string, string>): void {
  if (data.x !== undefined) {
    try { throw { name: "STOP", message: "stop" }; ${effect} }
    catch (error) { console.log(data.x); }
  }
}
export function main(): void { read({ x: "checked" }); }`, 0, 'checked\n');

  for (const [exitName, exit] of [
    ['return', 'return;'],
    ['throw', 'throw { name: "STOP", message: "stop" };'],
  ]) parity('unreachable-loop-' + exitName + '-' + effectName, `function noop(): void {}
function read(data: Record<string, string>): void {
  if (data.x !== undefined) {
    try { while (true) { ${exit} ${effect} break; } }
    catch (error) { console.log(data.x); }
  }
}
export function main(): void { read({ x: "checked" }); }`, 0, exitName === 'throw' ? 'checked\n' : '');
}

parity('unreachable-forof-return-call', `function noop(): void {}
function read(data: Record<string, string>): void {
  if (data.x !== undefined) {
    try { for (let item of ["one"]) { return; noop(); continue; } }
    catch (error) { console.log(data.x); }
  }
}
export function main(): void { read({ x: "checked" }); }`, 0, '');

parity('unreachable-still-checked', `function read(data: Record<string, string>): void {
  if (data.x !== undefined) {
    try { return; data.x = 1; } catch (error) { console.log(data.x); }
  }
}
export function main(): void { read({ x: "checked" }); }`, 1);

parity('unreachable-does-not-refine-next-unreachable', `function read(data: Record<string, string>): void {
  return;
  if (data.x === undefined) { return; }
  console.log(data.x);
}
export function main(): void { read({ x: "checked" }); }`, 1);

parity('record-assignment-context', `export function main(): void {
  let data: Record<string, string> = {};
  data = { updated: "yes" };
  console.log(data.updated as string);
}`, 0, 'yes\n');

parity('json-string-value-rejection', `export function main(): void {
  try { let data: Record<string, string> = JSON.parse("{\\\"x\\\":1}"); }
  catch (error) { console.log("invalid"); }
}`, 0, 'invalid\n');

parity('descriptor-invariance-at-assertion', `function inspect(opaque: unknown): void {
  try { let wrong = opaque as Record<string, unknown>; }
  catch (error) { console.log("invariant"); }
}
export function main(): void {
  let data: Record<string, string> = { x: "typed" };
  inspect(data);
}`, 0, 'invariant\n');

for (const value of ['number', 'Item', 'boolean']) {
  parity('unsupported-' + value, `class Item { name: string; }
export function main(): void { let data: Record<string, ${value}> = {}; }`, 1);
}

parity('presence-key-order', `export function main(): void {
  let data: Record<string, unknown> = { z: undefined, "10": "ten", "2": "two", a: null };
  for (let key of Object.keys(data)) { console.log(key); }
  console.log(Object.hasOwn(data, "z") ? "true" : "false");
  delete data.z;
  console.log(Object.hasOwn(data, "z") ? "true" : "false");
  console.log(JSON.stringify(data) as string);
}`, 0, '2\n10\nz\na\ntrue\nfalse\n{"2":"two","10":"ten","a":null}\n');

parity('typed-keys', `export function main(): void {
  let data: Record<string, string> = { name: "Ada" };
  for (let key of Object.keys(data)) { console.log(key); }
}`, 0, 'name\n');
