const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');

const classes = frozenJvmClasses();
const repo = path.resolve(__dirname, '..');
const main = 'export function main(): void {}\n';
const manifest = { languageVersion: '1.6', backend: 'js', moduleRoots: ['src'] };

function project(t, sources, manifestBytes = JSON.stringify(manifest)) {
  const directory = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'deal-source-utf8-')));
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  fs.writeFileSync(path.join(directory, 'deal.json'), manifestBytes);
  for (const [file, source] of Object.entries(sources)) {
    const target = path.join(directory, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, source);
  }
  return directory;
}

function compare(directory, status, checkReport) {
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  const args = ['compile', path.join(directory, 'src/main.deal'), '--backend', 'js',
    '--output', output, '--diagnostics-json', diagnostics];
  function compile(command, prefix) {
    const result = spawnSync(command, [...prefix, ...args], { cwd: repo, timeout: 120000 });
    if (result.error) throw result.error;
    assert.equal(result.status, status, result.stderr.toString());
    const artifacts = fs.existsSync(output)
      ? Object.fromEntries(fs.readdirSync(output, { recursive: true }).sort()
        .filter(file => fs.statSync(path.join(output, file)).isFile())
        .map(file => [file, fs.readFileSync(path.join(output, file))]))
      : {};
    return { diagnostics: fs.readFileSync(diagnostics), artifacts };
  }
  const expected = compile('java', ['-cp', classes, 'deal.Main']);
  checkReport(JSON.parse(expected.diagnostics));
  fs.rmSync(output, { recursive: true, force: true });
  fs.rmSync(diagnostics);
  const actual = compile(process.execPath, [path.join(__dirname, 'host-run.cjs')]);
  if (!actual.diagnostics.equals(expected.diagnostics)) {
    assert.fail(`raw diagnostics differ:\nexpected: ${expected.diagnostics}\nactual: ${actual.diagnostics}`);
  }
  assert.deepEqual(actual.artifacts, expected.artifacts, 'raw artifact bytes');
  if (status !== 0) assert.deepEqual(actual.artifacts, {});
  return actual.artifacts;
}

function checkReadErrors(report, directory, lengths) {
  assert.equal(report.status, 'rejected');
  assert.deepEqual(report.files, []);
  const expected = Object.keys(lengths).sort().map(name => {
    const file = path.join(directory, name);
    const length = lengths[name];
    return {
      code: 'E2003',
      message: `Cannot read module: ${file} (Input length = ${length})`,
      notes: [{ message: `missing anchor: unreadable module path '${file}'` }],
      responsibility: 'SOURCE_CONTRACT',
      severity: 'error',
    };
  });
  assert.deepEqual(report.diagnostics, expected);
}

const malformedFour = Buffer.from([0xf0, 0x9f, 0x41, 0x0a]);
test('malformed entry source reports the complete four-byte candidate', t => {
  const directory = project(t, { 'src/main.deal': Buffer.concat([Buffer.from(main + '// '), malformedFour]) });
  compare(directory, 1, report => checkReadErrors(report, directory, { 'src/main.deal': 4 }));
});

test('reachable source and declaration failures match Files.readString malformed lengths', t => {
  const cases = [
    ['stray-continuation', [0x80], 1],
    ['invalid-lead', [0xf8, 0x80, 0x80, 0x80], 1],
    ['two-overlong', [0xc0, 0x80], 1],
    ['two-bad-tail', [0xc2, 0x41], 1],
    ['two-truncated', [0xdf], 1],
    ['three-bad-second', [0xe2, 0x41, 0x80], 3],
    ['three-bad-third', [0xe2, 0x82, 0x41], 3],
    ['three-overlong', [0xe0, 0x9f, 0xbf], 3],
    ['three-surrogate', [0xed, 0xa0, 0x80], 3],
    ['three-truncated-lead', [0xe2], 1],
    ['three-truncated-valid-second', [0xe2, 0x82], 1],
    ['three-truncated-invalid-second', [0xe2, 0x41], 2],
    ['three-truncated-overlong', [0xe0, 0x9f], 2],
    ['four-bad-second', [0xf0, 0x41, 0x80, 0x80], 4],
    ['four-bad-fourth', [0xf1, 0x80, 0x80, 0x41], 4],
    ['four-overlong', [0xf0, 0x8f, 0xbf, 0xbf], 4],
    ['four-out-of-range', [0xf4, 0x90, 0x80, 0x80], 4],
    ['four-reserved-lead', [0xf7, 0x80, 0x80, 0x80], 4],
    ['four-truncated-lead', [0xf1], 1],
    ['four-truncated-two', [0xf1, 0x80], 1],
    ['four-truncated-three', [0xf1, 0x80, 0x80], 1],
    ['four-truncated-invalid-second', [0xf1, 0x41, 0x80], 1],
    ['four-truncated-reserved-lead', [0xf5, 0x80, 0x80], 1],
    ['first-malformed-only', [0xff, ...malformedFour], 1],
  ];
  const sources = {};
  const lengths = {};
  const imports = [];
  for (const [index, [name, bytes, length]] of cases.entries()) {
    const file = `src/${name}.deal`;
    sources[file] = Buffer.concat([Buffer.from('// é🚀\r\n// '), Buffer.from(bytes)]);
    lengths[file] = length;
    imports.push(`import * as d${index} from "./${name}";`);
  }
  sources['host/api.d.deal'] = Buffer.concat([Buffer.from('export function f(): void;\n// '), malformedFour]);
  lengths['host/api.d.deal'] = 4;
  sources['src/main.deal'] = imports.join('\n') + '\nimport * as host from "api";\n' + main;
  const directory = project(t, sources, JSON.stringify({
    ...manifest, externals: { api: { declaration: 'host/api.d.deal' } },
  }));
  compare(directory, 1, report => checkReadErrors(report, directory, lengths));
});

test('the same malformed bytes preserve the manifest REPORT-mode length and byte offset', t => {
  const prefix = Buffer.from('{\r\n  "🚀": "');
  const directory = project(t, { 'src/main.deal': malformedFour }, Buffer.concat([prefix, malformedFour]));
  compare(directory, 1, report => {
    assert.equal(report.status, 'rejected');
    assert.deepEqual(report.files, []);
    const [diagnostic] = report.diagnostics;
    assert.equal(report.diagnostics.length, 1);
    assert.equal(diagnostic.code, 'E2010');
    assert.match(diagnostic.message,
      new RegExp(`malformed byte sequence of length 2 begins at byte offset ${prefix.length}`));
  });
});

test('valid UTF-8 boundary scalars and literal replacement characters compile unchanged', t => {
  const directory = project(t, {
    'src/main.deal': '// \u007f\u0080\u07ff\u0800\ud7ff\ue000\ufffd\uffff\u{10000}\u{10ffff}\r\n'
      + 'export function main(): void { console.log("É:🌏:漢字:�"); }\n',
    'src/unreachable.deal': malformedFour,
  });
  const artifacts = compare(directory, 0, report => {
    assert.equal(report.status, 'accepted');
    assert.deepEqual(report.diagnostics, []);
  });
  assert.deepEqual(Object.keys(artifacts), ['deal/runtime.js', 'main.deal.map.json', 'main.js']);
});
