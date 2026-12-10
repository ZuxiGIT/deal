const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { runCommand } = require('./src/main.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { frozenJvmClasses, compileAdapters } = require('./test-tools/frozen-jvm.cjs');
const classes = frozenJvmClasses();
const classpath = compileAdapters(classes);
const root = path.resolve(__dirname, '..');
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-hex-parity-'));
test.after(() => fs.rmSync(work, { recursive: true, force: true }));

const valid = [
  '0x2000', '0X2000', '0x0', '0Xabcdef', '0xAbCdEf', '0x0_0', '0xF_F',
  '0x1e2', '0x1E2', '0x1e+2', '0x1E-2', '-0x0', '-0x2000',
  '0x1fffffffffffff', '0x20000000000000', '0x20000000000001',
  '0x20000000000003', '0x1000000000000081', '0xffffffffffffffff',
  '0x1' + '0'.repeat(255), '0x' + 'f'.repeat(256),
  '0x' + 'f'.repeat(13) + '8' + '0'.repeat(242),
  '0x1' + '0'.repeat(256), '0x' + '0'.repeat(300) + '2000',
];
const malformed = [
  '0x', '0X', '0x;', '0xg', '0xG12', '0x12g34', '0x_1', '0x1_',
  '0x1__2', '0x__', '0x1_$tail', '0x1foo', '0x12z', '0x1nfoo',
  '0x1.2', '0x1e+name', '0x1e-', '0x1😀', '0x😀', '0x\r\n', '0x1n',
  '0XFFn', '0x1_2n', '0x1_n',
];

for (const [index, source] of [...valid, ...malformed, '/*😀*/\r\n\t0x12g',
  '0x1.toString 0x1.. 0x1/*next*/+0Xf', '0x1e+2 0x1p2 0x1e2'].entries()) {
  test(`hex lexer ${index} retains canonical tokens, ranges and diagnostic notes`, () => {
    const file = 'hex.deal';
    const expected = spawnSync('java', ['-cp', classpath,
      'deal.arkts.test.LexerDumpMain', file, source], { encoding: 'utf8', timeout: 120000 });
    assert.ifError(expected.error);
    assert.equal(expected.status, 0, expected.stderr);
    assert.equal(runCommand(['lex', file, source]), expected.stdout.replace(/\n$/, ''), source);
  });
}

test('hex and UTF-16 dump transport retain raw JVM bytes through loop and coalescing syntax', () => {
  for (const source of [
    '/*😀*/\r\nexport function main(): void { for (let i=0x0; i<0x2; i+=0x1) if(true) console.log("😀"); }',
    'function f(): number { if(true) return\r\n0x1n; else return 0x2; }',
    'export function main(): void { let x=0x2000??0x1; console.log(x "😀"); }',
    'const label="\\uD83D"; const value=0x2000;',
  ]) {
    // The existing ParserDumpMain adapter renders ForStatement as (Stmt?);
    // C-style loops are covered here at token transport and by compile-byte tests.
    const commands = source.includes('for (') ? [['lex', 'LexerDumpMain']]
      : [['lex', 'LexerDumpMain'], ['parse', 'ParserDumpMain']];
    for (const [command, oracle] of commands) {
      const expected = spawnSync('java', ['-cp', classpath,
        'deal.arkts.test.' + oracle, 'hex-transport.deal', source], { timeout: 120000 });
      assert.ifError(expected.error);
      assert.equal(expected.status, 0, expected.stderr.toString());
      const actual = spawnSync(process.execPath, [path.join(__dirname, 'host-run.cjs'),
        command, 'hex-transport.deal', source], { timeout: 120000 });
      assert.ifError(actual.error);
      assert.equal(actual.status, 0, actual.stderr.toString());
      assert.deepEqual(Buffer.concat([actual.stdout, Buffer.from('\n')]), expected.stdout);
    }
  }
});

function assertParserDump(source) {
  const file = 'hex-parser.deal';
  const expected = spawnSync('java', ['-cp', classpath,
    'deal.arkts.test.ParserDumpMain', file, source], { encoding: 'utf8', timeout: 120000 });
  assert.ifError(expected.error);
  assert.equal(expected.status, 0, expected.stderr);
  assert.equal(runCommand(['parse', file, source]), expected.stdout.replace(/\n$/, ''), source);
}

for (const [index, value] of valid.entries()) {
  test(`hex parser ${index} retains canonical values, raw AST spans and diagnostics`, () => {
    assertParserDump(`const n: number = ${value};`);
  });
}

const binaryValid = ['0b0', '0B0', '0b1', '0B101', '0b10_01', '0b1_0_1',
  '0b1' + '0'.repeat(53), '0b1' + '0'.repeat(53) + '1',
  '0b1' + '0'.repeat(54) + '1', '0b' + '1'.repeat(256),
  '0b1' + '0'.repeat(1024)];
for (const [index, value] of binaryValid.entries()) {
  test(`binary parser ${index} retains canonical values, raw AST spans and diagnostics`, () => {
    assertParserDump(`const n: number = ${value};`);
  });
}

for (const [index, value] of ['0b102', '0b', '0b1__0', '0b1_', '0b1n',
  '0B1_0n'].entries()) {
  test(`rejected binary literal ${index} retains canonical tokens and exact diagnostics`, () => {
    assertParserDump(`const n: number = ${value};`);
  });
}

for (const value of ['10000000', '999999999999999', '1e15', '0.0001', '5e-324']) {
  test(`parser dump keeps its own canonical small-integral branch for ${value}`, () => {
    assertParserDump(`const n: number = ${value};`);
  });
}

for (const [index, operand] of ['0x1n', '0XFFn', '0x1_2n', '\n0x1n', '\r\n0XFFn',
  '/*\n*/0x1_2n'].entries()) {
  test(`rejected hex BigInt return ${index} retains raw AST spans and exact diagnostics`, () => {
    assertParserDump(`function f(): number { return ${operand}; }`);
    const directory = project('bigint-return-' + index,
      `export function main(): void { return ${operand}; }\n`);
    const expected = compile('jvm', directory);
    assert.equal(expected.status, 1);
    assert.deepEqual(JSON.parse(expected.diagnostics).diagnostics.map(item => item.code),
      operand.includes('\n') ? ['E1007', 'E1042'] : ['E1042']);
    assert.deepEqual(compile('arkts', directory), expected);
  });
}

function snapshot(directory) {
  const files = {};
  if (!fs.existsSync(directory)) return files;
  for (const entry of fs.readdirSync(directory, { recursive: true, withFileTypes: true })) {
    if (entry.isFile()) {
      const file = path.join(entry.parentPath, entry.name);
      files[path.relative(directory, file)] = fs.readFileSync(file);
    }
  }
  return files;
}

function compile(side, directory) {
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  fs.rmSync(output, { recursive: true, force: true });
  fs.rmSync(diagnostics, { force: true });
  const args = ['compile', path.join(directory, 'src/main.deal'), '--backend', 'js',
    '--output', output, '--diagnostics-json', diagnostics];
  const command = side === 'jvm' ? ['java', '-cp', classes, 'deal.Main']
    : [process.execPath, 'arkts/host-run.cjs'];
  const result = spawnSync(command[0], [...command.slice(1), ...args],
    { cwd: root, encoding: 'utf8', timeout: 120000 });
  assert.ifError(result.error);
  const runtime = result.status === 0 ? spawnSync(process.execPath, ['main.js'],
    { cwd: output, encoding: 'utf8', timeout: 120000 }) : null;
  if (runtime) assert.ifError(runtime.error);
  return {
    status: result.status,
    diagnostics: fs.existsSync(diagnostics) ? fs.readFileSync(diagnostics) : null,
    files: snapshot(output),
    runtime: runtime && { status: runtime.status, stdout: runtime.stdout, stderr: runtime.stderr },
  };
}

function project(name, source) {
  const directory = path.join(work, name);
  fs.mkdirSync(path.join(directory, 'src'), { recursive: true });
  fs.writeFileSync(path.join(directory, 'src/main.deal'), source);
  fs.writeFileSync(path.join(directory, 'deal.json'),
    JSON.stringify({ languageVersion: '1.6', backend: 'js', moduleRoots: ['src'] }) + '\n');
  return directory;
}

test('Messenger 0x2000 literal retains unnormalized JVM diagnostics, JS/maps and runtime bytes', () => {
  const directory = project('messenger-hex',
    'export function main(): void { console.log(String(0x2000)); }\n');
  const expected = compile('jvm', directory);
  assert.equal(expected.status, 0);
  assert.deepEqual(expected.runtime, { status: 0, stdout: '8192\n', stderr: '' });
  assert.deepEqual(compile('arkts', directory), expected);
  assert.ok(Object.keys(expected.files).some(file => file.endsWith('.map.json')));
});

test('hex binary64 values retain unnormalized JVM diagnostics, JS/maps and runtime bytes', () => {
  const source = 'export function main(): void {\n' + valid.map(value =>
    `  console.log(String(${value}));`).join('\n') + '\n  console.log(String(1 / -0x0));\n}\n';
  const directory = project('values', source);
  const expected = compile('jvm', directory);
  assert.equal(expected.status, 0);
  assert.equal(expected.runtime.status, 0);
  const actual = compile('arkts', directory);
  assert.equal(actual.status, expected.status);
  assert.deepEqual(actual.diagnostics, expected.diagnostics);
  assert.deepEqual(actual.runtime, expected.runtime);
  assert.deepEqual(actual.files['main.deal.map.json'], expected.files['main.deal.map.json']);
  assert.deepEqual(actual.files, expected.files);
  assert.ok(Object.keys(actual.files).some(file => file.endsWith('.map.json')));
});

test('binary radix binary64 values retain unnormalized JVM diagnostics, JS/maps and runtime bytes', () => {
  const source = 'export function main(): void {\n' + binaryValid.map(value =>
    `  console.log(String(${value}));`).join('\n') + '\n  console.log(String(1 / -0b0));\n}\n';
  const directory = project('binary-values', source);
  const expected = compile('jvm', directory);
  assert.equal(expected.status, 0);
  assert.equal(expected.runtime.status, 0);
  assert.deepEqual(compile('arkts', directory), expected);
});

test('decimal emission preserves canonical edge values and source maps with the shared formatter', () => {
  const values = ['0', '-0', '0.1', '0.001', '0.0001', '9999999', '10000000', '1e23',
    '5e-324', '1e-323', '2.225073858507201e-308', '2.2250738585072014e-308',
    '1.7976931348623157e308', '9007199254740993', '-1.7976931348623157e308', '1e309'];
  const directory = project('decimal-values', 'export function main(): void {\n'
    + values.map(value => `console.log(String(${value}));`).join('\n') + '\n}\n');
  const expected = compile('jvm', directory);
  assert.equal(expected.status, 0);
  assert.equal(expected.runtime.status, 0);
  assert.deepEqual(compile('arkts', directory), expected);
});

// Unmodified HEAD reproduces these inherited delimiter/UTF-16 failures without
// hex syntax. Keep controls exercising the prerequisite repairs independently.
for (const [index, value] of ['1 .2', '30-', '1😀'].entries()) {
  test(`non-hex prerequisite control ${index} preserves exact frozen diagnostic bytes`, () => {
    const directory = project('control-' + index,
      `/*😀*/\r\nexport function main(): void {\r\n\tconsole.log(${value});\r\n}\r\n`);
    const expected = compile('jvm', directory);
    assert.equal(expected.status, 1);
    assert.deepEqual(compile('arkts', directory), expected);
  });
}

for (const [index, value] of malformed.entries()) {
  test(`hex compile rejection ${index} retains unnormalized JVM diagnostics and no artifacts`, () => {
    const directory = project('invalid-' + index,
      `/*😀*/\r\nexport function main(): void {\r\n\tconsole.log(${value});\r\n}\r\n`);
    const expected = compile('jvm', directory);
    assert.equal(expected.status, 1, value);
    const actual = compile('arkts', directory);
    assert.deepEqual(actual, expected, value);
    assert.deepEqual(actual.files, {});
  });
}

for (const [index, value] of ['0b102', '0b', '0b1__0', '0b1_', '0b10n', '0B1_0n'].entries()) {
  test(`binary compile rejection ${index} retains unnormalized JVM diagnostics and no artifacts`, () => {
    const directory = project('invalid-binary-' + index,
      `/*😀*/\r\nexport function main(): void {\r\n\tconsole.log(${value});\r\n}\r\n`);
    const expected = compile('jvm', directory);
    assert.equal(expected.status, 1, value);
    const actual = compile('arkts', directory);
    assert.deepEqual(actual, expected, value);
    assert.deepEqual(actual.files, {});
  });
}

test('default lexer stays legacy; hex and binary admission does not broaden other radices or decimal separators', () => {
  for (const source of ['0x2000', '0XFF', '0x1_2']) {
    const result = new Lexer(source, 'legacy.deal').tokenize();
    assert.deepEqual(result.tokens.slice(0, -1).map(token => token.lexeme), ['0', source.slice(1)]);
    assert.equal(result.diagnostics.length, 0);
  }
  for (const source of ['0o777', '1_000']) {
    const legacy = new Lexer(source, 'legacy.deal').tokenize();
    const modern = new Lexer(source, 'legacy.deal', false, true).tokenize();
    assert.deepEqual(modern.tokens, legacy.tokens);
  }
  for (const source of ['0b101', '0B1_010']) {
    const legacy = new Lexer(source, 'legacy.deal').tokenize();
    assert.deepEqual(legacy.tokens.slice(0, -1).map(token => token.lexeme), ['0', source.slice(1)]);
    assert.equal(legacy.diagnostics.length, 0);
    const modern = new Lexer(source, 'legacy.deal', false, true).tokenize();
    assert.deepEqual(modern.tokens.slice(0, -1).map(token => token.lexeme), [source]);
    assert.equal(modern.diagnostics.length, 0);
  }
});
