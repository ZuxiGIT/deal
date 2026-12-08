import {
  Span, StatementNode, ExpressionNode, TypeNode, Block, VariableDeclaration,
  ExpressionStatement, ReturnStatement, IfStatement, ElseIfBranch, ElseBlockBranch,
  WhileStatement, ForStatement, ForOfStatement, DeleteStatement, TryStatement, ThrowStatement,
  AssignmentExpr, BinaryExpr, BinaryOp, UnaryExpr, ConditionalExpr, AssertionExpr, CallExpr, MemberAccessExpr,
  IndexExpr, ArrayLiteralExpr, ObjectLiteralExpr, FunctionExpr, HasExpr,
  TemplateLiteralExpr, AwaitExpression, IdentifierExpr, LiteralExpr, NullLiteral,
  BooleanLiteral, NumberLiteral, StringLiteral, NamedType, QualifiedType,
  ArrayTypeNode, NullableType, FunctionTypeNode, ClassDeclaration,
  FunctionDeclaration, Parameter
} from '../ast/nodes';
import { UiDiagnostic } from './diagnostic';

class Shape {
  readonly name: string;
  readonly dimensions: number;
  readonly unknown: boolean;

  constructor(name: string, dimensions: number, unknown: boolean) {
    this.name = name;
    this.dimensions = dimensions;
    this.unknown = unknown;
  }

  reference(classes: Map<string, ClassDeclaration>): boolean {
    return this.unknown || this.dimensions > 0
      || classes.has(BorrowShapeUtil.simple(this.name))
      || this.name === 'Record<string, unknown>' || this.name === 'unknown'
      || this.name === 'function';
  }
}

class Origin {
  readonly direct: Set<number>;
  readonly nested: Set<number>;
  readonly projected: Set<number>;

  static readonly NONE: Origin = new Origin(new Set<number>(), new Set<number>(),
    new Set<number>());

  constructor(direct: Set<number>, nested: Set<number>, projected?: Set<number>) {
    this.direct = direct;
    this.nested = nested;
    this.projected = projected === undefined ? new Set<number>() : projected;
  }

  static borrowed(parameter: number): Origin {
    return new Origin(new Set<number>([parameter]), new Set<number>([parameter]));
  }

  all(): Set<number> {
    const result = new Set<number>(this.direct);
    this.nested.forEach((value: number) => {
      result.add(value);
    });
    return result;
  }

  merge(other: Origin): Origin {
    return new Origin(Origin.union(this.direct, other.direct),
      Origin.union(this.nested, other.nested),
      Origin.union(this.projected, other.projected));
  }

  member(reference: boolean): Origin {
    const all = this.all();
    return reference ? new Origin(all, all, all) : Origin.NONE;
  }

  element(reference: boolean): Origin {
    if (!reference) {
      return Origin.NONE;
    }
    return new Origin(this.direct.size === 0 ? this.nested : this.direct,
      this.nested, this.all());
  }

  static union(left: Set<number>, right: Set<number>): Set<number> {
    const result = new Set<number>(left);
    right.forEach((value: number) => {
      result.add(value);
    });
    return result;
  }

  equals(other: Origin): boolean {
    return BorrowShapeUtil.setEquals(this.direct, other.direct)
      && BorrowShapeUtil.setEquals(this.nested, other.nested)
      && BorrowShapeUtil.setEquals(this.projected, other.projected);
  }
}

class Violation {
  readonly code: string;
  readonly message: string;
  readonly span: Span;

  constructor(code: string, message: string, span: Span) {
    this.code = code;
    this.message = message;
    this.span = span;
  }
}

class Summary {
  readonly parameters: Map<number, Violation>;
  readonly returned: Origin;

  constructor(parameters: Map<number, Violation>, returned: Origin) {
    this.parameters = parameters;
    this.returned = returned;
  }

  static empty(): Summary {
    return new Summary(new Map<number, Violation>(), Origin.NONE);
  }
}

class BorrowShapeUtil {
  static simple(name: string): string {
    const dot = name.lastIndexOf('.');
    return dot < 0 ? name : name.substring(dot + 1);
  }

  static setEquals(left: Set<number>, right: Set<number>): boolean {
    if (left.size !== right.size) {
      return false;
    }
    let equal = true;
    left.forEach((value: number) => {
      if (!right.has(value)) {
        equal = false;
      }
    });
    return equal;
  }
}

export class UiBorrowedValueChecker {
  private readonly file: string;
  readonly classes: Map<string, ClassDeclaration>;
  readonly functions: Map<string, FunctionDeclaration>;

  constructor(file: string, classes: Map<string, ClassDeclaration>,
              functions: Map<string, FunctionDeclaration>) {
    this.file = file;
    this.classes = new Map<string, ClassDeclaration>(classes);
    this.functions = new Map<string, FunctionDeclaration>(functions);
  }

  check(handlerNames: Set<string>): void {
    const summaries = new Map<string, Summary>();
    this.functions.forEach((fn: FunctionDeclaration) => {
      summaries.set(fn.name, this.initialSummary(fn));
    });
    let changed = true;
    while (changed) {
      changed = false;
      this.functions.forEach((fn: FunctionDeclaration) => {
        const next = this.analyze(fn, summaries);
        const previous = summaries.get(fn.name);
        if (previous === undefined
            || !BorrowShapeUtil.setEquals(new Set<number>(previous.parameters.keys()),
              new Set<number>(next.parameters.keys()))
            || !previous.returned.equals(next.returned)) {
          summaries.set(fn.name, next);
          changed = true;
        }
      });
    }
    handlerNames.forEach((name: string) => {
      const fn = this.functions.get(name);
      const summary = summaries.get(name);
      if (fn === undefined || summary === undefined) {
        return;
      }
      for (let parameter = 0; parameter <= 1; parameter++) {
        const violation = summary.parameters.get(parameter);
        if (violation === undefined) {
          continue;
        }
        const parameterName = fn.params[parameter].name;
        throw new UiDiagnostic(violation.code, 'UI handler parameter \''
          + parameterName + '\' is borrowed immutable: ' + violation.message,
          this.file, violation.span.startLine, violation.span.startColumn);
      }
    });
  }

  private initialSummary(fn: FunctionDeclaration): Summary {
    if (!fn.isExternal) {
      return Summary.empty();
    }
    const result = new Map<number, Violation>();
    for (let index = 0; index < fn.params.length; index++) {
      if (this.shape(fn.params[index].type).reference(this.classes)) {
        result.set(index, new Violation('UI2051',
          'value escapes to an external function', fn.span));
      }
    }
    let returned = Origin.NONE;
    if (this.shape(fn.returnType).reference(this.classes)) {
      for (let index = 0; index < fn.params.length; index++) {
        if (this.shape(fn.params[index].type).reference(this.classes)) {
          returned = returned.merge(Origin.borrowed(index));
        }
      }
    }
    return new Summary(result, returned);
  }

  private analyze(fn: FunctionDeclaration, summaries: Map<string, Summary>): Summary {
    if (fn.isExternal) {
      return this.initialSummary(fn);
    }
    const analyzer = new BorrowAnalyzer(this, summaries);
    analyzer.initParameters(fn);
    analyzer.block(fn.body);
    return new Summary(analyzer.violations, analyzer.returned);
  }

  shape(type: TypeNode | null): Shape {
    if (type instanceof NullableType) {
      return this.shape((type as NullableType).innerType);
    }
    if (type instanceof ArrayTypeNode) {
      const element = this.shape((type as ArrayTypeNode).elementType);
      return new Shape(element.name, element.dimensions + 1, element.unknown);
    }
    if (type instanceof NamedType) {
      return new Shape((type as NamedType).name, 0, false);
    }
    if (type instanceof QualifiedType) {
      return new Shape((type as QualifiedType).moduleName + '.'
        + (type as QualifiedType).typeName, 0, false);
    }
    if (type instanceof FunctionTypeNode) {
      return new Shape('function', 0, false);
    }
    return BorrowAnalyzer.unknownShape();
  }
}

class BorrowAnalyzer {
  readonly owner: UiBorrowedValueChecker;
  readonly summaries: Map<string, Summary>;
  readonly origins = new Map<string, Origin>();
  readonly shapes = new Map<string, Shape>();
  readonly violations = new Map<number, Violation>();
  returned: Origin = Origin.NONE;

  constructor(owner: UiBorrowedValueChecker, summaries: Map<string, Summary>) {
    this.owner = owner;
    this.summaries = summaries;
  }

  initParameters(fn: FunctionDeclaration): void {
    for (let index = 0; index < fn.params.length; index++) {
      const parameter = fn.params[index];
      const parameterShape = this.owner.shape(parameter.type);
      this.shapes.set(parameter.name, parameterShape);
      this.origins.set(parameter.name,
        parameterShape.reference(this.owner.classes)
          ? Origin.borrowed(index) : Origin.NONE);
    }
  }

  clone(): BorrowAnalyzer {
    const copy = new BorrowAnalyzer(this.owner, this.summaries);
    copy.returned = this.returned;
    this.violations.forEach((violation: Violation, index: number) => {
      copy.violations.set(index, violation);
    });
    this.origins.forEach((value: Origin, name: string) => {
      copy.origins.set(name, value);
    });
    this.shapes.forEach((value: Shape, name: string) => {
      copy.shapes.set(name, value);
    });
    return copy;
  }

  block(block: Block): void {
    for (let i = 0; i < block.statements.length; i++) {
      this.statement(block.statements[i]);
    }
  }

  private statement(statement: StatementNode): void {
    if (statement instanceof VariableDeclaration) {
      const variable = statement as VariableDeclaration;
      if (variable.initializer === null) {
        this.origins.set(variable.name, Origin.NONE);
        if (variable.typeAnnotation !== null) { this.shapes.set(variable.name, this.owner.shape(variable.typeAnnotation)); }
        return;
      }
      this.expression(variable.initializer);
      this.origins.set(variable.name, this.origin(variable.initializer));
      this.shapes.set(variable.name, variable.typeAnnotation === null
        ? this.expressionShape(variable.initializer)
        : this.owner.shape(variable.typeAnnotation));
    } else if (statement instanceof ExpressionStatement) {
      this.expression((statement as ExpressionStatement).expr);
    } else if (statement instanceof ReturnStatement) {
      const returned = statement as ReturnStatement;
      if (returned.expr !== null) {
        this.expression(returned.expr);
        this.returned = this.returned.merge(this.origin(returned.expr));
      }
    } else if (statement instanceof IfStatement) {
      const conditional = statement as IfStatement;
      this.expression(conditional.condition);
      const yes = this.clone();
      yes.block(conditional.thenBlock);
      const no = this.clone();
      if (conditional.elseBranch !== null) {
        if (conditional.elseBranch instanceof ElseIfBranch) {
          no.statement((conditional.elseBranch as ElseIfBranch).value);
        } else {
          no.block((conditional.elseBranch as ElseBlockBranch).value);
        }
      }
      this.merge(yes);
      this.merge(no);
    } else if (statement instanceof WhileStatement) {
      const loop = statement as WhileStatement;
      this.loopFixedPoint((body: BorrowAnalyzer): void => {
        body.expression(loop.condition);
        body.block(loop.body);
      });
    } else if (statement instanceof ForStatement) {
      const loop = statement as ForStatement;
      if (loop.initializer !== null) { this.statement(loop.initializer); }
      this.loopFixedPoint((body: BorrowAnalyzer): void => {
        if (loop.condition !== null) { body.expression(loop.condition); }
        body.block(loop.body);
        if (loop.update !== null) { body.expression(loop.update); }
      });
    } else if (statement instanceof ForOfStatement) {
      const loop = statement as ForOfStatement;
      this.expression(loop.iterable);
      const body = this.clone();
      const iterableShape = this.expressionShape(loop.iterable);
      const itemShape = iterableShape.dimensions > 0
        ? new Shape(iterableShape.name, iterableShape.dimensions - 1,
          iterableShape.unknown)
        : new Shape('string', 0, false);
      body.shapes.set(loop.varName, itemShape);
      body.origins.set(loop.varName,
        this.origin(loop.iterable).element(itemShape.reference(this.owner.classes)));
      body.loopFixedPoint((iteration: BorrowAnalyzer): void => {
        iteration.block(loop.body);
      });
      this.merge(body);
    } else if (statement instanceof DeleteStatement) {
      const deleted = statement as DeleteStatement;
      this.mutate(deleted.target, deleted.span, 'deletes through a borrowed value');
      this.expression(deleted.target);
    } else if (statement instanceof TryStatement) {
      const attempt = statement as TryStatement;
      const tried = this.clone();
      tried.block(attempt.tryBlock);
      const caught = this.clone();
      caught.origins.set(attempt.catchVar, Origin.NONE);
      caught.shapes.set(attempt.catchVar, new Shape('string', 0, false));
      caught.block(attempt.catchBlock);
      this.merge(tried);
      this.merge(caught);
    } else if (statement instanceof ThrowStatement) {
      this.expression((statement as ThrowStatement).expr);
    } else if (statement instanceof Block) {
      this.block(statement as Block);
    }
  }

  private expression(expression: ExpressionNode): void {
    if (expression instanceof AssignmentExpr) {
      this.assignment(expression as AssignmentExpr);
    } else if (expression instanceof BinaryExpr) {
      this.expression(expression.left);
      if (expression.op === BinaryOp.COALESCE) {
        const fallback = this.clone();
        fallback.expression(expression.right);
        this.merge(fallback);
      } else {
        this.expression(expression.right);
      }
    } else if (expression instanceof UnaryExpr) {
      this.expression((expression as UnaryExpr).expr);
    } else if (expression instanceof ConditionalExpr) {
      const conditional = expression as ConditionalExpr;
      this.expression(conditional.condition);
      const yes = this.clone();
      yes.expression(conditional.consequent);
      const no = this.clone();
      no.expression(conditional.alternate);
      this.merge(yes);
      this.merge(no);
    } else if (expression instanceof AssertionExpr) {
      this.expression((expression as AssertionExpr).value);
    } else if (expression instanceof CallExpr) {
      const call = expression as CallExpr;
      this.expression(call.callee);
      for (let i = 0; i < call.args.length; i++) {
        this.expression(call.args[i]);
      }
      this.call(call);
    } else if (expression instanceof MemberAccessExpr) {
      this.expression((expression as MemberAccessExpr).obj);
    } else if (expression instanceof IndexExpr) {
      this.expression((expression as IndexExpr).array);
      this.expression((expression as IndexExpr).index);
    } else if (expression instanceof ArrayLiteralExpr) {
      const array = expression as ArrayLiteralExpr;
      for (let i = 0; i < array.elements.length; i++) {
        this.expression(array.elements[i]);
      }
    } else if (expression instanceof ObjectLiteralExpr) {
      const object = expression as ObjectLiteralExpr;
      for (let i = 0; i < object.properties.length; i++) {
        this.expression(object.properties[i].value);
      }
    } else if (expression instanceof FunctionExpr) {
      const fn = expression as FunctionExpr;
      const nested = this.clone();
      for (let i = 0; i < fn.params.length; i++) {
        nested.origins.set(fn.params[i].name, Origin.NONE);
        nested.shapes.set(fn.params[i].name, this.owner.shape(fn.params[i].type));
      }
      nested.block(fn.body);
      this.merge(nested);
    } else if (expression instanceof HasExpr) {
      this.expression((expression as HasExpr).obj);
    } else if (expression instanceof TemplateLiteralExpr) {
      const template = expression as TemplateLiteralExpr;
      for (let i = 0; i < template.parts.length; i++) {
        this.expression(template.parts[i]);
      }
    } else if (expression instanceof AwaitExpression) {
      this.expression((expression as AwaitExpression).callee);
    }
  }

  private assignment(assignment: AssignmentExpr): void {
    this.expression(assignment.value);
    if (assignment.target instanceof IdentifierExpr) {
      this.origins.set((assignment.target as IdentifierExpr).name,
        this.origin(assignment.value));
      this.shapes.set((assignment.target as IdentifierExpr).name,
        this.expressionShape(assignment.value));
      return;
    }
    this.mutate(assignment.target, assignment.span, 'writes through a borrowed value');
    this.expression(assignment.target);
    let root = assignment.target;
    while (root instanceof MemberAccessExpr || root instanceof IndexExpr) {
      root = root instanceof MemberAccessExpr
        ? (root as MemberAccessExpr).obj : (root as IndexExpr).array;
    }
    if (root instanceof IdentifierExpr) {
      const old = this.origins.get((root as IdentifierExpr).name);
      const previous = old === undefined ? Origin.NONE : old;
      this.origins.set((root as IdentifierExpr).name,
        new Origin(previous.direct,
          Origin.union(previous.nested, this.origin(assignment.value).all())));
    }
  }

  private mutate(target: ExpressionNode, span: Span, message: string): void {
    let owner: ExpressionNode | null = null;
    if (target instanceof MemberAccessExpr) {
      owner = (target as MemberAccessExpr).obj;
    } else if (target instanceof IndexExpr) {
      owner = (target as IndexExpr).array;
    }
    if (owner === null) {
      return;
    }
    this.origin(owner).direct.forEach((parameter: number) => {
      if (!this.violations.has(parameter)) {
        this.violations.set(parameter, new Violation('UI2050', message, span));
      }
    });
  }

  private call(call: CallExpr): void {
    const callee = call.callee;
    if (callee instanceof MemberAccessExpr && this.expressionShape(callee.obj).dimensions > 0) {
      if (callee.field === 'slice' || callee.field === 'concat') {
        // Closed shallow-copy intrinsics retain elements, not the source container.
        return;
      }
      if (callee.field === 'push') {
        this.origin(callee.obj).direct.forEach((parameter: number) => {
          if (!this.violations.has(parameter)) {
            this.violations.set(parameter, new Violation('UI2050',
              "mutates a borrowed array through 'push'", call.span));
          }
        });
        if (callee.obj instanceof IdentifierExpr) {
          const name = callee.obj.name;
          const previous = this.origins.get(name);
          let origin = previous === undefined ? Origin.NONE : previous;
          for (const argument of call.args) {
            origin = new Origin(origin.direct, Origin.union(origin.nested, this.origin(argument).all()));
          }
          this.origins.set(name, origin);
        }
        return;
      }
    }
    if (call.callee instanceof MemberAccessExpr && call.callee.field === 'toSorted'
        && this.expressionShape(call.callee.obj).dimensions > 0) {
      for (const callback of call.args) {
        this.sortCallback(callback, call.callee.obj);
      }
      return;
    }
    const name = BorrowAnalyzer.calledFunction(call.callee);
    const summary = name === null ? undefined : this.summaries.get(name);
    if (summary === undefined) {
      for (let i = 0; i < call.args.length; i++) {
        const argument = call.args[i];
        if (!this.expressionShape(argument).reference(this.owner.classes)) {
          continue;
        }
        this.origin(argument).all().forEach((parameter: number) => {
          if (!this.violations.has(parameter)) {
            this.violations.set(parameter, new Violation('UI2051',
              'value escapes to an unknown or external callee', call.span));
          }
        });
      }
      return;
    }
    summary.parameters.forEach((mutation: Violation, index: number) => {
      if (index >= call.args.length) {
        return;
      }
      this.origin(call.args[index]).all().forEach((parameter: number) => {
        if (!this.violations.has(parameter)) {
          this.violations.set(parameter, new Violation('UI2051',
            'value is passed to helper \'' + (name as string)
            + '\' which may mutate it', call.span));
        }
      });
    });
  }

  // Canonical UI2b comparator parameters borrow both elements, not the fresh outer array.
  private sortCallback(callback: ExpressionNode, receiver: ExpressionNode): void {
    const borrowed = this.origin(receiver).member(true);
    if (callback instanceof FunctionExpr) {
      const nested = this.clone();
      for (const parameter of callback.params) {
        nested.shapes.set(parameter.name, this.owner.shape(parameter.type));
        nested.origins.set(parameter.name, borrowed);
      }
      nested.block(callback.body);
      nested.violations.forEach((violation: Violation, parameter: number) => {
        if (!this.violations.has(parameter)) {
          this.violations.set(parameter, violation);
        }
      });
    } else if (callback instanceof IdentifierExpr && this.summaries.has(callback.name)) {
      const summary = this.summaries.get(callback.name) as Summary;
      if (summary.parameters.size > 0) {
        borrowed.all().forEach((parameter: number) => {
          if (!this.violations.has(parameter)) {
            this.violations.set(parameter, new Violation('UI2051',
              'array callback may mutate a borrowed value', callback.span));
          }
        });
      }
    } else {
      borrowed.all().forEach((parameter: number) => {
        if (!this.violations.has(parameter)) {
          this.violations.set(parameter, new Violation('UI2051',
            'borrowed value escapes to an unknown array callback', callback.span));
        }
      });
    }
  }

  private origin(expression: ExpressionNode): Origin {
    const resultShape = this.expressionShape(expression);
    if (expression instanceof IdentifierExpr) {
      const stored = this.origins.get((expression as IdentifierExpr).name);
      return stored === undefined ? Origin.NONE : stored;
    }
    if (expression instanceof MemberAccessExpr) {
      return this.origin((expression as MemberAccessExpr).obj)
        .member(resultShape.reference(this.owner.classes));
    }
    if (expression instanceof IndexExpr) {
      return this.origin((expression as IndexExpr).array)
        .element(resultShape.reference(this.owner.classes));
    }
    if (expression instanceof ArrayLiteralExpr) {
      const array = expression as ArrayLiteralExpr;
      let result = Origin.NONE;
      for (let i = 0; i < array.elements.length; i++) {
        result = new Origin(new Set<number>(),
          result.merge(this.origin(array.elements[i])).all());
      }
      return result;
    }
    if (expression instanceof ObjectLiteralExpr) {
      const object = expression as ObjectLiteralExpr;
      let result = Origin.NONE;
      for (let i = 0; i < object.properties.length; i++) {
        result = new Origin(new Set<number>(),
          result.merge(this.origin(object.properties[i].value)).all());
      }
      return result;
    }
    if (expression instanceof AssertionExpr) {
      return this.origin((expression as AssertionExpr).value);
    }
    if (expression instanceof AssignmentExpr) {
      return this.origin((expression as AssignmentExpr).value);
    }
    if (expression instanceof BinaryExpr) {
      return this.origin((expression as BinaryExpr).left)
        .merge(this.origin((expression as BinaryExpr).right));
    }
    if (expression instanceof UnaryExpr) {
      return this.origin((expression as UnaryExpr).expr);
    }
    if (expression instanceof ConditionalExpr) {
      const conditional = expression as ConditionalExpr;
      return this.origin(conditional.consequent)
        .merge(this.origin(conditional.alternate));
    }
    if (expression instanceof CallExpr) {
      const call = expression as CallExpr;
      const callee = call.callee;
      if (callee instanceof MemberAccessExpr && this.expressionShape(callee.obj).dimensions > 0
          && (callee.field === 'slice' || callee.field === 'concat')) {
        let nested = this.origin(callee.obj).all();
        if (callee.field === 'concat') {
          for (const argument of call.args) {
            nested = Origin.union(nested, this.origin(argument).all());
          }
        }
        // A new outer array owns its slots; reference-valued elements still alias.
        return new Origin(new Set<number>(), nested);
      }
      if (!resultShape.reference(this.owner.classes)) {
        return Origin.NONE;
      }
      if (call.callee instanceof MemberAccessExpr && call.callee.field === 'toSorted'
          && this.expressionShape(call.callee.obj).dimensions > 0) {
        let borrowed = this.origin(call.callee.obj);
        for (const argument of call.args) {
          borrowed = borrowed.merge(this.origin(argument));
        }
        return new Origin(new Set<number>(), borrowed.all());
      }
      const called = BorrowAnalyzer.calledFunction(call.callee);
      const summary = called === null ? undefined : this.summaries.get(called);
      let result = Origin.NONE;
      if (summary === undefined) {
        for (let i = 0; i < call.args.length; i++) {
          result = result.merge(this.origin(call.args[i]));
        }
        return result;
      }
      summary.returned.direct.forEach((index: number) => {
        if (index < call.args.length) {
          const argument = this.origin(call.args[index]);
          result = result.merge(summary.returned.projected.has(index)
            ? argument.member(true) : argument);
        }
      });
      summary.returned.nested.forEach((index: number) => {
        if (index < call.args.length) {
          result = new Origin(result.direct,
            Origin.union(result.nested, this.origin(call.args[index]).all()));
        }
      });
      return result;
    }
    if (expression instanceof AwaitExpression) {
      return this.origin((expression as AwaitExpression).callee);
    }
    return Origin.NONE;
  }

  private expressionShape(expression: ExpressionNode): Shape {
    if (expression instanceof AssertionExpr) {
      return this.owner.shape((expression as AssertionExpr).target);
    }
    if (expression instanceof IdentifierExpr) {
      const stored = this.shapes.get((expression as IdentifierExpr).name);
      return stored === undefined ? BorrowAnalyzer.unknownShape() : stored;
    }
    if (expression instanceof MemberAccessExpr) {
      return this.memberShape(this.expressionShape(
        (expression as MemberAccessExpr).obj), (expression as MemberAccessExpr).field);
    }
    if (expression instanceof IndexExpr) {
      const array = this.expressionShape((expression as IndexExpr).array);
      return array.dimensions > 0
        ? new Shape(array.name, array.dimensions - 1, array.unknown)
        : BorrowAnalyzer.unknownShape();
    }
    if (expression instanceof CallExpr) {
      const callee = expression.callee;
      if (callee instanceof MemberAccessExpr) {
        const receiver = this.expressionShape(callee.obj);
        if (receiver.dimensions > 0 && (callee.field === 'slice' || callee.field === 'concat' || callee.field === 'toSorted')) {
          return receiver;
        }
      }
      const called = BorrowAnalyzer.calledFunction((expression as CallExpr).callee);
      const fn = called === null ? undefined : this.owner.functions.get(called);
      return fn === undefined ? BorrowAnalyzer.unknownShape()
        : this.owner.shape(fn.returnType);
    }
    if (expression instanceof ArrayLiteralExpr) {
      const array = expression as ArrayLiteralExpr;
      const element = array.elements.length === 0
        ? BorrowAnalyzer.unknownShape() : this.expressionShape(array.elements[0]);
      return new Shape(element.name, element.dimensions + 1, element.unknown);
    }
    if (expression instanceof ObjectLiteralExpr || expression instanceof FunctionExpr) {
      return new Shape('function', 0, true);
    }
    if (expression instanceof LiteralExpr) {
      return BorrowAnalyzer.literalShape(expression as LiteralExpr);
    }
    if (expression instanceof AssignmentExpr) {
      return this.expressionShape((expression as AssignmentExpr).value);
    }
    if (expression instanceof AwaitExpression) {
      return this.expressionShape((expression as AwaitExpression).callee);
    }
    if (expression instanceof BinaryExpr && expression.op === BinaryOp.COALESCE) {
      const left = this.expressionShape(expression.left);
      const right = this.expressionShape(expression.right);
      if (!left.unknown && left.dimensions === 0
          && (left.name === 'null' || left.name === 'undefined')) {
        return right;
      }
      if (!right.unknown && right.dimensions === 0
          && (right.name === 'null' || right.name === 'undefined')) {
        return left;
      }
      if (left.name === right.name && left.dimensions === right.dimensions
          && left.unknown === right.unknown) {
        return left;
      }
      return BorrowAnalyzer.unknownShape();
    }
    if (expression instanceof BinaryExpr || expression instanceof UnaryExpr
        || expression instanceof ConditionalExpr
        || expression instanceof HasExpr || expression instanceof TemplateLiteralExpr) {
      return new Shape('string', 0, false);
    }
    return BorrowAnalyzer.unknownShape();
  }

  private merge(branch: BorrowAnalyzer): void {
    this.returned = this.returned.merge(branch.returned);
    branch.violations.forEach((violation: Violation, index: number) => {
      if (!this.violations.has(index)) {
        this.violations.set(index, violation);
      }
    });
    branch.origins.forEach((value: Origin, name: string) => {
      const existing = this.origins.get(name);
      this.origins.set(name, existing === undefined ? value : existing.merge(value));
    });
    branch.shapes.forEach((value: Shape, name: string) => {
      if (!this.shapes.has(name)) {
        this.shapes.set(name, value);
      }
    });
  }

  private loopFixedPoint(iteration: (body: BorrowAnalyzer) => void): void {
    let before = this.snapshotOrigins();
    let beforeShapes = this.snapshotShapes();
    do {
      before = this.snapshotOrigins();
      beforeShapes = this.snapshotShapes();
      const body = this.clone();
      iteration(body);
      this.merge(body);
    } while (!BorrowAnalyzer.originsEqual(before, this.origins)
      || !BorrowAnalyzer.shapesEqual(beforeShapes, this.shapes));
  }

  private snapshotOrigins(): Map<string, Origin> {
    const copy = new Map<string, Origin>();
    this.origins.forEach((value: Origin, name: string) => {
      copy.set(name, value);
    });
    return copy;
  }

  private snapshotShapes(): Map<string, Shape> {
    const copy = new Map<string, Shape>();
    this.shapes.forEach((value: Shape, name: string) => {
      copy.set(name, value);
    });
    return copy;
  }

  static originsEqual(left: Map<string, Origin>, right: Map<string, Origin>): boolean {
    if (left.size !== right.size) {
      return false;
    }
    let equal = true;
    left.forEach((value: Origin, name: string) => {
      const other = right.get(name);
      if (other === undefined || !value.equals(other)) {
        equal = false;
      }
    });
    return equal;
  }

  static shapesEqual(left: Map<string, Shape>, right: Map<string, Shape>): boolean {
    if (left.size !== right.size) {
      return false;
    }
    let equal = true;
    left.forEach((value: Shape, name: string) => {
      const other = right.get(name);
      if (other === undefined || other.name !== value.name
          || other.dimensions !== value.dimensions
          || other.unknown !== value.unknown) {
        equal = false;
      }
    });
    return equal;
  }

  private memberShape(owner: Shape, fieldName: string): Shape {
    if (owner.dimensions > 0 || owner.unknown) {
      return BorrowAnalyzer.unknownShape();
    }
    const declaration = this.owner.classes.get(BorrowShapeUtil.simple(owner.name));
    if (declaration === undefined) {
      return BorrowAnalyzer.unknownShape();
    }
    for (let i = 0; i < declaration.fields.length; i++) {
      if (declaration.fields[i].name === fieldName) {
        return this.owner.shape(declaration.fields[i].type);
      }
    }
    return BorrowAnalyzer.unknownShape();
  }

  static literalShape(literal: LiteralExpr): Shape {
    if (literal.value instanceof BooleanLiteral) {
      return new Shape('boolean', 0, false);
    }
    if (literal.value instanceof NumberLiteral) {
      return new Shape('number', 0, false);
    }
    if (literal.value instanceof StringLiteral) {
      return new Shape('string', 0, false);
    }
    return new Shape('null', 0, false);
  }

  static calledFunction(callee: ExpressionNode): string | null {
    return callee instanceof IdentifierExpr ? (callee as IdentifierExpr).name : null;
  }

  static unknownShape(): Shape {
    return new Shape('unknown', 0, true);
  }
}
