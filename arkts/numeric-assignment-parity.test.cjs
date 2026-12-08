const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { Lexer } = require('./src/lexer/lexer.ets');
const { AssignmentOperator, BinaryOp } = require('./src/ast/nodes.ets');

// Deliberately pinned: never rebuild or silently substitute a different JVM oracle.
const classpath = '/tmp/opencode/arkts-handoff-verify-m1j900jd/classes';
const root = path.resolve(__dirname, '..');
const fixtures = {
  'remainder-numbers': [true, `export function main(): void {
    console.log(String(17 % 5));
    console.log(String(-17 % 5));
    console.log(String(17 % -5));
    console.log(String(-17 % -5));
    console.log(String(5.5 % 2));
    console.log(String(1 / (-4 % 2)));
    console.log(String(1 / (0 % 2)));
    console.log(String(1 % 0));
    console.log(String((0 / 0) % 2));
    console.log(String((1 / 0) % 2));
    console.log(String(2 % (1 / 0)));
    console.log(String(20 - 14 % 5 * 2));
  }`, '2\n-2\n2\n-2\n1.5\n-Infinity\nInfinity\nNaN\nNaN\nNaN\n2\n12\n'],
  'all-compounds': [true, `export function main(): void {
    let x = 7; x += 2; x -= 1; x *= 3; x /= 2; x %= 5;
    console.log(String(x));
    let a = 1; let b = 2;
    console.log(String(a += b *= 3));
    console.log(String(b));
    let text = "a"; text += "b"; console.log(text);
    let z = -4; z %= 2; console.log(String(1 / z));
    z /= 0; console.log(String(z));
  }`, '2\n7\n6\nab\n-Infinity\nNaN\n'],
  'indexed-single-evaluation': [true, `export function main(): void {
    let xs: number[] = [10];
    let trace = "";
    const receiver: () => number[] = function(): number[] { trace += "r"; return xs; };
    const key: () => number = function(): number { trace += "k"; return 0; };
    const value: () => number = function(): number { trace += "v"; xs[0] = 100; return 3; };
    console.log(String(receiver()[key()] %= value()));
    console.log(trace); console.log(String(xs[0]));
  }`, '1\nrkv\n1\n'],
  'member-single-evaluation': [true, `class Box { value: number; }
  export function main(): void {
    let box: Box = { value: 10 }; let trace = "";
    const receiver: () => Box = function(): Box { trace += "r"; return box; };
    const value: () => number = function(): number { trace += "v"; box.value = 100; return 3; };
    console.log(String(receiver().value += value()));
    console.log(trace); console.log(String(box.value));
  }`, '13\nrv\n13\n'],
  'string-member-single-evaluation': [true, `class Box { value: string; }
  export function main(): void {
    let box: Box = { value: "a" }; let trace = "";
    const receiver: () => Box = function(): Box { trace += "r"; return box; };
    const value: () => string = function(): string { trace += "v"; box.value = "changed"; return "b"; };
    console.log(receiver().value += value()); console.log(trace);
  }`, 'ab\nrv\n'],
  'read-before-rhs-failure': [true, `export function main(): void {
    let xs: number[] = [1]; let trace = "";
    const value: () => number = function(): number { trace += "v"; return 2; };
    try { xs[1] += value(); } catch (e) { console.log(trace); }
    console.log(String(xs.length));
  }`, '\n1\n'],
  'compound-narrowed-binding': [true, `export function main(): void {
    let x: number | null = 7;
    if (x !== null) { console.log(String(x %= 3)); }
  }`, '1\n'],
  'compound-address-survives-rhs-reassignment': [true, `export function main(): void {
    let xs: number[] = [10]; let original = xs; let key = 0;
    const value: () => number = function(): number { xs = [100, 200]; key = 1; return 3; };
    console.log(String(xs[key] %= value()));
    console.log(String(original[0])); console.log(String(xs[0])); console.log(String(key));
  }`, '1\n1\n100\n1\n'],
  'compound-loop': [true, `export function main(): void {
    let x = 0;
    let i = 0; while (i < 3) { x += i; i += 1; }
    console.log(String(x));
  }`, '3\n'],
  'remainder-type': [false, 'export function main(): void { let x = "a" % 2; }'],
  'const-compound': [false, 'export function main(): void { const x = 1; x += 2; }'],
  'length-compound': [false, 'export function main(): void { let xs: number[] = [1]; xs.length += 2; }'],
  'invalid-target': [false, 'export function main(): void { (1 + 2) %= 2; }'],
};
for (const operator of ['+=', '-=', '*=', '/=', '%=']) {
  fixtures['wrong-type-' + operator] = [false,
    `export function main(): void { let x = 2; x ${operator} "bad"; }`];
}
fixtures['string-non-add'] = [false, 'export function main(): void { let x = "a"; x %= "b"; }'];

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
  return Object.fromEntries(files.map(file => [file, fs.readFileSync(path.join(directory, file))]));
}

test('v1.6 numeric token metadata and legacy lexer defaults remain distinct', () => {
  const source = '% += -= *= /= %= ++ --';
  const v16 = new Lexer(source, 'numeric.deal', true, true).tokenize();
  assert.deepEqual(v16.diagnostics, []);
  assert.deepEqual(v16.tokens.map(token => token.type.name), [
    'PERCENT', 'PLUS_ASSIGN', 'MINUS_ASSIGN', 'STAR_ASSIGN', 'SLASH_ASSIGN',
    'PERCENT_ASSIGN', 'INCREMENT', 'DECREMENT', 'EOF',
  ]);
  assert.deepEqual(v16.tokens.slice(0, -1).map(token => [token.startScalarOffset, token.scalarLength]),
    [[0, 1], [2, 2], [5, 2], [8, 2], [11, 2], [14, 2], [17, 2], [20, 2]]);
  const legacy = new Lexer('% +=', 'numeric.deal').tokenize();
  assert.equal(legacy.diagnostics[0].code, 'E1001');
  assert.deepEqual(legacy.tokens.map(token => token.type.name), ['PLUS', 'EQ_SIGN', 'EOF']);
  assert.equal(AssignmentOperator.REM.binary, BinaryOp.REM);
  assert.equal(AssignmentOperator.REM.text, '%=');
  assert.equal(AssignmentOperator.REM.update(), false);
  assert.equal(AssignmentOperator.REM.postfix(), false);
});

test('numeric assignment projects match the explicit frozen JVM without byte normalization', async t => {
  assert.ok(fs.existsSync(path.join(classpath, 'deal/Main.class')), 'explicit frozen JVM classes required');
  const work = fs.mkdtempSync('/tmp/opencode/deal-numeric-assignment-parity-');
  try {
    for (const [name, [accepted, source, stdout]] of Object.entries(fixtures)) {
      await t.test(name, () => {
        const project = path.join(work, name.replaceAll('/', '_'));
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
        assert.equal(jvm.status === 0, accepted, name + ' JVM acceptance: ' + jvm.stderr);
        const expectedDiagnostics = fs.readFileSync(diagnostics);
        const expectedArtifacts = artifacts(output);
        let runtime;
        if (accepted) {
          assert.ok(expectedArtifacts['main.js'], 'JVM main artifact');
          runtime = invoke(process.execPath, [path.join(output, 'main.js')]);
          assert.equal(runtime.status, 0, 'JVM runtime: ' + runtime.stderr);
          assert.equal(runtime.stdout, stdout, 'explicit semantic proof');
        }
        fs.rmSync(output, { recursive: true, force: true });
        fs.rmSync(diagnostics);
        const arkts = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
        assert.equal(arkts.status, jvm.status, 'compile status: ' + arkts.stderr);
        assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics, 'diagnostic bytes/metadata');
        assert.deepEqual(artifacts(output), expectedArtifacts, 'JS, source maps and runtime bytes');
        if (accepted) {
          assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), runtime,
            'runtime status/stdout/stderr');
        }
      });
    }
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
});
