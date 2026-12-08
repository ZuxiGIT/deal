// Definite-return analysis. Termination facts come only from the checked expression type.
import {
  Span, StatementNode, Block, IfStatement, ElseIfBranch, ElseBlockBranch, TryStatement,
  WhileStatement, ForStatement, ForOfStatement, ReturnStatement, ThrowStatement, BreakStatement,
  ContinueStatement, ExpressionStatement, ExpressionNode, LiteralExpr, BooleanLiteral
} from '../ast/nodes';

export class ReturnObligation {
  readonly span: Span;
  readonly explanation: string;

  constructor(span: Span, explanation: string) {
    this.span = span;
    this.explanation = explanation;
  }
}

export class ReturnAnalysis {
  static definitelyReturnsBlock(block: Block, terminates: (expression: ExpressionNode) => boolean = () => false): boolean {
    return new Analysis(terminates).returnsOnAllPaths(block);
  }

  static definitelyReturnsStmt(stmt: StatementNode): boolean {
    return new Analysis(() => false).returnsOnAllPaths(stmt);
  }

  static cannotCompleteNormally(stmt: StatementNode,
                                terminates: (expression: ExpressionNode) => boolean = () => false): boolean {
    return new Analysis(terminates).cannotCompleteNormally(stmt);
  }

  // JVM diagnostic notes intentionally use the syntax-only analysis.
  static unmetObligation(block: Block): ReturnObligation | null {
    return new Analysis(() => false).unmetObligation(block);
  }
}

class Analysis {
  private readonly terminates: (expression: ExpressionNode) => boolean;

  constructor(terminates: (expression: ExpressionNode) => boolean) {
    this.terminates = terminates;
  }

  unmetObligation(block: Block): ReturnObligation | null {
    if (this.returnsOnAllPaths(block)) {
      return null;
    }
    let representative: StatementNode = block;
    for (const statement of block.statements) {
      representative = statement;
      if (this.cannotCompleteNormally(statement)) {
        break;
      }
    }
    return this.unmetStatementObligation(representative)
      ?? new ReturnObligation(block.span,
        "Body's final reachable statement does not establish the required return or throw");
  }

  private unmetStatementObligation(statement: StatementNode): ReturnObligation | null {
    if (statement instanceof Block) {
      return statement.statements.length === 0
        ? new ReturnObligation(statement.span, 'Empty body has no required return or throw')
        : this.unmetObligation(statement);
    }
    if (statement instanceof IfStatement) {
      const alternative = statement.elseBranch;
      if (alternative === null) {
        return new ReturnObligation(statement.condition.span,
          'Conditional without an else does not establish return or throw on all paths');
      }
      if (!this.returnsOnAllPaths(statement.thenBlock)) {
        return this.unmetObligation(statement.thenBlock);
      }
      return alternative instanceof ElseIfBranch
        ? this.unmetStatementObligation(alternative.value)
        : this.unmetObligation((alternative as ElseBlockBranch).value);
    }
    if (statement instanceof TryStatement) {
      return this.unmetObligation(this.returnsOnAllPaths(statement.tryBlock)
        ? statement.catchBlock : statement.tryBlock);
    }
    if (statement instanceof ForStatement) {
      return new ReturnObligation(statement.span, 'Loop does not establish return or throw on every path');
    }
    if (statement instanceof WhileStatement) {
      return new ReturnObligation(statement.condition.span,
        'Loop does not satisfy the unconditional-return-before-any-possible-break rule; no iteration is assumed');
    }
    if (statement instanceof ForOfStatement) {
      return new ReturnObligation(statement.iterable.span,
        'Iteration does not establish a required return; no iteration is assumed');
    }
    if (statement instanceof BreakStatement || statement instanceof ContinueStatement) {
      return new ReturnObligation(statement.span, 'Loop transfer is not a return or throw');
    }
    return null;
  }

  returnsOnAllPaths(stmt: StatementNode): boolean {
    if (stmt instanceof ExpressionStatement && this.terminates(stmt.expr)) {
      return true;
    }
    if (stmt instanceof ReturnStatement || stmt instanceof ThrowStatement) {
      return true;
    }
    if (stmt instanceof Block) {
      for (const child of stmt.statements) {
        if (this.cannotCompleteNormally(child)) {
          return this.returnsOnAllPaths(child);
        }
      }
      return false;
    }
    if (stmt instanceof IfStatement) {
      const branch = stmt.elseBranch;
      if (branch === null || !this.returnsOnAllPaths(stmt.thenBlock)) {
        return false;
      }
      return branch instanceof ElseIfBranch ? this.returnsOnAllPaths(branch.value)
        : this.returnsOnAllPaths((branch as ElseBlockBranch).value);
    }
    if (stmt instanceof TryStatement) {
      return this.returnsOnAllPaths(stmt.tryBlock) && this.returnsOnAllPaths(stmt.catchBlock);
    }
    if (stmt instanceof ForStatement) {
      return (stmt.condition === null || this.isLiteralTrue(stmt.condition))
        && this.returnsOnAllPaths(stmt.body) && !this.containsBreak(stmt.body);
    }
    if (stmt instanceof WhileStatement) {
      return this.isLiteralTrue(stmt.condition) && this.returnsOnAllPaths(stmt.body)
        && !this.containsBreak(stmt.body);
    }
    return false;
  }

  cannotCompleteNormally(stmt: StatementNode): boolean {
    if (stmt instanceof ExpressionStatement && this.terminates(stmt.expr)) {
      return true;
    }
    if (stmt instanceof ReturnStatement || stmt instanceof ThrowStatement
        || stmt instanceof BreakStatement || stmt instanceof ContinueStatement) {
      return true;
    }
    if (stmt instanceof Block) {
      for (const child of stmt.statements) {
        if (this.cannotCompleteNormally(child)) {
          return true;
        }
      }
      return false;
    }
    if (stmt instanceof IfStatement) {
      const branch = stmt.elseBranch;
      if (branch === null || !this.cannotCompleteNormally(stmt.thenBlock)) {
        return false;
      }
      return branch instanceof ElseIfBranch ? this.cannotCompleteNormally(branch.value)
        : this.cannotCompleteNormally((branch as ElseBlockBranch).value);
    }
    if (stmt instanceof TryStatement) {
      return this.cannotCompleteNormally(stmt.tryBlock) && this.cannotCompleteNormally(stmt.catchBlock);
    }
    if (stmt instanceof ForStatement) {
      return (stmt.condition === null || this.isLiteralTrue(stmt.condition))
        && this.cannotCompleteNormally(stmt.body) && !this.containsBreak(stmt.body);
    }
    if (stmt instanceof WhileStatement) {
      return this.isLiteralTrue(stmt.condition) && this.cannotCompleteNormally(stmt.body)
        && !this.containsBreak(stmt.body);
    }
    return false;
  }

  private isLiteralTrue(expression: ExpressionNode): boolean {
    return expression instanceof LiteralExpr && expression.value instanceof BooleanLiteral
      && expression.value.value;
  }

  private containsBreak(stmt: StatementNode): boolean {
    if (stmt instanceof BreakStatement) {
      return true;
    }
    if (stmt instanceof Block) {
      for (const child of stmt.statements) {
        if (this.containsBreak(child)) {
          return true;
        }
        if (this.cannotCompleteNormally(child)) {
          return false;
        }
      }
      return false;
    }
    if (stmt instanceof IfStatement) {
      if (this.containsBreak(stmt.thenBlock)) {
        return true;
      }
      const branch = stmt.elseBranch;
      return branch === null ? false : branch instanceof ElseIfBranch
        ? this.containsBreak(branch.value) : this.containsBreak((branch as ElseBlockBranch).value);
    }
    if (stmt instanceof TryStatement) {
      return this.containsBreak(stmt.tryBlock) || this.containsBreak(stmt.catchBlock);
    }
    return false;
  }
}
