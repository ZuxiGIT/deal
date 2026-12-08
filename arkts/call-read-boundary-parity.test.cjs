const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');
const later = 'function later(): number { console.log("later"); return 2; }';
const take = 'function take(value: unknown, other: number): void { console.log("callee"); console.log(String(value as number)); }';
const main = body => `export function main(): void { ${body} }`;
const cases = {
  'combined-order-read-sorted-records': { source: 'import * as p from "./provider";' + `
    function later():number { console.log("later"); return 0x2; }
    export function main():void {
      let input:readonly Record<string,string>[]|null=null;
      let rows:readonly Record<string,string>[]=input??[{name:"Beta"},{name:"Alpha"}];
      let sorted=Array.from(rows,(row): Record<string,string> => row).map((row): Record<string,string> => row)
        .slice(0x0,Math.min(rows.length,0x2)).concat([]).toSorted((a,b):number=>{
          let left=(a.name??"").toLowerCase();let right=(b.name??"").toLowerCase();return left<right?-1:left>right?1:0;
        });
      let data:Record<string,unknown>={value:sorted};p.take(data.value,later());
      console.log(sorted.includes(rows[0])?"identity":"missing");
    }`, dependencies: { 'provider.deal': `export class Row{readonly value:number;}
      export function take(value:unknown,other:number):void {
        console.log("callee");let rows=value as Record<string,string>[];
        console.log(rows.map((row):string=>(row.name??"").toUpperCase()).join(";"));
      }` }, stdout: 'later\ncallee\nALPHA;BETA\nidentity\n' },
  'combined-order-read-async-source': { source: 'import * as p from "./provider";' + `
    function later():number{console.log("later");return 0x1;}
    export async function worker():Promise<number>{
      let data:Record<string,unknown>={value:[0x3,0x1,0x2]};
      let values=await p.take(data.value,later());
      let sorted=Array.from(values,(value):number=>value).slice().concat([0x0]).toSorted((a,b):number=>a-b);
      console.log(sorted.map((value):string=>String(value)).join(";"));return sorted.indexOf(0x2);
    }` + main(''), dependencies: { 'provider.deal': `export class Row{readonly value:number;}
      export async function take(value:unknown,other:number):Promise<number[]>{console.log("callee");return value as number[];}` },
    async: true, stdout: 'later\ncallee\n0;1;2;3\n{"$ok":true,"$value":2}\n' },
  'combined-order-read-assignment-later-effect': { source: 'import * as p from "./provider";' + `
    export function main():void {
      let original:Record<string,unknown>={value:7};let current=original;
      let later=():number=>{console.log("later");let previous=current;current={value:9};return previous===original?0:1;};
      p.take((current=original).value,later());console.log(String(current.value as number));
    }`, dependencies: { 'provider.deal': 'export class Row{value:number;}export ' + take }, stdout: 'later\ncallee\n7\n9\n' },
  'combined-order-read-never-before-next-effect': { source: 'import * as p from "./provider";' + `
    function reject():never{throw {name:"STOP",message:"before"};}
    function argument():number{return reject();}
    function later():number{console.log("later");return 0;}
    export function main():void {
      let data:Record<string,unknown>={value:1};
      try{p.take(data.value,argument());}catch(error){console.log((error as Error).message);}
      p.take(data.value,later());
    }`, dependencies: { 'provider.deal': 'export class Row{value:number;}export ' + take }, stdout: 'before\nlater\ncallee\n1\n' },
  'combined-order-read-delayed-selection': { source: 'import * as p from "./provider";' + `
    export function main():void {
      let values:readonly number[];let maybe:readonly number[]|null=null;
      if(maybe===null)values=[0x3,0x1];else values=maybe;
      let data:Record<string,unknown>={value:values.slice().toSorted((a,b):number=>a-b)};
      p.take(data.value);
    }`, dependencies: { 'provider.deal': 'export class Row{value:number;}export function take(value:unknown):void{console.log((value as number[]).map((n):string=>String(n)).join(";"));}' }, stdout: '1;3\n' },
  'declared-unknown-member': { source: take + later + main('let data: Record<string, unknown> = {value: 7}; take(data.value, later());'), stdout: 'later\ncallee\n7\n' },
  'declaration-owned-failure-after-later-argument': { source: take + later + main('let data: Record<string, unknown> = {value: "bad"}; take(data.value, later());'), stdout: 'later\ncallee\n', failure: true },
  'missing-unknown-member': { source: 'function take(value: unknown): void { console.log(value === undefined ? "missing" : "present"); }' + main('let data: Record<string, unknown> = {}; take(data.value);'), stdout: 'missing\n' },
  'decoded-records-parsed-facts': { source: 'import * as decoded from "./provider";' + main('let parsed: Record<string, unknown> = {facts: [1,2]}; console.log(String(decoded.records(parsed.facts)));'), dependencies: { 'provider.deal': 'export function records(value: unknown): number { let values = value as number[]; return values.length; }' }, stdout: '2\n' },
  'imported-declared-unknown-member': { source: 'import * as p from "./provider";' + later + main('let data: Record<string, unknown> = {value: 8}; p.take(data.value, later());'), dependencies: { 'provider.deal': 'export ' + take }, stdout: 'later\ncallee\n8\n' },
  'declared-alias-unknown-member': { source: 'export ' + take + later + main('let data: Record<string, unknown> = {value: 9}; const alias = take; alias(data.value, later());'), stdout: 'later\ncallee\n9\n' },
  'dynamic-callback-keeps-read-check': { source: take + later + 'function apply(callback: (value: unknown, other: number) => void, data: Record<string, unknown>): void { callback(data.value, later()); }' + main('let data: Record<string, unknown> = {value: 10}; apply(take, data);'), stdout: 'later\ncallee\n10\n' },
  'dynamic-callback-once': { source: later + `function apply(callback: (value: unknown, other: number) => void, data: Record<string, unknown>): void {
    callback(data.value, later());
  }` + main('let data: Record<string, unknown> = {value: 11}; let calls: number = 0; apply((value: unknown, other: number): void => { calls += 1; console.log(String(value as number)); }, data); console.log(String(calls));'), stdout: 'later\n11\n1\n' },
  'nested-call-argument-scopes': { source: take + later + 'function receive(value: unknown): Record<string, unknown> { console.log("receive"); return {value: value}; }' + main('let data: Record<string, unknown> = {value: 12}; take(receive(data.value).value, later());'), stdout: 'receive\nlater\ncallee\n12\n' },
  'member-receiver-once-and-repeated-read': { source: take + later + 'function receiver(data: Record<string, unknown>): Record<string, unknown> { console.log("receiver"); return data; }' + main('let data: Record<string, unknown> = {value: 13}; take(receiver(data).value, later()); console.log(String(data.value as number)); take(data.value, later());'), stdout: 'receiver\nlater\ncallee\n13\n13\nlater\ncallee\n13\n' },
  'multiple-unknown-and-narrowed-arguments': { source: 'function pair(a: unknown, b: number, c: unknown): void { console.log(String(a as number)); console.log(String(b)); console.log(String(c as number)); }' + main('let data: Record<string, unknown> = {a: 1, b: 2, c: 3}; if (typeof data.b === "number") { pair(data.a, data.b, data.c); }'), stdout: '1\n2\n3\n' },
  'checked-assertion-fails-before-later-argument': { source: 'function take(value: number, other: number): void { console.log("unreachable"); }' + later + main('let data: Record<string, unknown> = {value: "bad"}; take(data.value as number, later());'), stdout: '', failure: true },
  'literal-index-keeps-read-check': { source: take + later + main('let data: Record<string, unknown> = {value: 14}; take(data["value"], later());'), stdout: 'later\ncallee\n14\n' },
  'computed-index-keeps-read-check': { source: take + later + main('let data: Record<string, unknown> = {value: 15}; let key: string = "value"; take(data[key], later());'), stdout: 'later\ncallee\n15\n' },
  'array-element-keeps-read-check': { source: take + later + main('let values: unknown[] = [16]; take(values[0], later());'), stdout: 'later\ncallee\n16\n' },
  'nullable-member-keeps-envelope': { source: 'function take(value: string | undefined, other: number): void { console.log(value === undefined ? "missing" : value); }' + later + main('let data: Record<string, string> = {}; take(data.value, later());'), stdout: 'later\nmissing\n' },
  'narrowed-member-keeps-storage-envelope': { source: 'function take(value: string, other: number): void { console.log(value); }' + later + main('let data: Record<string, string> = {value: "seventeen"}; if (data.value !== undefined) { take(data.value, later()); }'), stdout: 'later\nseventeen\n' },
  'array-member-descriptor-keeps-read-check': { source: 'class Box { values: number[]; } function take(value: number[]): void { console.log(String(value[0])); }' + main('let data: Box = {values: [18]}; take(data.values);'), stdout: '18\n' },
  'function-member-signature-keeps-read-check': { source: 'class Box { callback: (x: number) => number; } function take(value: (x: number) => number): void { console.log(String(value(2))); }' + main('let data: Box = {callback: (x: number): number => x + 17}; take(data.callback);'), stdout: '19\n' },
  'class-field-keeps-read-check': { source: 'class Box { value: number; } function take(value: number, other: number): void { console.log(String(value)); }' + later + main('let box: Box = {value: 20}; take(box.value, later());'), stdout: 'later\n20\n' },
  'class-function-field-dynamic-call': { source: 'class Box { callback: (value: unknown, other: number) => void; }' + take + later + main('let box: Box = {callback: take}; let data: Record<string, unknown> = {value: 21}; box.callback(data.value, later());'), stdout: 'later\ncallee\n21\n' },
  'untrusted-host-record-callee-owned-failure': { source: 'import * as host from "host";' + take + later + main('let data = host.make(); take(data.value, later());'), host: { declaration: 'export function make(): Record<string, unknown>;', runtime: 'const rt = require("./deal/runtime.js"); exports.make = () => rt.makeTable({value: "bad"});' }, stdout: 'later\ncallee\n', failure: true },
  'untrusted-host-index-canonical-failure-timing': { source: 'import * as host from "host"; function take(value: number, other: number): void { console.log("unreachable"); }' + later + main('let values = [1]; host.corrupt(values); take(values[0], later());'), host: { declaration: 'export function corrupt(values: number[]): void;', runtime: 'exports.corrupt = values => { values[0] = "bad"; };' }, stdout: 'later\n', failure: true, code: 'E8001' },
  'untrusted-host-class-field-read-failure': { source: 'import * as host from "host"; class Box { value: number; } function take(value: number, other: number): void { console.log("unreachable"); }' + later + main('let box: Box = {value: 1}; host.corrupt(box); take(box.value, later());'), host: { declaration: 'export function corrupt(value: unknown): void;', runtime: 'exports.corrupt = box => { box.value = undefined; };' }, stdout: '', failure: true },
  'narrowed-class-field-keeps-storage-envelope': { source: 'class Box { value: number | undefined; } function take(value: number, other: number): void { console.log(String(value)); }' + later + main('let box: Box = {value: 25}; if (box.value !== undefined) { take(box.value, later()); }'), stdout: 'later\n25\n' },
  'reject-host-call-invalidated-property-refinement': { source: 'import * as host from "host"; class Box { value: number | undefined; } function take(value: number): void {}' + main('let box: Box = {value: 1}; if (box.value !== undefined) { host.corrupt(box); take(box.value); }'), host: { declaration: 'export function corrupt(value: unknown): void;', runtime: '' }, reject: true },
  'unknown-refinement-call-then-unrefined-read': { source: 'function take(value: number): void { console.log(String(value)); } function raw(value: unknown): void { console.log(String(value as number)); }' + main('let data: Record<string, unknown> = {value: 22}; if (typeof data.value === "number") { take(data.value); } raw(data.value);'), stdout: '22\n22\n' },
  'awaited-declared-member-argument': { source: 'export async function take(value: unknown): Promise<number> { return value as number; } export async function worker(): Promise<number> { let data: Record<string, unknown> = {value: 23}; return await take(data.value); }' + main(''), async: true, stdout: '{"$ok":true,"$value":23}\n' },
  'awaited-dynamic-member-argument': { source: 'export async function take(value: unknown): Promise<number> { return value as number; } async function apply(callback: (value: unknown) => Promise<number>, data: Record<string, unknown>): Promise<number> { return await callback(data.value); } export async function worker(): Promise<number> { let data: Record<string, unknown> = {value: 24}; return await apply(take, data); }' + main(''), async: true, stdout: '{"$ok":true,"$value":24}\n' },
  'reject-unextracted-unknown': { source: 'function take(value: number): void {}' + main('let data: Record<string, unknown> = {value: 1}; take(data.value);'), reject: true },
  'reject-optional-to-required': { source: 'function take(value: number): void {}' + main('let data: Record<string, number> = {value: 1}; take(data.value);'), reject: true },
  'reject-wrong-function-signature': { source: 'function take(value: (x: string) => number): void {}' + main('let data: Record<string, unknown> = {}; take(data.value as (x: number) => number);'), reject: true },
};

function invoke(command, args) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024, timeout: 120000 });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function snapshot(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true }).sort()
    .filter(file => fs.statSync(path.join(directory, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(directory, file))]));
}
function saveEvidence(name, side, files) {
  const base = process.env.ARKTS_CALL_READ_EVIDENCE;
  if (!base) return;
  for (const [file, contents] of Object.entries(files)) {
    const target = path.join(base, name, side, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, contents);
  }
}
function projectAt(project, fixture) {
  const entry = path.join(project, 'src/main.deal');
  fs.mkdirSync(path.dirname(entry), { recursive: true });
  fs.writeFileSync(entry, fixture.source);
  for (const [file, text] of Object.entries(fixture.dependencies || {})) {
    fs.writeFileSync(path.join(project, 'src', file), text);
  }
  if (fixture.host) fs.writeFileSync(path.join(project, 'src/host.d.deal'), fixture.host.declaration);
  fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
    externals: fixture.host ? { host: { declaration: 'src/host.d.deal' } } : {},
  }));
  return entry;
}
function runtime(output, fixture) {
  if (fixture.host) {
    assert.ok(!fs.existsSync(path.join(output, 'host.js')));
    fs.writeFileSync(path.join(output, 'host.js'), fixture.host.runtime);
  }
  if (fixture.async) return invoke(process.execPath, ['-e', `
    const entry = require(${JSON.stringify(path.join(output, 'main.js'))});
    const rt = require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
    rt.invokeAsyncExport(entry, 'worker', 'number').then(result => console.log(JSON.stringify(result)))
      .catch(error => { console.error(error); process.exitCode = 1; });
  `]);
  return invoke(process.execPath, [path.join(output, 'main.js')]);
}
for (const [name, fixture] of Object.entries(cases)) {
  test('call read boundary raw JVM diagnostics/artifacts/runtime: ' + name, () => {
    const project = fs.mkdtempSync('/tmp/opencode/deal-call-read-boundary-');
    try {
      const entry = projectAt(project, fixture);
      const output = path.join(project, 'out');
      const diagnostics = path.join(project, 'diagnostics.json');
      const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
      const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
      assert.equal(jvm.status, fixture.reject ? 1 : 0, name + ': ' + jvm.stderr);
      const expectedDiagnostics = fs.readFileSync(diagnostics);
      const expectedArtifacts = snapshot(output);
      const expectedRuntime = fixture.reject ? null : runtime(output, fixture);
      saveEvidence(name, 'jvm', { 'source.deal': fixture.source, 'diagnostics.json': expectedDiagnostics,
        'compile.json': JSON.stringify(jvm), 'execution.json': JSON.stringify(expectedRuntime),
        ...Object.fromEntries(Object.entries(expectedArtifacts).map(([file, value]) => ['artifacts/' + file, value])) });
      if (expectedRuntime !== null) {
        assert.equal(expectedRuntime.status, fixture.failure ? 1 : 0, expectedRuntime.stderr);
        assert.equal(expectedRuntime.stdout, fixture.stdout, name + ' JVM effect order');
        if (fixture.failure) assert.ok(expectedRuntime.stderr.startsWith('DEAL_ERROR_CODE: ' + (fixture.code || 'E8001') + ' '), expectedRuntime.stderr);
      } else assert.deepEqual(expectedArtifacts, {});
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics);
      const actual = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(actual.status, jvm.status, actual.stderr + fs.readFileSync(diagnostics, 'utf8'));
      assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics, 'unnormalized diagnostic bytes');
      const actualArtifacts = snapshot(output);
      assert.deepEqual(actualArtifacts, expectedArtifacts, 'complete unmodified JS/maps/runtime bytes');
      const actualRuntime = expectedRuntime === null ? null : runtime(output, fixture);
      saveEvidence(name, 'arkts', { 'diagnostics.json': fs.readFileSync(diagnostics),
        'compile.json': JSON.stringify(actual), 'execution.json': JSON.stringify(actualRuntime),
        ...Object.fromEntries(Object.entries(actualArtifacts).map(([file, value]) => ['artifacts/' + file, value])) });
      if (expectedRuntime !== null) assert.deepEqual(actualRuntime, expectedRuntime, 'once-only effects, failure origin and argument/callee timing');
    } finally { fs.rmSync(project, { recursive: true, force: true }); }
  });
}

test('call read boundary full raw IR contracts, identities, source origins and ownership', () => {
  const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
  const { compileProjectJson } = require('./src/project/compile.ets');
  const { projectInput } = require('./host-run.cjs');
  const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
  const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
  const work = fs.mkdtempSync('/tmp/opencode/deal-call-read-ir-');
  const original = ModuleLowerer.prototype.buildUnit;
  try {
    const sourcepath = path.join(work, 'empty');
    const adapters = path.join(work, 'classes');
    fs.mkdirSync(sourcepath);
    fs.mkdirSync(adapters);
    const compiled = invoke('javac', ['-proc:none', '-implicit:none', '-sourcepath', sourcepath,
      '-cp', classes, '-d', adapters, path.join(__dirname, 'test-tools/CallReadBoundaryIrOracle.java')]);
    assert.equal(compiled.status, 0, compiled.stderr);
    let units = [];
    ModuleLowerer.prototype.buildUnit = function (...args) {
      const unit = original.apply(this, args);
      units.push(unit);
      return unit;
    };
    const id = value => value === null ? null : JSON.parse(CanonicalJson.serializeText(canonical.semanticIdJson(value)));
    for (const [name, fixture] of Object.entries(cases).filter(([, fixture]) => !fixture.reject)) {
      units = [];
      const project = path.join(work, name);
      const entry = projectAt(project, fixture);
      const output = path.join(project, 'out');
      const expected = invoke('java', ['-cp', adapters + path.delimiter + classes,
        'deal.arkts.test.CallReadBoundaryIrOracle', entry, output, ...(fixture.host ? ['host'] : [])]);
      assert.equal(expected.status, 0, name + ': ' + expected.stderr);
      const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, output))));
      assert.equal(report.internalError, null, name);
      assert.ok(report.modules, name);
      const actual = [];
      for (const unit of units) for (const op of unit.ops) {
        const block = unit.bodyTable.opBlocks.get(op.opId) || null;
        const span = op.origin.span;
        actual.push({ module: unit.moduleId.path, opId: id(op.opId), result: id(op.result),
          operands: op.operands.map(id), contract: CanonicalJson.serializeText(canonical.toJson(op.contract)),
          parent: id(op.origin.parentOpId), block: id(block),
          blockIndex: block === null ? null : unit.bodyTable.blockOps.get(block).indexOf(op.opId),
          sourceId: op.origin.sourceId, span: [span.startLine, span.startColumn,
            span.endLine, span.endColumn, span.startScalarOffset, span.endScalarOffset] });
      }
      saveEvidence(name, 'jvm', { 'ir.jsonl': expected.stdout });
      saveEvidence(name, 'arkts', { 'ir.jsonl': actual.map(op => JSON.stringify(op)).join('\n') + '\n' });
      assert.deepEqual(actual, expected.stdout.trim().split('\n').map(line => JSON.parse(line)), name);
    }
  } finally {
    ModuleLowerer.prototype.buildUnit = original;
    fs.rmSync(work, { recursive: true, force: true });
  }
});

test('call argument member identity tracking clears for repeated AST reads and exceptions', () => {
  const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
  const { MemberAccessExpr } = require('./src/ast/nodes.ets');
  const access = Object.create(MemberAccessExpr.prototype);
  const sameSpelling = Object.create(MemberAccessExpr.prototype);
  const owner = Object.create(ModuleLowerer.prototype);
  owner.callArgumentReads = new Set();
  const seen = [];
  owner.lowerExpressionCore = expression => {
    seen.push([owner.callArgumentReads.has(expression), owner.callArgumentReads.has(sameSpelling)]);
    return 'value';
  };
  assert.equal(owner.lowerCallArgument(access), 'value');
  assert.equal(owner.callArgumentReads.size, 0);
  owner.lowerExpressionCore(access, null);
  owner.lowerCallArgument(access);
  assert.deepEqual(seen, [[true, false], [false, false], [true, false]]);
  assert.equal(owner.callArgumentReads.size, 0);
  owner.lowerExpressionCore = () => { throw Error('argument failure'); };
  assert.throws(() => owner.lowerCallArgument(access), /argument failure/);
  assert.equal(owner.callArgumentReads.size, 0);
});

test('consuming parameter kind-check ownership excludes array and function descriptors', () => {
  const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
  const { DescArray, DescFunc, DescNumber, DescUnknown } = require('./src/semantic/ir/runtime-descriptor.ets');
  assert.equal(ModuleLowerer.consumingCellOwnsKindCheck(DescUnknown.INSTANCE), true);
  assert.equal(ModuleLowerer.consumingCellOwnsKindCheck(DescNumber.INSTANCE), true);
  assert.equal(ModuleLowerer.consumingCellOwnsKindCheck(new DescArray(DescNumber.INSTANCE)), false);
  assert.equal(ModuleLowerer.consumingCellOwnsKindCheck(new DescFunc([], DescNumber.INSTANCE, false)), false);
});
