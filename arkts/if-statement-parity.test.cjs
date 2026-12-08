const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');

const { runCommand } = require('./src/main.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { Block, IfStatement, ElseBlockBranch } = require('./src/ast/nodes.ets');
const { frozenJvmClasses, compileAdapters } = require('./test-tools/frozen-jvm.cjs');

const root = path.resolve(__dirname, '..');
const frozen = frozenJvmClasses();
const classpath = compileAdapters(frozen);

function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000,
  });
  if (result.error) throw result.error;
  assert.notEqual(result.signal, 'SIGTERM', 'subprocess timed out');
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}

const parserCases = {
  'then-return': 'if (true) return 1;',
  'else-return': 'if (true) return 1; else return 2;',
  'mixed-blocks': 'if (true) { let x = 1; } else return 2;',
  'explicit-declarations': 'if (true) { let x = 1; } else { const y = 2; }',
  'else-if': 'if (a) return 1; else if (b) return 2; else return 3;',
  'dangling-else': 'if (a) if (b) return 1; else return 2;',
  'two-else': 'if (a) if (b) return 1; else return 2; else return 3;',
  'loop-body': 'if (a) while (b) { if (c) break; else continue; } else return;',
  'try-body': 'if (a) try { return; } catch (e) { throw e; }',
  'delete-body': 'if (a) delete r.x; else r.x = 2;',
  'throw-body': 'if (a) throw { name: "E", message: "bad" }; else return;',
  'unicode-crlf': '// 😀\r\nif (true)\r\n return "😀";\r\nelse\r\n return "é";',
  'missing-then': 'if (true) else return;',
  'missing-then-close': 'function f(): void { if (true) }',
  'missing-then-eof': 'if (true)',
  'missing-else': 'function f(): void { if (true) return; else }',
  'missing-else-eof': 'if (true) return; else',
  'missing-semicolon': 'if (true) return 1 else return 2;',
  'empty-body': 'if (true); else return;',
  'return-newline': 'if (true) return\n1; else return 2;',
  'throw-newline': 'if (true) throw\n{ name: "E", message: "bad" };',
};
for (const [name, declaration] of Object.entries({
  let: 'let x = 1;', const: 'const x = 1;', class: 'class C { x: number; }',
  function: 'function f(): void {}', async: 'async function f(): Promise<void> {}',
  import: 'import * as x from "./x";', export: 'export function f(): void {}',
})) {
  parserCases['then-declaration-' + name] = 'if (true) ' + declaration;
  parserCases['else-declaration-' + name] = 'if (true) return; else ' + declaration;
}

for (const [name, source] of Object.entries(parserCases)) {
  test('if parser AST, spans and diagnostics match frozen JVM: ' + name, () => {
    const file = name + '.deal';
    const expected = invoke('java', ['-cp', classpath, 'deal.arkts.test.ParserDumpMain', file, source]);
    assert.equal(expected.status, 0, expected.stderr);
    assert.equal(runCommand(['parse', file, source]), expected.stdout.replace(/\n$/, ''));
  });
}

test('canonical unbraced branches retain the singleton Block node contract', () => {
  const source = 'if (true) return 1; else return 2;';
  const lexed = new Lexer(source, 'body.deal', true, true).tokenize();
  const parsed = new Parser(lexed.tokens, 'body.deal', lexed.directiveEvents, true).parse();
  assert.equal(parsed.diagnostics.length, 0);
  const conditional = parsed.program.statements[0];
  assert.ok(conditional instanceof IfStatement);
  assert.ok(conditional.thenBlock instanceof Block);
  assert.equal(conditional.thenBlock.statements.length, 1);
  assert.deepEqual(conditional.thenBlock.span, conditional.thenBlock.statements[0].span);
  assert.ok(conditional.elseBranch instanceof ElseBlockBranch);
  const alternative = conditional.elseBranch.value;
  assert.equal(alternative.statements.length, 1);
  assert.deepEqual(alternative.span, alternative.statements[0].span);
});

test('legacy parser still requires braced if bodies', () => {
  const source = 'if (true) return 1; else return 2;';
  const lexed = new Lexer(source, 'legacy.deal').tokenize();
  const parsed = new Parser(lexed.tokens, 'legacy.deal', lexed.directiveEvents).parse();
  assert.ok(parsed.diagnostics.some(diagnostic => diagnostic.message === "Expected '{'"));
});

const valid = {
  'early-return': `function choose(x: number): number {
  if (x === 0) return 10;
  return 20;
}
export function main(): void { console.log(String(choose(0))); console.log(String(choose(1))); }`,
  'else-return': `function choose(x: boolean): number { if (x) return 1; else return 2; }
export function main(): void { console.log(String(choose(true))); console.log(String(choose(false))); }`,
  'else-if': `function choose(x: number): number {
  if (x === 0) return 10; else if (x === 1) return 20; else return 30;
}
export function main(): void {
  console.log(String(choose(0))); console.log(String(choose(1))); console.log(String(choose(2)));
}`,
  'dangling-else': `function choose(a: boolean, b: boolean): number {
  let result: number = 0;
  if (a) if (b) result = 1; else result = 2;
  return result;
}
export function main(): void {
  console.log(String(choose(true, true))); console.log(String(choose(true, false)));
  console.log(String(choose(false, true))); console.log(String(choose(false, false)));
}`,
  'two-else': `function choose(a: boolean, b: boolean): number {
  if (a) if (b) return 1; else return 2; else return 3;
}
export function main(): void {
  console.log(String(choose(true, true))); console.log(String(choose(true, false)));
  console.log(String(choose(false, true))); console.log(String(choose(false, false)));
}`,
  'condition-once': `function testCount(xs: number[]): boolean { xs[0] = xs[0] + 1; return true; }
export function main(): void {
  let xs: number[] = [0];
  if (testCount(xs)) console.log("yes"); else console.log("no");
  console.log(String(xs[0]));
}`,
  'loop-control': `export function main(): void {
  let n: number = 0;
  while (n < 4) {
    n = n + 1;
    if (n === 1) continue;
    if (n === 3) break; else console.log(String(n));
  }
  console.log(String(n));
}`,
  'if-loop-body': `export function main(): void {
  let n: number = 0;
  if (true) while (n < 2) { n = n + 1; } else n = 9;
  console.log(String(n));
}`,
  'captured-writes': `export function main(): void {
  let n: number = 0;
  const update: (flag: boolean) => void = function(flag: boolean): void {
    if (flag) n = n + 1; else n = n + 2;
  };
  update(true); update(false); console.log(String(n));
}`,
  'captured-body': `export function main(): void {
  let n: number = 4;
  let read: () => number = function(): number { return 0; };
  if (true) read = function(): number { return n; }; else n = 9;
  n = 7; console.log(String(read()));
}`,
  'narrow-return': `function length(x: string | null): number {
  if (x === null) return 0;
  return x.length;
}
export function main(): void { console.log(String(length(null))); console.log(String(length("abc"))); }`,
  'throw-return': `function choose(x: boolean): number {
  if (x) return 1; else throw { name: "BAD", message: "rejected" };
}
export function main(): void {
  try { console.log(String(choose(false))); } catch (e) { console.log("caught"); }
  console.log(String(choose(true)));
}`,
  'delete-body': `class Item { value?: number; }
export function main(): void {
  let item: Item = { value: 1 };
  if (true) delete item.value;
  if (Object.hasOwn(item, "value")) console.log("present"); else console.log("absent");
}`,
  'try-body': `export function main(): void {
  if (true) try { throw { name: "BAD", message: "rejected" }; } catch (e) { console.log("caught"); }
}`,
  'construction-return': `class Message { id: number; text: string; }
function make(id: number): Message {
  if (id === 0) return { id: 0, text: "empty" }; else return { id: id, text: "message" };
}
export function main(): void { console.log(make(0).text); console.log(make(1).text); }`,
  'for-of-branch': `export function main(): void {
  for (let n of [1, 2, 3]) {
    if (n === 1) continue; else if (n === 3) break; else console.log(String(n));
  }
}`,
  'explicit-block-declaration': `export function main(): void {
  if (true) { let n: number = 1; console.log(String(n)); } else { const n: number = 2; console.log(String(n)); }
}`,
};

const invalid = {
  'then-let': 'export function main(): void { if (true) let n = 1; }',
  'else-const': 'export function main(): void { if (true) return; else const n = 1; }',
  'then-class': 'export function main(): void { if (true) class C { n: number; } }',
  'then-function': 'export function main(): void { if (true) function f(): void {} }',
  'then-async': 'export function main(): void { if (true) async function f(): Promise<void> {} }',
  'then-import': 'export function main(): void { if (true) import * as x from "./x"; }',
  'then-export': 'export function main(): void { if (true) export function f(): void {} }',
  'missing-then': 'export function main(): void { if (true) }',
  'missing-else': 'export function main(): void { if (true) return; else }',
  'empty-then': 'export function main(): void { if (true); }',
  'missing-semicolon': 'export function main(): void { if (true) return else return; }',
  'return-newline': 'export function main(): void { if (true) return\n1; else return; }',
  'throw-comment-newline': 'export function main(): void { if (true) throw /*\n*/ { name: "E", message: "bad" }; }',
  'non-boolean': 'export function main(): void { if (1) return; }',
  'wrong-return': 'function f(): number { if (true) return "bad"; else return 1; } export function main(): void {}',
  'missing-return': 'function f(x: boolean): number { if (x) return 1; } export function main(): void {}',
  'break-outside-loop': 'export function main(): void { if (true) break; }',
  'continue-outside-loop': 'export function main(): void { if (true) return; else continue; }',
};

function artifacts(directory) {
  if (!fs.existsSync(directory)) return {};
  const files = fs.readdirSync(directory, { recursive: true }).filter(file =>
    fs.statSync(path.join(directory, file)).isFile());
  return Object.fromEntries(files.map(file => [file, fs.readFileSync(path.join(directory, file))]));
}

for (const [name, source] of Object.entries({ ...valid, ...invalid })) {
  test('if compile raw diagnostics, JS/maps and runtime match frozen JVM: ' + name, () => {
    const project = fs.mkdtempSync('/tmp/opencode/deal-if-parity-');
    try {
      const entry = path.join(project, 'src/main.deal');
      const output = path.join(project, 'out');
      const diagnostics = path.join(project, 'diagnostics.json');
      fs.mkdirSync(path.dirname(entry));
      fs.writeFileSync(entry, source);
      fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
        languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
      }));
      const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
      const expected = invoke('java', ['-cp', frozen, 'deal.Main', ...args]);
      assert.equal(expected.status === 0, Object.hasOwn(valid, name), expected.stderr);
      const expectedDiagnostics = fs.readFileSync(diagnostics);
      const expectedArtifacts = artifacts(output);
      let expectedRuntime;
      if (expected.status === 0) {
        assert.ok(Object.hasOwn(expectedArtifacts, 'main.js'));
        assert.ok(Object.hasOwn(expectedArtifacts, 'main.deal.map.json'));
        expectedRuntime = invoke(process.execPath, [path.join(output, 'main.js')]);
        assert.equal(expectedRuntime.status, 0, expectedRuntime.stderr);
      } else {
        assert.deepEqual(expectedArtifacts, {});
      }
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics);
      const actual = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(actual.status, expected.status, actual.stderr);
      assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics, 'raw diagnostic bytes');
      assert.deepEqual(artifacts(output), expectedArtifacts, 'all generated bytes, including JS and maps');
      if (expectedRuntime) {
        assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), expectedRuntime);
      }
    } finally {
      fs.rmSync(project, { recursive: true, force: true });
    }
  });
}
