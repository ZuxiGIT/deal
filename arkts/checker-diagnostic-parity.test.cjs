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
const metadata = /^\/\/ @(?:spec|description|expected|features):[^\n]*\n?/gm;
const hostCommand = [process.execPath, path.join(repo, 'arkts/host-run.cjs')];
const jvmCommand = ['java', '-cp', jvmClasses, 'deal.Main'];

const fixtures = [
  'error-handling/catch-await-invalidates-outer-reject.deal',
  'error-handling/catch-refinement-restored-after-catch.deal',
  'error-handling/catch-assignment-preserves-outer-refinement.deal',
  'error-handling/catch-outer-assignment-invalidates-reject.deal',
  'error-handling/nested-try-assignment-invalidates-outer-reject.deal',
  'error-handling/try-assignment-invalidates-outer-reject.deal',
  'error-handling/try-shadowing-declaration-keeps-outer-refinement.deal',
  'async-await/async-narrowing-invalidation.deal',
  'async-await/narrowing-after-await.deal',
  'modules/resolution/source-visible-require-rejected.deal',
  'tables/table-direct-call-rejected.deal',
  'v12-snippets/catch-scope-reject.deal',
  'v12-snippets/catch-scope-accept.deal',
  'v12-snippets/assignment-invalidates-narrowing-accept.deal',
  'v12-snippets/assignment-invalidates-narrowing-reject.deal',
  'v12-snippets/nested-try-assignment-invalidates-reject.deal',
  'v12-snippets/try-assignment-invalidates-accept.deal',
  'v12-snippets/try-assignment-invalidates-reject.deal',
  'v12-snippets/try-binding-identity-accept.deal',
  'v12-snippets/try-return-catch-fallthrough-accept.deal',
  'variables/assignment-narrowed-declared-type.deal',
  'variables/block-shadowing-no-narrowing.deal',
  'variables/loop-assignment-invalidates-narrowing.deal',
  'functions/literal-true-while-return.deal',
];

const inlineCases = [
  ['absent-predefined-any', 'function f(value:any):void{} export function main():void{}'],
  ['absent-predefined-object', 'function f(value:object):void{} export function main():void{}'],
  ['absent-predefined-bigint', 'function f(value:bigint):void{} export function main():void{}'],
  ['absent-predefined-int', 'function f(value:int):void{} export function main():void{}'],
  ['absent-predefined-table', 'function f(value:table):void{} export function main():void{}'],
  ['absent-predefined-float', 'function f(value:float):void{} export function main():void{}'],
  ['declared-class-wins-table', 'class table { value: number; } function f(value: table): void {} export function main(): void {}'],
  ['non-callable-number', 'export function main(): void { let n: number = 1; n(); }'],
  ['non-callable-unknown', 'export function main(): void { let u: unknown = 1; u(); }'],
  ['while-shadow-unsound',
    'function f(x:unknown):void { while(true){ let x:number=1; break; } let y:number=x; let z:number=y+1; } export function main():void{ f("bad"); }'],
  ['while-shadow-break',
    'function f(x:string|null):void { if(x!==null){ while(true){ let x:number=1; break; } let y:string=x; } } export function main():void{}'],
  ['forof-shadow-continue',
    'function f(x:string|null):void { if(x!==null){ for(let y of [1]){ let x:number=1; continue; } let z:string=x; } } export function main():void{}'],
  ['while-null-guard',
    'function f(x:string|null):void { while(x!==null){ let y:string=x; break; } } export function main():void{}'],
  ['candidate-narrow-result',
    'function f(value:string|null):void { let x:string=valu; } export function main():void{}'],
  ['candidate-wide-result',
    'function f(value:string):void { let x:unknown=valu; } export function main():void{}'],
];

function snapshot(directory) {
  const files = {};
  if (!fs.existsSync(directory)) {
    return files;
  }
  const walk = relative => {
    const entries = fs.readdirSync(path.join(directory, relative), { withFileTypes: true });
    for (const entry of entries) {
      const child = path.join(relative, entry.name);
      if (entry.isDirectory()) {
        walk(child);
      } else {
        files[child] = fs.readFileSync(path.join(directory, child));
      }
    }
  };
  walk('');
  return files;
}

function run(command, directory) {
  const entry = path.join(directory, 'src/main.deal');
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  fs.rmSync(output, { recursive: true, force: true });
  fs.rmSync(diagnostics, { force: true });
  const result = spawnSync(command[0], [...command.slice(1), 'compile', entry,
    '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics],
  { cwd: repo, encoding: 'utf8', timeout: 120000 });
  return {
    status: result.status,
    diagnostics: fs.existsSync(diagnostics) ? fs.readFileSync(diagnostics) : null,
    files: snapshot(output),
  };
}

function assertSame(name, source) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-checker-diagnostic-'));
  fs.mkdirSync(path.join(directory, 'src'), { recursive: true });
  fs.writeFileSync(path.join(directory, 'src/main.deal'), source);
  fs.writeFileSync(path.join(directory, 'deal.json'),
    JSON.stringify({ languageVersion: '1.6', backend: 'js', moduleRoots: ['src'] }) + '\n');

  const expected = run(jvmCommand, directory);
  const actual = run(hostCommand, directory);

  assert.equal(actual.status, expected.status, name);
  assert.deepEqual(actual.diagnostics, expected.diagnostics, name);
  assert.deepEqual(Object.keys(actual.files).sort(), Object.keys(expected.files).sort(), name);
  for (const file of Object.keys(expected.files)) {
    assert.deepEqual(actual.files[file], expected.files[file], name + ' ' + file);
  }
}

for (const fixture of fixtures) {
  test(`${fixture} matches frozen JVM checker diagnostics at the same paths`,
    { skip: hasJvm ? false : 'frozen JVM production classes are unavailable' }, () => {
      const source = fs.readFileSync(path.join(repo, 'test/conformance/frontend', fixture), 'utf8')
        .replace(metadata, '');
      assertSame(fixture, source);
    });
}

for (const [name, source] of inlineCases) {
  test(`${name} matches frozen JVM checker diagnostics at the same paths`,
    { skip: hasJvm ? false : 'frozen JVM production classes are unavailable' }, () => {
      assertSame(name, source);
    });
}
