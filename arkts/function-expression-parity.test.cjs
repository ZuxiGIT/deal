const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');

const root = path.resolve(__dirname, '..');
const frozenClasses = '/tmp/arkts-messenger-poc-parity.8eT29nbq/classes';
const classpath = process.env.DEAL_PARITY_JVM_CLASSES
  || (fs.existsSync(frozenClasses) ? frozenClasses : path.join(root, 'build'));
const fixtures = {
  'ordinary-const-control': `export function main(): void {
  const amount: number = 2;
  console.log(String(amount));
}`,
  'ordinary-function-control': `function double(x: number): number { return x * 2; }
export function main(): void { console.log(String(double(3))); }`,
  'local-function-expression': `export function main(): void {
  const add: (x: number) => number = function(x: number): number { return x + 1; };
  console.log(String(add(2)));
}`,
  'capturing-function-expression': `export function main(): void {
  let n: number = 5;
  const get: () => number = function(): number { return n; };
  n = 7;
  console.log(String(get()));
}`,
  'sibling-captures': `export function main(): void {
  let n: number = 0;
  const inc: () => void = function(): void { n = n + 1; };
  const get: () => number = function(): number { return n; };
  inc();
  console.log(String(get()));
}`,
  'nested-capture': `export function main(): void {
  let n: number = 0;
  const get: () => (() => number) = function(): () => number {
    return function(): number { return n; };
  };
  const result: () => number = get();
  console.log(String(result()));
}`,
  'inline-higher-order': `function apply(f: (x: number) => number): number { return f(1); }
export function main(): void {
  console.log(String(apply(function(x: number): number { return x + 1; })));
}`,
  'inline-higher-order-arity-adapter': `function apply(f: (x: number, y: number) => number): number { return f(1, 99); }
export function main(): void {
  console.log(String(apply(function(x: number): number { return x + 1; })));
}`,
  'nested-array-store-arity-adapter': `export function main(): void {
  const callbacks: ((x: number, y: number) => number)[] = [];
  callbacks[0] = function(x: number): number { return x + 1; };
  console.log(String(callbacks[0](2, 99)));
}`,
  'recursive-initializer': `export function main(): void {
  const factorial: (n: number) => number = function(n: number): number {
    if (n === 0) { return 1; }
    return n * factorial(n - 1);
  };
  console.log(String(factorial(5)));
}`,
  'immediately-invoked': `export function main(): void {
  console.log(String((function(x: number): number { return x + 1; })(5)));
}`,
  'async-initializer': `export async function task(): Promise<number> {
  const get: () => Promise<number> = async function(): Promise<number> { return 1; };
  return await get();
}
export function main(): void {}`,
  'signature-adaptation': `export function main(): void {
  const add: (x: number, y: number) => number = function(x: number): number {
    return x + 1;
  };
  console.log(String(add(5, 100)));
}`,
  'arrow-function-expression': `export function main(): void {
  const add: (x: number) => number = (x: number): number => { return x + 1; };
  console.log(String(add(2)));
}`,
  'contextual-arrow-parameter': `export function main(): void {
  const add: (x: number) => number = (x): number => x + 1;
  console.log(String(add(5)));
}`,
  'contextual-function-parameter': `export function main(): void {
  const add: (x: number) => number = function(x): number { return x + 1; };
  console.log(String(add(5)));
}`,
};

function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000,
  });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}

function artifacts(directory) {
  if (!fs.existsSync(directory)) return {};
  const files = fs.readdirSync(directory, { recursive: true }).filter(file =>
    fs.statSync(path.join(directory, file)).isFile());
  return Object.fromEntries(files.map(file => [file, fs.readFileSync(path.join(directory, file), 'utf8')]));
}

test('function expression closures match frozen JVM project output', t => {
  if (!fs.existsSync(path.join(classpath, 'deal/Main.class'))) {
    t.skip('Build the frozen JVM classes or set DEAL_PARITY_JVM_CLASSES');
    return;
  }
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-function-expression-parity-'));
  try {
    for (const [name, source] of Object.entries(fixtures)) {
      const project = path.join(work, name);
      const entry = path.join(project, 'src/main.deal');
      const output = path.join(project, 'out');
      const diagnostics = path.join(project, 'diagnostics.json');
      fs.mkdirSync(path.dirname(entry), { recursive: true });
      fs.writeFileSync(entry, source);
      fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
        languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
      }));

      const args = ['compile', entry, '--backend', 'js', '--output', output,
        '--diagnostics-json', diagnostics];
      const jvm = invoke('java', ['-cp', classpath, 'deal.Main', ...args]);
      assert.equal(jvm.status, 0, name + ' frozen JVM compile: ' + jvm.stderr);
      const expectedDiagnostics = fs.readFileSync(diagnostics, 'utf8');
      const expectedArtifacts = artifacts(output);
      assert.ok(Object.keys(expectedArtifacts).includes('main.js'), name + ' JVM main artifact');
      const expectedRuntime = invoke(process.execPath, [path.join(output, 'main.js')]);
      assert.equal(expectedRuntime.status, 0, name + ' frozen JVM runtime: ' + expectedRuntime.stderr);
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });

      const arkts = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(arkts.status, jvm.status, name + ' exit status');
      assert.equal(arkts.status, 0, name + ' ArkTS compile: ' + arkts.stderr);
      assert.equal(fs.readFileSync(diagnostics, 'utf8'), expectedDiagnostics,
        name + ' diagnostics bytes');
      assert.deepEqual(artifacts(output), expectedArtifacts, name + ' JS, maps, and runtime bytes');
      assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]),
        expectedRuntime, name + ' runtime result');
    }
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
});

test('uncontextual untyped function expression parameters match JVM diagnostics', t => {
  if (!fs.existsSync(path.join(classpath, 'deal/Main.class'))) {
    t.skip('Build the frozen JVM classes or set DEAL_PARITY_JVM_CLASSES');
    return;
  }
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-function-expression-diagnostic-parity-'));
  const cases = {
    'keyword-function': `export function main(): void {
  const bad = function(x): number { return x; };
}`,
    'arrow-function': `export function main(): void {
  const bad = (x): number => x;
}`,
  };
  try {
    for (const [name, source] of Object.entries(cases)) {
      const project = path.join(work, name);
      const entry = path.join(project, 'src/main.deal');
      const output = path.join(project, 'out');
      const diagnostics = path.join(project, 'diagnostics.json');
      fs.mkdirSync(path.dirname(entry), { recursive: true });
      fs.writeFileSync(entry, source);
      fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
        languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
      }));
      const args = ['compile', entry, '--backend', 'js', '--output', output,
        '--diagnostics-json', diagnostics];
      const jvm = invoke('java', ['-cp', classpath, 'deal.Main', ...args]);
      assert.notEqual(jvm.status, 0, name + ' frozen JVM rejects missing contextual parameter type');
      const expectedDiagnostics = fs.readFileSync(diagnostics, 'utf8');
      const expectedArtifacts = artifacts(output);
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });

      const arkts = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(arkts.status, jvm.status, name + ' exit status');
      assert.equal(fs.readFileSync(diagnostics, 'utf8'), expectedDiagnostics,
        name + ' diagnostics bytes');
      assert.deepEqual(artifacts(output), expectedArtifacts, name + ' artifacts');
    }
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
});
