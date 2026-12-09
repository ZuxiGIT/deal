// AST — port of deal.ast: Span plus every node class. ArkTS has no sealed
// interfaces/records/enums, so the base-node hierarchy uses abstract classes
// (instanceof-dispatchable) and enum-like types use reference-class instances.

import { DiagnosticRange, RangeOrigin } from '../diagnostics/range';

export class Span {
  static readonly UNKNOWN_OFFSET: number = -1 as number;

  readonly file: string;
  readonly startLine: number;
  readonly startColumn: number;
  readonly endLine: number;
  readonly endColumn: number;
  readonly startScalarOffset: number;
  readonly endScalarOffset: number;

  constructor(file: string, startLine: number, startColumn: number, endLine: number,
              endColumn: number, startScalarOffset: number, endScalarOffset: number) {
    if (file === null) {
      throw new Error('file must not be null');
    }
    if (startLine < 1) {
      throw new Error('startLine must be >= 1, got ' + startLine);
    }
    if (startColumn < 1) {
      throw new Error('startColumn must be >= 1, got ' + startColumn);
    }
    if (endLine < 1) {
      throw new Error('endLine must be >= 1, got ' + endLine);
    }
    if (endColumn < 1) {
      throw new Error('endColumn must be >= 1, got ' + endColumn);
    }
    if (endLine < startLine || (endLine === startLine && endColumn < startColumn)) {
      throw new Error('end position (' + endLine + ':' + endColumn
        + ') must not be before start (' + startLine + ':' + startColumn + ')');
    }
    this.file = file;
    this.startLine = startLine;
    this.startColumn = startColumn;
    this.endLine = endLine;
    this.endColumn = endColumn;
    this.startScalarOffset = startScalarOffset;
    this.endScalarOffset = endScalarOffset;
  }

  static synthetic(file: string): Span {
    return new Span(file, 1 as number, 1 as number, 1 as number, 1 as number,
      Span.UNKNOWN_OFFSET, Span.UNKNOWN_OFFSET);
  }

  hasScalarOffsets(): boolean {
    return this.startScalarOffset >= 0 && this.endScalarOffset >= 0;
  }

  range(): DiagnosticRange {
    if (!this.hasScalarOffsets()) {
      return DiagnosticRange.synthetic(this.file);
    }
    if (this.startLine === this.endLine && this.startColumn === this.endColumn
        && this.startScalarOffset === this.endScalarOffset) {
      return new DiagnosticRange(this.file, this.startLine, this.startColumn,
        this.startLine, this.startColumn, this.startScalarOffset,
        this.startScalarOffset, 0 as number, RangeOrigin.SOURCE);
    }
    return new DiagnosticRange(this.file, this.startLine, this.startColumn,
      this.endLine, this.endColumn + 1, this.startScalarOffset,
      this.endScalarOffset, this.endScalarOffset - this.startScalarOffset,
      RangeOrigin.SOURCE);
  }

  toString(): string {
    return this.file + ':' + this.startLine + ':' + this.startColumn;
  }
}

// =========================================================================
// Enum-like reference types
// =========================================================================

export class BinaryOp {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly ADD: BinaryOp = new BinaryOp('ADD');
  static readonly SUB: BinaryOp = new BinaryOp('SUB');
  static readonly MUL: BinaryOp = new BinaryOp('MUL');
  static readonly DIV: BinaryOp = new BinaryOp('DIV');
  static readonly REM: BinaryOp = new BinaryOp('REM');
  static readonly POW: BinaryOp = new BinaryOp('POW');
  static readonly EQ: BinaryOp = new BinaryOp('EQ');
  static readonly NEQ: BinaryOp = new BinaryOp('NEQ');
  static readonly LT: BinaryOp = new BinaryOp('LT');
  static readonly LTE: BinaryOp = new BinaryOp('LTE');
  static readonly GT: BinaryOp = new BinaryOp('GT');
  static readonly GTE: BinaryOp = new BinaryOp('GTE');
  static readonly AND: BinaryOp = new BinaryOp('AND');
  static readonly OR: BinaryOp = new BinaryOp('OR');
  static readonly COALESCE: BinaryOp = new BinaryOp('COALESCE');
}

export class UnaryOp {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly NOT: UnaryOp = new UnaryOp('NOT');
  static readonly NEG: UnaryOp = new UnaryOp('NEG');
  static readonly TYPEOF: UnaryOp = new UnaryOp('TYPEOF');
}

export class AssignmentOperator {
  readonly name: string;
  readonly text: string;
  readonly binary: BinaryOp | null;

  private constructor(name: string, text: string, binary: BinaryOp | null) {
    this.name = name;
    this.text = text;
    this.binary = binary;
  }

  static readonly ASSIGN: AssignmentOperator = new AssignmentOperator('ASSIGN', '=', null);
  static readonly ADD: AssignmentOperator = new AssignmentOperator('ADD', '+=', BinaryOp.ADD);
  static readonly SUB: AssignmentOperator = new AssignmentOperator('SUB', '-=', BinaryOp.SUB);
  static readonly MUL: AssignmentOperator = new AssignmentOperator('MUL', '*=', BinaryOp.MUL);
  static readonly DIV: AssignmentOperator = new AssignmentOperator('DIV', '/=', BinaryOp.DIV);
  static readonly REM: AssignmentOperator = new AssignmentOperator('REM', '%=', BinaryOp.REM);
  static readonly PRE_INCREMENT: AssignmentOperator =
    new AssignmentOperator('PRE_INCREMENT', '++', BinaryOp.ADD);
  static readonly PRE_DECREMENT: AssignmentOperator =
    new AssignmentOperator('PRE_DECREMENT', '--', BinaryOp.SUB);
  static readonly POST_INCREMENT: AssignmentOperator =
    new AssignmentOperator('POST_INCREMENT', '++', BinaryOp.ADD);
  static readonly POST_DECREMENT: AssignmentOperator =
    new AssignmentOperator('POST_DECREMENT', '--', BinaryOp.SUB);

  update(): boolean {
    return this === AssignmentOperator.PRE_INCREMENT
      || this === AssignmentOperator.PRE_DECREMENT || this.postfix();
  }

  postfix(): boolean {
    return this === AssignmentOperator.POST_INCREMENT
      || this === AssignmentOperator.POST_DECREMENT;
  }
}

export class DeclarationDirective {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly JSONABLE: DeclarationDirective = new DeclarationDirective('JSONABLE');
}

export class LiteralValue {
  readonly kind: string;

  constructor(kind: string) {
    this.kind = kind;
  }
}

export class NullLiteral extends LiteralValue {
  constructor() {
    super('null');
  }

  toString(): string {
    return 'null';
  }
}

export class BooleanLiteral extends LiteralValue {
  readonly value: boolean;

  constructor(value: boolean) {
    super('boolean');
    this.value = value;
  }

  toString(): string {
    return String(this.value);
  }
}

export class NumberLiteral extends LiteralValue {
  readonly value: number;

  constructor(value: number) {
    super('number');
    this.value = value;
  }

  toString(): string {
    return String(this.value);
  }
}

export class StringLiteral extends LiteralValue {
  readonly value: string;

  constructor(value: string) {
    super('string');
    this.value = value;
  }

  toString(): string {
    return '"' + this.value + '"';
  }
}

export class FileDirectives {
  static empty(): FileDirectives {
    return new FileDirectives();
  }
}

// =========================================================================
// Node bases
// =========================================================================

export abstract class StatementNode {
  readonly span: Span;

  constructor(span: Span) {
    this.span = span;
  }
}

export abstract class ExpressionNode {
  readonly span: Span;

  constructor(span: Span) {
    this.span = span;
  }
}

export abstract class TypeNode {
  readonly span: Span;

  constructor(span: Span) {
    this.span = span;
  }
}

// =========================================================================
// Statements
// =========================================================================

export class Block extends StatementNode {
  readonly statements: StatementNode[];

  constructor(span: Span, statements: StatementNode[]) {
    super(span);
    this.statements = statements;
  }
}

export class ClassField {
  readonly span: Span;
  readonly name: string;
  readonly optional: boolean;
  readonly nullable: boolean;
  readonly type: TypeNode;
  readonly readonly: boolean;

  constructor(span: Span, name: string, optional: boolean, nullable: boolean, type: TypeNode,
              readonly: boolean = false) {
    this.span = span;
    this.name = name;
    this.optional = optional;
    this.nullable = nullable;
    this.type = type;
    this.readonly = readonly;
  }
}

export class ClassDeclaration extends StatementNode {
  readonly name: string;
  readonly fields: ClassField[];
  readonly directives: DeclarationDirective[];

  constructor(span: Span, name: string, fields: ClassField[], directives: DeclarationDirective[]) {
    super(span);
    this.name = name;
    this.fields = fields;
    this.directives = directives;
  }

  isJsonable(): boolean {
    for (let i = 0; i < this.directives.length; i++) {
      if (this.directives[i] === DeclarationDirective.JSONABLE) {
        return true;
      }
    }
    return false;
  }
}

export class Parameter {
  readonly span: Span;
  readonly name: string;
  readonly type: TypeNode | null;

  constructor(span: Span, name: string, type: TypeNode | null) {
    this.span = span;
    this.name = name;
    this.type = type;
  }
}

export class FunctionDeclaration extends StatementNode {
  readonly name: string;
  readonly params: Parameter[];
  readonly returnType: TypeNode;
  readonly body: Block;
  readonly isAsync: boolean;
  readonly isExternal: boolean;

  constructor(span: Span, name: string, params: Parameter[], returnType: TypeNode,
              body: Block, isAsync: boolean, isExternal: boolean) {
    super(span);
    this.name = name;
    this.params = params;
    this.returnType = returnType;
    this.body = body;
    this.isAsync = isAsync;
    this.isExternal = isExternal;
  }
}

export class VariableDeclaration extends StatementNode {
  readonly name: string;
  readonly typeAnnotation: TypeNode | null;
  readonly initializer: ExpressionNode | null;
  readonly isConst: boolean;

  constructor(span: Span, name: string, typeAnnotation: TypeNode | null,
              initializer: ExpressionNode | null, isConst: boolean = false) {
    super(span);
    this.name = name;
    this.typeAnnotation = typeAnnotation;
    this.initializer = initializer;
    this.isConst = isConst;
  }
}

export class ReturnStatement extends StatementNode {
  readonly expr: ExpressionNode | null;

  constructor(span: Span, expr: ExpressionNode | null) {
    super(span);
    this.expr = expr;
  }
}

export class ElseIfBranch {
  readonly value: IfStatement;

  constructor(value: IfStatement) {
    this.value = value;
  }
}

export class ElseBlockBranch {
  readonly value: Block;

  constructor(value: Block) {
    this.value = value;
  }
}

export class IfStatement extends StatementNode {
  readonly condition: ExpressionNode;
  readonly thenBlock: Block;
  readonly elseBranch: ElseIfBranch | ElseBlockBranch | null;

  constructor(span: Span, condition: ExpressionNode, thenBlock: Block,
              elseBranch: ElseIfBranch | ElseBlockBranch | null) {
    super(span);
    this.condition = condition;
    this.thenBlock = thenBlock;
    this.elseBranch = elseBranch;
  }
}

export class WhileStatement extends StatementNode {
  readonly condition: ExpressionNode;
  readonly body: Block;

  constructor(span: Span, condition: ExpressionNode, body: Block) {
    super(span);
    this.condition = condition;
    this.body = body;
  }
}

export class ForStatement extends StatementNode {
  readonly initializer: StatementNode | null;
  readonly condition: ExpressionNode | null;
  readonly update: ExpressionNode | null;
  readonly body: Block;

  constructor(span: Span, initializer: StatementNode | null, condition: ExpressionNode | null,
              update: ExpressionNode | null, body: Block) {
    super(span);
    this.initializer = initializer;
    this.condition = condition;
    this.update = update;
    this.body = body;
  }
}

export class ForOfStatement extends StatementNode {
  readonly varName: string;
  readonly varType: TypeNode | null;
  readonly iterable: ExpressionNode;
  readonly body: Block;
  readonly isConst: boolean;

  constructor(span: Span, varName: string, varType: TypeNode | null,
              iterable: ExpressionNode, body: Block, isConst: boolean = false) {
    super(span);
    this.varName = varName;
    this.varType = varType;
    this.iterable = iterable;
    this.body = body;
    this.isConst = isConst;
  }
}

export class BreakStatement extends StatementNode {
  constructor(span: Span) {
    super(span);
  }
}

export class ContinueStatement extends StatementNode {
  constructor(span: Span) {
    super(span);
  }
}

export class ExpressionStatement extends StatementNode {
  readonly expr: ExpressionNode;

  constructor(span: Span, expr: ExpressionNode) {
    super(span);
    this.expr = expr;
  }
}

export class ImportDeclaration extends StatementNode {
  readonly alias: string;
  readonly modulePath: string;

  constructor(span: Span, alias: string, modulePath: string) {
    super(span);
    this.alias = alias;
    this.modulePath = modulePath;
  }
}

export class ExportDeclaration extends StatementNode {
  readonly declaration: StatementNode;

  constructor(span: Span, declaration: StatementNode) {
    super(span);
    this.declaration = declaration;
  }
}

export class DeleteStatement extends StatementNode {
  readonly target: ExpressionNode;

  constructor(span: Span, target: ExpressionNode) {
    super(span);
    this.target = target;
  }
}

export class TryStatement extends StatementNode {
  readonly tryBlock: Block;
  readonly catchVar: string;
  readonly catchVarSpan: Span;
  readonly catchBlock: Block;

  constructor(span: Span, tryBlock: Block, catchVar: string, catchVarSpan: Span,
              catchBlock: Block) {
    super(span);
    this.tryBlock = tryBlock;
    this.catchVar = catchVar;
    this.catchVarSpan = catchVarSpan;
    this.catchBlock = catchBlock;
  }
}

export class ThrowStatement extends StatementNode {
  readonly expr: ExpressionNode;

  constructor(span: Span, expr: ExpressionNode) {
    super(span);
    this.expr = expr;
  }
}

// =========================================================================
// Expressions
// =========================================================================

export class LiteralExpr extends ExpressionNode {
  readonly value: LiteralValue;

  constructor(span: Span, value: LiteralValue) {
    super(span);
    this.value = value;
  }
}

export class IdentifierExpr extends ExpressionNode {
  readonly name: string;

  constructor(span: Span, name: string) {
    super(span);
    this.name = name;
  }
}

export class BinaryExpr extends ExpressionNode {
  readonly left: ExpressionNode;
  readonly op: BinaryOp;
  readonly right: ExpressionNode;

  constructor(span: Span, left: ExpressionNode, op: BinaryOp, right: ExpressionNode) {
    super(span);
    this.left = left;
    this.op = op;
    this.right = right;
  }
}

export class UnaryExpr extends ExpressionNode {
  readonly op: UnaryOp;
  readonly expr: ExpressionNode;

  constructor(span: Span, op: UnaryOp, expr: ExpressionNode) {
    super(span);
    this.op = op;
    this.expr = expr;
  }
}

export class ConditionalExpr extends ExpressionNode {
  readonly condition: ExpressionNode;
  readonly consequent: ExpressionNode;
  readonly alternate: ExpressionNode;

  constructor(span: Span, condition: ExpressionNode,
              consequent: ExpressionNode, alternate: ExpressionNode) {
    super(span);
    this.condition = condition;
    this.consequent = consequent;
    this.alternate = alternate;
  }
}

export class AssertionExpr extends ExpressionNode {
  readonly value: ExpressionNode;
  readonly target: TypeNode;

  constructor(span: Span, value: ExpressionNode, target: TypeNode) {
    super(span);
    this.value = value;
    this.target = target;
  }
}

export class InstanceofExpr extends ExpressionNode {
  readonly value: ExpressionNode;
  readonly target: TypeNode;

  constructor(span: Span, value: ExpressionNode, target: TypeNode) {
    super(span);
    this.value = value;
    this.target = target;
  }
}

export class OptionalGuardExpr extends ExpressionNode {
  readonly value: ExpressionNode;
  constructor(span: Span, value: ExpressionNode) {
    super(span);
    this.value = value;
  }
}

export class OptionalChainExpr extends ExpressionNode {
  readonly expression: ExpressionNode;
  constructor(span: Span, expression: ExpressionNode) {
    super(span);
    this.expression = expression;
  }
}

export class CallExpr extends ExpressionNode {
  readonly callee: ExpressionNode;
  readonly args: ExpressionNode[];

  constructor(span: Span, callee: ExpressionNode, args: ExpressionNode[]) {
    super(span);
    this.callee = callee;
    this.args = args;
  }
}

export class MemberAccessExpr extends ExpressionNode {
  readonly obj: ExpressionNode;
  readonly field: string;

  constructor(span: Span, obj: ExpressionNode, field: string) {
    super(span);
    this.obj = obj;
    this.field = field;
  }
}

export class IndexExpr extends ExpressionNode {
  readonly array: ExpressionNode;
  readonly index: ExpressionNode;

  constructor(span: Span, array: ExpressionNode, index: ExpressionNode) {
    super(span);
    this.array = array;
    this.index = index;
  }
}

export class ArrayLiteralExpr extends ExpressionNode {
  readonly elements: ExpressionNode[];

  constructor(span: Span, elements: ExpressionNode[]) {
    super(span);
    this.elements = elements;
  }
}

export class Property {
  readonly span: Span;
  readonly name: string | null;
  readonly key: ExpressionNode | null;
  readonly value: ExpressionNode;

  constructor(span: Span, name: string | null, key: ExpressionNode | null,
              value: ExpressionNode) {
    this.span = span;
    this.name = name;
    this.key = key;
    this.value = value;
  }

  staticName(): string | null {
    if (this.name !== null) {
      return this.name;
    }
    if (this.key !== null && this.key instanceof LiteralExpr) {
      const literal = this.key as LiteralExpr;
      if (literal.value instanceof StringLiteral) {
        return (literal.value as StringLiteral).value;
      }
    }
    return null;
  }
}

export class ObjectLiteralExpr extends ExpressionNode {
  readonly properties: Property[];

  constructor(span: Span, properties: Property[]) {
    super(span);
    this.properties = properties;
  }
}

export class FunctionExpr extends ExpressionNode {
  readonly params: Parameter[];
  readonly returnType: TypeNode;
  readonly body: Block;
  readonly isAsync: boolean;
  readonly expressionBody: boolean;

  constructor(span: Span, params: Parameter[], returnType: TypeNode, body: Block,
              isAsync: boolean, expressionBody: boolean = false) {
    super(span);
    this.params = params;
    this.returnType = returnType;
    this.body = body;
    this.isAsync = isAsync;
    this.expressionBody = expressionBody;
  }
}

export class HasExpr extends ExpressionNode {
  readonly obj: ExpressionNode;
  readonly field: string | null;
  readonly key: ExpressionNode;

  constructor(span: Span, obj: ExpressionNode, field: string | null, key: ExpressionNode) {
    super(span);
    this.obj = obj;
    this.field = field;
    this.key = key;
  }
}

export class AssignmentExpr extends ExpressionNode {
  readonly target: ExpressionNode;
  readonly value: ExpressionNode;
  readonly operator: AssignmentOperator;

  constructor(span: Span, target: ExpressionNode, value: ExpressionNode,
              operator: AssignmentOperator = AssignmentOperator.ASSIGN) {
    super(span);
    this.target = target;
    this.value = value;
    this.operator = operator;
  }
}

export class TemplateLiteralExpr extends ExpressionNode {
  readonly parts: ExpressionNode[];

  constructor(span: Span, parts: ExpressionNode[]) {
    super(span);
    this.parts = parts;
  }
}

export class AwaitExpression extends ExpressionNode {
  readonly callee: ExpressionNode;

  constructor(span: Span, callee: ExpressionNode) {
    super(span);
    this.callee = callee;
  }
}

// =========================================================================
// Types
// =========================================================================

export class NamedType extends TypeNode {
  readonly name: string;

  constructor(span: Span, name: string) {
    super(span);
    this.name = name;
  }
}

export class ArrayTypeNode extends TypeNode {
  readonly elementType: TypeNode;
  readonly readonly: boolean;

  constructor(span: Span, elementType: TypeNode, readonly: boolean = false) {
    super(span);
    this.elementType = elementType;
    this.readonly = readonly;
  }
}

export class NullableType extends TypeNode {
  readonly innerType: TypeNode;
  readonly undefinedMember: boolean;

  constructor(span: Span, innerType: TypeNode, undefinedMember: boolean) {
    super(span);
    this.innerType = innerType;
    this.undefinedMember = undefinedMember;
  }
}

export class FunctionTypeParam {
  readonly span: Span;
  readonly name: string;
  readonly type: TypeNode;

  constructor(span: Span, name: string, type: TypeNode) {
    this.span = span;
    this.name = name;
    this.type = type;
  }
}

export class FunctionTypeNode extends TypeNode {
  readonly params: FunctionTypeParam[];
  readonly returnType: TypeNode;
  readonly isAsync: boolean;

  constructor(span: Span, params: FunctionTypeParam[], returnType: TypeNode,
              isAsync: boolean) {
    super(span);
    this.params = params;
    this.returnType = returnType;
    this.isAsync = isAsync;
  }
}

export class QualifiedType extends TypeNode {
  readonly moduleName: string;
  readonly typeName: string;

  constructor(span: Span, moduleName: string, typeName: string) {
    super(span);
    this.moduleName = moduleName;
    this.typeName = typeName;
  }
}

// =========================================================================
// Program
// =========================================================================

export class ProgramNode {
  readonly span: Span;
  readonly statements: StatementNode[];
  readonly fileDirectives: FileDirectives;

  constructor(span: Span, statements: StatementNode[], fileDirectives: FileDirectives) {
    this.span = span;
    this.statements = statements;
    this.fileDirectives = fileDirectives;
  }
}
