const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');

const root = path.resolve(__dirname, '..');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const classes = frozenJvmClasses();
const fixtures = {
  'falsy-and-nullish': ['function n(x:number|null|undefined):number{return x??9;}\n'
    + 'function b(x:boolean|null):boolean{return x??true;}\n'
    + 'function s(x:string|undefined):string{return x??"fallback";}\n'
    + 'export function main():void{console.log(String(n(0)));console.log(String(n(null)));'
    + 'console.log(String(n(undefined)));if(b(false)){throw {name:"FAIL",message:"false"};}'
    + 'console.log("["+s("")+"]");console.log(s(undefined));}', '0\n9\n9\n[]\nfallback\n'],
  'once-lazy': ['export function main():void{let calls=0;let effects="";'
    + 'let left=():number|null=>{calls=calls+1;effects=effects+"l";return 0;};'
    + 'let right=():number=>{effects=effects+"r";return 9;};'
    + 'let a=left()??right();let nil=():null=>{effects=effects+"n";return null;};'
    + 'let b=nil()??right();console.log(String(a));console.log(String(b));'
    + 'console.log(String(calls));console.log(effects);}', '0\n9\n1\nlnr\n'],
  'literal-context': ['class Item{value:number;} function use(x:Item|null, rows:Item[]|undefined):void{'
    + 'const item=x??{value:17};const items=rows??[{value:18}];'
    + 'console.log(String(item.value));console.log(String(items[0].value));}'
    + 'export function main():void{use(null,undefined);use({value:2},[{value:3}]);'
    + 'let a:number[]=null??[];let b:number[]=undefined??[];console.log(String(a.length+b.length));}',
    '17\n18\n2\n3\n0\n'],
  'json-fallback-context': ['class Item{value:number;} function use(x:Item|null):void{'
    + 'let y:Item=x??JSON.parse("{\\"value\\":23}");console.log(String(y.value));}'
    + 'export function main():void{use(null);use({value:3});}', '23\n3\n'],
  'precedence': ['function f(x:number|null|undefined):number{return x??null??2+3;}'
    + 'export function main():void{console.log(String(f(null)));let a=(false||true)??false;'
    + 'let b=(null??false)||true;let c=null??1===1?4:5;'
    + 'if(a&&b){console.log(String(c));}}', '5\n4\n'],
  'reject-incompatible-fallback-function-signature': ['function use(f:((x:number)=>number)|null):void{'
    + 'const chosen:(x:number)=>number=f??(():number=>7);console.log(String(chosen(8)));}'
    + 'export function main():void{use(null);use((x:number):number=>x);}', null, false],
  'nullish-only-function-adapter': ['export function main():void{'
    + 'const chosen:(x:number)=>number=null??(():number=>7);console.log(String(chosen(8)));}', '7\n'],
  'lazy-equal-function-arms': ['function use(f:((x:number)=>number)|null):void{'
    + 'const chosen=f??((x:number):number=>x+1);console.log(String(chosen(8)));}'
    + 'export function main():void{use(null);use((x:number):number=>x);}', '9\n8\n'],
  'selected-left-function': ['function one():number{return 7;}'
    + 'function use(f:(()=>number)|null):void{const chosen=f??one;console.log(String(chosen()));}'
    + 'export function main():void{use(null);use(one);}', '7\n7\n'],
  'unknown-data': ['function choose(x:unknown):unknown{return x??9;}'
    + 'export function main():void{console.log(String(choose(null) as number));'
    + 'console.log(String(choose(0) as number));if(choose(false) as boolean){'
    + 'throw {name:"FAIL",message:"false"};}}', '9\n0\n'],
  'branch-write-join': ['function use(x:number|null):void{let n:number|null=null;'
    + 'const selected=x??(n=3);console.log(String(selected));'
    + 'let after:number|null=n;}'
    + 'export function main():void{use(null);use(4);}', '3\n4\n'],
  'branch-refinement-does-not-escape': ['function use(x:number|null):void{let n:number|null=null;'
    + 'const selected=x??(n=3);let after:number=n;}'
    + 'export function main():void{}', null, false],
  'left-json-no-schema': ['class Item{value:number;} export function main():void{'
    + 'let item:Item=JSON.parse("{\\"value\\":1}")??{value:2};}', null, false],
  'function-selection': ['function one():number{return 7;} function two(x:number):number{return x;}'
    + 'function select(f:(()=>number)|null):void{const chosen:(x:number)=>number=f??two;'
    + 'console.log(String(chosen(8)));}'
    + 'export function main():void{select(one);select(null);}', null, false],
  'import-provider': ['import * as a from "./a";import * as b from "./b";'
    + 'class Item{wrong:boolean;} function use(x:a.Item|null,y:b.Item|undefined):void{'
    + 'const first=x??{value:11};const second=y??{value:"right"};'
    + 'console.log(String(first.value));console.log(second.value);}'
    + 'export function main():void{use(null,undefined);}', '11\nright\n', true,
    { 'a.deal': 'export class Item{value:number;}', 'b.deal': 'export class Item{value:string;}' }],
  'lazy-failure': ['function fail():number{throw {name:"STOP",message:"fallback"};}'
    + 'function use(x:number|null):number{return x??fail();}'
    + 'export function main():void{console.log(String(use(0)));try{let n=use(null);}'
    + 'catch(e){console.log((e as Error).name);}}', '0\nSTOP\n'],
  'fallback-contextual-parameter': ['export function main():void{'
    + 'const chosen:(x:number)=>number=null??((x):number=>x+2);console.log(String(chosen(8)));}', '10\n'],
  'nominal-mismatch': ['class A{x:number;} class B{x:number;}'
    + 'function use(a:A|null,b:B):void{const wrong=a??b;} export function main():void{}', null, false],
  'left-array-no-context': ['export function main():void{let a:number[]=[]??[1];}', null, false],
  'mix-or-before': ['export function main():void{let a=false||true??false;}', null, false],
  'mix-and-after': ['export function main():void{let a=null??false&&true;}', null, false],
  'incompatible': ['export function main():void{let a=1??"bad";}', null, false],
  'left-no-context': ['class Item{value:number;} export function main():void{let a:Item={}??{value:1};}', null, false],
  'void-left': ['function f():void{} export function main():void{let a=f()??1;}', null, false],
  'void-right': ['function f():void{} export function main():void{let a=1??f();}', null, false],
  'mix-after': ['export function main():void{let a=null??false||true;}', null, false],
  'mix-before': ['export function main():void{let a=false&&true??false;}', null, false],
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
test('coalescing lexer longest match and left-associated parser dumps match JVM', () => {
  const { compileAdapters } = require('./test-tools/frozen-jvm.cjs');
  const { runCommand } = require('./src/main.ets');
  const adapters = compileAdapters(classes);
  for (const source of [
    'export function main():void{let a=null??undefined??1+2;}',
    'export function main():void{let a=(false||true)??false;}',
    'export function main():void{let a=null??false||true;}',
  ]) {
    for (const [command, oracle] of [['lex', 'LexerDumpMain'], ['parse', 'ParserDumpMain']]) {
      const expected = invoke('java', ['-cp', adapters, 'deal.arkts.test.' + oracle, 'main.deal', source]);
      assert.equal(expected.status, 0, expected.stderr);
      assert.equal(runCommand([command, 'main.deal', source]) + '\n', expected.stdout);
    }
  }
});

test('nullish selectors and conditional ownership exactly match admitted JVM IR', () => {
  const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
  const { compileProjectJson } = require('./src/project/compile.ets');
  const { projectInput } = require('./host-run.cjs');
  const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
  const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
  const work = fs.mkdtempSync('/tmp/opencode/deal-coalescing-ir-');
  const original = ModuleLowerer.prototype.buildUnit;
  try {
    const sourcepath = path.join(work, 'empty');
    const adapters = path.join(work, 'classes');
    fs.mkdirSync(sourcepath);
    fs.mkdirSync(adapters);
    const compiled = invoke('javac', ['-proc:none', '-implicit:none', '-sourcepath', sourcepath,
      '-cp', classes, '-d', adapters, path.join(__dirname, 'test-tools/CoalescingIrOracle.java')]);
    assert.equal(compiled.status, 0, compiled.stderr);
    const entry = path.join(work, 'src/main.deal');
    fs.mkdirSync(path.dirname(entry));
    fs.writeFileSync(entry, fixtures['falsy-and-nullish'][0]);
    fs.writeFileSync(path.join(work, 'deal.json'), JSON.stringify({
      languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
    }));
    const output = path.join(work, 'out');
    const expected = invoke('java', ['-cp', adapters + path.delimiter + classes,
      'deal.arkts.test.CoalescingIrOracle', entry, output]);
    assert.equal(expected.status, 0, expected.stderr);
    const units = [];
    ModuleLowerer.prototype.buildUnit = function (...args) {
      const unit = original.apply(this, args);
      units.push(unit);
      return unit;
    };
    const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, output))));
    assert.equal(report.internalError, null);
    assert.ok(report.modules);
    const id = value => JSON.parse(CanonicalJson.serializeText(canonical.semanticIdJson(value)));
    const actual = [];
    for (const unit of units) {
      const owners = new Set(unit.ops.filter(op => op.payload.selector?.name === 'NON_NULLISH')
        .map(op => op.origin.parentOpId.id));
      for (const op of unit.ops) {
        if (!['IS_NULLISH', 'NON_NULLISH'].includes(op.payload.selector?.name) && !owners.has(op.opId.id)) continue;
        const block = unit.bodyTable.opBlocks.get(op.opId);
        const span = op.origin.span;
        actual.push({ opId: id(op.opId), result: id(op.result), operands: op.operands.map(id),
          contract: JSON.parse(CanonicalJson.serializeText(canonical.toJson(op.contract))),
          parent: op.origin.parentOpId === null ? null : id(op.origin.parentOpId),
          block: id(block), blockIndex: unit.bodyTable.blockOps.get(block).indexOf(op.opId),
          sourceId: op.origin.sourceId, span: [span.startLine, span.startColumn,
            span.endLine, span.endColumn, span.startScalarOffset, span.endScalarOffset] });
      }
    }
    assert.equal(actual.length, 9);
    assert.deepEqual(actual, expected.stdout.trim().split('\n').map(line => JSON.parse(line)));
  } finally {
    ModuleLowerer.prototype.buildUnit = original;
    fs.rmSync(work, { recursive: true, force: true });
  }
});

for (const [name, [source, stdout, accepted = true, dependencies = {}]] of Object.entries(fixtures)) {
  test('coalescing exact JVM parity: ' + name, () => {
    assert.ok(fs.existsSync(path.join(classes, 'deal/Main.class')), 'frozen JVM classes required');
    const project = fs.mkdtempSync('/tmp/opencode/deal-coalescing-parity-');
    try {
      const entry = path.join(project, 'src/main.deal');
      const output = path.join(project, 'out');
      const diagnostics = path.join(project, 'diagnostics.json');
      fs.mkdirSync(path.dirname(entry));
      fs.writeFileSync(entry, source);
      for (const [file, text] of Object.entries(dependencies)) fs.writeFileSync(path.join(project, 'src', file), text);
      fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
        languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
      }));
      const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
      const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
      assert.equal(jvm.status === 0, accepted, 'JVM admission: ' + jvm.stderr);
      const expectedDiagnostics = fs.readFileSync(diagnostics, 'utf8');
      const expectedArtifacts = artifacts(output);
      let runtime;
      if (accepted) {
        runtime = invoke(process.execPath, [path.join(output, 'main.js')]);
        assert.deepEqual(runtime, { status: 0, stdout, stderr: '' });
      }
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics);
      const arkts = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(arkts.status, jvm.status, arkts.stderr);
      assert.equal(fs.readFileSync(diagnostics, 'utf8'), expectedDiagnostics, 'unnormalized diagnostic bytes');
      assert.deepEqual(artifacts(output), expectedArtifacts, 'complete JS/runtime/map artifact bytes');
      if (accepted) assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), runtime);
    } finally { fs.rmSync(project, { recursive: true, force: true }); }
  });
}
