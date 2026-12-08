// CheckResult — port of deal.checker.CheckResult: the type checker's
// accumulated facts (typeMap, scopes, class provenance, narrowing, instanceof
// targets) published to the lowering phase.

import { AssignmentExpr, ClassDeclaration, ExpressionNode, IdentifierExpr, InstanceofExpr, StatementNode } from '../ast/nodes';
import { CheckedSelections } from './checked-selections';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DealType, TypeClass } from '../types/types';
import { ClassSymbol, Symbol, SymbolTable } from './symbols';

export class CheckResult {
  readonly typeMap: Map<ExpressionNode, DealType>;
  readonly symbolTable: SymbolTable;
  readonly scopeMap: Map<StatementNode, SymbolTable>;
  readonly diagnostics: CompilerDiagnostic[];
  readonly classScopes: Map<ClassDeclaration, SymbolTable>;
  readonly constructedClassDecls: Map<ExpressionNode, ClassDeclaration>;
  readonly exactClassDeclarations: Map<ExpressionNode, ClassSymbol>;
  readonly narrowedReads: Set<ExpressionNode>;
  readonly declaredPropertyTypes: Map<ExpressionNode, DealType>;
  readonly instanceofTargets: Map<InstanceofExpr, TypeClass>;
  readonly assignmentReads: Map<AssignmentExpr, DealType>;
  readonly declaredReadTypes: Map<ExpressionNode, DealType>;
  readonly resolvedBindings: Map<IdentifierExpr, Symbol>;
  readonly selections: CheckedSelections;

  constructor(typeMap: Map<ExpressionNode, DealType>, symbolTable: SymbolTable,
              scopeMap: Map<StatementNode, SymbolTable>, diagnostics: CompilerDiagnostic[],
              classScopes: Map<ClassDeclaration, SymbolTable>,
              constructedClassDecls: Map<ExpressionNode, ClassDeclaration>,
              exactClassDeclarations: Map<ExpressionNode, ClassSymbol>,
              narrowedReads: Set<ExpressionNode>,
              instanceofTargets: Map<InstanceofExpr, TypeClass>,
              declaredPropertyTypes: Map<ExpressionNode, DealType> = new Map<ExpressionNode, DealType>(),
              assignmentReads: Map<AssignmentExpr, DealType> = new Map<AssignmentExpr, DealType>(),
              declaredReadTypes: Map<ExpressionNode, DealType> = new Map<ExpressionNode, DealType>(),
              resolvedBindings: Map<IdentifierExpr, Symbol> = new Map<IdentifierExpr, Symbol>(),
              selections: CheckedSelections = new CheckedSelections()) {
    this.typeMap = typeMap;
    this.symbolTable = symbolTable;
    this.scopeMap = scopeMap;
    this.diagnostics = diagnostics;
    this.classScopes = classScopes;
    this.constructedClassDecls = constructedClassDecls;
    this.exactClassDeclarations = exactClassDeclarations;
    this.narrowedReads = narrowedReads;
    this.declaredPropertyTypes = declaredPropertyTypes;
    this.instanceofTargets = instanceofTargets;
    this.assignmentReads = assignmentReads;
    this.declaredReadTypes = declaredReadTypes;
    this.resolvedBindings = resolvedBindings;
    this.selections = selections;
  }

  identifierSymbol(identifier: IdentifierExpr): Symbol | null {
    const symbol = this.resolvedBindings.get(identifier);
    return symbol === undefined ? null : symbol;
  }
}
