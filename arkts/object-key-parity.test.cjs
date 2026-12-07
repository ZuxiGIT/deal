const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs'), os = require('node:os'), path = require('node:path');
const test = require('node:test');
const root = path.resolve(__dirname, '..');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const jvmClasses = frozenJvmClasses();
const read = file => fs.readFileSync(file, 'utf8');
const metadata = /^\/\/ @(?:spec|description|expected|features):[^\n]*\n?/gm;
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-object-key-'));

function project(name, source) {
  const directory = path.join(work, name);
  fs.mkdirSync(path.join(directory, 'src'), { recursive: true });
  fs.writeFileSync(path.join(directory, 'src/main.deal'), source);
  fs.writeFileSync(path.join(directory, 'deal.json'),
    JSON.stringify({ languageVersion: '1.6', backend: 'js', moduleRoots: ['src'] }) + '\n');
  return directory;
}

function compile(side, entry, output, diagnostics) {
  const args = ['compile', entry, '--backend', 'js', '--output', output,
    '--diagnostics-json', diagnostics];
  return side === 'jvm'
    ? spawnSync('java', ['-cp', jvmClasses, 'deal.Main', ...args],
      { cwd: root, encoding: 'utf8', timeout: 120000 })
    : spawnSync('node', ['arkts/host-run.cjs', ...args],
      { cwd: root, encoding: 'utf8', timeout: 120000 });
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

function runBoth(fixture) {
  const source = read(path.join(root, 'test/conformance/frontend/tables', fixture))
    .replace(metadata, '');
  const directory = project(fixture.replace('.deal', ''), source);
  const entry = path.join(directory, 'src/main.deal');
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  const results = {};
  for (const side of ['jvm', 'arkts']) {
    fs.rmSync(output, { recursive: true, force: true });
    fs.rmSync(diagnostics, { force: true });
    const result = compile(side, entry, output, diagnostics);
    results[side] = {
      status: result.status,
      diagnostics: fs.existsSync(diagnostics) ? fs.readFileSync(diagnostics) : null,
      files: snapshot(output)
    };
    fs.rmSync(output, { recursive: true, force: true });
    fs.rmSync(diagnostics, { force: true });
  }
  return results;
}

for (const fixture of ['object-literal-computed-key.deal', 'object-literal-string-key.deal']) {
  test(`${fixture} matches the frozen JVM at the same source and output paths`, () => {
    const result = runBoth(fixture);
    assert.equal(result.arkts.status, 0);
    assert.equal(result.jvm.status, result.arkts.status);
    assert.deepEqual(result.arkts.diagnostics, result.jvm.diagnostics);
    assert.deepEqual(Object.keys(result.arkts.files).sort(),
      Object.keys(result.jvm.files).sort());
    for (const file of Object.keys(result.jvm.files)) {
      assert.deepEqual(result.arkts.files[file], result.jvm.files[file], file);
    }
  });
}

for (const name of ['value', 'async', 'as', 'from', 'of', 'return', 'true', 'class']) {
  const accepted = ['value', 'async', 'as', 'from', 'of'].includes(name);
  test(`${name} shorthand admission matches the frozen JVM`, () => {
    const binding = accepted ? `const ${name}: number = 1;` : '';
    const directory = project('shorthand-' + name,
      `export function main(): void { ${binding} const record: Record<string, unknown> = { ${name} }; }`);
    const output = path.join(directory, 'out');
    const diagnostics = path.join(directory, 'diagnostics.json');
    const results = {};
    for (const side of ['jvm', 'arkts']) {
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });
      const result = compile(side, path.join(directory, 'src/main.deal'), output, diagnostics);
      results[side] = {
        status: result.status,
        diagnostics: fs.existsSync(diagnostics) ? fs.readFileSync(diagnostics) : null,
        files: snapshot(output),
      };
    }
    assert.equal(results.jvm.status, accepted ? 0 : 1);
    assert.deepEqual(results.arkts, results.jvm);
    if (!accepted) {
      assert.ok(JSON.parse(results.arkts.diagnostics).diagnostics.some(item => item.code === 'E1008'));
    }
  });
}

test('computed record keys guard duplicates after key and value evaluation', () => {
  const directory = project('computed-duplicate-runtime', [
    'function key(): string { console.log("key"); return "x"; }',
    'function value(): number { console.log("value"); return 1; }',
    'export function main(): void {',
    '  let t: Record<string, unknown> = { [key()]: value(), [key()]: value() };',
    '}',
    ''
  ].join('\n'));
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  const compiled = compile('arkts', path.join(directory, 'src/main.deal'), output, diagnostics);
  assert.equal(compiled.status, 0, compiled.stderr);
  assert.equal(read(diagnostics), '{"diagnostics":[],"files":[],"status":"accepted","version":3}');
  const executed = spawnSync('node', ['main.js'],
    { cwd: output, encoding: 'utf8', timeout: 120000 });
  assert.equal(executed.status, 1);
  assert.deepEqual(executed.stdout.trim().split('\n'), ['key', 'value', 'key', 'value']);
  assert.match(executed.stderr, /Duplicate Record key/);
});
