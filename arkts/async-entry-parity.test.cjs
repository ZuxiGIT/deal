const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');
const target = 'export async function target(x: number): Promise<number> { return x + 1; }';
const main = 'export function main(): void {}';
const worker = body => `export async function worker(): Promise<number> { ${body} }\n${main}`;
const cases = {
  'sorting-combination-direct': { source: `
    export async function target(values: readonly number[]): Promise<number[]> {
      return Array.from(values, (value): number => value * 0x2);
    }
    export async function worker(): Promise<number> {
      let input: readonly number[] = [0x3, 0x1, 0x2];
      let prefix = input.slice().toSorted((a, b): number => b-a);
      let received = await target(prefix);
      let copied = received.map((value): number => value + 1).slice(0x0, Math.min(0x3, received.length)).concat([0x0]);
      let sorted = copied.toSorted((a, b): number => a-b);
      console.log(sorted.map((value): string => String(value).toUpperCase()).join(";"));
      if (sorted.includes(0x3)) console.log("found");
      return sorted.indexOf(0x5) + sorted.length;
    }
    ${main}`, value: 6, stdout: '0;3;5;7\nfound\n' },
  'sorting-combination-alias-records': { source: `
    export async function target(rows: readonly Record<string, string>[]): Promise<readonly Record<string, string>[]> { return rows; }
    export async function worker(): Promise<number> {
      let input: readonly Record<string, string>[] | null = null;
      let rows: readonly Record<string, string>[] = input ?? [{key: "b", name: "Beta"}, {key: "a", name: "Alpha"}];
      let prefix = rows.slice().concat(rows.slice(0x0, 0x1));
      let alias = target; let received = await alias(prefix);
      let sorted = Array.from(received, (row): Record<string, string> => row).toSorted((a, b): number => {
        let left = (a.key ?? "").toLowerCase(); let right = (b.key ?? "").toLowerCase();
        return left < right ? -1 : left > right ? 1 : 0;
      });
      console.log(sorted.map((row): string => (row.name ?? "").toUpperCase()).join(";"));
      if (sorted.includes(rows[0])) console.log("identity");
      sorted[0] = {key: "z"}; sorted.push({key: "x"}); return sorted.length;
    }
    ${main}`, value: 4, stdout: 'ALPHA;BETA;BETA\nidentity\n' },
  'sorting-combination-cross-module': { source: `import * as p from "./provider-data";
    export async function worker(): Promise<number> {
      let prefix = [0x3, 0x1].slice().toSorted((a, b): number => a-b);
      let alias = p.run; let result = await alias(prefix);
      let sorted = result.concat([0x0]).toSorted((a, b): number => a-b);
      console.log(sorted.map((value): string => String(value)).join(";")); return sorted.indexOf(0x3);
    }
    ${main}`, dependencies: { 'provider-data.deal': `
      export async function target(values: readonly number[]): Promise<number[]> {
        return Array.from(values, (value): number => value).slice().toSorted((a, b): number => b-a);
      }
      export async function run(values: readonly number[]): Promise<number[]> {
        let copied = values.slice().concat([0x2]).toSorted((a, b): number => a-b);
        return await target(copied);
      }` }, value: 3, stdout: '0;1;2;3\n' },
  'sorting-combination-failure-before-start': { source: `
    function reject(): never { throw {name: "SORT", message: "before-start"}; }
    export async function target(values: readonly number[]): Promise<number> { console.log("unreachable"); return values.length; }
    export async function worker(): Promise<number> {
      let old = [0x9]; let destination = old;
      try { return await target(destination = [0x2, 0x1].slice().concat([]).toSorted((a, b): number => reject())); }
      catch (failure) { console.log((failure as Error).message); }
      if (destination === old) console.log("retained"); return destination[0];
    }
    ${main}`, value: 9, stdout: 'before-start\nretained\n' },
  'sorting-combination-never-after-await': { source: `
    function reject(): never { throw {name: "SORT", message: "after-await"}; }
    export async function target(value: number): Promise<number> { console.log("target"); return value; }
    export async function worker(): Promise<number> {
      let seed = await target(0x2); let input = Array.from([seed, 0x1], (value): number => value).slice();
      try { input.toSorted((a, b): number => reject()); }
      catch (failure) { console.log((failure as Error).message); }
      return input[0];
    }
    ${main}`, value: 2, stdout: 'target\nafter-await\n' },
  'sorting-combination-repeated-allocation': { source: `
    export async function target(value: number): Promise<number> { return value + 1; }
    export async function worker(): Promise<number> {
      let order = [0x3, 0x2, 0x1].toSorted((a, b): number => a-b);
      let first = await target(order[0]);
      let copied = Array.from(order, (value): number => value + first).slice().concat([0x0]);
      let sorted = copied.toSorted((a, b): number => b-a);
      let alias = target; let second = await alias(sorted[0]);
      console.log(sorted.map((value): string => String(value)).join(";")); return first + second;
    }
    ${main}`, value: 8, stdout: '5;4;3;0\n' },
  'sorting-combination-reject-async-comparator': { source: target + '\n' + worker(`
    let value = await target(0x1);
    [value, 0x0].slice().toSorted(async (a, b): number => a-b); return value;`), reject: true },
  'sorting-combination-reject-async-comparator-value': { source: target + '\n' + worker(`
    let value = await target(0x1);
    const compare = async (a: number, b: number): number => a-b;
    Array.from([value, 0x0], (item): number => item).concat([]).toSorted(compare); return value;`), reject: true },
  'adapter-over-async-evaluates-extra-argument-once': { source: `
    export async function worker(): Promise<number> {
      let evaluations: number = 0;
      const extra = function(): number { evaluations = evaluations + 1; return 40; };
      const one = async function(value: number): Promise<number> { return value + evaluations; };
      const adapter: (x: number, y: number) => Promise<number> = one;
      return await adapter(1, extra());
    }
    ${main}`, value: 2 },
  'adapter-over-imported-async-preserves-argument-order': {
    source: `import * as p from "./provider";
    function argument(value: number): number { console.log(String(value)); return value; }
    ${worker(`
      const adapter: (x: number, y: number) => Promise<number> = p.target;
      return await adapter(argument(7), argument(40));`)}`,
    dependencies: { 'provider.deal': `export async function target(x: number): Promise<number> {
      console.log("target"); return x + 1;
    }` },
    value: 8, stdout: '7\n40\ntarget\n',
  },
  direct: { source: target + '\n' + worker('return await target(1);'), value: 2 },
  alias: { source: target + '\n' + worker('const alias: (x: number) => Promise<number> = target; return await alias(2);'), value: 3 },
  'private-control': { source: target.replace('export ', '') + '\n' + worker('return await target(3);'), value: 4 },
  'before-declaration': { source: worker('return await target(4);') + '\n' + target, value: 5 },
  'recursive-bounded': { source: `export async function target(x: number): Promise<number> {
    if (x === 0) { return 7; } return await target(x - 1);
  }\n` + worker('return await target(3);'), value: 7 },
  'repeated-calls': { source: target + '\n' + worker('const a = await target(1); const b = await target(2); return a + b;'), value: 5 },
  'async-argument-order': { source: target + `
    async function argument(): Promise<number> { console.log("argument"); return 8; }
    ` + worker('return await target(await argument());'), value: 9, stdout: 'argument\n' },
  'arguments-once-left-to-right': { source: `
    export async function target(x: number, y: number): Promise<number> { console.log("target"); return x * 10 + y; }
    function argument(x: number): number { console.log(String(x)); return x; }
    ` + worker('const alias = target; return await alias(argument(2), argument(3));'), value: 23, stdout: '2\n3\ntarget\n' },
  'throw-catch': { source: `export async function target(x: number): Promise<number> {
    console.log("target"); throw {name:"STOP",message:String(x)};
    }\n` + worker('try { return await target(1); } catch (e) { console.log((e as Error).name); return 6; }'), value: 6, stdout: 'target\nSTOP\n' },
  'argument-throws-before-entry': { source: `export async function target(x: number): Promise<number> { console.log("unreachable"); return x; }
    function argument(): number { console.log("argument"); throw {name:"ARG",message:"stop"}; }
    ` + worker('try { return await target(argument()); } catch (e) { console.log((e as Error).name); return 4; }'), value: 4, stdout: 'argument\nARG\n' },
  'function-value-callback': { source: target + `
    async function apply(callback: (x: number) => Promise<number>): Promise<number> { return await callback(5); }
    ` + worker('return await apply(target);'), value: 6 },
  'field-function-value': { source: target + `
    class Holder { callback: (x: number) => Promise<number>; }
    ` + worker('const holder: Holder = {callback:target}; return await holder.callback(6);'), value: 7 },
  'ordinary-imported-async-main': { source: 'import * as p from "./provider";\n' + worker('return await p.main(7);'),
    dependencies: { 'provider.deal': 'export async function main(x:number):Promise<number>{console.log("ordinary");return x+1;}' },
    value: 8, stdout: 'ordinary\n' },
  imported: { source: 'import * as p from "./provider";\n' + worker('return await p.target(7);'), dependencies: { 'provider.deal': target }, value: 8 },
  'imported-alias': { source: 'import * as p from "./provider";\n' + worker('const alias = p.target; return await alias(8);'), dependencies: { 'provider.deal': target }, value: 9 },
  'cross-module-own-entry': { source: 'import * as p from "./provider";\n' + worker('return await p.run();'),
    dependencies: { 'provider.deal': target + '\nexport async function run(): Promise<number> { return await target(9); }' }, value: 10 },
  'reject-unawaited': { source: target + '\n' + worker('target(1); return 0;'), reject: true },
  'reject-sync-await': { source: 'function target(x:number):number{return x;}\n' + worker('return await target(1);'), reject: true },
  'reject-arity': { source: target + '\n' + worker('return await target();'), reject: true },
  'reject-argument': { source: target + '\n' + worker('return await target("bad");'), reject: true },
};

function invoke(command, args) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024, timeout: 120000 });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function artifacts(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true }).sort()
    .filter(file => fs.statSync(path.join(directory, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(directory, file), 'utf8')]));
}
function projectAt(project, fixture) {
  const entry = path.join(project, 'src/main.deal');
  fs.mkdirSync(path.dirname(entry), { recursive: true });
  fs.writeFileSync(entry, fixture.source);
  for (const [file, text] of Object.entries(fixture.dependencies || {})) {
    fs.writeFileSync(path.join(project, 'src', file), text);
  }
  fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
  }));
  return entry;
}
function completion(output) {
  // Public production completion consumer: main alone never exercises async exports.
  return invoke(process.execPath, ['-e', `
    const entry = require(${JSON.stringify(path.join(output, 'main.js'))});
    const runtime = require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
    runtime.invokeAsyncExport(entry, 'worker', 'number').then(result => {
      console.log(JSON.stringify(result));
      if (!result.$ok) process.exitCode = 1;
    }).catch(error => { console.error(error); process.exitCode = 1; });
  `]);
}

for (const [name, fixture] of Object.entries(cases)) {
  test('async exported entry exact JVM artifacts and completion: ' + name, () => {
    const project = fs.mkdtempSync('/tmp/opencode/deal-async-entry-');
    try {
      const entry = projectAt(project, fixture);
      const output = path.join(project, 'out');
      const diagnostics = path.join(project, 'diagnostics.json');
      const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
      const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
      assert.equal(jvm.status, fixture.reject ? 1 : 0, name + ' JVM admission: ' + jvm.stderr);
      const expectedDiagnostics = fs.readFileSync(diagnostics, 'utf8');
      const expectedArtifacts = artifacts(output);
      let expectedRuntime;
      if (!fixture.reject) {
        expectedRuntime = completion(output);
        assert.equal(expectedRuntime.status, 0, expectedRuntime.stderr + expectedRuntime.stdout);
        assert.equal(expectedRuntime.stdout, (fixture.stdout || '')
          + JSON.stringify({ $ok: true, $value: fixture.value }) + '\n');
      } else {
        assert.deepEqual(expectedArtifacts, {}, 'rejected input emits no artifacts');
      }
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics);
      const native = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(native.status, jvm.status, name + ' native admission: ' + native.stderr);
      assert.equal(fs.readFileSync(diagnostics, 'utf8'), expectedDiagnostics, 'raw diagnostic bytes');
      assert.deepEqual(artifacts(output), expectedArtifacts, 'raw JS, maps and runtime bytes');
      if (!fixture.reject) assert.deepEqual(completion(output), expectedRuntime, 'executed completion and effects');
    } finally { fs.rmSync(project, { recursive: true, force: true }); }
  });
}

test('async entry full operation contracts, identities, origins and ownership match admitted JVM IR', () => {
  const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
  const { compileProjectJson } = require('./src/project/compile.ets');
  const { projectInput } = require('./host-run.cjs');
  const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
  const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
  const { AsyncTokenAlias, AsyncTokenCanonical } = require('./src/semantic/ir/async-token-id.ets');
  const work = fs.mkdtempSync('/tmp/opencode/deal-async-entry-ir-');
  const original = ModuleLowerer.prototype.buildUnit;
  try {
    const sourcepath = path.join(work, 'empty');
    const adapters = path.join(work, 'classes');
    fs.mkdirSync(sourcepath);
    fs.mkdirSync(adapters);
    const compiled = invoke('javac', ['-proc:none', '-implicit:none', '-sourcepath', sourcepath,
      '-cp', classes, '-d', adapters, path.join(__dirname, 'test-tools/AsyncEntryIrOracle.java')]);
    assert.equal(compiled.status, 0, compiled.stderr);
    let units = [];
    ModuleLowerer.prototype.buildUnit = function (...args) {
      const unit = original.apply(this, args);
      units.push(unit);
      return unit;
    };
    const json = value => JSON.parse(CanonicalJson.serializeText(value));
    const id = value => value === null ? null : json(canonical.semanticIdJson(value));
    for (const [name, fixture] of Object.entries(cases).filter(([, fixture]) => !fixture.reject)) {
      units = [];
      const project = path.join(work, name);
      const entry = projectAt(project, fixture);
      const output = path.join(project, 'out');
      const expected = invoke('java', ['-cp', adapters + path.delimiter + classes,
        'deal.arkts.test.AsyncEntryIrOracle', entry, output]);
      assert.equal(expected.status, 0, name + ': ' + expected.stderr);
      const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, output))));
      assert.equal(report.internalError, null, name);
      assert.ok(report.modules, name);
      const actual = [];
      for (const unit of units) {
        for (const op of unit.ops) {
          const block = unit.bodyTable.opBlocks.get(op.opId) || null;
          const span = op.origin.span;
          actual.push({ module: unit.moduleId.path, opId: id(op.opId), result: id(op.result),
            operands: op.operands.map(id), contract: CanonicalJson.serializeText(canonical.toJson(op.contract)),
            parent: id(op.origin.parentOpId), block: id(block),
            blockIndex: block === null ? null : unit.bodyTable.blockOps.get(block).indexOf(op.opId),
            sourceId: op.origin.sourceId, span: [span.startLine, span.startColumn,
              span.endLine, span.endColumn, span.startScalarOffset, span.endScalarOffset] });
        }
      }
      assert.deepEqual(actual, expected.stdout.trim().split('\n').map(line => JSON.parse(line)), name);
      for (const unit of units) {
        for (const start of unit.ops.filter(op => op.kind.name === 'ASYNC_START'
            && op.payload.source.name === 'EXTERNAL')) {
          const link = start.payload.externalAsyncLink;
          assert.ok(link, name + ' external start has a typed link');
          assert.equal(start.payload.returnBoundaryOpId, null, name + ' entry owns the return cell');
          if (start.payload.parameterBoundaryMode.name === 'ELIDED_BY_ADAPTER') {
            assert.ok(start.result instanceof AsyncTokenCanonical, name + ' adapter source owns its start token');
            assert.equal(start.result.owner.name, 'DEAL_BODY_TASK');
            assert.notEqual(start.result.id, link.calleeTokenId.id, name + ' start token is local to the activation');
            const outer = unit.ops.find(op => op.opId === start.origin.parentOpId);
            assert.equal(outer?.kind.name, 'ASYNC_START');
            assert.ok(outer.result instanceof AsyncTokenAlias);
            assert.equal(outer.result.linkKind.name, 'ADAPTER_INNER');
            assert.deepEqual(id(outer.result.referent), id(start.result));
            assert.deepEqual(start.payload.parameterBoundaryOpIds, [], 'outer adapter owns the parameter checks');
          } else {
            assert.ok(start.result instanceof AsyncTokenAlias);
            assert.equal(start.result.linkKind.name, 'EXTERNAL_LINK');
            assert.deepEqual(id(start.result.referent), id(link.calleeTokenId));
          }
          const callee = units.find(candidate => candidate.moduleId.path === link.calleeModuleId.path);
          assert.ok(callee, name + ' callee unit exists');
          const entryOp = callee.ops.find(op => op.opId.id === link.calleeTokenId.id);
          assert.equal(entryOp.kind.name, 'EXTERNAL_ENTRY');
          assert.equal(entryOp.payload.exportName, link.exportName);
          const returnCell = callee.ops.find(op => op.opId.id === entryOp.payload.returnBoundaryOpId.id);
          assert.equal(returnCell.payload.kind.name, 'FUNCTION_RETURN');
          const declared = Object.values({ 'main.deal': fixture.source, ...fixture.dependencies })
            .flatMap(source => [...source.matchAll(new RegExp('export\\s+async\\s+function\\s+'
              + link.exportName + '\\s*\\(([^)]*)\\)', 'g'))]);
          assert.equal(declared.length, 1, name + ' exact exported callee declaration');
          for (const boundaryId of start.payload.parameterBoundaryOpIds) {
            const boundary = unit.ops.find(op => op.opId.id === boundaryId.id);
            assert.equal(boundary.payload.kind.name, 'EXTERNAL_PARAMETER');
            assert.equal(boundary.origin.sourceId, entryOp.origin.sourceId,
              name + ' boundary uses actual callee source ID');
            assert.ok(boundary.origin.span.startScalarOffset >= 0);
          }
        }
      }
    }
  } finally {
    ModuleLowerer.prototype.buildUnit = original;
    fs.rmSync(work, { recursive: true, force: true });
  }
});

// Keep the one-shape invariant intact: genuinely incompatible invocation records
// must remain producer failures rather than silently reshaping a body.
test('incompatible invocation shapes still fail closed', () => {
  const { FunctionContext, InvocationShape } = require('./src/semantic/module-lowerer.ets');
  assert.ok(FunctionContext && InvocationShape);
  const { FunctionId, BlockId, OpId, ModuleId } = require('./src/semantic/ir/ids.ets');
  const { DescFunc, DescNumber } = require('./src/semantic/ir/runtime-descriptor.ets');
  const moduleId = new ModuleId('shape-control');
  const entryOp = new OpId(moduleId, 20);
  const context = new FunctionContext(new FunctionId(17), new BlockId(18),
    new DescFunc([], DescNumber.INSTANCE, true), new OpId(moduleId, 19), new OpId(moduleId, 21), []);
  context.assignShape(InvocationShape.EXTERNAL_ENTRY_SHAPE, entryOp);
  assert.throws(() => context.assignShape(InvocationShape.SOURCE_ASYNC, new OpId(moduleId, 23)),
    { message: 'function id 17 is invoked under two invocation shapes (EXTERNAL_ENTRY_SHAPE and '
      + 'SOURCE_ASYNC) — the statically-resolved slice admits exactly one shape per function' });
  assert.equal(context.shape, InvocationShape.EXTERNAL_ENTRY_SHAPE);
  assert.equal(context.shapeOpId, entryOp);
});
