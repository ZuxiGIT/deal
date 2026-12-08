const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');
const { projectInput } = require('./host-run.cjs');
const { compileProjectJson } = require('./src/project/compile.ets');
const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
const { JsEmitterSession } = require('./src/backend/js-emitter.ets');
const { ChainOperandCompletion, ChainIndex } = require('./src/backend/chain-operand-completion.ets');
const { AsyncTokenCanonical, AsyncTokenAlias, AsyncTokenOwner, AsyncLinkKind } = require('./src/semantic/ir/async-token-id.ets');
const { AwaitPayload } = require('./src/semantic/ir/kind-payload.ets');
const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
const json = value => JSON.parse(CanonicalJson.serializeText(value));
const id = value => value == null ? null : json(canonical.semanticIdJson(value));
const main = 'export function main():void{}';
const target = 'async function target(x:number):Promise<number>{return x;}';
const worker = body => `export async function worker():Promise<number>{let result:number=0;${body}${body.endsWith('}') ? '' : ';'}return result;}\n${main}`;
const cases = {
  'combined-record-key-canonical-wrapper-exported-link': { source: `import * as p from "./provider";
    function key():string{console.log("key");return "value";}
    async function wrapper(n:number):Promise<number>{console.log("wrapper");return await p.target(n);}
    export async function worker():Promise<number>{let rows:Record<string,unknown>={};rows[key()]=await wrapper(7);
      return rows.value as number;} ${main}`,
    dependencies: { 'provider.deal': 'export async function target(n:number):Promise<number>{console.log("provider");return n+1;}export function main():void{throw {name:"STOP",message:"WRONG main"};}' },
    value: 8, stdout: 'key\nwrapper\nprovider\n', nonempty: true },
  'combined-array-readonly-record-sort-before-start': { source: `
    function left(n:number):number{if(n===0)return 1;return right(n-1);}
    function right(n:number):number{if(n===0)return 2;return left(n-1);}
    async function take(value:unknown,other:number):Promise<number>{console.log("start");return (value as Record<string,string>[]).length+other;}
    function later():number{console.log("later");return left(0);}
    export async function worker():Promise<number>{let input:readonly Record<string,string>[]|null=null;
      let rows:readonly Record<string,string>[]=input??[{name:"Beta"},{name:"Alpha"}];
      let sorted=Array.from(rows,(row): Record<string,string> => row).slice().concat([]).toSorted((a,b):number=>{
        let x=(a.name??"").toLowerCase();let y=(b.name??"").toLowerCase();return x<y?-1:x>y?1:0;});
      let data:Record<string,unknown>={value:sorted};let result=[0];result[0]=await take(data.value,later());return result[0];} ${main}`,
    value: 3, stdout: 'later\nstart\n', nonempty: true },
  'private-canonical-direct': { source: target + worker('result=await target(1)'), value: 1, nonempty: true },
  'private-canonical-function-alias': { source: target + worker('let alias=target;result=await alias(2)'), value: 2, nonempty: true },
  'same-unit-exported-alias-result-control': { source: 'export ' + target + worker('result=await target(3)'), value: 3 },
  'same-unit-exported-function-alias-control': { source: 'export ' + target + worker('let alias=target;result=await alias(4)'), value: 4 },
  'imported-alias-result-control': { source: 'import * as p from "./provider";' + worker('result=await p.target(5)'),
    dependencies: { 'provider.deal': 'export ' + target }, value: 5 },
  'imported-function-alias-result-control': { source: 'import * as p from "./provider";' + worker('let alias=p.target;result=await alias(6)'),
    dependencies: { 'provider.deal': 'export ' + target }, value: 6 },
  'conditional-short-circuit-arguments': { source: `
    function effect(n:number):number{console.log(String(n));return n;}
    async function combine(a:number,b:number,c:boolean):Promise<number>{console.log("start");return a+b;}
    ${worker('result=await combine(true?effect(1):effect(9),false?effect(8):effect(2),false && effect(7)>0)')}`,
    value: 3, stdout: '1\n2\nstart\n', nonempty: true, branch: true },
  'nested-await-left-to-right': { source: `
    async function argument(n:number):Promise<number>{console.log(String(n));return n;}
    async function combine(a:number,b:number):Promise<number>{console.log("start");return a*10+b;}
    ${worker('result=await combine(await argument(2),await argument(3))')}`,
    value: 23, stdout: '2\n3\nstart\n', nonempty: true },
  'argument-throw-retains-assignment': { source: `
    function fail():number{console.log("argument");throw {name:"ARG",message:"stop"};}
    async function target(x:number):Promise<number>{console.log("WRONG");return x;}
    ${worker('result=7;try{result=await target(fail());}catch(e){console.log((e as Error).name);}')}`,
    value: 7, stdout: 'argument\nARG\n', nonempty: true },
  'async-throw-retains-assignment': { source: `
    async function target(x:number):Promise<number>{console.log("start");throw {name:"ASYNC",message:"stop"};}
    ${worker('result=8;try{result=await target(1);}catch(e){console.log((e as Error).name);}')}`,
    value: 8, stdout: 'start\nASYNC\n', nonempty: true },
  'static-field-reads-concat-table-argument': { source: `
    class Parameter{type:string;name:string;}
    async function row(type:string,entry:unknown,ids:string[],name:string):Promise<Record<string,unknown>>{return {name:name};}
    async function list(parameter:Parameter):Promise<number>{let checked:Record<string,unknown>[]=[];
      checked[checked.length]=await row(parameter.type+":"+parameter.name,{value:1},["id"],parameter.name);
      return checked.length;}
    ${worker('let p:Parameter={type:"t",name:"n"};result=await list(p)')}`,
    value: 1, nonempty: true, static: true },
  'indirect-captured-body-field-arguments': { source: `
    class Parameter{type:string;name:string;}
    function helper():void{}
    async function row(type:string,entry:unknown,ids:string[],name:string):Promise<Record<string,unknown>>{return {callback:helper};}
    async function rowList(parameter:Parameter,entries:readonly unknown[],ids:string[]):Promise<Record<string,unknown>[]>{
      let checked:Record<string,unknown>[]=[];for(let entry of entries){
        checked[checked.length]=await row(parameter.type,entry,ids,parameter.name);}
      return checked;}
    ${worker('let p:Parameter={type:"t",name:"n"};let checked=await rowList(p,[1,2],["id"]);result=checked.length')}`,
    value: 2, nonempty: true, indirect: true },
  'receiver-key-before-arguments-once': { source: `
    function receiver(values:number[]):number[]{console.log("receiver");return values;}
    function key():number{console.log("key");return 0;}
    function argument():number{console.log("argument");return 9;}
    async function target(x:number):Promise<number>{console.log("start");return x;}
    ${worker('let values=[4];receiver(values)[key()]=await target(argument());result=values[0]')}`,
    value: 9, stdout: 'receiver\nkey\nargument\nstart\n', nonempty: true },
  'class-field-check-fails-before-start': { source: `import * as host from "host";
    class Parameter{type:string;name:string;}
    async function row(type:string,name:string):Promise<number>{console.log("WRONG");return 9;}
    ${worker('let p:Parameter={type:"t",name:"n"};host.corrupt(p);result=4;try{result=await row(p.type,p.name);}catch(e){console.log((e as Error).name);}')}`,
    host: { declaration: 'export function corrupt(value:unknown):void;', runtime: 'exports.corrupt=value=>{value.name=undefined;};' },
    value: 4, stdout: 'E8001\n', nonempty: true },
  'host-async-completion-check-caught': { source: 'import * as host from "host";' + worker(`
    let values=[4];try{values[0]=await host.step(1);}catch(e){console.log((e as Error).name);}result=values[0]`),
    host: { declaration: 'export function step(x:number):Promise<number>;',
      runtime: 'exports.step=async value=>"not a number";' }, value: 4, stdout: 'E8001\n', nonempty: true },
  'record-sort-effects-before-canonical-start': { source: `
    async function target(rows:Record<string,string>[]):Promise<number>{console.log("start");return rows.length;}
    ${worker('let rows:Record<string,string>[]=[{key:"b"},{key:"a"}];result=await target(rows.toSorted((a,b):number=>{console.log("compare");return (a.key??"")<(b.key??"")?-1:1;}))')}`,
    value: 2, stdout: 'compare\nstart\n', nonempty: true },
  'throwing-key-prevents-async-start': { source: `
    function key():number{console.log("key");throw {name:"KEY",message:"stop"};}
    async function target(x:number):Promise<number>{console.log("WRONG");return x;}
    ${worker('let values=[4];try{values[key()]=await target(9);}catch(e){console.log((e as Error).name);}result=values[0]')}`,
    value: 4, stdout: 'key\nKEY\n', nonempty: true },
};
function run(command, args) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8', timeout: 120000, maxBuffer: 64 * 1024 * 1024 });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function artifacts(output) {
  return Object.fromEntries(fs.readdirSync(output, { recursive: true }).sort()
    .filter(file => fs.statSync(path.join(output, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(output, file))]));
}
function saveEvidence(name, side, files) {
  const base = process.env.ARKTS_AWAIT_CHAIN_EVIDENCE;
  if (!base) return;
  for (const [file, contents] of Object.entries(files)) {
    const target = path.join(base, name, side, file);
    fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, contents);
  }
}
function completion(output, fixture) {
  if (fixture.host) fs.writeFileSync(path.join(output, 'host.js'), fixture.host.runtime);
  return run(process.execPath, ['-e', `const entry=require(${JSON.stringify(path.join(output, 'main.js'))});
    const runtime=require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
    runtime.invokeAsyncExport(entry,'worker','number').then(result=>{console.log(JSON.stringify(result));
      if(!result.$ok)process.exitCode=1;}).catch(error=>{console.error(error);process.exitCode=1;});`]);
}
function ir(units) {
  return units.flatMap(unit => unit.ops.map(op => {
    const block = unit.bodyTable.opBlocks.get(op.opId) || null, span = op.origin.span;
    return { module: unit.moduleId.path, opId: id(op.opId), result: id(op.result), operands: op.operands.map(id),
      contract: CanonicalJson.serializeText(canonical.toJson(op.contract)), parent: id(op.origin.parentOpId),
      anchor: id(op.origin.anchorId), originKind: op.origin.kind.name, block: id(block),
      blockIndex: block === null ? null : unit.bodyTable.blockOps.get(block).indexOf(op.opId),
      sourceId: op.origin.sourceId, span: [span.startLine, span.startColumn, span.endLine, span.endColumn,
        span.startScalarOffset, span.endScalarOffset] };
  }));
}
function closures(units) {
  const rows = [];
  const withOps = (unit, ops) => Object.assign(Object.create(Object.getPrototypeOf(unit)), unit, { ops });
  for (const unit of units) {
    const owned = ChainOperandCompletion.structuralOwners(unit);
    for (const op of unit.ops.filter(op => op.kind.name === 'AWAIT')) {
      const add = (mode, candidate, child = op, owners = owned) => rows.push({ mode, module: candidate.moduleId.path,
        child: id(child.opId), closure: new ChainIndex(candidate, owners).operandProducersOf(child).map(p => id(p.opId)) });
      add('actual', unit);
      add('owned-start', unit, op, new Set([...owned, ...unit.ops.filter(p => p.kind.name === 'ASYNC_START').map(p => p.opId)]));
      add('missing-start', withOps(unit, unit.ops.filter(p => p.kind.name !== 'ASYNC_START')));
      const payload = op.payload;
      const childWithToken = token => ({ ...op, payload: new AwaitPayload(token, payload.completionDescriptor, payload.completionBoundaryOpId) });
      const alias = new AsyncTokenAlias(900000001, new AsyncTokenAlias(900000002, payload.token,
        AsyncLinkKind.ADAPTER_INNER), AsyncLinkKind.ADAPTER_INNER);
      add('alias-await', unit, childWithToken(alias));
      add('missing-token', unit, childWithToken(new AsyncTokenCanonical(900000003, AsyncTokenOwner.DEAL_BODY_TASK)));
      let canonicalToken = payload.token;
      while (canonicalToken instanceof AsyncTokenAlias) canonicalToken = canonicalToken.referent;
      add('different-owner-same-token-id', unit, childWithToken(new AsyncTokenCanonical(canonicalToken.id,
        canonicalToken.owner === AsyncTokenOwner.DEAL_BODY_TASK ? AsyncTokenOwner.HOST_OPERATION : AsyncTokenOwner.DEAL_BODY_TASK)));
      add('alias-result-only', withOps(unit, unit.ops.map(p => p.kind.name === 'ASYNC_START'
        && p.result instanceof AsyncTokenCanonical ? { ...p, result: new AsyncTokenAlias(900000004, p.result, AsyncLinkKind.ADAPTER_INNER) } : p)));
      for (const other of units) if (other !== unit) add('cross-unit', other, op, ChainOperandCompletion.structuralOwners(other));
    }
  }
  return rows;
}
let adapter;
function oracle() {
  if (!adapter) {
    adapter = fs.mkdtempSync('/tmp/opencode/await-chain-oracle-');
    const empty = path.join(adapter, 'empty'); fs.mkdirSync(empty);
    const compiled = run('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', classes,
      '-d', adapter, path.join(__dirname, 'test-tools/AwaitChainCompletionOracle.java')]);
    assert.equal(compiled.status, 0, compiled.stderr);
    process.once('exit', () => fs.rmSync(adapter, { recursive: true, force: true }));
  }
  return adapter + path.delimiter + classes;
}
for (const [name, fixture] of Object.entries(cases)) {
  test('await chain raw diagnostics, ALL JS/maps/runtime, IR and frozen closure: ' + name, t => {
    const project = fs.mkdtempSync('/tmp/opencode/await-chain-');
    t.after(() => fs.rmSync(project, { recursive: true, force: true }));
    const entry = path.join(project, 'src/main.deal'), output = path.join(project, 'out');
    fs.mkdirSync(path.dirname(entry)); fs.writeFileSync(entry, fixture.source);
    for (const [file, text] of Object.entries(fixture.dependencies || {})) fs.writeFileSync(path.join(project, 'src', file), text);
    if (fixture.host) fs.writeFileSync(path.join(project, 'src/host.d.deal'), fixture.host.declaration);
    fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({ languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
      externals: fixture.host ? { host: { declaration: 'src/host.d.deal' } } : {} }));
    const diagnostics = path.join(project, 'diagnostics.json');
    const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
    const expected = run('java', ['-cp', classes, 'deal.Main', ...args]);
    assert.equal(expected.status, 0, expected.stderr + (fs.existsSync(diagnostics) ? fs.readFileSync(diagnostics) : ''));
    const expectedDiagnostics = fs.readFileSync(diagnostics), expectedArtifacts = artifacts(output);
    saveEvidence(name, 'jvm', { ...expectedArtifacts, 'diagnostics.json': expectedDiagnostics, 'source.deal': fixture.source });
    const expectedRuntime = completion(output, fixture);
    saveEvidence(name, 'jvm', { 'execution.json': JSON.stringify(expectedRuntime) });
    assert.equal(expectedRuntime.status, 0, expectedRuntime.stderr + expectedRuntime.stdout);
    assert.equal(expectedRuntime.stdout, (fixture.stdout || '') + JSON.stringify({ $ok: true, $value: fixture.value }) + '\n');
    fs.rmSync(output, { recursive: true }); fs.rmSync(diagnostics);
    const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
    assert.equal(actual.status, expected.status, actual.stderr);
    assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics, 'exact raw diagnostics');
    saveEvidence(name, 'native', { ...artifacts(output), 'diagnostics.json': fs.readFileSync(diagnostics) });
    assert.deepEqual(artifacts(output), expectedArtifacts, 'ALL raw output files; no JS/map normalization');
    const actualRuntime = completion(output, fixture);
    saveEvidence(name, 'native', { 'execution.json': JSON.stringify(actualRuntime) });
    assert.deepEqual(actualRuntime, expectedRuntime, 'executed completion, failures and ordered effects');
    const frozen = run('java', ['-cp', oracle(), 'deal.arkts.test.AwaitChainCompletionOracle', entry, output]);
    assert.equal(frozen.status, 0, frozen.stderr);
    saveEvidence(name, 'jvm', { 'ir-and-closures.jsonl': frozen.stdout });
    const expectedRows = frozen.stdout.trim().split('\n').map(line => JSON.parse(line));
    const units = [], build = ModuleLowerer.prototype.buildUnit, emit = JsEmitterSession.prototype.emit;
    let before, emissionInput;
    ModuleLowerer.prototype.buildUnit = function (...args) { const unit = build.apply(this, args); units.push(unit); return unit; };
    JsEmitterSession.prototype.emit = function () { before = ir(units); emissionInput = this.input; return emit.call(this); };
    try {
      const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, output))));
      assert.equal(report.internalError, null); assert.ok(report.modules);
    } finally { ModuleLowerer.prototype.buildUnit = build; JsEmitterSession.prototype.emit = emit; }
    saveEvidence(name, 'native', { 'ir-and-closures.json': JSON.stringify([...ir(units), ...closures(units)], null, 2) });
    assert.deepEqual(ir(units), before, 'emission preserves complete contracts, identities and ownership');
    assert.deepEqual(ir(units), expectedRows.filter(row => row.opId), 'full unnormalized IR including anchor, parent and block');
    assert.deepEqual(closures(units), expectedRows.filter(row => row.mode), 'actual JVM closure order, alias resolution and structural guards');
    if (name === 'private-canonical-direct') {
      for (const [mode, pattern] of [['missing-start', /resolves to no started operation/],
        ['missing-completion-boundary', /names no recorded ASYNC_COMPLETION boundary/]]) {
        const rejected = run('java', ['-cp', oracle(), 'deal.arkts.test.AwaitChainCompletionOracle', entry, output, mode]);
        assert.equal(rejected.status, 0, rejected.stderr); assert.match(rejected.stdout, pattern);
        const modules = new Map([...emissionInput.modules].map(([key, unit]) => [key, { ...unit,
          ops: unit.ops.filter(op => !(mode === 'missing-start' && op.kind.name === 'ASYNC_START')
            && !(mode === 'missing-completion-boundary' && op.kind.name === 'BOUNDARY'
              && op.payload.kind.name === 'ASYNC_COMPLETION')) }]));
        assert.throws(() => new JsEmitterSession({ ...emissionInput, modules }).emit(), pattern,
          'missing publishing/completion ownership remains a producer failure, never invented by the chain index');
      }
    }
    const actualClosures = units.flatMap(unit => {
      const index = ChainOperandCompletion.index(unit);
      return unit.ops.filter(op => op.kind.name === 'AWAIT').map(op => index.operandProducersOf(op));
    });
    if (fixture.nonempty) assert.ok(actualClosures.some(ops => ops.some(op => op.kind.name === 'ASYNC_START')));
    if (fixture.branch) assert.ok(actualClosures.some(ops => ops.some(op => op.kind.name === 'BRANCH')), 'conditional execution is owned, never flattened');
    if (fixture.indirect) assert.ok(units.some(unit => unit.ops.some(op => op.kind.name === 'ASYNC_START'
      && op.payload.source.name === 'DEAL_BODY' && op.payload.callee.constructor.name === 'CallCalleeIndirect')), 'faithful captured async carrier');
    if (fixture.static) assert.ok(units.some(unit => unit.ops.some(op => op.kind.name === 'ASYNC_START'
      && op.payload.callee.constructor.name === 'CallCalleeStatic')), 'static source-body control');
    if (fixture.indirect) {
      const fieldClosure = actualClosures.find(ops => ops.filter(op => op.kind.name === 'FIELD_READ').length === 2);
      assert.ok(fieldClosure, 'both captured-row field reads complete at the consuming await');
      assert.deepEqual(fieldClosure.map(op => op.kind.name),
        ['FIELD_READ', 'BINDING_LOAD', 'BINDING_LOAD', 'FIELD_READ', 'ASYNC_START'], 'faithful catalogue closure, in unit order');
      for (const field of fieldClosure.filter(op => op.kind.name === 'FIELD_READ')) {
        assert.ok(!fieldClosure.some(op => op.result === field.payload.receiver), 'payload-only receiver is not an ordinary operand');
      }
    }
    for (const unit of units) {
      const index = ChainOperandCompletion.index(unit), skip = new Set(); index.registerChainOperandOwners(skip);
      for (const boundary of unit.ops.filter(op => op.kind.name === 'BOUNDARY' && index.structuralOwnersOf().has(op.opId))) {
        assert.ok(!skip.has(boundary.opId), 'payload-owned boundary remains under its owner, never added to operand skip set');
      }
      for (const awaiting of unit.ops.filter(op => op.kind.name === 'AWAIT')) {
        const closure = index.operandProducersOf(awaiting);
        assert.strictEqual(index.operandProducersOf(awaiting), closure, 'cached immutable-unit query');
        assert.ok(!closure.some(op => index.structuralOwnersOf().has(op.opId)), 'no payload-owned boundaries hoisted or suppressed');
        for (const start of closure.filter(op => op.kind.name === 'ASYNC_START')) {
          for (const boundary of start.payload.parameterBoundaryOpIds) assert.ok(!closure.some(op => op.opId === boundary));
        }
      }
      for (const start of unit.ops.filter(op => op.kind.name === 'ASYNC_START' && op.payload.source.name === 'EXTERNAL')) {
        assert.ok(start.result instanceof AsyncTokenAlias, 'external async-entry repair retains alias result');
        assert.equal(start.payload.returnBoundaryOpId, null, 'FUNCTION_RETURN remains entry-owned');
        const link = start.payload.externalAsyncLink;
        assert.ok(link);
        assert.deepEqual(id(start.result.referent), id(link.calleeTokenId));
        const callee = units.find(candidate => candidate.moduleId.path === link.calleeModuleId.path);
        const entryOp = callee.ops.find(op => op.opId.id === link.calleeTokenId.id);
        assert.equal(entryOp.kind.name, 'EXTERNAL_ENTRY');
        const returnCell = callee.ops.find(op => op.opId.id === entryOp.payload.returnBoundaryOpId.id);
        assert.equal(returnCell.payload.kind.name, 'FUNCTION_RETURN', 'async entry owns the unchanged FUNCTION_RETURN');
      }
    }
  });
}
