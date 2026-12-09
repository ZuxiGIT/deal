const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const { SyntaxSource } = require('./src/parser/syntax-source.ets');
const { spellType } = require('./src/parser/type-spelling.ets');

const evidence = process.env.DEAL_TYPE_RECOVERY_EVIDENCE;
function invoke(args) {
  const result = spawnSync(process.execPath, args, { encoding: 'utf8', timeout: 30000 });
  assert.ifError(result.error);
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}

for (const [family, type, value, observe, expected] of [
  ['array', 'number[]', '[]', 'String(cb().length)', '0\n'],
  ['record', 'Record<string, string>', '{}', 'cb()["status"] ?? "empty"', 'empty\n'],
]) {
  for (const grouped of [true, false]) {
    const name = `${grouped ? 'grouped' : 'ungrouped'}-${family}`;
    test(`v1.6 production compiles and executes ${name} arrow result`, t => {
      const dir = fs.mkdtempSync(path.join(evidence || os.tmpdir(), `deal-arrow-${name}-`));
      if (!evidence) t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
      const entry = path.join(dir, 'src/main.deal');
      const output = path.join(dir, 'out');
      const report = path.join(dir, 'diagnostics.json');
      fs.mkdirSync(path.dirname(entry));
      fs.writeFileSync(entry, `export function main(): void {\n  let cb = (): ${grouped ? `(${type})` : type} => { return ${value}; };\n  console.log(${observe});\n}\n`);
      fs.writeFileSync(path.join(dir, 'deal.json'), JSON.stringify({ languageVersion: '1.6', backend: 'js', moduleRoots: ['src'] }));
      const compiled = invoke([path.join(__dirname, 'host-run.cjs'), 'compile', entry,
        '--backend', 'js', '--output', output, '--diagnostics-json', report]);
      fs.writeFileSync(path.join(dir, 'compile.json'), JSON.stringify(compiled));
      assert.equal(compiled.status, 0, compiled.stderr || fs.readFileSync(report, 'utf8'));
      const executed = invoke([path.join(output, 'main.js')]);
      fs.writeFileSync(path.join(dir, 'execution.json'), JSON.stringify(executed));
      assert.deepEqual(executed, { status: 0, stdout: expected, stderr: '' });
    });
  }
}

test('v1.6 malformed generic field reports errors but retains the next declaration', () => {
  const source = 'class C { f: Array<number; }\nclass D { f: number; }';
  const result = SyntaxSource.parse(source, 'broken-field.deal');
  const diagnostics = result.diagnostics();
  const declarations = result.parsed.program.statements;
  if (evidence) fs.writeFileSync(path.join(evidence, 'recovered-ast.json'), JSON.stringify({
    source, diagnostics, declarations,
  }));
  assert.ok(diagnostics.some(d => d.severity === 'error'));
  assert.deepEqual(declarations.map(d => d.name), ['C', 'D']);
  const [field] = declarations[1].fields;
  assert.equal(field.name, 'f');
  assert.equal(spellType(field.type), 'number');
  assert.deepEqual([declarations[1].span.startLine, declarations[1].span.startColumn], [2, 1]);
});
