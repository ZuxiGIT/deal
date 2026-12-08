const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
const { SemanticIdAllocator } = require('./src/semantic/ir/id-allocator.ets');
const { compileProjectJson } = require('./src/project/compile.ets');
const { projectInput } = require('./host-run.cjs');
const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
const { FunctionAllocationIdentity } = require('./src/semantic/ir/id-allocator.ets');
const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');
const pair = (left = 'left', right = 'right') => `
function ${left}(n: number): number { if (n === 0) return 1; return ${right}(n - 1); }
function ${right}(n: number): number { if (n === 0) return 2; return ${left}(n - 1); }`;
const main = body => `export function main(): void { ${body} }`;
const print = expression => main(`console.log(String(${expression}));`);
const cases = {
  'final-combination-imported-group-unused-main': { source: `import * as p from "./provider";
    ${main('console.log("entry");let data:Record<string,unknown>={value:0x2};console.log(String(p.take(data.value)));')}`,
    dependencies: { 'provider.deal': `${pair()}
      export function take(value:unknown):number{return left((value as number));}
      export function main():void{throw {name:"STOP",message:"WRONG dependency main"};}` },
    stdout: 'entry\n1\n', groups: 1 },
  'final-combination-async-wrapper-sorted-records': { source: `import * as p from "./provider";
    export async function worker():Promise<number>{
      let rows:readonly Record<string,string>[]|null=null;
      let values:readonly Record<string,string>[]=rows??[{name:"Beta"},{name:"Alpha"}];
      let sorted=Array.from(values,(row): Record<string,string> => row).slice().concat([]).toSorted((a,b):number=>{
        let left=(a.name??"").toLowerCase();let right=(b.name??"").toLowerCase();return left<right?-1:left>right?1:0;
      });
      let data:Record<string,unknown>={value:sorted};let result=await p.take(data.value);
      console.log(sorted.map((row):string=>(row.name??"").toUpperCase()).join(";"));return result;
    }${main('')}`,
    dependencies: { 'provider.deal': `${pair()}
      export async function take(value:unknown):Promise<number>{return left((value as Record<string,string>[]).length);}
      export function main():void{throw {name:"STOP",message:"WRONG dependency main"};}` },
    stdout: 'ALPHA;BETA\n{"$ok":true,"$value":1}\n', async: true, groups: 1 },
  'final-combination-captured-group-read-boundary': { source: `import * as p from "./provider";
    ${main('console.log("entry");console.log(String(p.run(0x2)));')}`,
    dependencies: { 'provider.deal': `
      function left(n:number):number{
        let value=n;
        const next=function(x:number):number{value=value+1;return right(x)+value;};
        if(n===0)return 1;return next(n-1);
      }
      function right(n:number):number{if(n===0)return 2;return left(n-1);}
      function take(value:unknown):number{return value as number;}
      export function run(n:number):number{let data:Record<string,unknown>={value:left(n)};return take(data.value);}
      export function main():void{throw {name:"STOP",message:"WRONG dependency main"};}` },
    stdout: 'entry\n4\n', groups: 1 },
  'final-combination-groups-delayed-readonly-never': { source: `import * as p from "./provider";
    ${main(`console.log("entry");let values:readonly number[];let maybe:readonly number[]|null=null;
      if(maybe===null)values=[0x3,0x1,0x2];else values=maybe;
      let sorted=Array.from(values,(value):number=>value).map((value):number=>value).slice().toSorted((a,b):number=>p.compare(a,b));
      console.log(sorted.map((value):string=>String(value)).join(";"));
      try{p.fail();}catch(failure){console.log((failure as Error).message);}`)}`,
    dependencies: { 'provider.deal': `${pair()}
      function reject():never{throw {name:"STOP",message:"group-never"};}
      export function compare(a:number,b:number):number{return left(0)*(a-b);}
      export function fail():number{return reject();}
      export function main():void{right(1);throw {name:"STOP",message:"WRONG dependency main"};}` },
    stdout: 'entry\n1;2;3\ngroup-never\n', groups: 1 },
  'minimal-private': { source: pair() + print('left(2)'), stdout: '1\n', groups: 1 },
  'multiple-interleaved-groups': { source: `
    function left(n: number): number { if(n === 0) return 1; return right(n-1); }
    function second(n: number): number { if(n === 0) return 3; return fourth(n-1); }
    function ordinary(): number { return 7; }
    function right(n: number): number { if(n === 0) return 2; return left(n-1); }
    function fourth(n: number): number { if(n === 0) return 4; return second(n-1); }
    ${print('left(2) + second(1) + ordinary()')}`, stdout: '12\n', groups: 2 },
  'cross-group-pending-function-value': { source: `
    function left(n: number): number { let next = second; if(n === 0) return next(0); return right(n-1); }
    function right(n: number): number { if(n === 0) return 2; return left(n-1); }
    ${pair('second', 'fourth')}
    ${print('left(2)')}`, stdout: '1\n', groups: 2 },
  'exported-mutual-control': { source: pair().replaceAll('function ', 'export function ')
    + print('left(2)'), stdout: '1\n', groups: 0 },
  'mixed-private-exported-control': { source: pair().replace('function right', 'export function right')
    + print('left(2)'), stdout: '1\n', groups: 0 },
  'singleton-self-control': { source: `
    function self(n: number): number { if(n === 0) return 5; return self(n-1); }
    ${print('self(2)')}`, stdout: '5\n', groups: 0 },
  'acyclic-declaration-order-control': { source: `
    function left(n: number): number { return right(n); }
    function right(n: number): number { return n; }
    ${print('left(2)')}`, stdout: '2\n', groups: 0 },
  'three-member-scc-order': { source: `
    function third(n: number): number { if(n === 0) return 3; return first(n-1); }
    function first(n: number): number { if(n === 0) return 1; return second(n-1); }
    function second(n: number): number { if(n === 0) return 2; return third(n-1); }
    ${print('third(3)')}`, stdout: '3\n', groups: 1 },
  'private-group-called-before-declarations': { source: print('left(2)') + pair(), stdout: '1\n', groups: 1 },
  'private-group-in-imported-module': { source: `import * as p from "./provider"; ${print('p.run()')}`,
    dependencies: { 'provider.deal': pair() + 'export function run(): number { return left(2); }' },
    stdout: '1\n', groups: 1 },
  'optional-function-value-reference': { source: `
    function left(n: number): number { let next: ((n: number) => number) | null = right;
      if(n === 0) return 1; if(next === null) return 0; return next(n-1); }
    function right(n: number): number { if(n === 0) return 2; return left(n-1); }
    ${print('left(2)')}`, stdout: '1\n', groups: 1 },
  'parameter-shadows-function': { source: `
    function left(right: number): number { return right; }
    function right(n: number): number { return left(n); }
    ${print('right(8)')}`, stdout: '8\n', groups: 0 },
  'nested-local-shadows-function': { source: `
    function left(n: number): number { let right = n; return right; }
    function right(n: number): number { return left(n); }
    ${print('right(8)')}`, stdout: '8\n', groups: 0 },
  'group-function-values': { source: `
    function left(n: number): number { let alias = right; if(n === 0) return 1; return alias(n-1); }
    function right(n: number): number { let alias = left; if(n === 0) return 2; return alias(n-1); }
    function apply(fn: (n: number) => number): number { return fn(2); }
    ${main('let alias = left; console.log(String(apply(alias)));')}`, stdout: '1\n', groups: 1 },
  'nested-group-private-outer': { source: `
    function outer(seed: number): number {
      ${pair('innerLeft', 'innerRight')}
      return innerLeft(seed);
    }
    ${print('outer(2)')}`, reject: true },
  'nested-captured-mutable-writes': { source: `
    function outer(seed: number): number {
      let value = seed;
      function left(n: number): number { value = value + 1; if(n === 0) return value; return right(n-1); }
      function right(n: number): number { value = value + 2; if(n === 0) return value; return left(n-1); }
      return left(2);
    }
    ${print('outer(3)')}`, reject: true },
  'nested-distinct-shadowed-captures': { source: `
    function outer(seed: number): number {
      let value = seed;
      function left(n: number): number { if(n === 0) return value; return right(n-1); }
      function right(n: number): number { let value = 9; if(n === 0) return value; return left(n-1); }
      return left(2) + right(0);
    }
    ${print('outer(3)')}`, reject: true },
  'sorting-map-never-combination': { source: pair() + `
    function reject(): never { throw {name: "STOP", message: "sorted"}; }
    ${main(`let values = [0x3, 0x1, 0x2].slice().toSorted((a, b): number => left(0) * (a-b));
      console.log(values.map((n): string => String(right(n))).join(";"));
      try { values.toSorted((a, b): number => reject()); } catch(failure) { console.log((failure as Error).message); }`)}`,
    stdout: '1;2;1\nsorted\n', groups: 1 },
  'function-expression-free-reference-and-captured-writes': { source: `
    function left(n: number): number {
      let value = n;
      const next = function(x: number): number { value = value + 1; return right(x) + value; };
      if(n === 0) return 1; return next(n-1);
    }
    function right(n: number): number { if(n === 0) return 2; return left(n-1); }
    ${print('left(2)')}`, stdout: '4\n', groups: 1 },
  'function-expression-parameter-shadow-control': { source: `
    function left(n: number): number { const read = (right: number): number => right; return n; }
    function right(n: number): number { return left(n); }
    ${print('right(6)')}`, stdout: '6\n', groups: 0 },
  'assertion-free-reference': { source: `
    function left(n: number): number { if(n === 0) return 1; return (right as (n: number) => number)(n-1); }
    function right(n: number): number { if(n === 0) return 2; return left(n-1); }
    ${print('left(2)')}`, stdout: '1\n', groups: 1 },
  'object-computed-key-free-reference': { source: `
    function left(n: number): number { if(n === 0) return 1; let record: Record<string, string> = {[String(right(n-1))]: "yes"}; return (record["2"] ?? "") === "yes" ? 1 : 0; }
    function right(n: number): number { if(n === 0) return 2; return left(n-1); }
    ${print('left(1)')}`, stdout: '1\n', groups: 1 },
  'private-async-mutual': { source: `
    async function left(n: number): Promise<number> { if(n === 0) return 1; return await right(n-1); }
    async function right(n: number): Promise<number> { if(n === 0) return 2; return await left(n-1); }
    export async function worker(): Promise<number> { return await left(2); }
    ${main('')}`, stdout: '{"$ok":true,"$value":1}\n', async: true, groups: 1 },
  'reject-module-early-capture': { source: `let value = 1;
    function left(n: number): number { if(n === 0) return value; return right(n-1); }
    function right(n: number): number { if(n === 0) return value; return left(n-1); }
    ${print('left(2)')}`, reject: true },
  'reject-nested-before-local-declaration': { source: `function outer(): number {
    function left(n: number): number { if(n === 0) return value; return right(n-1); }
    function right(n: number): number { if(n === 0) return value; return left(n-1); }
    let value = 1; return left(2);
    } ${print('outer()')}`, reject: true },
  'reject-nested-group-arity': { source: main(pair() + 'left();'), reject: true },
};

function invoke(command, args) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024, timeout: 120000 });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function projectAt(project, fixture) {
  fs.mkdirSync(path.join(project, 'src'), { recursive: true });
  const entry = path.join(project, 'src/main.deal');
  fs.writeFileSync(entry, fixture.source);
  for (const [file, source] of Object.entries(fixture.dependencies || {})) {
    fs.writeFileSync(path.join(project, 'src', file), source);
  }
  fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
  }));
  return entry;
}
function artifacts(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true }).sort()
    .filter(file => fs.statSync(path.join(directory, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(directory, file), 'utf8')]));
}
function runtime(output, fixture) {
  if (!fixture.async) return invoke(process.execPath, [path.join(output, 'main.js')]);
  return invoke(process.execPath, ['-e', `
    const entry = require(${JSON.stringify(path.join(output, 'main.js'))});
    const runtime = require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
    runtime.invokeAsyncExport(entry, 'worker', 'number').then(value => {
      console.log(JSON.stringify(value)); if(!value.$ok) process.exitCode = 1;
    }).catch(error => { console.error(error); process.exitCode = 1; });
  `]);
}
const json = value => JSON.parse(CanonicalJson.serializeText(value));
const id = value => value === null ? null : json(canonical.semanticIdJson(value));
function unitSnapshot(unit) {
  return {
    module: unit.moduleId.path,
    ops: unit.ops.map(op => {
      const span = op.origin.span;
      return { opId: id(op.opId), result: id(op.result), operands: op.operands.map(id),
        contract: CanonicalJson.serializeText(canonical.toJson(op.contract)), parent: id(op.origin.parentOpId),
        anchor: id(op.origin.anchorId), originKind: op.origin.kind.name,
        block: id(unit.bodyTable.opBlocks.get(op.opId) || null), sourceId: op.origin.sourceId,
        span: [span.startLine, span.startColumn, span.endLine, span.endColumn,
          span.startScalarOffset, span.endScalarOffset] };
    }),
    functions: [...unit.functions.values()].map(fn => ({ id: id(fn.functionId), body: id(fn.body),
      descriptor: fn.descriptor.canonicalSpecText(), name: fn.sourceName,
      captures: fn.captures.map(capture => json(canonical.bindingGenerationJson(capture))) })),
    bindings: [...unit.functionBindings].map(([key, binding]) =>
      [id(new FunctionAllocationIdentity(key)), json(canonical.bindingJson(binding))]),
    blocks: [...unit.bodyTable.blockOps].map(([key, ops]) => [id(key), ops.map(id)]),
    opBlocks: [...unit.bodyTable.opBlocks].map(([key, block]) => [id(key), id(block)]),
  };
}

// Adapter sources are embedded so this test creates only external observer classes.
const ORACLE_SOURCE = String.raw`package deal.arkts.test;

import deal.codegen.Backend;
import deal.module.CompilationOrchestrator;
import deal.semantic.*;
import deal.semantic.ir.*;
import java.nio.file.Path;
import java.util.*;

/** Read-only public phase projection. No JVM compiler sources or results are replaced. */
public final class RecursiveGroupOracle {
    static CanonicalJson.Value id(SemanticId id) {
        return id == null ? CanonicalJson.nullValue() : ContractSnapshotCanonicalizer.semanticIdJson(id);
    }
    static CanonicalJson.Value ids(Collection<? extends SemanticId> ids) {
        return CanonicalJson.arr(ids.stream().map(RecursiveGroupOracle::id).toList());
    }
    public static void main(String[] args) throws Exception {
        Path entry = Path.of(args[0]);
        var invocation = CompilerProfileProvider.resolve(ReleaseConfiguration.CURRENT_RELEASE_STATE,
            ReleaseConfiguration.releaseCapabilityRegistry());
        var compiler = new CompilationOrchestrator(entry, Path.of(args[1]), false, false, false, false,
            Backend.JS, Map.of(), List.of(entry.getParent()), null, invocation);
        var output = System.out;
        boolean compiled;
        try { System.setOut(System.err); compiled = compiler.compile(); }
        finally { System.setOut(output); }
        if (!compiled) throw new AssertionError(compiler.diagnostics());
        var project = compiler.producedProject();
        var facts = new SemanticIrValidator.ComparisonFacts(project.interfaceIndex().interfaceIndexDigest(),
            project.semanticProfile(), invocation.capabilityRegistryHash());
        if (SemanticIrValidator.validate(project, facts).isPresent()) throw new AssertionError("IR admission");
        for (var unit : project.modules().values()) {
            var ops = new ArrayList<CanonicalJson.Value>();
            for (var op : unit.ops()) {
                var origin = op.origin(); var span = origin.span();
                var block = unit.bodyTable().opBlocks().get(op.opId());
                ops.add(CanonicalJson.obj(
                    CanonicalJson.e("opId", id(op.opId())),
                    CanonicalJson.e("result", op.result() == null ? CanonicalJson.nullValue()
                        : ContractSnapshotCanonicalizer.semanticIdJson((SemanticId) op.result())),
                    CanonicalJson.e("operands", ids(op.operands())),
                    CanonicalJson.e("contract", CanonicalJson.str(CanonicalJson.serializeText(ContractSnapshotCanonicalizer.toJson(op.contract())))),
                    CanonicalJson.e("parent", id(origin.parentOpId())),
                    CanonicalJson.e("anchor", id(origin.anchorId())),
                    CanonicalJson.e("originKind", CanonicalJson.str(origin.kind().name())),
                    CanonicalJson.e("block", id(block)),
                    CanonicalJson.e("sourceId", CanonicalJson.str(origin.sourceId())),
                    CanonicalJson.e("span", CanonicalJson.arr(CanonicalJson.intValue(span.startLine()),
                        CanonicalJson.intValue(span.startColumn()), CanonicalJson.intValue(span.endLine()),
                        CanonicalJson.intValue(span.endColumn()), CanonicalJson.intValue(span.startScalarOffset()),
                        CanonicalJson.intValue(span.endScalarOffset())))));
            }
            var functions = new ArrayList<CanonicalJson.Value>();
            for (var function : unit.functions().values()) functions.add(CanonicalJson.obj(
                CanonicalJson.e("id", id(function.functionId())),
                CanonicalJson.e("body", id(function.body())),
                CanonicalJson.e("descriptor", CanonicalJson.str(function.descriptor().canonicalSpecText())),
                CanonicalJson.e("name", function.sourceName() == null ? CanonicalJson.nullValue() : CanonicalJson.str(function.sourceName())),
                CanonicalJson.e("captures", CanonicalJson.arr(function.captures().stream()
                    .map(ContractSnapshotCanonicalizer::bindingGenerationJson).toList()))));
            var bindings = new ArrayList<CanonicalJson.Value>();
            for (var binding : unit.functionBindings().entrySet()) bindings.add(CanonicalJson.arr(
                id(binding.getKey()), ContractSnapshotCanonicalizer.bindingJson(binding.getValue())));
            var blocks = new ArrayList<CanonicalJson.Value>();
            for (var block : unit.bodyTable().blockOps().entrySet()) blocks.add(CanonicalJson.arr(id(block.getKey()), ids(block.getValue())));
            var opBlocks = new ArrayList<CanonicalJson.Value>();
            for (var block : unit.bodyTable().opBlocks().entrySet()) opBlocks.add(CanonicalJson.arr(id(block.getKey()), id(block.getValue())));
            System.out.println(CanonicalJson.serializeText(CanonicalJson.obj(
                CanonicalJson.e("module", CanonicalJson.str(unit.moduleId().path())),
                CanonicalJson.e("ops", CanonicalJson.arr(ops)),
                CanonicalJson.e("functions", CanonicalJson.arr(functions)),
                CanonicalJson.e("bindings", CanonicalJson.arr(bindings)),
                CanonicalJson.e("blocks", CanonicalJson.arr(blocks)),
                CanonicalJson.e("opBlocks", CanonicalJson.arr(opBlocks)))));
        }
    }
}
`;
const OBSERVER_SOURCE = String.raw`package deal.arkts.test;

import java.lang.classfile.*;
import java.lang.classfile.instruction.ReturnInstruction;
import java.lang.constant.*;
import java.lang.instrument.*;
import java.nio.file.*;
import java.security.ProtectionDomain;

/** Observes successful allocator returns; leaves all original instructions and values intact. */
public final class RecursiveAllocationObserver {
    public static void premain(String file, Instrumentation instrumentation) {
        System.setProperty("recursive.allocation.file", file);
        instrumentation.addTransformer(new ClassFileTransformer() {
            public byte[] transform(ClassLoader loader, String name, Class<?> type,
                                    ProtectionDomain domain, byte[] bytes) {
                if (!name.equals("deal/semantic/ir/SemanticIdAllocator")) return null;
                return ClassFile.of().transformClass(ClassFile.of().parse(bytes),
                    ClassTransform.transformingMethods(method -> method.methodName().equalsString("next"),
                        MethodTransform.transformingCode((builder, element) -> {
                            if (element instanceof ReturnInstruction ret && ret.typeKind() == TypeKind.LONG) {
                                builder.dup2().aload(1).lload(2).aload(4).lload(5).invokestatic(
                                    ClassDesc.of("deal.arkts.test.RecursiveAllocationObserver"), "observe",
                                    MethodTypeDesc.ofDescriptor("(JLjava/lang/Object;JLjava/lang/Object;J)V"));
                            }
                            builder.with(element);
                        })));
            }
        });
    }
    public static synchronized void observe(long id, Object module, long ordinal, Object role, long synthetic) {
        try {
            var path = module.getClass().getMethod("path").invoke(module);
            Files.writeString(Path.of(System.getProperty("recursive.allocation.file")),
                id + "\t" + path + "\t" + ordinal + "\t" + role + "\t" + synthetic + "\n",
                StandardOpenOption.CREATE, StandardOpenOption.APPEND);
        } catch (Exception failure) { throw new AssertionError(failure); }
    }
}
`;

test('canonical recursive groups: production artifacts, full IR and complete allocation coordinates', t => {
  const work = fs.mkdtempSync('/tmp/opencode/deal-recursive-production-');
  const originalBuild = ModuleLowerer.prototype.buildUnit;
  const originalNext = SemanticIdAllocator.prototype.next;
  try {
    const adapters = path.join(work, 'classes');
    const empty = path.join(work, 'empty');
    fs.mkdirSync(adapters); fs.mkdirSync(empty);
    const oracle = path.join(work, 'RecursiveGroupOracle.java');
    const observer = path.join(work, 'RecursiveAllocationObserver.java');
    fs.writeFileSync(oracle, ORACLE_SOURCE); fs.writeFileSync(observer, OBSERVER_SOURCE);
    const javac = invoke('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty,
      '-cp', classes, '-d', adapters, oracle, observer]);
    assert.equal(javac.status, 0, javac.stderr);
    const manifest = path.join(work, 'observer.mf');
    fs.writeFileSync(manifest, 'Premain-Class: deal.arkts.test.RecursiveAllocationObserver\n\n');
    const agent = path.join(work, 'observer.jar');
    const jar = invoke('jar', ['cfm', agent, manifest, '-C', adapters, '.']);
    assert.equal(jar.status, 0, jar.stderr);
    let units = [], allocations = [];
    ModuleLowerer.prototype.buildUnit = function (...args) {
      const unit = originalBuild.apply(this, args); units.push(unit); return unit;
    };
    SemanticIdAllocator.prototype.next = function (module, ordinal, role, synthetic) {
      const value = originalNext.call(this, module, ordinal, role, synthetic);
      allocations.push([value, module.path, ordinal, role.name, synthetic]); return value;
    };
    for (const [name, fixture] of Object.entries(cases)) {
      t.diagnostic(name);
      const project = path.join(work, name), entry = projectAt(project, fixture);
      const output = path.join(project, 'out'), diagnostics = path.join(project, 'diagnostics.json');
      const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
      const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
      assert.equal(jvm.status, fixture.reject ? 1 : 0, name + ' JVM admission: ' + jvm.stderr);
      const expectedDiagnostics = fs.readFileSync(diagnostics, 'utf8');
      const expectedArtifacts = artifacts(output);
      const expectedRuntime = fixture.reject ? null : runtime(output, fixture);
      if (!fixture.reject) {
        assert.equal(expectedRuntime.status, 0, name + ': ' + expectedRuntime.stderr);
        assert.equal(expectedRuntime.stdout, fixture.stdout, name + ' observable execution');
      } else assert.deepEqual(expectedArtifacts, {}, name + ' rejected input emits nothing');
      fs.rmSync(output, { recursive: true, force: true }); fs.rmSync(diagnostics);
      const native = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(native.status, jvm.status, name + ' native admission: ' + native.stderr);
      assert.equal(fs.readFileSync(diagnostics, 'utf8'), expectedDiagnostics, name + ' raw diagnostics');
      assert.deepEqual(artifacts(output), expectedArtifacts, name + ' exact JS/maps/runtime bytes');
      if (fixture.reject) continue;
      assert.deepEqual(runtime(output, fixture), expectedRuntime, name + ' runtime and effects');
      const allocationFile = path.join(project, 'allocations.tsv');
      const expected = invoke('java', ['-javaagent:' + agent + '=' + allocationFile,
        '-cp', adapters + path.delimiter + classes, 'deal.arkts.test.RecursiveGroupOracle', entry, output]);
      assert.equal(expected.status, 0, name + ' oracle: ' + expected.stderr);
      units = []; allocations = [];
      const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, output))));
      assert.equal(report.internalError, null, name); assert.ok(report.modules, name);
      const expectedAllocations = fs.readFileSync(allocationFile, 'utf8').trim().split('\n').map(line => {
        const [value, module, ordinal, role, synthetic] = line.split('\t');
        return [+value, module, +ordinal, role, +synthetic];
      });
      assert.deepEqual(allocations, expectedAllocations, name + ' full successful allocation stream');
      const expectedUnits = expected.stdout.trim().split('\n').map(JSON.parse);
      const actualUnits = units.map(unitSnapshot);
      // Function maps have no iteration-order contract (the JVM uses Map.copyOf).
      for (const unit of [...expectedUnits, ...actualUnits]) {
        unit.functions.sort((left, right) => left.id.id - right.id.id);
        unit.bindings.sort((left, right) => left[0].id - right[0].id);
      }
      assert.deepEqual(actualUnits, expectedUnits,
        name + ' all contracts/IDs/origins/spans/functions/captures/body tables/registry');
      const groups = units.flatMap(unit => unit.ops.filter(op => op.kind.name === 'RECURSIVE_GROUP_INIT'));
      assert.equal(groups.length, fixture.groups, name + ' canonical group count');
      for (const group of groups) {
        const owner = units.find(unit => unit.ops.includes(group));
        for (const binding of group.payload.bindings) {
          assert.ok(!owner.ops.some(op => op.kind.name === 'BINDING_ALLOC' && op.payload.binding === binding),
            name + ' group alone owns member allocation');
          assert.ok(!owner.ops.some(op => op.kind.name === 'BINDING_INIT' && op.payload.binding === binding),
            name + ' group alone owns member publication');
        }
      }
    }
  } finally {
    ModuleLowerer.prototype.buildUnit = originalBuild;
    SemanticIdAllocator.prototype.next = originalNext;
    fs.rmSync(work, { recursive: true, force: true });
  }
});
