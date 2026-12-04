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
const commands = [
  [process.execPath, path.join(repo, 'arkts/host-run.cjs')],
  ['java', '-cp', jvmClasses, 'deal.Main'],
];

function makeProject(name, roots, files) {
  const project = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-discovery-' + name + '-'));
  fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: roots,
  }) + '\n');
  for (const [relative, source] of Object.entries(files)) {
    const target = path.join(project, relative);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    if (source === null) {
      fs.mkdirSync(target, { recursive: true });
      fs.writeFileSync(path.join(target, 'ordinary.txt'), 'directory');
    } else {
      fs.writeFileSync(target, source);
    }
  }
  return project;
}

function filesBelow(directory) {
  if (!fs.existsSync(directory)) return {};
  const snapshot = {};
  for (const relative of fs.readdirSync(directory, { recursive: true }).sort()) {
    const full = path.join(directory, relative);
    if (fs.statSync(full).isFile()) snapshot[relative] = fs.readFileSync(full);
  }
  return snapshot;
}

function compile(command, project) {
  const entry = path.join(project, 'src/main.deal');
  const output = path.join(project, 'out');
  const diagnostics = path.join(project, 'diagnostics.json');
  fs.rmSync(output, { recursive: true, force: true });
  fs.rmSync(diagnostics, { force: true });
  const result = spawnSync(command[0], [...command.slice(1), 'compile', entry,
    '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics],
  { cwd: repo, encoding: 'utf8' });
  return {
    status: result.status,
    diagnostics: fs.existsSync(diagnostics) ? fs.readFileSync(diagnostics) : null,
    artifacts: filesBelow(output),
  };
}

const fixtures = [
  ['unused-valid', ['src'], {
    'src/main.deal': 'export function main(): void {}\n',
    'src/unused.deal': 'export function value(): number { return 7; }\n',
  }],
  ['unused-invalid', ['src'], {
    'src/main.deal': 'export function main(): void {}\n',
    'src/unused.deal': 'const ;\n',
  }],
  ['index-import', ['src'], {
    'src/main.deal': 'import * as lib from "./lib";\n'
      + 'export function main(): void { console.log(String(lib.value())); }\n',
    'src/lib/index.deal': 'export function value(): number { return 7; }\n',
  }],
  ['root-priority', ['src', 'libsrc'], {
    'src/main.deal': 'import * as lib from "lib";\n'
      + 'export function main(): void { console.log(String(lib.value())); }\n',
    'src/lib.deal': 'export function value(): number { return 7; }\n',
    'libsrc/lib.deal': 'export function value(): number { return 9; }\n',
  }],
  ['outside-relative', ['elsewhere'], {
    'src/main.deal': 'import * as lib from "./lib";\n'
      + 'export function main(): void { console.log(String(lib.value())); }\n',
    'src/lib.deal': 'export function value(): number { return 7; }\n',
  }],
  ['directory-candidate', ['src'], {
    'src/main.deal': 'export function main(): void {}\n',
    'src/foo.deal': null,
  }],
];

test('host module discovery matches frozen JVM reachable project behavior', () => {
  for (const [name, roots, files] of fixtures) {
    const project = makeProject(name, roots, files);
    const actual = compile(commands[0], project);
    assert.ok(actual.diagnostics !== null, name);
    if (hasJvm) {
      const expected = compile(commands[1], project);
      assert.equal(actual.status, expected.status, name);
      assert.deepEqual(actual.diagnostics, expected.diagnostics, name + ' diagnostics');
      assert.deepEqual(actual.artifacts, expected.artifacts, name + ' artifacts');
    }
    if (name === 'unused-invalid') {
      assert.equal(actual.status, 0, 'unreachable invalid source is not admitted');
    }
    if (name === 'index-import') {
      assert.ok(Object.keys(actual.artifacts).some(file => file.endsWith('/index.js')));
    }
  }
});
