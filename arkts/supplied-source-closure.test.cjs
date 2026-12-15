const assert = require('node:assert/strict');
const test = require('node:test');
require('./host-loader.cjs');
const ast = require('./src/ast/nodes.ets');
const symbols = require('./src/checker/symbols.ets');
const { SuppliedSourceClosure } = require('./src/project/supplied-source-closure.ets');

const leftProvider = `export class Row { value: number; }
`;
const rightProvider = `export class Row { value: string; }
export function read(row: Row): string { return row.value; }
`;
const appSource = `import * as chosen from "host/row";
class Local { row: chosen.Row; }
export function readLocal(local: Local, input: number): string {
  let count = Math.floor(input);
  let result = local.row.value;
  { let result = "inner"; result = "changed"; }
  return chosen.read(local.row) + result + String(count);
}
`;

function cleanClosure() {
  const sources = new Map([
    ['app.deal', appSource],
    ['providers/left.deal', leftProvider],
    ['providers/right.deal', rightProvider],
  ]);
  const targets = new Map([
    ['app.deal', new Map([['host/row', 'providers/right.deal']])],
    ['providers/left.deal', new Map()],
    ['providers/right.deal', new Map()],
  ]);
  const result = SuppliedSourceClosure.check(sources, targets);
  assert.deepEqual(result.diagnostics, []);
  assert.ok(result.closure);
  return { result, closure: result.closure, sources, targets };
}

function findOccurrence(closure, module, kind, node) {
  return closure.occurrencesOf(module).filter(item => item.kind === kind && item.node === node);
}

test('clean closure preserves exact explicit source/imports, original AST/check results and symbol identity', () => {
  const { closure, sources, targets } = cleanClosure();
  assert.deepEqual(closure.modulePaths(), ['app.deal', 'providers/left.deal', 'providers/right.deal']);
  assert.equal(closure.sourceOf('app.deal'), appSource);
  assert.deepEqual([...closure.importsOf('app.deal')], [['host/row', 'providers/right.deal']]);
  assert.equal(closure.moduleOf('app.deal').importTarget('host/row'), 'providers/right.deal');
  assert.equal(closure.moduleOf('app.deal').importTarget('missing'), null);
  assert.deepEqual([...closure.importsOf('providers/left.deal')], []);
  assert.equal(closure.moduleOf('providers/left.deal').program.statements.length, 1);

  // Neither caller inventories nor published import-map copies can redirect a checked edge.
  sources.clear();
  targets.get('app.deal').clear();
  targets.clear();
  closure.importsOf('app.deal').clear();
  closure.moduleOf('app.deal').imports.set('host/row', 'providers/left.deal');
  assert.equal(closure.sourceOf('app.deal'), appSource);
  assert.equal(closure.moduleOf('app.deal').importTarget('host/row'), 'providers/right.deal');
  assert.deepEqual([...closure.importsOf('app.deal')], [['host/row', 'providers/right.deal']]);

  const appProgram = closure.programOf('app.deal');
  const appChecked = closure.checkedResultOf('app.deal');
  assert.equal(appProgram, closure.moduleOf('app.deal').program);
  assert.equal(appChecked, closure.moduleOf('app.deal').checked);
  assert.equal(closure.programOf('providers/right.deal'), closure.moduleOf('providers/right.deal').program);

  const importDecl = appProgram.statements[0];
  assert.ok(importDecl instanceof ast.ImportDeclaration);
  const localClass = appProgram.statements[1];
  assert.ok(localClass instanceof ast.ClassDeclaration);
  const exported = appProgram.statements[2];
  assert.ok(exported instanceof ast.ExportDeclaration);
  const fn = exported.declaration;
  assert.ok(fn instanceof ast.FunctionDeclaration);

  const importSymbol = closure.declarationSymbol('app.deal', importDecl);
  assert.ok(importSymbol instanceof symbols.ModuleSymbol);
  const localSymbol = closure.declarationSymbol('app.deal', localClass);
  assert.ok(localSymbol instanceof symbols.ClassSymbol);
  assert.equal(closure.declarationSymbol('app.deal', fn), appChecked.symbolTable.resolve('readLocal'));
  assert.equal(closure.declarationNodeOf(appChecked.symbolTable.resolve('readLocal')), fn);

  const readLocal = closure.declarationSymbol('app.deal', fn);
  assert.ok(readLocal instanceof symbols.FunctionSymbol);
  assert.equal(readLocal.declaration, fn);

  const rightProgram = closure.programOf('providers/right.deal');
  const rightFn = rightProgram.statements[1].declaration;
  assert.ok(rightFn instanceof ast.FunctionDeclaration);
  const rightSymbol = closure.declarationSymbol('providers/right.deal', rightFn);
  assert.ok(rightSymbol instanceof symbols.FunctionSymbol);
  assert.equal(closure.declarationNodeOf(rightSymbol), rightFn);
  assert.equal(closure.declarationNodeOf(readLocal), fn);

  const leftProgram = closure.programOf('providers/left.deal');
  const leftClass = leftProgram.statements[0].declaration;
  assert.ok(leftClass instanceof ast.ClassDeclaration);
  const leftRow = closure.declarationSymbol('providers/left.deal', leftClass);
  const rightRow = closure.declarationSymbol('providers/right.deal', rightProgram.statements[0].declaration);
  assert.ok(leftRow instanceof symbols.ClassSymbol && rightRow instanceof symbols.ClassSymbol);
  assert.notEqual(leftRow, rightRow);
  assert.equal(leftRow.name(), 'Row');
  assert.equal(rightRow.name(), 'Row');

  // Find the return expression's AST nodes and prove the occurrence maps retain them by identity.
  const body = fn.body.statements;
  assert.ok(body[0] instanceof ast.VariableDeclaration);
  assert.ok(body[1] instanceof ast.VariableDeclaration);
  assert.ok(body[2] instanceof ast.Block);
  assert.ok(body[3] instanceof ast.ReturnStatement);
  const countInit = body[0].initializer;
  assert.ok(countInit instanceof ast.CallExpr);
  const innerBlock = body[2];
  assert.ok(innerBlock.statements[0] instanceof ast.VariableDeclaration);
  const innerResult = innerBlock.statements[0];
  const assignment = innerBlock.statements[1];
  assert.ok(assignment instanceof ast.ExpressionStatement);
  assert.ok(assignment.expr instanceof ast.AssignmentExpr);
  assert.ok(assignment.expr.target instanceof ast.IdentifierExpr);
  const innerReference = assignment.expr.target;
  const outerResultDecl = body[1];
  const outerReference = body[3].expr;
  assert.ok(outerReference instanceof ast.BinaryExpr);

  const outerDeclSymbol = closure.declarationSymbol('app.deal', outerResultDecl);
  const innerDeclSymbol = closure.declarationSymbol('app.deal', innerResult);
  assert.ok(outerDeclSymbol instanceof symbols.VariableSymbol);
  assert.ok(innerDeclSymbol instanceof symbols.VariableSymbol);
  assert.notEqual(outerDeclSymbol, innerDeclSymbol);
  assert.equal(closure.identifierSymbol('app.deal', innerReference), innerDeclSymbol);
  assert.notEqual(closure.identifierSymbol('app.deal', innerReference), outerDeclSymbol);
  assert.ok(outerReference instanceof ast.BinaryExpr);
  assert.ok(outerReference.left instanceof ast.BinaryExpr);
  const outerRefNode = outerReference.left.right;
  assert.ok(outerRefNode instanceof ast.IdentifierExpr);
  assert.equal(closure.identifierSymbol('app.deal', outerRefNode), outerDeclSymbol);
  assert.equal(closure.declarationNodeOf(innerDeclSymbol), innerResult);

  const countCall = countInit;
  const mathMember = countCall.callee;
  assert.ok(mathMember instanceof ast.MemberAccessExpr);
  const intrinsic = findOccurrence(closure, 'app.deal', 'intrinsic', countCall);
  assert.equal(intrinsic.length, 1);
  assert.equal(intrinsic[0].target.id, 'Math.floor');
  assert.equal(intrinsic[0].node, countInit);

  const returnCall = outerReference.left.left;
  assert.ok(returnCall instanceof ast.CallExpr);
  const chosenMember = returnCall.callee;
  assert.ok(chosenMember instanceof ast.MemberAccessExpr);
  assert.ok(chosenMember.obj instanceof ast.IdentifierExpr);
  assert.equal(closure.declarationSymbol('app.deal', importDecl), importSymbol);
  const memberOccurrences = findOccurrence(closure, 'app.deal', 'member', chosenMember);
  assert.equal(memberOccurrences.length, 1);
  assert.equal(memberOccurrences[0].target, rightSymbol);
  assert.equal(memberOccurrences[0].node, chosenMember);
  const calleeOccurrences = findOccurrence(closure, 'app.deal', 'callee', returnCall);
  assert.equal(calleeOccurrences.length, 1);
  assert.equal(calleeOccurrences[0].target, rightSymbol);
  assert.ok(closure.occurrencesTargeting(rightSymbol).some(item => item.node === rightFn && item.kind === 'declaration'));
  assert.ok(closure.occurrencesTargeting(rightSymbol).some(item => item.node === chosenMember && item.kind === 'member'));
  assert.ok(closure.occurrencesTargeting(rightSymbol).some(item => item.node === returnCall && item.kind === 'callee'));
  assert.equal(closure.declarationNodeOf(rightSymbol), rightFn);

  const fieldAnnotation = localClass.fields[0].type;
  assert.ok(fieldAnnotation instanceof ast.QualifiedType);
  const namespaceOccurrences = findOccurrence(closure, 'app.deal', 'namespace', fieldAnnotation);
  assert.equal(namespaceOccurrences.length, 1);
  assert.equal(namespaceOccurrences[0].target, importSymbol);
  const typeOccurrences = findOccurrence(closure, 'app.deal', 'type', fieldAnnotation);
  assert.equal(typeOccurrences.length, 1);
  assert.equal(typeOccurrences[0].target, rightRow);
  const annotationOccurrences = findOccurrence(closure, 'app.deal', 'annotation', fieldAnnotation);
  assert.equal(annotationOccurrences.length, 1);
  assert.equal(annotationOccurrences[0].target.name, 'Row');
  assert.equal(annotationOccurrences[0].target.providerModule, 'providers/right.deal');

  const fieldUse = body[1].initializer;
  assert.ok(fieldUse instanceof ast.MemberAccessExpr);
  assert.ok(fieldUse.obj instanceof ast.MemberAccessExpr);
  assert.ok(fieldUse.obj.obj instanceof ast.IdentifierExpr);
  const fieldOccurrences = findOccurrence(closure, 'app.deal', 'member', fieldUse);
  assert.equal(fieldOccurrences.length, 1);
  assert.ok(fieldOccurrences[0].target instanceof ast.ClassField);
  const rightField = rightProgram.statements[0].declaration.fields[0];
  assert.equal(fieldOccurrences[0].target, rightField);
  // The field selection is exact; the raw index does not synthesize field bindings.
  assert.ok(closure.occurrencesTargeting(rightField).includes(fieldOccurrences[0]));
  assert.ok(closure.occurrencesTargeting(rightField).every(item => item.kind === 'member'));
  assert.equal(closure.identifierSymbol('app.deal', fieldUse.obj.obj),
    closure.declarationSymbol('app.deal', fn.params[0]));
  assert.equal(closure.identifierSymbol('app.deal', fieldUse.obj.obj).isParameter, true);
  const localField = fieldUse.obj;
  const localFieldOccurrences = findOccurrence(closure, 'app.deal', 'member', localField);
  assert.equal(localFieldOccurrences.length, 1);
  assert.ok(localFieldOccurrences[0].target instanceof ast.ClassField);
  assert.equal(localFieldOccurrences[0].target.name, 'row');
  assert.equal(localFieldOccurrences[0].target.span.file, 'app.deal');
  assert.equal(findOccurrence(closure, 'app.deal', 'member', returnCall.args[0]).length, 1);
  assert.equal(findOccurrence(closure, 'app.deal', 'member', returnCall.args[0])[0].target, localFieldOccurrences[0].target);

  // A foreign node is not silently resolved through a name or span lookup.
  assert.equal(closure.declarationSymbol('app.deal', chosenMember), null);
  assert.equal(closure.identifierSymbol('app.deal', chosenMember), null);
  assert.ok(closure.occurrencesTargeting(localSymbol).some(item => item.kind === 'declaration' && item.node === localClass));
});

test('parenthesized expressions retain an authored envelope separate from the binding occurrence', () => {
  const file = 'app.deal';
  const authored = '((/* keep */ value))';
  const source = `export function keep(value: number): number { return ${authored}; }`;
  const result = SuppliedSourceClosure.check(new Map([[file, source]]), new Map([[file, new Map()]]));
  assert.deepEqual(result.diagnostics, []);
  assert.ok(result.closure);
  const unit = result.closure.moduleOf(file);
  const fn = unit.program.statements[0].declaration;
  const read = fn.body.statements[0].expr;
  const [occurrence] = findOccurrence(result.closure, file, 'identifier', read);
  assert.equal(occurrence.target, result.closure.declarationSymbol(file, fn.params[0]));
  assert.equal(occurrence.span, read.span);
  const slice = span => source.slice(span.startScalarOffset, span.endScalarOffset);
  assert.equal(slice(occurrence.span), 'value');
  assert.equal(slice(unit.expressionEnvelope(read)), authored);
  assert.equal(unit.expressionEnvelope(new ast.IdentifierExpr(read.span, read.name)), read.span);
});

test('clean declaration closure is retained with original declaration AST/check results', () => {
  const sources = new Map([
    ['app.deal', `import * as cap from "host/cap";
export function use(value: cap.Row): number { return value.value; }
`],
    ['cap.d.deal', 'export class Row { value: number; }\n'],
  ]);
  const targets = new Map([
    ['app.deal', new Map([['host/cap', 'cap.d.deal']])],
    ['cap.d.deal', new Map()],
  ]);
  const result = SuppliedSourceClosure.check(sources, targets);
  assert.deepEqual(result.diagnostics, []);
  assert.ok(result.closure);
  const declarationProgram = result.closure.programOf('cap.d.deal');
  const declaration = declarationProgram.statements[0].declaration;
  assert.ok(declaration instanceof ast.ClassDeclaration);
  const symbol = result.closure.declarationSymbol('cap.d.deal', declaration);
  assert.ok(symbol instanceof symbols.ClassSymbol);
  assert.equal(result.closure.declarationNodeOf(symbol), declaration);
  const useFn = result.closure.programOf('app.deal').statements[1].declaration;
  const useSymbol = result.closure.declarationSymbol('app.deal', useFn);
  assert.ok(useSymbol instanceof symbols.FunctionSymbol);
  assert.equal(useSymbol.funcType.paramTypes[0].providerModule, 'cap.d.deal');
});

test('missing import selection and absent provider fail closed with checker evidence', () => {
  const sources = new Map([
    ['app.deal', `import * as missing from "host/missing";
export function use(): number { return 1; }
`],
  ]);
  const missingSelection = SuppliedSourceClosure.check(
    sources, new Map([['app.deal', new Map()]]));
  assert.equal(missingSelection.closure, null);
  assert.equal(missingSelection.diagnostics[0].code, 'E2003');
  assert.equal(missingSelection.diagnostics[0].range.file, 'app.deal');
  assert.equal(missingSelection.diagnostics[0].range.startScalarOffset, 0);

  const absentProvider = SuppliedSourceClosure.check(
    sources, new Map([['app.deal', new Map([['host/missing', 'absent.deal']])]]));
  assert.equal(absentProvider.closure, null);
  assert.equal(absentProvider.diagnostics[0].code, 'E2003');

  const stdlib = SuppliedSourceClosure.check(new Map([
    ['app.deal', `import * as math from "std/math";
export function use(): number { return math.floor(1); }
`],
  ]), new Map([['app.deal', new Map()]]));
  assert.equal(stdlib.closure, null);
  assert.equal(stdlib.diagnostics[0].code, 'E2003');
});

test('diagnostics preserve producer facts notes ranges and deterministic order', () => {
  const duplicate = SuppliedSourceClosure.check(new Map([
    ['app.deal', 'export class State { tick: number; tick?: number; }\n'],
  ]), new Map([['app.deal', new Map()]]));
  assert.equal(duplicate.closure, null);
  assert.equal(duplicate.diagnostics.length, 1);
  const diagnostic = duplicate.diagnostics[0];
  assert.equal(diagnostic.code, 'E2002');
  assert.equal(diagnostic.facts.reason, 'declaration.duplicate-field');
  assert.equal(diagnostic.facts.operation, 'declare.field');
  assert.equal(diagnostic.notes.length, 1);
  assert.equal(diagnostic.notes[0].message, 'Previous field declaration');
  assert.equal(diagnostic.notes[0].range.startColumn, 22);
  assert.equal(diagnostic.range.file, 'app.deal');

  const executableDeclaration = SuppliedSourceClosure.check(new Map([
    ['app.deal', 'export class State {}\n'],
    ['cap/invalid.d.deal', 'export function read(): number { return 7; }\n'],
  ]), new Map([
    ['app.deal', new Map()],
    ['cap/invalid.d.deal', new Map()],
  ]));
  assert.equal(executableDeclaration.closure, null);
  assert.equal(executableDeclaration.diagnostics[0].code, 'E7001');
  assert.equal(executableDeclaration.diagnostics[0].range.file, 'cap/invalid.d.deal');

  const syntax = SuppliedSourceClosure.check(new Map([
    ['app.deal', 'export function use(): number { return 1 + ; }\n'],
  ]), new Map([['app.deal', new Map()]]));
  assert.equal(syntax.closure, null);
  assert.equal(syntax.diagnostics[0].code, 'E1037');
  assert.equal(syntax.diagnostics[0].range.file, 'app.deal');

  const cycle = SuppliedSourceClosure.check(new Map([
    ['a.deal', 'import * as b from "./b";\nexport class A {}\n'],
    ['b.d.deal', 'import * as a from "./a";\nexport class B {}\n'],
  ]), new Map([
    ['a.deal', new Map([['./b', 'b.d.deal']])],
    ['b.d.deal', new Map([['./a', 'a.deal']])],
  ]));
  assert.equal(cycle.closure, null);
  assert.equal(cycle.diagnostics[0].code, 'E2005');
  assert.equal(cycle.diagnostics[0].facts.reason, 'module.import-cycle');
  assert.ok(cycle.diagnostics[0].facts.cycle !== null);

  const multipleSources = new Map([
    ['app.deal', `export function use(): number {
  let first = missingOne;
  return missingTwo;
}
`],
  ]);
  const multiple = SuppliedSourceClosure.check(multipleSources, new Map([['app.deal', new Map()]]));
  assert.equal(multiple.closure, null);
  assert.ok(multiple.diagnostics.length >= 2);
  assert.equal(multiple.diagnostics.every(item => item.code === 'E2001'), true);
  assert.equal(multiple.diagnostics.every(item => item.facts.reason === 'name.unresolved'), true);
  const repeated = SuppliedSourceClosure.check(multipleSources, new Map([['app.deal', new Map()]]));
  assert.deepEqual(repeated.diagnostics.map(item => item.code + ':' + item.range.startScalarOffset),
    multiple.diagnostics.map(item => item.code + ':' + item.range.startScalarOffset));
});

test('a recovered import does not turn its syntax diagnostic into an inventory exception', () => {
  const file = 'app.deal';
  const sources = new Map([
    [file, 'import * as api from ;\nexport class State {}\n'],
    ['api.d.deal', 'export function read(): number;\n'],
  ]);
  const targets = new Map([
    [file, new Map([['host/api', 'api.d.deal']])],
    ['api.d.deal', new Map()],
  ]);
  const result = SuppliedSourceClosure.check(sources, targets);
  assert.equal(result.closure, null);
  assert.equal(result.diagnostics[0].code, 'E1023');
  assert.equal(result.diagnostics[0].range.file, file);
  assert.equal(result.diagnostics[0].range.startScalarOffset, sources.get(file).indexOf(';'));

  targets.get(file).set('host/api', 7);
  assert.throws(() => SuppliedSourceClosure.check(sources, targets), /Invalid supplied import target/);
});

test('checked-source exit stops at the first failing module in dependency order', () => {
  const sources = new Map([
    ['z-provider.deal', 'export function read(): number { return badProvider; }'],
    ['a-consumer.deal', 'import * as provider from "./provider";\nexport function read(): number { return badConsumer; }'],
    ['zz-independent.deal', 'export function read(): number { return badIndependent; }'],
  ]);
  const targets = new Map([
    ['a-consumer.deal', new Map([['./provider', 'z-provider.deal']])],
    ['z-provider.deal', new Map()],
    ['zz-independent.deal', new Map()],
  ]);
  const result = SuppliedSourceClosure.check(sources, targets);
  assert.equal(result.closure, null);
  assert.deepEqual(result.diagnostics.map(item => [item.range.file, item.code]), [['z-provider.deal', 'E2001']]);
});

test('malformed or unsupported inventories fail closed before publishing a closure', () => {
  assert.throws(() => SuppliedSourceClosure.check(new Map(), new Map()), /No supplied source units/);
  assert.throws(() => SuppliedSourceClosure.check(
    new Map([['app.txt', 'export class State {}\n']]),
    new Map([['app.txt', new Map()]])), /Invalid supplied source/);
  assert.throws(() => SuppliedSourceClosure.check(
    new Map([['app.deal', 'export class State {}\n']]), new Map()),
    /Missing supplied import inventory/);
  assert.throws(() => SuppliedSourceClosure.check(
    new Map([['app.deal', 'export class State {}\n']]),
    new Map([['app.deal', new Map()], ['extra.deal', new Map()]])),
    /Unknown supplied import inventory/);
  assert.throws(() => SuppliedSourceClosure.check(
    new Map([['app.deal', 'export class State {}\n']]),
    new Map([['app.deal', new Map([['host/unused', 'app.deal']])]])),
    /Unknown supplied import selection/);
  assert.throws(() => SuppliedSourceClosure.check(
    new Map([['app.deal', 7]]),
    new Map([['app.deal', new Map()]])),
    /Invalid supplied source/);
  assert.throws(() => SuppliedSourceClosure.check(
    new Map([['app.deal', 'export class State {}\n']]),
    new Map([['app.deal', new Map([['host/x', 3]])]])),
    /Invalid supplied import target/);
  assert.throws(() => SuppliedSourceClosure.check(
    new Map([['app.deal', `import * as a from "host/a";
export class State {}
`]]),
    new Map([['app.deal', new Map([['host/a', 3]])]])),
    /Invalid supplied import target/);
});
