const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');

const fixtures = {
  'local class captures the callback value once in literal order': {
    sources: { 'main.deal': `
      class Box { label: number; readonly callback: (x: number, y: number) => number; }
      function make(): (x: number) => number {
        console.log("make");
        return (x: number): number => x + 1;
      }
      function mark(n: number): number { console.log(String(n)); return n; }
      export function main(): void {
        let small = make();
        const box: Box = {callback: small, label: mark(9)};
        small = (x: number): number => x + 100;
        console.log(String(box.callback(mark(3), mark(40))));
      }` },
    stdout: 'make\n9\n3\n40\n4\n',
  },
  'imported class uses its declared callback signature': {
    sources: {
      'provider.deal': `
        export class Box {
          callback: (x: number, y: number) => number;
          exact: (x: number) => number;
        }
        export function increment(x: number): number { return x + 1; }`,
      'main.deal': `
        import * as p from "./provider";
        export function main(): void {
          const box: p.Box = {callback: p.increment, exact: p.increment};
          console.log(String(box.callback(7, 40)));
          console.log(String(box.exact(3)));
        }`,
    },
    stdout: '8\n4\n',
  },
  'async class callback preserves its awaited result': {
    sources: { 'main.deal': `
      class Box { callback: (x: number, y: number) => Promise<number>; }
      async function increment(x: number): Promise<number> {
        console.log("start");
        return x + 1;
      }
      function make(): (x: number) => Promise<number> {
        console.log("make");
        return increment;
      }
      function extra(): number { console.log("extra"); return 40; }
      export async function worker(): Promise<number> {
        const box: Box = {callback: make()};
        return await box.callback(7, extra());
      }
      export function main(): void {}` },
    async: true,
    stdout: 'make\nextra\nstart\n{"$ok":true,"$value":8}\n',
  },
};

function run(command, args) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8', timeout: 120000 });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}

function artifacts(output) {
  return Object.fromEntries(fs.readdirSync(output, { recursive: true }).sort()
    .filter(file => fs.statSync(path.join(output, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(output, file))]));
}

for (const [name, fixture] of Object.entries(fixtures)) {
  test(name, t => {
    const project = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-class-literal-adapter-'));
    t.after(() => fs.rmSync(project, { recursive: true, force: true }));
    const src = path.join(project, 'src');
    fs.mkdirSync(src);
    for (const [file, source] of Object.entries(fixture.sources)) {
      fs.writeFileSync(path.join(src, file), source);
    }
    fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
      languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
    }));
    const output = path.join(project, 'out');
    const diagnostic = path.join(project, 'diagnostics.json');
    const args = ['compile', path.join(src, 'main.deal'), '--backend', 'js', '--output', output,
      '--diagnostics-json', diagnostic];
    const entry = path.join(output, 'main.js');
    const execute = () => fixture.async ? run(process.execPath, ['-e', `
      const runtime = require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
      runtime.invokeAsyncExport(require(${JSON.stringify(entry)}), 'worker', 'number').then(result => {
        console.log(JSON.stringify(result));
        if (!result.$ok) process.exitCode = 1;
      }).catch(error => { console.error(error); process.exitCode = 1; });
    `]) : run(process.execPath, [entry]);
    const jvm = run('java', ['-cp', classes, 'deal.Main', ...args]);
    assert.equal(jvm.status, 0, jvm.stderr);
    const expectedDiagnostics = fs.readFileSync(diagnostic);
    const expectedArtifacts = artifacts(output);
    const expectedRun = { status: 0, stdout: fixture.stdout, stderr: '' };
    assert.deepEqual(execute(), expectedRun, 'frozen JVM execution');
    fs.rmSync(output, { recursive: true });
    fs.rmSync(diagnostic);

    const arkts = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
    assert.equal(arkts.status, jvm.status, arkts.stderr);
    assert.deepEqual(fs.readFileSync(diagnostic), expectedDiagnostics, 'raw diagnostics');
    assert.deepEqual(execute(), expectedRun, 'ArkTS execution');
    assert.deepEqual(artifacts(output), expectedArtifacts, 'raw JavaScript, maps, and runtime bytes');
  });
}
