// Compilation orchestrator — mirrors deal.module.CompilationOrchestrator for
// the js backend. Until the later phases land, the entry exposes the lexer and
// parser through the deterministic dump contracts (lexDump/parseDump) and
// reports the milestone gap for full compiles.

import {
  Span, StatementNode, ExpressionNode, TypeNode, Block, ClassField, ClassDeclaration,
  Parameter, FunctionDeclaration, VariableDeclaration, ReturnStatement, ElseIfBranch,
  ElseBlockBranch, IfStatement, WhileStatement, ForStatement, ForOfStatement, BreakStatement,
  ContinueStatement, ExpressionStatement, ImportDeclaration, ExportDeclaration,
  DeleteStatement, TryStatement, ThrowStatement, LiteralExpr, IdentifierExpr, BinaryExpr,
  UnaryExpr, AssertionExpr, InstanceofExpr, CallExpr, OptionalGuardExpr, OptionalChainExpr, MemberAccessExpr, IndexExpr,
  ArrayLiteralExpr, ObjectLiteralExpr, FunctionExpr, HasExpr, AssignmentExpr,
  TemplateLiteralExpr, AwaitExpression, NamedType, ArrayTypeNode, NullableType, FunctionTypeParam,
  FunctionTypeNode, QualifiedType, Property, ProgramNode, NullLiteral, BooleanLiteral,
  NumberLiteral, StringLiteral
} from './ast/nodes';
import { CompileOptions } from './options';
import { CompilerDiagnostic } from './diagnostics/compiler-diagnostic';
import { DiagnosticRange } from './diagnostics/range';
import { CompilerDirective } from './lexer/compiler-directive';
import { LexResult } from './lexer/lex-result';
import { Lexer } from './lexer/lexer';
import { Token } from './lexer/token';
import { ParseResult, Parser } from './parser/parser';
import { checkSource, checkSourceWithHostDecls, StdlibStubResolver } from './checker/checker-driver';
import { NameResolver } from './checker/name-resolver';
import { TypeChecker } from './checker/type-checker';
import { CheckResult } from './checker/check-result';
// Lowering surface — imported so the whole semantic layer participates in the
// compile graph (the walker is the next milestone phase).
import { ModuleLowerer } from './semantic/module-lowerer';
import { CheckedModuleInput, CheckedModuleKind } from './semantic/checked-input';
import { ContractSnapshotCanonicalizer } from './semantic/ir/contract-canonicalizer';
import { FunctionBindingRegistry } from './semantic/function-binding-registry';
import { ComparisonSelectorLowering } from './semantic/comparison-selector-lowering';
import { ContainerPayloadDescriptors } from './semantic/container-payload-descriptors';
import { SemanticIdAllocator } from './semantic/ir/id-allocator';
import { LoweredModuleUnit } from './semantic/ir/lowered-module-unit';
import { RuntimeDescriptor } from './semantic/ir/runtime-descriptor';
import { CanonicalJson } from './semantic/ir/canonical-json';
import { JavaDouble } from './backend/java-double';
import {
  JsEmissionInput, JsProjectEmission, JsModuleArtifact, JsSourceFile, emitProductionProject
} from './backend/js-emitter';

export function compile(options: CompileOptions): number {
  console.error('DEAL_ARKTS not implemented: the js-backend port has only the frontend phases yet (see arkts/MILESTONE.md)');
  console.error('entry=' + options.entryPath);
  return 2;
}

// One record per line, pipe-separated, with a minimal shared escaper so the
// JVM and ArkTS dumps are byte-identical. Backslash, pipe, CR and LF escape.
function escapeDump(text: string): string {
  let out = '';
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    if (c === 0x5C) {
      out += '\\\\';
    } else if (c === 0x7C) {
      out += '\\|';
    } else if (c === 0x0A) {
      out += '\\n';
    } else if (c === 0x0D) {
      out += '\\r';
    } else if (c >= 0xd800 && c <= 0xdbff && i + 1 < text.length
        && text.charCodeAt(i + 1) >= 0xdc00 && text.charCodeAt(i + 1) <= 0xdfff) {
      out += text.substring(i, i + 2);
      i++;
    } else if (c >= 0xd800 && c <= 0xdfff) {
      // JVM dump printers encode lone UTF-16 units with the UTF-8 encoder's
      // default '?' replacement. Structured diagnostic JSON escapes them instead.
      out += '?';
    } else {
      out += String.fromCharCode(c);
    }
  }
  return out;
}

function dumpRange(range: DiagnosticRange): string {
  return range.startLine + '|' + range.startColumn + '|' + range.endLine + '|'
    + range.endColumn + '|' + range.startScalarOffset + '|' + range.endScalarOffset
    + '|' + range.scalarLength + '|' + range.origin.name;
}

function dumpDiagnostic(d: CompilerDiagnostic): string[] {
  const lines: string[] = [];
  lines.push('D|' + d.severity + '|' + d.code + '|' + escapeDump(d.message) + '|' + dumpRange(d.range));
  for (let i = 0; i < d.notes.length; i++) {
    const note = d.notes[i];
    if (note.range === null) {
      lines.push('N|' + escapeDump(note.message) + '|-');
    } else {
      lines.push('N|' + escapeDump(note.message) + '|' + dumpRange(note.range as DiagnosticRange));
    }
  }
  return lines;
}

function dumpToken(t: Token): string {
  return 'T|' + t.type.name + '|' + escapeDump(t.lexeme) + '|' + t.line + '|' + t.column
    + '|' + t.length + '|' + t.startScalarOffset + '|' + t.scalarLength;
}

function dumpDirective(e: CompilerDirective): string {
  const directiveName = e.name;
  const name = directiveName === null ? '-' : directiveName.text;
  const anchorToken = e.declarationAnchorTokenIndex;
  const anchor = anchorToken === null ? '-' : String(anchorToken);
  return 'V|' + e.eventIndex + '|' + name + '|' + escapeDump(e.rawArgument) + '|'
    + escapeDump(e.trimmedArgument) + '|' + e.precedingNonCommentTokenCount + '|' + anchor;
}

// Deterministic lexer dump: one record per line; the JVM-side dump tool
// (tools/LexerDumpMain.java) emits the identical shape for byte-parity checks.
export function lexDump(source: string, file: string): string {
  const lexer = new Lexer(source, file, false, true);
  const result: LexResult = lexer.tokenize();
  const lines: string[] = [];
  for (let i = 0; i < result.tokens.length; i++) {
    lines.push(dumpToken(result.tokens[i]));
  }
  for (let i = 0; i < result.diagnostics.length; i++) {
    const d = dumpDiagnostic(result.diagnostics[i]);
    for (let j = 0; j < d.length; j++) {
      lines.push(d[j]);
    }
  }
  for (let i = 0; i < result.directiveEvents.length; i++) {
    lines.push(dumpDirective(result.directiveEvents[i]));
  }
  return lines.join('\n');
}

// =========================================================================
// AST dump (s-expression; the JVM ParserDumpMain emits the identical shape)
// =========================================================================

function spanText(sp: Span): string {
  return '@' + sp.startLine + ':' + sp.startColumn + '-' + sp.endLine + ':' + sp.endColumn
    + '/' + sp.startScalarOffset + '-' + sp.endScalarOffset;
}

// ParserDumpMain preserves plain small integral values, even where the
// emitter's Double.toString uses scientific notation; other values use Java rendering.
function formatDouble(value: number): string {
  if (Number.isNaN(value)) {
    return 'NaN';
  }
  if (!Number.isFinite(value)) {
    return value > 0 ? 'Infinity' : '-Infinity';
  }
  if (value === Math.trunc(value) && Math.abs(value) < 1e15) {
    return String(Math.trunc(value)) + '.0';
  }
  return JavaDouble.toString(value);
}

function escapeSexpr(text: string): string {
  let out = '';
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    if (c === 0x5C) {
      out += '\\\\';
    } else if (c === 0x22) {
      out += '\\"';
    } else if (c === 0x0A) {
      out += '\\n';
    } else if (c === 0x0D) {
      out += '\\r';
    } else {
      out += String.fromCharCode(c);
    }
  }
  return out;
}

function dumpType(type: TypeNode | null): string {
  if (type instanceof NamedType) {
    return '(NamedType' + spanText(type.span) + ' ' + type.name + ')';
  }
  if (type instanceof ArrayTypeNode) {
    return '(ArrayType' + spanText(type.span) + (type.readonly ? ' readonly=true' : '')
      + ' ' + dumpType(type.elementType) + ')';
  }
  if (type instanceof NullableType) {
    return '(NullableType' + spanText(type.span) + ' ' + dumpType(type.innerType)
      + ' undef=' + (type.undefinedMember ? 'true' : 'false') + ')';
  }
  if (type instanceof FunctionTypeNode) {
    let out = '(FunctionType' + spanText(type.span);
    for (let i = 0; i < type.params.length; i++) {
      const p = type.params[i];
      out += ' (Param' + spanText(p.span) + ' ' + p.name + ' ' + dumpType(p.type) + ')';
    }
    out += ' ' + dumpType(type.returnType) + ' async=' + (type.isAsync ? 'true' : 'false') + ')';
    return out;
  }
  if (type instanceof QualifiedType) {
    return '(QualifiedType' + spanText(type.span) + ' ' + type.moduleName + '.' + type.typeName + ')';
  }
  return '(Type?)';
}

function dumpExpr(expr: ExpressionNode): string {
  if (expr instanceof LiteralExpr) {
    const v = expr.value;
    let valueText: string;
    if (v instanceof NullLiteral) {
      valueText = 'null';
    } else if (v instanceof BooleanLiteral) {
      valueText = v.value ? 'true' : 'false';
    } else if (v instanceof NumberLiteral) {
      valueText = formatDouble(v.value);
    } else {
      valueText = '"' + escapeSexpr((v as StringLiteral).value) + '"';
    }
    return '(Literal' + spanText(expr.span) + ' ' + valueText + ')';
  }
  if (expr instanceof IdentifierExpr) {
    return '(Ident' + spanText(expr.span) + ' ' + expr.name + ')';
  }
  if (expr instanceof BinaryExpr) {
    return '(Bin' + spanText(expr.span) + ' ' + expr.op.name + ' '
      + dumpExpr(expr.left) + ' ' + dumpExpr(expr.right) + ')';
  }
  if (expr instanceof UnaryExpr) {
    return '(Un' + spanText(expr.span) + ' ' + expr.op.name + ' ' + dumpExpr(expr.expr) + ')';
  }
  if (expr instanceof AssertionExpr) {
    return '(As' + spanText(expr.span) + ' ' + dumpExpr(expr.value) + ' ' + dumpType(expr.target) + ')';
  }
  if (expr instanceof InstanceofExpr) {
    return '(Instanceof' + spanText(expr.span) + ' ' + dumpExpr(expr.value) + ' ' + dumpType(expr.target) + ')';
  }
  if (expr instanceof CallExpr) {
    let out = '(Call' + spanText(expr.span) + ' ' + dumpExpr(expr.callee);
    for (let i = 0; i < expr.args.length; i++) {
      out += ' ' + dumpExpr(expr.args[i]);
    }
    return out + ')';
  }
  if (expr instanceof OptionalGuardExpr) {
    return '(OptionalGuard' + spanText(expr.span) + ' ' + dumpExpr(expr.value) + ')';
  }
  if (expr instanceof OptionalChainExpr) {
    return '(OptionalChain' + spanText(expr.span) + ' ' + dumpExpr(expr.expression) + ')';
  }
  if (expr instanceof MemberAccessExpr) {
    return '(Member' + spanText(expr.span) + ' ' + dumpExpr(expr.obj) + ' ' + expr.field + ')';
  }
  if (expr instanceof IndexExpr) {
    return '(Index' + spanText(expr.span) + ' ' + dumpExpr(expr.array) + ' ' + dumpExpr(expr.index) + ')';
  }
  if (expr instanceof ArrayLiteralExpr) {
    let out = '(Array' + spanText(expr.span);
    for (let i = 0; i < expr.elements.length; i++) {
      out += ' ' + dumpExpr(expr.elements[i]);
    }
    return out + ')';
  }
  if (expr instanceof ObjectLiteralExpr) {
    let out = '(Object' + spanText(expr.span);
    for (let i = 0; i < expr.properties.length; i++) {
      const p = expr.properties[i];
      out += ' (Prop' + spanText(p.span) + ' ' + p.name + ' ' + dumpExpr(p.value) + ')';
    }
    return out + ')';
  }
  if (expr instanceof FunctionExpr) {
    let out = '(FunctionExpr' + spanText(expr.span);
    for (let i = 0; i < expr.params.length; i++) {
      const p = expr.params[i];
      out += ' (Param' + spanText(p.span) + ' ' + p.name + ' ' + dumpType(p.type) + ')';
    }
    out += ' ' + dumpType(expr.returnType) + ' ' + dumpStmt(expr.body)
      + ' async=' + (expr.isAsync ? 'true' : 'false') + ')';
    return out;
  }
  if (expr instanceof HasExpr) {
    return '(Has' + spanText(expr.span) + ' ' + dumpExpr(expr.obj) + ' "'
      + escapeSexpr(expr.field as string) + '" ' + dumpExpr(expr.key) + ')';
  }
  if (expr instanceof AssignmentExpr) {
    return '(Assign' + spanText(expr.span) + ' ' + dumpExpr(expr.target) + ' ' + dumpExpr(expr.value) + ')';
  }
  if (expr instanceof TemplateLiteralExpr) {
    let out = '(Template' + spanText(expr.span);
    for (let i = 0; i < expr.parts.length; i++) {
      out += ' ' + dumpExpr(expr.parts[i]);
    }
    return out + ')';
  }
  if (expr instanceof AwaitExpression) {
    return '(Await' + spanText(expr.span) + ' ' + dumpExpr(expr.callee) + ')';
  }
  return '(Expr?)';
}

function dumpStmt(stmt: StatementNode): string {
  if (stmt instanceof Block) {
    let out = '(Block' + spanText(stmt.span);
    for (let i = 0; i < stmt.statements.length; i++) {
      out += ' ' + dumpStmt(stmt.statements[i]);
    }
    return out + ')';
  }
  if (stmt instanceof ClassDeclaration) {
    let out = '(ClassDeclaration' + spanText(stmt.span) + ' ' + stmt.name;
    for (let i = 0; i < stmt.fields.length; i++) {
      const f = stmt.fields[i];
      out += ' (Field' + spanText(f.span) + ' ' + f.name + ' opt=' + (f.optional ? 'true' : 'false')
        + ' null=' + (f.nullable ? 'true' : 'false') + (f.readonly ? ' readonly=true' : '')
        + ' ' + dumpType(f.type) + ')';
    }
    return out + ')';
  }
  if (stmt instanceof FunctionDeclaration) {
    let out = '(Function' + spanText(stmt.span) + ' ' + stmt.name;
    for (let i = 0; i < stmt.params.length; i++) {
      const p = stmt.params[i];
      out += ' (Param' + spanText(p.span) + ' ' + p.name + ' ' + dumpType(p.type) + ')';
    }
    out += ' ' + dumpType(stmt.returnType) + ' ' + dumpStmt(stmt.body)
      + ' async=' + (stmt.isAsync ? 'true' : 'false')
      + ' external=' + (stmt.isExternal ? 'true' : 'false') + ')';
    return out;
  }
  if (stmt instanceof VariableDeclaration) {
    const typeAnn = stmt.typeAnnotation;
    return '(Let' + spanText(stmt.span) + ' ' + stmt.name + ' '
      + (typeAnn === null ? '-' : dumpType(typeAnn)) + ' '
      + (stmt.initializer === null ? '(Expr?)' : dumpExpr(stmt.initializer)) + ')';
  }
  if (stmt instanceof ReturnStatement) {
    const retExpr = stmt.expr;
    return '(Return' + spanText(stmt.span) + ' '
      + (retExpr === null ? '-' : dumpExpr(retExpr)) + ')';
  }
  if (stmt instanceof IfStatement) {
    let out = '(If' + spanText(stmt.span) + ' ' + dumpExpr(stmt.condition) + ' ' + dumpStmt(stmt.thenBlock);
    const branch = stmt.elseBranch;
    if (branch instanceof ElseIfBranch) {
      out += ' (Else ' + dumpStmt(branch.value) + ')';
    } else if (branch instanceof ElseBlockBranch) {
      out += ' (Else ' + dumpStmt(branch.value) + ')';
    } else {
      out += ' (Else -)';
    }
    return out + ')';
  }
  if (stmt instanceof WhileStatement) {
    return '(While' + spanText(stmt.span) + ' ' + dumpExpr(stmt.condition) + ' ' + dumpStmt(stmt.body) + ')';
  }
  if (stmt instanceof ForStatement) {
    return '(For' + spanText(stmt.span) + ' '
      + (stmt.initializer === null ? '-' : dumpStmt(stmt.initializer)) + ' '
      + (stmt.condition === null ? '-' : dumpExpr(stmt.condition)) + ' '
      + (stmt.update === null ? '-' : dumpExpr(stmt.update)) + ' ' + dumpStmt(stmt.body) + ')';
  }
  if (stmt instanceof ForOfStatement) {
    const forVarType = stmt.varType;
    return '(ForOf' + spanText(stmt.span) + ' ' + stmt.varName + ' '
      + (forVarType === null ? '-' : dumpType(forVarType)) + ' '
      + dumpExpr(stmt.iterable) + ' ' + dumpStmt(stmt.body) + ')';
  }
  if (stmt instanceof BreakStatement) {
    return '(Break' + spanText(stmt.span) + ')';
  }
  if (stmt instanceof ContinueStatement) {
    return '(Continue' + spanText(stmt.span) + ')';
  }
  if (stmt instanceof ExpressionStatement) {
    return '(ExprStmt' + spanText(stmt.span) + ' ' + dumpExpr(stmt.expr) + ')';
  }
  if (stmt instanceof ImportDeclaration) {
    return '(Import' + spanText(stmt.span) + ' ' + stmt.alias + ' "' + escapeSexpr(stmt.modulePath) + '")';
  }
  if (stmt instanceof ExportDeclaration) {
    return '(Export' + spanText(stmt.span) + ' ' + dumpStmt(stmt.declaration) + ')';
  }
  if (stmt instanceof DeleteStatement) {
    return '(Delete' + spanText(stmt.span) + ' ' + dumpExpr(stmt.target) + ')';
  }
  if (stmt instanceof TryStatement) {
    return '(Try' + spanText(stmt.span) + ' ' + dumpStmt(stmt.tryBlock) + ' '
      + stmt.catchVar + spanText(stmt.catchVarSpan) + ' ' + dumpStmt(stmt.catchBlock) + ')';
  }
  if (stmt instanceof ThrowStatement) {
    return '(Throw' + spanText(stmt.span) + ' ' + dumpExpr(stmt.expr) + ')';
  }
  return '(Stmt?)';
}

// Deterministic parser dump: the program AST as one s-expression line plus
// the diagnostics records. The JVM ParserDumpMain emits the identical shape.
export function parseDump(source: string, file: string): string {
  const lexer = new Lexer(source, file, false, true);
  const lexResult: LexResult = lexer.tokenize();
  const parser = new Parser(lexResult.tokens, file, lexResult.directiveEvents, true);
  const result: ParseResult = parser.parse();
  const lines: string[] = [];
  lines.push(dumpStmt(new Block(result.program.span, result.program.statements)));
  for (let i = 0; i < result.diagnostics.length; i++) {
    const d = dumpDiagnostic(result.diagnostics[i]);
    for (let j = 0; j < d.length; j++) {
      lines.push(d[j]);
    }
  }
  return lines.join('\n');
}

// Deterministic checker dump: the diagnostics records of the full frontend
// pipeline (lex → parse → resolve → check). The JVM CheckDumpMain emits the
// identical shape.
export function checkDump(source: string, file: string): string {
  const lexed = new Lexer(source, file, false, true).tokenize();
  const diagnostics = lexed.diagnostics.slice();
  if (!TypeChecker.hasErrors(diagnostics)) {
    const parsed = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse();
    diagnostics.push(...parsed.diagnostics);
    if (!TypeChecker.hasErrors(diagnostics)) {
      const resolver = new NameResolver(file, new StdlibStubResolver(), null, null);
      const symbols = resolver.resolve(parsed.program);
      diagnostics.push(...TypeChecker.check(file, symbols, resolver, parsed.program).diagnostics);
    }
  }
  const lines: string[] = [];
  for (let i = 0; i < diagnostics.length; i++) {
    const d = dumpDiagnostic(diagnostics[i]);
    for (let j = 0; j < d.length; j++) {
      lines.push(d[j]);
    }
  }
  return lines.join('\n');
}

// Compiler-adapter envelope: the structured check result in the exact JSON
// shape the TeaVM compiler adapter produces for the embedding checker gate
// ({source, augmentation, checked, diagnostics, internalError}). Diagnostics
// carry code/severity/message/range/notes; the adapter-only fields
// (expected/actual/repairArtifact) are null until the JVM diagnostics port
// carries them.
export function checkSourceJson(source: string, file: string,
                                 hostDeclsJson?: string): string {
  let result: CheckResult;
  if (hostDeclsJson === undefined || hostDeclsJson === null
      || hostDeclsJson.length === 0) {
    result = checkSource(source, file);
  } else {
    result = checkSourceWithHostDecls(source, file, hostDeclsJson);
  }
  const diags: string[] = [];
  for (let i = 0; i < result.diagnostics.length; i++) {
    diags.push(diagnosticJson(result.diagnostics[i]));
  }
  const checked = result.diagnostics.length === 0;
  return '{'
    + '"source":' + jsonString(source) + ','
    + '"augmentation":null,'
    + '"checked":' + (checked ? 'true' : 'false') + ','
    + '"diagnostics":[' + diags.join(',') + '],'
    + '"internalError":null'
    + '}';
}

function diagnosticJson(d: CompilerDiagnostic): string {
  const notes: string[] = [];
  for (let i = 0; i < d.notes.length; i++) {
    const note = d.notes[i];
    notes.push('{"message":' + jsonString(note.message) + ','
      + '"range":' + (note.range === null ? 'null' : rangeJson(note.range)) + '}');
  }
  return '{'
    + '"code":' + jsonString(d.code) + ','
    + '"severity":' + jsonString(d.severity) + ','
    + '"message":' + jsonString(d.message) + ','
    + '"range":' + rangeJson(d.range) + ','
    + '"expected":null,'
    + '"actual":null,'
    + '"repairArtifact":null,'
    + '"notes":[' + notes.join(',') + ']'
    + '}';
}

function rangeJson(r: DiagnosticRange): string {
  return '{'
    + '"file":' + jsonString(r.file) + ','
    + '"startLine":' + r.startLine.toString() + ','
    + '"startColumn":' + r.startColumn.toString() + ','
    + '"endLine":' + r.endLine.toString() + ','
    + '"endColumn":' + r.endColumn.toString()
    + '}';
}

function jsonString(s: string): string {
  let out = '"';
  for (let i = 0; i < s.length; i++) {
    const ch = s.charAt(i);
    const code = ch.charCodeAt(0);
    if (ch === '"') {
      out += '\\"';
    } else if (ch === '\\') {
      out += '\\\\';
    } else if (ch === '\n') {
      out += '\\n';
    } else if (ch === '\r') {
      out += '\\r';
    } else if (ch === '\t') {
      out += '\\t';
    } else if (code < 0x20) {
      out += '\\u' + ('0000' + code.toString(16)).slice(-4);
    } else {
      out += ch;
    }
  }
  return out + '"';
}
