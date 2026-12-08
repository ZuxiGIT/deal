const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const { frozenJvmClasses, compileAdapters } = require('./test-tools/frozen-jvm.cjs');
const classes = frozenJvmClasses();
const adapters = compileAdapters(classes);
const { runCommand } = require('./src/main.ets');
const { RuntimeDescriptor } = require('./src/semantic/ir/runtime-descriptor.ets');
const { ClassFieldLayout } = require('./src/semantic/ir/execution-binding.ets');
const { ConstructionProvider } = require('./src/semantic/ir/selectors.ets');
const { ContractSnapshotCanonicalizer } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
const { FieldInterface } = require('./src/semantic/ir/module-tail.ets');
const root = path.resolve(__dirname, '..');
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
const accepted = {
  'contextual-name': 'class readonly {} function f(a:readonly[]):void{} function g(a:readonly):readonly{return a;} export function main():void{}',
  'view-storage': `export function main():void {
    let source=[1,2];let view:readonly unknown[]=source;
    source.push(3);let dynamic:unknown=view;let recovered=dynamic as number[];
    recovered.push(4);let checked=dynamic as readonly unknown[];
    let failed=false;try{let wrong=dynamic as unknown[];}catch(e){failed=true;}
    if(view!==checked || !failed){throw {name:'FAIL',message:'identity/invariance'};}console.log(String(view.length));
  }`,
  'shallow-fields': `class C {readonly items:number[];values:readonly number[];readonly optional?:number;}
    export function main():void {let inner=[1];let outer:readonly number[][]=[inner];
      outer[0].push(2);let c:C={items:inner,values:inner};c.items.push(3);c.values=[4];
      console.log(String(outer[0].length));console.log(String(c.values[0]));}`, 
  'nested-function-fields': `class C {values:readonly number[];optional?:readonly number[];
      nullable:readonly number[]|null;nested:readonly (readonly number[])[];callbacks:(()=>readonly number[])[];}
    export function main():void{let storage=[1];let c:C={values:storage,nullable:null,nested:[storage],
      callbacks:[():readonly number[]=>storage]};storage.push(2);c.optional=storage;c.nullable=storage;
      let optional=c.optional;let nullable=c.nullable;if(optional===undefined || nullable===null){throw {name:'FAIL',message:'present'};}
      console.log(String((optional as readonly number[])[1]));console.log(String((nullable as readonly number[])[1]));
      console.log(String(c.callbacks[0]()[1]));
      delete c.optional;}`,
  'nullish-elements': `export function main():void{let source:(number|null|undefined)[]=[1,null,undefined];
      let view:readonly unknown[]=source;let dynamic:unknown=source;let checked=dynamic as readonly unknown[];
      if(view[1]!==null || checked[2]!==undefined){throw {name:'FAIL',message:'nullish'};}
      let absent:undefined[]=[undefined];let union:readonly (null|undefined)[]=absent;
      let opaque:unknown=absent;let unionChecked=opaque as readonly (null|undefined)[];
      if(union[0]!==undefined || unionChecked[0]!==undefined){throw {name:'FAIL',message:'union'};}
      console.log(String(view.length));}`,
  'nullish-refinement': `function f(a:number[]):void {let v:readonly unknown[]|null=null;v=a;
    let n=v.length;v=null;let nil:null=v;}
    export function main():void{f([1]);}`,
  'conditional-view': `function choose(a:number[],b:readonly number[],yes:boolean):readonly unknown[]{return yes?a:b;}
    export function main():void{let a=[1];let b:readonly number[]=[2];let v=choose(a,b,true);a.push(3);
      console.log(String(v.length));}`,
  'literal-assignment': `class C {v:readonly number[];nested:readonly (readonly number[])[];}
    function give():readonly number[]{return [];}
    function accept(a:readonly number[]):number{return a.length;}
    export function main():void{let c:C={v:[],nested:[[1],[]]};let xs:readonly number[]=[];
      let assigned=(xs=[4]);let fieldAssigned=(c.v=[5]);
      let original=[7];let result=(xs=original);result.push(8);
      console.log(String(assigned[0]));console.log(String(fieldAssigned[0]));console.log(String(xs.length));
      console.log(String(give().length+accept([3])));}`,
  'json-fields': `class C {readonly items:number[];view:readonly number[];nested:readonly (readonly number[])[];}
    export function main():void{let c:C=JSON.parse('{"items":[1],"view":[2],"nested":[[3]]}');
      c.items.push(4);let json:readonly number[]=JSON.parse('[5,6]');
      console.log(String(c.items.length));console.log(String(c.nested[0][0]));console.log(String(json[1]));}`,
};
const rejected = {
  'index-write': 'function f(a:readonly number[]):void{a[0]=1;}',
  'index-delete': 'function f(a:readonly number[]):void{delete a[0];}',
  'outer-write': 'function f(a:readonly number[][]):void{a[0]=[1];}',
  'nested-readonly': 'function f(a:readonly (readonly number[])[]):void{a[0].push(1);}',
  'parameter-authority': 'function f(v:readonly unknown[],a:number[]):void{v=a;v[0]=1;}',
  'field-update': 'class C{readonly item:number;}function f(c:C):void{c.item++;}',
  'push': 'function f(a:readonly number[]):void{a.push(1);}',
  'pop': 'function f(a:readonly number[]):void{a.pop();}',
  'splice': 'function f(a:readonly number[]):void{a.splice(0,1);}',
  'update': 'function f(a:readonly number[]):void{a[0]++;}',
  'read-modify-write': 'function f(a:readonly number[]):void{a[0]=a[0]+1;}',
  'field-write': 'class C{readonly item:number;}function f(c:C):void{c.item=1;}',
  'field-delete': 'class C{readonly item?:number;}function f(c:C):void{delete c.item;}',
  'mutable-invariance': 'function f(a:number[]):void{let v:unknown[]=a;}',
  'readonly-to-mutable': 'function f(a:readonly number[]):void{let v:number[]=a;}',
  'function-element-adapter': 'function f(a:(()=>number)[]):void{let v:readonly ((x:number)=>number)[]=a;}',
  'nullish-source': 'function f(a:number[]|null):void{let v:readonly number[]=a;}',
  'undefined-source': 'function f(a:number[]|undefined):void{let v:readonly number[]|null=a;}',
  'declared-authority': 'function f(a:number[]):void{let v:readonly unknown[]=a;v.push(1);}',
  'reassigned-authority': 'function f(a:number[]):void{let v:readonly unknown[]|null=null;v=a;v[0]=1;}',
  'literal-authority': 'function f():void{let v:readonly number[]=[];(v=[1]).push(2);}',
  'field-literal-authority': 'class C{v:readonly number[];}function f(c:C):void{(c.v=[]).push(2);}',
  'readonly-needs-array': 'function f(a:readonly number):void{}',
};
function compare(name, sources, succeeds, externals = {}, runtimeFiles = {}) {
  const work = fs.mkdtempSync('/tmp/opencode/deal-readonly-parity-');
  try {
    for (const [file, source] of Object.entries(sources)) {
      fs.mkdirSync(path.dirname(path.join(work, file)), { recursive: true });
      fs.writeFileSync(path.join(work, file), source);
    }
    fs.writeFileSync(path.join(work, 'deal.json'), JSON.stringify({languageVersion:'1.6',backend:'js',moduleRoots:['src'],externals}));
    const output = path.join(work,'out'), diagnostics = path.join(work,'diag.json');
    const args = ['compile',path.join(work,'src/main.deal'),'--backend','js','--output',output,'--diagnostics-json',diagnostics];
    const jvm = invoke('java',['-cp',classes,'deal.Main',...args]);
    assert.equal(jvm.status, succeeds ? 0 : 1, name+' frozen JVM: '+jvm.stderr);
    const expectedDiagnostics = fs.readFileSync(diagnostics,'utf8'), expected = snapshot(output);
    const installRuntimeFiles = () => {
      for (const [file, source] of Object.entries(runtimeFiles)) {
        fs.mkdirSync(path.dirname(path.join(output, file)), {recursive:true});
        fs.writeFileSync(path.join(output, file), source);
      }
    };
    if (succeeds) installRuntimeFiles();
    const runtime = succeeds ? invoke(process.execPath,[path.join(output,'main.js')]) : null;
    if (runtime) assert.equal(runtime.status,0,name+' JVM runtime: '+runtime.stderr);
    fs.rmSync(output,{recursive:true,force:true});fs.rmSync(diagnostics);
    const actual = invoke(process.execPath,[path.join(__dirname,'host-run.cjs'),...args]);
    assert.equal(actual.status,jvm.status,name+' exit: '+actual.stderr+' '+fs.readFileSync(diagnostics,'utf8'));
    assert.equal(fs.readFileSync(diagnostics,'utf8'),expectedDiagnostics,name+' diagnostics bytes');
    assert.deepEqual(snapshot(output),expected,name+' artifact/map/runtime bytes');
    if (runtime) {
      installRuntimeFiles();
      assert.deepEqual(invoke(process.execPath,[path.join(output,'main.js')]),runtime,name+' runtime');
    }
  } finally { fs.rmSync(work,{recursive:true,force:true}); }
}
for (const [name,source] of Object.entries(accepted)) test(name+' complete frozen JVM chain',()=>compare(name,{'src/main.deal':source},true));
for (const [name,source] of Object.entries(rejected)) test(name+' exact frozen JVM rejection',()=>compare(name,{'src/main.deal':source+' export function main():void{}'},false));
test('nullable binding declaration absence returns no fabricated range', () => {
  const {TypeChecker} = require('./src/checker/type-checker.ets');
  assert.equal(TypeChecker.prototype.bindingDeclarationRange.call({}, null), null);
});
test('nullable binding absence retains raw frozen lookup and mutation diagnostics', () => compare('missing-binding', {
  'src/main.deal': 'function f():void{missing.push(1);missing[0]=1;}export function main():void{}',
}, false));
test('nullable binding valid selection retains raw readonly declaration provenance', () => compare('selected-binding', {
  'src/main.deal': `function f(input:readonly number[]):void {
    let selected:readonly number[]=input;selected.push(1);selected[0]=1;
    {let selected:readonly string[]=[];selected.push("x");selected[0]="y";}
  }export function main():void{}`,
}, false));
test('imported readonly fields retain providers and JSON descriptors',()=>compare('imports',{
  'src/main.deal': `import * as m from './model';export function main():void{let storage=[1];let c:m.C={values:storage};storage.push(2);console.log(String(m.size(c)));let json:m.C=JSON.parse('{"values":[3]}');console.log(String(json.values[0]));}`,
  'src/model.deal': 'export class C{readonly values:readonly number[];}export function size(c:C):number{return c.values.length;}',
},true));
test('host readonly views and field authority preserve mutable host identity',()=>compare('host',{
  'src/main.deal': `import * as host from 'host/probe';class Box{readonly item:number;readonly optional?:number;readonly items:number[];}
    export function main():void{let box:Box={item:1,items:[1]};let source=[1,2];
      host.exercise(source,source,[source],box);console.log(String(source[0]));console.log(String(box.item));
      console.log(String(box.items[0]));}`,
  'host/probe.d.deal': 'export function exercise(view:readonly unknown[],write:number[],nested:readonly (readonly number[])[],box:unknown):void;',
},true,{'host/probe':{declaration:'host/probe.d.deal'}},{
  'host/probe.js': `exports.exercise=(view,write,nested,box)=>{if(view!==write || nested[0]!==view)throw Error('identity');
    view[0]=3;view.push(9);view.length=2;write[0]=7;box.item=8;box.optional=4;delete box.optional;box.items=write;};`,
}));
test('host declaration reconstruction retains readonly field authority',()=>compare('host-reject',{
  'src/main.deal': "import * as host from 'host/probe';function f(c:host.C):void{c.values=[1];}export function main():void{}",
  'host/probe.d.deal': 'export class C{readonly values:readonly number[];}',
},false,{'host/probe':{declaration:'host/probe.d.deal'}}));
test('readonly parser dumps include both independent qualifiers without changing JVM tooling',()=>{
  const source='class C{readonly values:readonly (readonly number[])[];items:readonly number[][];}';
  const expected=invoke('java',['-cp',adapters,'deal.arkts.test.ParserDumpMain','readonly.deal',source]);
  assert.equal(expected.status,0,expected.stderr);
  const actual=runCommand(['parse','readonly.deal',source]);
  assert.equal(actual.replaceAll(' readonly=true',''),expected.stdout.replace(/\n$/,''));
  assert.equal((actual.match(/readonly=true/g)||[]).length,4);
});
test('layout transport keeps field authority separate from nested readonly array descriptors',()=>{
  const descriptor=RuntimeDescriptor.parseCanonicalText('?!readonly[()->readonly[number]]');
  for(const readonly of [false,true]){
    const field=new ClassFieldLayout('values',descriptor,false,ConstructionProvider.LOCAL,readonly);
    assert.deepEqual(JSON.parse(CanonicalJson.serializeText(ContractSnapshotCanonicalizer.fieldLayoutJson(field))),{
      constructionProvider:'LOCAL',descriptor:'?!readonly[()->readonly[number]]',name:'values',readonly,required:false,
    });
    const exported=new FieldInterface('values','readonly number[]',true,false,readonly);
    assert.equal(JSON.parse(CanonicalJson.serializeText(exported.toCanonicalJson())).readonly,readonly);
  }
  assert.equal(new ClassFieldLayout('values',descriptor,true,ConstructionProvider.LOCAL).readonly,false);
});
test('canonical readonly descriptors roundtrip and admit storage without function adapters',()=>{
  const accepted=[['[string]','readonly[unknown]'],['[number]','readonly[?number]'],['[?!number]','readonly[unknown]'],['[undefined]','readonly[null|undefined]'],['[[number]]','readonly[readonly[unknown]]'],['?readonly[number]','?readonly[unknown]']];
  const rejected=[['[string]','[unknown]'],['readonly[number]','[number]'],['?[number]','readonly[number]'],['![number]','?readonly[number]'],['[()->number]','readonly[(number)->number]']];
  for(const [pairs,expected] of [[accepted,true],[rejected,false]])for(const [a,b] of pairs){
    const actual=RuntimeDescriptor.parseCanonicalText(a),target=RuntimeDescriptor.parseCanonicalText(b);
    assert.equal(actual.canonicalSpecText(),a);assert.equal(target.canonicalSpecText(),b);
    assert.equal(RuntimeDescriptor.assignable(actual,target),expected,a+' -> '+b);
  }
});
