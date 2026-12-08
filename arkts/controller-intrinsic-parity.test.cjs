const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');

const repo = path.resolve(__dirname, '..');
const classes = process.env.ARKTS_JVM_CLASSES || '/tmp/opencode/arkts-handoff-verify-m1j900jd/classes';
assert.ok(fs.existsSync(path.join(classes, 'deal/Main.class')), 'explicit frozen JVM classes required');
const commands = {
  jvm: ['java', '-cp', classes, 'deal.Main'],
  arkts: [process.execPath, path.join(__dirname, 'host-run.cjs')]
};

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

function parity(t, source, status, expectedOutput, prepare) {
  const directory = fs.mkdtempSync('/tmp/opencode/deal-controller-intrinsic-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  fs.mkdirSync(path.join(directory, 'src'));
  const entry = path.join(directory, 'src/main.deal');
  fs.writeFileSync(entry, source);
  const manifest = { languageVersion: '1.6', backend: 'js', moduleRoots: ['src'] };
  if (prepare) prepare(directory, manifest);
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify(manifest));
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  const results = {};
  for (const [side, command] of Object.entries(commands)) {
    fs.rmSync(output, { recursive: true, force: true });
    fs.rmSync(diagnostics, { force: true });
    const result = spawnSync(command[0], [...command.slice(1), 'compile', entry,
      '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics],
    { cwd: repo, encoding: 'utf8', timeout: 120000 });
    assert.equal(result.status, status, side + ': ' + result.stderr);
    results[side] = {
      diagnostics: fs.existsSync(diagnostics) ? fs.readFileSync(diagnostics).toString() : null,
      files: snapshot(output)
    };
    if (expectedOutput !== undefined) {
      const run = spawnSync(process.execPath, ['main.js'], {
        cwd: output, encoding: 'utf8', timeout: 120000,
        env: { ...process.env, DEAL_DIAGNOSTICS_JSON: '1' }
      });
      const expected = typeof expectedOutput === 'string'
        ? { status: 0, stdout: expectedOutput } : expectedOutput;
      assert.equal(run.status, expected.status, side + ': ' + run.stderr);
      assert.equal(run.stdout, expected.stdout, side + ' runtime');
      results[side].runtime = { status: run.status, stdout: run.stdout, stderr: run.stderr };
    }
  }
  assert.deepEqual(results.arkts.runtime, results.jvm.runtime, 'runtime bytes');
  assert.deepEqual(results.arkts.diagnostics, results.jvm.diagnostics, 'diagnostic bytes');
  assert.deepEqual(Object.keys(results.arkts.files).sort(), Object.keys(results.jvm.files).sort());
  for (const file of Object.keys(results.jvm.files)) {
    assert.equal(results.arkts.files[file].toString(), results.jvm.files[file].toString(), file + ' bytes');
  }
}

test('trim and string-array join preserve frozen artifacts/maps/runtime', t => {
  parity(t, `export function main(): void {
  let parts: string[] = [" a ".trim(), "b"];
  console.log(parts.join(";"));
}`, 0, 'a;b\n');
});

test('find and filter retain typed contextual callback signatures', t => {
  parity(t, `export function main(): void {
  let xs: number[] = [1, 2, 3];
  let found: number | undefined = xs.find((value): boolean => value === 2);
  let kept: number[] = xs.filter((value: number): boolean => value > 1);
  if (found !== undefined) { console.log(String(found)); }
  console.log(String(kept.length));
}`, 0, '2\n2\n');
});

test('callback evaluation, snapshot length, live replacement and short circuit match frozen runtime', t => {
  parity(t, `function receiver(xs: number[]): number[] { console.log("receiver"); return xs; }
function predicate(): (v: number, i: number, xs: number[]) => boolean {
  console.log("predicate");
  return (v: number, i: number, xs: number[]): boolean => {
    console.log(String(i) + ":" + String(v));
    if (i === 0) { xs[1] = 9; xs.push(7); }
    return v === 9;
  };
}
export function main(): void {
  let xs: number[] = [1, 2, 3];
  let found: number | undefined = receiver(xs).find(predicate());
  if (found !== undefined) { console.log(String(found)); }
  let ys: number[] = [1, 2, 3];
  let kept: number[] = receiver(ys).filter(predicate());
  console.log(String(kept.length));
}`, 0, 'receiver\npredicate\n0:1\n1:9\n9\nreceiver\npredicate\n0:1\n1:9\n2:3\n1\n');
});

test('declared shorter predicate retains its type and is adapted once', t => {
  parity(t, `function selected(v: string): boolean { return v.trim() !== ""; }
export function main(): void {
  let xs: string[] = ["", " x ", "y"];
  let predicate: (v: string) => boolean = selected;
  let kept: string[] = xs.filter(predicate);
  console.log(kept.join(";"));
  let found: string | undefined = xs.find(predicate);
  if (found !== undefined) { console.log(found); }
}`, 0, ' x ;y\n x \n');
});

test('nominal element types and typed callback array parameters survive chained intrinsics', t => {
  parity(t, `class Item { id: string; }
export function main(): void {
  let xs: Item[] = [{id:"a"}, {id:"b"}];
  let kept: Item[] = xs.filter((item: Item, index: number, all: Item[]): boolean => {
    console.log(String(all.length));
    return item.id === "b";
  });
  let found: Item | undefined = kept.find((item): boolean => item.id === "b");
  if (found !== undefined) { console.log("found"); }
  for (let item of kept) { console.log(item.id.trim()); }
}`, 0, '2\n2\nfound\nb\n');
});

test('parenthesized intrinsic callees preserve selected spans and artifacts', t => {
  parity(t, `export function main(): void {
  let xs: string[] = [" a ", "b"];
  let found: string | undefined = (xs.find)((x: string): boolean => x === "b");
  let kept: string[] = (xs.filter)((x: string): boolean => true);
  console.log((kept.join)(";"));
  console.log((" x ".trim)());
}`, 0, ' a ;b\nx\n');
});

test('empty and unmatched predicates return fresh empty arrays or undefined', t => {
  parity(t, `export function main(): void {
  let xs: string[] = [];
  let found: string | undefined = xs.find((x: string): boolean => true);
  let filtered: string[] = xs.filter((x: string): boolean => true);
  filtered.push("fresh");
  console.log(filtered.join(";"));
  console.log(String(xs.length));
  if (found === undefined) { console.log("absent"); }
}`, 0, 'fresh\n0\nabsent\n');
});

test('predicate exceptions stop iteration without swallowing the original failure', t => {
  parity(t, `export function main(): void {
  let xs: number[] = [1, 2, 3];
  try {
    xs.filter((x: number): boolean => {
      console.log(String(x));
      if (x === 2) { throw {name:"STOP",message:"predicate"}; }
      return true;
    });
  } catch (failure) { let error: Error = failure as Error; console.log(error.message); }
}`, 0, '1\n2\npredicate\n');
});

test('join evaluates receiver before separator, observing its mutations exactly once', t => {
  parity(t, `function receiver(xs: string[]): string[] { console.log("receiver"); return xs; }
function separator(xs: string[]): string { console.log("separator"); xs.push("b"); return ";"; }
export function main(): void {
  let xs: string[] = ["a"];
  console.log(receiver(xs).join(separator(xs)));
}`, 0, 'receiver\nseparator\na;b\n');
});

for (const method of ['find', 'filter']) {
  test(method + ' uncaught callback failure preserves exact runtime diagnostic bytes', t => {
    parity(t, `export function main(): void {
  let xs: number[] = [1, 2];
  xs.${method}((x: number, index: number): boolean => {
    console.log(String(index));
    throw {name:"STOP",message:"predicate"};
  });
}`, 0, { status: 1, stdout: '0\n' });
  });
}

test('current unchanged embedding controller is checker-admitted and emits with external layouts', t => {
  require('./host-loader.cjs');
  const { inspectProjectJson, compileProjectJson } = require('./src/project/compile.ets');
  const { stageControllerProbe } = require('./test-tools/controller-probe.cjs');
  const embeddingRoot = process.env.DEAL_EMBEDDING_ROOT
    || '/home/huawei/ohos/deal/embedding-demos/dependencies/deal-embedding';
  const uiRoot = process.env.DEAL_UI_ROOT
    || '/home/huawei/ohos/deal/embedding-demos/dependencies/deal-ui';
  const directory = fs.mkdtempSync('/tmp/opencode/deal-controller-probe-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const probe = stageControllerProbe(directory, embeddingRoot, uiRoot);
  assert.deepEqual(fs.readFileSync(probe.entry), fs.readFileSync(path.join(embeddingRoot, 'core/controller.deal')));
  assert.deepEqual(fs.readFileSync(path.join(directory, 'src/controller-mechanisms.d.deal')),
    fs.readFileSync(path.join(embeddingRoot, 'tools/controller-mechanisms.d.deal')));
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'jvm.json');
  const command = commands.jvm;
  const jvm = spawnSync(command[0], [...command.slice(1), 'compile', probe.entry,
    '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics],
  { cwd: repo, encoding: 'utf8', timeout: 120000 });
  assert.equal(jvm.status, 0, jvm.stderr);
  const input = probe.descriptor;
  const inspection = JSON.parse(inspectProjectJson(JSON.stringify(input)));
  assert.equal(inspection.internalError, null);
  assert.equal(inspection.diagnostics.status, 'accepted');
  assert.deepEqual(inspection.diagnostics.diagnostics, []);
  assert.deepEqual(inspection.diagnostics, JSON.parse(fs.readFileSync(diagnostics)));
  const compiled = JSON.parse(compileProjectJson(JSON.stringify(input)));
  assert.deepEqual(compiled.diagnostics.diagnostics, []);
  assert.equal(compiled.internalError, null);
  assert.deepEqual(compiled.diagnostics, JSON.parse(fs.readFileSync(diagnostics)));
  assert.deepEqual(compiled.modules.map(module => module.modulePath).sort(), ['main', 'ui.core']);
  for (const module of compiled.modules) {
    assert.ok(module.js.length > 0);
    assert.ok(module.mapJson.length > 0);
  }
});

for (const [name, body] of [
  ['find extraction', 'let xs: number[] = []; let f: unknown = xs.find;'],
  ['filter extraction', 'let xs: number[] = []; let f: unknown = xs.filter;'],
  ['trim extraction', 'let text: string = "x"; let f: unknown = text.trim;'],
  ['join extraction', 'let xs: string[] = []; let f: unknown = xs.join;'],
  ['join number receiver', 'let xs: number[] = []; xs.join(";");'],
  ['join wrong separator', 'let xs: string[] = []; xs.join(1);'],
  ['trim argument', '"x".trim(1);'],
  ['find arity', 'let xs: number[] = []; xs.find();'],
  ['predicate result', 'let xs: number[] = []; xs.filter((x: number): number => x);'],
  ['predicate parameter', 'let xs: number[] = []; xs.find((x: string): boolean => true);'],
  ['predicate array invariant', 'let xs: number[] = []; xs.find((x: number, i: number, all: unknown[]): boolean => true);'],
  ['predicate excessive arity', 'let xs: number[] = []; xs.filter((x: number, i: number, all: number[], extra: number): boolean => true);'],
  ['find optional result', 'let xs: number[] = []; let value: number = xs.find((x: number): boolean => true);'],
  ['filter result type', 'let xs: number[] = []; let values: string[] = xs.filter((x: number): boolean => true);'],
  ['predicate async', 'let xs: number[] = []; xs.find(async function(x: number): Promise<boolean> { return true; });']
]) {
  test(name + ' rejects with exact frozen diagnostics', t => {
    parity(t, 'export function main(): void { ' + body + ' }', 1);
  });
}
