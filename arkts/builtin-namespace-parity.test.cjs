const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
require('./host-loader.cjs');
const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { NameResolver } = require('./src/checker/name-resolver.ets');
const { TypeChecker } = require('./src/checker/type-checker.ets');
function invoke(command, args) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8', timeout: 120000,
    maxBuffer: 64 * 1024 * 1024 });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function snapshot(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true }).filter(file =>
    fs.statSync(path.join(directory, file)).isFile()).sort().map(file =>
    [file, fs.readFileSync(path.join(directory, file), 'utf8')]));
}
function compare(name, source, succeeds, imports = {}, { clock = null, hostTime = false } = {}) {
  const work = fs.mkdtempSync('/tmp/opencode/deal-builtin-namespace-');
  try {
    for (const [file, text] of Object.entries({ 'main.deal': source, ...imports })) {
      fs.mkdirSync(path.dirname(path.join(work, 'src', file)), { recursive: true });
      fs.writeFileSync(path.join(work, 'src', file), text);
    }
    const manifest = {languageVersion:'1.6',backend:'js',moduleRoots:['src']};
    if (hostTime) {
      fs.writeFileSync(path.join(work, 'time.d.deal'), 'export function nowMillis(): number;');
      manifest.externals = {'std/time':{declaration:'time.d.deal'}};
    }
    fs.writeFileSync(path.join(work, 'deal.json'), JSON.stringify(manifest));
    const output = path.join(work,'out'), diagnostics = path.join(work,'diag.json');
    const executeArtifact = args => {
      if (hostTime) {
        fs.mkdirSync(path.join(output, 'std'), { recursive: true });
        fs.writeFileSync(path.join(output, 'std/time.js'), 'exports.nowMillis = () => 37;');
      }
      return invoke(process.execPath,args);
    };
    const args = ['compile',path.join(work,'src/main.deal'),'--backend','js','--output',output,'--diagnostics-json',diagnostics];
    const expected = invoke('java',['-cp',classes,'deal.Main',...args]);
    assert.equal(expected.status,succeeds ? 0 : 1,name+' frozen: '+expected.stderr);
    const expectedDiagnostics = fs.readFileSync(diagnostics,'utf8'), artifacts = snapshot(output);
    const nodeArgs = [path.join(output,'main.js')];
    if (clock !== null) {
      const preload = path.join(work,'clock.cjs');
      fs.writeFileSync(preload, 'let tick = 0; Date.now = () => 1700000000000 + ++tick;\n');
      nodeArgs.unshift('--require',preload);
    }
    const runtime = succeeds ? executeArtifact(nodeArgs) : null;
    if (runtime) assert.equal(runtime.status,0,name+' runtime: '+runtime.stderr);
    if (clock !== null) assert.equal(runtime.stdout,clock);
    if (hostTime) assert.equal(runtime.stdout,'37\n');
    fs.rmSync(output,{recursive:true,force:true});fs.rmSync(diagnostics);
    const actual = invoke(process.execPath,[path.join(__dirname,'host-run.cjs'),...args]);
    assert.equal(actual.status,expected.status,name+' exit: '+actual.stderr+' '+fs.readFileSync(diagnostics,'utf8'));
    assert.equal(fs.readFileSync(diagnostics,'utf8'),expectedDiagnostics,name+' raw diagnostics');
    assert.deepEqual(snapshot(output),artifacts,name+' JS/map/runtime bytes');
    if (runtime) assert.deepEqual(executeArtifact(nodeArgs),runtime,name+' execution');
  } finally { fs.rmSync(work,{recursive:true,force:true}); }
}
const accepted = {
  math: `export function main():void{console.log(String(Math.floor(-1.5)));console.log(String(Math.ceil(-1.5)));
    console.log(String(Math.sqrt(9)));console.log(String(Math.abs(-3)));console.log(String(Math.min(2,3)));
    console.log(String(Math.max(2,3)));console.log(String(Math.round(-1.5)));console.log(String(Math.pow(2,3)));}`,
  ieee: `function check(n:number,expected:number):void{if(n!==expected){throw {name:'FAIL',message:'number'};}}
    export function main():void{let z=0;let negative=-z;let inf=1/z;let nan=z/z;
    check(1/Math.ceil(-0.2),-inf);check(1/Math.floor(negative),-inf);check(1/Math.sqrt(negative),-inf);
    check(1/Math.abs(negative),inf);check(1/Math.min(z,negative),-inf);check(1/Math.max(negative,z),inf);
    check(1/Math.round(-0.5),-inf);check(Math.round(-1.5),-1);check(Math.round(1.5),2);
    check(Math.round(4503599627370495.5),4503599627370496);check(Math.round(4503599627370496),4503599627370496);
    check(Math.floor(inf),inf);check(Math.ceil(-inf),-inf);check(Math.pow(negative,-3),-inf);
    check(Math.pow(nan,0),1);if(!Number.isNaN(Math.sqrt(-1))||!Number.isNaN(Math.min(nan,1))
    ||!Number.isNaN(Math.max(1,nan))||!Number.isNaN(Math.round(nan))||!Number.isNaN(Math.pow(-1,inf))){throw {name:'FAIL',message:'NaN'};}
    console.log('ieee');}`,
  arrays: `class C{value:number;}function f():void{}
    export function main():void{let xs=[1];let view:readonly unknown[]=xs;let u:unknown=xs;
    if(!Array.isArray(xs)||!Array.isArray(view)||!Array.isArray(u)||!Array.isArray([])
    ||Array.isArray(null)||Array.isArray(undefined)||Array.isArray(3)||Array.isArray('x')||Array.isArray(true)
    ||Array.isArray({key:1})||Array.isArray(f)){throw {name:'FAIL',message:'array'};}
    let c:C={value:1};if(Array.isArray(c)){throw {name:'FAIL',message:'class'};}console.log('arrays');}`,
  evaluation: `export function main():void{let count=0;let next=():number=>{count++;return count;};
    console.log(String(Math.min(next(),next())));console.log(String(count));
    console.log(String(Math.pow(next(),next())));console.log(String(count));}`,
  'parenthesized-direct-call': 'export function main():void{console.log(String((Math.abs)(-1)));}',
};
test('namespace checker selection IDs and exact call coordinates match frozen facts',()=>{
  const work=fs.mkdtempSync('/tmp/opencode/deal-namespace-selections-');
  try {
    const output=path.join(work,'classes'),empty=path.join(work,'empty');fs.mkdirSync(output);fs.mkdirSync(empty);
    const compiled=invoke('javac',['-proc:none','-implicit:none','-sourcepath',empty,'-cp',classes,'-d',output,
      path.join(__dirname,'test-tools/CheckedSelectionsOracle.java')]);
    assert.equal(compiled.status,0,compiled.stderr);
    const source=accepted.math+` function check(value:unknown):void{Array.isArray(value);}
      class Box{abs:(x:number)=>number;}function ordinary(box:Box):void{box.abs(1);}`;
    const expected=invoke('java',['-cp',output+path.delimiter+classes,'deal.arkts.test.CheckedSelectionsOracle','main.deal',source]);
    assert.equal(expected.status,0,expected.stderr);
    const lexed=new Lexer(source,'main.deal',false,true).tokenize();
    const parsed=new Parser(lexed.tokens,'main.deal',lexed.directiveEvents,true).parse();
    assert.deepEqual(lexed.diagnostics,[]);assert.deepEqual(parsed.diagnostics,[]);
    const resolver=new NameResolver('main.deal',null,null,null),table=resolver.resolve(parsed.program);
    const checked=TypeChecker.check('main.deal',table,resolver,parsed.program);assert.deepEqual(checked.diagnostics,[]);
    const actual=[...checked.selections.intrinsics].map(([node,op])=>
      `intrinsics|CallExpr@main.deal:${node.span.startScalarOffset}:${node.span.endScalarOffset}|${op.id}`).sort();
    assert.deepEqual(actual,expected.stdout.split('\n').filter(line=>line.startsWith('intrinsics|')));
    for(const id of ['Math.floor','Math.ceil','Math.sqrt','Math.abs','Math.min','Math.max','Math.round','Math.pow','Array.isArray']) {
      assert.equal([...checked.selections.intrinsics.values()].filter(op=>op.id===id).length,1,id);
    }
  }finally{fs.rmSync(work,{recursive:true,force:true});}
});
test('namespace STDLIB_CALL payloads reject malformed catalog signatures before emission',()=>{
  const { JsEmitterSession }=require('./src/backend/js-emitter.ets');
  const { StdlibFunctionId }=require('./src/semantic/ir/selectors.ets');
  const { DescNumber, DescBoolean, DescString }=require('./src/semantic/ir/runtime-descriptor.ets');
  const { BoundaryKind }=require('./src/semantic/ir/ir-enums.ets');
  const { ValueId, OpId }=require('./src/semantic/ir/ids.ets');
  const arg=new ValueId(1),id=new OpId(1);
  const boundary={kind:{name:'BOUNDARY'},opId:new OpId(2),origin:{parentOpId:id},
    payload:{kind:BoundaryKind.STDLIB_PARAMETER,input:arg,descriptor:DescNumber.INSTANCE}};
  const session=Object.create(JsEmitterSession.prototype);session.opsById=new Map([[boundary.opId,boundary]]);
  const op={opId:id,resultType:DescNumber.INSTANCE,payload:{function:StdlibFunctionId.MATH_ABS_NUMBER,args:[arg]}};
  assert.throws(()=>session.emitStdlibCall({...op,resultType:DescBoolean.INSTANCE}),/closed catalog signature/);
  assert.throws(()=>session.emitStdlibCall({...op,payload:{...op.payload,args:[]}}),/closed catalog signature/);
  boundary.payload.input=new ValueId(3);
  assert.throws(()=>session.emitStdlibCall(op),/parameter cell disagrees/);
  boundary.payload.input=arg;boundary.payload.descriptor=DescString.INSTANCE;
  assert.throws(()=>session.emitStdlibCall(op),/parameter cell disagrees/);
});
test('namespace algorithms lower to canonical selectors and ordinary checked boundaries without exports',()=>{
  const { ModuleLowerer }=require('./src/semantic/module-lowerer.ets');
  const { compileProjectJson }=require('./src/project/compile.ets');
  const { projectInput }=require('./host-run.cjs');
  const { BoundaryKind }=require('./src/semantic/ir/ir-enums.ets');
  const work=fs.mkdtempSync('/tmp/opencode/deal-namespace-ir-'),original=ModuleLowerer.prototype.buildUnit;
  try{
    const entry=path.join(work,'src/main.deal');fs.mkdirSync(path.dirname(entry));
    fs.writeFileSync(entry,accepted.math.replace('export function main():void{',
      'export function main():void{Array.isArray([1]);Date.now();'));
    fs.writeFileSync(path.join(work,'deal.json'),JSON.stringify({languageVersion:'1.6',backend:'js',moduleRoots:['src']}));
    const units=[];ModuleLowerer.prototype.buildUnit=function(...args){const unit=original.apply(this,args);units.push(unit);return unit;};
    const report=JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry,path.join(work,'out')))));
    assert.equal(report.internalError,null);assert.ok(report.modules);
    const ops=units.flatMap(unit=>unit.ops);
    assert.equal(ops.filter(op=>['MODULE_IMPORT','EXPORT_READ'].includes(op.kind.name)).length,0);
    const calls=ops.filter(op=>op.kind.name==='STDLIB_CALL'&&
      (op.payload.function.name.startsWith('MATH_')||
       ['ARRAY_IS_ARRAY','TIME_NOW_MILLIS'].includes(op.payload.function.name)));
    assert.deepEqual(calls.map(op=>op.payload.function.name).sort(),
      ['MATH_FLOOR','MATH_CEIL','MATH_SQRT','MATH_ABS_NUMBER','MATH_MIN','MATH_MAX','MATH_POW','MATH_ROUND',
       'ARRAY_IS_ARRAY','TIME_NOW_MILLIS'].sort());
    assert.deepEqual(calls.find(op=>op.payload.function.name==='TIME_NOW_MILLIS').payload.args,[]);
    for(const call of calls){
      assert.equal(call.payload.effectCapability.name,'STDLIB_SEMANTICS');
      const cells=ops.filter(op=>op.kind.name==='BOUNDARY'&&op.origin.parentOpId===call.opId);
      assert.equal(cells.filter(op=>op.payload.kind===BoundaryKind.STDLIB_PARAMETER).length,call.payload.args.length);
      assert.equal(cells.filter(op=>op.payload.kind===BoundaryKind.STDLIB_RETURN).length,1);
    }
  }finally{ModuleLowerer.prototype.buildUnit=original;fs.rmSync(work,{recursive:true,force:true});}
});
for(const [name,source] of Object.entries(accepted)) test(name+' frozen full chain',()=>compare(name,source,true));
test('Date.now frozen full chain reads the clock separately at each call',()=>compare('Date.now',
  `export function main():void{let a=Date.now(); let b=(Date.now)();
  console.log(String(a)); console.log(String(b));}`,true,{}, {clock:'1700000000001\n1700000000002\n'}));
test('declared std/time uses its host binding, not Date.now',()=>compare('std/time host',
  'import * as time from "std/time";export function main():void{console.log(String(time.nowMillis()));}',
  true,{}, {hostTime:true}));
test('Date.now rejects arguments',()=>compare('Date.now arity',
  'export function main():void{Date.now(1);}',false));
test('Date.now cannot be extracted',()=>compare('Date.now extraction',
  'export function main():void{let f=Date.now;}',false));
test('compile-js retains its existing module-backed std/time binding',()=>{
  const { compileProjectSource }=require('./src/project/compile.ets');
  const result=compileProjectSource(
    'import * as time from "std/time";export function main():null{let t=time.nowMillis();return null;}',
    'src/main.deal','out');
  assert.equal(result.exitCode,0,result.message);
  assert.deepEqual(result.diagnostics,[]);
  const source=result.emission.modules[0].source;
  assert.match(source,/\$require\("\.\/std\/time"\)/);
  assert.match(source,/\["nowMillis"\]\.\$f\(/);
  assert.doesNotMatch(source,/Date\.now\(/);
});
for(const [member,arity] of Object.entries({floor:1,ceil:1,sqrt:1,abs:1,min:2,max:2,round:1,pow:2,isArray:1})) {
  const owner=member==='isArray'?'Array':'Math';
  for(const count of [arity-1,arity+1]) test(owner+'.'+member+' arity '+count,()=>compare(member,
    `export function main():void{${owner}.${member}(${Array(count).fill('1').join(',')});}`,false));
  if(owner==='Math') test(member+' rejects string',()=>compare(member,
    `export function main():void{Math.${member}(${['"1"',...Array(arity-1).fill('1')].join(',')});}`,false));
  test(owner+'.'+member+' extraction',()=>compare(member,
    `export function main():void{let f=${owner}.${member};}`,false));
}
const rejected = {
  'no-array-refinement': 'function f(value:unknown):void{if(Array.isArray(value)){let n=value.length;}}',
  'no-array-element-context': 'function f():void{Array.isArray([(x):number=>x]);}',
  'no-math-extraction-context': 'function f():void{let fn:(n:number)=>number=Math.abs;}',
  'no-indirect-namespace': 'function f():void{let m=Math;m.abs(1);}',
  'no-parenthesized-extraction': 'function f():void{let f=(Math.abs);}',
  'unknown-math': 'function f(value:unknown):void{Math.abs(value);}',
  'unknown-member': 'function f():void{Math.sin(1);}',
  'reserved-local': 'function f():void{let Math=1;Math.abs(2);}',
  'reserved-parameter': 'function f(Array:unknown):void{Array.isArray([]);}',
  'reserved-import': 'import * as Math from "./ops";function f():void{Math.abs(2);}',
};
for(const [name,source] of Object.entries(rejected)) test(name+' frozen rejection',()=>compare(name,
  source+' export function main():void{}',false,{'ops.deal':'export function abs(n:number):number{return n;}'}));
test('same-spelled methods and imported functions retain ordinary identity/providers',()=>compare('ordinary',
  `import * as ops from './ops';class Box{abs:(x:number)=>number;isArray:(x:number)=>number;}
  export function main():void{let box:Box={abs:(x:number):number=>x+1,isArray:(x:number):number=>x+2};
  console.log(String(box.abs(1)));console.log(String(box.isArray(1)));console.log(String(ops.abs(1)));}`,
  true,{'ops.deal':'export function abs(n:number):number{return n+3;}'}));
