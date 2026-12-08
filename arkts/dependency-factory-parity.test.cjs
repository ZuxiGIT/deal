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
const { SemanticIdAllocator } = require('./src/semantic/ir/id-allocator.ets');
const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
const { ModuleDependencyOrder } = require('./src/project/dependency-order.ets');
const run = (command, args) => {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8', timeout: 120000,
    maxBuffer: 64 * 1024 * 1024 });
  if (result.error) throw result.error;
  return result;
};
const symlinks = {
  'symlink-combined-read-async': { 'src/alias.deal': 'provider.deal', 'src/second.deal': 'provider.deal' },
  'symlink-implementation': { 'src/alias.deal': 'provider.deal' },
  'symlink-first-alias-shared-target': { 'src/alias.deal': 'provider.deal', 'src/second.deal': 'provider.deal' },
  'symlink-first-physical-shared-target': { 'src/alias.deal': 'provider.deal' },
  'symlink-declaration': { 'host/host.d.deal': 'physical.d.deal' },
  'symlink-cycle': { 'src/alias.deal': 'other.deal' },
  'symlink-nested-annotation': { 'src/alias.deal': 'provider.deal' },
  'symlink-declaration-relative-alias': { 'host/alias.d.deal': 'physical.d.deal' },
};
const fixtures = {
  'symlink-combined-read-async': {
    'src/main.deal': `import * as p from "./alias";import * as q from "./second";
      export class Local{value:number;}
      export async function worker():Promise<number>{
        let row:p.Row={value:0x3};let same:q.Row=row;
        let data:Record<string,unknown>={value:[same.value,0x1]};
        let values=await p.take(data.value);
        let sorted=Array.from(values,(value):number=>value).slice().concat([0x0]).toSorted((a,b):number=>a-b);
        return sorted.indexOf(0x3);
      }
      export function main():void{let data:Record<string,unknown>={value:0x7};p.print(data.value);}`,
    'src/provider.deal': `export class Row{readonly value:number;}
      export async function take(value:unknown):Promise<number[]>{return value as number[];}
      export function print(value:unknown):void{console.log(String(value as number));}`,
  },
  'combined-declaration-shared-read': {
    'src/main.deal': `import * as h from "host";import * as p from "./provider";
      export class Local{value:number;}
      export function main():void{let row:p.Row={value:7};let data:Record<string,unknown>={value:row};p.take(data.value);}`,
    'host/host.d.deal': 'import * as p from "../src/provider";export class Host{}export class Unused{}',
    'src/provider.deal': `export class Row{readonly value:number;}export function take(value:unknown):void{console.log(String((value as Row).value));}`,
  },
  'symlink-nested-annotation': {
    'src/main.deal': 'import * as p from "./alias"; export function main(): void { let row: p.Item = {value:4}; '
      + 'let box: p.Box = {item:row}; console.log(String(box.item.value)); }',
    'src/provider.deal': 'export class Item { readonly value: number; } export class Box { readonly item: Item; }',
  },
  'symlink-declaration-relative-alias': {
    'src/main.deal': 'import * as h from "host"; export class Local { value: number; } export function main(): void {}',
    'host/host.d.deal': 'import * as p from "./alias"; export class Host { nested: p.Nested; }',
    'host/physical.d.deal': 'export class Nested {}',
  },
  'symlink-implementation': {
    'src/main.deal': 'import * as p from "./alias"; export function main(): void { let row: p.Item = {value:4}; console.log(String(row.value)); }',
    'src/provider.deal': 'export class Item { readonly value: number; }',
  },
  'symlink-first-alias-shared-target': {
    'src/main.deal': 'import * as p from "./alias"; import * as q from "./second"; import * as r from "./provider"; '
      + 'export function main(): void { let row: p.Item = {value:4}; let same: q.Item = row; let third: r.Item = same; console.log(String(third.value)); }',
    'src/provider.deal': 'export class Item { readonly value: number; }',
  },
  'symlink-first-physical-shared-target': {
    'src/main.deal': 'import * as p from "./provider"; import * as q from "./alias"; '
      + 'export function main(): void { let row: p.Item = {value:4}; let same: q.Item = row; console.log(String(same.value)); }',
    'src/provider.deal': 'export class Item { readonly value: number; }',
  },
  'symlink-declaration': {
    'src/main.deal': 'import * as h from "host"; export class Local { value: number; } export function main(): void {}',
    'host/physical.d.deal': 'export class Host {}',
  },
  'unused-host-reserves-entry': {
    'src/main.deal': 'import * as h from "host"; export class Local { value: number; } export function main(): void {}',
    'host/host.d.deal': 'export class Host {}',
  },
  'implementation-through-declaration': {
    'src/main.deal': 'import * as h from "host"; export class Local { value: number; } export function main(): void {}',
    'host/host.d.deal': 'import * as d from "../src/dependency"; export class Host {}',
    'src/dependency.deal': 'export class Dependency { readonly value: number; } export function read(): number { return 7; }',
  },
  'case-sensitive-multiple-providers': {
    'src/main.deal': 'import * as h from "host"; import * as n from "nested"; '
      + 'export class Local { value: number; } export function main(): void { console.log("names"); }',
    'host/host.d.deal': 'export class z {} export function a(): void; export class A {} export class Host {}',
    'host/nested.d.deal': 'export class z {} export function a(): void; export class A {} export class Host {}',
  },
  'shared-owner-and-source-order': {
    'src/main.deal': 'import * as h from "host"; import * as p from "./provider"; '
      + 'class Private {} export function unused(): void {} export class Local { value: number; } '
      + 'export function main(): void { let row: p.Item = {value:4}; console.log(String(row.value)); }',
    'host/host.d.deal': 'import * as n from "./nested"; export class Host {} export function unused(): void; export class Unused {}',
    'host/nested.d.deal': 'export class Nested {}',
    'src/provider.deal': 'class Private {} export function unused(): void {} export class Item { readonly value: number; }',
  },
};
function install(directory, sources, links = {}) {
  for (const [file, text] of Object.entries(sources)) {
    const target = path.join(directory, file);
    fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, text);
  }
  for (const [file, target] of Object.entries(links)) {
    fs.symlinkSync(target, path.join(directory, file));
  }
  const externals = sources['host/host.d.deal'] || links['host/host.d.deal']
    ? { host: { declaration: 'host/host.d.deal' } } : {};
  if (sources['host/nested.d.deal']) externals.nested = { declaration: 'host/nested.d.deal' };
  if (links['host/alias.d.deal']) externals.nested = { declaration: 'host/physical.d.deal' };
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({ languageVersion: '1.6',
    backend: 'js', moduleRoots: ['src'], externals }));
  return path.join(directory, 'src/main.deal');
}
function artifacts(output) {
  return Object.fromEntries(fs.readdirSync(output, { recursive: true }).sort()
    .filter(file => fs.statSync(path.join(output, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(output, file))]));
}
for (const [name, sources] of Object.entries(fixtures)) {
  test('dependency/factory raw artifacts and runtime: ' + name, t => {
    const directory = fs.mkdtempSync('/tmp/opencode/dependency-factory-');
    t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
    const entry = install(directory, sources, symlinks[name]), output = path.join(directory, 'out');
    const descriptor = projectInput(entry, output);
    for (const targets of Object.values(descriptor.dependencyGraph.edges))
      assert.ok(targets.every(target => descriptor.dependencyGraph.nodes.includes(target)), name + ' graph closure');
    const diagnostics = path.join(directory, 'diagnostics.json');
    const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
    const expected = run('java', ['-cp', classes, 'deal.Main', ...args]);
    assert.equal(expected.status, 0, expected.stderr + fs.readFileSync(diagnostics));
    const expectedReport = fs.readFileSync(diagnostics), expectedArtifacts = artifacts(output);
    // Host fixture is added only after the compiler artifact snapshot.
    const execute = () => {
      for (const provider of ['host', 'nested']) {
        const exports = Object.fromEntries(['Host', 'Unused', 'Nested', 'A', 'z']
          .map(name => [name, { $kind: 'class', $classname: '@$external/' + provider + '/' + name }]));
        fs.writeFileSync(path.join(output, provider + '.js'), 'module.exports = '
          + JSON.stringify(exports) + '; module.exports.unused = () => {}; module.exports.a = () => {};');
      }
      return run(process.execPath, [path.join(output, 'main.js')]);
    };
    const expectedRuntime = execute();
    assert.equal(expectedRuntime.status, 0, expectedRuntime.stderr);
    fs.rmSync(output, { recursive: true, force: true }); fs.rmSync(diagnostics);
    const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
    assert.equal(actual.status, expected.status, actual.stderr);
    assert.deepEqual(fs.readFileSync(diagnostics), expectedReport, 'raw diagnostic bytes');
    assert.deepEqual(artifacts(output), expectedArtifacts, 'ALL raw JS/map/runtime artifacts');
    const actualRuntime = execute();
    assert.deepEqual([actualRuntime.status, actualRuntime.stdout, actualRuntime.stderr],
      [expectedRuntime.status, expectedRuntime.stdout, expectedRuntime.stderr]);
  });
}

test('symlink classifier preserves distinct same-named providers and exact crossing rejection', t => {
  const directory = fs.mkdtempSync('/tmp/opencode/symlink-provider-crossing-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const entry = install(directory, {
    'src/main.deal': 'import * as p from "./alias"; import * as q from "./other"; '
      + 'export function main(): void { let row: p.Item = {value:4}; let wrong: q.Item = row; }',
    'src/provider.deal': 'export class Item { readonly value: number; }',
    'src/other.deal': 'export class Item { readonly value: number; }',
  }, { 'src/alias.deal': 'provider.deal' });
  const output = path.join(directory, 'out'), diagnostic = path.join(directory, 'diagnostics.json');
  const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostic];
  const expected = run('java', ['-cp', classes, 'deal.Main', ...args]);
  assert.equal(expected.status, 1, expected.stderr);
  const raw = fs.readFileSync(diagnostic); fs.rmSync(diagnostic);
  const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
  assert.equal(actual.status, 1, actual.stderr);
  assert.deepEqual(fs.readFileSync(diagnostic), raw, 'canonical provider names with lexical declaration ranges');
  assert.ok(!fs.existsSync(output));
  assert.equal(JSON.parse(raw).diagnostics[0].reason, 'type.class-provider');
});

test('registered external symlink duplicate physical declaration keeps frozen manifest rejection', t => {
  const directory = fs.mkdtempSync('/tmp/opencode/symlink-external-duplicate-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const entry = install(directory, {
    'src/main.deal': 'export function main(): void {}', 'host/physical.d.deal': 'export class Host {}',
  }, { 'host/host.d.deal': 'physical.d.deal' });
  const manifest = path.join(directory, 'deal.json');
  const input = JSON.parse(fs.readFileSync(manifest));
  input.externals.other = { declaration: 'host/physical.d.deal' }; fs.writeFileSync(manifest, JSON.stringify(input));
  const output = path.join(directory, 'out'), diagnostic = path.join(directory, 'diagnostics.json');
  const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostic];
  assert.equal(run('java', ['-cp', classes, 'deal.Main', ...args]).status, 1);
  const expected = fs.readFileSync(diagnostic); fs.rmSync(diagnostic);
  assert.equal(run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]).status, 1);
  assert.deepEqual(fs.readFileSync(diagnostic), expected);
  assert.ok(!fs.existsSync(output));
});

test('pure classifier provenance is copied, validated and independent of lexical source identity', () => {
  const { ProjectModuleInput } = require('./src/project/registry.ets');
  const components = ['nested', 'provider.deal'];
  const input = new ProjectModuleInput('alias', '', '/lexical/alias.deal', 'src', '/canonical/src', components);
  components[0] = 'changed';
  assert.deepEqual(input.identityComponents, ['nested', 'provider.deal']);
  assert.equal(input.sourceFile, '/lexical/alias.deal');
  for (const invalid of [[], ['..', 'provider.deal'], ['nested/provider.deal']]) {
    assert.throws(() => new ProjectModuleInput('alias', '', '/lexical/alias.deal', 'src', '/canonical/src', invalid),
      /invalid canonical classifier provenance/);
  }
});

test('canonical dependency ordering uses sweep order and fails closed on cycles', () => {
  assert.deepEqual(ModuleDependencyOrder.initializationOrder(['main', 'host', 'ui', 'other'],
    new Map([['main', ['host']], ['host', ['ui']], ['other', ['not-in-graph']]])),
  ['ui', 'other', 'host', 'main']);
  assert.throws(() => ModuleDependencyOrder.initializationOrder(['a', 'b'],
    new Map([['a', ['b']], ['b', ['a']]])), /acyclic import graph/);
});

for (const symlinkOnly of [false, true]) {
test('dependency/factory complete IR contracts, identities, coordinates and ownership' + (symlinkOnly ? ' symlink providers' : ''), t => {
  const work = fs.mkdtempSync('/tmp/opencode/dependency-factory-ir-');
  t.after(() => fs.rmSync(work, { recursive: true, force: true }));
  const adapter = path.join(work, 'classes'), empty = path.join(work, 'empty');
  fs.mkdirSync(adapter); fs.mkdirSync(empty);
  const compiled = run('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', classes,
    '-d', adapter, path.join(__dirname, 'test-tools/DependencyFactoryIrOracle.java')]);
  assert.equal(compiled.status, 0, compiled.stderr);
  const original = ModuleLowerer.prototype.buildUnit, next = SemanticIdAllocator.prototype.nextClassFactoryId;
  let units = [], coordinates = [];
  ModuleLowerer.prototype.buildUnit = function (...args) {
    const unit = original.apply(this, args); units.push(unit); return unit;
  };
  SemanticIdAllocator.prototype.nextClassFactoryId = function (module, ordinal, synthetic) {
    const id = next.call(this, module, ordinal, synthetic);
    coordinates.push([module.path, ordinal, synthetic, id.id]); return id;
  };
  try {
    const json = value => JSON.parse(CanonicalJson.serializeText(value));
    const id = value => value === null ? null : json(canonical.semanticIdJson(value));
    for (const [name, sources] of Object.entries(fixtures)) {
      if (name.startsWith('symlink-') !== symlinkOnly) continue;
      units = []; coordinates = [];
      const directory = path.join(work, name), entry = install(directory, sources, symlinks[name]), output = path.join(directory, 'out');
      const expected = run('java', ['-cp', adapter + path.delimiter + classes,
        'deal.arkts.test.DependencyFactoryIrOracle', entry, output]);
      assert.equal(expected.status, 0, expected.stderr);
      const descriptor = projectInput(entry, output), before = JSON.stringify(descriptor);
      const report = JSON.parse(compileProjectJson(before));
      assert.equal(report.internalError, null, name); assert.ok(report.modules, name);
      assert.equal(JSON.stringify(descriptor), before, 'read-only plan facts');
      const actual = [];
      for (const unit of units) {
        unit.classFactories.factories.forEach((op, entry) => actual.push({ module: unit.moduleId.path,
          factory: entry.id, opId: id(op) }));
        for (const op of unit.ops) {
          const block = unit.bodyTable.opBlocks.get(op.opId) || null, span = op.origin.span;
          actual.push({ module: unit.moduleId.path, opId: id(op.opId), result: id(op.result),
            operands: op.operands.map(id), contract: CanonicalJson.serializeText(canonical.toJson(op.contract)),
            parent: id(op.origin.parentOpId), block: id(block),
            blockIndex: block === null ? null : unit.bodyTable.blockOps.get(block).indexOf(op.opId),
            sourceId: op.origin.sourceId, span: [span.startLine, span.startColumn, span.endLine,
              span.endColumn, span.startScalarOffset, span.endScalarOffset] });
        }
      }
      assert.deepEqual(actual, expected.stdout.trim().split('\n').map(line => JSON.parse(line)), name);
      const { Lexer } = require('./src/lexer/lexer.ets');
      const { Parser } = require('./src/parser/parser.ets');
      const { ExportDeclaration, ClassDeclaration } = require('./src/ast/nodes.ets');
      const graph = descriptor.dependencyGraph;
      for (const targets of Object.values(graph.edges)) {
        assert.ok(targets.every(target => graph.nodes.includes(target)), name + ' graph closure');
      }
      if (name.startsWith('symlink-') && !name.startsWith('symlink-declaration')) {
        const selected = name === 'symlink-first-physical-shared-target' ? 'provider' : 'alias';
        assert.deepEqual(descriptor.moduleCheckOrder, [selected, 'main']);
        assert.equal(units[0].moduleId.path, selected, 'first-resolved lexical provider identity');
        if (selected === 'alias') {
          assert.deepEqual(descriptor.moduleIdentityRoots.alias.relativeComponents, ['provider.deal']);
        }
        assert.ok(units[0].ops.every(op => op.origin.sourceId === path.join(directory, 'src', selected + '.deal')));
      }
      const expectedCoordinates = [];
      for (const node of ModuleDependencyOrder.initializationOrder(graph.nodes, new Map(Object.entries(graph.edges)))) {
        const source = fs.readFileSync(node, 'utf8');
        const lexed = new Lexer(source, node, false, true).tokenize();
        const program = new Parser(lexed.tokens, node, lexed.directiveEvents, true).parse().program;
        program.statements.forEach((statement, ordinal) => {
          if (statement instanceof ExportDeclaration && statement.declaration instanceof ClassDeclaration)
            expectedCoordinates.push([node, ordinal, 0, expectedCoordinates.length]);
        });
      }
      assert.deepEqual(coordinates, expectedCoordinates, 'exact statement ordinals / CLASS_FACTORY / synthetic zero');
      assert.equal(coordinates.length, name === 'symlink-combined-read-async' ? 2 : name === 'combined-declaration-shared-read' ? 4 : name.startsWith('symlink-') ? (name === 'symlink-declaration-relative-alias' ? 3 : name === 'symlink-declaration' || name === 'symlink-nested-annotation' ? 2 : 1) : name === 'case-sensitive-multiple-providers' ? 7 : name === 'shared-owner-and-source-order' ? 5 : name === 'unused-host-reserves-entry' ? 2 : 3);
      assert.deepEqual(coordinates.map(item => item[3]), coordinates.map((_, index) => index));
      if (name === 'unused-host-reserves-entry') assert.equal(units[0].classFactories.factories.keys().next().value.id, 1);
    }
  } finally { ModuleLowerer.prototype.buildUnit = original; SemanticIdAllocator.prototype.nextClassFactoryId = next; }
});
}

let graphAdapter;
function frozenGraph(t, ...args) {
  if (!graphAdapter) {
    graphAdapter = fs.mkdtempSync('/tmp/opencode/dependency-public-phases-');
    const empty = path.join(graphAdapter, 'empty'); fs.mkdirSync(empty);
    const compiled = run('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty,
      '-cp', classes, '-d', graphAdapter, path.join(__dirname, 'test-tools/DependencyGraphOracle.java')]);
    assert.equal(compiled.status, 0, compiled.stderr);
    process.once('exit', () => fs.rmSync(graphAdapter, { recursive: true, force: true }));
  }
  const result = run('java', ['-cp', graphAdapter + path.delimiter + classes,
    'deal.arkts.test.DependencyGraphOracle', ...args]);
  assert.equal(result.status, 0, result.stderr);
  return result.stdout.trim();
}

test('runtime export publication uses frozen UTF-16 name order without changing source maps', t => {
  const { runtimeDeclaredExports } = require('./src/project/compile.ets');
  const { TypeNumber } = require('./src/types/types.ets');
  // Source identifiers are ASCII-only in the frozen lexer. Exercise BMP and
  // supplementary names through the public declaration map phase, not fake source.
  const names = ['z', 'é', '\uE000', '𐐀', 'a', 'A', 'Ω', '中', 'AA'];
  const source = new Map(names.map(name => [name, TypeNumber.INSTANCE]));
  const actual = runtimeDeclaredExports(source);
  assert.equal(Array.from(actual.keys()).join('\n'), frozenGraph(t, 'names', ...names));
  assert.deepEqual(Array.from(source.keys()), names, 'input publication is read-only');
});

const cycleFixtures = {
  'symlink-cycle': {
    'src/main.deal': 'import * as p from "./alias"; export function main(): void {}',
    'src/other.deal': 'import * as main from "./main"; export function unused(): void {}',
  },
  self: { 'src/main.deal': 'import * as self from "./main"; export function main(): void {}' },
  'invalid-entry-and-cycle': { 'src/main.deal': 'import * as self from "./main"; export function unused(): void {}' },
  pair: { 'src/main.deal': 'import * as a from "./a"; export function main(): void {}',
    'src/a.deal': 'import * as main from "./main"; export function unused(): void {}' },
  declaration: { 'src/main.deal': 'import * as host from "host"; export function main(): void {}',
    'host/host.d.deal': 'import * as main from "../src/main"; export class Host {}' },
  disconnected: { 'src/main.deal': 'import * as a from "./a"; import * as b from "./b"; export function main(): void {}',
    'src/a.deal': 'import * as a from "./a"; export function unused(): void {}',
    'src/b.deal': 'import * as b from "./b"; export function unused(): void {}' },
};
for (const [name, sources] of Object.entries(cycleFixtures)) {
  test('complete graph exact rejected cycle transport: ' + name, t => {
    const directory = fs.mkdtempSync('/tmp/opencode/dependency-cycle-');
    t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
    const entry = install(directory, sources, symlinks[name]), output = path.join(directory, 'out');
    const diagnostic = path.join(directory, 'diagnostics.json');
    const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostic];
    const jvm = run('java', ['-cp', classes, 'deal.Main', ...args]);
    assert.equal(jvm.status, 1, jvm.stderr);
    const expected = fs.readFileSync(diagnostic); fs.rmSync(diagnostic);
    const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
    assert.equal(actual.status, 1, actual.stderr);
    assert.deepEqual(fs.readFileSync(diagnostic), expected, 'raw E2005 transport bytes');
    assert.ok(!fs.existsSync(output), 'rejection publishes no artifacts');
    // Feed the same resolved graph to the pure compiler; host rejection must
    // not be the only cycle-admission implementation.
    const modules = {}, externals = {}, sourceFiles = {}, externalSourceFiles = {};
    const implementations = {}, declarations = {}, resolvedImportTargets = {}, edges = {};
    if (name === 'symlink-cycle') {
      const discovered = projectInput(entry, output);
      for (const targets of Object.values(discovered.dependencyGraph.edges))
        assert.ok(targets.every(target => discovered.dependencyGraph.nodes.includes(target)), 'symlink cycle closure');
      assert.deepEqual(JSON.parse(compileProjectJson(JSON.stringify(discovered))).diagnostics,
        JSON.parse(expected), 'pure symlink cycle exact rejection');
      return;
    }
    const nodes = [], pending = ['src/main.deal'];
    for (let cursor = 0; cursor < pending.length; cursor++) {
      const file = pending[cursor], absolute = path.join(directory, file);
      if (nodes.includes(absolute)) continue;
      nodes.push(absolute);
      const provider = file.endsWith('.d.deal') ? 'host' : file.slice(4, -5);
      if (file.endsWith('.d.deal')) { externals[provider] = sources[file]; externalSourceFiles[provider] = absolute; declarations[absolute] = provider; }
      else { modules[provider] = sources[file]; sourceFiles[provider] = absolute; implementations[absolute] = provider; }
      resolvedImportTargets[provider] = {}; edges[absolute] = [];
      for (const match of sources[file].matchAll(/from "([^"]+)"/g)) {
        const raw = match[1];
        const target = raw === 'host' ? 'host/host.d.deal' : path.posix.normalize(path.posix.join(path.posix.dirname(file), raw + '.deal'));
        pending.push(target); edges[absolute].push(path.join(directory, target));
        resolvedImportTargets[provider][raw] = target.endsWith('.d.deal') ? 'host' : target.slice(4, -5);
      }
    }
    const pure = JSON.parse(compileProjectJson(JSON.stringify({ languageVersion: '1.6', projectRoot: directory,
      entryModule: 'main', moduleRootText: 'src', outputRoot: output, modules, externals, sourceFiles,
      externalSourceFiles, resolvedImportTargets, dependencyGraph: { nodes, edges, implementations, declarations } })));
    assert.equal(pure.internalError, null);
    assert.equal(pure.modules, null);
    assert.deepEqual(pure.diagnostics, JSON.parse(expected), 'pure compiler exact graph rejection transport');
  });
}

test('artifact path constructor rule matches frozen public emission boundary', t => {
  const { JsModuleArtifact } = require('./src/backend/js-emitter.ets');
  const { ModuleId } = require('./src/semantic/ir/ids.ets');
  for (const artifact of ['', '/absolute.js', '\\absolute.js', 'a\\b.js', 'folder/', 'C:drive.js',
    'a//b.js', './a.js', '../a.js', 'a/../b.js', 'safe.js', 'nested/safe.js', 'a b.js']) {
    let actual = 'accepted';
    try { new JsModuleArtifact(new ModuleId('main'), artifact, '', []); }
    catch (error) { actual = error.message; }
    assert.equal(actual, frozenGraph(t, 'artifact', artifact), JSON.stringify(artifact));
  }
});

for (const variant of ['different-roots', 'nested-roots', 'safe-in-root-alias', 'safe-nested-root',
  'different-roots-combined-read', 'nested-roots-combined-read', 'safe-in-root-alias-combined-read', 'safe-nested-root-combined-read']) {
  test('canonical-root symlink artifact admission exact reports: ' + variant, t => {
    const directory = fs.mkdtempSync('/tmp/opencode/canonical-root-rejection-');
    t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
    const nested = variant.includes('nested');
    const safe = variant.startsWith('safe-');
    const root = nested ? 'src/physical' : safe ? 'src' : 'lib';
    const alias = safe && nested ? 'src/physical/alias.deal' : 'src/alias.deal';
    const target = root + '/provider.deal';
    const raw = safe && nested ? './physical/alias' : './alias';
    const entry = install(directory, {
      'src/main.deal': 'import * as p from "' + raw + '"; export function main(): void { let row: p.Item = {value:4}; '
        + (variant.endsWith('combined-read')
          ? 'let data:Record<string,unknown>={value:row};p.take(data.value);let copy=[0x2,0x1].slice().toSorted((a,b):number=>a-b);console.log(String(copy[0]));'
          : 'console.log(String(row.value));') + ' }',
      [target]: 'export class Item { readonly value: number; }'
        + (variant.endsWith('combined-read') ? 'export function take(value:unknown):void{console.log(String((value as Item).value));}' : ''),
    }, { [alias]: path.relative(path.dirname(alias), target) });
    const manifest = path.join(directory, 'deal.json');
    const config = JSON.parse(fs.readFileSync(manifest));
    config.moduleRoots = nested ? ['src', 'src/physical'] : safe ? ['src'] : ['src', 'lib'];
    fs.writeFileSync(manifest, JSON.stringify(config));
    const output = path.join(directory, 'out'), diagnostic = path.join(directory, 'diagnostics.json');
    const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostic];
    const jvm = run('java', ['-cp', classes, 'deal.Main', ...args]);
    assert.equal(jvm.status, safe ? 0 : 1, jvm.stderr);
    const expected = fs.readFileSync(diagnostic);
    const expectedArtifacts = fs.existsSync(output) ? artifacts(output) : {};
    fs.rmSync(output, { recursive: true, force: true }); fs.rmSync(diagnostic);
    const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
    assert.equal(actual.status, jvm.status, actual.stderr);
    assert.deepEqual(fs.readFileSync(diagnostic), expected, 'ALL raw diagnostic facts, notes, synthetic origin and precedence');
    assert.deepEqual(fs.existsSync(output) ? artifacts(output) : {}, expectedArtifacts, 'ALL raw artifact bytes');
    const descriptor = projectInput(entry, output);
    const pure = JSON.parse(compileProjectJson(JSON.stringify(descriptor)));
    assert.equal(pure.internalError, null);
    assert.deepEqual(pure.diagnostics, JSON.parse(expected), 'pure emission rejects before publication');
    if (!safe) {
      assert.equal(pure.modules, null);
      assert.ok(!fs.existsSync(output), 'rejection creates no published artifact root');
      const failure = JSON.parse(expected).diagnostics[0];
      assert.equal(failure.code, 'E6005');
      assert.match(failure.message, /SHARED_EMITTER_COVERAGE.*not a stager-relative path/);
    }
  });
}

test('SCC discovery and shortest cycle witnesses match frozen public graph phase', t => {
  for (const [nodes, entries] of [
    [['main', 'a', 'b', 'c'], [['main', ['a', 'b']], ['a', ['c']], ['c', ['main']], ['b', ['main']]]],
    [['a', 'b', 'c'], [['a', ['a']], ['b', ['c']], ['c', ['b']]]],
  ]) {
    const edges = new Map(entries);
    const actual = ModuleDependencyOrder.importCycles(nodes, edges)
      .map(members => ModuleDependencyOrder.cyclePath(members, edges).join(',')).join('\n');
    assert.equal(actual, frozenGraph(t, 'cycles', nodes.join(','), ...entries.map(([key, values]) => key + ':' + values.join(','))));
  }
});

test('shared factory emission rejects missing and duplicate ownership without artifacts', t => {
  const emitter = require('./src/backend/js-emitter.ets');
  const { ClassFactoryRegistry } = require('./src/semantic/ir/lowered-module-unit.ets');
  const { ClassFactoryId, OpId } = require('./src/semantic/ir/ids.ets');
  const directory = fs.mkdtempSync('/tmp/opencode/dependency-factory-defect-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const entry = install(directory, {
    'src/main.deal': 'import * as p from "./provider"; export function main(): void { let row: p.Item = {value:4}; console.log(String(row.value)); }',
    'src/provider.deal': 'export class Item { readonly value: number; }',
  });
  const empty = path.join(directory, 'empty'), adapter = path.join(directory, 'classes');
  fs.mkdirSync(empty); fs.mkdirSync(adapter);
  const compiled = run('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', classes,
    '-d', adapter, path.join(__dirname, 'test-tools/DependencyFactoryIrOracle.java')]);
  assert.equal(compiled.status, 0, compiled.stderr);
  const descriptor = JSON.stringify(projectInput(entry, path.join(directory, 'out')));
  const original = emitter.emitProductionProject;
  try {
    for (const mode of ['missing', 'duplicate']) {
      emitter.emitProductionProject = input => {
        const owner = Array.from(input.modules.keys()).find(module => module.path === 'provider');
        const other = Array.from(input.modules.keys()).find(module => module.path === 'main');
        assert.ok(owner); assert.ok(other);
        const [ref] = input.registries.get(owner).factories.keys();
        if (mode === 'missing') input.registries.set(owner, new ClassFactoryRegistry(new Map()));
        else input.registries.set(other, new ClassFactoryRegistry(new Map([[new ClassFactoryId(ref.id), new OpId(other, 99999)]])));
        return original(input);
      };
      const report = JSON.parse(compileProjectJson(descriptor));
      assert.equal(report.modules, null, mode + ' must not produce artifacts');
      const expected = run('java', ['-cp', adapter + path.delimiter + classes,
        'deal.arkts.test.DependencyFactoryIrOracle', entry, path.join(directory, 'oracle-out'), mode]);
      assert.equal(expected.status, 0, expected.stderr);
      const reason = mode === 'missing' ? /resolves in no module's ClassFactoryRegistry/ : /exactly one owner/;
      assert.match(report.internalError, reason);
      assert.match(expected.stdout, reason, 'frozen public emitter rejects identical ownership defect');
    }
  } finally { emitter.emitProductionProject = original; }
});

test('shared factory ownership public phase rejects duplicate, wrong owner and null references', t => {
  const { ClassFactoryRegistry } = require('./src/semantic/ir/lowered-module-unit.ets');
  const { ModuleId, OpId, ClassFactoryId } = require('./src/semantic/ir/ids.ets');
  const owner = new ModuleId('owner'), other = new ModuleId('other'), ref = new ClassFactoryId(3);
  for (const mode of ['owner', 'missing', 'duplicate', 'wrong-owner', 'null']) {
    const registries = new Map();
    if (mode !== 'missing') registries.set(owner, new ClassFactoryRegistry(new Map([[ref, new OpId(owner, 17)]])));
    if (mode === 'duplicate') registries.set(other, new ClassFactoryRegistry(new Map([[ref, new OpId(other, 18)]])));
    if (mode === 'wrong-owner') { registries.clear(); registries.set(other, new ClassFactoryRegistry(new Map([[ref, new OpId(owner, 17)]]))); }
    let actual;
    try { actual = String(ClassFactoryRegistry.ownerFactoryOp(registries, mode === 'null' ? null : ref)); }
    catch (error) { actual = error.message; }
    assert.equal(actual, frozenGraph(t, mode), mode);
  }
});
