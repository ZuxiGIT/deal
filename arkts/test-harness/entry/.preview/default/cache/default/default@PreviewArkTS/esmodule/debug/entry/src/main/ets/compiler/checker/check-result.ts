import type { ClassDeclaration, ExpressionNode, InstanceofExpr, StatementNode } from '../ast/nodes';
import type { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import type { DealType, TypeClass } from '../types/types';
import type { ClassSymbol, SymbolTable } from './symbols';
export class CheckResult {
    readonly typeMap: Map<ExpressionNode, DealType>;
    readonly symbolTable: SymbolTable;
    readonly scopeMap: Map<StatementNode, SymbolTable>;
    readonly diagnostics: CompilerDiagnostic[];
    readonly classScopes: Map<ClassDeclaration, SymbolTable>;
    readonly constructedClassDecls: Map<ExpressionNode, ClassDeclaration>;
    readonly exactClassDeclarations: Map<ExpressionNode, ClassSymbol>;
    readonly narrowedReads: Set<ExpressionNode>;
    readonly instanceofTargets: Map<InstanceofExpr, TypeClass>;
    constructor(typeMap: Map<ExpressionNode, DealType>, symbolTable: SymbolTable, scopeMap: Map<StatementNode, SymbolTable>, diagnostics: CompilerDiagnostic[], classScopes: Map<ClassDeclaration, SymbolTable>, constructedClassDecls: Map<ExpressionNode, ClassDeclaration>, exactClassDeclarations: Map<ExpressionNode, ClassSymbol>, narrowedReads: Set<ExpressionNode>, instanceofTargets: Map<InstanceofExpr, TypeClass>) {
        this.typeMap = typeMap;
        this.symbolTable = symbolTable;
        this.scopeMap = scopeMap;
        this.diagnostics = diagnostics;
        this.classScopes = classScopes;
        this.constructedClassDecls = constructedClassDecls;
        this.exactClassDeclarations = exactClassDeclarations;
        this.narrowedReads = narrowedReads;
        this.instanceofTargets = instanceofTargets;
    }
}
