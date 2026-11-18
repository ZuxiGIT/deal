import { Block, ClassDeclaration, FunctionDeclaration, VariableDeclaration, ReturnStatement, IfStatement, ElseIfBranch, WhileStatement, ForOfStatement, TryStatement, BreakStatement, ContinueStatement, ExpressionStatement, ImportDeclaration, ExportDeclaration, DeleteStatement, ThrowStatement, FunctionExpr, LiteralExpr, IdentifierExpr, BinaryExpr, UnaryExpr, AssertionExpr, InstanceofExpr, CallExpr, MemberAccessExpr, IndexExpr, ArrayLiteralExpr, ObjectLiteralExpr, HasExpr, AssignmentExpr, TemplateLiteralExpr, AwaitExpression, NamedType, QualifiedType, ArrayTypeNode, NullableType, NullLiteral, BooleanLiteral, NumberLiteral, BinaryOp, UnaryOp } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import type { Span, StatementNode, ExpressionNode, TypeNode, ClassField, ElseBlockBranch, Property, ProgramNode } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import { CompilerDiagnostic } from "@bundle:dev.deal.harness/entry/ets/compiler/diagnostics/compiler-diagnostic";
import { DiagnosticCode } from "@bundle:dev.deal.harness/entry/ets/compiler/diagnostics/diagnostic-code";
import { DiagnosticRange } from "@bundle:dev.deal.harness/entry/ets/compiler/diagnostics/range";
import { CanonicalClassIdentity } from "@bundle:dev.deal.harness/entry/ets/compiler/identity/identity";
import { TypeNull, TypeUndefined, TypeUnknown, TypeVoid, TypeBoolean, TypeNumber, TypeString, TypeTable, TypeErrorType, TypeArray, TypeNullable, TypeClass, TypeFunc, Types } from "@bundle:dev.deal.harness/entry/ets/compiler/types/types";
import type { DealType } from "@bundle:dev.deal.harness/entry/ets/compiler/types/types";
import { CheckResult } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/check-result";
import { NameResolver } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/name-resolver";
import { NullNarrowing } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/null-narrowing";
import { ReturnAnalysis } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/return-analysis";
import { StructMap } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/struct-map";
import { ClassSymbol, FunctionSymbol, IntrinsicSymbol, ModuleSymbol, VariableSymbol } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/symbols";
import type { Symbol, SymbolTable } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/symbols";
// Identity sets (symbols compare by reference).
function bindingContains(set: Symbol[], sym: Symbol): boolean {
    for (let i = 0; i < set.length; i++) {
        if (set[i] === sym) {
            return true;
        }
    }
    return false;
}
function bindingAdd(set: Symbol[], sym: Symbol): void {
    if (!bindingContains(set, sym)) {
        set.push(sym);
    }
}
function bindingAddAll(set: Symbol[], others: Symbol[]): void {
    for (let i = 0; i < others.length; i++) {
        bindingAdd(set, others[i]);
    }
}
function findField(fields: ClassField[], name: string): ClassField | null {
    for (let i = 0; i < fields.length; i++) {
        if (fields[i].name === name) {
            return fields[i];
        }
    }
    return null;
}
export class TypeChecker {
    private modulePath: string;
    private rootTable: SymbolTable;
    private nameResolver: NameResolver;
    private scopeMap: Map<StatementNode, SymbolTable>;
    private diagnostics: CompilerDiagnostic[] = [];
    private typeMap: Map<ExpressionNode, DealType> = new Map<ExpressionNode, DealType>();
    private narrowing: NullNarrowing = new NullNarrowing();
    private expectedType: DealType | null = null;
    private contextualReadPosition = false;
    private pendingContextualReadPosition = false;
    private contextualClassDecl: ClassSymbol | null = null;
    private constructedClassDecls: Map<ExpressionNode, ClassSymbol> = new Map<ExpressionNode, ClassSymbol>();
    private exactClassDecls: Map<ExpressionNode, ClassSymbol> = new Map<ExpressionNode, ClassSymbol>();
    private constructedDeclNodes: Map<ExpressionNode, ClassDeclaration> = new Map<ExpressionNode, ClassDeclaration>();
    private narrowedReads: Set<ExpressionNode> = new Set<ExpressionNode>();
    private instanceofTargets: Map<InstanceofExpr, TypeClass> = new Map<InstanceofExpr, TypeClass>();
    private tryAssignments: Symbol[][] = [];
    private insideAsyncFunction = false;
    private directAwaitCallee: CallExpr | null = null;
    private currentReturnType: DealType | null = null;
    private currentReturnContext: ClassSymbol | null = null;
    private currentScope: SymbolTable;
    private loopDepth: number = 0;
    private loopAssignments: Symbol[][] = [];
    private loopSavedNarrowing: NullNarrowing[] = [];
    private pendingScopes: PendingScope[] = [];
    private assignmentTargetMode = false;
    private classDeclarationScopes: Map<ClassDeclaration, SymbolTable> = new Map<ClassDeclaration, SymbolTable>();
    private jsonableClassDeps: StructMap<CanonicalClassIdentity, CanonicalClassIdentity[]> = new StructMap<CanonicalClassIdentity, CanonicalClassIdentity[]>((a, b) => a.equals(b));
    private jsonableClassSpans: StructMap<CanonicalClassIdentity, Span> = new StructMap<CanonicalClassIdentity, Span>((a, b) => a.equals(b));
    private constructor(modulePath: string, rootTable: SymbolTable, nameResolver: NameResolver, scopeMap: Map<StatementNode, SymbolTable>) {
        this.modulePath = modulePath;
        this.rootTable = rootTable;
        this.nameResolver = nameResolver;
        this.scopeMap = scopeMap;
        this.currentScope = rootTable;
    }
    static check(modulePath: string, symbolTable: SymbolTable, nameResolver: NameResolver, program: ProgramNode): CheckResult {
        const scopeMap = nameResolver.scopeMapValue();
        const checker = new TypeChecker(modulePath, symbolTable, nameResolver, scopeMap);
        checker.pushPendingScopeStmts(program.statements, symbolTable);
        checker.walkStatements(program.statements);
        checker.detectJsonableCycles();
        return new CheckResult(new Map<ExpressionNode, DealType>(checker.typeMap), checker.rootTable, new Map<StatementNode, SymbolTable>(scopeMap), checker.diagnostics.slice(), new Map<ClassDeclaration, SymbolTable>(checker.classDeclarationScopes), new Map<ExpressionNode, ClassDeclaration>(checker.constructedDeclNodes), new Map<ExpressionNode, ClassSymbol>(checker.exactClassDecls), new Set<ExpressionNode>(checker.narrowedReads), new Map<InstanceofExpr, TypeClass>(checker.instanceofTargets));
    }
    // =======================================================================
    // Statement walking (scope-aware)
    // =======================================================================
    private walkStatements(statements: StatementNode[]): void {
        for (let i = 0; i < statements.length; i++) {
            this.walkStatement(statements[i]);
        }
    }
    private walkStatement(stmt: StatementNode): void {
        const blockScope = stmt instanceof Block;
        const shadowScope = blockScope;
        if (shadowScope) {
            this.narrowing.pushShadowFrame();
        }
        const savedScope = this.currentScope;
        const stmtScope = this.scopeMap.get(stmt);
        if (blockScope) {
            this.pushPendingScope(stmt as Block, stmtScope);
        }
        if (stmtScope !== undefined) {
            this.currentScope = stmtScope;
            this.nameResolver.setCurrentScope(stmtScope);
        }
        if (stmt instanceof VariableDeclaration) {
            this.checkVariableDeclaration(stmt);
        }
        else if (stmt instanceof FunctionDeclaration) {
            this.checkFunctionDeclaration(stmt);
        }
        else if (stmt instanceof ClassDeclaration) {
            this.checkClassDeclaration(stmt);
        }
        else if (stmt instanceof ReturnStatement) {
            this.checkReturnStatement(stmt);
        }
        else if (stmt instanceof IfStatement) {
            this.checkIfStatement(stmt);
        }
        else if (stmt instanceof WhileStatement) {
            this.checkWhileStatement(stmt);
        }
        else if (stmt instanceof ForOfStatement) {
            this.checkForOfStatement(stmt);
        }
        else if (stmt instanceof BreakStatement) {
            this.checkBreak(stmt);
        }
        else if (stmt instanceof ContinueStatement) {
            this.checkContinue(stmt);
        }
        else if (stmt instanceof ExpressionStatement) {
            this.checkExpression(stmt.expr);
        }
        else if (stmt instanceof ImportDeclaration) {
            // already resolved
        }
        else if (stmt instanceof ExportDeclaration) {
            this.walkStatement(stmt.declaration);
        }
        else if (stmt instanceof DeleteStatement) {
            this.checkDeleteStatement(stmt);
        }
        else if (stmt instanceof TryStatement) {
            this.checkTryStatement(stmt);
        }
        else if (stmt instanceof ThrowStatement) {
            this.checkThrowStatement(stmt);
        }
        else if (stmt instanceof Block) {
            this.walkStatements(stmt.statements);
        }
        this.currentScope = savedScope;
        this.nameResolver.setCurrentScope(savedScope);
        if (shadowScope) {
            this.narrowing.popShadowFrame();
        }
        if (blockScope) {
            this.pendingScopes.pop();
        }
    }
    private pushPendingScope(block: Block, scope: SymbolTable | undefined): void {
        this.pushPendingScopeStmts(block.statements, scope);
    }
    private pushPendingScopeStmts(statements: StatementNode[], scope: SymbolTable | undefined): void {
        const names: Set<string> = new Set<string>();
        if (scope !== undefined) {
            for (let i = 0; i < statements.length; i++) {
                const child = statements[i];
                if (child instanceof VariableDeclaration && scope.containsLocally(child.name)) {
                    names.add(child.name);
                }
                else if (scope !== this.rootTable && child instanceof FunctionDeclaration) {
                    names.add(child.name);
                }
            }
        }
        this.pendingScopes.push(new PendingScope(scope, names));
    }
    // =======================================================================
    // Class declaration — @jsonable field validation (D3)
    // =======================================================================
    private checkClassDeclaration(cd: ClassDeclaration): void {
        this.classDeclarationScopes.set(cd, this.currentScope);
        const fieldTypes: Map<ClassField, DealType> = new Map<ClassField, DealType>();
        for (let i = 0; i < cd.fields.length; i++) {
            const field = cd.fields[i];
            fieldTypes.set(field, this.nameResolver.resolveTypeNode(field.type));
        }
        if (!cd.isJsonable()) {
            return;
        }
        const identity = this.jsonableIdentityOf(cd);
        if (identity === null) {
            return;
        }
        this.jsonableClassSpans.put(identity, cd.span);
        const deps: CanonicalClassIdentity[] = [];
        for (let i = 0; i < cd.fields.length; i++) {
            const cf = cd.fields[i];
            const fieldType = fieldTypes.get(cf);
            if (fieldType === undefined || fieldType === TypeErrorType.INSTANCE) {
                continue;
            }
            if (!this.isJsonableType(fieldType)) {
                this.error(DiagnosticCode.E4007, 'Field type is not jsonable: ' + TypeChecker.typeName(fieldType), cf.span);
            }
            this.collectJsonableClassDeps(fieldType, deps);
        }
        if (deps.length > 0) {
            this.jsonableClassDeps.put(identity, deps);
        }
    }
    private isJsonableType(t: DealType): boolean {
        if (t instanceof TypeNull) {
            return true;
        }
        if (t instanceof TypeUndefined) {
            return true;
        }
        if (t instanceof TypeUnknown) {
            return false;
        }
        if (t instanceof TypeVoid) {
            return false;
        }
        if (t instanceof TypeBoolean) {
            return true;
        }
        if (t instanceof TypeNumber) {
            return true;
        }
        if (t instanceof TypeString) {
            return true;
        }
        if (t instanceof TypeTable) {
            return true;
        }
        if (t instanceof TypeArray) {
            return this.isJsonableType(t.element);
        }
        if (t instanceof TypeNullable) {
            return this.isJsonableType(t.inner);
        }
        if (t instanceof TypeClass) {
            return this.isJsonableClass(t);
        }
        return false;
    }
    private isJsonableClass(cls: TypeClass): boolean {
        return this.isFunctionExportedFromClassModule(cls, cls.name + '$fromJson')
            && this.isFunctionExportedFromClassModule(cls, cls.name + '$toJson');
    }
    private jsonableIdentityOf(cd: ClassDeclaration): CanonicalClassIdentity | null {
        const sym = this.currentScope.resolve(cd.name);
        if (sym instanceof ClassSymbol) {
            return sym.identity;
        }
        const moduleIdentity = this.nameResolver.moduleIdentity();
        return moduleIdentity === null ? null : new CanonicalClassIdentity(moduleIdentity, cd.name);
    }
    private isFunctionExportedFromClassModule(cls: TypeClass, functionName: string): boolean {
        return this.nameResolver.isFunctionExportedFromIdentity(cls.identity.moduleIdentity, functionName);
    }
    private resolveClassSymbol(cls: TypeClass): ClassSymbol | null {
        const provider = cls.providerModule;
        if (provider !== null) {
            return this.resolveProviderClassSymbol(cls);
        }
        const local = this.exactLocalClassSymbol(cls);
        if (local !== null) {
            return local;
        }
        return this.nameResolver.resolveClassSymbol(cls);
    }
    private resolveProviderClassSymbol(cls: TypeClass): ClassSymbol | null {
        const provider = cls.providerModule;
        if (provider === null || provider.length === 0) {
            return null;
        }
        const sym = this.nameResolver.resolveClassSymbolByPath(cls.name, provider);
        if (sym === null || cls.identity === null || sym.identity === null
            || !cls.identity.equals(sym.identity)) {
            return null;
        }
        return sym;
    }
    private exactLocalClassSymbol(cls: TypeClass): ClassSymbol | null {
        const sym = this.currentScope.resolve(cls.name);
        if (sym instanceof ClassSymbol
            && sym.identity !== null && sym.identity.equals(cls.identity)) {
            return sym;
        }
        return null;
    }
    private exactReceiverClassSymbol(receiver: ExpressionNode, cls: TypeClass): ClassSymbol | null {
        const recorded = receiver === null ? undefined : this.exactClassDecls.get(receiver);
        if (recorded !== undefined && cls.identity !== null
            && recorded.identity !== null && recorded.identity.equals(cls.identity)) {
            return recorded;
        }
        if (!(receiver instanceof IdentifierExpr)) {
            return null;
        }
        const sym = this.resolveVisibleBinding(receiver.name);
        if (!(sym instanceof VariableSymbol)) {
            return null;
        }
        const exact = this.exactBindingClassSymbol(sym);
        if (exact !== null && cls.identity !== null && exact.identity.equals(cls.identity)) {
            return exact;
        }
        return null;
    }
    private exactBindingClassSymbol(variable: VariableSymbol): ClassSymbol | null {
        if (variable.declaredClass !== null) {
            return variable.declaredClass;
        }
        const declaredType = variable.declaredType;
        return declaredType === null
            ? null : TypeChecker.exactAnnotationClassSymbol(this.currentScope, declaredType);
    }
    private recordExactClassDecl(expr: ExpressionNode, type: DealType, decl: ClassSymbol | null): void {
        if (expr === null || decl === null) {
            return;
        }
        const element = TypeChecker.innermostElementType(type);
        if (!(element instanceof TypeClass)) {
            return;
        }
        if (element.identity === null || decl.identity === null
            || !element.identity.equals(decl.identity)) {
            return;
        }
        this.exactClassDecls.set(expr, decl);
    }
    private recordInferredClassDecl(expr: ExpressionNode, type: DealType): void {
        if (expr === null || this.exactClassDecls.has(expr)) {
            return;
        }
        const element = TypeChecker.innermostElementType(type);
        if (!(element instanceof TypeClass) || element.providerModule === null) {
            return;
        }
        this.recordExactClassDecl(expr, type, this.resolveProviderClassSymbol(element));
    }
    private providerClassDeclsOf(paramTypes: DealType[] | null): (ClassSymbol | null)[] | null {
        if (paramTypes === null) {
            return null;
        }
        const decls: (ClassSymbol | null)[] = [];
        for (let i = 0; i < paramTypes.length; i++) {
            const element = paramTypes[i] === null ? null : TypeChecker.innermostElementType(paramTypes[i]);
            decls.push(element instanceof TypeClass ? this.resolveProviderClassSymbol(element) : null);
        }
        return decls;
    }
    private exactFieldClassSymbol(owner: ClassSymbol, fieldTypeNode: TypeNode, resolvedFieldType: DealType): ClassSymbol | null {
        const element = TypeChecker.innermostElementType(resolvedFieldType);
        if (!(element instanceof TypeClass)) {
            return null;
        }
        const decl = this.nameResolver.resolveTypeNodeClassSymbolInModule(fieldTypeNode, owner.modulePath);
        if (decl === null || element.identity === null || !element.identity.equals(decl.identity)) {
            return null;
        }
        return decl;
    }
    static innermostElementType(type: DealType | null): DealType | null {
        let current = type;
        while (current !== null) {
            if (current instanceof TypeArray) {
                current = current.element;
                continue;
            }
            if (current instanceof TypeNullable) {
                current = current.inner;
                continue;
            }
            return current;
        }
        return null;
    }
    static exactAnnotationClassSymbol(scope: SymbolTable | null, tn: TypeNode | null): ClassSymbol | null {
        if (scope === null || tn === null) {
            return null;
        }
        if (tn instanceof NamedType) {
            const sym = scope.resolve(tn.name);
            return sym instanceof ClassSymbol ? sym : null;
        }
        if (tn instanceof QualifiedType) {
            const sym = scope.resolve(tn.moduleName);
            if (sym instanceof ModuleSymbol) {
                const cs = (sym as ModuleSymbol).classSymbols.get(tn.typeName);
                return cs === undefined ? null : cs;
            }
            return null;
        }
        if (tn instanceof NullableType) {
            return TypeChecker.exactAnnotationClassSymbol(scope, tn.innerType);
        }
        if (tn instanceof ArrayTypeNode) {
            return TypeChecker.exactAnnotationClassSymbol(scope, tn.elementType);
        }
        return null;
    }
    private collectJsonableClassDeps(t: DealType, deps: CanonicalClassIdentity[]): void {
        if (t instanceof TypeClass) {
            if (this.isJsonableClass(t)) {
                deps.push(t.identity);
            }
        }
        else if (t instanceof TypeArray) {
            this.collectJsonableClassDeps(t.element, deps);
        }
        else if (t instanceof TypeNullable) {
            this.collectJsonableClassDeps(t.inner, deps);
        }
    }
    // =======================================================================
    // Jsonable cycle detection (D3)
    // =======================================================================
    private detectJsonableCycles(): void {
        if (this.jsonableClassDeps.isEmpty()) {
            return;
        }
        const color: StructMap<CanonicalClassIdentity, number> = new StructMap<CanonicalClassIdentity, number>((a, b) => a.equals(b));
        const parent: StructMap<CanonicalClassIdentity, CanonicalClassIdentity> = new StructMap<CanonicalClassIdentity, CanonicalClassIdentity>((a, b) => a.equals(b));
        const keys = this.jsonableClassDeps.keySet();
        for (let i = 0; i < keys.length; i++) {
            color.put(keys[i], 0 as number);
        }
        for (let i = 0; i < keys.length; i++) {
            if (color.get(keys[i]) === 0) {
                this.dfsDetectCycle(keys[i], color, parent);
            }
        }
    }
    private dfsDetectCycle(node: CanonicalClassIdentity, color: StructMap<CanonicalClassIdentity, number>, parent: StructMap<CanonicalClassIdentity, CanonicalClassIdentity>): void {
        color.put(node, 1 as number);
        const deps = this.jsonableClassDeps.get(node);
        const depList: CanonicalClassIdentity[] = deps === undefined ? [] : deps;
        for (let i = 0; i < depList.length; i++) {
            const neighbor = depList[i];
            const neighborColor = color.get(neighbor);
            if (neighborColor === undefined) {
                continue;
            }
            if (neighborColor === 1) {
                const cyclePath: string[] = [];
                cyclePath.push(neighbor.className);
                let cur: CanonicalClassIdentity | null = node;
                while (cur !== null && !cur.equals(neighbor)) {
                    cyclePath.push(cur.className);
                    const p = parent.get(cur);
                    cur = p === undefined ? null : p;
                }
                cyclePath.push(neighbor.className);
                let pathStr = '';
                for (let j = 0; j < cyclePath.length; j++) {
                    if (j > 0) {
                        pathStr += ' → ';
                    }
                    pathStr += cyclePath[j];
                }
                const span = this.jsonableClassSpans.get(node);
                if (span !== undefined) {
                    this.error(DiagnosticCode.E4008, 'Circular @jsonable class dependency: ' + pathStr, span);
                }
                else {
                    this.diagnostics.push(new CompilerDiagnostic(DiagnosticCode.E4008.code, 'error', 'Circular @jsonable class dependency: ' + pathStr, DiagnosticRange.synthetic(this.modulePath), null));
                }
            }
            else if (neighborColor === 0) {
                parent.put(neighbor, node);
                this.dfsDetectCycle(neighbor, color, parent);
            }
        }
        color.put(node, 2 as number);
    }
    // =======================================================================
    // Variable declaration
    // =======================================================================
    private checkVariableDeclaration(vd: VariableDeclaration): void {
        let targetType: DealType | null;
        const typeAnnotation = vd.typeAnnotation;
        if (typeAnnotation !== null) {
            targetType = this.nameResolver.resolveTypeNode(typeAnnotation);
        }
        else {
            targetType = null;
        }
        const savedExpected = this.expectedType;
        const savedContextualClass = this.contextualClassDecl;
        this.expectedType = targetType;
        this.contextualClassDecl = null;
        if (typeAnnotation !== null) {
            const declSym = this.currentScope.resolveLocal(vd.name);
            if (declSym instanceof VariableSymbol) {
                this.contextualClassDecl = declSym.declaredClass !== null
                    ? declSym.declaredClass
                    : TypeChecker.exactAnnotationClassSymbol(this.currentScope, typeAnnotation);
            }
        }
        const exprType = this.checkContextualReadPosition(vd.initializer);
        if (exprType instanceof TypeVoid) {
            this.error(DiagnosticCode.E3001, 'Void results cannot initialize bindings', vd.initializer.span);
        }
        this.expectedType = savedExpected;
        this.contextualClassDecl = savedContextualClass;
        const initDeclaredClass = this.declaredClassOf(vd.initializer);
        for (let i = 0; i < this.pendingScopes.length; i++) {
            const ps = this.pendingScopes[i];
            if (ps.scope === this.currentScope) {
                ps.remaining.delete(vd.name);
                break;
            }
        }
        const outerNarrowed = this.narrowing.getNarrowedType(vd.name);
        if (outerNarrowed !== null) {
            this.narrowing.onAssignment(vd.name);
            this.narrowing.recordShadowed(vd.name, outerNarrowed);
        }
        if (exprType !== TypeErrorType.INSTANCE) {
            if (targetType === null) {
                targetType = this.inferTypeFromExpression(vd.initializer, exprType);
                if (targetType !== null) {
                    const sym = this.currentScope.resolve(vd.name);
                    if (sym instanceof VariableSymbol && sym.type === null) {
                        const provenance = sym.declaredClass !== null ? sym.declaredClass : initDeclaredClass;
                        this.currentScope.defineReplace(vd.name, new VariableSymbol(vd.name, targetType, false, provenance, sym.declaredType));
                    }
                }
            }
            if (targetType !== null) {
                this.checkAssignment(targetType, exprType, vd.initializer.span);
                const targetSym = this.currentScope.resolveLocal(vd.name);
                const targetDecl = targetSym instanceof VariableSymbol ? targetSym.declaredClass : null;
                this.checkClassProvenance(targetDecl, targetType, initDeclaredClass, exprType, vd.initializer.span);
            }
        }
        this.recordDeclaration(vd.name);
    }
    private recordDeclaration(varName: string): void {
        this.narrowing.onAssignment(varName);
    }
    private recordAssignment(varName: string): void {
        this.narrowing.onAssignment(varName);
        if (this.loopAssignments.length === 0 && this.tryAssignments.length === 0) {
            return;
        }
        const binding = this.resolveVisibleBinding(varName);
        if (binding === null) {
            return;
        }
        if (this.loopAssignments.length > 0) {
            bindingAdd(this.loopAssignments[this.loopAssignments.length - 1], binding);
        }
        if (this.tryAssignments.length > 0) {
            bindingAdd(this.tryAssignments[this.tryAssignments.length - 1], binding);
        }
    }
    // =======================================================================
    // Function declaration
    // =======================================================================
    private checkFunctionDeclaration(fd: FunctionDeclaration): void {
        for (let i = 0; i < this.pendingScopes.length; i++) {
            const ps = this.pendingScopes[i];
            const parent = this.currentScope.parent();
            if (ps.scope === parent) {
                ps.remaining.delete(fd.name);
                break;
            }
        }
        let funcType: TypeFunc | null = null;
        const parent = this.currentScope.parent();
        const sym = parent === null ? null : parent.resolveLocal(fd.name);
        if (sym instanceof FunctionSymbol) {
            funcType = sym.funcType;
        }
        const savedReturnType = this.currentReturnType;
        const savedReturnContext = this.currentReturnContext;
        const savedInsideAsync = this.insideAsyncFunction;
        if (funcType !== null) {
            this.currentReturnType = funcType.returnType;
            this.currentReturnContext = TypeChecker.exactAnnotationClassSymbol(this.currentScope, fd.returnType);
            this.insideAsyncFunction = funcType.isAsync;
        }
        this.swapFunctionFlow(() => {
            this.walkStatement(fd.body);
        });
        if (funcType !== null && !fd.isExternal) {
            const retType = funcType.returnType;
            const fallthroughs = ReturnAnalysis.tryCatchFallthroughs(fd.body);
            for (let i = 0; i < fallthroughs.length; i++) {
                this.error(DiagnosticCode.E5002, "Function '" + fd.name + "' must return on all paths:"
                    + ' the catch block of a definitely-returning try must also definitely return or throw', fallthroughs[i].catchBlock.span);
            }
            if (fallthroughs.length === 0
                && !(retType instanceof TypeVoid)
                && !ReturnAnalysis.definitelyReturnsBlock(fd.body)) {
                this.error(DiagnosticCode.E5002, "Function '" + fd.name + "' must return a value on all paths", fd.span);
            }
        }
        this.currentReturnType = savedReturnType;
        this.currentReturnContext = savedReturnContext;
        this.insideAsyncFunction = savedInsideAsync;
    }
    // Swaps the flow-sensitive state for a nested function body (no captured
    // narrowing; isolated loop/try bookkeeping).
    private swapFunctionFlow(body: () => void): void {
        const savedNarrowing = this.narrowing;
        const savedLoopAssignments = this.loopAssignments;
        const savedTryAssignments = this.tryAssignments;
        const savedLoopSavedNarrowing = this.loopSavedNarrowing;
        const savedLoopDepth = this.loopDepth;
        this.narrowing = new NullNarrowing();
        this.loopAssignments = [];
        this.tryAssignments = [];
        this.loopSavedNarrowing = [];
        this.loopDepth = 0;
        body();
        this.narrowing = savedNarrowing;
        this.loopAssignments = savedLoopAssignments;
        this.tryAssignments = savedTryAssignments;
        this.loopSavedNarrowing = savedLoopSavedNarrowing;
        this.loopDepth = savedLoopDepth;
    }
    // =======================================================================
    // Return statement
    // =======================================================================
    private checkReturnStatement(rs: ReturnStatement): void {
        const retExpr = rs.expr;
        if (retExpr !== null) {
            const returnType = this.currentReturnType;
            if (returnType === null) {
                this.checkExpression(retExpr);
                return;
            }
            const savedExpected = this.expectedType;
            const savedContextual = this.contextualClassDecl;
            this.expectedType = returnType;
            if (this.currentReturnContext !== null && this.contextualClassDecl === null) {
                this.contextualClassDecl = this.currentReturnContext;
            }
            const exprType = this.checkContextualReadPosition(retExpr);
            this.expectedType = savedExpected;
            this.contextualClassDecl = savedContextual;
            if (exprType === TypeErrorType.INSTANCE) {
                return;
            }
            if (returnType instanceof TypeVoid || !this.isAssignable(returnType, exprType)) {
                if (!this.reportClassProviderCrossing(returnType, exprType, retExpr.span)) {
                    this.error(DiagnosticCode.E5003, 'Return type mismatch: expected ' + TypeChecker.typeName(returnType)
                        + ', got ' + TypeChecker.typeName(exprType), retExpr.span);
                }
            }
        }
        else {
            if (this.currentReturnType !== null && !(this.currentReturnType instanceof TypeVoid)) {
                this.error(DiagnosticCode.E5003, 'Return type mismatch: expected ' + TypeChecker.typeName(this.currentReturnType)
                    + ', got undefined', rs.span);
            }
        }
    }
    // =======================================================================
    // If statement
    // =======================================================================
    private checkIfStatement(is: IfStatement): void {
        const savedExpected = this.expectedType;
        this.expectedType = TypeBoolean.INSTANCE;
        const condType = this.checkContextualReadPosition(is.condition);
        this.expectedType = savedExpected;
        if (condType !== TypeErrorType.INSTANCE && !(condType instanceof TypeBoolean)) {
            this.error(DiagnosticCode.E3007, 'If condition must be boolean, got ' + TypeChecker.typeName(condType), is.condition.span);
        }
        const savedNarrowing = this.narrowing;
        let thenNarrowing = this.narrowing.branch();
        let elseNarrowing = this.narrowing.branch();
        this.narrowing = thenNarrowing;
        this.narrowCondition(is.condition, true);
        this.walkStatement(is.thenBlock);
        thenNarrowing = this.narrowing;
        this.narrowing = elseNarrowing;
        this.narrowCondition(is.condition, false);
        const branch = is.elseBranch;
        if (branch !== null) {
            if (branch instanceof ElseIfBranch) {
                this.checkIfStatement(branch.value);
            }
            else {
                this.walkStatement((branch as ElseBlockBranch).value);
            }
        }
        elseNarrowing = this.narrowing;
        if (branch === null) {
            savedNarrowing.merge(thenNarrowing);
            this.narrowing = savedNarrowing;
        }
        else {
            thenNarrowing.merge(elseNarrowing);
            this.narrowing = thenNarrowing;
        }
    }
    private narrowCondition(condition: ExpressionNode, matching: boolean): void {
        this.narrowing.onIfCondition(condition, matching, (name: string): DealType => this.declaredTypeOf(name));
        let cond = condition;
        let match = matching;
        while (cond instanceof UnaryExpr && cond.op === UnaryOp.NOT) {
            cond = cond.expr;
            match = !match;
        }
        if (match && cond instanceof InstanceofExpr && cond.value instanceof IdentifierExpr) {
            const target = this.instanceofTargets.get(cond);
            if (target !== undefined) {
                this.narrowing.narrow((cond.value as IdentifierExpr).name, target);
            }
        }
    }
    // =======================================================================
    // While statement
    // =======================================================================
    private checkWhileStatement(ws: WhileStatement): void {
        const savedExpected = this.expectedType;
        this.expectedType = null;
        const condType = this.checkExpression(ws.condition);
        this.expectedType = savedExpected;
        if (condType !== TypeErrorType.INSTANCE && !(condType instanceof TypeBoolean)) {
            this.error(DiagnosticCode.E3007, 'While condition must be boolean, got ' + TypeChecker.typeName(condType), ws.condition.span);
        }
        const savedNarrowing = this.narrowing;
        this.loopSavedNarrowing.push(savedNarrowing);
        this.narrowing = new NullNarrowing();
        this.narrowCondition(ws.condition, true);
        this.loopDepth++;
        this.loopAssignments.push([]);
        this.walkStatement(ws.body);
        const assigned = this.loopAssignments.pop();
        this.loopDepth--;
        this.loopSavedNarrowing.pop();
        const assignedList: Symbol[] = assigned === undefined ? [] : assigned;
        this.closeLoopAssignments(assignedList, savedNarrowing);
        this.narrowing = savedNarrowing;
    }
    private closeLoopAssignments(assigned: Symbol[], saved: NullNarrowing): void {
        if (this.loopAssignments.length > 0) {
            bindingAddAll(this.loopAssignments[this.loopAssignments.length - 1], assigned);
        }
        for (let i = 0; i < assigned.length; i++) {
            const binding = assigned[i];
            if (this.resolveVisibleBinding(binding.name()) === binding) {
                saved.invalidate(binding.name());
            }
        }
    }
    // =======================================================================
    // For-of statement (D8)
    // =======================================================================
    private checkForOfStatement(fos: ForOfStatement): void {
        const iterableType = this.checkExpression(fos.iterable);
        const varType = iterableType instanceof TypeArray ? iterableType.element
            : iterableType instanceof TypeString ? TypeString.INSTANCE : TypeErrorType.INSTANCE;
        const bodyScope = this.scopeMap.get(fos.body);
        if (bodyScope !== undefined) {
            const parent = bodyScope.parent();
            if (parent !== null) {
                parent.defineReplace(fos.varName, new VariableSymbol(fos.varName, varType, false, null, null));
            }
        }
        if (iterableType instanceof TypeArray) {
            if (!Types.equals(iterableType.element, varType)) {
                this.error(DiagnosticCode.E3015, 'For-of loop variable type ' + TypeChecker.typeName(varType)
                    + ' does not match array element type ' + TypeChecker.typeName(iterableType.element), fos.span);
            }
        }
        else if (iterableType instanceof TypeString) {
            if (!(varType instanceof TypeString)) {
                this.error(DiagnosticCode.E3015, 'For-of over string requires loop variable type string, got '
                    + TypeChecker.typeName(varType), fos.span);
            }
        }
        else {
            this.error(DiagnosticCode.E3015, 'For-of iterable must be an array or string, got '
                + TypeChecker.typeName(iterableType), fos.iterable.span);
        }
        const savedNarrowing = this.narrowing;
        this.loopSavedNarrowing.push(savedNarrowing);
        this.narrowing = new NullNarrowing();
        this.loopDepth++;
        this.loopAssignments.push([]);
        this.walkStatement(fos.body);
        const assigned = this.loopAssignments.pop();
        this.loopDepth--;
        this.loopSavedNarrowing.pop();
        const assignedList: Symbol[] = assigned === undefined ? [] : assigned;
        this.closeLoopAssignments(assignedList, savedNarrowing);
        this.narrowing = savedNarrowing;
    }
    // =======================================================================
    // Break / Continue / Try / Throw / Delete
    // =======================================================================
    private checkBreak(bs: BreakStatement): void {
        if (this.loopDepth === 0) {
            this.error(DiagnosticCode.E2000, "'break' must be inside a loop", bs.span);
        }
    }
    private checkContinue(cs: ContinueStatement): void {
        if (this.loopDepth === 0) {
            this.error(DiagnosticCode.E2000, "'continue' must be inside a loop", cs.span);
        }
    }
    private checkTryStatement(ts: TryStatement): void {
        const catchScope = this.scopeMap.get(ts);
        const catchParent = catchScope === undefined ? null : catchScope.parent();
        const afterCatchScope = catchParent !== null ? catchParent : this.currentScope;
        const assigned: Symbol[] = [];
        this.tryAssignments.push(assigned);
        this.walkStatement(ts.tryBlock);
        this.tryAssignments.pop();
        this.narrowing.pushShadowFrame();
        const outerRefinement = this.narrowing.getNarrowedType(ts.catchVar);
        if (outerRefinement !== null) {
            this.narrowing.onAssignment(ts.catchVar);
            this.narrowing.recordShadowed(ts.catchVar, outerRefinement);
        }
        this.walkStatement(ts.catchBlock);
        this.narrowing.popShadowFrame();
        this.closeTryAssignments(assigned, afterCatchScope);
    }
    private closeTryAssignments(assigned: Symbol[], afterCatchScope: SymbolTable): void {
        if (this.tryAssignments.length > 0) {
            bindingAddAll(this.tryAssignments[this.tryAssignments.length - 1], assigned);
        }
        for (let i = 0; i < assigned.length; i++) {
            const binding = assigned[i];
            if (this.resolveVisibleBindingInScope(afterCatchScope, binding.name()) === binding) {
                this.narrowing.invalidate(binding.name());
            }
        }
    }
    private checkThrowStatement(ts: ThrowStatement): void {
        const savedExpected = this.expectedType;
        const errorType = Types.classType('Error', NameResolver.intrinsicErrorIdentity(), null);
        this.expectedType = errorType;
        const exprType = this.checkExpression(ts.expr);
        this.expectedType = savedExpected;
        if (exprType !== TypeErrorType.INSTANCE && !this.isAssignable(errorType, exprType)) {
            this.error(DiagnosticCode.E3001, 'throw expression must have type Error, got ' + TypeChecker.typeName(exprType), ts.expr.span);
        }
    }
    private checkDeleteStatement(ds: DeleteStatement): void {
        const savedMode = this.assignmentTargetMode;
        this.assignmentTargetMode = true;
        const target = ds.target;
        const targetType = this.checkExpression(target);
        if (target instanceof IndexExpr && this.typeOf(target.array) instanceof TypeArray) {
            this.error(DiagnosticCode.E3017, 'Array elements cannot be deleted', ds.span);
        }
        this.assignmentTargetMode = savedMode;
        if (targetType instanceof TypeErrorType) {
            return;
        }
        if (target instanceof MemberAccessExpr) {
            const objType = this.typeOf(target.obj);
            if (objType instanceof TypeArray && target.field === 'length') {
                this.error(DiagnosticCode.E3017, 'Array length is read-only', target.span);
                return;
            }
            if (objType instanceof TypeClass) {
                let sym = this.exactReceiverClassSymbol(target.obj, objType);
                if (sym === null) {
                    sym = this.resolveClassSymbol(objType);
                }
                if (sym !== null) {
                    const field = findField(sym.fields, target.field);
                    if (field !== null && !field.optional) {
                        this.error(DiagnosticCode.E4004, "Cannot delete required field '" + target.field + "'", ds.span);
                    }
                }
            }
        }
    }
    // =======================================================================
    // Expression checking
    // =======================================================================
    private checkExpression(expr: ExpressionNode): DealType {
        const direct = this.pendingContextualReadPosition;
        this.pendingContextualReadPosition = false;
        const savedDirect = this.contextualReadPosition;
        this.contextualReadPosition = direct;
        try {
            const t = this.computeExpressionType(expr);
            this.typeMap.set(expr, t);
            this.recordInferredClassDecl(expr, t);
            return t;
        }
        finally {
            this.contextualReadPosition = savedDirect;
        }
    }
    private checkContextualReadPosition(expr: ExpressionNode): DealType {
        const savedPending = this.pendingContextualReadPosition;
        this.pendingContextualReadPosition = true;
        try {
            return this.checkExpression(expr);
        }
        finally {
            this.pendingContextualReadPosition = savedPending;
        }
    }
    private typeOf(expr: ExpressionNode): DealType {
        let t = this.typeMap.get(expr);
        if (t === undefined) {
            t = this.checkExpression(expr);
        }
        return t;
    }
    private computeExpressionType(expr: ExpressionNode): DealType {
        if (expr instanceof LiteralExpr) {
            return TypeChecker.checkLiteral(expr);
        }
        if (expr instanceof IdentifierExpr) {
            return this.checkIdentifier(expr);
        }
        if (expr instanceof AssertionExpr) {
            return this.checkAssertion(expr);
        }
        if (expr instanceof InstanceofExpr) {
            return this.checkInstanceof(expr);
        }
        if (expr instanceof BinaryExpr) {
            return this.checkBinary(expr);
        }
        if (expr instanceof UnaryExpr) {
            return this.checkUnary(expr);
        }
        if (expr instanceof CallExpr) {
            return this.checkCall(expr);
        }
        if (expr instanceof MemberAccessExpr) {
            return this.checkMemberAccess(expr);
        }
        if (expr instanceof IndexExpr) {
            return this.checkIndex(expr);
        }
        if (expr instanceof ArrayLiteralExpr) {
            return this.checkArrayLiteral(expr);
        }
        if (expr instanceof ObjectLiteralExpr) {
            return this.checkObjectLiteral(expr);
        }
        if (expr instanceof FunctionExpr) {
            return this.checkFunctionExpr(expr);
        }
        if (expr instanceof HasExpr) {
            return this.checkHas(expr);
        }
        if (expr instanceof AssignmentExpr) {
            return this.checkAssignmentExpr(expr);
        }
        if (expr instanceof AwaitExpression) {
            return this.checkAwaitExpression(expr);
        }
        if (expr instanceof TemplateLiteralExpr) {
            for (let i = 0; i < expr.parts.length; i++) {
                const part = expr.parts[i];
                const partType = this.checkExpression(part);
                if (i % 2 === 1 && partType !== TypeErrorType.INSTANCE && !(partType instanceof TypeString)) {
                    this.error(DiagnosticCode.E3016, 'Template literal interpolation must have type string, got ' + TypeChecker.typeName(partType), part.span);
                }
            }
            return TypeString.INSTANCE;
        }
        return TypeErrorType.INSTANCE;
    }
    // =======================================================================
    // Await expression
    // =======================================================================
    private checkAwaitExpression(awaitExpr: AwaitExpression): DealType {
        if (!this.insideAsyncFunction) {
            this.error(DiagnosticCode.E3012, "'await' is only allowed inside an async function", awaitExpr.span);
        }
        const savedDirectAwaitCallee = this.directAwaitCallee;
        if (awaitExpr.callee instanceof CallExpr) {
            this.directAwaitCallee = awaitExpr.callee as CallExpr;
        }
        const resultType = this.checkExpression(awaitExpr.callee);
        this.directAwaitCallee = savedDirectAwaitCallee;
        if (!(awaitExpr.callee instanceof CallExpr)) {
            this.invalidateAllNarrowing();
            return TypeErrorType.INSTANCE;
        }
        const call = awaitExpr.callee as CallExpr;
        const calleeFuncType = this.typeOf(call.callee);
        if (calleeFuncType instanceof TypeFunc && calleeFuncType.isAsync) {
            this.invalidateAllNarrowing();
            return resultType;
        }
        if (calleeFuncType !== TypeErrorType.INSTANCE) {
            this.error(DiagnosticCode.E3013, "'await' must be applied to an async function call", call.span);
        }
        this.invalidateAllNarrowing();
        return TypeErrorType.INSTANCE;
    }
    private invalidateAllNarrowing(): void {
        this.narrowing.invalidateAll();
        for (let i = 0; i < this.loopSavedNarrowing.length; i++) {
            this.loopSavedNarrowing[i].invalidateAll();
        }
    }
    // =======================================================================
    // Literal / Identifier
    // =======================================================================
    static checkLiteral(lit: LiteralExpr): DealType {
        if (lit.value instanceof NullLiteral) {
            return TypeNull.INSTANCE;
        }
        if (lit.value instanceof BooleanLiteral) {
            return TypeBoolean.INSTANCE;
        }
        if (lit.value instanceof NumberLiteral) {
            return TypeNumber.INSTANCE;
        }
        return TypeString.INSTANCE;
    }
    private checkIdentifier(id: IdentifierExpr): DealType {
        if (id.name === 'undefined') {
            return TypeUndefined.INSTANCE;
        }
        const sym = this.resolveVisibleBinding(id.name);
        if (sym === null) {
            this.error(DiagnosticCode.E2001, "Undeclared identifier '" + id.name + "'", id.span);
            return TypeErrorType.INSTANCE;
        }
        if (sym instanceof ModuleSymbol || sym instanceof ClassSymbol) {
            this.error(DiagnosticCode.E3001, 'Namespace/class metadata is not a data value', id.span);
            return TypeErrorType.INSTANCE;
        }
        const declaredType = this.getDeclaredType(sym);
        const narrowedType = this.narrowing.getNarrowedType(id.name);
        if (narrowedType !== null && !Types.equals(declaredType, narrowedType)) {
            this.narrowedReads.add(id);
        }
        if (sym instanceof VariableSymbol) {
            const decl = this.exactBindingClassSymbol(sym);
            if (narrowedType !== null) {
                this.recordExactClassDecl(id, narrowedType, decl);
            }
            else {
                this.recordExactClassDecl(id, declaredType, decl);
            }
        }
        if (narrowedType !== null) {
            return narrowedType;
        }
        return declaredType;
    }
    // =======================================================================
    // Binary expression
    // =======================================================================
    private checkBinary(bin: BinaryExpr): DealType {
        const savedExpected = this.expectedType;
        this.expectedType = null;
        let leftType: DealType;
        let rightType: DealType;
        try {
            leftType = this.checkExpression(bin.left);
            rightType = this.checkExpression(bin.right);
        }
        finally {
            this.expectedType = savedExpected;
        }
        if (leftType === TypeErrorType.INSTANCE || rightType === TypeErrorType.INSTANCE) {
            return TypeErrorType.INSTANCE;
        }
        const op = bin.op;
        if (op === BinaryOp.EQ || op === BinaryOp.NEQ) {
            const equalTypes = Types.equals(leftType, rightType);
            const nullableVsNull = TypeChecker.isNullableOf(leftType, rightType)
                || TypeChecker.isNullableOf(rightType, leftType);
            if ((equalTypes && !(leftType instanceof TypeVoid)) || nullableVsNull) {
                return TypeBoolean.INSTANCE;
            }
            this.error(DiagnosticCode.E3006, 'Cannot compare ' + TypeChecker.typeName(leftType) + ' with ' + TypeChecker.typeName(rightType), bin.span);
            return TypeErrorType.INSTANCE;
        }
        if (op === BinaryOp.AND || op === BinaryOp.OR) {
            if (!(leftType instanceof TypeBoolean)) {
                this.error(DiagnosticCode.E3007, "Left operand of '" + TypeChecker.opSymbol(op)
                    + "' must be boolean, got " + TypeChecker.typeName(leftType), bin.left.span);
                return TypeErrorType.INSTANCE;
            }
            if (!(rightType instanceof TypeBoolean)) {
                this.error(DiagnosticCode.E3007, "Right operand of '" + TypeChecker.opSymbol(op)
                    + "' must be boolean, got " + TypeChecker.typeName(rightType), bin.right.span);
                return TypeErrorType.INSTANCE;
            }
            return TypeBoolean.INSTANCE;
        }
        if (op === BinaryOp.LT || op === BinaryOp.LTE || op === BinaryOp.GT || op === BinaryOp.GTE) {
            if (Types.equals(leftType, rightType)) {
                if (leftType instanceof TypeNumber || leftType instanceof TypeString) {
                    return TypeBoolean.INSTANCE;
                }
            }
            this.error(DiagnosticCode.E3007, 'Invalid operand types for comparison: '
                + TypeChecker.typeName(leftType) + ' and ' + TypeChecker.typeName(rightType), bin.span);
            return TypeErrorType.INSTANCE;
        }
        if (op === BinaryOp.ADD) {
            if (Types.equals(leftType, rightType)) {
                if (leftType instanceof TypeNumber || leftType instanceof TypeString) {
                    return leftType;
                }
            }
            this.error(DiagnosticCode.E3010, "Invalid operand types for '+': "
                + TypeChecker.typeName(leftType) + ' and ' + TypeChecker.typeName(rightType), bin.span);
            return TypeErrorType.INSTANCE;
        }
        if (!Types.equals(leftType, rightType)) {
            this.error(DiagnosticCode.E3007, "Invalid operand types for '" + TypeChecker.opSymbol(op)
                + "': " + TypeChecker.typeName(leftType) + ' and ' + TypeChecker.typeName(rightType), bin.span);
            return TypeErrorType.INSTANCE;
        }
        if (leftType instanceof TypeNumber) {
            return leftType;
        }
        this.error(DiagnosticCode.E3007, "Invalid operand types for '" + TypeChecker.opSymbol(op)
            + "': " + TypeChecker.typeName(leftType) + ' and ' + TypeChecker.typeName(rightType), bin.span);
        return TypeErrorType.INSTANCE;
    }
    // =======================================================================
    // Unary expression
    // =======================================================================
    private checkUnary(un: UnaryExpr): DealType {
        const savedExpected = this.expectedType;
        this.expectedType = null;
        let exprType: DealType;
        try {
            exprType = this.checkExpression(un.expr);
        }
        finally {
            this.expectedType = savedExpected;
        }
        if (exprType === TypeErrorType.INSTANCE) {
            return TypeErrorType.INSTANCE;
        }
        if (un.op === UnaryOp.TYPEOF) {
            if (exprType instanceof TypeVoid) {
                this.error(DiagnosticCode.E3007, 'Void results are not data', un.span);
                return TypeErrorType.INSTANCE;
            }
            return TypeString.INSTANCE;
        }
        if (un.op === UnaryOp.NOT) {
            if (!(exprType instanceof TypeBoolean)) {
                this.error(DiagnosticCode.E3007, "Operand of '!' must be boolean, got "
                    + TypeChecker.typeName(exprType), un.expr.span);
                return TypeErrorType.INSTANCE;
            }
            return TypeBoolean.INSTANCE;
        }
        // NEG
        if (!(exprType instanceof TypeNumber)) {
            this.error(DiagnosticCode.E3007, "Operand of unary '-' must be number, got "
                + TypeChecker.typeName(exprType), un.expr.span);
            return TypeErrorType.INSTANCE;
        }
        return exprType;
    }
    // =======================================================================
    // Call expression
    // =======================================================================
    private checkCall(call: CallExpr): DealType {
        const calleeExpr = call.callee;
        if (calleeExpr instanceof IdentifierExpr
            && this.currentScope.resolve(calleeExpr.name) === null) {
            this.error(DiagnosticCode.E2001, "Undeclared identifier '" + calleeExpr.name + "'", calleeExpr.span);
            for (let i = 0; i < call.args.length; i++) {
                this.checkExpression(call.args[i]);
            }
            return TypeErrorType.INSTANCE;
        }
        const calleeType = this.checkExpression(calleeExpr);
        if (calleeType === TypeErrorType.INSTANCE) {
            for (let i = 0; i < call.args.length; i++) {
                this.checkExpression(call.args[i]);
            }
            return TypeErrorType.INSTANCE;
        }
        const paramTypesForContext = this.getParamTypesForContext(call);
        let paramClassDeclsForContext: (ClassSymbol | null)[] | null = this.getParamClassDeclsForContext(call);
        if (paramClassDeclsForContext === null && paramTypesForContext !== null) {
            paramClassDeclsForContext = this.providerClassDeclsOf(paramTypesForContext);
        }
        const argTypes: DealType[] = [];
        for (let i = 0; i < call.args.length; i++) {
            const arg = call.args[i];
            const savedExpected = this.expectedType;
            const savedContextual = this.contextualClassDecl;
            if (paramTypesForContext !== null && i < paramTypesForContext.length) {
                this.expectedType = paramTypesForContext[i];
            }
            if (this.contextualClassDecl === null
                && paramClassDeclsForContext !== null
                && i < paramClassDeclsForContext.length) {
                this.contextualClassDecl = paramClassDeclsForContext[i];
            }
            argTypes.push(this.checkContextualReadPosition(arg));
            this.expectedType = savedExpected;
            this.contextualClassDecl = savedContextual;
        }
        if (calleeExpr instanceof IdentifierExpr) {
            const sym = this.resolveVisibleBinding(calleeExpr.name);
            if (sym instanceof IntrinsicSymbol && sym.resolver !== null) {
                // The intrinsic resolver path is a retained fallback; production
                // intrinsics resolve through the stdlib module surface.
                return TypeErrorType.INSTANCE;
            }
        }
        if (calleeType instanceof TypeFunc && calleeType.isAsync && call !== this.directAwaitCallee) {
            this.error(DiagnosticCode.E3014, "Direct call to async function requires 'await'", call.span);
            return TypeErrorType.INSTANCE;
        }
        if (calleeType instanceof TypeFunc) {
            return this.checkFunctionCall(call, calleeType, argTypes);
        }
        this.error(DiagnosticCode.E3008, TypeChecker.typeName(calleeType) + ' is not callable', calleeExpr.span);
        return TypeErrorType.INSTANCE;
    }
    private getParamClassDeclsForContext(call: CallExpr): (ClassSymbol | null)[] | null {
        const callee = this.calleeDeclarationOf(call);
        if (callee === null) {
            return null;
        }
        const paramNodes = callee.paramTypeNodes;
        if (paramNodes === null) {
            return null;
        }
        const declaringPath = callee.declaringModulePath;
        const decls: (ClassSymbol | null)[] = [];
        for (let i = 0; i < paramNodes.length; i++) {
            const paramNode = paramNodes[i];
            decls.push(paramNode === null ? null
                : this.nameResolver.resolveTypeNodeClassSymbolInModule(paramNode, declaringPath === null ? '' : declaringPath));
        }
        return decls;
    }
    private calleeDeclarationOf(call: CallExpr): FunctionSymbol | null {
        const callee = call.callee;
        if (callee instanceof IdentifierExpr) {
            const sym = this.currentScope.resolve(callee.name);
            return sym instanceof FunctionSymbol ? sym : null;
        }
        if (callee instanceof MemberAccessExpr) {
            const obj = callee.obj;
            if (obj instanceof IdentifierExpr) {
                const sym = this.currentScope.resolve(obj.name);
                if (sym instanceof ModuleSymbol) {
                    const fs = sym.functionSymbols.get(callee.field);
                    return fs === undefined ? null : fs;
                }
            }
        }
        return null;
    }
    private getParamTypesForContext(call: CallExpr): DealType[] | null {
        const calleeExpr = call.callee;
        if (calleeExpr instanceof IdentifierExpr) {
            const sym = this.currentScope.resolve(calleeExpr.name);
            if (sym instanceof FunctionSymbol) {
                return sym.funcType.paramTypes.slice();
            }
            if (sym instanceof IntrinsicSymbol) {
                const symType = sym.type;
                if (symType instanceof TypeFunc) {
                    return symType.paramTypes.slice();
                }
            }
        }
        let calleeType = this.typeMap.get(calleeExpr);
        if (calleeType === undefined) {
            calleeType = this.checkExpression(calleeExpr);
        }
        if (calleeType instanceof TypeFunc) {
            return calleeType.paramTypes.slice();
        }
        return null;
    }
    private checkFunctionCall(call: CallExpr, funcType: TypeFunc, argTypes: DealType[]): DealType {
        const paramCount = funcType.paramTypes.length;
        if (argTypes.length !== paramCount) {
            this.error(DiagnosticCode.E3009, 'Function argument count mismatch: expected ' + paramCount + ', got ' + argTypes.length, call.span);
            return TypeErrorType.INSTANCE;
        }
        for (let i = 0; i < paramCount; i++) {
            const paramType = funcType.paramTypes[i];
            const argType = argTypes[i];
            if (argType === TypeErrorType.INSTANCE) {
                continue;
            }
            if (!this.isAssignable(paramType, argType)) {
                if (!this.reportClassProviderCrossing(paramType, argType, call.args[i].span)) {
                    this.error(DiagnosticCode.E5001, 'Function argument type mismatch at position ' + (i + 1)
                        + ': expected ' + TypeChecker.typeName(paramType)
                        + ', got ' + TypeChecker.typeName(argType), call.args[i].span);
                }
            }
        }
        return funcType.returnType;
    }
    // =======================================================================
    // Member access
    // =======================================================================
    private checkMemberAccess(mae: MemberAccessExpr): DealType {
        const obj = mae.obj;
        if (obj instanceof IdentifierExpr
            && this.resolveVisibleBinding(obj.name) instanceof ModuleSymbol) {
            const ms = this.resolveVisibleBinding(obj.name) as ModuleSymbol;
            const exportType = ms.exports.get(mae.field);
            if (ms.classSymbols.has(mae.field)) {
                this.error(DiagnosticCode.E3001, 'Class metadata is not a data value', mae.span);
                return TypeErrorType.INSTANCE;
            }
            if (exportType !== undefined) {
                this.typeMap.set(obj, TypeTable.INSTANCE);
                return exportType;
            }
            const available: string[] = [];
            ms.exports.forEach((value, key) => {
                available.push(key);
            });
            this.error(DiagnosticCode.E2004, "Export '" + mae.field + "' not found in module '"
                + obj.name + "'. Available: " + available.join(', '), mae.span);
            return TypeErrorType.INSTANCE;
        }
        const objType = this.checkExpression(obj);
        if (objType === TypeErrorType.INSTANCE) {
            return TypeErrorType.INSTANCE;
        }
        const field = mae.field;
        if (objType instanceof TypeArray && field === 'length') {
            return TypeNumber.INSTANCE;
        }
        if (obj instanceof IdentifierExpr) {
            const sym = this.currentScope.resolve(obj.name);
            if (sym instanceof ModuleSymbol) {
                const exportType = sym.exports.get(field);
                if (exportType !== undefined) {
                    return exportType;
                }
                const available: string[] = [];
                sym.exports.forEach((value, key) => {
                    available.push(key);
                });
                this.error(DiagnosticCode.E2004, "Export '" + field + "' not found in module '"
                    + obj.name + "'. Available: " + available.join(', '), mae.span);
                return TypeErrorType.INSTANCE;
            }
        }
        if (objType instanceof TypeClass) {
            let sym = this.exactReceiverClassSymbol(obj, objType);
            if (sym === null) {
                sym = this.resolveClassSymbol(objType);
            }
            if (sym !== null) {
                const cf = findField(sym.fields, field);
                if (cf !== null) {
                    let fieldType = this.resolveFieldTypeInClassModule(sym, cf.type);
                    this.recordExactClassDecl(mae, fieldType, this.exactFieldClassSymbol(sym, cf.type, fieldType));
                    if (cf.optional && !this.assignmentTargetMode) {
                        fieldType = Types.optionalRead(fieldType);
                    }
                    return fieldType;
                }
                else {
                    this.error(DiagnosticCode.E4002, "Field '" + field + "' not declared in class '"
                        + objType.name + "'", mae.span);
                    return TypeErrorType.INSTANCE;
                }
            }
            return TypeErrorType.INSTANCE;
        }
        if (objType instanceof TypeTable) {
            if (this.assignmentTargetMode) {
                return TypeTable.INSTANCE;
            }
            return TypeUnknown.INSTANCE;
        }
        this.error(DiagnosticCode.E3003, "Cannot access field '" + field + "' on type " + TypeChecker.typeName(objType), mae.span);
        return TypeErrorType.INSTANCE;
    }
    // =======================================================================
    // Index expression
    // =======================================================================
    private checkIndex(idx: IndexExpr): DealType {
        const arrayType = this.checkExpression(idx.array);
        const indexType = this.checkExpression(idx.index);
        if (arrayType === TypeErrorType.INSTANCE || indexType === TypeErrorType.INSTANCE) {
            return TypeErrorType.INSTANCE;
        }
        if (arrayType instanceof TypeTable) {
            if (this.assignmentTargetMode) {
                if (indexType instanceof TypeString) {
                    return TypeTable.INSTANCE;
                }
                this.error(DiagnosticCode.E3018, 'Table index key must have static type string, got ' + TypeChecker.typeName(indexType), idx.index.span);
                return TypeErrorType.INSTANCE;
            }
            if (!(indexType instanceof TypeString)) {
                this.error(DiagnosticCode.E3007, 'Array index must be int, got ' + TypeChecker.typeName(indexType), idx.index.span);
                return TypeErrorType.INSTANCE;
            }
            return TypeUnknown.INSTANCE;
        }
        if (!(indexType instanceof TypeNumber)) {
            this.error(DiagnosticCode.E3007, 'Array index must be number, got ' + TypeChecker.typeName(indexType), idx.index.span);
            return TypeErrorType.INSTANCE;
        }
        if (arrayType instanceof TypeArray) {
            this.recordExactClassDecl(idx, arrayType.element, this.exactClassDecls.get(idx.array) === undefined ? null : this.exactClassDecls.get(idx.array) as ClassSymbol);
            return arrayType.element;
        }
        this.error(DiagnosticCode.E3007, 'Cannot index type ' + TypeChecker.typeName(arrayType), idx.array.span);
        return TypeErrorType.INSTANCE;
    }
    // =======================================================================
    // Array / Object literal
    // =======================================================================
    private checkArrayLiteral(arr: ArrayLiteralExpr): DealType {
        const expected = this.expectedType;
        let elementContext: DealType | null = null;
        if (expected instanceof TypeArray) {
            elementContext = expected.element;
        }
        else if (expected instanceof TypeNullable) {
            const inner = expected.inner;
            if (inner instanceof TypeArray) {
                elementContext = inner.element;
            }
        }
        const elements = arr.elements;
        if (elements.length === 0) {
            if (elementContext !== null) {
                return Types.array(elementContext);
            }
            this.error(DiagnosticCode.E3002, 'Cannot infer type of empty array literal', arr.span);
            return TypeErrorType.INSTANCE;
        }
        if (elementContext !== null) {
            let ok = true;
            for (let i = 0; i < elements.length; i++) {
                const elem = elements[i];
                const savedExpected = this.expectedType;
                this.expectedType = elementContext;
                const elemType = this.checkExpression(elem);
                this.expectedType = savedExpected;
                if (elemType === TypeErrorType.INSTANCE) {
                    ok = false;
                    continue;
                }
                if (!this.isAssignable(elementContext, elemType)) {
                    if (!this.reportClassProviderCrossing(elementContext, elemType, elem.span)) {
                        this.error(DiagnosticCode.E3011, 'Mixed types in array literal: ' + TypeChecker.typeName(elementContext)
                            + ' and ' + TypeChecker.typeName(elemType), elem.span);
                    }
                    ok = false;
                }
            }
            if (!ok) {
                return TypeErrorType.INSTANCE;
            }
            return Types.array(elementContext);
        }
        let firstType: DealType | null = null;
        let mixed = false;
        for (let i = 0; i < elements.length; i++) {
            const elemType = this.checkExpression(elements[i]);
            if (elemType === TypeErrorType.INSTANCE) {
                continue;
            }
            if (firstType === null) {
                firstType = elemType;
            }
            else if (!Types.equals(firstType, elemType)) {
                mixed = true;
                this.error(DiagnosticCode.E3011, 'Mixed types in array literal: ' + TypeChecker.typeName(firstType)
                    + ' and ' + TypeChecker.typeName(elemType), elements[i].span);
            }
        }
        if (mixed || firstType === null) {
            return TypeErrorType.INSTANCE;
        }
        return Types.array(firstType);
    }
    private checkObjectLiteral(obj: ObjectLiteralExpr): DealType {
        const propertyNames: Set<string> = new Set<string>();
        for (let i = 0; i < obj.properties.length; i++) {
            const property = obj.properties[i];
            if (propertyNames.has(property.name)) {
                this.error(DiagnosticCode.E3001, "Duplicate property '" + property.name + "'", property.span);
                return TypeErrorType.INSTANCE;
            }
            propertyNames.add(property.name);
        }
        const expected = this.expectedType;
        if (expected instanceof TypeClass) {
            return this.checkClassConstruction(obj, expected);
        }
        if (expected instanceof TypeNullable) {
            const inner = expected.inner;
            if (inner instanceof TypeClass) {
                const constructed = this.checkClassConstruction(obj, inner);
                if (constructed === TypeErrorType.INSTANCE) {
                    return constructed;
                }
                return constructed;
            }
        }
        const savedExpected = this.expectedType;
        this.expectedType = null;
        for (let i = 0; i < obj.properties.length; i++) {
            if (this.checkExpression(obj.properties[i].value) instanceof TypeVoid) {
                this.error(DiagnosticCode.E3001, 'Void results cannot be stored in records', obj.properties[i].value.span);
            }
        }
        this.expectedType = savedExpected;
        if (obj.properties.length === 0 && this.expectedType === null) {
            this.error(DiagnosticCode.E3002, 'Cannot infer type of empty object literal', obj.span);
            return TypeErrorType.INSTANCE;
        }
        return TypeTable.INSTANCE;
    }
    private resolveFieldTypeInClassModule(cs: ClassSymbol, typeNode: TypeNode): DealType {
        const ownerModule = cs.modulePath;
        if (ownerModule !== null && ownerModule.length > 0 && ownerModule !== this.modulePath) {
            const foreign = this.nameResolver.resolveTypeNodeInModule(typeNode, ownerModule);
            if (foreign !== null) {
                return foreign;
            }
        }
        return this.nameResolver.resolveTypeNode(typeNode);
    }
    private checkClassConstruction(obj: ObjectLiteralExpr, cls: TypeClass): DealType {
        let sym: Symbol | null;
        const contextual = this.contextualClassDecl;
        let contextualSelection = false;
        if (contextual !== null
            && contextual.name() === cls.name
            && contextual.identity.equals(cls.identity)
            && TypeChecker.providerAgrees(contextual, cls)) {
            sym = contextual;
            contextualSelection = true;
        }
        else {
            sym = this.resolveClassSymbol(cls);
        }
        if (!(sym instanceof ClassSymbol)) {
            this.error(DiagnosticCode.E3004, "Unknown class '" + cls.name + "'", obj.span);
            return TypeErrorType.INSTANCE;
        }
        const cs = sym as ClassSymbol;
        this.constructedClassDecls.set(obj, cs);
        if (contextualSelection || TypeChecker.providerBoundSelection(cls, cs)) {
            this.recordExactClassDecl(obj, cls, cs);
        }
        const constructedDecl = this.nameResolver.classDeclarationNode(cs);
        if (constructedDecl !== null) {
            this.constructedDeclNodes.set(obj, constructedDecl);
        }
        const classFields = cs.fields;
        const provided: Map<string, Property> = new Map<string, Property>();
        for (let i = 0; i < obj.properties.length; i++) {
            provided.set(obj.properties[i].name, obj.properties[i]);
        }
        const classFieldNames: Set<string> = new Set<string>();
        for (let i = 0; i < classFields.length; i++) {
            classFieldNames.add(classFields[i].name);
        }
        provided.forEach((prop, propName) => {
            if (!classFieldNames.has(propName)) {
                this.error(DiagnosticCode.E4002, "Extra field '" + propName + "' in class literal for '" + cls.name + "'", prop.span);
            }
        });
        for (let i = 0; i < classFields.length; i++) {
            const field = classFields[i];
            const property = provided.get(field.name);
            const fieldType = this.resolveFieldTypeInClassModule(cs, field.type);
            if (property === undefined) {
                if (!field.optional) {
                    this.error(DiagnosticCode.E4001, "Missing required field '" + field.name + "' in class literal for '" + cls.name + "'", obj.span);
                }
                continue;
            }
            const savedExpected = this.expectedType;
            const savedContextualClass = this.contextualClassDecl;
            this.expectedType = fieldType;
            this.contextualClassDecl = this.exactFieldClassSymbol(cs, field.type, fieldType);
            const valueType = this.checkExpression(property.value);
            this.expectedType = savedExpected;
            this.contextualClassDecl = savedContextualClass;
            if (valueType !== TypeErrorType.INSTANCE && !this.isAssignable(fieldType, valueType)
                && !this.reportClassProviderCrossing(fieldType, valueType, property.span)) {
                this.error(DiagnosticCode.E4003, "Type mismatch for field '" + field.name + "': expected "
                    + TypeChecker.typeName(fieldType) + ', got ' + TypeChecker.typeName(valueType), property.span);
            }
        }
        return contextualSelection ? TypeChecker.classTypeOf(cs) : cls;
    }
    private static providerAgrees(decl: ClassSymbol, cls: TypeClass): boolean {
        const provider = cls.providerModule;
        return provider === null || provider === Types.providerModuleOf(decl.modulePath);
    }
    private static providerBoundSelection(cls: TypeClass, decl: ClassSymbol): boolean {
        const provider = cls.providerModule;
        const declared = Types.providerModuleOf(decl.modulePath);
        return provider !== null && declared !== null && provider === declared;
    }
    private static classTypeOf(cs: ClassSymbol): TypeClass {
        return Types.classType(cs.name(), cs.identity, Types.providerModuleOf(cs.modulePath));
    }
    // =======================================================================
    // Function expression
    // =======================================================================
    private checkFunctionExpr(fe: FunctionExpr): DealType {
        const paramTypes: DealType[] = [];
        for (let i = 0; i < fe.params.length; i++) {
            paramTypes.push(this.nameResolver.resolveTypeNode(fe.params[i].type));
        }
        const returnType = this.nameResolver.resolveResultTypeNode(fe.returnType);
        const returnContext = TypeChecker.exactAnnotationClassSymbol(this.currentScope, fe.returnType);
        const funcType = new TypeFunc(paramTypes, returnType, fe.isAsync);
        const savedScope = this.currentScope;
        const feScope = this.scopeMap.get(fe.body);
        if (feScope !== undefined) {
            this.currentScope = feScope;
            this.nameResolver.setCurrentScope(feScope);
        }
        const savedReturnType = this.currentReturnType;
        const savedReturnContext = this.currentReturnContext;
        const savedInsideAsync = this.insideAsyncFunction;
        this.currentReturnType = returnType;
        this.currentReturnContext = returnContext;
        this.insideAsyncFunction = fe.isAsync;
        this.swapFunctionFlow(() => {
            this.walkStatement(fe.body);
        });
        const fallthroughs = ReturnAnalysis.tryCatchFallthroughs(fe.body);
        for (let i = 0; i < fallthroughs.length; i++) {
            this.error(DiagnosticCode.E5002, 'Function expression must return on all paths: the catch block of a'
                + ' definitely-returning try must also definitely return or throw', fallthroughs[i].catchBlock.span);
        }
        if (fallthroughs.length === 0
            && !(returnType instanceof TypeVoid)
            && !ReturnAnalysis.definitelyReturnsBlock(fe.body)) {
            this.error(DiagnosticCode.E5002, 'Function expression must return a value on all paths', fe.span);
        }
        this.currentReturnType = savedReturnType;
        this.currentReturnContext = savedReturnContext;
        this.insideAsyncFunction = savedInsideAsync;
        this.currentScope = savedScope;
        this.nameResolver.setCurrentScope(savedScope);
        return funcType;
    }
    // =======================================================================
    // Assertion / Instanceof / Has
    // =======================================================================
    private checkAssertion(assertion: AssertionExpr): DealType {
        const source = this.checkExpression(assertion.value);
        const target = this.nameResolver.resolveTypeNode(assertion.target);
        if (target instanceof TypeVoid || source instanceof TypeVoid
            || (!(source instanceof TypeUnknown) && !this.isAssignable(target, source)
                && !this.isAssignable(source, target))) {
            this.error(DiagnosticCode.E3001, 'Incompatible checked assertion', assertion.span);
            return TypeErrorType.INSTANCE;
        }
        this.recordExactClassDecl(assertion, target, TypeChecker.exactAnnotationClassSymbol(this.currentScope, assertion.target));
        return target;
    }
    private checkInstanceof(test: InstanceofExpr): DealType {
        const source = this.checkExpression(test.value);
        const target = this.nameResolver.resolveTypeNode(test.target);
        if (!(target instanceof TypeClass) || source instanceof TypeVoid) {
            this.error(DiagnosticCode.E3001, 'instanceof requires a nominal class', test.span);
            return TypeErrorType.INSTANCE;
        }
        this.instanceofTargets.set(test, target);
        return TypeBoolean.INSTANCE;
    }
    private checkHas(has: HasExpr): DealType {
        const objType = this.checkExpression(has.obj);
        const keyType = this.checkExpression(has.key);
        if (!(keyType instanceof TypeString)) {
            this.error(DiagnosticCode.E4005, 'Object.hasOwn key must be string', has.key.span);
            return TypeErrorType.INSTANCE;
        }
        if (objType instanceof TypeTable) {
            return TypeBoolean.INSTANCE;
        }
        if (objType === TypeErrorType.INSTANCE) {
            return TypeErrorType.INSTANCE;
        }
        if (!(objType instanceof TypeClass)) {
            this.error(DiagnosticCode.E4005, "'has' argument must be a class field access, got " + TypeChecker.typeName(objType), has.span);
            return TypeErrorType.INSTANCE;
        }
        let sym = this.exactReceiverClassSymbol(has.obj, objType);
        if (sym === null) {
            sym = this.resolveClassSymbol(objType);
        }
        if (sym === null) {
            this.error(DiagnosticCode.E4005, "Class '" + objType.name + "' not found", has.span);
            return TypeErrorType.INSTANCE;
        }
        if (has.field === null) {
            this.error(DiagnosticCode.E4005, 'Class presence tests require a literal declared-field name', has.key.span);
            return TypeErrorType.INSTANCE;
        }
        const field = findField(sym.fields, has.field);
        if (field === null) {
            this.error(DiagnosticCode.E4005, "Field '" + has.field + "' not declared in class '" + objType.name + "'", has.span);
            return TypeErrorType.INSTANCE;
        }
        return TypeBoolean.INSTANCE;
    }
    // =======================================================================
    // Assignment expression
    // =======================================================================
    private checkAssignmentExpr(assign: AssignmentExpr): DealType {
        const target = assign.target;
        const savedMode = this.assignmentTargetMode;
        this.assignmentTargetMode = true;
        const targetType = this.checkExpression(target);
        this.assignmentTargetMode = savedMode;
        let declaredTarget = targetType;
        if (target instanceof IdentifierExpr) {
            const declared = this.declaredTypeOf(target.name);
            if (declared !== null && declared !== TypeErrorType.INSTANCE) {
                declaredTarget = declared;
                this.typeMap.set(target, declared);
            }
        }
        let readOnlyTarget = false;
        if (target instanceof IdentifierExpr
            && !(this.resolveVisibleBinding(target.name) instanceof VariableSymbol)) {
            this.error(DiagnosticCode.E3017, 'Assignment requires a variable binding', target.span);
            readOnlyTarget = true;
        }
        let receiver: ExpressionNode | null = null;
        if (target instanceof MemberAccessExpr) {
            receiver = target.obj;
        }
        else if (target instanceof IndexExpr) {
            receiver = target.array;
        }
        if (receiver instanceof IdentifierExpr
            && this.resolveVisibleBinding(receiver.name) instanceof ModuleSymbol) {
            this.error(DiagnosticCode.E3017, 'Imported exports are read-only', target.span);
            readOnlyTarget = true;
        }
        if (target instanceof MemberAccessExpr) {
            const targetField = target.field;
            const targetObj = target.obj;
            if (targetField === 'length'
                && this.typeOf(targetObj) instanceof TypeArray) {
                this.error(DiagnosticCode.E3017, 'Array length is read-only', target.span);
                readOnlyTarget = true;
            }
        }
        const savedExpected = this.expectedType;
        const savedContextualClass = this.contextualClassDecl;
        if (declaredTarget !== null && declaredTarget !== TypeErrorType.INSTANCE
            && !(declaredTarget instanceof TypeTable)) {
            this.expectedType = declaredTarget;
        }
        this.contextualClassDecl = null;
        if (target instanceof IdentifierExpr) {
            const targetSym = this.resolveVisibleBinding(target.name);
            if (targetSym instanceof VariableSymbol) {
                this.contextualClassDecl = targetSym.declaredClass !== null
                    ? targetSym.declaredClass
                    : TypeChecker.exactAnnotationClassSymbol(this.currentScope, targetSym.declaredType);
            }
        }
        const valueType = this.checkContextualReadPosition(assign.value);
        this.expectedType = savedExpected;
        this.contextualClassDecl = savedContextualClass;
        if (valueType === TypeErrorType.INSTANCE || targetType === TypeErrorType.INSTANCE) {
            return TypeErrorType.INSTANCE;
        }
        const uncheckedTableFieldWrite = targetType instanceof TypeTable
            && !(target instanceof IdentifierExpr);
        if (!uncheckedTableFieldWrite) {
            if (!this.isAssignable(declaredTarget, valueType)) {
                if (!this.reportClassProviderCrossing(declaredTarget, valueType, assign.span)) {
                    this.reportAssignabilityError(declaredTarget, valueType, assign.span);
                }
            }
        }
        this.checkClassProvenance(this.declaredClassOf(target), declaredTarget, this.declaredClassOf(assign.value), valueType, assign.span);
        if (target instanceof IdentifierExpr) {
            this.recordAssignment(target.name);
        }
        if (readOnlyTarget) {
            return TypeErrorType.INSTANCE;
        }
        return valueType;
    }
    // =======================================================================
    // Assignment compatibility
    // =======================================================================
    private checkAssignment(targetType: DealType, exprType: DealType, span: Span): void {
        if (targetType === null || exprType === null) {
            return;
        }
        if (targetType === TypeErrorType.INSTANCE || exprType === TypeErrorType.INSTANCE) {
            return;
        }
        if (!this.isAssignable(targetType, exprType)) {
            if (this.reportClassProviderCrossing(targetType, exprType, span)) {
                return;
            }
            this.reportAssignabilityError(targetType, exprType, span);
        }
    }
    private reportClassProviderCrossing(expected: DealType, actual: DealType, span: Span): boolean {
        if (!Types.crossesClassDeclarations(expected, actual)) {
            return false;
        }
        const expectedClass = TypeChecker.nonNullClassType(expected);
        const name = expectedClass instanceof TypeClass ? expectedClass.name : TypeChecker.typeName(expected);
        this.error(DiagnosticCode.E3019, "Cannot assign class '" + name + "' across its distinct declarations of the same-named class", span);
        return true;
    }
    private checkClassProvenance(targetDecl: ClassSymbol | null, targetType: DealType, valueDecl: ClassSymbol | null, valueType: DealType, span: Span): void {
        const targetClass = TypeChecker.nonNullClassType(targetType);
        const valueClass = TypeChecker.nonNullClassType(valueType);
        if (!(targetClass instanceof TypeClass) || !(valueClass instanceof TypeClass)
            || !Types.equals(targetClass, valueClass)) {
            return;
        }
        if (targetDecl !== null && valueDecl !== null && targetDecl !== valueDecl) {
            this.error(DiagnosticCode.E3019, "Cannot assign class '" + targetClass.name
                + "' across its distinct declarations of the same-named class", span);
        }
    }
    private static nonNullClassType(type: DealType): DealType {
        let current = type;
        while (current instanceof TypeNullable) {
            current = current.inner;
        }
        return current;
    }
    private declaredClassOf(expr: ExpressionNode): ClassSymbol | null {
        if (expr instanceof IdentifierExpr) {
            const sym = this.resolveVisibleBinding(expr.name);
            if (sym instanceof VariableSymbol) {
                return sym.declaredClass;
            }
        }
        if (expr instanceof AssignmentExpr) {
            return this.declaredClassOf(expr.value);
        }
        if (expr instanceof ObjectLiteralExpr) {
            const constructed = this.constructedClassDecls.get(expr);
            if (constructed !== undefined) {
                return constructed;
            }
        }
        return null;
    }
    private reportAssignabilityError(targetType: DealType, actualType: DealType, span: Span): void {
        if (targetType instanceof TypeFunc && actualType instanceof TypeFunc
            && TypeChecker.isReverseArity(actualType, targetType)) {
            this.error(DiagnosticCode.E5004, 'Arity extension failed: actual function has more parameters ('
                + actualType.paramTypes.length + ') than target (' + targetType.paramTypes.length + ')', span);
        }
        else {
            this.error(DiagnosticCode.E3001, 'Cannot assign ' + TypeChecker.typeName(actualType) + ' to ' + TypeChecker.typeName(targetType), span);
        }
    }
    private isAssignable(expected: DealType, actual: DealType): boolean {
        if (Types.crossesClassDeclarations(expected, actual)) {
            return false;
        }
        return Types.isAssignable(actual, expected);
    }
    private static isReverseArity(actual: TypeFunc, target: TypeFunc): boolean {
        if (!Types.equals(actual.returnType, target.returnType)) {
            return false;
        }
        const actualCount = actual.paramTypes.length;
        const targetCount = target.paramTypes.length;
        if (actualCount <= targetCount) {
            return false;
        }
        for (let i = 0; i < targetCount; i++) {
            if (!Types.equals(actual.paramTypes[i], target.paramTypes[i])) {
                return false;
            }
        }
        return true;
    }
    // =======================================================================
    // Type inference
    // =======================================================================
    private inferTypeFromExpression(init: ExpressionNode, exprType: DealType): DealType | null {
        if (exprType === TypeErrorType.INSTANCE) {
            return null;
        }
        if (init instanceof ArrayLiteralExpr && init.elements.length === 0) {
            this.error(DiagnosticCode.E3002, 'Cannot infer type of empty array literal', init.span);
            return null;
        }
        if (init instanceof ObjectLiteralExpr && init.properties.length === 0) {
            this.error(DiagnosticCode.E3002, 'Cannot infer type of empty object literal', init.span);
            return null;
        }
        return exprType;
    }
    // =======================================================================
    // Helpers
    // =======================================================================
    private declaredTypeOf(varName: string): DealType {
        const sym = this.resolveVisibleBinding(varName);
        if (sym instanceof VariableSymbol) {
            const t = sym.type;
            if (t !== null) {
                return t;
            }
        }
        else if (sym instanceof FunctionSymbol) {
            return sym.funcType;
        }
        else if (sym instanceof IntrinsicSymbol) {
            return sym.type;
        }
        return TypeErrorType.INSTANCE;
    }
    private resolveVisibleBinding(name: string): Symbol | null {
        return this.resolveVisibleBindingInScope(this.currentScope, name);
    }
    private resolveVisibleBindingInScope(scope: SymbolTable, name: string): Symbol | null {
        let sym = scope.resolve(name);
        for (let i = 0; i < this.pendingScopes.length; i++) {
            const ps = this.pendingScopes[i];
            const pendingScope = ps.scope;
            if (sym !== null && pendingScope !== undefined
                && ps.remaining.has(name)
                && pendingScope.resolveLocal(name) === sym) {
                const parent = pendingScope.parent();
                sym = parent !== null ? parent.resolve(name) : null;
            }
        }
        return sym;
    }
    private getDeclaredType(sym: Symbol): DealType {
        if (sym instanceof VariableSymbol) {
            const t = sym.type;
            return t !== null ? t : TypeErrorType.INSTANCE;
        }
        if (sym instanceof FunctionSymbol) {
            return sym.funcType;
        }
        if (sym instanceof ClassSymbol) {
            return TypeChecker.classTypeOf(sym);
        }
        if (sym instanceof ModuleSymbol) {
            return TypeTable.INSTANCE;
        }
        if (sym instanceof IntrinsicSymbol) {
            return sym.type;
        }
        return TypeErrorType.INSTANCE;
    }
    private static isNullableOf(maybeNullable: DealType, other: DealType): boolean {
        return (maybeNullable instanceof TypeNullable
            && (other instanceof TypeNull || other instanceof TypeUndefined)
            && Types.isAssignable(other, maybeNullable))
            || (maybeNullable instanceof TypeUnknown
                && (other instanceof TypeNull || other instanceof TypeUndefined));
    }
    static opSymbol(op: BinaryOp): string {
        if (op === BinaryOp.ADD) {
            return '+';
        }
        if (op === BinaryOp.SUB) {
            return '-';
        }
        if (op === BinaryOp.MUL) {
            return '*';
        }
        if (op === BinaryOp.DIV) {
            return '/';
        }
        if (op === BinaryOp.POW) {
            return '**';
        }
        if (op === BinaryOp.EQ) {
            return '===';
        }
        if (op === BinaryOp.NEQ) {
            return '!==';
        }
        if (op === BinaryOp.LT) {
            return '<';
        }
        if (op === BinaryOp.LTE) {
            return '<=';
        }
        if (op === BinaryOp.GT) {
            return '>';
        }
        if (op === BinaryOp.GTE) {
            return '>=';
        }
        if (op === BinaryOp.AND) {
            return '&&';
        }
        return '||';
    }
    static typeName(t: DealType | null): string {
        if (t === null) {
            return 'null';
        }
        if (t instanceof TypeNull) {
            return 'null';
        }
        if (t instanceof TypeUndefined) {
            return 'undefined';
        }
        if (t instanceof TypeUnknown) {
            return 'unknown';
        }
        if (t instanceof TypeVoid) {
            return 'void';
        }
        if (t instanceof TypeBoolean) {
            return 'boolean';
        }
        if (t instanceof TypeNumber) {
            return 'number';
        }
        if (t instanceof TypeString) {
            return 'string';
        }
        if (t instanceof TypeTable) {
            return 'Record<string, unknown>';
        }
        if (t instanceof TypeErrorType) {
            return '<error>';
        }
        if (t instanceof TypeArray) {
            return TypeChecker.typeName(t.element) + '[]';
        }
        if (t instanceof TypeNullable) {
            return TypeChecker.typeName(t.inner) + (t.admitsNull ? ' | null' : '')
                + (t.admitsUndefined ? ' | undefined' : '');
        }
        if (t instanceof TypeClass) {
            return t.name;
        }
        return 'function';
    }
    private error(code: DiagnosticCode, message: string, span: Span): void {
        this.diagnostics.push(CompilerDiagnostic.error(code, message, span.range()));
    }
}
// PendingScope (block-local declaration-order tracking).
class PendingScope {
    readonly scope: SymbolTable | undefined;
    readonly remaining: Set<string>;
    constructor(scope: SymbolTable | undefined, remaining: Set<string>) {
        this.scope = scope;
        this.remaining = remaining;
    }
}
