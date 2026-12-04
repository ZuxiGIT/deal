const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');

const repo = path.resolve(__dirname, '..');
const jvmClasses = process.env.ARKTS_JVM_CLASSES
  || '/tmp/arkts-messenger-poc-parity.8eT29nbq/classes';
const hasJvm = fs.existsSync(path.join(jvmClasses, 'deal/Main.class'))
  && spawnSync('java', ['-version']).status === 0;
const hostCommand = [process.execPath, path.join(repo, 'arkts/host-run.cjs')];
const jvmCommand = ['java', '-cp', jvmClasses, 'deal.Main'];

function project(source) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-framework-intrinsic-'));
  fs.mkdirSync(path.join(directory, 'src'), { recursive: true });
  fs.writeFileSync(path.join(directory, 'src/main.deal'), source);
  fs.writeFileSync(path.join(directory, 'deal.json'),
    JSON.stringify({ languageVersion: '1.6', backend: 'js', moduleRoots: ['src'] }) + '\n');
  return directory;
}

function snapshot(directory) {
  const files = {};
  if (!fs.existsSync(directory)) return files;
  const walk = relative => {
    for (const entry of fs.readdirSync(path.join(directory, relative), { withFileTypes: true })) {
      const child = path.join(relative, entry.name);
      if (entry.isDirectory()) walk(child);
      else files[child] = fs.readFileSync(path.join(directory, child));
    }
  };
  walk('');
  return files;
}

function compile(command, entry, output, diagnostics) {
  return spawnSync(command[0], [...command.slice(1), 'compile', entry,
    '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics],
  { cwd: repo, encoding: 'utf8', timeout: 120000 });
}

function runBoth(source) {
  const directory = project(source);
  const entry = path.join(directory, 'src/main.deal');
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  const results = {};
  for (const [side, command] of [['jvm', jvmCommand], ['arkts', hostCommand]]) {
    fs.rmSync(output, { recursive: true, force: true });
    fs.rmSync(diagnostics, { force: true });
    const result = compile(command, entry, output, diagnostics);
    results[side] = {
      status: result.status,
      stderr: result.stderr,
      diagnostics: fs.existsSync(diagnostics) ? fs.readFileSync(diagnostics) : null,
      files: snapshot(output)
    };
  }
  return results;
}

function assertSame(name, source) {
  const result = runBoth(source);
  assert.equal(result.arkts.status, result.jvm.status, name);
  assert.deepEqual(result.arkts.diagnostics, result.jvm.diagnostics, name + ' diagnostics');
  assert.deepEqual(Object.keys(result.arkts.files).sort(),
    Object.keys(result.jvm.files).sort(), name + ' artifacts');
  for (const file of Object.keys(result.jvm.files)) {
    assert.deepEqual(result.arkts.files[file], result.jvm.files[file], name + ' ' + file);
  }
  return result;
}

function execute(snapshot) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-framework-intrinsic-run-'));
  for (const [file, bytes] of Object.entries(snapshot)) {
    const target = path.join(directory, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, bytes);
  }
  const result = spawnSync('node', ['main.js'],
    { cwd: directory, encoding: 'utf8', timeout: 120000,
      env: { ...process.env, DEAL_DIAGNOSTICS_JSON: '1' } });
  return result;
}

function runtimeDiagnostic(stderr) {
  const marker = 'DEAL_RUNTIME_DIAGNOSTIC: ';
  const index = stderr.indexOf(marker);
  assert.notEqual(index, -1, 'runtime diagnostic is present');
  const record = JSON.parse(stderr.substring(index + marker.length).split('\n')[0]);
  return {
    code: record.runtime.code,
    message: record.runtime.message,
    file: record.runtime.file,
    line: record.runtime.line,
    column: record.runtime.column,
    arrayIndex: record.runtime.arrayIndex,
    arrayLength: record.runtime.arrayLength,
    arrayConstraint: record.runtime.arrayConstraint
  };
}

const accepted = `
function receiver(): number[] {
  console.log("receiver");
  return [1];
}
function argument(): number {
  console.log("argument");
  return 2;
}
export function main(): void {
  const length: number = receiver().push(argument());
  const nan: boolean = Number.isNaN(Number("x"));
  const finite: boolean = Number.isFinite(length);
  let arr: number[] = [1, 2];
  const old: number = arr[0]++;
  const next: number = ++arr[1];
  const prior: number = arr[1]--;
  const later: number = --arr[0];
  if (nan && finite && Math.floor(length) === length) {
    console.log(String(length) + ":ok");
  }
}
`;

test('Number predicates, array.push and array updates match frozen bytes and runtime', () => {
  const result = assertSame('intrinsic accepted source', accepted);
  assert.equal(result.arkts.status, 0, result.arkts.stderr);
  const jvmRun = execute(result.jvm.files);
  const nativeRun = execute(result.arkts.files);
  assert.equal(nativeRun.status, jvmRun.status);
  assert.equal(nativeRun.stdout, jvmRun.stdout);
  assert.equal(nativeRun.stdout.trim().split('\n').join('|'), 'receiver|argument|2:ok');
});

for (const source of [
  'export function main(): void { let f: unknown = Number.isNaN; }',
  'export function main(): void { let xs: number[] = []; let f: unknown = xs.push; }'
]) {
  test('direct-only intrinsic use rejects with frozen diagnostics', () => {
    const result = assertSame('direct-only intrinsic', source);
    assert.equal(result.arkts.status, 1);
    assert.equal(result.arkts.diagnostics.toString().includes('direct calls only'), true);
  });
}

for (const source of [
  'export function main(): void { let n: number = Number.isNaN(); }',
  'export function main(): void { let xs: number[] = []; xs.push("x"); }'
]) {
  test('intrinsic argument faults reject with frozen diagnostics', () => {
    const result = assertSame('intrinsic argument fault', source);
    assert.equal(result.arkts.status, 1);
  });
}

for (const [name, body, constraint] of [
  ['read', 'let x: number = arr[5];', 'read-range'],
  ['write', 'arr[5] = 9;', 'write-range']
]) {
  test(`array ${name} bounds failure matches frozen failure bytes and metadata`, () => {
    const source = `
export function main(): void {
  let arr: number[] = [1, 2];
  ${body}
}
`;
    const result = assertSame('array ' + name + ' bounds', source);
    assert.equal(result.arkts.status, 0, result.arkts.stderr);
    const jvmRun = execute(result.jvm.files);
    const nativeRun = execute(result.arkts.files);
    assert.equal(nativeRun.status, jvmRun.status);
    assert.equal(nativeRun.status, 1);
    const jvmDiagnostic = runtimeDiagnostic(jvmRun.stderr);
    const nativeDiagnostic = runtimeDiagnostic(nativeRun.stderr);
    assert.deepEqual(nativeDiagnostic, jvmDiagnostic);
    assert.equal(nativeDiagnostic.code, 'E8002');
    assert.equal(nativeDiagnostic.arrayConstraint, constraint);
  });
}

for (const source of [
  'export function main():void{if((Number.isFinite)(1)){console.log("ok");}}',
  'export function main():void{let xs:number[]=[];console.log(String((xs.push)(1)));}'
]) {
  test('parenthesized intrinsic callees keep frozen call spans and bytes', () => {
    const result = assertSame('parenthesized intrinsic callee', source);
    assert.equal(result.arkts.status, 0, result.arkts.stderr);
  });
}

test('parenthesized intrinsic argument fault keeps the frozen call range', () => {
  const source = 'export function main():void{console.log(String((Number.isFinite)(1)));}';
  const result = assertSame('parenthesized intrinsic argument fault', source);
  assert.equal(result.arkts.status, 1);
  const diagnostic = JSON.parse(result.arkts.diagnostics.toString()).diagnostics[0];
  assert.equal(diagnostic.range.at[1], 48);
  assert.equal(diagnostic.range.at[3], 68);
});
