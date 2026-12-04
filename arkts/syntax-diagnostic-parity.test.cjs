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
  'async-await/await-42-no-crash.deal',
  'async-await/await-not-call.deal',
  'async-await/await-as-variable-identifier.deal',
  'lexer/unsupported-string-escape-rejected.deal',
  'parser/subset-bare-async-function.deal',
  'parser/subset-bare-function-call.deal',
  'parser/subset-bare-function.deal',
  'parser/subset-constructor-field.deal',
  'parser/subset-constructor-optional.deal',
  'modules/type_identity_model.deal',
  'types/support/nullable_class_lib.deal',
  'v12-snippets/reserved-field-name-reject.deal',
  'v12-snippets/unknown-after-token.deal',
  'v12-snippets/unsupported-escape-reject.deal',
  'v12-snippets/unsupported-hex-escape-reject.deal',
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

for (const fixture of fixtures) {
  test(`${fixture} matches frozen JVM syntax diagnostics at the same paths`,
    { skip: hasJvm ? false : 'frozen JVM production classes are unavailable' }, () => {
      const source = fs.readFileSync(path.join(repo, 'test/conformance/frontend', fixture), 'utf8')
        .replace(metadata, '');
      const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-syntax-diagnostic-'));
      fs.mkdirSync(path.join(directory, 'src'), { recursive: true });
      fs.writeFileSync(path.join(directory, 'src/main.deal'), source);
      fs.writeFileSync(path.join(directory, 'deal.json'),
        JSON.stringify({ languageVersion: '1.6', backend: 'js', moduleRoots: ['src'] }) + '\n');

      const expected = run(jvmCommand, directory);
      const actual = run(hostCommand, directory);

      assert.equal(actual.status, expected.status);
      assert.deepEqual(actual.diagnostics, expected.diagnostics);
      assert.deepEqual(Object.keys(actual.files).sort(), Object.keys(expected.files).sort());
      for (const file of Object.keys(expected.files)) {
        assert.deepEqual(actual.files[file], expected.files[file], file);
      }
    });
}
