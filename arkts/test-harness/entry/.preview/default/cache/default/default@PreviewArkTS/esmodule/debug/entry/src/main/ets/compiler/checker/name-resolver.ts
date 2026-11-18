import { Span, Block, ClassDeclaration, FunctionDeclaration, VariableDeclaration, IfStatement, ElseIfBranch, ElseBlockBranch, WhileStatement, ForOfStatement, TryStatement, BreakStatement, ContinueStatement, ReturnStatement, ExpressionStatement, DeleteStatement, ThrowStatement, ImportDeclaration, ExportDeclaration, FunctionExpr, BinaryExpr, UnaryExpr, AssertionExpr, InstanceofExpr, CallExpr, MemberAccessExpr, IndexExpr, ArrayLiteralExpr, ObjectLiteralExpr, HasExpr, AssignmentExpr, TemplateLiteralExpr, AwaitExpression, NamedType, QualifiedType, ArrayTypeNode, NullableType, FunctionTypeNode } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import type { StatementNode, ExpressionNode, TypeNode, ClassField, Parameter, ProgramNode } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import { CompilerDiagnostic } from "@bundle:dev.deal.harness/entry/ets/compiler/diagnostics/compiler-diagnostic";
import { DiagnosticCode } from "@bundle:dev.deal.harness/entry/ets/compiler/diagnostics/diagnostic-code";
import { CanonicalClassIdentity, ModuleIdentityBuiltin, ModuleIdentityProject, ProjectModuleIdentity } from "@bundle:dev.deal.harness/entry/ets/compiler/identity/identity";
import type { CanonicalModuleIdentity } from "@bundle:dev.deal.harness/entry/ets/compiler/identity/identity";
import { TypeNull, TypeUndefined, TypeUnknown, TypeVoid, TypeBoolean, TypeNumber, TypeString, TypeTable, TypeErrorType, TypeFunc, Types } from "@bundle:dev.deal.harness/entry/ets/compiler/types/types";
import type { DealType, TypeClass } from "@bundle:dev.deal.harness/entry/ets/compiler/types/types";
import { BuiltinErrorDeclaration } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/builtin-error";
import { ModuleNotFoundException } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/module-resolver";
import type { ModuleResolver } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/module-resolver";
import { ClassSymbol, FunctionSymbol, ModuleSymbol, SymbolTable, VariableSymbol } from "@bundle:dev.deal.harness/entry/ets/compiler/checker/symbols";
type ModuleClassification = (path: string) => CanonicalModuleIdentity | null;
export class NameResolver {
    private modulePath: string;
    private moduleResolver: ModuleResolver;
    private moduleClassification: ModuleClassification;
    private root: SymbolTable;
    private diagnostics: CompilerDiagnostic[] = [];
    private currentScope: SymbolTable;
    private scopeMap: Map<StatementNode, SymbolTable> = new Map<StatementNode, SymbolTable>();
    private classDeclarationNodes: Map<ClassSymbol, ClassDeclaration> = new Map<ClassSymbol, ClassDeclaration>();
    private loopDepth: number = 0;
    private modulesInProgress: Set<string>;
    constructor(modulePath: string, moduleResolver: ModuleResolver, modulesInProgress: Set<string> | null, moduleClassification: ModuleClassification | null) {
        this.modulePath = modulePath;
        this.moduleResolver = moduleResolver;
        this.modulesInProgress = modulesInProgress === null ? new Set<string>() : modulesInProgress;
        this.root = new SymbolTable(null);
        this.currentScope = this.root;
        if (moduleClassification !== null) {
            this.moduleClassification = moduleClassification;
        }
        else {
            this.moduleClassification = NameResolver.standaloneClassification(modulePath);
        }
    }
    static standaloneClassification(modulePath: string): ModuleClassification {
        const effective = modulePath === null ? '' : modulePath;
        return (path: string): CanonicalModuleIdentity | null => {
            if (path.length === 0) {
                return ModuleIdentityBuiltin.INSTANCE;
            }
            if (path === effective) {
                return new ModuleIdentityProject(new ProjectModuleIdentity(effective, effective, []));
            }
            return null;
        };
    }
    static intrinsicErrorIdentity(): CanonicalClassIdentity {
        return new CanonicalClassIdentity(ModuleIdentityBuiltin.INSTANCE, 'Error');
    }
    moduleIdentity(): CanonicalModuleIdentity | null {
        return this.moduleClassification(this.modulePath);
    }
    private classIdentityFor(wiringPath: string, className: string): CanonicalClassIdentity {
        const mp = wiringPath === null ? '' : wiringPath;
        const moduleIdentity = this.moduleClassification(mp);
        if (moduleIdentity === null) {
            throw new Error('no canonical public module identity for module path \'' + mp
                + "': a class there can never carry an identity (internal invariant violation — "
                + 'the identity representability gate precedes class typing)');
        }
        return new CanonicalClassIdentity(moduleIdentity, className);
    }
    private classTypeFor(name: string, wiringPath: string): TypeClass {
        return Types.classType(name, this.classIdentityFor(wiringPath, name), Types.providerModuleOf(wiringPath));
    }
    private errorClassType(): TypeClass {
        return Types.classType('Error', NameResolver.intrinsicErrorIdentity(), null);
    }
    // =======================================================================
    // Public API
    // =======================================================================
    resolve(program: ProgramNode): SymbolTable {
        this.seedIntrinsics();
        this.processImports(program);
        this.hoistClassDeclarations(program);
        this.hoistFunctionDeclarations(program);
        this.walkStatements(program.statements);
        return this.root;
    }
    scopeMapValue(): Map<StatementNode, SymbolTable> {
        return this.scopeMap;
    }
    setCurrentScope(scope: SymbolTable): void {
        this.currentScope = scope;
    }
    diagnosticsValue(): CompilerDiagnostic[] {
        return this.diagnostics;
    }
    // =======================================================================
    // Intrinsics
    // =======================================================================
    private seedIntrinsics(): void {
        const synth = Span.synthetic(this.modulePath);
        const builtinError = BuiltinErrorDeclaration.synthesized(synth);
        const errorFields: ClassField[] = [];
        for (let i = 0; i < builtinError.fields.length; i++) {
            errorFields.push(builtinError.fields[i].declaration);
        }
        this.root.define('Error', new ClassSymbol('Error', errorFields, '', builtinError.identity));
    }
    // =======================================================================
    // Imports
    // =======================================================================
    private processImports(program: ProgramNode): void {
        for (let i = 0; i < program.statements.length; i++) {
            const stmt = program.statements[i];
            if (stmt instanceof ImportDeclaration) {
                this.processImport(stmt as ImportDeclaration);
            }
        }
    }
    private processImport(imp: ImportDeclaration): void {
        const alias = imp.alias;
        const path = imp.modulePath;
        this.checkNoDollar(alias, imp.span);
        if (this.modulesInProgress.has(path)) {
            this.error(DiagnosticCode.E2005, "Circular import: '" + path + "'", imp.span);
            return;
        }
        this.modulesInProgress.add(path);
        try {
            const exports = this.moduleResolver.resolveModule(path, this.modulePath, this.modulesInProgress);
            const importedClasses = this.moduleResolver.resolveModuleClassSymbols(path, this.modulePath, this.modulesInProgress);
            const importedFunctions = this.moduleResolver.resolveModuleFunctionSymbols(path, this.modulePath, this.modulesInProgress);
            this.root.define(alias, new ModuleSymbol(alias, exports, imp.span, importedClasses, importedFunctions));
        }
        catch (e) {
            if (e instanceof ModuleNotFoundException) {
                this.error(DiagnosticCode.E2003, "Module not found: '" + path + "'", imp.span);
            }
        }
        finally {
            this.modulesInProgress.delete(path);
        }
    }
    // =======================================================================
    // Hoisting
    // =======================================================================
    private hoistClassDeclarations(program: ProgramNode): void {
        for (let i = 0; i < program.statements.length; i++) {
            const stmt = program.statements[i];
            if (stmt instanceof ClassDeclaration) {
                this.hoistClass(stmt as ClassDeclaration);
            }
            else if (stmt instanceof ExportDeclaration
                && stmt.declaration instanceof ClassDeclaration) {
                this.hoistClass(stmt.declaration as ClassDeclaration);
            }
        }
    }
    private hoistClass(cd: ClassDeclaration): void {
        const name = cd.name;
        this.checkNoDollar(name, cd.span);
        if (name === 'Error') {
            this.error(DiagnosticCode.E4006, "Cannot declare class 'Error': 'Error' is a built-in type", cd.span);
            return;
        }
        if (this.root.containsLocally(name)) {
            if (this.shadowsImport(name, cd.span)) {
                return;
            }
            else {
                this.error(DiagnosticCode.E2002, "Redeclaration of '" + name + "'", cd.span);
                return;
            }
        }
        const classSymbol = new ClassSymbol(name, cd.fields, this.modulePath, this.classIdentityFor(this.modulePath, name));
        this.classDeclarationNodes.set(classSymbol, cd);
        this.root.define(name, classSymbol);
        for (let i = 0; i < cd.fields.length; i++) {
            this.checkPropertyName(cd.fields[i].name, cd.fields[i].span);
        }
        if (cd.isJsonable()) {
            const clsType = this.classTypeFor(cd.name, this.modulePath);
            const fromJsonType = new TypeFunc([TypeString.INSTANCE], Types.nullable(clsType), false);
            this.root.define(cd.name + '$fromJson', new FunctionSymbol(cd.name + '$fromJson', fromJsonType, null, null));
            const toJsonType = new TypeFunc([clsType], TypeString.INSTANCE, false);
            this.root.define(cd.name + '$toJson', new FunctionSymbol(cd.name + '$toJson', toJsonType, null, null));
        }
    }
    private hoistFunctionDeclarations(program: ProgramNode): void {
        for (let i = 0; i < program.statements.length; i++) {
            const stmt = program.statements[i];
            if (stmt instanceof FunctionDeclaration) {
                this.hoistFunction(stmt as FunctionDeclaration);
            }
            else if (stmt instanceof ExportDeclaration
                && stmt.declaration instanceof FunctionDeclaration) {
                this.hoistFunction(stmt.declaration as FunctionDeclaration);
            }
        }
    }
    private hoistFunction(fd: FunctionDeclaration): void {
        const name = fd.name;
        if (!(this.isDeclarationFile() && NameResolver.isJsonHelperFunctionName(name))) {
            this.checkNoDollar(name, fd.span);
        }
        if (this.root.containsLocally(name)) {
            if (this.shadowsImport(name, fd.span)) {
                return;
            }
            else {
                this.error(DiagnosticCode.E2002, "Redeclaration of '" + name + "'", fd.span);
                return;
            }
        }
        const funcType = this.resolveResultTypeNode(fd.returnType);
        const paramTypes: DealType[] = [];
        for (let i = 0; i < fd.params.length; i++) {
            paramTypes.push(this.resolveTypeNode(fd.params[i].type));
        }
        const ft = new TypeFunc(paramTypes, funcType, fd.isAsync);
        const paramNodes: TypeNode[] = [];
        for (let i = 0; i < fd.params.length; i++) {
            paramNodes.push(fd.params[i].type);
        }
        this.root.define(name, new FunctionSymbol(name, ft, paramNodes, this.modulePath));
    }
    private shadowsImport(name: string, declSpan: Span): boolean {
        const existing = this.root.resolveLocal(name);
        if (existing instanceof ModuleSymbol) {
            const importSpan = existing.importSpan;
            if (importSpan !== null && NameResolver.spanIsBefore(declSpan, importSpan)) {
                this.error(DiagnosticCode.E2006, "Import '" + name + "' shadows module-level declaration", importSpan);
                this.root.remove(name);
                return false;
            }
            this.error(DiagnosticCode.E2007, "Module-level declaration '" + name + "' shadows import", declSpan);
            return true;
        }
        return false;
    }
    private static spanIsBefore(a: Span, b: Span): boolean {
        if (a.startLine < b.startLine) {
            return true;
        }
        if (a.startLine > b.startLine) {
            return false;
        }
        return a.startColumn < b.startColumn;
    }
    // =======================================================================
    // Statement walking
    // =======================================================================
    private walkStatements(statements: StatementNode[]): void {
        for (let i = 0; i < statements.length; i++) {
            this.walkStatement(statements[i]);
        }
    }
    private walkStatement(stmt: StatementNode): void {
        if (stmt instanceof VariableDeclaration) {
            this.walkVarDecl(stmt);
        }
        else if (stmt instanceof FunctionDeclaration) {
            this.walkFuncDecl(stmt);
        }
        else if (stmt instanceof ClassDeclaration) {
            this.walkClassDecl(stmt);
        }
        else if (stmt instanceof Block) {
            this.walkBlock(stmt);
        }
        else if (stmt instanceof IfStatement) {
            this.walkIf(stmt);
        }
        else if (stmt instanceof WhileStatement) {
            this.walkWhile(stmt);
        }
        else if (stmt instanceof ForOfStatement) {
            this.walkForOf(stmt);
        }
        else if (stmt instanceof TryStatement) {
            this.walkTry(stmt);
        }
        else if (stmt instanceof ImportDeclaration) {
            // already processed
        }
        else if (stmt instanceof ExportDeclaration) {
            this.walkStatement(stmt.declaration);
        }
        else if (stmt instanceof BreakStatement) {
            this.walkBreak(stmt);
        }
        else if (stmt instanceof ContinueStatement) {
            this.walkContinue(stmt);
        }
        else if (stmt instanceof ReturnStatement) {
            const retExpr = stmt.expr;
            if (retExpr !== null) {
                this.walkExpression(retExpr);
            }
        }
        else if (stmt instanceof ExpressionStatement) {
            this.walkExpression(stmt.expr);
        }
        else if (stmt instanceof DeleteStatement) {
            this.walkExpression(stmt.target);
        }
        else if (stmt instanceof ThrowStatement) {
            this.walkExpression(stmt.expr);
        }
    }
    // =======================================================================
    // F1: Expression walking — finds FunctionExpr nodes for Pass 1
    // =======================================================================
    private walkExpression(expr: ExpressionNode): void {
        if (expr instanceof FunctionExpr) {
            this.walkFunctionExpr(expr);
        }
        else if (expr instanceof BinaryExpr) {
            this.walkExpression(expr.left);
            this.walkExpression(expr.right);
        }
        else if (expr instanceof UnaryExpr) {
            this.walkExpression(expr.expr);
        }
        else if (expr instanceof AssertionExpr) {
            this.walkExpression(expr.value);
            this.resolveTypeNode(expr.target);
        }
        else if (expr instanceof InstanceofExpr) {
            this.walkExpression(expr.value);
            this.resolveTypeNode(expr.target);
        }
        else if (expr instanceof CallExpr) {
            this.walkExpression(expr.callee);
            for (let i = 0; i < expr.args.length; i++) {
                this.walkExpression(expr.args[i]);
            }
        }
        else if (expr instanceof MemberAccessExpr) {
            this.walkExpression(expr.obj);
        }
        else if (expr instanceof IndexExpr) {
            this.walkExpression(expr.array);
            this.walkExpression(expr.index);
        }
        else if (expr instanceof ArrayLiteralExpr) {
            for (let i = 0; i < expr.elements.length; i++) {
                this.walkExpression(expr.elements[i]);
            }
        }
        else if (expr instanceof ObjectLiteralExpr) {
            for (let i = 0; i < expr.properties.length; i++) {
                this.walkExpression(expr.properties[i].value);
            }
        }
        else if (expr instanceof HasExpr) {
            this.walkExpression(expr.obj);
            this.walkExpression(expr.key);
        }
        else if (expr instanceof AssignmentExpr) {
            this.walkExpression(expr.target);
            this.walkExpression(expr.value);
        }
        else if (expr instanceof TemplateLiteralExpr) {
            for (let i = 0; i < expr.parts.length; i++) {
                this.walkExpression(expr.parts[i]);
            }
        }
        else if (expr instanceof AwaitExpression) {
            this.walkExpression(expr.callee);
        }
    }
    private walkVarDecl(vd: VariableDeclaration): void {
        const name = vd.name;
        this.checkNoDollar(name, vd.span);
        const typeAnnotation = vd.typeAnnotation;
        const type = typeAnnotation === null ? null : this.resolveTypeNode(typeAnnotation);
        const declaredClass = typeAnnotation === null ? null : this.declaredClassSymbolOf(typeAnnotation);
        if (this.currentScope.containsLocally(name)) {
            if (this.currentScope === this.root && this.shadowsImport(name, vd.span)) {
                return;
            }
            else {
                this.error(DiagnosticCode.E2002, "Redeclaration of '" + name + "'", vd.span);
                return;
            }
        }
        this.walkExpression(vd.initializer);
        this.currentScope.define(name, new VariableSymbol(name, type, false, declaredClass, typeAnnotation));
    }
    declaredClassSymbolOf(tn: TypeNode): ClassSymbol | null {
        return NameResolver.classSymbolInScope(this.currentScope, tn);
    }
    classDeclarationNode(cs: ClassSymbol): ClassDeclaration | null {
        const v = this.classDeclarationNodes.get(cs);
        return v === undefined ? null : v;
    }
    private walkClassDecl(cd: ClassDeclaration): void {
        const name = cd.name;
        this.checkNoDollar(name, cd.span);
        if (name === 'Error') {
            this.error(DiagnosticCode.E4006, "Cannot declare class 'Error': 'Error' is a built-in type", cd.span);
            return;
        }
        for (let i = 0; i < cd.fields.length; i++) {
            const cf = cd.fields[i];
            this.checkPropertyName(cf.name, cf.span);
            this.rejectVoidDataAnnotation(cf.type);
        }
        if (!this.currentScope.containsLocally(name)) {
            const classSymbol = new ClassSymbol(name, cd.fields, this.modulePath, this.classIdentityFor(this.modulePath, name));
            this.classDeclarationNodes.set(classSymbol, cd);
            this.currentScope.define(name, classSymbol);
        }
    }
    private walkFunctionExpr(fe: FunctionExpr): void {
        const saved = this.currentScope;
        this.currentScope = this.currentScope.enterScope();
        this.scopeMap.set(fe.body, this.currentScope);
        this.bindParameters(fe.params);
        this.walkStatement(fe.body);
        this.currentScope = saved;
    }
    private walkFuncDecl(fd: FunctionDeclaration): void {
        if (this.currentScope !== this.root) {
            this.checkNoDollar(fd.name, fd.span);
            if (this.currentScope.containsLocally(fd.name)) {
                this.error(DiagnosticCode.E2002, "Redeclaration of '" + fd.name + "'", fd.span);
            }
        }
        if (!this.currentScope.containsLocally(fd.name)) {
            const funcType = this.resolveResultTypeNode(fd.returnType);
            const paramTypes: DealType[] = [];
            for (let i = 0; i < fd.params.length; i++) {
                paramTypes.push(this.resolveTypeNode(fd.params[i].type));
            }
            const ft = new TypeFunc(paramTypes, funcType, fd.isAsync);
            const paramNodes: TypeNode[] = [];
            for (let i = 0; i < fd.params.length; i++) {
                paramNodes.push(fd.params[i].type);
            }
            this.currentScope.define(fd.name, new FunctionSymbol(fd.name, ft, paramNodes, this.modulePath));
        }
        const saved = this.currentScope;
        this.currentScope = this.currentScope.enterScope();
        this.scopeMap.set(fd, this.currentScope);
        this.bindParameters(fd.params);
        this.walkStatement(fd.body);
        this.currentScope = saved;
    }
    private bindParameters(params: Parameter[]): void {
        const paramNames: Set<string> = new Set<string>();
        for (let i = 0; i < params.length; i++) {
            const p = params[i];
            const name = p.name;
            this.checkNoDollar(name, p.span);
            if (paramNames.has(name)) {
                this.error(DiagnosticCode.E2002, "Duplicate parameter '" + name + "'", p.span);
                continue;
            }
            paramNames.add(name);
            const paramType = this.resolveTypeNode(p.type);
            this.currentScope.define(name, new VariableSymbol(name, paramType, true, this.declaredClassSymbolOf(p.type), p.type));
        }
    }
    private walkBlock(block: Block): void {
        const saved = this.currentScope;
        this.currentScope = this.currentScope.enterScope();
        this.scopeMap.set(block, this.currentScope);
        this.walkStatements(block.statements);
        this.currentScope = saved;
    }
    private walkIf(is: IfStatement): void {
        this.walkExpression(is.condition);
        this.walkBlock(is.thenBlock);
        const branch = is.elseBranch;
        if (branch !== null) {
            if (branch instanceof ElseIfBranch) {
                this.walkIf(branch.value);
            }
            else if (branch instanceof ElseBlockBranch) {
                this.walkBlock(branch.value);
            }
        }
    }
    private walkWhile(ws: WhileStatement): void {
        this.walkExpression(ws.condition);
        this.loopDepth++;
        this.walkBlock(ws.body);
        this.loopDepth--;
    }
    private walkForOf(fos: ForOfStatement): void {
        this.walkExpression(fos.iterable);
        const forVarType = fos.varType;
        const varType = forVarType === null ? null : this.resolveTypeNode(forVarType);
        const varDeclaredClass = forVarType === null ? null : this.declaredClassSymbolOf(forVarType);
        this.checkNoDollar(fos.varName, fos.span);
        const saved = this.currentScope;
        this.currentScope = this.currentScope.enterScope();
        this.currentScope.define(fos.varName, new VariableSymbol(fos.varName, varType, false, varDeclaredClass, forVarType));
        this.loopDepth++;
        this.walkBlock(fos.body);
        this.loopDepth--;
        this.currentScope = saved;
    }
    private walkTry(ts: TryStatement): void {
        this.walkBlock(ts.tryBlock);
        this.checkNoDollar(ts.catchVar, ts.catchVarSpan);
        const saved = this.currentScope;
        this.currentScope = this.currentScope.enterScope();
        this.scopeMap.set(ts, this.currentScope);
        this.currentScope.define(ts.catchVar, new VariableSymbol(ts.catchVar, TypeUnknown.INSTANCE, true, null, null));
        this.walkBlock(ts.catchBlock);
        this.currentScope = saved;
    }
    private walkBreak(bs: BreakStatement): void {
        if (this.loopDepth === 0) {
            this.error(DiagnosticCode.E2000, "'break' must be inside a loop", bs.span);
        }
    }
    private walkContinue(cs: ContinueStatement): void {
        if (this.loopDepth === 0) {
            this.error(DiagnosticCode.E2000, "'continue' must be inside a loop", cs.span);
        }
    }
    // =======================================================================
    // $ prohibition helper
    // =======================================================================
    private checkNoDollar(name: string, span: Span): void {
        const reserved = new Set<string>([
            'Record', 'Promise', 'Object', 'undefined', 'switch', 'enum', 'case', 'default',
            'const', 'var', 'new', 'this', 'super', 'extends', 'implements', 'interface',
            'package', 'private', 'protected', 'public', 'static', 'yield', 'with', 'debugger',
            'do', 'finally', 'in', 'instanceof', 'typeof', 'void', 'eval', 'arguments'
        ]);
        if (reserved.has(name)) {
            this.error(DiagnosticCode.E2008, "Reserved binding identifier '" + name + "'", span);
        }
        this.checkPropertyName(name, span);
    }
    private checkPropertyName(name: string, span: Span): void {
        if (name.indexOf('$') >= 0) {
            this.error(DiagnosticCode.E2008, "Identifier '" + name + "' must not contain '$'", span);
        }
    }
    private isDeclarationFile(): boolean {
        return this.modulePath !== null && this.modulePath.endsWith('.d.deal');
    }
    private static isJsonHelperFunctionName(name: string): boolean {
        const sigil = name.lastIndexOf('$');
        if (sigil <= 0 || sigil === name.length - 1) {
            return false;
        }
        const suffix = name.substring(sigil + 1);
        if (suffix !== 'fromJson' && suffix !== 'toJson') {
            return false;
        }
        const first = name.charCodeAt(0);
        if (!((first >= 0x61 && first <= 0x7A) || (first >= 0x41 && first <= 0x5A) || first === 0x5F)) {
            return false;
        }
        for (let i = 1; i < sigil; i++) {
            const c = name.charCodeAt(i);
            if (!((c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A)
                || (c >= 0x30 && c <= 0x39) || c === 0x5F)) {
                return false;
            }
        }
        return true;
    }
    // =======================================================================
    // Type resolution from TypeNode
    // =======================================================================
    private rejectVoidDataAnnotation(node: TypeNode): void {
        if (node instanceof NamedType) {
            if (node.name === 'void') {
                this.error(DiagnosticCode.E3005, 'void is allowed only in function result positions', node.span);
            }
        }
        else if (node instanceof ArrayTypeNode) {
            this.rejectVoidDataAnnotation(node.elementType);
        }
        else if (node instanceof NullableType) {
            this.rejectVoidDataAnnotation(node.innerType);
        }
        else if (node instanceof FunctionTypeNode) {
            for (let i = 0; i < node.params.length; i++) {
                this.rejectVoidDataAnnotation(node.params[i].type);
            }
            const ret = node.returnType;
            if (!(ret instanceof NamedType && ret.name === 'void')) {
                this.rejectVoidDataAnnotation(ret);
            }
        }
        else if (node instanceof QualifiedType) {
            // no annotation
        }
    }
    resolveResultTypeNode(tn: TypeNode): DealType {
        if (tn instanceof NamedType && tn.name === 'void') {
            return TypeVoid.INSTANCE;
        }
        return this.resolveTypeNode(tn);
    }
    resolveTypeNode(tn: TypeNode): DealType {
        if (tn instanceof NamedType) {
            if (tn.name === 'void') {
                this.error(DiagnosticCode.E3005, 'void is allowed only in function result positions', tn.span);
                return TypeErrorType.INSTANCE;
            }
            return this.resolveNamedType(tn);
        }
        if (tn instanceof QualifiedType) {
            return this.resolveQualifiedType(tn);
        }
        if (tn instanceof ArrayTypeNode) {
            const elem = this.resolveTypeNode(tn.elementType);
            if (elem === TypeErrorType.INSTANCE) {
                return TypeErrorType.INSTANCE;
            }
            return Types.array(elem);
        }
        if (tn instanceof NullableType) {
            let nested: TypeNode = tn.innerType;
            while (nested instanceof NullableType) {
                if (nested.undefinedMember === tn.undefinedMember) {
                    this.error(DiagnosticCode.E3005, 'Invalid nullable type: Duplicate nullish member', tn.span);
                    return TypeErrorType.INSTANCE;
                }
                nested = nested.innerType;
            }
            const inner = this.resolveTypeNode(tn.innerType);
            if (inner === TypeErrorType.INSTANCE) {
                return TypeErrorType.INSTANCE;
            }
            try {
                return Types.withNullish(inner, tn.undefinedMember, true);
            }
            catch (e) {
                this.error(DiagnosticCode.E3005, 'Invalid nullable type: ' + (e as Error).message, tn.span);
                return TypeErrorType.INSTANCE;
            }
        }
        if (tn instanceof FunctionTypeNode) {
            const paramTypes: DealType[] = [];
            for (let i = 0; i < tn.params.length; i++) {
                const p = tn.params[i];
                this.checkNoDollar(p.name, p.span);
                const pt = this.resolveTypeNode(p.type);
                if (pt === TypeErrorType.INSTANCE) {
                    return TypeErrorType.INSTANCE;
                }
                paramTypes.push(pt);
            }
            const ret = this.resolveResultTypeNode(tn.returnType);
            if (ret === TypeErrorType.INSTANCE) {
                return TypeErrorType.INSTANCE;
            }
            return new TypeFunc(paramTypes, ret, tn.isAsync);
        }
        return TypeErrorType.INSTANCE;
    }
    private resolveQualifiedType(qt: QualifiedType): DealType {
        const sym = this.currentScope.resolve(qt.moduleName);
        if (!(sym instanceof ModuleSymbol)) {
            this.error(DiagnosticCode.E3004, "Unknown module '" + qt.moduleName + "'", qt.span);
            return TypeErrorType.INSTANCE;
        }
        const moduleSym = sym as ModuleSymbol;
        const exportType = moduleSym.exports.get(qt.typeName);
        if (exportType === undefined) {
            const available: string[] = [];
            moduleSym.exports.forEach((value, key) => {
                available.push(key);
            });
            this.error(DiagnosticCode.E2004, "Export '" + qt.typeName + "' not found in module '"
                + qt.moduleName + "'. Available: " + available.join(', '), qt.span);
            return TypeErrorType.INSTANCE;
        }
        return exportType;
    }
    private resolveNamedType(nt: NamedType): DealType {
        const name = nt.name;
        if (name === 'null') {
            return TypeNull.INSTANCE;
        }
        if (name === 'boolean') {
            return TypeBoolean.INSTANCE;
        }
        if (name === 'number') {
            return TypeNumber.INSTANCE;
        }
        if (name === 'string') {
            return TypeString.INSTANCE;
        }
        if (name === 'Record<string, unknown>') {
            return TypeTable.INSTANCE;
        }
        if (name === 'undefined') {
            return TypeUndefined.INSTANCE;
        }
        if (name === 'unknown') {
            return TypeUnknown.INSTANCE;
        }
        if (name === 'void') {
            return TypeVoid.INSTANCE;
        }
        if (name === 'Error') {
            return this.errorClassType();
        }
        const sym = this.currentScope.resolve(name);
        if (sym instanceof ClassSymbol) {
            return Types.classType(sym.name(), sym.identity, Types.providerModuleOf(sym.modulePath));
        }
        this.error(DiagnosticCode.E3004, "Unknown type '" + name + "'", nt.span);
        return TypeErrorType.INSTANCE;
    }
    resolveClassSymbol(cls: TypeClass): ClassSymbol | null {
        const mine = this.moduleIdentity();
        if (mine !== null && cls.identity.moduleIdentity.equals(mine)) {
            const sym = this.currentScope.resolve(cls.name);
            if (sym instanceof ClassSymbol) {
                return sym;
            }
        }
        try {
            return this.moduleResolver.resolveClassSymbolByIdentity(cls.name, cls.identity.moduleIdentity, this.modulePath);
        }
        catch (e) {
            if (e instanceof ModuleNotFoundException) {
                return null;
            }
        }
        return null;
    }
    resolveClassSymbolByPath(className: string, modulePath: string): ClassSymbol | null {
        if (modulePath === null || modulePath.length === 0 || modulePath === this.modulePath) {
            const sym = this.currentScope.resolve(className);
            if (sym instanceof ClassSymbol) {
                return sym;
            }
            return null;
        }
        try {
            return this.moduleResolver.resolveClassSymbol(className, modulePath, this.modulePath);
        }
        catch (e) {
            if (e instanceof ModuleNotFoundException) {
                return null;
            }
        }
        return null;
    }
    resolveTypeNodeInModule(typeNode: TypeNode, modulePath: string): DealType | null {
        if (modulePath === null || modulePath.length === 0 || modulePath === this.modulePath) {
            return this.resolveTypeNode(typeNode);
        }
        try {
            return this.moduleResolver.resolveTypeNodeInModule(typeNode, modulePath, this.modulePath);
        }
        catch (e) {
            if (e instanceof ModuleNotFoundException) {
                return null;
            }
        }
        return null;
    }
    resolveTypeNodeClassSymbol(typeNode: TypeNode): ClassSymbol | null {
        return NameResolver.classSymbolInScope(this.root, typeNode);
    }
    resolveTypeNodeClassSymbolInModule(typeNode: TypeNode, modulePath: string): ClassSymbol | null {
        if (modulePath === null || modulePath.length === 0 || modulePath === this.modulePath) {
            return this.resolveTypeNodeClassSymbol(typeNode);
        }
        try {
            return this.moduleResolver.resolveTypeNodeClassSymbolInModule(typeNode, modulePath, this.modulePath);
        }
        catch (e) {
            if (e instanceof ModuleNotFoundException) {
                return null;
            }
        }
        return null;
    }
    static classSymbolInScope(scope: SymbolTable | null, typeNode: TypeNode | null): ClassSymbol | null {
        if (scope === null || typeNode === null) {
            return null;
        }
        if (typeNode instanceof NamedType) {
            const sym = scope.resolve(typeNode.name);
            return sym instanceof ClassSymbol ? sym as ClassSymbol : null;
        }
        if (typeNode instanceof QualifiedType) {
            const sym = scope.resolve(typeNode.moduleName);
            if (sym instanceof ModuleSymbol) {
                const cs = (sym as ModuleSymbol).classSymbols.get(typeNode.typeName);
                return cs === undefined ? null : cs;
            }
            return null;
        }
        if (typeNode instanceof NullableType) {
            return NameResolver.classSymbolInScope(scope, typeNode.innerType);
        }
        if (typeNode instanceof ArrayTypeNode) {
            return NameResolver.classSymbolInScope(scope, typeNode.elementType);
        }
        return null;
    }
    isFunctionExportedFromModule(modulePath: string, functionName: string): boolean {
        if (modulePath === null || modulePath.length === 0 || modulePath === this.modulePath) {
            return this.root.resolve(functionName) !== null;
        }
        try {
            const exports = this.moduleResolver.resolveModule(modulePath, this.modulePath, new Set<string>());
            return exports.has(functionName);
        }
        catch (e) {
            if (e instanceof ModuleNotFoundException) {
                return false;
            }
        }
        return false;
    }
    isFunctionExportedFromIdentity(declaringModule: CanonicalModuleIdentity, functionName: string): boolean {
        const mine = this.moduleIdentity();
        if (mine !== null && declaringModule.equals(mine)
            && this.root.resolve(functionName) !== null) {
            return true;
        }
        try {
            return this.moduleResolver.isFunctionExportedFromModule(declaringModule, functionName, this.modulePath);
        }
        catch (e) {
            if (e instanceof ModuleNotFoundException) {
                return false;
            }
        }
        return false;
    }
    // =======================================================================
    // Helpers
    // =======================================================================
    private error(code: DiagnosticCode, message: string, span: Span): void {
        this.diagnostics.push(CompilerDiagnostic.error(code, message, span.range()));
    }
}
