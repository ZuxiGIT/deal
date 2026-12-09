const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const {spawnSync} = require('node:child_process');
require('./host-loader.cjs');
const {ModuleLowerer} = require('./src/semantic/module-lowerer.ets');
const {compileProjectJson} = require('./src/project/compile.ets');
const {projectInput} = require('./host-run.cjs');
const {ContractSnapshotCanonicalizer: canonical} = require('./src/semantic/ir/contract-canonicalizer.ets');
const {CanonicalJson} = require('./src/semantic/ir/canonical-json.ets');
const {validateArrayJoinContracts} = require('./src/semantic/ir/semantic-op.ets');
const {DescArray, DescNumber, DescString} = require('./src/semantic/ir/runtime-descriptor.ets');
const {FailurePolicyId} = require('./src/semantic/ir/ir-enums.ets');
const root = path.resolve(__dirname, '..');
const classes = process.env.DEAL_SYNTAX_JVM_CLASSES;
assert.ok(classes, 'Set DEAL_SYNTAX_JVM_CLASSES to fresh current production JVM classes');
const adapter = fs.mkdtempSync('/tmp/opencode/deal-removal-oracle-');
process.once('exit', () => fs.rmSync(adapter, {recursive:true, force:true}));
fs.mkdirSync(path.join(adapter,'empty'));
function invoke(command,args) {
  const r = spawnSync(command,args,{cwd:root,encoding:'utf8',timeout:120000,maxBuffer:64*1024*1024,
    env:{...process.env,DEAL_DIAGNOSTICS_JSON:'1'}});
  if(r.error) throw r.error;
  return {status:r.status,stdout:r.stdout,stderr:r.stderr};
}
const built = invoke('javac',['--release','21','-proc:none','-implicit:none','-sourcepath',path.join(adapter,'empty'),
  '-cp',classes,'-d',adapter,path.join(__dirname,'test-tools/AsyncEntryIrOracle.java')]);
assert.equal(built.status,0,built.stderr);
function snapshot(dir) {
  if(!fs.existsSync(dir)) return {};
  return Object.fromEntries(fs.readdirSync(dir,{recursive:true}).sort().filter(f=>fs.statSync(path.join(dir,f)).isFile())
    .map(f=>[f,fs.readFileSync(path.join(dir,f))]));
}
function hostIr(entry,output) {
  const units=[]; const original=ModuleLowerer.prototype.buildUnit;
  ModuleLowerer.prototype.buildUnit=function(...args){const u=original.apply(this,args);units.push(u);return u;};
  try {
    const report=JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry,output))));
    assert.equal(report.internalError,null); assert.ok(report.modules);
  } finally {ModuleLowerer.prototype.buildUnit=original;}
  const id=value=>value===null?null:JSON.parse(CanonicalJson.serializeText(canonical.semanticIdJson(value)));
  const rows=units.flatMap(unit=>unit.ops.map(op=>{
    const block=unit.bodyTable.opBlocks.get(op.opId)||null; const span=op.origin.span;
    return {module:unit.moduleId.path,opId:id(op.opId),result:id(op.result),operands:op.operands.map(id),
      contract:CanonicalJson.serializeText(canonical.toJson(op.contract)),parent:id(op.origin.parentOpId),block:id(block),
      blockIndex:block===null?null:unit.bodyTable.blockOps.get(block).indexOf(op.opId),sourceId:op.origin.sourceId,
      span:[span.startLine,span.startColumn,span.endLine,span.endColumn,span.startScalarOffset,span.endScalarOffset]};
  }));
  return {units,rows};
}
function parity(t,name,source,expected,{host=false,ir=false}={}) {
  const dir=fs.mkdtempSync('/tmp/opencode/deal-array-removal-');
  const retain=process.env.DEAL_ARRAY_REMOVAL_EVIDENCE;
  const evidence=retain&&path.join(retain,name);
  if(evidence) fs.mkdirSync(evidence,{recursive:true});
  t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));
  const entry=path.join(dir,'src/main.deal'), output=path.join(dir,'out'),diag=path.join(dir,'diag.json');
  fs.mkdirSync(path.dirname(entry));fs.writeFileSync(entry,source);
  const files=path.join(root,'test/conformance/host-fixtures');
  if(host)fs.copyFileSync(path.join(files,'array_pop.d.deal'),path.join(dir,'src/probe.d.deal'));
  fs.writeFileSync(path.join(dir,'deal.json'),JSON.stringify({languageVersion:'1.6',backend:'js',moduleRoots:['src'],
    externals:host?{'host/probe':{declaration:'src/probe.d.deal'}}:{}}));
  if(evidence)fs.cpSync(path.join(dir,'src'),path.join(evidence,'src'),{recursive:true});
  if(evidence)fs.copyFileSync(path.join(dir,'deal.json'),path.join(evidence,'deal.json'));
  const args=['compile',entry,'--backend','js','--output',output,'--diagnostics-json',diag];
  const results=[];
  for(const [lane,command,commandArgs] of [['jvm','java',['-cp',classes,'deal.Main']],['arkts',process.execPath,[path.join(__dirname,'host-run.cjs')]]]){
    const compile=invoke(command,[...commandArgs,...args]);
    const diagnostics=fs.readFileSync(diag); const artifacts=snapshot(output);
    if(evidence){const d=path.join(evidence,lane);fs.mkdirSync(d,{recursive:true});fs.writeFileSync(path.join(d,'compile.json'),JSON.stringify({command,args:[...commandArgs,...args],...compile}));fs.writeFileSync(path.join(d,'diag.json'),diagnostics);if(fs.existsSync(output))fs.cpSync(output,path.join(d,'out'),{recursive:true});}
    if(compile.status===0&&host){fs.mkdirSync(path.join(output,'host'));fs.copyFileSync(path.join(files,'array_pop.js'),path.join(output,'host/probe.js'));}
    const run=compile.status===0?invoke(process.execPath,[path.join(output,'main.js')]):null;
    if(evidence)fs.writeFileSync(path.join(evidence,lane,'run.json'),JSON.stringify(run));
    results.push({status:compile.status,diagnostics,artifacts,run});
    fs.rmSync(output,{recursive:true,force:true});fs.rmSync(diag,{force:true});
  }
  assert.equal(results[0].status,expected===null?1:0,results[0].diagnostics.toString());
  if(expected!==null)assert.deepEqual(results[0].run,{status:0,stdout:expected,stderr:''});
  assert.deepEqual(results[1],results[0],'exact compilation report, all published artifacts and execution');
  if(ir){
    const jvm=invoke('java',['-cp',adapter+path.delimiter+classes,'deal.arkts.test.AsyncEntryIrOracle',entry,output]);
    assert.equal(jvm.status,0,jvm.stderr);
    const actual=hostIr(entry,output);
    if(evidence){fs.writeFileSync(path.join(evidence,'jvm-ir.jsonl'),jvm.stdout);fs.writeFileSync(path.join(evidence,'arkts-ir.jsonl'),actual.rows.map(row=>JSON.stringify(row)).join('\n')+'\n');}
    assert.deepEqual(actual.rows,jvm.stdout.trim().split('\n').map(JSON.parse));
    return actual.units;
  }
}

test('pop and deletion-only splice exact IR, empty pop and mutable results',t=>{
  const units=parity(t,'direct',`export function main(): void {
    let xs: number[] = [3, 5]; let a: number | undefined = xs.pop();
    let removed: number[] = xs.splice(0, 1); removed.push(7);
    console.log(String(a ?? -1)); console.log(String(removed.length));
    console.log(String(xs.pop() ?? -1));
  }`,'5\n2\n-1\n',{ir:true});
  for(const unit of units){
    const ops=unit.ops; assert.equal(validateArrayJoinContracts(ops,'main','canonicalArkTSv16','deal.semantic-ir/2'),null);
    for(const op of ops.filter(op=>['ARRAY_POP','ARRAY_SPLICE'].includes(op.kind.name))){
      const receiver=ops.slice(0,ops.indexOf(op)).findLast(candidate=>candidate.result?.id===op.payload.arrayValue.id);
      const corruptions=[[op,'resultType',DescString.INSTANCE],[op,'failurePolicy',FailurePolicyId.NO_DEAL_FAILURE],
        [op,'operands',[]],[receiver,'resultType',new DescArray(DescNumber.INSTANCE,true)]];
      for(const [object,key,value] of corruptions){const saved=object[key];object[key]=value;try{
        assert.equal(validateArrayJoinContracts(ops,'main','canonicalArkTSv16','deal.semantic-ir/2').code,'E6005');
      }finally{object[key]=saved;}}
    }
  }
});
test('splice keeps the evaluated receiver and uses length after both bounds execute', t => {
  parity(t, 'evaluation-order', `function receiver(source: number[]): number[] {
    console.log("receiver"); return source;
  }
  function bound(source: number[], label: string, value: number): number {
    console.log(label); source.push(value); return -1;
  }
  function count(source: number[]): number { bound(source, "count", 9); return 1; }
  export function main(): void {
    let source = [4]; let alias = source;
    let removed = receiver(source).splice(bound(alias, "start", 6), count(alias));
    console.log(String(removed[0])); console.log(String(alias.length));
    console.log(String(receiver(source).pop() ?? -1)); console.log(String(alias.length));
  }`, 'receiver\nstart\ncount\n9\n2\nreceiver\n6\n1\n');
});
test('same-spelled class fields remain ordinary first-class callables', t => {
  parity(t, 'class-fields', `class Box { pop: () => number; splice: (at: number) => number; }
  export function main(): void {
    let box: Box = {pop: (): number => 8, splice: (at: number): number => at + 1};
    let extracted = box.pop; console.log(String(extracted()));
    console.log(String(box.splice(6)));
  }`, '8\n7\n');
});
for(const method of ['pop','splice']) test(`canonical ${method} live mutation, rollback, alias, nominal and argument-order corpus`, t=>{
  parity(t,method+'-corpus',fs.readFileSync(path.join(root,`test/conformance/backend-runtime/arrays/${method}-live-retry.deal`),'utf8'),'',{host:true});
});
for(const [name,body,readonly] of [
  ['pop-extra','xs.pop(1);',false],['splice-none','xs.splice();',false],['splice-one','xs.splice(1);',false],
  ['splice-insert','xs.splice(0,1,7);',false],['splice-start-type','xs.splice("x",1);',false],
  ['splice-count-type','xs.splice(0,undefined);',false],['pop-direct','let f = xs.pop;',false],
  ['splice-direct','let f = xs.splice;',false],['pop-readonly','xs.pop();',true],['splice-readonly','xs.splice(0,1);',true],
  ['pop-result','let n: number = xs.pop();',false],['splice-result','let n: string[] = xs.splice(0,1);',false],
])test(name,t=>parity(t,name,`function f(xs: ${readonly?'readonly ':''}number[]): void { ${body} } export function main(): void {}`,null));
