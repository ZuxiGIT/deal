const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const root = path.resolve(__dirname, '..');
const classes = frozenJvmClasses();
function invoke(command, args) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024, timeout: 120000 });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function artifacts(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true })
    .filter(file => fs.statSync(path.join(directory, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(directory, file), 'utf8')]));
}
const cases = {
  'assigned-before-read': ['let x: number; x = 4; console.log(String(x));', '4\n'],
  'address-unassigned-array-receiver': ['let xs: number[]; xs[0] = 2;', null],
  'address-unassigned-array-key': ['let xs: number[] = []; let i: number; xs[i] = 2;', null],
  'address-unassigned-call-receiver': ['let f: () => number[]; f()[0] = 2;', null],
  'address-unassigned-delete-receiver': ['let r: Record<string, unknown>; delete r["n"];', null],
  'address-compound-unassigned-receiver': ['let xs: number[]; xs[0] += 2;', null],
  'address-update-unassigned-key': ['let xs: number[] = [1]; let i: number; xs[i]++;', null],
  'address-member-unassigned-receiver': ['let r: Record<string, unknown>; r.n = 2;', null],
  'address-nested-index-unassigned-receiver': ['let xs: number[][]; xs[0][0] = 2;', null],
  'address-nested-member-unassigned-receiver': ['let rs: Record<string, unknown>[]; rs[0].n = 2;', null],
  'address-nested-call-key-unassigned-callee': ['let xs: number[] = []; let f: () => number; xs[f()] = 2;', null],
  'address-receiver-key-rhs-diagnostic-order': ['let xs: number[]; let i: number; let value: number; xs[i] = value;', null],
  'address-assignment-before-compound-update': ['let xs: number[]; xs = [1]; let i: number; i = 0; xs[i] = 2; xs[i] += 3; xs[i]++; console.log(String(xs[0]));', '6\n'],
  'address-key-assignment-precedes-rhs-read': ['let xs: number[] = []; let i: number; xs[i = 0] = i; console.log(String(xs[0]));', '0\n'],
  'address-call-evaluation-order': ['let xs: number[] = [1]; let trace = ""; const receiver = function(): number[] { trace += "r"; return xs; }; const key = function(): number { trace += "k"; return 0; }; const value = function(): number { trace += "v"; return 2; }; receiver()[key()] = value(); receiver()[key()] += value(); receiver()[key()]++; console.log(trace); console.log(String(xs[0]));', 'rkvrkvrk\n5\n'],
  'unused-uninitialized': ['let x: number;', ''],
  'read-before-assignment': ['let x: number; console.log(String(x));', null],
  'update-before-assignment': ['let x: number; x++;', null],
  'compound-before-assignment': ['let x: number; x += 1;', null],
  'compound-after-assignment': ['let x: number; x = 7; x += 2; x -= 1; x *= 3; x /= 2; x %= 5; console.log(String(x));', '2\n'],
  'compound-rhs-cannot-initialize-old-value': ['let x: number; x += (x = 1);', null],
  'compound-error-order-before-rhs': ['let x: number; let y: number; x += y;', null],
  'compound-branch-assigned': ['let x: number; if (true) { x = 1; } else { x = 2; } x += 3; console.log(String(x));', '4\n'],
  'compound-capture-before-assignment': ['let x: number; const f = function(): void { x += 1; }; x = 1;', null],
  'self-assignment-read': ['let x: number; x = x;', null],
  'missing-annotation': ['let x;', null],
  'const-uninitialized': ['const x: number;', null],
  'both-branches': ['let x: number; if (true) { x = 1; } else { x = 2; } console.log(String(x));', '1\n'],
  'missing-else': ['let x: number; if (true) { x = 1; } console.log(String(x));', null],
  'returning-branch': ['let x: number; if (false) { return; } else { x = 3; } console.log(String(x));', '3\n'],
  'unreachable-read': ['let x: number; return; console.log(String(x));', ''],
  'unreachable-assignment': ['let x: number; if (false) { return; x = 1; } console.log(String(x));', null],
  'shadow-assignment': ['let x: number; { let x: number; x = 3; } console.log(String(x));', null],
  'outer-assignment': ['let x: number; { x = 3; } console.log(String(x));', '3\n'],
  'while-zero-iterations': ['let x: number; while (false) { x = 3; } console.log(String(x));', null],
  'while-break-assignment': ['let x: number; while (true) { x = 3; break; } console.log(String(x));', '3\n'],
  'while-break-unassigned': ['let x: number; while (true) { if (true) { break; } x = 3; } console.log(String(x));', null],
  'for-zero-iterations': ['let x: number; for (let i = 0; i < 0; i++) { x = 3; } console.log(String(x));', null],
  'for-break-assignment': ['let x: number; for (;;) { x = 3; break; } console.log(String(x));', '3\n'],
  'for-update-continue-join': ['let x: number; for (let i = 0; i < 1; x++) { if (i === 0) { i++; continue; } x = 1; }', null],
  'for-update-assigned': ['let x: number; let i = 0; for (;i < 1;x++) { x = 2; i++; continue; }', ''],
  'for-uninitialized-condition-read': ['for (let i: number; i < 1; i++) {}', null],
  'for-uninitialized-assigned-body': ['for (let i: number; false;) { i = 1; console.log(String(i)); }', ''],
  'forof-zero-iterations': ['let x: number; for (const i of [1]) { x = i; } console.log(String(x));', null],
  'try-catch-entry': ['let x: number; try { x = 1; } catch (e) { console.log(String(x)); }', null],
  'try-both-paths': ['let x: number; try { x = 1; } catch (e) { x = 2; } console.log(String(x));', '1\n'],
  'try-catch-return': ['let x: number; try { x = 1; } catch (e) { return; } console.log(String(x));', '1\n'],
  'try-only-assigned': ['let x: number; try { x = 1; } catch (e) {} console.log(String(x));', null],
  'capture-unassigned': ['let x: number; const f = function(): number { return x; }; x = 1;', null],
  'capture-assigned': ['let x: number; x = 1; const f = function(): number { return x; }; console.log(String(f()));', '1\n'],
  'capture-write-unassigned': ['let x: number; const f = function(): void { x = 1; };', null],
  'capture-nested': ['let x: number; const f = function(): () => number { return function(): number { return x; }; };', null],
  'nested-write-cannot-assign-outer': ['let x: number; x = 1; const f = function(): void { let y: number; y = 2; }; f(); console.log(String(x));', '1\n'],
  'conditional-both-arms': ['let x: number; let y = true ? (x = 1) : (x = 2); console.log(String(x));', '1\n'],
  'conditional-one-arm': ['let x: number; let y = true ? (x = 1) : 2; console.log(String(x));', null],
  'short-circuit-skipped-assignment': ['let x: number; let y = false && ((x = 1) === 1); console.log(String(x));', null],
  'short-circuit-reaching-assignment': ['let x: number; if (true && ((x = 1) === 1)) { console.log(String(x)); }', '1\n'],
  'short-circuit-or-reaching': ['let x: number; if (false || ((x = 1) === 1)) {} console.log(String(x));', null],
};
for (const [name, [body, stdout]] of Object.entries(cases)) {
  test('definite assignment frozen JVM parity: ' + name, () => {
    const project = fs.mkdtempSync('/tmp/opencode/deal-assignment-parity-');
    try {
      const entry = path.join(project, 'src/main.deal');
      const output = path.join(project, 'out');
      const diagnostics = path.join(project, 'diagnostics.json');
      fs.mkdirSync(path.dirname(entry), { recursive: true });
      fs.writeFileSync(entry, 'export function main(): void { ' + body + ' }');
      fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
        languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
      }));
      const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
      const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
      assert.equal(jvm.status === 0, stdout !== null, name + ' JVM admission: ' + jvm.stderr);
      const expectedDiagnostics = fs.readFileSync(diagnostics, 'utf8');
      const expectedArtifacts = artifacts(output);
      let runtime;
      if (stdout !== null) {
        runtime = invoke(process.execPath, [path.join(output, 'main.js')]);
        assert.equal(runtime.status, 0, name + ' JVM runtime: ' + runtime.stderr);
        assert.equal(runtime.stdout, stdout, name + ' semantic result');
      }
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics);
      const native = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(native.status, jvm.status, name + ' compile status: ' + native.stderr);
      assert.equal(fs.readFileSync(diagnostics, 'utf8'), expectedDiagnostics, name + ' diagnostics bytes');
      assert.deepEqual(artifacts(output), expectedArtifacts, name + ' JS/map/runtime bytes');
      if (stdout !== null) {
        assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), runtime, name + ' runtime parity');
      }
    } finally { fs.rmSync(project, { recursive: true, force: true }); }
  });
}
