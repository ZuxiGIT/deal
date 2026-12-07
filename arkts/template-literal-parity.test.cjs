const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');

const { runCommand } = require('./src/main.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { LiteralExpr, TemplateLiteralExpr, VariableDeclaration } = require('./src/ast/nodes.ets');
const { frozenJvmClasses, compileAdapters } = require('./test-tools/frozen-jvm.cjs');

const root = path.resolve(__dirname, '..');
const classpath = compileAdapters(frozenJvmClasses());

function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000,
  });
  if (result.error) throw result.error;
  return result;
}

function jvmParse(file, source) {
  const result = invoke('java', ['-cp', classpath, 'deal.arkts.test.ParserDumpMain', file, source]);
  assert.equal(result.status, 0, result.stderr);
  return result.stdout.replace(/\n$/, '');
}

function artifacts(directory) {
  if (!fs.existsSync(directory)) return {};
  const files = fs.readdirSync(directory, { recursive: true }).filter(file =>
    fs.statSync(path.join(directory, file)).isFile());
  return Object.fromEntries(files.map(file => [file, fs.readFileSync(path.join(directory, file))]));
}

// Parser inputs: the text part slice is the observable that diverged. Each
// source exercises one escape family while keeping the interpolation and
// raw-span coordinates that must not move.
const parserCases = {
  'escapes': 'let s: string = `a\\tb\\nc\\rd\\be\\ff\\vg\\0h`;',
  'crlf-normalization': 'let s: string = `a\r\nb\rc`;',
  'escaped-delimiters': 'let s: string = `a\\`b\\${c}`;',
  'line-continuations': 'let s: string = `a\\\nb\\\r\nc`;',
  'hex-and-unicode': 'let s: string = `a\\x41\\u0042\\u{1F600}`;',
  'interpolated-text': 'let s: string = `a\\tb${x}c\\nd`;',
  'nested-template': 'let s: string = `outer ${`inner\\t${x}`} tail`;',
  'backslash-pairs': 'let s: string = `a\\\\b`;',
};

test('template literal parser values and spans match frozen JVM V16 parsing', () => {
  for (const [name, source] of Object.entries(parserCases)) {
    const file = name + '.deal';
    assert.equal(runCommand(['parse', file, source]), jvmParse(file, source), name);
  }
});

test('legacy parser keeps raw template text and unchanged spans', () => {
  const source = 'let s: string = `a\\tb`;';
  const lexed = new Lexer(source, 'legacy.deal').tokenize();
  assert.equal(lexed.diagnostics.length, 0);
  const parsed = new Parser(lexed.tokens, 'legacy.deal', lexed.directiveEvents).parse();
  assert.equal(parsed.diagnostics.length, 0);
  const declaration = parsed.program.statements[0];
  assert.ok(declaration instanceof VariableDeclaration);
  const template = declaration.initializer;
  assert.ok(template instanceof TemplateLiteralExpr);
  assert.equal(template.parts.length, 1);
  const part = template.parts[0];
  assert.ok(part instanceof LiteralExpr);
  assert.equal(part.value.value, 'a\\tb');
  assert.deepEqual(
    [part.span.startLine, part.span.startColumn, part.span.endLine, part.span.endColumn],
    [1, source.indexOf('`') + 2, 1, source.indexOf('`;')]);
  assert.equal(part.span.endScalarOffset - part.span.startScalarOffset, 4);
});

// Project fixtures cover the same escape families through AST value, emitted
// JavaScript, the source map and the executed program. The emitted bytes and
// the runtime result are compared directly; neither is normalized.
const fixtures = {
  'escapes': 'export function main(): void {\n'
    + '  const text: string = `a\\tb\\nc\\rd\\be\\ff\\vg`;\n'
    + '  console.log(text);\n'
    + '  console.error(text);\n'
    + '}',
  'crlf-normalization': 'export function main(): void {\n'
    + '  const text: string = `one\r\ntwo\rthree`;\n'
    + '  console.log(text);\n'
    + '}',
  'escaped-delimiters': 'export function main(): void {\n'
    + '  const text: string = `a\\`b\\${c}`;\n'
    + '  console.log(text);\n'
    + '}',
  'line-continuations': 'export function main(): void {\n'
    + '  const text: string = `one\\\ntwo\\\r\nthree`;\n'
    + '  console.log(text);\n'
    + '}',
  'hex-and-unicode': 'export function main(): void {\n'
    + '  const text: string = `\\x41\\u0042\\u{1F600}`;\n'
    + '  console.log(text);\n'
    + '}',
  'interpolations': 'export function main(): void {\n'
    + '  const n: number = 2;\n'
    + '  const text: string = `x${n}y${n + 1}`;\n'
    + '  console.log(text);\n'
    + '}',
  'nested-template': 'export function main(): void {\n'
    + '  const n: number = 7;\n'
    + '  const text: string = `outer ${`inner ${n}`} tail`;\n'
    + '  console.log(text);\n'
    + '}',
};

test('template literal compile artifacts, maps and runtime match frozen JVM', () => {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-template-literal-parity-'));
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
      const expectedDiagnostics = fs.readFileSync(diagnostics);
      const expectedArtifacts = artifacts(output);
      assert.ok(Object.keys(expectedArtifacts).includes('main.js'), name + ' JVM main artifact');
      assert.ok(Object.keys(expectedArtifacts).includes('main.deal.map.json'), name + ' JVM map artifact');
      const expectedRuntime = invoke(process.execPath, [path.join(output, 'main.js')]);
      assert.equal(expectedRuntime.status, 0, name + ' frozen JVM runtime: ' + expectedRuntime.stderr);
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });

      const arkts = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(arkts.status, jvm.status, name + ' exit status');
      assert.equal(arkts.status, 0, name + ' ArkTS compile: ' + arkts.stderr);
      assert.ok(fs.readFileSync(diagnostics).equals(expectedDiagnostics), name + ' diagnostics bytes');
      const actualArtifacts = artifacts(output);
      assert.deepEqual(Object.keys(actualArtifacts).sort(), Object.keys(expectedArtifacts).sort(),
        name + ' artifact paths');
      for (const file of Object.keys(expectedArtifacts)) {
        assert.ok(actualArtifacts[file].equals(expectedArtifacts[file]), name + ' artifact bytes: ' + file);
      }
      const actualRuntime = invoke(process.execPath, [path.join(output, 'main.js')]);
      assert.deepEqual(
        [actualRuntime.status, actualRuntime.signal, actualRuntime.stdout, actualRuntime.stderr],
        [expectedRuntime.status, expectedRuntime.signal, expectedRuntime.stdout, expectedRuntime.stderr],
        name + ' runtime stdout/stderr/status');
    }
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
});
