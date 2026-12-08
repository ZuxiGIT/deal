const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');

const root = path.resolve(__dirname, '..');
const classes = frozenJvmClasses();
function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000,
  });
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
  'basic-let': ['export function main(): void { for (let i = 0; i < 3; i++) { console.log(String(i)); } }', '0\n1\n2\n'],
  'expression-header': ['export function main(): void { let i = 7; for (i = 0; i < 2; i++) { console.log(String(i)); } console.log(String(i)); }', '0\n1\n2\n'],
  'continue-update-once': ['export function main(): void { for (let i = 0; i < 4; i++) { if (i === 1) { continue; } console.log(String(i)); } }', '0\n2\n3\n'],
  'break-skips-update': ['export function main(): void { let i = 0; for (;;i++) { if (i === 2) { break; } } console.log(String(i)); }', '2\n'],
  'empty-clauses': ['export function main(): void { for (;;) { console.log("once"); break; } }', 'once\n'],
  'unbraced-body': ['export function main(): void { for (let i = 0; i < 2; i++) console.log(String(i)); }', '0\n1\n'],
  'const-initializer': ['export function main(): void { for (const i = 3; i === 3;) { console.log(String(i)); break; } }', '3\n'],
  'return-cleanup': ['function value(): number { for (;;) { return 7; } } export function main(): void { console.log(String(value())); }', '7\n'],
  'throw-cleanup': ['export function main(): void { let n = 0; try { for (;;n++) { throw { name: "STOP", message: "stop" }; } } catch (e) { console.log(String(n)); } }', '0\n'],
  'iteration-captures': ['export function main(): void { let fs: (() => number)[] = []; for (let i = 0; i < 3; i++) { fs[fs.length] = function(): number { return i; }; } console.log(String(fs[0]())); console.log(String(fs[1]())); console.log(String(fs[2]())); }', '0\n1\n2\n'],
  'outer-capture': ['export function main(): void { let n = 0; const f = function(): void { for (let i = 0; i < 3; i++) { n = n + i; } }; f(); console.log(String(n)); }', '3\n'],
  'nested-targets': ['export function main(): void { let n = 0; for (let i = 0; i < 2; i++) { for (let j = 0; j < 3; j++) { if (j === 1) { continue; } if (j === 2) { break; } n = n + 1; } } console.log(String(n)); }', '2\n'],
  'try-continue': ['export function main(): void { for (let i = 0; i < 3; i++) { try { if (i === 1) { continue; } console.log(String(i)); } catch (e) {} } }', '0\n2\n'],
  'condition-refinement': ['function run(n: number | null): void { for (;n !== null;n = null) { console.log(String(n)); } } export function main(): void { run(3); }', '3\n'],
  'update-continue-refinement': ['function run(n: number | null): void { for (;n !== null;n = n + 1) { if (n === 1) { continue; } break; } } export function main(): void { run(2); }', ''],
  'break-exit-refinement': ['function run(n: number | null): void { for (;n !== null;) { n = null; break; } let result: null = n; } export function main(): void { run(2); }', ''],
  'incoming-update-invalidation': ['function run(n: number | null): void { if (n !== null) { for (;true;n = null) { console.log(String(n)); break; } } } export function main(): void {}', null],
  'initializer-outer-reference': ['export function main(): void { let i = 4; const f = function(): void { for (let i = i; i < 5; i++) { console.log(String(i)); } }; f(); }', '4\n'],
  'initializer-self-capture': ['export function main(): void { for (let f: () => boolean = function(): boolean { return f === f; }; f();) { console.log("yes"); break; } }', 'yes\n'],
  'annotated-uninitialized-initializer': ['export function main(): void { for (let i: number; false;) { i = 1; console.log(String(i)); } }', ''],
  'compound-header-continue': ['export function main(): void { let i: number; i = 9; let total = 0; for (i -= 9; i < 4; i += 1) { if (i === 1) { continue; } total += i; } console.log(String(total)); console.log(String(i)); }', '5\n4\n'],
  'compound-update-break-skip': ['export function main(): void { let i: number; i = 0; for (;;i += 2) { if (i === 4) { break; } } console.log(String(i)); }', '4\n'],
  'compound-update-continue-join': ['export function main(): void { let x: number; for (let i = 0; i < 1; x += 1) { if (i === 0) { i++; continue; } x = 1; } }', null],
  'compound-update-assigned-body': ['export function main(): void { let x: number; let i = 0; for (;i < 1;x += 1) { x = 2; i++; continue; } }', ''],
  'compound-uninitialized-loop-binding': ['export function main(): void { for (let i: number; i < 1; i += 1) {} }', null],
  'condition-type': ['export function main(): void { for (;1;) { break; } }', null],
  'outside-scope': ['export function main(): void { for (let i = 0; i < 1; i++) {} console.log(String(i)); }', null],
  'const-update': ['export function main(): void { for (const i = 0; i < 1; i++) {} }', null],
  'const-uninitialized': ['export function main(): void { for (const i: number; false;) {} }', null],
  'missing-initializer-type': ['export function main(): void { for (let i; false;) {} }', null],
};
for (const [name, [source, stdout]] of Object.entries(cases)) {
  test('C-style for frozen JVM parity: ' + name, () => {
    const project = fs.mkdtempSync('/tmp/opencode/deal-for-parity-');
    try {
      const entry = path.join(project, 'src/main.deal');
      const output = path.join(project, 'out');
      const diagnostics = path.join(project, 'diagnostics.json');
      fs.mkdirSync(path.dirname(entry), { recursive: true });
      fs.writeFileSync(entry, source);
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
