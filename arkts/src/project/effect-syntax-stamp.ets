// Record the edges and values that justify borrowing checked occurrences.
// This neither freezes the shared AST nor treats unmodeled syntax as checked.
import {
  ArrayLiteralExpr, ArrayTypeNode, AssertionExpr, AssignmentExpr, AssignmentOperator, AwaitExpression,
  BinaryExpr, BinaryOp, Block, BooleanLiteral, CallExpr, ClassDeclaration, ClassField, ConditionalExpr,
  DeclarationDirective, DeleteStatement, ElseBlockBranch, ElseIfBranch, ExportDeclaration, ExpressionNode,
  ExpressionStatement, ForOfStatement, ForStatement, FunctionDeclaration, FunctionExpr, FunctionTypeNode,
  FunctionTypeParam, HasExpr, IdentifierExpr, IfStatement, ImportDeclaration, IndexExpr, InstanceofExpr,
  LiteralExpr, LiteralValue, MemberAccessExpr, NamedType, NullableType, NumberLiteral, ObjectLiteralExpr,
  OptionalChainExpr, OptionalGuardExpr, Parameter, ProgramNode, Property, QualifiedType, ReturnStatement,
  Span, StatementNode, StringLiteral, TemplateLiteralExpr, ThrowStatement, TryStatement, TypeNode,
  UnaryExpr, UnaryOp, VariableDeclaration, WhileStatement
} from '../ast/nodes';

type SyntaxPart = ProgramNode | StatementNode | ExpressionNode | Parameter | ClassField | Property | TypeNode
  | ElseBlockBranch | ElseIfBranch | FunctionTypeParam | LiteralValue | DeclarationDirective | Span
  | AssignmentOperator | BinaryOp | UnaryOp | string | boolean | number | null;

function parts(node: SyntaxPart): SyntaxPart[] | null {
  if (node instanceof ProgramNode || node instanceof Block) return [node.span, ...node.statements];
  if (node instanceof ExportDeclaration) return [node.span, node.declaration];
  if (node instanceof ImportDeclaration) return [node.span, node.alias, node.modulePath];
  if (node instanceof ClassDeclaration) return [node.span, node.name, node.fields.length, ...node.fields, ...node.directives];
  if (node instanceof ClassField) return [node.span, node.name, node.type, node.optional, node.nullable, node.readonly];
  if (node instanceof DeclarationDirective) return [node.name];
  if (node instanceof FunctionDeclaration) {
    return [node.span, node.name, node.body, node.returnType, node.isAsync, node.isExternal, ...node.params];
  }
  if (node instanceof FunctionExpr) {
    return [node.span, node.body, node.returnType, node.isAsync, node.expressionBody, ...node.params];
  }
  if (node instanceof Parameter || node instanceof FunctionTypeParam) return [node.span, node.name, node.type];
  // Unmodeled syntax can still establish flow-sensitive types for later reads.
  // Validate these inputs to the checker without interpreting their effects.
  if (node instanceof IfStatement) return [node.span, node.condition, node.thenBlock, node.elseBranch];
  if (node instanceof ElseIfBranch || node instanceof ElseBlockBranch) return [node.value];
  if (node instanceof WhileStatement) return [node.span, node.condition, node.body];
  if (node instanceof ForStatement) return [node.span, node.initializer, node.condition, node.update, node.body];
  if (node instanceof ForOfStatement) {
    return [node.span, node.varName, node.varType, node.iterable, node.body, node.isConst];
  }
  if (node instanceof TryStatement) return [node.span, node.tryBlock, node.catchVar, node.catchVarSpan, node.catchBlock];
  if (node instanceof DeleteStatement) return [node.span, node.target];
  if (node instanceof ReturnStatement || node instanceof ExpressionStatement || node instanceof ThrowStatement) {
    return [node.span, node.expr];
  }
  if (node instanceof VariableDeclaration) {
    return [node.span, node.name, node.typeAnnotation, node.isConst, node.initializer];
  }
  if (node instanceof IdentifierExpr || node instanceof NamedType) return [node.span, node.name];
  if (node instanceof QualifiedType) return [node.span, node.moduleName, node.typeName];
  if (node instanceof ArrayTypeNode) return [node.span, node.elementType, node.readonly];
  if (node instanceof NullableType) return [node.span, node.innerType, node.undefinedMember];
  if (node instanceof FunctionTypeNode) return [node.span, node.returnType, node.isAsync, ...node.params];
  if (node instanceof LiteralExpr) return [node.span, node.value];
  if (node instanceof BooleanLiteral || node instanceof NumberLiteral || node instanceof StringLiteral) {
    return [node.kind, node.value];
  }
  if (node instanceof LiteralValue) return [node.kind];
  if (node instanceof MemberAccessExpr) return [node.span, node.obj, node.field];
  if (node instanceof IndexExpr) return [node.span, node.array, node.index];
  if (node instanceof HasExpr) return [node.span, node.obj, node.field, node.key];
  if (node instanceof ArrayLiteralExpr) return [node.span, ...node.elements];
  if (node instanceof ObjectLiteralExpr) return [node.span, ...node.properties];
  if (node instanceof Property) return [node.span, node.name, node.key, node.value];
  if (node instanceof BinaryExpr) return [node.span, node.left, node.op, node.right];
  if (node instanceof UnaryExpr) return [node.span, node.op, node.expr];
  if (node instanceof ConditionalExpr) return [node.span, node.condition, node.consequent, node.alternate];
  if (node instanceof AssertionExpr || node instanceof InstanceofExpr) return [node.span, node.value, node.target];
  if (node instanceof OptionalGuardExpr) return [node.span, node.value];
  if (node instanceof OptionalChainExpr) return [node.span, node.expression];
  if (node instanceof AssignmentExpr) return [node.span, node.target, node.value, node.operator];
  if (node instanceof AssignmentOperator) return [node.name, node.text, node.binary];
  if (node instanceof BinaryOp || node instanceof UnaryOp) return [node.name];
  if (node instanceof AwaitExpression) return [node.span, node.callee];
  if (node instanceof CallExpr) return [node.span, node.callee, ...node.args];
  if (node instanceof TemplateLiteralExpr) return [node.span, ...node.parts];
  if (node instanceof StatementNode) return [node.span];
  if (node instanceof Span) {
    return [node.file, node.startLine, node.startColumn, node.endLine, node.endColumn,
      node.startScalarOffset, node.endScalarOffset];
  }
  return null;
}

function samePart(current: SyntaxPart, original: SyntaxPart): boolean {
  if (typeof current === 'number' && typeof original === 'number') {
    if (Number.isNaN(current)) return Number.isNaN(original);
    if (current === 0 && original === 0) return 1 / current === 1 / original;
  }
  return current === original;
}

export class EffectSyntaxStamp {
  private readonly program: ProgramNode;
  private readonly edges = new Map<SyntaxPart, SyntaxPart[]>();

  constructor(program: ProgramNode) {
    this.program = program;
    const pending: SyntaxPart[] = [program];
    const seen = new Set<SyntaxPart>();
    while (pending.length > 0) {
      const node = pending.pop();
      if (node === undefined || seen.has(node)) continue;
      seen.add(node);
      const original = parts(node);
      if (original === null) continue;
      this.edges.set(node, original.slice());
      for (const child of original) pending.push(child);
    }
  }

  matches(program: ProgramNode): boolean {
    if (program !== this.program) return false;
    for (const entry of this.edges.entries()) {
      const current = parts(entry[0]);
      const original = entry[1];
      if (current === null || current.length !== original.length) return false;
      for (let i = 0; i < original.length; i++) {
        if (!samePart(current[i], original[i])) return false;
      }
    }
    return true;
  }
}
