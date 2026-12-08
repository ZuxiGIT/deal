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
const { TypeChecker } = require('./src/checker/type-checker.ets');
const types = require('./src/types/types.ets');
const { ContractSnapshotCanonicalizer: canonical } = require('./src/semantic/ir/contract-canonicalizer.ets');
const { CanonicalJson } = require('./src/semantic/ir/canonical-json.ets');
const classes = frozenJvmClasses(), root = path.resolve(__dirname, '..');
const json = value => JSON.parse(CanonicalJson.serializeText(value));
const id = value => value == null ? null : json(canonical.semanticIdJson(value));
const descriptor = value => value == null ? null : value.canonicalSpecText ? value.canonicalSpecText() : value.name;
const main = 'export function main():void{}';
const wrap = body => `export async function probe():Promise<number>{${body}return 7;} ${main}`;
const record = 'Record<string,unknown>';
const cases = {};
for (const [name, target, text] of [
  ['record-unknown', record, '{"name":"Ada"}'], ['record-string', 'Record<string,string>', '{"name":"Ada"}'],
  ['array', 'number[]', '[1,2]'], ['readonly-array', 'readonly number[]', '[1,2]'],
  ['local-class', 'Row', '{"name":"Ada"}'], ['imported-class', 'other.Row', '{"name":"Ada"}'],
]) {
  const prefix = name === 'local-class' ? 'class Row{name:string;}' : name === 'imported-class' ? 'import * as other from "./other";' : '';
  const dependencies = name === 'imported-class' ? { 'other.deal': 'export class Row{name:string;}' } : {};
  for (const mode of ['annotated-assertion', 'inferred-assertion', 'direct', 'parenthesized-direct', 'nested-assertion']) {
    const parse = `JSON.parse(${JSON.stringify(text)})`;
    const expression = mode === 'direct' ? parse : mode === 'parenthesized-direct' ? `((${parse}))`
      : mode === 'nested-assertion' ? `(((${parse}) as unknown) as ${target})` : `${parse} as ${target}`;
    const annotation = mode === 'inferred-assertion' ? '' : `:${target}`;
    const rejects = name !== 'record-unknown' && mode.includes('assertion');
    cases[name + '-' + mode] = { source: prefix + wrap(`let value${annotation}=${expression};`), dependencies,
      targets: [mode.includes('assertion') ? 'unknown' : null], ok: !rejects };
  }
}
Object.assign(cases, {
  'argument-context-and-later-sibling': { source: `class Row{name:string;}
    function take(a:Record<string,unknown>,b:Row):number{return b.name.length;}
    ${wrap('let result=take(JSON.parse("{}") as Record<string,unknown>,JSON.parse("{\\"name\\":\\"Ada\\"}"));console.log(String(result));')}`,
    targets: ['unknown', null], ok: true, stdout: '3\n' },
  'return-context': { source: `function read():Record<string,unknown>{return JSON.parse("{}") as Record<string,unknown>;}
    ${wrap('read();')}`, targets: ['unknown'], ok: true },
  'assignment-context': { source: wrap(`let value:Record<string,unknown>={};value=JSON.parse("{}") as Record<string,unknown>;
    let direct:Record<string,string>=JSON.parse("{\\"name\\":\\"Ada\\"}");console.log(direct.name as string);`), targets: ['unknown', 'record[string]'], ok: true, stdout: 'Ada\n' },
  'conditional-context-restored': { source: `class Row{name:string;}
    ${wrap('let row:Row=false?(JSON.parse("{}") as Row):{name:"Ada"};let direct:Row=JSON.parse("{\\"name\\":\\"Bob\\"}");console.log(row.name+direct.name);')}`,
    targets: ['unknown', null], ok: true, stdout: 'AdaBob\n' },
  'object-field-context-restored': { source: `class Row{name:string;}class Pair{first:Row;second:Row;}
    ${wrap('let pair:Pair={first:JSON.parse("{\\"name\\":\\"Ada\\"}"),second:false?(JSON.parse("{}") as Row):{name:"Bob"}};console.log(pair.first.name+pair.second.name);')}`,
    targets: [null, 'unknown'], ok: true, stdout: 'AdaBob\n' },
  'nested-parentheses-assertion': { source: wrap(`let value:Record<string,unknown>=(((JSON.parse("{}"))) as Record<string,unknown>);`), targets: ['unknown'], ok: true },
  'invalid-root-assertion': { source: wrap(`let value:Record<string,unknown>=JSON.parse("42") as Record<string,unknown>;`), targets: ['unknown'], ok: false, validation: true },
  'invalid-root-direct': { source: wrap(`let value:Record<string,unknown>=JSON.parse("42");`), targets: ['record'], ok: false, reconstruction: true },
  'typed-array-not-reconstructed': { source: wrap(`let value:number[]=JSON.parse("[1,2]") as number[];`), targets: ['unknown'], ok: false, validation: true },
  'record-string-not-reconstructed': { source: wrap(`let value:Record<string,string>=JSON.parse("{\\"name\\":1}") as Record<string,string>;`), targets: ['unknown'], ok: false, validation: true },
  'effect-order-failure-suppresses-sibling': { source: `class Row{name:string;}
    function before():string{console.log("before");return "{}";}
    function later():Row{console.log("WRONG later");return {name:"late"};}
    function take(a:Row,b:Row):void{console.log("WRONG call");}
    ${wrap('take(JSON.parse(before()) as Row,later());')}`, targets: ['unknown'], ok: false, stdout: 'before\n', validation: true },
  'malformed-json': { source: wrap(`let value:Record<string,unknown>=JSON.parse("{") as Record<string,unknown>;`), targets: ['unknown'], ok: false, syntax: true },
  'malformed-json-false-path': { source: `class Row{name:string;}${wrap('let value:Row=false?(JSON.parse("{") as Row):{name:"safe"};console.log(value.name);')}`,
    targets: ['unknown'], ok: true, stdout: 'safe\n' },
  'direct-nested-json-path': { source: `class Row{name:string;}${wrap('let row:Row=JSON.parse("{\\"name\\":1}");')}`,
    targets: [null], ok: false, reconstruction: true, diagnosticPath: '/name' },
  'never-invalid-position': { source: `function fail():never{throw {name:"STOP",message:"stop"};}${wrap('let value=fail();')}`, status: 1 },
  'void-invalid-position': { source: `function empty():void{}${wrap('let value=empty();')}`, status: 1 },
  'array-descriptor-invariance': { source: `function check(raw:unknown):void{let wrong=raw as string[];}${wrap('let values:number[]=[1];check(values);')}`, ok: false, validation: true },
  'record-descriptor-invariance': { source: `function check(raw:unknown):void{let wrong=raw as Record<string,unknown>;}${wrap('let values:Record<string,string>={name:"Ada"};check(values);')}`, ok: false, validation: true },
});
function run(command, args) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8', timeout: 120000, maxBuffer: 64 * 1024 * 1024 });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function artifacts(output) {
  if (!fs.existsSync(output)) return {};
  return Object.fromEntries(fs.readdirSync(output, { recursive: true }).sort()
    .filter(file => fs.statSync(path.join(output, file)).isFile()).map(file => [file, fs.readFileSync(path.join(output, file))]));
}
function save(name, side, files) {
  if (!process.env.ARKTS_ASSERTION_CONTEXT_EVIDENCE) return;
  for (const [file, value] of Object.entries(files)) {
    const target = path.join(process.env.ARKTS_ASSERTION_CONTEXT_EVIDENCE, name, side, file);
    fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, value);
  }
}
function type(value) {
  if (value instanceof types.TypeClass) return `class@${value.providerModule}:${value.name}`;
  if (value instanceof types.TypeArray) return `${value.readonly ? 'readonly-' : ''}array(${type(value.element)})`;
  if (value instanceof types.TypeNullable) return `nullable(${type(value.inner)},${value.admitsNull},${value.admitsUndefined})`;
  if (value instanceof types.TypeFunc) return `func(${value.paramTypes.map(type).join(',')})->${type(value.returnType)}:${value.isAsync}`;
  return TypeChecker.typeName(value);
}
const aliases = { ArrayTypeNode: 'ArrayType', FunctionTypeNode: 'FunctionType' };
const coordinate = node => `${aliases[node.constructor.name] || node.constructor.name}@${node.span.file}:${node.span.startScalarOffset}:${node.span.endScalarOffset}`;
function checkedFacts(modules) {
  const declarations = new Map(), lines = [];
  for (const module of modules) for (const [node, symbol] of module.checks.selections.declarations) declarations.set(symbol, node);
  for (const module of modules) {
    const checks = module.checks, prefix = module.module.path + '|';
    for (const [node, value] of checks.typeMap) lines.push(prefix + 'typeMap|' + coordinate(node) + '|' + type(value));
    for (const [node, value] of checks.exactClassDeclarations) lines.push(prefix + 'exactClassDeclarations|' + coordinate(node) + '|' + coordinate(declarations.get(value)));
    for (const [node, value] of checks.constructedClassDecls) lines.push(prefix + 'constructedClassDecls|' + coordinate(node) + '|' + coordinate(value));
    for (const [node, value] of checks.selections.intrinsics) lines.push(prefix + 'intrinsics|' + coordinate(node) + '|' + value.id);
    for (const [node, value] of checks.selections.typeTargets) lines.push(prefix + 'typeTargets|' + coordinate(node) + '|' + coordinate(declarations.get(value)));
    for (const [node, value] of checks.selections.resolvedAnnotations) lines.push(prefix + 'resolvedAnnotations|' + coordinate(node) + '|' + type(value));
  }
  return lines.sort();
}
function contract(op) {
  if (op.kind.name !== 'JSON_PARSE') return CanonicalJson.serializeText(canonical.toJson(op.contract));
  // Deliberately observe raw fields: do not repair the separate native canonicalizer gap.
  const c = op.contract;
  return { version: c.version, opKind: c.opKind.name, resultType: descriptor(c.resultType),
    operandTypes: c.operandTypes.map(descriptor), selector: c.selector === null ? null : canonical.selectorName(c.selector),
    payload: { jsonString: id(c.payload.jsonString), target: descriptor(c.payload.target) },
    failurePolicy: c.failurePolicy.name, referencedSemanticIds: c.referencedSemanticIds.map(id) };
}
function ir(units) {
  return units.flatMap(unit => unit.ops.map(op => {
    const block = unit.bodyTable.opBlocks.get(op.opId) || null, span = op.origin.span;
    return { module: unit.moduleId.path, opId: id(op.opId), result: id(op.result), operands: op.operands.map(id),
      contract: contract(op), parent: id(op.origin.parentOpId), anchor: id(op.origin.anchorId), originKind: op.origin.kind.name,
      block: id(block), blockIndex: block === null ? null : unit.bodyTable.blockOps.get(block).indexOf(op.opId),
      sourceId: op.origin.sourceId, span: [span.startLine, span.startColumn, span.endLine, span.endColumn, span.startScalarOffset, span.endScalarOffset] };
  }));
}
let adapter;
function oracle() {
  if (!adapter) {
    adapter = fs.mkdtempSync('/tmp/opencode/assertion-context-oracle-');
    const empty = path.join(adapter, 'empty'); fs.mkdirSync(empty);
    const result = run('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', classes, '-d', adapter,
      path.join(__dirname, 'test-tools/AssertionContextOracle.java')]);
    assert.equal(result.status, 0, result.stderr);
    process.once('exit', () => fs.rmSync(adapter, { recursive: true, force: true }));
  }
  return adapter + path.delimiter + classes;
}
function runtime(output) {
  return run(process.execPath, ['-e', `const entry=require(${JSON.stringify(path.join(output, 'main.js'))});
    const rt=require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
    rt.invokeAsyncExport(entry,'probe','number').then(value=>console.log(JSON.stringify(value))).catch(error=>{console.error(error);process.exitCode=1;});`]);
}
test('assertion operand restores both enclosing contexts even when checking throws', () => {
  const expectedType = {}, contextualClassDecl = {}, failure = Error('operand check failed');
  const checker = {
    expectedType, contextualClassDecl,
    checkWithoutContext: TypeChecker.prototype.checkWithoutContext,
    checkExpression(value) {
      assert.equal(value, operand);
      assert.equal(this.expectedType, null);
      assert.equal(this.contextualClassDecl, null);
      throw failure;
    },
  };
  const operand = {};
  assert.throws(() => TypeChecker.prototype.checkAssertion.call(checker, { value: operand }), error => error === failure);
  assert.strictEqual(checker.expectedType, expectedType);
  assert.strictEqual(checker.contextualClassDecl, contextualClassDecl);
});
for (const [name, fixture] of Object.entries(cases)) test('assertion context raw parity: ' + name, t => {
  const project = fs.mkdtempSync('/tmp/opencode/assertion-context-');
  t.after(() => fs.rmSync(project, { recursive: true, force: true }));
  const entry = path.join(project, 'src/main.deal'), output = path.join(project, 'out'), diagnostics = path.join(project, 'diagnostics.json');
  fs.mkdirSync(path.dirname(entry)); fs.writeFileSync(entry, fixture.source);
  for (const [file, source] of Object.entries(fixture.dependencies || {})) fs.writeFileSync(path.join(project, 'src', file), source);
  fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({ languageVersion: '1.6', backend: 'js', moduleRoots: ['src'] }));
  const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
  const expected = run('java', ['-cp', classes, 'deal.Main', ...args]);
  const expectedDiagnostics = fs.readFileSync(diagnostics), expectedArtifacts = artifacts(output);
  assert.equal(expected.status, fixture.status || 0, expected.stderr + expectedDiagnostics);
  const expectedRuntime = expected.status === 0 ? runtime(output) : null;
  save(name, 'jvm', { ...expectedArtifacts, 'source.deal': fixture.source, 'diagnostics.json': expectedDiagnostics, 'runtime.json': JSON.stringify(expectedRuntime) });
  fs.rmSync(output, { recursive: true, force: true }); fs.rmSync(diagnostics);
  const actual = run(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
  assert.equal(actual.status, expected.status, actual.stderr);
  assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics, 'raw diagnostics including invalid positions and invariance');
  assert.deepEqual(artifacts(output), expectedArtifacts, 'ALL raw JS/maps/runtime bytes');
  const actualRuntime = actual.status === 0 ? runtime(output) : null;
  save(name, 'native', { ...artifacts(output), 'diagnostics.json': fs.readFileSync(diagnostics), 'runtime.json': JSON.stringify(actualRuntime) });
  assert.deepEqual(actualRuntime, expectedRuntime, 'explicit exported probe execution and full raw failure/frame evidence');
  if (actual.status !== 0) return;
  if (!fixture.ok) {
    // The public bridge reifies Error fields and intentionally omits hidden path
    // metadata. Invoke the very same emitted callable to observe raw runtimeDiagnostic.
    const observe = () => run(process.execPath, ['-e', `const entry=require(${JSON.stringify(path.join(output, 'main.js'))});
      const rt=require(${JSON.stringify(path.join(output, 'deal/runtime.js'))});
      entry.probe.$f().then(()=>{throw Error('expected failure');}).catch(error=>console.log(rt.runtimeDiagnostic(error)));`]);
    const nativeDiagnostic = observe();
    fs.rmSync(output, { recursive: true });
    const rebuilt = run('java', ['-cp', classes, 'deal.Main', ...args]);
    assert.equal(rebuilt.status, 0, rebuilt.stderr);
    const frozenDiagnostic = observe();
    assert.deepEqual(nativeDiagnostic, frozenDiagnostic, 'raw runtimeDiagnostic including hidden paths and full frames');
    save(name, 'native', { 'runtime-diagnostic.json': JSON.stringify(nativeDiagnostic) });
    save(name, 'jvm', { 'runtime-diagnostic.json': JSON.stringify(frozenDiagnostic) });
    assert.equal(nativeDiagnostic.status, 0, nativeDiagnostic.stderr);
    const diagnostic = JSON.parse(nativeDiagnostic.stdout.trim().split('\n').pop()).runtime;
    if (fixture.validation) { assert.equal(diagnostic.validationPath, ''); assert.equal(diagnostic.jsonPath, undefined); }
    if (fixture.reconstruction) { assert.equal(diagnostic.jsonPath, fixture.diagnosticPath || ''); assert.equal(diagnostic.validationPath, undefined); }
  }
  assert.equal(actualRuntime.status, 0, actualRuntime.stderr);
  const lines = actualRuntime.stdout.trimEnd().split('\n'), result = JSON.parse(lines.pop());
  assert.equal(lines.join('\n') + (lines.length ? '\n' : ''), fixture.stdout || '');
  assert.equal(result.$ok, fixture.ok, JSON.stringify(result));
  if (fixture.ok) assert.equal(result.$value, 7);
  if (fixture.validation) {
    assert.match(result.$error.frames, /assertType/);
    assert.doesNotMatch(JSON.stringify(result), /jsonPath/);
    assert.equal(result.$error.validationPath, undefined, 'frozen root assertion does not publish a nested validation path');
  }
  if (fixture.reconstruction) {
    assert.match(result.$error.frames, /jsonDecode/);
    assert.doesNotMatch(result.$error.frames, /assertType/);
    assert.equal(result.$error.jsonPath, undefined, 'frozen root decode does not publish a nested JSON path');
  }
  if (fixture.syntax) { assert.equal(result.$error.name, 'E8001'); assert.match(result.$error.message, /JSON parse error/); }
  const frozen = run('java', ['-cp', oracle(), 'deal.arkts.test.AssertionContextOracle', entry, output]);
  assert.equal(frozen.status, 0, frozen.stderr);
  save(name, 'jvm', { 'facts-and-ir.jsonl': frozen.stdout });
  const [expectedFacts, ...expectedIR] = frozen.stdout.trim().split('\n').map(line => JSON.parse(line));
  const modules = [], units = [], build = ModuleLowerer.prototype.buildUnit, emit = JsEmitterSession.prototype.emit;
  let before;
  ModuleLowerer.prototype.buildUnit = function (...args) { modules.push(this); const unit = build.apply(this, args); units.push(unit); return unit; };
  JsEmitterSession.prototype.emit = function () { before = ir(units); return emit.call(this); };
  try { const report = JSON.parse(compileProjectJson(JSON.stringify(projectInput(entry, output)))); assert.equal(report.internalError, null); assert.ok(report.modules); }
  finally { ModuleLowerer.prototype.buildUnit = build; JsEmitterSession.prototype.emit = emit; }
  const facts = checkedFacts(modules), rows = ir(units);
  save(name, 'jvm', { 'facts-and-ir.jsonl': frozen.stdout });
  save(name, 'native', { 'checked-facts.json': JSON.stringify(facts, null, 2), 'raw-ir.json': JSON.stringify(rows, null, 2) });
  assert.deepEqual(facts, expectedFacts, 'raw checked types, exact nominal providers and selected facts');
  assert.deepEqual(rows, before, 'emission does not mutate raw contracts or ownership');
  assert.deepEqual(rows, expectedIR, 'all raw IR fields (JSON_PARSE payload observed without canonicalizing)');
  if (fixture.targets) {
    const targets = rows.filter(row => row.contract.opKind === 'JSON_PARSE').map(row => row.contract.payload.target);
    assert.equal(targets.length, fixture.targets.length);
    fixture.targets.forEach((target, i) => target === null ? assert.notEqual(targets[i], 'unknown') : assert.equal(targets[i], target));
  }
});
