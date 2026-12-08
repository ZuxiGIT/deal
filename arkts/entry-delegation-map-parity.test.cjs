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
const { ModuleId, OpId } = require('./src/semantic/ir/ids.ets');
const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');

function run(command, args) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8', timeout: 120000,
    maxBuffer: 64 * 1024 * 1024 });
  if (result.error) throw result.error;
  return result;
}
function install(directory, sources) {
  for (const [file, text] of Object.entries(sources)) {
    const target = path.join(directory, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, text);
  }
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({ languageVersion: '1.6',
    backend: 'js', moduleRoots: ['src'], externals: sources['host/host.d.deal']
      ? { host: { declaration: 'host/host.d.deal' } } : {} }));
  return path.join(directory, 'src/main.deal');
}
function artifacts(output) {
  return Object.fromEntries(fs.readdirSync(output, { recursive: true }).sort()
    .filter(file => fs.statSync(path.join(output, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(output, file))]));
}
function ir(units) {
  const json = value => JSON.parse(CanonicalJson.serializeText(value));
  const id = value => value === null ? null : json(canonical.semanticIdJson(value));
  const result = [];
  for (const unit of units) {
    unit.classFactories.factories.forEach((op, entry) => result.push({ module: unit.moduleId.path,
      factory: entry.id, opId: id(op) }));
    for (const op of unit.ops) {
      const block = unit.bodyTable.opBlocks.get(op.opId) || null, span = op.origin.span;
      result.push({ module: unit.moduleId.path, opId: id(op.opId), result: id(op.result),
        operands: op.operands.map(id), contract: CanonicalJson.serializeText(canonical.toJson(op.contract)),
        parent: id(op.origin.parentOpId), block: id(block),
        blockIndex: block === null ? null : unit.bodyTable.blockOps.get(block).indexOf(op.opId),
        sourceId: op.origin.sourceId, span: [span.startLine, span.startColumn, span.endLine,
          span.endColumn, span.startScalarOffset, span.endScalarOffset] });
    }
  }
  return result;
}
let adapter;
function oracle() {
  if (!adapter) {
    adapter = fs.mkdtempSync('/tmp/opencode/entry-delegation-oracle-');
    const empty = path.join(adapter, 'empty'); fs.mkdirSync(empty);
    const compiled = run('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', classes,
      '-d', adapter, path.join(__dirname, 'test-tools/DependencyFactoryIrOracle.java'),
      path.join(__dirname, 'test-tools/EntryDelegationMapOracle.java')]);
    assert.equal(compiled.status, 0, compiled.stderr);
    process.once('exit', () => fs.rmSync(adapter, { recursive: true, force: true }));
  }
  return adapter + path.delimiter + classes;
}
const fixtures = {
  'ordinary-null-main-unused': {
    'src/main.deal': 'import * as p from "./provider";export function main():void{console.log("entry");}',
    'src/provider.deal': 'export function main():null{console.log("WRONG unused");return null;}',
  },
  'ordinary-null-main-called': {
    'src/main.deal': 'import * as p from "./provider";export function main():void{console.log("entry");if(p.main()===null)console.log("null-result");}',
    'src/provider.deal': 'export function main():null{console.log("ordinary");return null;}',
  },
  'ordinary-number-main-arguments-result': {
    'src/main.deal': 'import * as p from "./provider";export function main():void{console.log("entry");console.log(String(p.main(7)));}',
    'src/provider.deal': 'export function main(x:number):number{console.log("ordinary");return x+1;}',
  },
  'ordinary-private-main-arguments-result': {
    'src/main.deal': 'import * as p from "./provider";export function main():void{console.log("entry");console.log(String(p.run(7)));}',
    'src/provider.deal': 'function main(x:number):number{console.log("ordinary");return x+1;}export function run(x:number):number{return main(x);}',
  },
  'ordinary-void-main-called': {
    'src/main.deal': 'import * as p from "./provider";export function main():void{console.log("entry");p.main();}',
    'src/provider.deal': 'export function main():void{console.log("ordinary");}',
  },
  'final-combination-private-scc-read-sort': {
    'src/main.deal': `import * as p from "./provider";export class Local{value:number;}
      export function main():void{console.log("entry");let row:p.Row={value:0x2};let data:Record<string,unknown>={value:row};
        console.log(String(p.take(data.value)));let values:readonly number[]=[0x3,0x1,0x2];
        let sorted=Array.from(values,(value):number=>value).slice().concat([]).toSorted((a,b):number=>p.compare(a,b));
        console.log(sorted.map((value):string=>String(value)).join(";"));}`,
    'src/provider.deal': `export class Row{readonly value:number;}
      function left(n:number):number{if(n===0)return 1;return right(n-1);}
      function right(n:number):number{if(n===0)return 2;return left(n-1);}
      export function take(value:unknown):number{return left((value as Row).value);}
      export function compare(a:number,b:number):number{return left(0)*(a-b);}
      export async function worker(value:unknown):Promise<number>{return left((value as number));}
      export function main():void{let data:Record<string,unknown>={value:0x2};take(data.value);throw {name:"STOP",message:"WRONG main"};}`,
  },
  'final-combination-captured-groups-two-dependencies': {
    'src/main.deal': `import * as p from "./provider";import * as q from "./other";
      export function main():void{console.log("entry");console.log(String(p.run(q.read())));}`,
    'src/provider.deal': `function left(n:number):number{let value=n;
        let next=function(x:number):number{value=value+1;return right(x)+value;};if(n===0)return 1;return next(n-1);}
      function right(n:number):number{if(n===0)return 2;return left(n-1);}
      export function run(n:number):number{return left(n);}
      export function main():void{throw {name:"STOP",message:"WRONG provider"};}`,
    'src/other.deal': `export function read():number{return 0x2;}
      export function main():void{throw {name:"STOP",message:"WRONG other"};}`,
  },
  'single-entry-effects-unchanged': {
    'src/main.deal': 'export function main():void{console.log("entry");}',
  },
  'empty-non-entry-main': {
    'src/main.deal': 'import * as p from "./provider";\nexport function main():void{console.log("entry");}',
    'src/provider.deal': 'export function main():void{}',
  },
  'non-entry-main-never-runs': {
    'src/main.deal': 'import * as p from "./provider";\nexport function main():void{console.log("entry");console.log(String(p.read(7)));}',
    'src/provider.deal': 'export function read(value:number):number{return value+1;}\n'
      + 'export function main():void{throw {name:"STOP",message:"imported main must never run"};}',
  },
  'multiple-dependencies': {
    'src/main.deal': 'import * as p from "./provider";import * as q from "./other";\n'
      + 'export function main():void{console.log("entry");console.log(String(p.read(q.read(7))));}',
    'src/provider.deal': 'import * as q from "./other";\nexport function read(value:number):number{return q.read(value);}\n'
      + 'export function main():void{console.log("WRONG provider");}',
    'src/other.deal': 'export function read(value:number):number{return value+1;}\n'
      + 'export function main():void{throw {name:"STOP",message:"WRONG other"};}',
  },
  'with-classes-and-dormant-error': {
    'src/main.deal': 'import * as p from "./provider";\nexport class Local{value:number;}\n'
      + 'export function main():void{let row:p.Row={value:7};console.log("entry");console.log(String(p.read(row)));}',
    'src/provider.deal': 'export class Row{readonly value:number;}\n'
      + 'export function read(row:Row):number{return row.value;}\n'
      + 'export function fail():never{throw {name:"STOP",message:"dormant checked body"};}\n'
      + 'export function main():void{fail();}',
  },
  'declaration-mediated-dependency': {
    'src/main.deal': 'import * as h from "host";\nexport class Local{value:number;}\n'
      + 'export function main():void{console.log("entry");}',
    'host/host.d.deal': 'import * as p from "../src/provider";export class Host{}',
    'src/provider.deal': 'export class Row{value:number;}\n'
      + 'export function main():void{throw {name:"STOP",message:"declaration dependency main must never run"};}',
  },
  'entry-error-keeps-invocation-span': {
    'src/main.deal': 'import * as p from "./provider";\nexport function main():void{console.log("entry");throw {name:"STOP",message:"entry failed"};}',
    'src/provider.deal': 'export function main():void{}',
  },
};
for (const [name, sources] of Object.entries(fixtures)) {
  test('entry delegation raw JS/maps, diagnostics, runtime and full IR: ' + name, t => {
    const directory = fs.mkdtempSync('/tmp/opencode/entry-delegation-');
    t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
    const entry = install(directory, sources), output = path.join(directory, 'out');
    const diagnostic = path.join(directory, 'diagnostics.json');
    const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostic];
    const expected = run('java', ['-cp', classes, 'deal.Main', ...args]);
    assert.equal(expected.status, 0, expected.stderr + fs.readFileSync(diagnostic));
    const expectedReport = fs.readFileSync(diagnostic), expectedArtifacts = artifacts(output);
    const execute = () => {
      if (sources['host/host.d.deal']) fs.writeFileSync(path.join(output, 'host.js'),
        'module.exports={Host:{$kind:"class",$classname:"@$external/host/Host"}};');
      return run(process.execPath, [path.join(output, 'main.js')]);
    };
    const expectedRuntime = execute();
    assert.ok(expectedRuntime.stdout.startsWith('entry\n'), 'entry main really invoked');
    assert.ok(!expectedRuntime.stdout.includes('WRONG'), 'imported main never invoked');
    const ordinaryOutput = {
      'ordinary-null-main-unused': 'entry\n',
      'ordinary-null-main-called': 'entry\nordinary\nnull-result\n',
      'ordinary-number-main-arguments-result': 'entry\nordinary\n8\n',
      'ordinary-private-main-arguments-result': 'entry\nordinary\n8\n',
      'ordinary-void-main-called': 'entry\nordinary\n',
    };
    if (ordinaryOutput[name]) {
      assert.equal(expectedRuntime.status, 0, expectedRuntime.stderr);
      assert.equal(expectedRuntime.stdout, ordinaryOutput[name], 'exact effects, arguments/results, selected entry once');
    }
    fs.rmSync(output, { recursive: true, force: true }); fs.rmSync(diagnostic);
    const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
    assert.equal(actual.status, expected.status, actual.stderr);
    assert.deepEqual(fs.readFileSync(diagnostic), expectedReport, 'exact raw diagnostics');
    assert.deepEqual(artifacts(output), expectedArtifacts, 'ALL raw JS/map/runtime bytes, same paths and output root');
    const actualRuntime = execute();
    assert.deepEqual([actualRuntime.status, actualRuntime.stdout, actualRuntime.stderr],
      [expectedRuntime.status, expectedRuntime.stdout, expectedRuntime.stderr], 'actual emitted runtime');

    const frozenIr = run('java', ['-cp', oracle(), 'deal.arkts.test.DependencyFactoryIrOracle', entry, output]);
    assert.equal(frozenIr.status, 0, frozenIr.stderr);
    const build = ModuleLowerer.prototype.buildUnit, mapped = JsEmitterSession.prototype.beginMappedGroup;
    const emit = JsEmitterSession.prototype.emit;
    const units = [], groups = [], sessions = [];
    let before;
    ModuleLowerer.prototype.buildUnit = function (...args) {
      const unit = build.apply(this, args); units.push(unit); return unit;
    };
    JsEmitterSession.prototype.beginMappedGroup = function (op) {
      groups.push([this.currentModule.path, op]); return mapped.call(this, op);
    };
    JsEmitterSession.prototype.emit = function () {
      sessions.push(this); before = ir(units); return emit.call(this);
    };
    try {
      const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, output))));
      assert.equal(report.internalError, null); assert.ok(report.modules);
      assert.deepEqual(ir(units), before, 'emission does not mutate operations/contracts/identities/ownership/spans');
      assert.deepEqual(before, frozenIr.stdout.trim().split('\n').map(line => JSON.parse(line)), 'complete raw IR projection');
      if (process.env.ARKTS_SELECTED_ENTRY_EVIDENCE) {
        const retained = path.join(process.env.ARKTS_SELECTED_ENTRY_EVIDENCE, name);
        fs.mkdirSync(retained, { recursive: true });
        fs.writeFileSync(path.join(retained, 'arkts-ir.json'), JSON.stringify(before, null, 2));
        fs.writeFileSync(path.join(retained, 'jvm-ir.jsonl'), frozenIr.stdout);
        fs.writeFileSync(path.join(retained, 'descriptor.json'), JSON.stringify(projectInput(entry, output), null, 2));
        fs.writeFileSync(path.join(retained, 'diagnostics.json'), expectedReport);
        fs.writeFileSync(path.join(retained, 'runtime.json'), JSON.stringify(actualRuntime, null, 2));
        fs.cpSync(output, path.join(retained, 'artifacts'), { recursive: true });
      }
      for (const unit of units) {
        const entryOp = unit.ops.find(op => op.kind.name === 'ENTRY_INVOKE');
        const entryModule = unit.moduleId.path === 'main';
        assert.equal(Boolean(entryOp), entryModule, 'only selected module has canonical main delegation');
        if (entryModule) {
          const delegated = unit.ops.filter(op => op.origin.parentOpId === entryOp.opId);
          assert.ok(delegated.some(op => op.kind.name === 'CALL'));
          assert.equal(sessions[0].skippedOps.has(entryOp.opId), false);
          for (const child of delegated) assert.equal(sessions[0].skippedOps.has(child.opId), false);
          assert.equal(groups.filter(([, op]) => op === entryOp).length, 1);
        } else {
          const exportedMain = /export function main\(/.test(sources['src/' + unit.moduleId.path + '.deal']);
          assert.equal(unit.ops.some(op => op.kind.name === 'EXTERNAL_ENTRY' && op.payload.exportName === 'main'),
            exportedMain, 'only exported ordinary main retains an external-call identity');
        }
        const source = expectedArtifacts[unit.moduleId.path + '.js'].toString();
        const mappings = JSON.parse(expectedArtifacts[unit.moduleId.path + '.deal.map.json']).mappings;
        const mappedOps = groups.filter(([module]) => module === unit.moduleId.path);
        assert.equal(mappings.length, mappedOps.length, 'all other valid-span groups preserved, including empty ones');
        assert.deepEqual(mappings.map(m => [m.sourceLine, m.sourceColumn]),
          mappedOps.map(([, op]) => [op.origin.span.startLine, op.origin.span.startColumn]));
        for (const mapping of mappings) assert.match(source.split('\n')[mapping.generatedLine - 1], /\/\/ .*:\d+:\d+$/);
        assert.equal(source.includes('if ($require.main === $module)'), entryModule);
        if (!entryModule) assert.ok(!source.trimEnd().split('\n').at(-1).trim().startsWith('//'),
          'no trailing source comment for skipped non-entry ENTRY_INVOKE');
      }
      if (name === 'with-classes-and-dormant-error') {
        assert.match(expectedArtifacts['provider.js'].toString(), /dormant checked body/);
        assert.match(expectedArtifacts['provider.js'].toString(), /validate|check/);
        assert.ok(!actualRuntime.stderr.includes('dormant checked body'));
      }
      if (name === 'entry-error-keeps-invocation-span') assert.match(actualRuntime.stderr, /entry failed.*main\.deal:2:/);
    } finally {
      ModuleLowerer.prototype.buildUnit = build;
      JsEmitterSession.prototype.beginMappedGroup = mapped;
      JsEmitterSession.prototype.emit = emit;
    }
  });
}

for (const [name, sources] of Object.entries({
  'non-entry-unused-body-still-checked': {
    'src/main.deal': 'import * as p from "./provider";export function main():void{console.log("entry");}',
    'src/provider.deal': 'export function main():void{}export function unused():number{return "wrong";}',
  },
  'entry-main-arguments-not-canonical': {
    'src/main.deal': 'export function main(value:number):void{console.log(String(value));}',
  },
  'entry-main-null': { 'src/main.deal': 'export function main():null{return null;}' },
  'entry-main-number': { 'src/main.deal': 'export function main():number{return 7;}' },
  'entry-main-async': { 'src/main.deal': 'export async function main():Promise<void>{}' },
  'entry-main-class': { 'src/main.deal': 'export class main{}' },
  'entry-main-missing': { 'src/main.deal': 'export function run():void{}' },
  'entry-main-private': { 'src/main.deal': 'function main():void{}' },
})) {
  test('entry delegation does not bypass canonical checking: ' + name, t => {
    const directory = fs.mkdtempSync('/tmp/opencode/entry-delegation-check-');
    t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
    const entry = install(directory, sources), output = path.join(directory, 'out');
    const diagnostic = path.join(directory, 'diagnostics.json');
    const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostic];
    const expected = run('java', ['-cp', classes, 'deal.Main', ...args]);
    assert.equal(expected.status, 1, expected.stderr);
    const report = fs.readFileSync(diagnostic); fs.rmSync(diagnostic);
    if (name.startsWith('entry-main-')) {
      const code = name === 'entry-main-missing' || name === 'entry-main-private' ? 'E2012' : 'E2011';
      assert.deepEqual(JSON.parse(report).diagnostics.map(d => d.code), [code]);
    }
    const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
    assert.equal(actual.status, expected.status, actual.stderr);
    assert.deepEqual(fs.readFileSync(diagnostic), report, 'exact rejected diagnostics');
    assert.ok(!fs.existsSync(output), 'rejected project publishes no artifacts');
  });
}

test('explicit entry is independent of descriptor order; omitted entry selects the last module', () => {
  const sources = {
    provider: 'export function main(x:number):number{return x+1;}',
    main: 'import * as p from "./provider";export function main():void{console.log(String(p.main(7)));}',
  };
  for (const order of [['provider', 'main'], ['main', 'provider']]) {
    const modules = Object.fromEntries(order.map(name => [name, sources[name]]));
    const sourceFiles = Object.fromEntries(order.map(name => [name, 'src/' + name + '.deal']));
    const descriptor = { languageVersion: '1.6', moduleRootText: 'src', outputRoot: 'out',
      modules, sourceFiles, externals: {} };
    const explicit = JSON.parse(compileProjectJson(JSON.stringify({ ...descriptor, entryModule: 'main' })));
    assert.equal(explicit.internalError, null);
    assert.ok(explicit.modules, 'explicit selected entry accepts an ordinary parameterized main in either order');
    const omitted = JSON.parse(compileProjectJson(JSON.stringify(descriptor)));
    assert.equal(omitted.internalError, null);
    if (order.at(-1) === 'main') assert.deepEqual(omitted, explicit);
    else {
      assert.equal(omitted.modules, null);
      assert.deepEqual(omitted.diagnostics.diagnostics.map(d => d.code), ['E2011']);
    }
  }
});

test('canonical non-entry skip is same-unit direct delegation only, not a recursive or global empty-group sweep', () => {
  const main = new ModuleId('main'), provider = new ModuleId('provider'), other = new ModuleId('other');
  const op = (module, id, kind, parent = null) => ({ opId: new OpId(module, id), kind: { name: kind }, origin: { parentOpId: parent } });
  const entry = op(main, 0, 'ENTRY_INVOKE'), imported = op(provider, 1, 'ENTRY_INVOKE');
  const call = op(provider, 2, 'CALL', imported.opId), boundary = op(provider, 3, 'BOUNDARY', imported.opId);
  const grandchild = op(provider, 4, 'BOUNDARY', call.opId), unrelated = op(provider, 5, 'BINDING_ALLOC');
  const foreign = op(other, 6, 'BOUNDARY', imported.opId);
  const session = Object.create(JsEmitterSession.prototype);
  session.input = { entryModule: new ModuleId('main') }; session.skippedOps = new Set();
  session.units = new Map([[main, { ops: [entry] }], [provider, { ops: [imported, call, boundary, grandchild, unrelated] }],
    [other, { ops: [foreign] }]]);
  session.markNonEntryModuleDelegations();
  assert.deepEqual([...session.skippedOps], [imported.opId, call.opId, boundary.opId], 'frozen ordered same-unit direct children');
});

test('entry delegation fails closed for wrong module, missing child and unknown block member like frozen emitter', t => {
  const directory = fs.mkdtempSync('/tmp/opencode/entry-delegation-invalid-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const entry = install(directory, fixtures['empty-non-entry-main']), output = path.join(directory, 'out');
  const module = new ModuleId('main'), other = new ModuleId('provider'), entryId = new OpId(module, 0);
  const session = Object.create(JsEmitterSession.prototype);
  session.input = { entryModule: module };
  for (const [mode, pattern] of [['owner', /names module .* but belongs to/], ['missing', /carries no delegated CALL child/],
    ['reference', /names the unknown op/]]) {
    const expected = run('java', ['-cp', oracle(), 'deal.arkts.test.EntryDelegationMapOracle', entry, output, mode]);
    assert.equal(expected.status, 0, expected.stderr); assert.match(expected.stdout, pattern);
    if (mode === 'reference') {
      const block = {}; session.blockTableOf = new Map([[block, { blockOps: new Map([[block, [entryId]]]) }]]);
      session.ownedChildren = new Set(); session.skippedOps = new Set(); session.opsById = new Map();
      assert.throws(() => session.emitOps({ moduleId: module }, block, null), pattern);
    } else {
      const op = { opId: entryId, payload: { module: mode === 'owner' ? other : module } };
      assert.throws(() => session.emitEntryInvoke({ moduleId: module, ops: [] }, op), pattern);
    }
  }
});
