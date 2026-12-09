// Post-parse module and nested declaration checks, ported from the frozen
// deal.module.ModuleShapeValidator. This pass is used by explicit v1.6
// project admission before name resolution.
import {
  ProgramNode, StatementNode, ImportDeclaration, ExportDeclaration,
  FunctionDeclaration, ClassDeclaration, Block, VariableDeclaration,
  ReturnStatement, ThrowStatement, ExpressionStatement, DeleteStatement,
  IfStatement, ElseIfBranch, ElseBlockBranch, WhileStatement, ForStatement, ForOfStatement,
  TryStatement, ExpressionNode, AssertionExpr, InstanceofExpr, FunctionExpr,
  CallExpr, OptionalGuardExpr, OptionalChainExpr, MemberAccessExpr, IndexExpr, ArrayLiteralExpr, ObjectLiteralExpr,
  HasExpr, AssignmentExpr, BinaryExpr, UnaryExpr, ConditionalExpr,
  TemplateLiteralExpr, AwaitExpression
} from '../ast/nodes';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticCode } from '../diagnostics/diagnostic-code';

export class ModuleShapeValidator {
  static validate(program: ProgramNode, isDeclarationFile: boolean): CompilerDiagnostic[] {
    const diagnostics: CompilerDiagnostic[] = [];
    let seenNonImport: boolean = false;
    for (let i = 0; i < program.statements.length; i++) {
      const statement = program.statements[i];
      if (statement instanceof ImportDeclaration) {
        if (seenNonImport) {
          diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1048,
            'Import declaration must precede all other top-level declarations',
            statement.span.range()));
        }
      } else if (ModuleShapeValidator.isTopLevelDeclaration(statement)) {
        seenNonImport = true;
        if (!isDeclarationFile) {
          if (statement instanceof ExportDeclaration) {
            ModuleShapeValidator.checkExportedBody(statement as ExportDeclaration, diagnostics);
          } else if (statement instanceof FunctionDeclaration) {
            ModuleShapeValidator.checkBody(statement as FunctionDeclaration, diagnostics);
          }
        }
      } else if (!isDeclarationFile) {
        diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1049,
          'Only imports, functions, classes, and exports are allowed at module top level',
          statement.span.range()));
      }
      ModuleShapeValidator.checkTopLevelBody(statement, diagnostics, isDeclarationFile);
    }
    return diagnostics;
  }

  // Source-only closure lane, matching the JVM's separate declaration check.
  static validateDeclarationFile(program: ProgramNode): CompilerDiagnostic[] {
    const diagnostics: CompilerDiagnostic[] = [];
    for (const statement of program.statements) {
      if (!(statement instanceof ExportDeclaration || statement instanceof ClassDeclaration
          || statement instanceof ImportDeclaration)) {
        diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E7001,
          'Declaration files may only contain export declarations and class declarations', statement.span.range()));
      }
      if (statement instanceof ExportDeclaration) {
        const declaration = statement.declaration;
        if (declaration instanceof FunctionDeclaration && declaration.body.statements.length > 0) {
          diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E7001,
            "Exported function '" + declaration.name + "' in declaration file must not have a body",
            declaration.span.range()));
        }
      }
    }
    return diagnostics;
  }

  private static isTopLevelDeclaration(statement: StatementNode): boolean {
    return statement instanceof FunctionDeclaration || statement instanceof ClassDeclaration
      || statement instanceof ExportDeclaration;
  }

  private static checkExportedBody(statement: ExportDeclaration,
                                   diagnostics: CompilerDiagnostic[]): void {
    if (statement.declaration instanceof FunctionDeclaration) {
      ModuleShapeValidator.checkBody(statement.declaration as FunctionDeclaration, diagnostics);
    }
  }

  private static checkBody(declaration: FunctionDeclaration,
                           diagnostics: CompilerDiagnostic[]): void {
    if (declaration.isExternal) {
      diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1051,
        "Function declaration '" + declaration.name + "' must have a body in implementation files",
        declaration.span.range()));
    }
  }

  private static checkTopLevelBody(statement: StatementNode,
                                   diagnostics: CompilerDiagnostic[],
                                   isDeclarationFile: boolean): void {
    if (statement instanceof FunctionDeclaration) {
      ModuleShapeValidator.checkNested((statement as FunctionDeclaration).body, diagnostics, isDeclarationFile);
    } else if (statement instanceof ExportDeclaration) {
      ModuleShapeValidator.checkTopLevelBody((statement as ExportDeclaration).declaration,
        diagnostics, isDeclarationFile);
    }
  }

  private static checkNested(statement: StatementNode, diagnostics: CompilerDiagnostic[],
                             isDeclarationFile: boolean): void {
    if (statement instanceof ImportDeclaration) {
      diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1050,
        'Import declarations are only allowed at module top level', statement.span.range()));
    } else if (statement instanceof ExportDeclaration) {
      diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1050,
        'Export declarations are only allowed at module top level', statement.span.range()));
    } else if (statement instanceof Block) {
      for (let i = 0; i < (statement as Block).statements.length; i++) {
        ModuleShapeValidator.checkNested((statement as Block).statements[i], diagnostics, isDeclarationFile);
      }
    } else if (statement instanceof FunctionDeclaration) {
      const fn = statement as FunctionDeclaration;
      if (!isDeclarationFile) { ModuleShapeValidator.checkBody(fn, diagnostics); }
      ModuleShapeValidator.checkNested(fn.body, diagnostics, isDeclarationFile);
    } else if (statement instanceof ClassDeclaration) {
      const declaration = statement as ClassDeclaration;
      diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1057,
        "Local class declaration '" + declaration.name + "' is not allowed; classes are module-level",
        declaration.span.range()));
    } else if (statement instanceof VariableDeclaration) {
      ModuleShapeValidator.checkExpression((statement as VariableDeclaration).initializer, diagnostics, isDeclarationFile);
    } else if (statement instanceof ReturnStatement) {
      ModuleShapeValidator.checkExpression((statement as ReturnStatement).expr, diagnostics, isDeclarationFile);
    } else if (statement instanceof ThrowStatement) {
      ModuleShapeValidator.checkExpression((statement as ThrowStatement).expr, diagnostics, isDeclarationFile);
    } else if (statement instanceof ExpressionStatement) {
      ModuleShapeValidator.checkExpression((statement as ExpressionStatement).expr, diagnostics, isDeclarationFile);
    } else if (statement instanceof DeleteStatement) {
      ModuleShapeValidator.checkExpression((statement as DeleteStatement).target, diagnostics, isDeclarationFile);
    } else if (statement instanceof IfStatement) {
      const conditional = statement as IfStatement;
      ModuleShapeValidator.checkExpression(conditional.condition, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkNested(conditional.thenBlock, diagnostics, isDeclarationFile);
      if (conditional.elseBranch instanceof ElseIfBranch) {
        ModuleShapeValidator.checkNested((conditional.elseBranch as ElseIfBranch).value, diagnostics, isDeclarationFile);
      } else if (conditional.elseBranch instanceof ElseBlockBranch) {
        ModuleShapeValidator.checkNested((conditional.elseBranch as ElseBlockBranch).value, diagnostics, isDeclarationFile);
      }
    } else if (statement instanceof WhileStatement) {
      const loop = statement as WhileStatement;
      ModuleShapeValidator.checkExpression(loop.condition, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkNested(loop.body, diagnostics, isDeclarationFile);
    } else if (statement instanceof ForStatement) {
      const loop = statement as ForStatement;
      if (loop.initializer !== null) {
        ModuleShapeValidator.checkNested(loop.initializer, diagnostics, isDeclarationFile);
      }
      ModuleShapeValidator.checkExpression(loop.condition, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkExpression(loop.update, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkNested(loop.body, diagnostics, isDeclarationFile);
    } else if (statement instanceof ForOfStatement) {
      const loop = statement as ForOfStatement;
      ModuleShapeValidator.checkExpression(loop.iterable, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkNested(loop.body, diagnostics, isDeclarationFile);
    } else if (statement instanceof TryStatement) {
      const attempt = statement as TryStatement;
      ModuleShapeValidator.checkNested(attempt.tryBlock, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkNested(attempt.catchBlock, diagnostics, isDeclarationFile);
    }
  }

  private static checkExpression(expression: ExpressionNode | null,
                                 diagnostics: CompilerDiagnostic[],
                                 isDeclarationFile: boolean): void {
    if (expression === null) { return; }
    if (expression instanceof AssertionExpr) {
      ModuleShapeValidator.checkExpression((expression as AssertionExpr).value, diagnostics, isDeclarationFile);
    } else if (expression instanceof InstanceofExpr) {
      ModuleShapeValidator.checkExpression((expression as InstanceofExpr).value, diagnostics, isDeclarationFile);
    } else if (expression instanceof FunctionExpr) {
      ModuleShapeValidator.checkNested((expression as FunctionExpr).body, diagnostics, isDeclarationFile);
    } else if (expression instanceof CallExpr) {
      const call = expression as CallExpr;
      ModuleShapeValidator.checkExpression(call.callee, diagnostics, isDeclarationFile);
      for (let i = 0; i < call.args.length; i++) {
        ModuleShapeValidator.checkExpression(call.args[i], diagnostics, isDeclarationFile);
      }
    } else if (expression instanceof OptionalGuardExpr) {
      ModuleShapeValidator.checkExpression(expression.value, diagnostics, isDeclarationFile);
    } else if (expression instanceof OptionalChainExpr) {
      ModuleShapeValidator.checkExpression(expression.expression, diagnostics, isDeclarationFile);
    } else if (expression instanceof MemberAccessExpr) {
      ModuleShapeValidator.checkExpression((expression as MemberAccessExpr).obj, diagnostics, isDeclarationFile);
    } else if (expression instanceof IndexExpr) {
      const index = expression as IndexExpr;
      ModuleShapeValidator.checkExpression(index.array, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkExpression(index.index, diagnostics, isDeclarationFile);
    } else if (expression instanceof ArrayLiteralExpr) {
      const elements = (expression as ArrayLiteralExpr).elements;
      for (let i = 0; i < elements.length; i++) { ModuleShapeValidator.checkExpression(elements[i], diagnostics, isDeclarationFile); }
    } else if (expression instanceof ObjectLiteralExpr) {
      const properties = (expression as ObjectLiteralExpr).properties;
      for (let i = 0; i < properties.length; i++) {
        ModuleShapeValidator.checkExpression(properties[i].key, diagnostics, isDeclarationFile);
        ModuleShapeValidator.checkExpression(properties[i].value, diagnostics, isDeclarationFile);
      }
    } else if (expression instanceof HasExpr) {
      const has = expression as HasExpr;
      ModuleShapeValidator.checkExpression(has.obj, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkExpression(has.key, diagnostics, isDeclarationFile);
    } else if (expression instanceof AssignmentExpr) {
      const assignment = expression as AssignmentExpr;
      ModuleShapeValidator.checkExpression(assignment.target, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkExpression(assignment.value, diagnostics, isDeclarationFile);
    } else if (expression instanceof BinaryExpr) {
      const binary = expression as BinaryExpr;
      ModuleShapeValidator.checkExpression(binary.left, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkExpression(binary.right, diagnostics, isDeclarationFile);
    } else if (expression instanceof UnaryExpr) {
      ModuleShapeValidator.checkExpression((expression as UnaryExpr).expr, diagnostics, isDeclarationFile);
    } else if (expression instanceof ConditionalExpr) {
      const conditional = expression as ConditionalExpr;
      ModuleShapeValidator.checkExpression(conditional.condition, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkExpression(conditional.consequent, diagnostics, isDeclarationFile);
      ModuleShapeValidator.checkExpression(conditional.alternate, diagnostics, isDeclarationFile);
    } else if (expression instanceof TemplateLiteralExpr) {
      const parts = (expression as TemplateLiteralExpr).parts;
      for (let i = 0; i < parts.length; i++) { ModuleShapeValidator.checkExpression(parts[i], diagnostics, isDeclarationFile); }
    } else if (expression instanceof AwaitExpression) {
      ModuleShapeValidator.checkExpression((expression as AwaitExpression).callee, diagnostics, isDeclarationFile);
    }
  }
}
