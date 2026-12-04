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

function project(name, source) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-framework-syntax-'));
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
  const directory = project('case', source);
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

function execute(snapshot, name) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-framework-run-'));
  for (const [file, bytes] of Object.entries(snapshot)) {
    const target = path.join(directory, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, bytes);
  }
  const result = spawnSync('node', ['main.js'],
    { cwd: directory, encoding: 'utf8', timeout: 120000 });
  assert.equal(result.status, 0, name + ': ' + result.stderr);
  return result.stdout;
}

const accepted = `
class Box { value: number; }
function mark(tag: string): string {
  console.log(tag);
  return tag;
}
export function main(): void {
  const items: number[] = [1, 2];
  let total: number = 0;
  for (const item of items) {
    total = total + item;
  }
  const box: Box = {value: 1};
  box.value = 2;
  let count: number = 1;
  const old: number = count++;
  const next: number = ++count;
  const prior: number = count--;
  const later: number = --count;
  const fieldOld: number = box.value++;
  const fieldNext: number = ++box.value;
  const chosen: string = false ? mark("then") : mark("else");
  const nested: string = total < 0 ? "negative" : total === 0 ? "zero" : "positive";
  console.log(String(old) + String(next) + String(prior) + String(later)
    + String(fieldOld) + String(fieldNext) + chosen + nested);
}
`;

test('const, conditional and numeric update emission match the frozen JVM', () => {
  const result = assertSame('accepted framework constructs', accepted);
  assert.equal(result.arkts.status, 0, result.arkts.stderr);
  const expected = execute(result.jvm.files, 'frozen JVM runtime');
  const actual = execute(result.arkts.files, 'native runtime');
  assert.equal(actual, expected, 'runtime output');
  assert.equal(actual.trim().split('\n')[0], 'else', 'conditional evaluates only its selected arm');
  assert.equal(actual.trim().split('\n')[1], '133124elsepositive', 'update/order results');
});

test('exported class publication and source mappings match the frozen JVM', { skip: !hasJvm }, () => {
  const result = assertSame('exported class', `
export class Box { value: number; }
export function main(): void {
  const box: Box = {value: 7};
  console.log(String(box.value));
}
`);
  assert.equal(result.arkts.status, 0, result.arkts.stderr);
  assert.equal(execute(result.arkts.files, 'exported class').trim(), '7');
});

test('typed arrows preserve body and boundary mappings', { skip: !hasJvm }, () => {
  const result = assertSame('typed arrow body forms', `
export function main(): void {
  const block: (x: number) => number = (x: number): number => { return x + 1; };
  const expression: (x: number) => number = (x: number): number => block(x) + 1;
  const log: (x: string) => void = (x: string): void => console.log(x);
  log(String(expression(5)));
}
`);
  assert.equal(result.arkts.status, 0, result.arkts.stderr);
  assert.equal(execute(result.arkts.files, 'typed arrows').trim(), '7');
});

test('arrow result and same-line diagnostics match the frozen JVM', { skip: !hasJvm }, () => {
  for (const [body, code] of [
    ['const f: () => void = (): void => 1;', 'E5003'],
    ['const f: () => number = () => 1;', 'E1042'],
    ['const f: () => number = (): number\n=> 1;', 'E1007']
  ]) {
    const result = assertSame(code, 'export function main(): void { ' + body + ' }');
    assert.equal(result.arkts.status, 1);
    assert.equal(JSON.parse(result.arkts.diagnostics).diagnostics[0].code, code);
  }
});

const rejectedConst = `
export function main(): void {
  const fixed: number = 4;
  fixed = 5;
}
`;

test('const rebinding rejects with the frozen JVM diagnostic bytes', () => {
  const result = assertSame('const rebinding', rejectedConst);
  assert.equal(result.arkts.status, 1);
  assert.equal(result.arkts.diagnostics.toString().includes('Cannot reassign const binding'), true);
});

for (const update of ['fixed++', '++fixed', 'fixed--', '--fixed']) {
  test(`const update '${update}' rejects with the frozen JVM diagnostic bytes`, () => {
    const source = `
export function main(): void {
  const fixed: number = 4;
  ${update};
}
`;
    const result = assertSame('const update ' + update, source);
    assert.equal(result.arkts.status, 1);
    assert.equal(result.arkts.diagnostics.toString().includes('Cannot reassign const binding'), true);
  });
}

const acceptedMutable = `
export function main(): void {
  let fixed: number = 4;
  fixed = 5;
  fixed++;
  ++fixed;
  fixed--;
  --fixed;
}
`;

test('mutable binding counterexample stays accepted and byte-identical', () => {
  const result = assertSame('mutable counterexample', acceptedMutable);
  assert.equal(result.arkts.status, 0, result.arkts.stderr);
});

const rejectedUninitialized = `
export function main(): void {
  const missing: number;
}
`;

test('const without an initializer rejects like the frozen JVM', () => {
  const result = assertSame('const without initializer', rejectedUninitialized);
  assert.equal(result.arkts.status, 1);
});

const rejectedCondition = `
export function main(): void {
  let value: number = 1;
  let chosen: number = value ? 1 : 2;
}
`;

test('non-boolean conditional condition rejects like the frozen JVM', () => {
  const result = assertSame('non-boolean condition', rejectedCondition);
  assert.equal(result.arkts.status, 1);
});

const acceptedConditionalFunction = `
function f(): number { return 1; }
function g(): number { return 2; }
export function main(): void {
  let fn: () => number = true ? f : g;
  console.log(String(fn()));
}
`;

test('conditional function arms keep their selected-arm function validation bytes', () => {
  const result = assertSame('conditional function arms', acceptedConditionalFunction);
  assert.equal(result.arkts.status, 0, result.arkts.stderr);
  const source = result.arkts.files['main.js'].toString();
  assert.equal((source.match(/\$rt\.checkType\("\(\)->number"/g) || []).length, 3);
});

for (const source of [
  'export function main():void{let a:number=(true)?1:2;}',
  'export function main():void{console.log(String((Number.isFinite)(1)));}'
]) {
  test('parenthesized expressions preserve their source envelope', () => {
    const result = assertSame('parenthesized envelope', source);
    assert.equal(result.arkts.status, result.jvm.status);
  });
}

test('conditional range keeps the alternate parenthesis envelope', () => {
  const result = assertSame('conditional range',
    'export function main():void{let a:unknown=true?1:("x");}');
  assert.equal(result.arkts.status, 1);
  const diagnostic = JSON.parse(result.arkts.diagnostics.toString()).diagnostics[0];
  assert.equal(diagnostic.range.at[3], 55);
});

for (const [source, missingTerminator] of [
  ['export function main():void{let x:number=0;++x++;}', true],
  ['function f():number{return 1;} export function main():void{++f()++;}', false]
]) {
  test('prefix update does not consume a following postfix update', () => {
    const result = assertSame('prefix/postfix separation', source);
    assert.equal(result.arkts.status, 1);
    assert.equal(result.arkts.diagnostics.toString().includes('Expected expression'), true);
    assert.equal(result.arkts.diagnostics.toString().includes('Missing \';\' before \'++\''),
      missingTerminator);
  });
}
