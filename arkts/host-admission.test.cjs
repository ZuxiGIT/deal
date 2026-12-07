const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
const host = require('./host-run.cjs');

const repo = path.resolve(__dirname, '..');
const jvmClasses = process.env.ARKTS_JVM_CLASSES
  || '/tmp/arkts-messenger-poc-parity.8eT29nbq/classes';
const hasJvm = fs.existsSync(path.join(jvmClasses, 'deal/Main.class'))
  && spawnSync('java', ['-version']).status === 0;
const hostCommand = [process.execPath, path.join(repo, 'arkts/host-run.cjs')];
const jvmCommand = ['java', '-cp', jvmClasses, 'deal.Main'];

function makeDirectory() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'deal-host-admission-'));
}

function writeProject(directory, manifest, source) {
  fs.mkdirSync(path.join(directory, 'src'), { recursive: true });
  fs.writeFileSync(path.join(directory, 'src/main.deal'),
    source || 'export function main(): void {}\n');
  if (manifest !== null) {
    fs.writeFileSync(path.join(directory, 'deal.json'), manifest);
  }
}

function snapshot(directory) {
  if (!fs.existsSync(directory)) {
    return {};
  }
  const result = {};
  const files = fs.readdirSync(directory, { recursive: true })
    .filter(file => fs.statSync(path.join(directory, file)).isFile()).sort();
  for (const file of files) {
    result[file] = fs.readFileSync(path.join(directory, file));
  }
  return result;
}

function run(command, directory) {
  const entry = path.join(directory, 'src/main.deal');
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  fs.rmSync(output, { recursive: true, force: true });
  fs.rmSync(diagnostics, { force: true });
  const result = spawnSync(command[0], [...command.slice(1), 'compile', entry,
    '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics],
  { cwd: repo, encoding: 'utf8' });
  return {
    status: result.status,
    diagnostics: fs.existsSync(diagnostics) ? fs.readFileSync(diagnostics) : null,
    artifacts: snapshot(output),
  };
}

function runBoth(directory) {
  const actual = run(hostCommand, directory);
  if (!hasJvm) {
    return { actual, expected: null };
  }
  const expected = run(jvmCommand, directory);
  assert.equal(expected.status, actual.status);
  assert.deepEqual(expected.diagnostics, actual.diagnostics);
  assert.deepEqual(expected.artifacts, actual.artifacts);
  return { actual, expected };
}

function report(actual) {
  assert.notEqual(actual.diagnostics, null);
  return JSON.parse(actual.diagnostics.toString('utf8'));
}

test('malformed UTF-8 is rejected only in reachable sources and declarations', () => {
  const directory = makeDirectory();
  const manifest = JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
    externals: { api: { declaration: 'host/api.d.deal' } }
  });
  try {
    writeProject(directory, manifest);
    const local = path.join(directory, 'src', 'util.deal');
    const external = path.join(directory, 'host', 'api.d.deal');
    fs.mkdirSync(path.dirname(external));
    const malformed = Buffer.from([0xff]);
    fs.writeFileSync(local, malformed);
    fs.writeFileSync(external, malformed);
    const unused = runBoth(directory).actual;
    assert.equal(unused.status, 0);

    for (const [specifier, file] of [['./util', local], ['api', external]]) {
      writeProject(directory, manifest,
        'import * as dependency from "' + specifier + '";\nexport function main(): void {}');
      const { actual } = runBoth(directory);
      assert.equal(actual.status, 1);
      const [diagnostic] = report(actual).diagnostics;
      assert.equal(diagnostic.code, 'E2003');
      assert.equal(diagnostic.message, 'Cannot read module: ' + file + ' (Input length = 1)');
      assert.deepEqual(actual.artifacts, {});
    }

    fs.writeFileSync(external, 'export function value(): number;');
    const accepted = runBoth(directory).actual;
    assert.equal(accepted.status, 0);
    assert.match(accepted.artifacts['main.js'].toString('utf8'), /\$rt\.loadHost\(.*"api"\);/);
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test('ancestor manifest ambiguity is rejected before reading either manifest', () => {
  const directory = makeDirectory();
  try {
    writeProject(directory, 'invalid outer manifest');
    const nearer = path.join(directory, 'src', 'deal.json');
    const farther = path.join(directory, 'deal.json');
    fs.writeFileSync(nearer, 'invalid inner manifest');
    const { actual } = runBoth(directory);
    assert.equal(actual.status, 1);
    const [diagnostic] = report(actual).diagnostics;
    assert.equal(diagnostic.code, 'E2010');
    assert.deepEqual(diagnostic.notes.map(note => note.message), [
      'missing anchor: ' + path.join(directory, 'src', 'main.deal') + ':1:1',
      'candidate manifest: ' + nearer,
      'candidate manifest: ' + farther
    ]);
    assert.deepEqual(actual.artifacts, {});
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test('strict UTF-8 manifest decode rejects malformed sequences', () => {
  const base = Buffer.from('{"languageVersion":"1.6","backend":"js","moduleRoots":["src"]}\n');
  const cases = [
    ['invalid-continuation', Buffer.from([0xe2, 0x41]), 1],
    ['truncated-sequence', Buffer.from([0xe2, 0x82]), 2],
    ['overlong-sequence', Buffer.from([0xc0, 0x80]), 1],
    ['cesu-8-surrogate', Buffer.from([0xed, 0xa0, 0x80]), 3],
    ['invalid-third-byte', Buffer.from([0xe2, 0x82, 0x28]), 2],
  ];
  for (const [name, bytes, length] of cases) {
    const directory = makeDirectory();
    writeProject(directory, null);
    fs.writeFileSync(path.join(directory, 'deal.json'),
      Buffer.concat([base.subarray(0, 12), bytes, base.subarray(12)]));
    const { actual } = runBoth(directory);
    assert.equal(actual.status, 1, name);
    assert.deepEqual(actual.artifacts, {}, name);
    const document = report(actual);
    assert.equal(document.status, 'rejected', name);
    assert.equal(document.files.length, 0, name);
    assert.equal(document.context, undefined, name);
    assert.equal(document.diagnostics[0].code, 'E2010', name);
    assert.match(document.diagnostics[0].message,
      new RegExp('malformed byte sequence of length ' + length
        + ' begins at byte offset 12'), name);
  }
});

test('normalized duplicate module roots reject with manifest facts', () => {
  const cases = [
    ['{"languageVersion":"1.6","backend":"js","moduleRoots":["src","src"]}\n', 'src', 5],
    ['{"languageVersion":"1.6","backend":"js","moduleRoots":["src","sub/../src"]}\n',
      'sub/../src', 12],
  ];
  for (const [manifest, configured, span] of cases) {
    const directory = makeDirectory();
    writeProject(directory, manifest);
    fs.mkdirSync(path.join(directory, 'src/sub'), { recursive: true });
    const { actual } = runBoth(directory);
    assert.equal(actual.status, 1);
    assert.deepEqual(actual.artifacts, {});
    const diagnostic = report(actual).diagnostics[0];
    assert.equal(diagnostic.code, 'E2010');
    assert.equal(diagnostic.reason, 'config.duplicate-root');
    assert.equal(diagnostic.operation, 'manifest.resolve');
    assert.equal(diagnostic.expected, 'distinct normalized root directories');
    assert.equal(diagnostic.actual, fs.realpathSync(path.join(directory, 'src')));
    assert.deepEqual(diagnostic.evidence.path, [{ kind: 'FIELD', name: 'moduleRoots' }]);
    assert.equal(diagnostic.range.at[3] - diagnostic.range.at[1], span);
    assert.match(diagnostic.message, new RegExp("'" + configured.replaceAll('/', '\\/')
      + "' resolve to the same directory"));
  }
});

test('missing external declaration rejects with manifest facts', () => {
  const directory = makeDirectory();
  writeProject(directory,
    '{"languageVersion":"1.6","backend":"js","moduleRoots":["src"],'
    + '"externals":{"host":{"declaration":"missing.d.deal"}}}\n');
  const { actual } = runBoth(directory);
  assert.equal(actual.status, 1);
  assert.deepEqual(actual.artifacts, {});
  const diagnostic = report(actual).diagnostics[0];
  assert.equal(diagnostic.code, 'E2010');
  assert.equal(diagnostic.reason, 'config.declaration-file');
  assert.equal(diagnostic.operation, 'manifest.resolve');
  assert.equal(diagnostic.actual, 'missing.d.deal');
  assert.equal(diagnostic.expected, 'existing regular readable declaration file');
  assert.deepEqual(diagnostic.evidence.path,
    [{ kind: 'FIELD', name: 'externals' }, { kind: 'FIELD', name: 'host' },
      { kind: 'FIELD', name: 'declaration' }]);
  assert.match(diagnostic.message,
    /is not an existing regular readable file: path does not exist: /);
});

test('duplicate external declarations reject with manifest facts', () => {
  const directory = makeDirectory();
  writeProject(directory,
    '{"languageVersion":"1.6","backend":"js","moduleRoots":["src"],'
    + '"externals":{"a":{"declaration":"decl.d.deal"},'
    + '"b":{"declaration":"sub/../decl.d.deal"}}}\n');
  fs.mkdirSync(path.join(directory, 'sub'), { recursive: true });
  fs.writeFileSync(path.join(directory, 'decl.d.deal'),
    'export function d(): void;\n');
  const canonical = fs.realpathSync(path.join(directory, 'decl.d.deal'));
  const { actual } = runBoth(directory);
  assert.equal(actual.status, 1);
  assert.deepEqual(actual.artifacts, {});
  const diagnostic = report(actual).diagnostics[0];
  assert.equal(diagnostic.code, 'E2010');
  assert.equal(diagnostic.reason, 'config.duplicate-declaration-file');
  assert.equal(diagnostic.operation, 'manifest.resolve');
  assert.equal(diagnostic.actual, canonical);
  assert.equal(diagnostic.expected, 'distinct declaration file per external specifier');
  assert.deepEqual(diagnostic.evidence.path,
    [{ kind: 'FIELD', name: 'externals' }, { kind: 'FIELD', name: 'b' },
      { kind: 'FIELD', name: 'declaration' }]);
  assert.match(diagnostic.message, /'a' and 'b' declare the same file/);
});

test('manifest-free projects use the frozen v1.6 defaults', () => {
  const directory = makeDirectory();
  writeProject(directory, null);
  const { actual } = runBoth(directory);
  assert.equal(actual.status, 0);
  assert.deepEqual(Object.keys(actual.artifacts).sort(),
    ['deal/runtime.js', 'main.deal.map.json', 'main.js']);
  assert.deepEqual(report(actual), {
    version: 3, status: 'accepted', files: [], diagnostics: [],
  });
});

test('failed publication never produces accepted diagnostics', () => {
  const directory = makeDirectory();
  writeProject(directory,
    '{"languageVersion":"1.6","backend":"js","moduleRoots":["src"]}\n');
  const entry = path.join(directory, 'src/main.deal');
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  fs.writeFileSync(output, 'prior output');
  try {
    for (const command of [jvmCommand, hostCommand]) {
      const result = spawnSync(command[0], [...command.slice(1), 'compile', entry,
        '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics],
      { cwd: repo, encoding: 'utf8' });
      assert.equal(result.status, 1, result.stderr);
      const document = JSON.parse(fs.readFileSync(diagnostics, 'utf8'));
      assert.equal(document.status, 'failed');
      assert.equal(document.failures[0].reason, 'publication.replace-failed');
      assert.equal(fs.readFileSync(output, 'utf8'), 'prior output');
    }
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test('empty moduleRoots admit an import-free explicit entry as unclassified', () => {
  const manifests = [
    '{"languageVersion":"1.6","backend":"js"}\n',
    '{"languageVersion":"1.6","backend":"js","moduleRoots":[]}\n',
  ];
  for (const manifest of manifests) {
    const directory = makeDirectory();
    writeProject(directory, manifest);
    const { actual } = runBoth(directory);
    assert.equal(actual.status, 0);
    const files = Object.keys(actual.artifacts).sort();
    assert.equal(files.length, 3);
    const artifact = files.find(file => file !== 'deal/runtime.js' && file.endsWith('.js'));
    assert.match(artifact, /^m[0-9a-f]{16}\.js$/);
    assert.ok(files.includes(artifact.replace(/\.js$/, '.deal.map.json')));
    assert.deepEqual(report(actual), {
      version: 3, status: 'accepted', files: [], diagnostics: [],
    });
  }
});

test('empty moduleRoots reject classes outside roots like the frozen JVM', () => {
  const manifests = [
    '{"languageVersion":"1.6","backend":"js"}\n',
    '{"languageVersion":"1.6","backend":"js","moduleRoots":[]}\n',
  ];
  for (const manifest of manifests) {
    const directory = makeDirectory();
    writeProject(directory, manifest,
      'export class C { x: number; } export function main(): void {}\n');
    const { actual } = runBoth(directory);
    assert.equal(actual.status, 1);
    assert.deepEqual(actual.artifacts, {});
    const diagnostic = report(actual).diagnostics[0];
    assert.equal(diagnostic.code, 'E2010');
    assert.match(diagnostic.message,
      /Class 'C' cannot be represented: the declaring module has no public module identity/);
    assert.deepEqual(diagnostic.range.at, [1, 8, 1, 30]);
  }
});

test('explicit entry outside a configured root stays unclassified', () => {
  const cases = [
    ['export function main(): void {}\n', 0],
    ['export class C { x: number; } export function main(): void {}\n', 1],
  ];
  for (const [source, status] of cases) {
    const directory = makeDirectory();
    writeProject(directory,
      '{"languageVersion":"1.6","backend":"js","moduleRoots":["root"]}\n', source);
    fs.mkdirSync(path.join(directory, 'root'), { recursive: true });
    const { actual } = runBoth(directory);
    assert.equal(actual.status, status);
    if (status === 0) {
      const artifact = Object.keys(actual.artifacts)
        .find(file => file !== 'deal/runtime.js' && file.endsWith('.js'));
      assert.match(artifact, /^m[0-9a-f]{16}\.js$/);
    } else {
      assert.deepEqual(actual.artifacts, {});
      assert.equal(report(actual).diagnostics[0].code, 'E2010');
    }
  }
});
