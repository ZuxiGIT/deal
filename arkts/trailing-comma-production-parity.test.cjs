const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
const { compileProjectJson } = require('./src/project/compile.ets');
const { projectInput } = require('./host-run.cjs');
const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
const classes = process.env.DEAL_SYNTAX_JVM_CLASSES;
assert.ok(classes, 'Set DEAL_SYNTAX_JVM_CLASSES to the current repaired production JVM classes');
const root = path.resolve(__dirname, '..');
function invoke(command, args) {
  const r = spawnSync(command, args, { cwd: root, encoding: 'utf8', timeout: 120000, maxBuffer: 64 * 1024 * 1024 });
  if (r.error) throw r.error;
  return { status: r.status, stdout: r.stdout, stderr: r.stderr };
}
function artifacts(directory) {
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true }).sort()
    .filter(name => fs.statSync(path.join(directory, name)).isFile())
    .map(name => [name, fs.readFileSync(path.join(directory, name))]));
}
const fixtures = {
  sync: { source: `function mark(value: number,): number { console.log(String(value,)); return value; }
function combine(left: number, right: number,): number { return left * 10 + right; }
export function main(): void {
  const plain: (x: number,) => number = function(x,): number { return x + 1; };
  const arrow: (x: number,) => number = (x,): number => plain(x,);
  console.log(String(combine(mark(2,), mark(3,),),));
  console.log(\`🛰️ \${arrow(4,)}\`,);
  console.log(String([1, 2,].length,),);
}`, expected: '2\n3\n23\n🛰️ 5\n2\n' },
  async: { source: `async function value(x: number,): Promise<number> { return x + 1; }
export async function worker(): Promise<number> {
  const cb: (n: number,) => Promise<number> = async (n,): Promise<number> => await value(n,);
  return await cb(6,);
}
export function main(): void {}`, expected: '{"$ok":true,"$value":7}\n', asyncExport: true },
  direct: { source: `function identity(n: number,): number { return n; }
export function main(): void { console.log(String(identity(2,),),); }`, expected: '2\n' },
};
for (const [name, fixture] of Object.entries(fixtures)) test(`trailing comma production: ${name}`, () => {
  const dir = fs.mkdtempSync('/tmp/opencode/deal-trailing-comma-production-');
  const entry = path.join(dir, 'src/main.deal');
  const output = path.join(dir, 'out');
  const diagnostics = path.join(dir, 'diagnostics.json');
  const adapter = path.join(dir, 'classes');
  const empty = path.join(dir, 'empty');
  const original = ModuleLowerer.prototype.buildUnit;
  try {
    fs.mkdirSync(path.dirname(entry), { recursive: true });
    fs.mkdirSync(adapter); fs.mkdirSync(empty);
    fs.writeFileSync(entry, fixture.source);
    fs.writeFileSync(path.join(dir, 'deal.json'), JSON.stringify({ languageVersion: '1.6', backend: 'js', moduleRoots: ['src'] }));
    const built = invoke('javac', ['--release', '21', '-proc:none', '-implicit:none', '-sourcepath', empty,
      '-cp', classes, '-d', adapter, path.join(__dirname, 'test-tools/AsyncEntryIrOracle.java')]);
    assert.equal(built.status, 0, built.stderr);
    const jvmIr = invoke('java', ['-cp', adapter + path.delimiter + classes, 'deal.arkts.test.AsyncEntryIrOracle', entry, output]);
    assert.equal(jvmIr.status, 0, jvmIr.stderr);
    const units = [];
    ModuleLowerer.prototype.buildUnit = function (...args) {
      const unit = original.apply(this, args);
      units.push(unit);
      return unit;
    };
    const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, output))));
    assert.equal(report.internalError, null);
    assert.ok(report.modules);
    const json = value => JSON.parse(CanonicalJson.serializeText(value));
    const id = value => value === null ? null : json(canonical.semanticIdJson(value));
    const actual = units.flatMap(unit => unit.ops.map(op => {
      const block = unit.bodyTable.opBlocks.get(op.opId) || null;
      const span = op.origin.span;
      return { module: unit.moduleId.path, opId: id(op.opId), result: id(op.result),
        operands: op.operands.map(id), contract: CanonicalJson.serializeText(canonical.toJson(op.contract)),
        parent: id(op.origin.parentOpId), block: id(block),
        blockIndex: block === null ? null : unit.bodyTable.blockOps.get(block).indexOf(op.opId),
        sourceId: op.origin.sourceId, span: [span.startLine, span.startColumn,
          span.endLine, span.endColumn, span.startScalarOffset, span.endScalarOffset] };
    }));
    const retained = process.env.DEAL_COMMA_PRODUCTION_EVIDENCE;
    const retain = (suffix, data) => { if (retained) fs.writeFileSync(path.join(retained, name + suffix), data); };
    retain('.deal', fixture.source);
    retain('.jvm-ir.jsonl', jvmIr.stdout);
    retain('.arkts-ir.jsonl', actual.map(row => JSON.stringify(row)).join('\n') + '\n');
    assert.ok(actual.length > 0);
    // Run independent artifact/runtime checks even if this wider IR comparison
    // discovers an unrelated lowering mismatch. Still require exact IR below.
    const expectedIr = jvmIr.stdout.trim().split('\n').map(JSON.parse);
    const execute = () => fixture.asyncExport
      ? invoke(process.execPath, ['-e', `
        const entry = require(${JSON.stringify(path.join(output, 'main.js'))});
        const runtime = require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
        runtime.invokeAsyncExport(entry, 'worker', 'number').then(result => {
          console.log(JSON.stringify(result));
          if (!result.$ok) process.exitCode = 1;
        }).catch(error => { console.error(error); process.exitCode = 1; });`])
      : invoke(process.execPath, [path.join(output, 'main.js')]);
    const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
    fs.rmSync(output, { recursive: true, force: true });
    const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
    assert.equal(jvm.status, 0, jvm.stderr);
    const expectedFiles = artifacts(output);
    const expectedDiagnostics = fs.readFileSync(diagnostics);
    assert.ok(expectedFiles['main.js']);
    const jvmRun = execute();
    assert.deepEqual(jvmRun, { status: 0, stdout: fixture.expected, stderr: '' });
    fs.rmSync(output, { recursive: true, force: true });
    fs.rmSync(diagnostics);
    const arkts = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
    assert.equal(arkts.status, 0, arkts.stderr);
    const actualFiles = artifacts(output);
    for (const [file, bytes] of Object.entries(expectedFiles)) retain('.jvm-' + file.replaceAll('/', '_'), bytes);
    for (const [file, bytes] of Object.entries(actualFiles)) retain('.arkts-' + file.replaceAll('/', '_'), bytes);
    retain('.jvm-diagnostics.json', expectedDiagnostics);
    retain('.arkts-diagnostics.json', fs.readFileSync(diagnostics));
    assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics);
    assert.deepEqual(actualFiles, expectedFiles);
    const arktsRun = execute();
    retain('.jvm-run.json', JSON.stringify(jvmRun));
    retain('.arkts-run.json', JSON.stringify(arktsRun));
    assert.deepEqual(arktsRun, jvmRun);
    assert.deepEqual(actual, expectedIr);
  } finally {
    ModuleLowerer.prototype.buildUnit = original;
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
