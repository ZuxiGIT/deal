const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const { projectInput } = require('./host-run.cjs');
const { compileProjectJson } = require('./src/project/compile.ets');
const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
const { JsEmitterSession } = require('./src/backend/js-emitter.ets');
const { ModuleId, BindingId, ClassId } = require('./src/semantic/ir/ids.ets');
const { ModuleImportPayload } = require('./src/semantic/ir/kind-payload.ets');
const { ModuleImportKind } = require('./src/semantic/ir/ir-enums.ets');
const { FunctionAllocationIdentity } = require('./src/semantic/ir/id-allocator.ets');
const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');
function run(command, args) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8', timeout: 120000,
    maxBuffer: 64 * 1024 * 1024 });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function install(directory, sources) {
  for (const [file, text] of Object.entries(sources)) {
    const target = path.join(directory, file);
    fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, text);
  }
  const externals = {};
  for (const name of ['host', 'nested']) if (sources['host/' + name + '.d.deal'])
    externals[name] = { declaration: 'host/' + name + '.d.deal' };
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({ languageVersion: '1.6',
    backend: 'js', moduleRoots: ['src'], externals }));
  return path.join(directory, 'src/main.deal');
}
function artifacts(output) {
  return Object.fromEntries(fs.readdirSync(output, { recursive: true }).sort()
    .filter(file => fs.statSync(path.join(output, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(output, file))]));
}
const json = value => JSON.parse(CanonicalJson.serializeText(value));
const id = value => value === null ? null : json(canonical.semanticIdJson(value));
function snapshot(unit) {
  return { module: unit.moduleId.path,
    ops: unit.ops.map(op => { const span = op.origin.span;
      return { opId: id(op.opId), result: id(op.result), operands: op.operands.map(id),
        contract: CanonicalJson.serializeText(canonical.toJson(op.contract)), parent: id(op.origin.parentOpId),
        anchor: id(op.origin.anchorId), originKind: op.origin.kind.name,
        block: id(unit.bodyTable.opBlocks.get(op.opId) || null), sourceId: op.origin.sourceId,
        span: [span.startLine, span.startColumn, span.endLine, span.endColumn, span.startScalarOffset, span.endScalarOffset] };
    }),
    functions: [...unit.functions.values()].map(fn => ({ id: id(fn.functionId), body: id(fn.body),
      descriptor: fn.descriptor.canonicalSpecText(), name: fn.sourceName,
      captures: fn.captures.map(c => json(canonical.bindingGenerationJson(c))) })),
    bindings: [...unit.functionBindings].map(([key, binding]) =>
      [id(new FunctionAllocationIdentity(key)), json(canonical.bindingJson(binding))]),
    blocks: [...unit.bodyTable.blockOps].map(([key, ops]) => [id(key), ops.map(id)]),
    opBlocks: [...unit.bodyTable.opBlocks].map(([key, block]) => [id(key), id(block)]),
    factories: [...unit.classFactories.factories].map(([key, op]) => [id(key), id(op)]),
  };
}
// These are semantic-keyed maps, not ordered operation/body tables.
function compareIr(actual, expected, t) {
  const keyed = units => units.map(unit => ({ ...unit,
    functions: Object.fromEntries(unit.functions.map(fn => [JSON.stringify(fn.id), fn])),
    bindings: Object.fromEntries(unit.bindings.map(([key, value]) => [JSON.stringify(key), value])),
    factories: Object.fromEntries(unit.factories.map(([key, value]) => [JSON.stringify(key), value])),
  }));
  const differences = [];
  function compare(left, right, location) {
    if (left === right) return;
    if (location.endsWith('.contract') && typeof left === 'string') {
      compare(JSON.parse(left), JSON.parse(right), location); return;
    }
    if (left && right && typeof left === 'object' && typeof right === 'object') {
      assert.deepEqual(Object.keys(left).sort(), Object.keys(right).sort(), location + ' keys');
      for (const key of Object.keys(left)) compare(left[key], right[key], location + '.' + key);
    } else differences.push({ location, actual: left, expected: right });
  }
  compare(keyed(actual), keyed(expected), 'units');
  // Preserve and expose, rather than normalize, the inherited HOST-layout identity defect.
  // This is NOT full JVM IR parity. Every other projected canonical leaf must match.
  assert.ok(differences.length > 0, 'known inherited raw IR mismatch remains visible');
  for (const difference of differences) {
    assert.match(difference.location, /^units\.\d+\.ops\.\d+\.contract\.payload\.layout\.classId\.modulePath$/);
    assert.match(difference.expected, /^\$external\/(host|nested)$/);
    assert.equal(difference.actual, '@' + difference.expected);
  }
  t.diagnostic('Raw JVM IR parity FAIL (inherited, not repaired): ' + JSON.stringify(differences));
  return differences;
}
let adapter;
function oracle() {
  if (!adapter) {
    adapter = fs.mkdtempSync('/tmp/opencode/artifact-host-oracle-');
    const empty = path.join(adapter, 'empty'); fs.mkdirSync(empty);
    const result = run('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', classes,
      '-d', adapter, path.join(__dirname, 'test-tools/ArtifactHostImportOracle.java')]);
    assert.equal(result.status, 0, result.stderr);
    process.once('exit', () => fs.rmSync(adapter, { recursive: true, force: true }));
  }
  return adapter + path.delimiter + classes;
}
const host = { 'host/host.d.deal': 'export class C{n:number;}' };
const dep = { 'src/dep.deal': 'import * as remote from "host";export function keep():void{}' };
const fixtures = {
  'combined-async-array-nested-host-first-alias': { async: true, sources: { ...host, ...dep,
    'src/main.deal': `import * as dep from "./dep";import * as first from "host";import * as second from "host";
      export class Box{item:second.C;}
      function key():number{console.log("key");return 0;}
      function argument():number{console.log("argument");return 7;}
      async function make(n:number):Promise<Box>{console.log("start");let box:Box={item:{n:n}};return box;}
      export async function worker():Promise<number>{let boxes:Box[]=[];boxes[key()]=await make(argument());return boxes[0].item.n;}
      export function main():void{}` }, value: 7, stdout: 'key\nargument\nstart\n' },
  'combined-async-record-distinct-provider-cells': { async: true, sources: { ...host,
    'host/nested.d.deal': 'export class C{n:number;}',
    'src/dep.deal': 'import * as remote from "nested";export function keep():void{}',
    'src/main.deal': `import * as dep from "./dep";import * as left from "host";import * as right from "nested";
      export class Box{a:left.C;b:right.C;}
      function key():string{console.log("key");return "box";}
      async function make():Promise<Box>{console.log("start");let box:Box={a:{n:3},b:{n:4}};return box;}
      export async function worker():Promise<number>{let rows:Record<string,unknown>={};rows[key()]=await make();
        let box=rows.box as Box;return box.a.n+box.b.n;}
      export function main():void{}` }, value: 7, stdout: 'key\nstart\n' },
  'combined-async-export-link-host-construction': { async: true, sources: { ...host,
    'src/dep.deal': `import * as first from "host";import * as second from "host";
      export async function make(n:number):Promise<second.C>{let x:second.C={n:n};return x;}
      export function main():void{throw {name:"STOP",message:"WRONG dependency main"};}`,
    'src/main.deal': `import * as dep from "./dep";import * as first from "host";import * as own from "host";
      async function make(n:number):Promise<own.C>{let x:own.C={n:n};return x;}
      export async function worker():Promise<number>{let rows:own.C[]=[];
        let alias=dep.make;rows[0]=await alias(5);rows[1]=await make(rows[0].n+1);return rows[0].n+rows[1].n;}
      export function main():void{}` }, value: 11, stdout: '' },
  'combined-async-host-checked-argument-order': { async: true, sources: { ...host, ...dep,
    'src/main.deal': `import * as dep from "./dep";import * as own from "host";
      class Parameter{n:number;}
      function later():number{console.log("later");return 1;}
      async function make(n:number,other:number):Promise<own.C>{console.log("start");let x:own.C={n:n+other};return x;}
      export async function worker():Promise<number>{let data:Record<string,unknown>={value:7};let rows:own.C[]=[];
        rows[0]=await make(data.value as number,later());
        let bad:Record<string,unknown>={value:"bad"};
        try{rows[0]=await make(bad.value as number,later());}catch(error){console.log((error as Error).name);}
        return rows[0].n;}
      export function main():void{}` }, value: 8, stdout: 'later\nstart\nE8001\n' },
  'dependency-first-own-cell': { sources: { ...host, ...dep,
    'src/main.deal': 'import * as dep from "./dep";import * as own from "host";export function main():void{let x:own.C={n:1};console.log(String(x.n));console.log("main");}' }, stdout: '1\nmain\n' },
  'declaration-mediated-local-box': { sources: { ...host, ...dep,
    'src/main.deal': 'import * as dep from "./dep";import * as own from "host";class Box{item:own.C;}export function main():void{let x:Box={item:{n:2}};console.log(String(x.item.n));console.log("main");}' }, stdout: '2\nmain\n' },
  'two-aliases-annotation-second': { sources: { ...host,
    'src/main.deal': 'import * as first from "host";import * as second from "host";export function main():void{let x:second.C={n:3};console.log(String(x.n));}' }, stdout: '3\n' },
  'transitive-two-aliases-each-artifact': { sources: { ...host,
    'src/main.deal': 'import * as dep from "./dep";import * as first from "host";import * as own from "host";export function main():void{let x:own.C={n:4};console.log(String(dep.read()+x.n));}',
    'src/dep.deal': 'import * as leaf from "./leaf";import * as first from "host";import * as second from "host";export function read():number{let x:second.C={n:5};return x.n+leaf.read();}',
    'src/leaf.deal': 'import * as remote from "host";export function read():number{let x:remote.C={n:6};return x.n;}' }, stdout: '15\n' },
  'same-name-distinct-providers-exported-annotations': { sources: { ...host,
    'host/nested.d.deal': 'export class C{n:number;}',
    'src/dep.deal': 'import * as remote from "nested";export function keep():void{}',
    'src/main.deal': 'import * as dep from "./dep";import * as left from "host";import * as right from "nested";export class Box{a:left.C;b:right.C;}export function take(a:left.C,b:right.C):number{return a.n+b.n;}export function main():void{let box:Box={a:{n:7},b:{n:8}};console.log(String(take(box.a,box.b)));}' }, stdout: '15\n' },
  'function-capture-and-shadowed-alias': { sources: { ...host, ...dep,
    'src/main.deal': 'import * as dep from "./dep";import * as own from "host";export function main():void{let x:own.C={n:9};let read=():number=>x.n;let shadow=(own:number):number=>own+read();console.log(String(shadow(1)));}' }, stdout: '10\n' },
  'function-local-host-construction-with-capture': { sources: { ...host, ...dep,
    'src/main.deal': 'import * as dep from "./dep";import * as own from "host";export function main():void{let n=10;let make=():own.C=>{let x:own.C={n:n};return x;};console.log(String(make().n));}' }, stdout: '10\n' },
};
function runtime(output, sources, fixture) {
  for (const name of ['host', 'nested']) if (sources['host/' + name + '.d.deal'])
    fs.writeFileSync(path.join(output, name + '.js'), 'module.exports={C:{$kind:"class",$classname:'
      + JSON.stringify('@$external/' + name + '/C') + '}};');
  if (fixture.async) return run(process.execPath, ['-e', `
    const entry=require(${JSON.stringify(path.join(output, 'main.js'))});
    const rt=require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
    rt.invokeAsyncExport(entry,'worker','number').then(value=>{console.log(JSON.stringify(value));
      if(!value.$ok)process.exitCode=1;}).catch(error=>{console.error(error);process.exitCode=1;});`]);
  // Requiring the artifact only initializes it: explicitly invoke the exported DEAL function.
  return run(process.execPath, ['-e', `const main=require(${JSON.stringify(path.join(output, 'main.js'))});main.main.$f();`]);
}
for (const [name, fixture] of Object.entries(fixtures)) {
  test('artifact HOST raw artifacts/runtime, unchanged native IR and scoped JVM comparison: ' + name, t => {
    const directory = fs.mkdtempSync('/tmp/opencode/artifact-host-');
    t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
    const entry = install(directory, fixture.sources), output = path.join(directory, 'out');
    const diagnostic = path.join(directory, 'diagnostics.json');
    const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostic];
    const expected = run('java', ['-cp', classes, 'deal.Main', ...args]);
    assert.equal(expected.status, 0, expected.stderr + fs.readFileSync(diagnostic));
    const reportBytes = fs.readFileSync(diagnostic), expectedArtifacts = artifacts(output);
    const evidence = process.env.ARKTS_ARTIFACT_HOST_EVIDENCE && path.join(process.env.ARKTS_ARTIFACT_HOST_EVIDENCE, name);
    if (evidence) {
      fs.mkdirSync(evidence, { recursive: true });
      fs.writeFileSync(path.join(evidence, 'input.json'), JSON.stringify(projectInput(entry, output)));
      fs.writeFileSync(path.join(evidence, 'jvm-diagnostics.json'), reportBytes);
      for (const [file, bytes] of Object.entries(expectedArtifacts)) {
        const target = path.join(evidence, 'jvm-artifacts', file);
        fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, bytes);
      }
    }
    const expectedRuntime = runtime(output, fixture.sources, fixture);
    assert.equal(expectedRuntime.status, 0, expectedRuntime.stderr);
    assert.equal(expectedRuntime.stdout, fixture.stdout + (fixture.async ? JSON.stringify({$ok:true,$value:fixture.value}) + '\n' : ''),
      'explicit exported entry executed all observable effects');
    fs.rmSync(output, { recursive: true, force: true }); fs.rmSync(diagnostic);
    const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
    assert.equal(actual.status, expected.status, actual.stderr);
    assert.deepEqual(fs.readFileSync(diagnostic), reportBytes, 'raw diagnostics');
    const nativeArtifacts = artifacts(output);
    assert.deepEqual(nativeArtifacts, expectedArtifacts, 'ALL raw JS/maps/runtime bytes');
    const actualRuntime = runtime(output, fixture.sources, fixture);
    assert.deepEqual(actualRuntime, expectedRuntime, 'explicit main.$f runtime, not load-only');
    if (evidence) {
      fs.writeFileSync(path.join(evidence, 'native-diagnostics.json'), fs.readFileSync(diagnostic));
      fs.writeFileSync(path.join(evidence, 'runtime.json'), JSON.stringify({ expected: expectedRuntime, actual: actualRuntime }));
      for (const [file, bytes] of Object.entries(nativeArtifacts)) {
        const target = path.join(evidence, 'native-artifacts', file);
        fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, bytes);
      }
    }
    const frozen = run('java', ['-cp', oracle(), 'deal.arkts.test.ArtifactHostImportOracle', entry, output]);
    assert.equal(frozen.status, 0, frozen.stderr);
    const units = [], sessions = [];
    const build = ModuleLowerer.prototype.buildUnit, emit = JsEmitterSession.prototype.emit;
    let before;
    ModuleLowerer.prototype.buildUnit = function (...args) { const unit = build.apply(this, args); units.push(unit); return unit; };
    JsEmitterSession.prototype.emit = function () { sessions.push(this); before = units.map(snapshot); return emit.call(this); };
    try {
      const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, output))));
      assert.equal(report.internalError, null); assert.ok(report.modules);
      assert.equal(JSON.stringify(units.map(snapshot)), JSON.stringify(before), 'emission leaves full native public IR byte-identical');
      if (evidence) {
        fs.writeFileSync(path.join(evidence, 'jvm-ir.jsonl'), frozen.stdout);
        fs.writeFileSync(path.join(evidence, 'native-ir-before.json'), JSON.stringify(before));
        fs.writeFileSync(path.join(evidence, 'native-ir-after.json'), JSON.stringify(units.map(snapshot)));
      }
      const differences = compareIr(before, frozen.stdout.trim().split('\n').map(line => JSON.parse(line)), t);
      if (evidence) fs.writeFileSync(path.join(evidence, 'inherited-raw-ir-differences.json'), JSON.stringify(differences, null, 2));
      const session = sessions[0];
      for (const unit of [...units].reverse()) {
        const artifact = session.emitModule(unit.moduleId);
        assert.equal(artifact.source, expectedArtifacts[unit.moduleId.path + '.js'].toString(), 'reverse repeated emission source');
        const first = new Map();
        for (const op of unit.ops) if (op.kind.name === 'MODULE_IMPORT' && op.payload.kind === ModuleImportKind.HOST
            && op.payload.aliasCells.length && !first.has(op.payload.resolvedModule.path))
          first.set(op.payload.resolvedModule.path, op.payload.aliasCells[0]);
        assert.deepEqual([...session.hostOccurrences], [...first], 'ONLY current artifact first source occurrence by structural provider');
        for (const op of unit.ops) if (op.kind.name === 'CLASS_NEW' && op.payload.classId.modulePath.startsWith('$external/')) {
          const cell = first.get(op.payload.classId.modulePath.substring('$external/'.length));
          assert.ok(cell, 'construction owns a lexical artifact HOST import');
          assert.match(artifact.source, new RegExp('\\$g' + cell.id + '\\["C\\$new"\\]'), 'factory uses artifact owner cell');
        }
      }
      const repeated = emit.call(session);
      for (const artifact of repeated.modules)
        assert.equal(artifact.source, expectedArtifacts[artifact.moduleId.path + '.js'].toString(), 'public session emit repeats source without HOST leakage');
      assert.equal(JSON.stringify(units.map(snapshot)), JSON.stringify(before), 'repeated emission leaves full native IR byte-identical');
      if (name === 'dependency-first-own-cell') {
        const main = units.find(unit => unit.moduleId.path === 'main');
        const broken = Object.assign(Object.create(Object.getPrototypeOf(main)), main,
          { ops: main.ops.filter(op => !(op.kind.name === 'MODULE_IMPORT' && op.payload.kind === ModuleImportKind.HOST)) });
        const table = main.bodyTable;
        broken.bodyTable = Object.assign(Object.create(Object.getPrototypeOf(table)), table, {
          blockOps: new Map([...table.blockOps].map(([block, members]) => [block, members.filter(opId => broken.ops.some(op => op.opId === opId))])),
          opBlocks: new Map([...table.opBlocks].filter(([opId]) => broken.ops.some(op => op.opId === opId))),
        });
        session.units.set(main.moduleId, broken);
        session.emitModule(units.find(unit => unit.moduleId.path === 'dep').moduleId);
        assert.throws(() => session.emitModule(main.moduleId), /no HOST import occurrence in the artifact/,
          'dependency occurrence cannot rescue malformed current artifact');
        const rejected = run('java', ['-cp', oracle(), 'deal.arkts.test.ArtifactHostImportOracle', entry, output, 'missing']);
        assert.equal(rejected.status, 0, rejected.stderr);
        assert.match(rejected.stdout, /no HOST import occurrence in the artifact|no HOST import occurrence/);
        if (evidence) fs.writeFileSync(path.join(evidence, 'jvm-missing-import-rejection.txt'), rejected.stdout);
      }
    } finally { ModuleLowerer.prototype.buildUnit = build; JsEmitterSession.prototype.emit = emit; }
  });
}

test('artifact HOST index groups equivalent ModuleId keys, skips non-import facts and clears every time', () => {
  const session = Object.create(JsEmitterSession.prototype); session.hostOccurrences = new Map();
  const payload = (provider, cells, kind = ModuleImportKind.HOST) => new ModuleImportPayload(provider.path, provider, kind, cells);
  const op = (p, kind = 'MODULE_IMPORT') => ({ kind: { name: kind }, payload: p });
  const first = new BindingId(1), second = new BindingId(2), other = new BindingId(3);
  session.indexArtifactImports({ ops: [op(payload(new ModuleId('host'), [first])),
    op(payload(new ModuleId('host'), [second])), op(payload(new ModuleId('nested'), [other])),
    op(payload(new ModuleId('ignored'), [other]), 'DISCARD'), op(payload(new ModuleId('empty'), [])),
    op(payload(new ModuleId('compiled'), [other], ModuleImportKind.COMPILED))] });
  assert.deepEqual([...session.hostOccurrences], [['host', first], ['nested', other]]);
  assert.equal(session.declaredHostClassOf(new ClassId('$external/host', 'C')), first);
  assert.equal(session.declaredHostClassOf(new ClassId('$external/nested', 'C')), other);
  session.indexArtifactImports({ ops: [] });
  assert.equal(session.hostOccurrences.size, 0);
  assert.throws(() => session.declaredHostClassOf(new ClassId('$external/host', 'C')), /no HOST import occurrence/);
});

test('top-level fixture statements retain canonical E1049 rejection', t => {
  const directory = fs.mkdtempSync('/tmp/opencode/artifact-host-top-level-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const entry = install(directory, { ...host, ...dep,
    'src/main.deal': 'import * as dep from "./dep";import * as own from "host";let x:own.C={n:1};console.log(String(x.n));' });
  const output = path.join(directory, 'out'), diagnostic = path.join(directory, 'diagnostics.json');
  const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostic];
  const expected = run('java', ['-cp', classes, 'deal.Main', ...args]); assert.equal(expected.status, 1, expected.stderr);
  const bytes = fs.readFileSync(diagnostic); fs.rmSync(diagnostic);
  assert.ok(JSON.parse(bytes).diagnostics.every(item => item.code === 'E1049'));
  const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
  assert.equal(actual.status, 1, actual.stderr); assert.deepEqual(fs.readFileSync(diagnostic), bytes);
  assert.ok(!fs.existsSync(output));
});

test('same class name from different HOST providers retains canonical nominal rejection', t => {
  const directory = fs.mkdtempSync('/tmp/opencode/artifact-host-reject-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const entry = install(directory, { ...host, 'host/nested.d.deal': 'export class C{n:number;}',
    'src/main.deal': 'import * as left from "host";import * as right from "nested";export function main():void{let x:left.C={n:1};let wrong:right.C=x;}' });
  const output = path.join(directory, 'out'), diagnostic = path.join(directory, 'diagnostics.json');
  const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostic];
  const expected = run('java', ['-cp', classes, 'deal.Main', ...args]); assert.equal(expected.status, 1, expected.stderr);
  const bytes = fs.readFileSync(diagnostic); fs.rmSync(diagnostic);
  const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
  assert.equal(actual.status, 1, actual.stderr); assert.deepEqual(fs.readFileSync(diagnostic), bytes);
  assert.ok(!fs.existsSync(output));
});
