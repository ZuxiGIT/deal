// TypeChecker — port of deal.checker.TypeChecker (pass 2): computes the type
// of every expression, verifies statement rules, manages null narrowing,
// contextual typing for table reads and class construction, and the
// @jsonable field validation / cycle detection.

import {
  Span, StatementNode, ExpressionNode, TypeNode, Block, ClassField, ClassDeclaration,
  FunctionDeclaration, VariableDeclaration, ReturnStatement, IfStatement, ElseIfBranch,
  ElseBlockBranch, WhileStatement, ForStatement, ForOfStatement, TryStatement, BreakStatement,
  ContinueStatement, ExpressionStatement, ImportDeclaration, ExportDeclaration,
  DeleteStatement, ThrowStatement, Parameter, FunctionExpr, LiteralExpr, IdentifierExpr,
  BinaryExpr, UnaryExpr, ConditionalExpr, AssertionExpr, InstanceofExpr, CallExpr, OptionalGuardExpr, OptionalChainExpr, MemberAccessExpr,
  IndexExpr, ArrayLiteralExpr, ObjectLiteralExpr, HasExpr, AssignmentExpr,
  TemplateLiteralExpr, AwaitExpression, NamedType, QualifiedType, ArrayTypeNode,
  NullableType, FunctionTypeNode, Property, ProgramNode, NullLiteral, BooleanLiteral,
  NumberLiteral, StringLiteral, BinaryOp, UnaryOp, AssignmentOperator
} from '../ast/nodes';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticCode } from '../diagnostics/diagnostic-code';
import { DiagnosticRange } from '../diagnostics/range';
import {
  CallContext, CauseContext, ConstructionContext, DiagnosticFacts, LanguageDifference, PathKind, PathSegment,
  LookupStatus, NameCandidate, NameContext, NameObservation, Operand, OperatorContext, TypeComponent, TypeComponentKind,
  TypeMismatch
} from '../diagnostics/diagnostic-facts';
import {
  CanonicalClassIdentity
} from '../identity/identity';
import {
  DealType, TypeNull, TypeUndefined, TypeUnknown, TypeVoid, TypeNever, TypeBoolean, TypeNumber,
  TypeString, TypeTable, TypeErrorType, TypeArray, TypeNullable, TypeClass, TypeFunc, Types
} from '../types/types';
import { CheckResult } from './check-result';
import { CheckedSelections, SelectedTarget } from './checked-selections';
import { IntrinsicOperation } from './intrinsic-operation';
import { StringIntrinsic } from './string-intrinsic';
import { BuiltinNamespaceCall } from './builtin-namespace-call';
import { missingExportDiagnostic } from './missing-export-diagnostic';
import { NameResolver } from './name-resolver';
import { FlowSubject, PropertyEpoch, LostBindingRefinement, NullNarrowing } from './null-narrowing';
import { ReturnAnalysis } from './return-analysis';
import { StructMap } from './struct-map';
import { ClassSymbol, FunctionSymbol, IntrinsicSymbol, ModuleSymbol, Symbol, SymbolTable, VariableSymbol } from './symbols';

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

class ConditionFlow {
  readonly whenTrue: NullNarrowing;
  readonly whenFalse: NullNarrowing;

  constructor(whenTrue: NullNarrowing, whenFalse: NullNarrowing) {
    this.whenTrue = whenTrue;
    this.whenFalse = whenFalse;
  }
}

class AssignmentCapture {
  readonly entry: NullNarrowing;
  readonly creation: Span;

  constructor(entry: NullNarrowing, creation: Span) {
    this.entry = entry;
    this.creation = creation;
  }
}

class LoopFlow {
  readonly breaks: NullNarrowing[] = [];
  readonly continues: NullNarrowing[] = [];
}

export class TypeChecker {
  private modulePath: string;
  private rootTable: SymbolTable;
  private nameResolver: NameResolver;
  private scopeMap: Map<StatementNode, SymbolTable>;
  private diagnostics: CompilerDiagnostic[] = [];
  private typeMap: Map<ExpressionNode, DealType> = new Map<ExpressionNode, DealType>();
  private narrowing: NullNarrowing = new NullNarrowing();
  private flowReachable = true;
  private expectedType: DealType | null = null;
  private contextualReadPosition = false;
  private pendingContextualReadPosition = false;
  private contextualClassDecl: ClassSymbol | null = null;
  private constructedClassDecls: Map<ExpressionNode, ClassSymbol> = new Map<ExpressionNode, ClassSymbol>();
  private exactClassDecls: Map<ExpressionNode, ClassSymbol> = new Map<ExpressionNode, ClassSymbol>();
  private constructedDeclNodes: Map<ExpressionNode, ClassDeclaration> = new Map<ExpressionNode, ClassDeclaration>();
  private narrowedReads: Set<ExpressionNode> = new Set<ExpressionNode>();
  private readonly declaredPropertyTypes: Map<ExpressionNode, DealType> = new Map<ExpressionNode, DealType>();
  private readonly assignmentReads: Map<AssignmentExpr, DealType> = new Map<AssignmentExpr, DealType>();
  private readonly declaredReadTypes = new Map<ExpressionNode, DealType>();
  private readonly resolvedBindings = new Map<IdentifierExpr, Symbol>();
  private readonly selectedIntrinsics = new Map<CallExpr, IntrinsicOperation>();
  private readonly selectedMembers = new Map<MemberAccessExpr, SelectedTarget>();
  private readonly selectedProperties = new Map<Property, ClassField>();
  private readonly selectedCallees = new Map<CallExpr, SelectedTarget>();
  private readonly lostRefinementReads: Map<ExpressionNode, LostBindingRefinement> = new Map<ExpressionNode, LostBindingRefinement>();
  private readonly propertyReadEpochs: Map<ExpressionNode, PropertyEpoch> = new Map<ExpressionNode, PropertyEpoch>();
  private readonly conditionFlows: Map<ExpressionNode, ConditionFlow> = new Map<ExpressionNode, ConditionFlow>();
  private instanceofTargets: Map<InstanceofExpr, TypeClass> = new Map<InstanceofExpr, TypeClass>();
  private tryAssignments: Symbol[][] = [];
  private tryEntryFacts: NullNarrowing[] = [];
  private tryEntryScopes: SymbolTable[] = [];
  private insideAsyncFunction = false;
  private directAwaitCallee: CallExpr | null = null;
  private directBuiltinCall: CallExpr | null = null;
  private optionalTerminal: ExpressionNode | null = null;
  private terminatingPosition: ExpressionNode | null = null;
  private currentReturnType: DealType | null = null;
  private currentReturnAnnotation: TypeNode | null = null;
  private currentReturnContext: ClassSymbol | null = null;
  private currentScope: SymbolTable;
  private loopDepth: number = 0;
  private loopAssignments: Symbol[][] = [];
  private loopFlows: LoopFlow[] = [];
  private loopSavedNarrowing: NullNarrowing[] = [];
  private pendingScopes: PendingScope[] = [];
  private assignmentTargetMode = false;
  private readonly uninitializedBindings: Map<Symbol, number> = new Map<Symbol, number>();
  private readonly assignmentCaptures: AssignmentCapture[] = [];
  private classDeclarationScopes: Map<ClassDeclaration, SymbolTable> = new Map<ClassDeclaration, SymbolTable>();
  private jsonableClassDeps: StructMap<CanonicalClassIdentity, CanonicalClassIdentity[]> =
    new StructMap<CanonicalClassIdentity, CanonicalClassIdentity[]>((a, b) => a.equals(b));
  private jsonableClassSpans: StructMap<CanonicalClassIdentity, Span> =
    new StructMap<CanonicalClassIdentity, Span>((a, b) => a.equals(b));

  private constructor(modulePath: string, rootTable: SymbolTable,
                      nameResolver: NameResolver, scopeMap: Map<StatementNode, SymbolTable>) {
    this.modulePath = modulePath;
    this.rootTable = rootTable;
    this.nameResolver = nameResolver;
    this.scopeMap = scopeMap;
    this.currentScope = rootTable;
  }

  static check(modulePath: string, symbolTable: SymbolTable, nameResolver: NameResolver,
               program: ProgramNode): CheckResult {
    const scopeMap = nameResolver.scopeMapValue();
    const nameDiags = nameResolver.diagnosticsValue();
    if (TypeChecker.hasErrors(nameDiags)) {
      return new CheckResult(
        new Map<ExpressionNode, DealType>(), symbolTable,
        new Map<StatementNode, SymbolTable>(scopeMap),
        nameDiags.slice(), new Map<ClassDeclaration, SymbolTable>(),
        new Map<ExpressionNode, ClassDeclaration>(),
        new Map<ExpressionNode, ClassSymbol>(),
        new Set<ExpressionNode>(),
        new Map<InstanceofExpr, TypeClass>());
    }
    const checker = new TypeChecker(modulePath, symbolTable, nameResolver, scopeMap);
    checker.pushPendingScopeStmts(program.statements, symbolTable);
    checker.walkStatements(program.statements);
    checker.detectJsonableCycles();
    const merged = nameDiags.concat(checker.diagnostics);
    return new CheckResult(
      new Map<ExpressionNode, DealType>(checker.typeMap), checker.rootTable,
      new Map<StatementNode, SymbolTable>(scopeMap),
      merged, new Map<ClassDeclaration, SymbolTable>(checker.classDeclarationScopes),
      new Map<ExpressionNode, ClassDeclaration>(checker.constructedDeclNodes),
      new Map<ExpressionNode, ClassSymbol>(checker.exactClassDecls),
      new Set<ExpressionNode>(checker.narrowedReads),
      new Map<InstanceofExpr, TypeClass>(checker.instanceofTargets),
      new Map<ExpressionNode, DealType>(checker.declaredPropertyTypes),
      new Map<AssignmentExpr, DealType>(checker.assignmentReads),
      new Map<ExpressionNode, DealType>(checker.declaredReadTypes),
      new Map<IdentifierExpr, Symbol>(checker.resolvedBindings),
      new CheckedSelections(checker.selectedIntrinsics, checker.selectedMembers,
        nameResolver.selectedTypes, nameResolver.selectedNamespaces, nameResolver.selectedAnnotations,
        checker.selectedCallees, nameResolver.selectedDeclarations, checker.selectedProperties));
  }

  static hasErrors(diagnostics: CompilerDiagnostic[]): boolean {
    for (let i = 0; i < diagnostics.length; i++) {
      if (diagnostics[i].severity === 'error') {
        return true;
      }
    }
    return false;
  }

  // =======================================================================
  // Statement walking (scope-aware)
  // =======================================================================

  private walkStatements(statements: StatementNode[]): void {
    for (const statement of statements) {
      const reaching = this.flowReachable;
      const before = this.narrowing;
      if (!reaching) this.narrowing = before.branch();
      this.walkStatement(statement);
      if (!reaching) {
        this.narrowing = before;
        this.flowReachable = false;
      } else if (ReturnAnalysis.cannotCompleteNormally(statement, (expression: ExpressionNode): boolean => this.neverExpression(expression))) {
        this.flowReachable = false;
      }
    }
  }

  private walkStatement(stmt: StatementNode): void {
    const blockScope = stmt instanceof Block;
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
    } else if (stmt instanceof FunctionDeclaration) {
      this.checkFunctionDeclaration(stmt);
    } else if (stmt instanceof ClassDeclaration) {
      this.checkClassDeclaration(stmt);
    } else if (stmt instanceof ReturnStatement) {
      this.checkReturnStatement(stmt);
    } else if (stmt instanceof IfStatement) {
      this.checkIfStatement(stmt);
    } else if (stmt instanceof WhileStatement) {
      this.checkWhileStatement(stmt);
    } else if (stmt instanceof ForStatement) {
      this.checkForStatement(stmt);
    } else if (stmt instanceof ForOfStatement) {
      this.checkForOfStatement(stmt);
    } else if (stmt instanceof BreakStatement) {
      this.checkBreak(stmt);
    } else if (stmt instanceof ContinueStatement) {
      this.checkContinue(stmt);
    } else if (stmt instanceof ExpressionStatement) {
      this.checkTerminatingPosition(stmt.expr);
    } else if (stmt instanceof ImportDeclaration) {
      // already resolved
    } else if (stmt instanceof ExportDeclaration) {
      this.walkStatement(stmt.declaration);
    } else if (stmt instanceof DeleteStatement) {
      this.checkDeleteStatement(stmt);
    } else if (stmt instanceof TryStatement) {
      this.checkTryStatement(stmt);
    } else if (stmt instanceof ThrowStatement) {
      this.checkThrowStatement(stmt);
    } else if (stmt instanceof Block) {
      this.walkStatements(stmt.statements);
    }

    this.currentScope = savedScope;
    this.nameResolver.setCurrentScope(savedScope);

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
        } else if (scope !== this.rootTable && child instanceof FunctionDeclaration) {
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
        this.error(DiagnosticCode.E4007,
          'Field type is not jsonable: ' + TypeChecker.typeName(fieldType), cf.span);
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

  private exactFieldClassSymbol(owner: ClassSymbol, fieldTypeNode: TypeNode,
                                resolvedFieldType: DealType): ClassSymbol | null {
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
    } else if (t instanceof TypeArray) {
      this.collectJsonableClassDeps(t.element, deps);
    } else if (t instanceof TypeNullable) {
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
    const color: StructMap<CanonicalClassIdentity, number> =
      new StructMap<CanonicalClassIdentity, number>((a, b) => a.equals(b));
    const parent: StructMap<CanonicalClassIdentity, CanonicalClassIdentity> =
      new StructMap<CanonicalClassIdentity, CanonicalClassIdentity>((a, b) => a.equals(b));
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

  private dfsDetectCycle(node: CanonicalClassIdentity,
                         color: StructMap<CanonicalClassIdentity, number>,
                         parent: StructMap<CanonicalClassIdentity, CanonicalClassIdentity>): void {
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
          this.error(DiagnosticCode.E4008,
            'Circular @jsonable class dependency: ' + pathStr, span);
        } else {
          this.diagnostics.push(new CompilerDiagnostic(DiagnosticCode.E4008.code, 'error',
            'Circular @jsonable class dependency: ' + pathStr,
            DiagnosticRange.synthetic(this.modulePath), null));
        }
      } else if (neighborColor === 0) {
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
    if (vd.initializer === null) {
      for (const pending of this.pendingScopes) {
        if (pending.scope === this.currentScope) { pending.remaining.delete(vd.name); break; }
      }
      const binding = this.currentScope.resolveLocal(vd.name);
      if (binding === null) { throw new Error('Uninitialized declaration binding missing'); }
      this.uninitializedBindings.set(binding, this.assignmentCaptures.length);
      this.nameResolver.selectDeclaration(vd, binding);
      this.recordDeclaration(vd.name);
      return;
    }
    let targetType: DealType | null;
    const typeAnnotation = vd.typeAnnotation;
    if (typeAnnotation !== null) {
      targetType = this.nameResolver.resolveTypeNode(typeAnnotation);
    } else {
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
    if (vd.initializer instanceof FunctionExpr) {
      for (let i = 0; i < this.pendingScopes.length; i++) {
        const pending = this.pendingScopes[i];
        if (pending.scope === this.currentScope) {
          pending.remaining.delete(vd.name);
          break;
        }
      }
    }
    const exprType = this.checkContextualReadPosition(vd.initializer);
    let voidInitError = false;
    if (Types.resultOnly(exprType)) {
      this.voidDataError(DiagnosticCode.E3001, 'Void results cannot initialize bindings',
        vd.initializer.span, vd.initializer, 'binding.initialize');
      voidInitError = true;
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

    if (exprType !== TypeErrorType.INSTANCE) {
      if (targetType === null) {
        targetType = this.inferTypeFromExpression(vd.initializer, exprType);
        if (targetType !== null) {
          const sym = this.currentScope.resolve(vd.name);
          if (sym instanceof VariableSymbol && sym.type === null) {
            const provenance = sym.declaredClass !== null ? sym.declaredClass : initDeclaredClass;
            this.currentScope.defineReplace(vd.name,
              new VariableSymbol(vd.name, targetType, false, provenance, sym.declaredType,
                sym.isConst, sym.declarationRange));
          }
        }
      }
      if (targetType !== null && !voidInitError) {
        const diagnosticIndex = this.diagnostics.length;
        this.checkAssignment(targetType, exprType, vd.initializer.span, typeAnnotation);
        this.attachReadEvidence(diagnosticIndex, vd.initializer);
        const targetSym = this.currentScope.resolveLocal(vd.name);
        const targetDecl = targetSym instanceof VariableSymbol ? targetSym.declaredClass : null;
        this.checkClassProvenance(targetDecl, targetType, initDeclaredClass, exprType, vd.initializer.span);
      }
    }

    this.nameResolver.selectDeclaration(vd, this.currentScope.resolveLocal(vd.name));
    this.recordDeclaration(vd.name);
    if (targetType !== null && !voidInitError && exprType !== TypeErrorType.INSTANCE
        && this.isAssignable(targetType, exprType)) {
      this.refineAssignedBinding(vd.name, targetType, exprType);
      if (vd.isConst && exprType instanceof TypeBoolean) {
        const subjects: FlowSubject[] = [];
        this.collectGuardSubjects(vd.initializer, subjects);
        const flow = this.conditionFlows.get(vd.initializer);
        const binding = this.currentScope.resolveLocal(vd.name);
        if (flow !== undefined && binding !== null) {
          this.narrowing.storeAlias(binding, flow.whenTrue, flow.whenFalse, subjects);
        }
      }
    }
  }

  private collectGuardSubjects(expression: ExpressionNode, subjects: FlowSubject[]): void {
    if (expression instanceof IdentifierExpr) {
      for (const subject of this.narrowing.aliasSubjects(this.resolveVisibleBinding(expression.name))) {
        if (!subjects.some((entry: FlowSubject): boolean => entry.equals(subject))) subjects.push(subject);
      }
    } else if (expression instanceof UnaryExpr && expression.op === UnaryOp.NOT) {
      this.collectGuardSubjects(expression.expr, subjects);
    } else if (expression instanceof BinaryExpr) {
      if (expression.op === BinaryOp.AND || expression.op === BinaryOp.OR) {
        this.collectGuardSubjects(expression.left, subjects);
        this.collectGuardSubjects(expression.right, subjects);
      } else if (expression.op === BinaryOp.EQ || expression.op === BinaryOp.NEQ) {
        const left = expression.left;
        const right = expression.right;
        if (left instanceof UnaryExpr && left.op === UnaryOp.TYPEOF) this.addGuardSubject(left.expr, subjects);
        else if (right instanceof UnaryExpr && right.op === UnaryOp.TYPEOF) this.addGuardSubject(right.expr, subjects);
        else if (TypeChecker.nullishGuardKind(left) !== null) this.addGuardSubject(right, subjects);
        else if (TypeChecker.nullishGuardKind(right) !== null) this.addGuardSubject(left, subjects);
      }
    } else if (expression instanceof InstanceofExpr) this.addGuardSubject(expression.value, subjects);
  }

  private addGuardSubject(expression: ExpressionNode, subjects: FlowSubject[]): void {
    const subject = this.guardSubject(expression);
    if (subject !== null && !subjects.some((entry: FlowSubject): boolean => entry.equals(subject))) subjects.push(subject);
  }

  private refineAssignedBinding(name: string, target: DealType, value: DealType): void {
    let stored = target instanceof TypeFunc && value instanceof TypeFunc && !Types.equals(target, value)
      ? target : value;
    const base = target instanceof TypeNullable ? target.inner : target;
    const valueBase = value instanceof TypeNullable ? value.inner : value;
    if (base instanceof TypeArray && base.readonly && valueBase instanceof TypeArray) {
      stored = base;
      if (value instanceof TypeNullable) {
        if (value.admitsNull) stored = Types.withNullish(stored, false, false);
        if (value.admitsUndefined) stored = Types.withNullish(stored, true, false);
      }
    }
    this.narrowing.narrow(new FlowSubject(this.resolveVisibleBinding(name), null), stored);
  }

  private recordDeclaration(varName: string): void {
    this.narrowing.onAssignment(this.currentScope.resolveLocal(varName));
  }

  private recordAssignment(varName: string, span: Span): void {
    const range = span.range();
    const binding = this.resolveVisibleBinding(varName);
    if (binding === null) {
      return;
    }
    this.narrowing.invalidateAtAssignment(binding, range);
    if (this.flowReachable) {
      for (const entry of this.tryEntryFacts) entry.invalidateAtAssignment(binding, range);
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
    const savedReturnAnnotation = this.currentReturnAnnotation;
    const savedReturnContext = this.currentReturnContext;
    const savedInsideAsync = this.insideAsyncFunction;
    if (funcType !== null) {
      this.currentReturnType = funcType.returnType;
      this.currentReturnAnnotation = fd.returnType;
      this.currentReturnContext = TypeChecker.exactAnnotationClassSymbol(this.currentScope, fd.returnType);
      this.insideAsyncFunction = funcType.isAsync;
    }

    this.swapFunctionFlow(fd.span, () => {
      this.walkStatement(fd.body);
    });

    if (funcType !== null && !fd.isExternal) {
      const retType = funcType.returnType;
      if (!(retType instanceof TypeVoid) && !ReturnAnalysis.definitelyReturnsBlock(fd.body, (expression: ExpressionNode): boolean => this.neverExpression(expression))) {
        this.reportMissingReturn("Function '" + fd.name + "' must return a value on all paths",
          fd.span, retType, fd.returnType, fd.body);
      }
    }

    this.currentReturnType = savedReturnType;
    this.currentReturnAnnotation = savedReturnAnnotation;
    this.currentReturnContext = savedReturnContext;
    this.insideAsyncFunction = savedInsideAsync;
  }

  // Swaps the flow-sensitive state for a nested function body (no captured
  // narrowing; isolated loop/try bookkeeping).
  private swapFunctionFlow(creation: Span, body: () => void): void {
    const savedNarrowing = this.narrowing;
    const savedLoopAssignments = this.loopAssignments;
    const savedTryAssignments = this.tryAssignments;
    const savedTryEntryFacts = this.tryEntryFacts;
    const savedTryEntryScopes = this.tryEntryScopes;
    const savedLoopSavedNarrowing = this.loopSavedNarrowing;
    const savedLoopFlows = this.loopFlows;
    const savedLoopDepth = this.loopDepth;
    this.assignmentCaptures.push(new AssignmentCapture(savedNarrowing, creation));
    const savedReachable = this.flowReachable;
    this.flowReachable = true;
    this.narrowing = savedNarrowing.functionBranch();
    this.loopAssignments = [];
    this.tryAssignments = [];
    this.tryEntryFacts = [];
    this.tryEntryScopes = [];
    this.loopSavedNarrowing = [];
    this.loopFlows = [];
    this.loopDepth = 0;
    body();
    this.assignmentCaptures.pop();
    this.flowReachable = savedReachable;
    this.narrowing = savedNarrowing;
    this.loopAssignments = savedLoopAssignments;
    this.tryAssignments = savedTryAssignments;
    this.tryEntryFacts = savedTryEntryFacts;
    this.tryEntryScopes = savedTryEntryScopes;
    this.loopSavedNarrowing = savedLoopSavedNarrowing;
    this.loopFlows = savedLoopFlows;
    this.loopDepth = savedLoopDepth;
  }

  // =======================================================================
  // Return statement
  // =======================================================================

  private reportMissingReturn(message: string, span: Span, result: DealType,
                              annotation: TypeNode, body: Block): void {
    const facts = new DiagnosticFacts('return.not-definite', 'return.flow',
      TypeChecker.typeName(result), 'not all paths return or throw', [
        'Implement the intended result on all required paths; no dummy return or result widening is inferred. '
          + 'See docs/spec-v1.6.md#definite-return-analysis and #return-type-requirements; '
          + 'schematic examples: if (condition) { return chosen; } else { return other; }, '
          + 'or throw an explicitly chosen Error. Choose result values and failure semantics yourself.'
      ]);
    let diagnostic = CompilerDiagnostic.error(DiagnosticCode.E5002, message, span.range())
      .withFacts(facts).withNote('Declared result annotation', annotation.span.range());
    const obligation = ReturnAnalysis.unmetObligation(body);
    if (obligation !== null) {
      diagnostic = diagnostic.withNote(obligation.explanation, obligation.span.range());
    }
    this.diagnostics.push(diagnostic);
  }

  private addReturnAnnotation(diagnostic: CompilerDiagnostic): CompilerDiagnostic {
    const annotation = this.currentReturnAnnotation;
    return annotation === null ? diagnostic
      : diagnostic.withNote('Declared result annotation', annotation.span.range());
  }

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
      const exprType = this.checkTerminatingPosition(retExpr);
      this.expectedType = savedExpected;
      this.contextualClassDecl = savedContextual;

      if (exprType === TypeErrorType.INSTANCE || exprType instanceof TypeNever) {
        return;
      }

      if (returnType instanceof TypeVoid || !this.isAssignable(returnType, exprType)) {
        if (!this.reportClassProviderCrossing(returnType, exprType, retExpr.span)) {
          const expected = TypeChecker.typeName(returnType);
          const actual = TypeChecker.typeName(exprType);
          const facts = new DiagnosticFacts('return.incompatible', 'return', expected, actual,
            TypeChecker.assignmentGuidance(returnType, exprType))
            .withMismatch(TypeChecker.mismatchFact(returnType, exprType));
          const diagnosticIndex = this.diagnostics.length;
          this.diagnostics.push(this.addReturnAnnotation(CompilerDiagnostic.error(DiagnosticCode.E5003,
            'Return type mismatch: expected ' + expected + ', got ' + actual, retExpr.span.range())
            .withFacts(facts)));
          this.attachReadEvidence(diagnosticIndex, retExpr);
        }
      }
    } else {
      if (this.currentReturnType !== null && !(this.currentReturnType instanceof TypeVoid)) {
        const expected = TypeChecker.typeName(this.currentReturnType);
        const facts = new DiagnosticFacts('return.missing-value', 'return', expected, 'undefined',
          ['Provide the intended result; no placeholder value is inferred.']);
        this.diagnostics.push(this.addReturnAnnotation(CompilerDiagnostic.error(DiagnosticCode.E5003,
          'Return type mismatch: expected ' + expected + ', got undefined', rs.span.range())
          .withFacts(facts)));
      }
    }
  }

  // =======================================================================
  // If statement
  // =======================================================================

  private conditionError(construct: string, actualType: DealType, span: Span): void {
    const actual = TypeChecker.typeName(actualType);
    const facts = new DiagnosticFacts('condition.boolean-required', 'condition', 'boolean', actual, [
      'Write the intended boolean test explicitly (for example a numeric/string comparison or separate null/undefined guards); '
        + 'unknown values require narrowing or checked extraction.'
    ]).withLanguageDifference(new LanguageDifference('TYPESCRIPT', 'DIFFERENT_SEMANTICS', 'boolean-condition'));
    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3007,
      construct + ' condition must be boolean, got ' + actual + '; DEAL has no implicit truthiness',
      span.range()).withFacts(facts));
  }

  private checkIfStatement(is: IfStatement): void {
    const savedExpected = this.expectedType;
    this.expectedType = TypeBoolean.INSTANCE;
    const condType = this.checkContextualReadPosition(is.condition);
    this.expectedType = savedExpected;

    if (condType !== TypeErrorType.INSTANCE && !(condType instanceof TypeBoolean)) {
      this.conditionError('If', condType, is.condition.span);
    }

    const entryReaches = this.flowReachable;
    let thenNarrowing = this.narrowing.branch();
    let elseNarrowing = this.narrowing.branch();
    this.narrowing = thenNarrowing;
    this.narrowCondition(is.condition, true);
    this.walkStatement(is.thenBlock);
    thenNarrowing = this.narrowing;

    this.flowReachable = entryReaches;
    this.narrowing = elseNarrowing;
    this.narrowCondition(is.condition, false);
    const branch = is.elseBranch;
    if (branch !== null) {
      if (branch instanceof ElseIfBranch) {
        this.checkIfStatement(branch.value);
      } else {
        this.walkStatement((branch as ElseBlockBranch).value);
      }
    }
    elseNarrowing = this.narrowing;

    const thenStops = ReturnAnalysis.cannotCompleteNormally(is.thenBlock, (expression: ExpressionNode): boolean => this.neverExpression(expression));
    let elseStops = false;
    if (branch !== null) {
      elseStops = branch instanceof ElseIfBranch
        ? ReturnAnalysis.cannotCompleteNormally(branch.value, (expression: ExpressionNode): boolean => this.neverExpression(expression))
        : ReturnAnalysis.cannotCompleteNormally((branch as ElseBlockBranch).value, (expression: ExpressionNode): boolean => this.neverExpression(expression));
    }
    if (thenStops && !elseStops) {
      this.narrowing = elseNarrowing;
    } else if (elseStops && !thenStops) {
      this.narrowing = thenNarrowing;
    } else {
      thenNarrowing.merge(elseNarrowing);
      this.narrowing = thenNarrowing;
    }
    this.flowReachable = entryReaches && !(thenStops && elseStops);
  }

  private narrowCondition(condition: ExpressionNode, matching: boolean): void {
    const flow = this.conditionFlows.get(condition);
    if (flow !== undefined) {
      this.narrowing = (matching ? flow.whenTrue : flow.whenFalse).branch();
      return;
    }
    this.refineCondition(condition, matching);
  }

  private refineCondition(condition: ExpressionNode, matching: boolean): void {
    if (condition instanceof IdentifierExpr) {
      this.narrowing.applyAlias(this.resolveVisibleBinding(condition.name), matching);
    }
    this.narrowing.onCondition(condition, matching,
      (expression: ExpressionNode): FlowSubject | null => this.guardSubject(expression),
      (expression: ExpressionNode): DealType | null => this.guardDeclaredType(expression));
    let cond = condition;
    let match = matching;
    while (cond instanceof UnaryExpr && cond.op === UnaryOp.NOT) {
      cond = cond.expr;
      match = !match;
    }
    if (match && cond instanceof InstanceofExpr) {
      const target = this.instanceofTargets.get(cond);
      if (target !== undefined) this.narrowing.narrow(this.guardSubject(cond.value), target);
    }
  }

  private static nullishGuardKind(expression: ExpressionNode): string | null {
    if (expression instanceof LiteralExpr && expression.value instanceof NullLiteral) return 'null';
    return expression instanceof IdentifierExpr && expression.name === 'undefined' ? 'undefined' : null;
  }

  private propertySubject(expression: ExpressionNode): FlowSubject | null {
    const receiver = expression instanceof MemberAccessExpr ? expression.obj
      : expression instanceof IndexExpr ? expression.array : null;
    if (!(receiver instanceof IdentifierExpr)) return null;
    const binding = this.resolveVisibleBinding(receiver.name);
    if (!(binding instanceof VariableSymbol)) return null;
    const receiverType = this.typeMap.get(receiver);
    if (expression instanceof MemberAccessExpr) {
      if (receiverType instanceof TypeClass) {
        const declaration = this.exactReceiverClassSymbol(receiver, receiverType)
          ?? this.resolveClassSymbol(receiverType);
        const field = declaration === null ? null : findField(declaration.fields, expression.field);
        return field === null ? null : new FlowSubject(binding, field);
      }
      return receiverType instanceof TypeTable ? new FlowSubject(binding, expression.field) : null;
    }
    if (!(receiverType instanceof TypeTable || receiverType instanceof TypeArray)
        || !(expression instanceof IndexExpr)) return null;
    const key = expression.index;
    const identity = key instanceof IdentifierExpr ? this.resolveVisibleBinding(key.name)
      : key instanceof LiteralExpr && key.value instanceof StringLiteral ? key.value.value
        : key instanceof LiteralExpr && key.value instanceof NumberLiteral ? key.value.value : null;
    if (identity instanceof Symbol && !(identity instanceof VariableSymbol)) return null;
    return identity === null ? null : new FlowSubject(binding, identity);
  }

  private refinePropertyRead(expression: ExpressionNode, storageType: DealType): DealType {
    this.declaredReadTypes.set(expression, storageType);
    this.declaredPropertyTypes.set(expression, storageType);
    this.propertyReadEpochs.set(expression, this.narrowing.propertyEpoch());
    const subject = this.propertySubject(expression);
    if (!this.assignmentTargetMode) this.recordLostRefinement(expression, subject, storageType);
    const refined = this.assignmentTargetMode || subject === null ? null : this.narrowing.getNarrowedType(subject);
    if (refined !== null && !Types.equals(refined, storageType)) {
      this.narrowedReads.add(expression);
      return refined;
    }
    return storageType;
  }

  private recordLostRefinement(expression: ExpressionNode, subject: FlowSubject | null, declared: DealType): void {
    const lost = subject === null ? undefined : this.narrowing.lostRefinement(subject);
    if (lost === undefined || Types.equals(lost.previous, declared)) this.lostRefinementReads.delete(expression);
    else this.lostRefinementReads.set(expression, lost);
  }

  private guardSubject(expression: ExpressionNode): FlowSubject | null {
    if (expression instanceof IdentifierExpr) return new FlowSubject(this.resolveVisibleBinding(expression.name), null);
    return this.propertyReadEpochs.get(expression) === this.narrowing.propertyEpoch()
      ? this.propertySubject(expression) : null;
  }

  private guardDeclaredType(expression: ExpressionNode): DealType | null {
    return expression instanceof IdentifierExpr ? this.declaredTypeOf(expression.name)
      : this.declaredPropertyTypes.get(expression) ?? null;
  }

  private invalidatePropertyNarrowing(span: Span, operation: string): void {
    const range = span.range();
    this.narrowing.invalidatePropertiesAt(range, operation);
    if (this.flowReachable) {
      for (const entry of this.tryEntryFacts) entry.invalidatePropertiesAt(range, operation);
      for (const saved of this.loopSavedNarrowing) saved.invalidatePropertiesAt(range, operation);
    }
  }

  // =======================================================================
  // While statement
  // =======================================================================

  private checkForStatement(loop: ForStatement): void {
    this.pushPendingScopeStmts(loop.initializer === null ? [] : [loop.initializer], this.currentScope);
    if (loop.initializer !== null) { this.walkStatement(loop.initializer); }
    const saved = this.narrowing;
    this.loopSavedNarrowing.push(saved);
    this.narrowing = this.loopEntryFlow(loop.condition, loop.body);
    if (loop.update !== null) { this.scanLoopExpression(loop.update, this.narrowing); }
    this.loopAssignments.push([]);
    const condition = loop.condition === null
      ? new LiteralExpr(loop.span, new BooleanLiteral(true)) : loop.condition;
    const savedExpected = this.expectedType;
    this.expectedType = null;
    const type = this.checkExpression(condition);
    this.expectedType = savedExpected;
    if (type !== TypeErrorType.INSTANCE && !(type instanceof TypeBoolean)) {
      this.conditionError('For', type, condition.span);
    }
    const loopEntry = this.narrowing;
    this.narrowing = loopEntry.branch();
    this.narrowCondition(condition, false);
    const falseExit = this.narrowing.branch();
    this.narrowing = loopEntry.branch();
    this.narrowCondition(condition, true);
    const entryReaches = this.flowReachable;
    const exits = new LoopFlow();
    this.loopFlows.push(exits);
    this.loopDepth++;
    this.walkStatement(loop.body);
    const updates = exits.continues.slice();
    if (this.flowReachable) { updates.push(this.narrowing); }
    this.narrowing = this.mergeExits(updates, saved);
    this.flowReachable = entryReaches && updates.length > 0;
    if (loop.update !== null) { this.checkExpression(loop.update); }
    this.loopFlows.pop();
    this.loopDepth--;
    const assigned = this.loopAssignments.pop();
    this.loopSavedNarrowing.pop();
    this.closeLoopAssignments(assigned === undefined ? [] : assigned, saved);
    const reaching = exits.breaks.slice();
    if (!(condition instanceof LiteralExpr && condition.value instanceof BooleanLiteral && condition.value.value)) {
      reaching.push(falseExit);
    }
    this.narrowing = this.mergeExits(reaching, saved);
    this.flowReachable = entryReaches && !ReturnAnalysis.cannotCompleteNormally(loop, (expression: ExpressionNode): boolean => this.neverExpression(expression));
    this.pendingScopes.pop();
  }

  private checkWhileStatement(ws: WhileStatement): void {
    const savedNarrowing = this.narrowing;
    this.loopSavedNarrowing.push(savedNarrowing);
    this.narrowing = this.loopEntryFlow(ws.condition, ws.body);
    this.loopAssignments.push([]);

    const savedExpected = this.expectedType;
    this.expectedType = null;
    const condType = this.checkExpression(ws.condition);
    this.expectedType = savedExpected;

    if (condType !== TypeErrorType.INSTANCE && !(condType instanceof TypeBoolean)) {
      this.conditionError('While', condType, ws.condition.span);
    }

    const loopEntry = this.narrowing;
    const falseState = loopEntry.branch();
    this.narrowing = falseState;
    this.narrowCondition(ws.condition, false);
    const falseExit = this.narrowing.branch();
    const trueState = loopEntry.branch();
    this.narrowing = trueState;
    this.narrowCondition(ws.condition, true);
    const entryReaches = this.flowReachable;
    const exits = new LoopFlow();
    this.loopFlows.push(exits);
    this.loopDepth++;
    this.walkStatement(ws.body);
    this.loopFlows.pop();
    this.loopDepth--;
    const assigned = this.loopAssignments.pop();
    this.loopSavedNarrowing.pop();
    const assignedList: Symbol[] = assigned === undefined ? [] : assigned;
    this.closeLoopAssignments(assignedList, savedNarrowing);
    const reaching: NullNarrowing[] = exits.breaks.slice();
    if (!(ws.condition instanceof LiteralExpr
        && (ws.condition as LiteralExpr).value instanceof BooleanLiteral
        && ((ws.condition as LiteralExpr).value as BooleanLiteral).value)) {
      reaching.push(falseExit);
    }
    this.narrowing = this.mergeExits(reaching, savedNarrowing);
    this.flowReachable = entryReaches && !ReturnAnalysis.cannotCompleteNormally(ws, (expression: ExpressionNode): boolean => this.neverExpression(expression));
  }

  private closeLoopAssignments(assigned: Symbol[], saved: NullNarrowing): void {
    if (this.loopAssignments.length > 0) {
      bindingAddAll(this.loopAssignments[this.loopAssignments.length - 1], assigned);
    }
    for (let i = 0; i < assigned.length; i++) {
      const binding = assigned[i];
      if (this.resolveVisibleBinding(binding.name()) === binding) {
        saved.invalidate(binding);
      }
    }
  }

  private mergeExits(exits: NullNarrowing[], fallback: NullNarrowing): NullNarrowing {
    if (exits.length === 0) {
      return fallback.emptyBranch();
    }
    const result = exits[0].branch();
    for (let i = 1; i < exits.length; i++) {
      result.merge(exits[i]);
    }
    return result;
  }

  private loopEntryFlow(condition: ExpressionNode | null, body: Block): NullNarrowing {
    const entry = this.narrowing.branch();
    entry.invalidateProperties();
    if (condition !== null) {
      this.scanLoopExpression(condition, entry);
    }
    this.scanLoopStatement(body, entry);
    return entry;
  }

  private scanLoopStatement(statement: StatementNode, entry: NullNarrowing): void {
    if (statement instanceof FunctionDeclaration) {
      if (this.pendingScopes.length > 0
          && this.pendingScopes[this.pendingScopes.length - 1].scope === this.currentScope) {
        this.pendingScopes[this.pendingScopes.length - 1].remaining.delete(
          (statement as FunctionDeclaration).name);
      }
      return;
    }
    const savedScope = this.currentScope;
    const scope = this.scopeMap.get(statement);
    if (scope !== undefined) {
      this.currentScope = scope;
      this.nameResolver.setCurrentScope(scope);
    }
    const block = statement instanceof Block;
    if (block) {
      this.pushPendingScope(statement as Block, scope);
    }
    if (statement instanceof Block) {
      const statements = (statement as Block).statements;
      for (let i = 0; i < statements.length; i++) {
        this.scanLoopStatement(statements[i], entry);
      }
    } else if (statement instanceof VariableDeclaration) {
      const vd = statement as VariableDeclaration;
      this.scanLoopExpression(vd.initializer, entry);
      if (this.pendingScopes.length > 0
          && this.pendingScopes[this.pendingScopes.length - 1].scope === this.currentScope) {
        this.pendingScopes[this.pendingScopes.length - 1].remaining.delete(vd.name);
      }
    } else if (statement instanceof ExpressionStatement) {
      this.scanLoopExpression((statement as ExpressionStatement).expr, entry);
    } else if (statement instanceof ReturnStatement) {
      const expr = (statement as ReturnStatement).expr;
      if (expr !== null) {
        this.scanLoopExpression(expr, entry);
      }
    } else if (statement instanceof ThrowStatement) {
      this.scanLoopExpression((statement as ThrowStatement).expr, entry);
    } else if (statement instanceof DeleteStatement) {
      this.scanLoopExpression((statement as DeleteStatement).target, entry);
    } else if (statement instanceof IfStatement) {
      const is = statement as IfStatement;
      this.scanLoopExpression(is.condition, entry);
      this.scanLoopStatement(is.thenBlock, entry);
      const branch = is.elseBranch;
      if (branch instanceof ElseIfBranch) {
        this.scanLoopStatement(branch.value, entry);
      } else if (branch instanceof ElseBlockBranch) {
        this.scanLoopStatement(branch.value, entry);
      }
    } else if (statement instanceof WhileStatement) {
      const loop = statement as WhileStatement;
      this.scanLoopExpression(loop.condition, entry);
      this.scanLoopStatement(loop.body, entry);
    } else if (statement instanceof ForStatement) {
      const loop = statement as ForStatement;
      if (loop.initializer !== null) { this.scanLoopStatement(loop.initializer, entry); }
      if (loop.condition !== null) { this.scanLoopExpression(loop.condition, entry); }
      if (loop.update !== null) { this.scanLoopExpression(loop.update, entry); }
      this.scanLoopStatement(loop.body, entry);
    } else if (statement instanceof ForOfStatement) {
      const loop = statement as ForOfStatement;
      this.scanLoopExpression(loop.iterable, entry);
      this.scanLoopStatement(loop.body, entry);
    } else if (statement instanceof TryStatement) {
      const tried = statement as TryStatement;
      this.scanLoopStatement(tried.tryBlock, entry);
      this.scanLoopStatement(tried.catchBlock, entry);
    } else if (statement instanceof ExportDeclaration) {
      this.scanLoopStatement((statement as ExportDeclaration).declaration, entry);
    }
    if (block) {
      this.pendingScopes.pop();
    }
    this.currentScope = savedScope;
    this.nameResolver.setCurrentScope(savedScope);
  }

  private scanLoopExpression(expression: ExpressionNode | null, entry: NullNarrowing): void {
    if (expression === null) { return; }
    if (expression instanceof AssignmentExpr) {
      const assignment = expression as AssignmentExpr;
      if (assignment.target instanceof IdentifierExpr) {
        entry.invalidate(this.resolveVisibleBinding((assignment.target as IdentifierExpr).name));
      }
      this.scanLoopExpression(assignment.target, entry);
      this.scanLoopExpression(assignment.value, entry);
    } else if (expression instanceof AwaitExpression) {
      entry.invalidateAll();
      this.scanLoopExpression((expression as AwaitExpression).callee, entry);
    } else if (expression instanceof BinaryExpr) {
      const binary = expression as BinaryExpr;
      this.scanLoopExpression(binary.left, entry);
      this.scanLoopExpression(binary.right, entry);
    } else if (expression instanceof ConditionalExpr) {
      const conditional = expression as ConditionalExpr;
      this.scanLoopExpression(conditional.condition, entry);
      this.scanLoopExpression(conditional.consequent, entry);
      this.scanLoopExpression(conditional.alternate, entry);
    } else if (expression instanceof UnaryExpr) {
      this.scanLoopExpression((expression as UnaryExpr).expr, entry);
    } else if (expression instanceof AssertionExpr) {
      this.scanLoopExpression((expression as AssertionExpr).value, entry);
    } else if (expression instanceof InstanceofExpr) {
      this.scanLoopExpression((expression as InstanceofExpr).value, entry);
    } else if (expression instanceof CallExpr) {
      const call = expression as CallExpr;
      this.scanLoopExpression(call.callee, entry);
      for (let i = 0; i < call.args.length; i++) {
        this.scanLoopExpression(call.args[i], entry);
      }
    } else if (expression instanceof OptionalGuardExpr) {
      this.scanLoopExpression(expression.value, entry);
    } else if (expression instanceof OptionalChainExpr) {
      this.scanLoopExpression(expression.expression, entry);
    } else if (expression instanceof MemberAccessExpr) {
      this.scanLoopExpression((expression as MemberAccessExpr).obj, entry);
    } else if (expression instanceof IndexExpr) {
      const index = expression as IndexExpr;
      this.scanLoopExpression(index.array, entry);
      this.scanLoopExpression(index.index, entry);
    } else if (expression instanceof HasExpr) {
      const has = expression as HasExpr;
      this.scanLoopExpression(has.obj, entry);
      this.scanLoopExpression(has.key, entry);
    } else if (expression instanceof ArrayLiteralExpr) {
      const array = expression as ArrayLiteralExpr;
      for (let i = 0; i < array.elements.length; i++) {
        this.scanLoopExpression(array.elements[i], entry);
      }
    } else if (expression instanceof ObjectLiteralExpr) {
      const object = expression as ObjectLiteralExpr;
      for (let i = 0; i < object.properties.length; i++) {
        const property = object.properties[i];
        if (property.key !== null) {
          this.scanLoopExpression(property.key as ExpressionNode, entry);
        }
        this.scanLoopExpression(property.value, entry);
      }
    } else if (expression instanceof TemplateLiteralExpr) {
      const template = expression as TemplateLiteralExpr;
      for (let i = 0; i < template.parts.length; i++) {
        this.scanLoopExpression(template.parts[i], entry);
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
        parent.defineReplace(fos.varName, new VariableSymbol(fos.varName, varType, false, null, null,
          fos.isConst, fos.span.range()));
        this.nameResolver.selectDeclaration(fos, parent.resolveLocal(fos.varName));
      }
    }

    if (iterableType instanceof TypeArray) {
      if (!Types.equals(iterableType.element, varType)) {
        this.error(DiagnosticCode.E3015,
          'For-of loop variable type ' + TypeChecker.typeName(varType)
          + ' does not match array element type ' + TypeChecker.typeName(iterableType.element),
          fos.span);
      }
    } else if (iterableType instanceof TypeString) {
      if (!(varType instanceof TypeString)) {
        this.error(DiagnosticCode.E3015,
          'For-of over string requires loop variable type string, got '
          + TypeChecker.typeName(varType), fos.span);
      }
    } else {
      const actual = TypeChecker.typeName(iterableType);
      const facts = new DiagnosticFacts('iteration.receiver', 'for-of', 'array or string', actual,
        ['Iterate a checked array/string; for class/Record keys use Object.keys(value). DEAL has no general iterable protocol.'])
        .withLanguageDifference(new LanguageDifference('TYPESCRIPT', 'DIFFERENT_SEMANTICS', 'for-of-iterables'));
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3015,
        'For-of iterable must be an array or string, got ' + actual, fos.iterable.span.range()).withFacts(facts));
    }

    const savedNarrowing = this.narrowing;
    this.loopSavedNarrowing.push(savedNarrowing);
    this.narrowing = this.loopEntryFlow(null, fos.body);
    const entryReaches = this.flowReachable;
    const zeroIterations = savedNarrowing.branch();
    const exits = new LoopFlow();
    this.loopFlows.push(exits);
    this.loopDepth++;
    this.loopAssignments.push([]);
    this.walkStatement(fos.body);
    if (this.flowReachable) exits.continues.push(this.loopTransferSnapshot());
    this.loopFlows.pop();
    this.loopDepth--;
    const assigned = this.loopAssignments.pop();
    this.loopSavedNarrowing.pop();
    const assignedList: Symbol[] = assigned === undefined ? [] : assigned;
    this.closeLoopAssignments(assignedList, savedNarrowing);
    const reaching: NullNarrowing[] = [zeroIterations];
    for (let i = 0; i < exits.continues.length; i++) {
      reaching.push(exits.continues[i]);
    }
    for (let i = 0; i < exits.breaks.length; i++) {
      reaching.push(exits.breaks[i]);
    }
    this.narrowing = this.mergeExits(reaching, savedNarrowing);
    this.flowReachable = entryReaches;
  }

  // =======================================================================
  // Break / Continue / Try / Throw / Delete
  // =======================================================================

  private loopTransferSnapshot(): NullNarrowing {
    return this.narrowing.branch();
  }

  private checkBreak(bs: BreakStatement): void {
    if (this.flowReachable && this.loopFlows.length > 0) {
      this.loopFlows[this.loopFlows.length - 1].breaks.push(this.loopTransferSnapshot());
    }
    if (this.loopDepth === 0) {
      this.error(DiagnosticCode.E2000, "'break' must be inside a loop", bs.span);
    }
  }

  private checkContinue(cs: ContinueStatement): void {
    if (this.flowReachable && this.loopFlows.length > 0) {
      this.loopFlows[this.loopFlows.length - 1].continues.push(this.loopTransferSnapshot());
    }
    if (this.loopDepth === 0) {
      this.error(DiagnosticCode.E2000, "'continue' must be inside a loop", cs.span);
    }
  }

  private checkTryStatement(ts: TryStatement): void {
    const catchScope = this.scopeMap.get(ts);
    const catchParent = catchScope === undefined ? null : catchScope.parent();
    const afterCatchScope = catchParent !== null ? catchParent : this.currentScope;

    const entryReaches = this.flowReachable;
    const assigned: Symbol[] = [];
    const tryEntry = this.narrowing.branch();
    this.tryAssignments.push(assigned);
    this.tryEntryFacts.push(tryEntry);
    this.tryEntryScopes.push(this.currentScope);
    this.walkStatement(ts.tryBlock);
    this.tryEntryFacts.pop();
    this.tryEntryScopes.pop();
    this.tryAssignments.pop();

    const normalExit = this.narrowing;
    this.narrowing = tryEntry;
    this.flowReachable = entryReaches;
    for (const binding of assigned) {
      if (this.resolveVisibleBindingInScope(afterCatchScope, binding.name()) === binding) {
        this.narrowing.discardRefinement(binding);
      }
    }
    this.walkStatement(ts.catchBlock);

    const tryStops = ReturnAnalysis.cannotCompleteNormally(ts.tryBlock, (expression: ExpressionNode): boolean => this.neverExpression(expression));
    const catchStops = ReturnAnalysis.cannotCompleteNormally(ts.catchBlock, (expression: ExpressionNode): boolean => this.neverExpression(expression));
    if (!tryStops) {
      if (!catchStops) {
        normalExit.merge(this.narrowing);
      }
      this.narrowing = normalExit;
    }
    if (this.tryAssignments.length > 0) {
      bindingAddAll(this.tryAssignments[this.tryAssignments.length - 1], assigned);
    }
    this.flowReachable = entryReaches && !(tryStops && catchStops);
  }

  private checkThrowStatement(ts: ThrowStatement): void {
    const savedExpected = this.expectedType;
    const errorType = Types.classType('Error', NameResolver.intrinsicErrorIdentity(), null);
    this.expectedType = errorType;
    const exprType = this.checkExpression(ts.expr);
    this.expectedType = savedExpected;

    if (exprType !== TypeErrorType.INSTANCE && !this.isAssignable(errorType, exprType)) {
      this.error(DiagnosticCode.E3001,
        'throw expression must have type Error, got ' + TypeChecker.typeName(exprType),
        ts.expr.span);
    }
  }

  private mutationError(code: DiagnosticCode, message: string, span: Span, reason: string,
                        operation: string, expected: string, actual: string,
                        declaration: DiagnosticRange | null): void {
    const facts = new DiagnosticFacts(reason, operation, expected, actual,
      [reason.startsWith('mutation.readonly')
        ? 'Mutate only through an intentionally writable contract or create a mutable copy; readonly is shallow and compile-time-only, not freezing or runtime write protection.'
        : 'Choose storage and mutation consistent with the declared contract; no declaration rewrite is inferred.']);
    let diagnostic = CompilerDiagnostic.error(code, message, span.range()).withFacts(facts);
    if (declaration !== null) {
      diagnostic = diagnostic.withNote('Restriction declared here', declaration);
    }
    this.diagnostics.push(diagnostic);
  }

  private checkDeleteStatement(ds: DeleteStatement): void {
    const savedMode = this.assignmentTargetMode;
    this.assignmentTargetMode = true;
    const targetType = this.checkExpression(ds.target);
    const target = ds.target instanceof OptionalChainExpr ? ds.target.expression : ds.target;
    this.invalidatePropertyNarrowing(ds.span, 'delete');
    if (target instanceof IndexExpr && this.typeOf(target.array) instanceof TypeArray) {
      this.mutationError(DiagnosticCode.E3017, 'Array elements cannot be deleted', ds.span,
        'mutation.array-delete', 'delete', 'array elements retained', 'array element deletion', null);
    }
    this.assignmentTargetMode = savedMode;

    if (targetType instanceof TypeErrorType) {
      return;
    }

    const receiver = target instanceof MemberAccessExpr ? target.obj
      : target instanceof IndexExpr ? target.array : null;
    const receiverBinding = receiver instanceof IdentifierExpr ? this.resolveVisibleBinding(receiver.name) : null;
    if (receiverBinding instanceof ModuleSymbol) {
      this.mutationError(DiagnosticCode.E3017, 'Imported exports are read-only', ds.target.span,
        'mutation.import-readonly', 'delete', 'locally mutable storage', 'imported export',
        receiverBinding.importSpan.range());
      return;
    }
    if (target instanceof MemberAccessExpr) {
      const objType = this.typeOf(target.obj);
      if ((objType instanceof TypeArray || objType instanceof TypeString) && target.field === 'length') {
        this.mutationError(DiagnosticCode.E3017, 'Length is read-only', ds.target.span,
          'mutation.length-readonly', 'delete', 'read-only length', TypeChecker.typeName(objType), null);
        return;
      }
      if (objType instanceof TypeClass) {
        let sym = this.exactReceiverClassSymbol(target.obj, objType);
        if (sym === null) {
          sym = this.resolveClassSymbol(objType);
        }
        if (sym !== null) {
          const field = findField(sym.fields, target.field);
          if (field !== null && field.readonly) {
            this.mutationError(DiagnosticCode.E3017, 'Readonly fields cannot be deleted', ds.span,
              'mutation.readonly-field-delete', 'delete', 'readonly field', target.field, field.span.range());
            return;
          }
          if (field !== null && !field.optional) {
            this.mutationError(DiagnosticCode.E4004,
              "Cannot delete required field '" + target.field + "'", ds.span,
              'mutation.required-field-delete', 'delete', 'required field presence', target.field,
              field.span.range());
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
      this.conditionFlows.delete(expr);
      const t = this.computeExpressionType(expr);
      if (expr instanceof CallExpr || expr instanceof HasExpr) {
        this.invalidatePropertyNarrowing(expr.span, 'call');
      }
      if (t instanceof TypeBoolean && !this.conditionFlows.has(expr)) {
        const after = this.narrowing;
        this.narrowing = after.branch();
        this.refineCondition(expr, true);
        const whenTrue = this.narrowing;
        this.narrowing = after.branch();
        this.refineCondition(expr, false);
        this.conditionFlows.set(expr, new ConditionFlow(whenTrue, this.narrowing));
        this.narrowing = after;
        if (expr instanceof UnaryExpr && expr.op === UnaryOp.NOT) {
          const operand = this.conditionFlows.get(expr.expr);
          if (operand !== undefined) {
            this.conditionFlows.set(expr, new ConditionFlow(operand.whenFalse, operand.whenTrue));
          }
        }
      }
      if (t instanceof TypeBoolean && !this.conditionFlows.has(expr)) {
        const after = this.narrowing;
        this.narrowing = after.branch();
        this.refineCondition(expr, true);
        const whenTrue = this.narrowing;
        this.narrowing = after.branch();
        this.refineCondition(expr, false);
        this.conditionFlows.set(expr, new ConditionFlow(whenTrue, this.narrowing));
        this.narrowing = after;
        if (expr instanceof UnaryExpr && expr.op === UnaryOp.NOT) {
          const operand = this.conditionFlows.get(expr.expr);
          if (operand !== undefined) {
            this.conditionFlows.set(expr, new ConditionFlow(operand.whenFalse, operand.whenTrue));
          }
        }
      }
      if (t instanceof TypeNever && expr !== this.terminatingPosition && expr !== this.directAwaitCallee
          && expr !== this.optionalTerminal) {
        this.error(DiagnosticCode.E3001, 'Never expressions are allowed only as statements or return bodies', expr.span);
      }
      this.typeMap.set(expr, t);
      this.recordInferredClassDecl(expr, t);
      return t;
    } finally {
      this.contextualReadPosition = savedDirect;
    }
  }

  private neverExpression(expr: ExpressionNode): boolean {
    return this.typeMap.get(expr) instanceof TypeNever;
  }

  private checkTerminatingPosition(expr: ExpressionNode): DealType {
    const saved = this.terminatingPosition;
    this.terminatingPosition = expr;
    try {
      return this.checkContextualReadPosition(expr);
    } finally {
      this.terminatingPosition = saved;
    }
  }

  private checkContextualReadPosition(expr: ExpressionNode): DealType {
    const savedPending = this.pendingContextualReadPosition;
    this.pendingContextualReadPosition = true;
    try {
      return this.checkExpression(expr);
    } finally {
      this.pendingContextualReadPosition = savedPending;
    }
  }

  private checkWithoutContext(expr: ExpressionNode): DealType {
    const savedExpected = this.expectedType;
    const savedClass = this.contextualClassDecl;
    this.expectedType = null;
    this.contextualClassDecl = null;
    try {
      return this.checkExpression(expr);
    } finally {
      this.expectedType = savedExpected;
      this.contextualClassDecl = savedClass;
    }
  }

  private checkAddressOperand(expr: ExpressionNode): DealType {
    const savedMode = this.assignmentTargetMode;
    this.assignmentTargetMode = false;
    try {
      return this.checkWithoutContext(expr);
    } finally {
      this.assignmentTargetMode = savedMode;
    }
  }

  private typeOf(expr: ExpressionNode): DealType {
    let t = this.typeMap.get(expr);
    if (t === undefined) {
      t = this.checkExpression(expr);
    }
    return t;
  }

  private checkOptionalGuard(guard: OptionalGuardExpr): DealType {
    const type = this.checkAddressOperand(guard.value);
    const base = type instanceof TypeNullable ? type.inner : type;
    this.recordExactClassDecl(guard, base, this.exactClassDecls.get(guard.value) ?? null);
    if (base instanceof TypeVoid) {
      this.voidDataError(DiagnosticCode.E3007, 'Void results are not data', guard.span,
        guard.value, 'optional.receiver');
      return TypeErrorType.INSTANCE;
    }
    return base;
  }

  private checkOptionalChain(chain: OptionalChainExpr): DealType {
    const skipped = this.narrowing.branch();
    const saved = this.optionalTerminal;
    this.optionalTerminal = chain.expression;
    let type: DealType;
    try {
      type = this.checkExpression(chain.expression);
    } finally {
      this.optionalTerminal = saved;
    }
    skipped.merge(this.narrowing);
    this.narrowing = skipped;
    this.recordExactClassDecl(chain, type, this.exactClassDecls.get(chain.expression) ?? null);
    if (type instanceof TypeNever) return TypeUndefined.INSTANCE;
    if (type instanceof TypeVoid || type instanceof TypeErrorType) return type;
    return Types.optionalRead(type);
  }

  private computeExpressionType(expr: ExpressionNode): DealType {
    if (expr instanceof OptionalGuardExpr) return this.checkOptionalGuard(expr);
    if (expr instanceof OptionalChainExpr) return this.checkOptionalChain(expr);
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
    if (expr instanceof ConditionalExpr) {
      return this.checkConditional(expr);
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
      const savedExpected = this.expectedType;
      this.expectedType = null;
      try {
        for (let i = 0; i < expr.parts.length; i++) {
          const part = expr.parts[i];
          const partType = this.checkExpression(part);
          if (i % 2 === 1 && partType !== TypeErrorType.INSTANCE
              && !(partType instanceof TypeString) && !(partType instanceof TypeNumber)) {
            const actual = TypeChecker.typeName(partType);
            const facts = new DiagnosticFacts('template.interpolation-type', 'template.interpolate',
              'string or number', actual, [
                'Choose the intended text explicitly: guard null/undefined, narrow unknown, or format a boolean/object in ordinary code. '
                  + 'String(value) accepts number only; templates do not perform general JavaScript string coercion.'
              ]).withLanguageDifference(new LanguageDifference('TYPESCRIPT',
                'DIFFERENT_SEMANTICS', 'template-interpolation'));
            this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3016,
              'Template literal interpolation must have type string or number, got ' + actual,
              part.span.range()).withFacts(facts));
          }
        }
      } finally {
        this.expectedType = savedExpected;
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
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3012,
        "'await' is only allowed inside an async function", awaitExpr.span.range())
        .withFacts(new DiagnosticFacts('await.outside-async', 'await',
          'async function body', 'synchronous function body',
          ['Choose whether the enclosing API should be asynchronous; changing its result contract affects callers.'])));
    }

    const savedDirectAwaitCallee = this.directAwaitCallee;
    if (awaitExpr.callee instanceof CallExpr) {
      this.directAwaitCallee = awaitExpr.callee as CallExpr;
    }

    const resultType = this.checkExpression(awaitExpr.callee);
    this.directAwaitCallee = savedDirectAwaitCallee;

    if (!(awaitExpr.callee instanceof CallExpr)) {
      this.invalidateAllNarrowing(awaitExpr.span.range());
      return TypeErrorType.INSTANCE;
    }

    const call = awaitExpr.callee as CallExpr;
    const calleeFuncType = this.typeOf(call.callee);

    if (calleeFuncType instanceof TypeFunc && calleeFuncType.isAsync) {
      this.invalidateAllNarrowing(awaitExpr.span.range());
      return resultType;
    }

    if (calleeFuncType !== TypeErrorType.INSTANCE) {
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3013,
        "'await' must be applied to an async function call", call.span.range())
        .withFacts(new DiagnosticFacts('await.non-async-call', 'await',
          'direct async function call', TypeChecker.typeName(calleeFuncType), [])));
    }
    this.invalidateAllNarrowing(awaitExpr.span.range());
    return TypeErrorType.INSTANCE;
  }

  private invalidateAllNarrowing(range: DiagnosticRange): void {
    this.narrowing.invalidateAtAwait(range);
    if (this.flowReachable) {
      for (const facts of this.tryEntryFacts) facts.invalidateAtAwait(range);
      for (const saved of this.loopSavedNarrowing) saved.invalidateAtAwait(range);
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

  private assignmentError(name: string, span: Span): void {
    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3001,
      "Binding '" + name + "' is not definitely assigned", span.range()).withFacts(
      new DiagnosticFacts('binding.not-assigned', 'binding.read',
        'successful assignment on every reaching path', 'possibly unassigned binding',
        ['Assign the intended value before this read or capturing closure creation; no default is inferred.'])));
  }

  private checkIdentifier(id: IdentifierExpr): DealType {
    if (id.name === 'undefined') {
      return TypeUndefined.INSTANCE;
    }
    const sym = this.resolveVisibleBinding(id.name);
    if (sym !== null) {
      this.resolvedBindings.set(id, sym);
    }
    if (sym === null) {
      const facts = new DiagnosticFacts('name.unresolved', 'read', 'visible value binding', id.name,
        ['Check the binding\'s spelling, scope and imports.',
          'Listed alternatives are visible, kind/context-compatible bindings, not authorized edits.'])
        .withNames(this.nameAlternatives(id.name, null));
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E2001,
        "Undeclared identifier '" + id.name + "'", id.span.range())
        .withMissingSymbol('VALUE', id.name, id.span.file, [])
        .withFacts(facts));
      return TypeErrorType.INSTANCE;
    }

    if (sym instanceof IntrinsicSymbol
        && (id.name === 'String' || id.name === 'Number')) {
      this.builtinDirectOnlyError(id.span, id.name);
      return TypeErrorType.INSTANCE;
    }

    if (sym instanceof ModuleSymbol || sym instanceof ClassSymbol) {
      const observation = new NameObservation(id.name, this.symbolKind(sym),
        LookupStatus.WRONG_NAMESPACE, this.bindingDeclarationRange(sym));
      const facts = new DiagnosticFacts('name.wrong-namespace', 'read', 'data value binding', id.name,
        ['Use namespace members or class metadata only in their specified contexts; no value construction is inferred.'])
        .withNames(new NameContext([], 0, false, [observation], 1));
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3001,
        'Namespace/class metadata is not a data value', id.span.range()).withFacts(facts));
      return TypeErrorType.INSTANCE;
    }
    const ownerDepth = this.uninitializedBindings.get(sym);
    if (ownerDepth !== undefined) {
      for (let i = ownerDepth; i < this.assignmentCaptures.length; i++) {
        const capture = this.assignmentCaptures[i];
        if (!capture.entry.isAssigned(sym)) {
          this.assignmentError(id.name, capture.creation);
          return TypeErrorType.INSTANCE;
        }
      }
      if (!this.assignmentTargetMode && this.flowReachable && !this.narrowing.isAssigned(sym)) {
        this.assignmentError(id.name, id.span);
        return TypeErrorType.INSTANCE;
      }
    }
    const declaredType = this.getDeclaredType(sym);
    const subject = new FlowSubject(sym, null);
    this.recordLostRefinement(id, subject, declaredType);
    const narrowedType = this.narrowing.getNarrowedType(subject);
    if (narrowedType !== null && !Types.equals(declaredType, narrowedType)) {
      this.narrowedReads.add(id);
    }
    if (sym instanceof VariableSymbol) {
      const decl = this.exactBindingClassSymbol(sym);
      if (narrowedType !== null) {
        this.recordExactClassDecl(id, narrowedType, decl);
      } else {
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

  private mergeFlows(left: NullNarrowing, right: NullNarrowing): NullNarrowing {
    const merged = left.branch();
    merged.merge(right);
    return merged;
  }

  private checkLogical(bin: BinaryExpr): DealType {
    const savedExpected = this.expectedType;
    this.expectedType = null;
    let left: DealType;
    let right: DealType;
    const and = bin.op === BinaryOp.AND;
    try {
      left = this.checkExpression(bin.left);
      const afterLeft = this.narrowing.branch();
      this.narrowCondition(bin.left, !and);
      const skipped = this.narrowing;
      this.narrowing = afterLeft;
      this.narrowCondition(bin.left, and);
      right = this.checkExpression(bin.right);
      const afterRight = this.narrowing.branch();
      this.narrowCondition(bin.right, true);
      const rightTrue = this.narrowing;
      this.narrowing = afterRight;
      this.narrowCondition(bin.right, false);
      const rightFalse = this.narrowing;
      const flow = and ? new ConditionFlow(rightTrue, this.mergeFlows(skipped, rightFalse))
        : new ConditionFlow(this.mergeFlows(skipped, rightTrue), rightFalse);
      this.conditionFlows.set(bin, flow);
      this.narrowing = this.mergeFlows(flow.whenTrue, flow.whenFalse);
    } finally {
      this.expectedType = savedExpected;
    }
    if (left === TypeErrorType.INSTANCE || right === TypeErrorType.INSTANCE) return TypeErrorType.INSTANCE;
    if (!(left instanceof TypeBoolean) || !(right instanceof TypeBoolean)) {
      const badLeft = !(left instanceof TypeBoolean);
      this.binaryOperatorError(DiagnosticCode.E3007, (badLeft ? 'Left' : 'Right') + " operand of '"
        + TypeChecker.opSymbol(bin.op) + "' must be boolean, got " + TypeChecker.typeName(badLeft ? left : right),
        (badLeft ? bin.left : bin.right).span, bin, left, right, 'operator.logical.operands',
        'boolean operands', ['boolean, boolean']);
      return TypeErrorType.INSTANCE;
    }
    return TypeBoolean.INSTANCE;
  }

  private checkBinary(bin: BinaryExpr): DealType {
    if (bin.op === BinaryOp.COALESCE) {
      return this.checkCoalesce(bin);
    }
    if (bin.op === BinaryOp.AND || bin.op === BinaryOp.OR) return this.checkLogical(bin);
    const savedExpected = this.expectedType;
    this.expectedType = null;
    let leftType: DealType;
    let rightType: DealType;
    try {
      leftType = this.checkExpression(bin.left);
      rightType = this.checkExpression(bin.right);
    } finally {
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
      const leftDeclared = this.equalityDeclaredType(bin.left, leftType);
      const rightDeclared = this.equalityDeclaredType(bin.right, rightType);
      const declaredComparison = Types.equals(leftDeclared, rightDeclared)
        || TypeChecker.isNullableOf(leftDeclared, rightDeclared)
        || TypeChecker.isNullableOf(rightDeclared, leftDeclared);
      if ((equalTypes && !(leftType instanceof TypeVoid)) || nullableVsNull
          || (declaredComparison && !(leftDeclared instanceof TypeVoid))) {
        if (!equalTypes && !nullableVsNull && declaredComparison) {
          this.typeMap.set(bin.left, leftDeclared);
          this.typeMap.set(bin.right, rightDeclared);
          this.narrowedReads.delete(bin.left);
          this.narrowedReads.delete(bin.right);
        }
        return TypeBoolean.INSTANCE;
      }
      this.binaryOperatorError(DiagnosticCode.E3006,
        'Cannot compare ' + TypeChecker.typeName(leftType) + ' with ' + TypeChecker.typeName(rightType),
        bin.span, bin, leftType, rightType, 'operator.equality.operands',
        'equal non-void types or an eligible nullish comparison',
        ['equal non-void types', 'eligible nullable or unknown value, null or undefined (either order)']);
      return TypeErrorType.INSTANCE;
    }

    if (op === BinaryOp.AND || op === BinaryOp.OR) {
      const badLeft = !(leftType instanceof TypeBoolean);
      if (badLeft || !(rightType instanceof TypeBoolean)) {
        const badOperand = badLeft ? bin.left : bin.right;
        this.binaryOperatorError(DiagnosticCode.E3007, (badLeft ? 'Left' : 'Right')
          + " operand of '" + TypeChecker.opSymbol(op) + "' must be boolean, got "
          + TypeChecker.typeName(badLeft ? leftType : rightType), badOperand.span, bin,
          leftType, rightType, 'operator.logical.operands', 'boolean operands', ['boolean, boolean']);
        return TypeErrorType.INSTANCE;
      }
      return TypeBoolean.INSTANCE;
    }

    if (op === BinaryOp.LT || op === BinaryOp.LTE || op === BinaryOp.GT || op === BinaryOp.GTE) {
      if (Types.equals(leftType, rightType) && (leftType instanceof TypeNumber || leftType instanceof TypeString)) {
        return TypeBoolean.INSTANCE;
      }
      this.binaryOperatorError(DiagnosticCode.E3007, 'Invalid operand types for comparison: '
        + TypeChecker.typeName(leftType) + ' and ' + TypeChecker.typeName(rightType),
        bin.span, bin, leftType, rightType, 'operator.relational.operands',
        'both number or both string', ['number, number', 'string, string']);
      return TypeErrorType.INSTANCE;
    }

    if (op === BinaryOp.ADD) {
      if (Types.equals(leftType, rightType) && (leftType instanceof TypeNumber || leftType instanceof TypeString)) {
        return leftType;
      }
      const left = TypeChecker.typeName(leftType);
      const right = TypeChecker.typeName(rightType);
      const facts = new DiagnosticFacts('operator.add.operands', 'addition',
        "Both '+' operands must be numeric, or both must be string; DEAL has no implicit coercion",
        'left: ' + left + '; right: ' + right,
        ['Choose operands of the same supported kind; do not use a cast as a conversion.'])
        .withOperator(TypeChecker.binaryOperatorContext(bin, left, right, ['number, number', 'string, string']));
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3010,
        "Invalid operand types for '+': " + left + ' and ' + right, bin.span.range()).withFacts(facts));
      return TypeErrorType.INSTANCE;
    }

    if (leftType instanceof TypeNumber && Types.equals(leftType, rightType)) {
      return leftType;
    }

    this.binaryOperatorError(DiagnosticCode.E3007, "Invalid operand types for '" + TypeChecker.opSymbol(op)
      + "': " + TypeChecker.typeName(leftType) + ' and ' + TypeChecker.typeName(rightType),
      bin.span, bin, leftType, rightType, 'operator.arithmetic.operands', 'number operands', ['number, number']);
    return TypeErrorType.INSTANCE;
  }

  private checkConditional(conditional: ConditionalExpr): DealType {
    const context = this.expectedType;
    const condition = this.checkWithoutContext(conditional.condition);
    if (condition !== TypeErrorType.INSTANCE && !(condition instanceof TypeBoolean)) {
      this.conditionError('Conditional', condition, conditional.condition.span);
    }
    const entry = this.narrowing.branch();
    const declaration = this.contextualClassDecl;
    const reverse = context === null
      && (conditional.consequent instanceof ArrayLiteralExpr
        || conditional.consequent instanceof ObjectLiteralExpr)
      && (!(conditional.alternate instanceof ArrayLiteralExpr
          || conditional.alternate instanceof ObjectLiteralExpr)
        || TypeChecker.literalNeedsContext(conditional.consequent)
          && !TypeChecker.literalNeedsContext(conditional.alternate));
    const first = reverse ? conditional.alternate : conditional.consequent;
    const second = reverse ? conditional.consequent : conditional.alternate;

    this.narrowing = entry.branch();
    this.narrowCondition(conditional.condition, !reverse);
    this.expectedType = context;
    const firstType = this.checkExpression(first);
    const selected = this.narrowing;

    this.narrowing = entry.branch();
    this.narrowCondition(conditional.condition, reverse);
    this.expectedType = context;
    this.contextualClassDecl = declaration;
    if (context === null
        && (second instanceof ArrayLiteralExpr || second instanceof ObjectLiteralExpr)
        && (firstType instanceof TypeArray || firstType instanceof TypeClass
          || firstType instanceof TypeTable)) {
      this.expectedType = firstType;
      this.contextualClassDecl = this.exactClassDecls.get(first) ?? null;
    }
    const secondType = this.checkExpression(second);
    selected.merge(this.narrowing);
    this.narrowing = selected;
    this.expectedType = context;
    this.contextualClassDecl = declaration;
    return reverse
      ? this.conditionalResult(secondType, firstType, context, conditional.span)
      : this.conditionalResult(firstType, secondType, context, conditional.span);
  }

  private static literalNeedsContext(expression: ExpressionNode): boolean {
    if (expression instanceof ObjectLiteralExpr) {
      return true;
    }
    return expression instanceof ArrayLiteralExpr
      && (expression.elements.length === 0
        || expression.elements.some((element: ExpressionNode): boolean =>
          TypeChecker.literalNeedsContext(element)));
  }

  private checkCoalesce(binary: BinaryExpr): DealType {
    const context = this.expectedType;
    const classContext = this.contextualClassDecl;
    let left: DealType;
    let right: DealType;
    this.expectedType = null;
    this.contextualClassDecl = null;
    try {
      left = this.checkExpression(binary.left);
      const skipped = this.narrowing.branch();
      this.expectedType = context;
      this.contextualClassDecl = classContext;
      const base = left instanceof TypeNullable ? left.inner : left;
      if (context === null
          && (binary.right instanceof ArrayLiteralExpr || binary.right instanceof ObjectLiteralExpr)
          && (base instanceof TypeArray || base instanceof TypeClass || base instanceof TypeTable)) {
        this.expectedType = base;
        this.contextualClassDecl = this.exactClassDecls.get(binary.left) ?? null;
      }
      right = this.checkExpression(binary.right);
      skipped.merge(this.narrowing);
      this.narrowing = skipped;
    } finally {
      this.expectedType = context;
      this.contextualClassDecl = classContext;
    }
    if (left === TypeErrorType.INSTANCE || right === TypeErrorType.INSTANCE) {
      return TypeErrorType.INSTANCE;
    }
    if (left instanceof TypeVoid || right instanceof TypeVoid) {
      const rejected = left instanceof TypeVoid ? binary.left : binary.right;
      this.voidDataError(DiagnosticCode.E3007, 'Void results are not data', rejected.span,
        rejected, 'coalesce.operand');
      return TypeErrorType.INSTANCE;
    }
    const base = left instanceof TypeNullable ? left.inner : left;
    if (base instanceof TypeNull || base instanceof TypeUndefined) {
      return right;
    }
    return this.conditionalResult(base, right, context, binary.right.span, true);
  }

  private conditionalResult(consequent: DealType, alternate: DealType,
                            context: DealType | null, span: Span, coalescing: boolean = false): DealType {
    if (consequent === TypeErrorType.INSTANCE || alternate === TypeErrorType.INSTANCE) {
      return TypeErrorType.INSTANCE;
    }
    if (context !== null && this.isAssignable(context, consequent) && this.isAssignable(context, alternate)) {
      const base = context instanceof TypeNullable ? context.inner : context;
      if (base instanceof TypeArray && base.readonly) {
        const leftBase = consequent instanceof TypeNullable ? consequent.inner : consequent;
        const rightBase = alternate instanceof TypeNullable ? alternate.inner : alternate;
        let result: DealType | null = leftBase instanceof TypeArray || rightBase instanceof TypeArray ? base : null;
        const arms: DealType[] = [consequent, alternate];
        for (let i = 0; i < arms.length; i++) {
          const arm = arms[i];
          const admitsNull = arm instanceof TypeNull || arm instanceof TypeNullable && arm.admitsNull;
          const admitsUndefined = arm instanceof TypeUndefined || arm instanceof TypeNullable && arm.admitsUndefined;
          if (admitsNull) result = result === null ? TypeNull.INSTANCE : Types.withNullish(result, false, false);
          if (admitsUndefined) result = result === null ? TypeUndefined.INSTANCE : Types.withNullish(result, true, false);
        }
        return result as DealType;
      }
    }
    if (Types.equals(consequent, alternate)) {
      return consequent;
    }
    if (consequent instanceof TypeNever || alternate instanceof TypeNever) {
      this.error(DiagnosticCode.E3006, 'Never expressions are not conditional data', span);
      return TypeErrorType.INSTANCE;
    }
    if (consequent instanceof TypeVoid || alternate instanceof TypeVoid) {
      this.error(DiagnosticCode.E3006, 'Void conditional branches must both return void', span);
      return TypeErrorType.INSTANCE;
    }
    if (consequent instanceof TypeUnknown || alternate instanceof TypeUnknown) {
      return TypeUnknown.INSTANCE;
    }
    if (consequent instanceof TypeNull) {
      return Types.withNullish(alternate, false, false);
    }
    if (alternate instanceof TypeNull) {
      return Types.withNullish(consequent, false, false);
    }
    if (consequent instanceof TypeUndefined) {
      return Types.withNullish(alternate, true, false);
    }
    if (alternate instanceof TypeUndefined) {
      return Types.withNullish(consequent, true, false);
    }
    const leftBase = consequent instanceof TypeNullable ? consequent.inner : consequent;
    const rightBase = alternate instanceof TypeNullable ? alternate.inner : alternate;
    if (Types.equals(leftBase, rightBase)) {
      let result = leftBase;
      if ((consequent instanceof TypeNullable && consequent.admitsNull)
          || (alternate instanceof TypeNullable && alternate.admitsNull)) {
        result = Types.withNullish(result, false, false);
      }
      if ((consequent instanceof TypeNullable && consequent.admitsUndefined)
          || (alternate instanceof TypeNullable && alternate.admitsUndefined)) {
        result = Types.withNullish(result, true, false);
      }
      return result;
    }
    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3006,
      coalescing ? 'Incompatible ?? fallback: non-nullish left is ' + TypeChecker.typeName(consequent)
        + ', fallback is ' + TypeChecker.typeName(alternate)
        : 'Incompatible conditional branches: ' + TypeChecker.typeName(consequent)
          + ' and ' + TypeChecker.typeName(alternate), span.range())
      .withFacts(new DiagnosticFacts(coalescing ? 'coalesce.incompatible-fallback' : 'conditional.incompatible-branches',
        coalescing ? 'coalesce' : 'conditional', TypeChecker.typeName(consequent), TypeChecker.typeName(alternate),
        [coalescing
          ? 'Choose a fallback compatible with the non-nullish left type; ?? replaces null/undefined, not other values.'
          : 'Choose branches with identical or permitted nullish types, or supply an intentional compatible target type.'])));
    return TypeErrorType.INSTANCE;
  }

  private equalityDeclaredType(expression: ExpressionNode, checked: DealType): DealType {
    if (!this.narrowedReads.has(expression)) {
      return checked;
    }
    return expression instanceof IdentifierExpr ? this.declaredTypeOf(expression.name)
      : this.declaredPropertyTypes.get(expression) ?? checked;
  }

  private static binaryOperatorContext(bin: BinaryExpr, left: string, right: string,
                                       accepted: string[]): OperatorContext {
    return new OperatorContext(TypeChecker.opSymbol(bin.op),
      [new Operand('left', left, bin.left.span.range()), new Operand('right', right, bin.right.span.range())],
      accepted);
  }

  private binaryOperatorError(code: DiagnosticCode, message: string, span: Span, bin: BinaryExpr,
                              leftType: DealType, rightType: DealType, reason: string,
                              expected: string, accepted: string[]): void {
    const left = TypeChecker.typeName(leftType);
    const right = TypeChecker.typeName(rightType);
    const facts = new DiagnosticFacts(reason, 'operator.' + TypeChecker.opSymbol(bin.op),
      expected, 'left: ' + left + '; right: ' + right,
      ['Choose operands allowed by the operator; DEAL does not implicitly coerce operands.'])
      .withOperator(TypeChecker.binaryOperatorContext(bin, left, right, accepted));
    this.diagnostics.push(CompilerDiagnostic.error(code, message, span.range()).withFacts(facts));
  }

  private unaryOperatorError(message: string, unary: UnaryExpr, actualType: DealType,
                             token: string, expected: string): void {
    const range = unary.expr.span.range();
    const actual = TypeChecker.typeName(actualType);
    const facts = new DiagnosticFacts('operator.unary.operand', 'operator.' + token, expected, actual,
      ['Choose an operand of the required type; no coercion is inferred.'])
      .withOperator(new OperatorContext(token, [new Operand('operand', actual, range)], [expected]));
    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3007, message, range).withFacts(facts));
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
    } finally {
      this.expectedType = savedExpected;
    }
    if (exprType === TypeErrorType.INSTANCE) {
      return TypeErrorType.INSTANCE;
    }

    if (un.op === UnaryOp.TYPEOF) {
      if (Types.resultOnly(exprType)) {
        this.voidDataError(DiagnosticCode.E3007, 'Void results are not data', un.span, un.expr, 'typeof');
        return TypeErrorType.INSTANCE;
      }
      return TypeString.INSTANCE;
    }
    if (un.op === UnaryOp.NOT) {
      if (!(exprType instanceof TypeBoolean)) {
        this.unaryOperatorError("Operand of '!' must be boolean, got " + TypeChecker.typeName(exprType),
          un, exprType, '!', 'boolean');
        return TypeErrorType.INSTANCE;
      }
      return TypeBoolean.INSTANCE;
    }
    // NEG
    if (!(exprType instanceof TypeNumber)) {
      this.unaryOperatorError("Operand of unary '-' must be number, got " + TypeChecker.typeName(exprType),
        un, exprType, '-', 'number');
      return TypeErrorType.INSTANCE;
    }
    return exprType;
  }

  // =======================================================================
  // Call expression
  // =======================================================================

  private checkJsonParse(call: CallExpr, member: MemberAccessExpr): DealType {
    const target = this.expectedType ?? TypeUnknown.INSTANCE;
    const declaration = this.contextualClassDecl;
    const signature = new TypeFunc([TypeString.INSTANCE], TypeUnknown.INSTANCE, false);
    this.typeMap.set(member.obj, TypeTable.INSTANCE);
    this.typeMap.set(member, signature);
    const savedExpected = this.expectedType;
    const savedContext = this.contextualClassDecl;
    const args: DealType[] = [];
    this.expectedType = TypeString.INSTANCE;
    this.contextualClassDecl = null;
    try {
      for (const argument of call.args) {
        args.push(this.checkContextualReadPosition(argument));
      }
    } finally {
      this.expectedType = savedExpected;
      this.contextualClassDecl = savedContext;
    }
    if (this.checkFunctionCall(call, signature, args) === TypeErrorType.INSTANCE) {
      return TypeErrorType.INSTANCE;
    }
    const pending = [new JsonSchemaWork(target, [], null)];
    const visited: ClassSymbol[] = [];
    while (pending.length > 0) {
      const work = pending.pop() as JsonSchemaWork;
      const type = work.type;
      if (type instanceof TypeFunc || type instanceof TypeVoid) {
        const facts = new DiagnosticFacts('json.schema.forbidden-type', 'json.decode.schema',
          'a schema without function or void leaves', TypeChecker.typeName(type),
          ['Choose the intended decodable schema; assertions do not provide a JSON.parse target.'],
          work.path);
        let diagnostic = CompilerDiagnostic.error(DiagnosticCode.E5001,
          'JSON.parse target must not contain function or void types', call.span.range()).withFacts(facts);
        if (work.declaration !== null) {
          diagnostic = diagnostic.withNote('Offending schema annotation', work.declaration.range());
        }
        this.diagnostics.push(diagnostic);
        return TypeErrorType.INSTANCE;
      }
      if (type instanceof TypeNullable) {
        pending.push(new JsonSchemaWork(type.inner, work.path, work.declaration));
      } else if (type instanceof TypeArray) {
        pending.push(new JsonSchemaWork(type.element,
          work.path.concat([new PathSegment(PathKind.ARRAY_ELEMENT, '')]), work.declaration));
      } else if (type instanceof TypeClass) {
        const symbol = declaration !== null && declaration.identity.equals(type.identity)
          && TypeChecker.providerAgrees(declaration, type) ? declaration : this.resolveClassSymbol(type);
        if (symbol === null) {
          const facts = new DiagnosticFacts('json.schema.missing-declaration', 'json.decode.schema',
            'exact defining class declaration and provider', TypeChecker.typeName(type), [], work.path);
          this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E5001,
            'JSON.parse target has no exact class declaration', call.span.range()).withFacts(facts));
          return TypeErrorType.INSTANCE;
        }
        if (!visited.some((seen: ClassSymbol) => seen.modulePath === symbol.modulePath
            && seen.identity.equals(symbol.identity))) {
          visited.push(symbol);
          for (const field of symbol.fields) {
            pending.push(new JsonSchemaWork(this.resolveFieldTypeInClassModule(symbol, field.type),
              work.path.concat([new PathSegment(PathKind.FIELD, field.name)]), field.type.span));
          }
        }
      }
    }
    this.recordExactClassDecl(call, target, declaration);
    return target;
  }

  private static optionalCallee(expression: ExpressionNode): boolean {
    if (expression instanceof OptionalGuardExpr) return true;
    if (expression instanceof MemberAccessExpr) return TypeChecker.optionalCallee(expression.obj);
    if (expression instanceof IndexExpr) return TypeChecker.optionalCallee(expression.array);
    if (expression instanceof CallExpr) return TypeChecker.optionalCallee(expression.callee);
    return false;
  }

  private static unguardedCallee(call: CallExpr): ExpressionNode {
    let callee = call.callee;
    while (callee instanceof OptionalGuardExpr) callee = callee.value;
    return callee;
  }

  private checkCall(call: CallExpr): DealType {
    const result = this.checkCallSelected(call);
    const callee = TypeChecker.unguardedCallee(call);
    const selection = callee instanceof IdentifierExpr ? this.resolvedBindings.get(callee)
      : callee instanceof MemberAccessExpr ? this.selectedMembers.get(callee)
      : callee instanceof FunctionExpr ? callee : undefined;
    if (selection !== undefined) {
      this.selectedCallees.set(call, selection);
    }
    return result;
  }

  private checkCallSelected(call: CallExpr): DealType {
    const calleeExpr = call.callee;
    if (calleeExpr instanceof MemberAccessExpr && calleeExpr.field === 'parse'
        && calleeExpr.obj instanceof IdentifierExpr && calleeExpr.obj.name === 'JSON'
        && this.resolveVisibleBinding('JSON') === null) {
      this.selectedIntrinsics.set(call, IntrinsicOperation.JSON_PARSE);
      return this.checkJsonParse(call, calleeExpr);
    }
    if (calleeExpr instanceof MemberAccessExpr && calleeExpr.field === 'from'
        && calleeExpr.obj instanceof IdentifierExpr && calleeExpr.obj.name === 'Array') {
      this.selectedIntrinsics.set(call, IntrinsicOperation.ARRAY_FROM);
      return this.checkArrayFrom(call, calleeExpr);
    }
    if (calleeExpr instanceof MemberAccessExpr
        && ['map', 'find', 'findIndex', 'filter', 'some', 'every', 'toSorted'].includes(calleeExpr.field)
        && !(calleeExpr.obj instanceof IdentifierExpr
          && this.resolveVisibleBinding(calleeExpr.obj.name) instanceof ModuleSymbol)) {
      const receiver = this.checkAddressOperand(calleeExpr.obj);
      if (receiver instanceof TypeArray) {
        const operation = calleeExpr.field === 'map' ? IntrinsicOperation.ARRAY_MAP
          : calleeExpr.field === 'find' ? IntrinsicOperation.ARRAY_FIND
          : calleeExpr.field === 'findIndex' ? IntrinsicOperation.ARRAY_FIND_INDEX
          : calleeExpr.field === 'some' ? IntrinsicOperation.ARRAY_SOME
          : calleeExpr.field === 'every' ? IntrinsicOperation.ARRAY_EVERY
          : calleeExpr.field === 'toSorted' ? IntrinsicOperation.ARRAY_TO_SORTED : IntrinsicOperation.ARRAY_FILTER;
        this.selectedIntrinsics.set(call, operation);
        return calleeExpr.field === 'map' ? this.checkArrayMap(call, calleeExpr, receiver)
          : this.checkArrayPredicate(call, calleeExpr, receiver);
      }
    }
    if (calleeExpr instanceof IdentifierExpr
        && (calleeExpr.name === 'String' || calleeExpr.name === 'Number')
        && this.resolveVisibleBinding(calleeExpr.name) instanceof IntrinsicSymbol) {
      const id = calleeExpr as IdentifierExpr;
      const builtin = this.resolveVisibleBinding(id.name) as IntrinsicSymbol;
      this.selectedIntrinsics.set(call, id.name === 'String'
        ? IntrinsicOperation.STRING_CONVERT : IntrinsicOperation.NUMBER_CONVERT);
      this.typeMap.set(id, builtin.type);
      const intrinsicArgs: DealType[] = [];
      const savedIntrinsicExpected = this.expectedType;
      this.expectedType = null;
      try {
        for (let i = 0; i < call.args.length; i++) {
          intrinsicArgs.push(this.checkExpression(call.args[i]));
        }
      } finally {
        this.expectedType = savedIntrinsicExpected;
      }
      if (builtin.type instanceof TypeFunc) {
        return this.checkFunctionCall(call, builtin.type as TypeFunc, intrinsicArgs);
      }
      this.error(DiagnosticCode.E3008, TypeChecker.typeName(builtin.type) + ' is not callable',
        id.span);
      return TypeErrorType.INSTANCE;
    }
    if (calleeExpr instanceof IdentifierExpr
        && this.currentScope.resolve(calleeExpr.name) === null) {
      const facts = new DiagnosticFacts('name.unresolved-call', 'call',
        'visible callable binding', calleeExpr.name,
        ['Check spelling, lexical scope, and intended imports; no callable declaration is inferred.',
          'Listed call alternatives match the already checked argument types, arity, async form and known result context; contextual arguments without an established type produce no suggestion.']);
      const index = this.diagnostics.length;
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E2001,
        "Undeclared identifier '" + calleeExpr.name + "'", calleeExpr.span.range())
        .withMissingSymbol('FUNCTION', calleeExpr.name, calleeExpr.span.file,
          ['arity=' + call.args.length])
        .withFacts(facts));
      for (let i = 0; i < call.args.length; i++) {
        this.checkExpression(call.args[i]);
      }
      this.diagnostics[index] = this.diagnostics[index].withFacts(facts.withNames(
        this.nameAlternatives(calleeExpr.name, call)));
      return TypeErrorType.INSTANCE;
    }
    const savedBuiltinCall = this.directBuiltinCall;
    this.directBuiltinCall = call;
    let calleeType: DealType;
    try {
      calleeType = this.checkWithoutContext(calleeExpr);
    } finally {
      this.directBuiltinCall = savedBuiltinCall;
    }
    if (TypeChecker.optionalCallee(calleeExpr) && calleeType instanceof TypeFunc && calleeType.isAsync) {
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3014,
        'Async calls are not permitted in optional chains', call.span.range())
        .withFacts(this.callDiagnosticFacts('call.async-optional-chain', call, calleeType, -1,
          'non-optional direct async call', TypeChecker.typeName(calleeType))));
      for (let i = 0; i < call.args.length; i++) this.checkExpression(call.args[i]);
      return TypeErrorType.INSTANCE;
    }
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

    if (calleeExpr instanceof MemberAccessExpr && calleeExpr.obj instanceof IdentifierExpr
        && calleeExpr.obj.name === 'Object' && calleeExpr.field === 'keys' && argTypes.length === 1) {
      const argument = argTypes[0];
      if (!(argument instanceof TypeTable) && !(argument instanceof TypeClass)
          && argument !== TypeErrorType.INSTANCE) {
        this.error(DiagnosticCode.E5001, 'Object.keys requires a Record or class instance, got '
          + TypeChecker.typeName(argument), call.args[0].span);
      }
    }

    if (calleeExpr instanceof IdentifierExpr) {
      const sym = this.resolveVisibleBinding(calleeExpr.name);
      if (sym instanceof IntrinsicSymbol && sym.resolver !== null) {
        const resolved = sym.resolver.resolve(argTypes);
        return resolved === null ? TypeErrorType.INSTANCE : resolved;
      }
    }

    if (calleeType instanceof TypeFunc && calleeType.isAsync && call !== this.directAwaitCallee) {
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3014,
        "Direct call to async function requires 'await'", call.span.range())
        .withFacts(this.callDiagnosticFacts('call.async-requires-await', call, calleeType, -1,
          'awaited direct async call', TypeChecker.typeName(calleeType))));
      return TypeErrorType.INSTANCE;
    }

    if (calleeType instanceof TypeFunc) {
      return this.checkFunctionCall(call, calleeType, argTypes);
    }

    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3008,
      TypeChecker.typeName(calleeType) + ' is not callable', calleeExpr.span.range())
      .withFacts(new DiagnosticFacts('call.non-callable', 'call', 'function value',
        TypeChecker.typeName(calleeType),
        ['Choose a declared callable or explicitly narrow/extract an unknown callable under its intended contract. '
          + 'No function declaration, signature, conversion or replacement name is inferred. '
          + 'See docs/spec-v1.6.md#function-values-calls-and-wrappers.'])));
    return TypeErrorType.INSTANCE;
  }

  private checkArrayPredicate(call: CallExpr, member: MemberAccessExpr, source: TypeArray): DealType {
    const predicate = member.field === 'toSorted'
      ? new TypeFunc([source.element, source.element], TypeNumber.INSTANCE, false)
      : new TypeFunc([source.element, TypeNumber.INSTANCE, source], TypeBoolean.INSTANCE, false);
    const result = member.field === 'findIndex' ? TypeNumber.INSTANCE
      : member.field === 'filter' || member.field === 'toSorted' ? new TypeArray(source.element)
      : member.field === 'some' || member.field === 'every' ? TypeBoolean.INSTANCE
      : Types.optionalRead(source.element);
    const signature = new TypeFunc([predicate], result, false);
    this.typeMap.set(member, signature);
    const args: DealType[] = [];
    const savedExpected = this.expectedType;
    const savedContext = this.contextualClassDecl;
    this.expectedType = null;
    this.contextualClassDecl = null;
    try {
      for (const argument of call.args) {
        this.expectedType = predicate;
        args.push(this.checkExpression(argument));
      }
    } finally {
      this.expectedType = savedExpected;
      this.contextualClassDecl = savedContext;
    }
    return this.checkFunctionCall(call, signature, args);
  }

  private checkArrayMap(call: CallExpr, member: MemberAccessExpr, source: TypeArray): DealType {
    const args: DealType[] = [];
    const savedExpected = this.expectedType;
    const savedContext = this.contextualClassDecl;
    this.expectedType = null;
    this.contextualClassDecl = null;
    try {
      for (const argument of call.args) {
        this.expectedType = new TypeFunc([source.element, TypeNumber.INSTANCE, source], TypeUnknown.INSTANCE, false);
        args.push(this.checkExpression(argument));
      }
    } finally {
      this.expectedType = savedExpected;
      this.contextualClassDecl = savedContext;
    }
    if (args.length !== 1) {
      this.intrinsicCallError(DiagnosticCode.E5001, 'Array.map requires exactly one argument', call, -1,
        'Array.map', 'call.array-map.argument-count', '1', String(args.length), 1, '', '');
      return TypeErrorType.INSTANCE;
    }
    const mapper = args[0];
    if (!(mapper instanceof TypeFunc) || mapper.isAsync || Types.resultOnly(mapper.returnType)) {
      if (mapper !== TypeErrorType.INSTANCE) {
        this.intrinsicCallError(DiagnosticCode.E5001, 'Array.map requires a synchronous data-result mapper', call, 0,
          'Array.map', 'call.array-map.mapper', 'synchronous function with non-void result',
          TypeChecker.typeName(mapper), 1, 'mapper', '');
      }
      return TypeErrorType.INSTANCE;
    }
    const signature = new TypeFunc([source.element, TypeNumber.INSTANCE, source], mapper.returnType, false);
    const result = new TypeArray(mapper.returnType);
    const callable = new TypeFunc([signature], result, false);
    this.typeMap.set(member, callable);
    return this.checkFunctionCall(call, callable, args);
  }

  // Source and explicit synchronous mapper alone determine the result, never its context.
  private checkArrayFrom(call: CallExpr, member: MemberAccessExpr): DealType {
    const args: DealType[] = [];
    const savedExpected = this.expectedType;
    const savedContext = this.contextualClassDecl;
    this.expectedType = null;
    this.contextualClassDecl = null;
    try {
      for (const argument of call.args) {
        const source = args.length === 1 ? args[0] : null;
        this.expectedType = source instanceof TypeArray
          ? new TypeFunc([source.element, TypeNumber.INSTANCE], TypeUnknown.INSTANCE, false) : null;
        args.push(this.checkExpression(argument));
      }
    } finally {
      this.expectedType = savedExpected;
      this.contextualClassDecl = savedContext;
    }
    this.typeMap.set(member.obj, TypeTable.INSTANCE);
    if (args.length !== 2) {
      this.intrinsicCallError(DiagnosticCode.E5001, 'Array.from requires exactly two arguments', call, -1,
        'Array.from', 'call.array-from.argument-count', '2', String(args.length), 2, '', '');
      const builtin = BuiltinNamespaceCall.resolve('Array', 'from');
      if (builtin === null) { throw new Error('Array.from signature missing'); }
      this.typeMap.set(member, builtin.signature);
      return TypeErrorType.INSTANCE;
    }
    const source = args[0];
    if (!(source instanceof TypeArray)) {
      if (source !== TypeErrorType.INSTANCE) {
        this.intrinsicCallError(DiagnosticCode.E5001, 'Array.from requires an array source', call, 0,
          'Array.from', 'call.array-from.source', 'array source', TypeChecker.typeName(source), 2, 'source', '');
      }
      return TypeErrorType.INSTANCE;
    }
    const mapper = args[1];
    if (!(mapper instanceof TypeFunc) || mapper.isAsync || Types.resultOnly(mapper.returnType)) {
      if (mapper !== TypeErrorType.INSTANCE) {
        this.intrinsicCallError(DiagnosticCode.E5001, 'Array.from requires a synchronous data-result mapper', call, 1,
          'Array.from', 'call.array-from.mapper', 'synchronous function with non-void result',
          TypeChecker.typeName(mapper), 2, 'mapper', '');
      }
      return TypeErrorType.INSTANCE;
    }
    const signature = new TypeFunc([source.element, TypeNumber.INSTANCE], mapper.returnType, false);
    const result = new TypeArray(mapper.returnType);
    const callable = new TypeFunc([source, signature], result, false);
    if (!this.isAssignable(signature, mapper)) {
      this.intrinsicCallError(DiagnosticCode.E5001,
        'Array.from mapper must accept the source element and number index', call, 1,
        'Array.from', 'call.array-from.mapper-parameters', TypeChecker.typeName(signature),
        TypeChecker.typeName(mapper), 2, 'mapper', TypeChecker.typeName(callable));
      const last = this.diagnostics.length - 1;
      const diagnostic = this.diagnostics[last];
      this.diagnostics[last] = diagnostic.withFacts(diagnostic.facts.withMismatch(TypeChecker.mismatchFact(signature, mapper)));
      return TypeErrorType.INSTANCE;
    }
    this.typeMap.set(member, callable);
    return result;
  }

  private intrinsicCallError(code: DiagnosticCode, message: string, call: CallExpr, argument: number,
                             operation: string, reason: string, expected: string, actual: string,
                             expectedCount: number, parameterName: string, signature: string): void {
    const facts = new DiagnosticFacts(reason, operation, expected, actual,
      ['Choose the intended source and synchronous callback contract explicitly; no mapper result, conversion or enclosing result type is inferred.'])
      .withCall(new CallContext(operation, signature, null, argument, parameterName, expectedCount,
        call.args.length, null));
    this.diagnostics.push(CompilerDiagnostic.error(code, message,
      argument < 0 ? call.span.range() : call.args[argument].span.range()).withFacts(facts));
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
        : this.nameResolver.resolveTypeNodeClassSymbolInModule(paramNode,
          declaringPath === null ? '' : declaringPath));
    }
    return decls;
  }

  private calleeDeclarationOf(call: CallExpr): FunctionSymbol | null {
    const callee = TypeChecker.unguardedCallee(call);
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
      const message = 'Function argument count mismatch: expected ' + paramCount
        + ', got ' + argTypes.length;
      const facts = this.builtinCallFacts(call, funcType, -1, '' + paramCount,
        '' + argTypes.length, null, null)
        ?? this.callDiagnosticFacts('call.argument-count', call, funcType, -1,
          '' + paramCount, '' + argTypes.length);
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E5001, message,
        call.span.range()).withFacts(facts));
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
          const expected = TypeChecker.typeName(paramType);
          const actual = TypeChecker.typeName(argType);
          const facts = this.builtinCallFacts(call, funcType, i, expected, actual,
            paramType, argType)
            ?? this.callDiagnosticFacts('call.argument-type', call, funcType, i,
              expected, actual).withMismatch(TypeChecker.mismatchFact(paramType, argType));
          let diagnostic = CompilerDiagnostic.error(DiagnosticCode.E5001,
            'Function argument type mismatch at position ' + (i + 1)
            + ': expected ' + expected + ', got ' + actual, call.args[i].span.range())
            .withFacts(facts);
          const context = facts.call;
          if (context !== null && context.parameterRange !== null) {
            diagnostic = diagnostic.withNote('Expected parameter annotation', context.parameterRange);
          }
          const index = this.diagnostics.length;
          this.diagnostics.push(diagnostic);
          this.attachReadEvidence(index, call.args[i]);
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
    if (obj instanceof IdentifierExpr) {
      const namespace = obj as IdentifierExpr;
      const builtinNamespaces = ['Object', 'Array', 'String', 'Number', 'JSON', 'Math', 'Date', 'console'];
      const binding = this.resolveVisibleBinding(namespace.name);
      const numberPredicate = namespace.name === 'Number'
        && (mae.field === 'isFinite' || mae.field === 'isNaN');
      const namespaceCall = BuiltinNamespaceCall.resolve(namespace.name, mae.field);
      const objectKeys = namespace.name === 'Object' && mae.field === 'keys';
      const jsonStringify = namespace.name === 'JSON' && mae.field === 'stringify';
      if ((objectKeys || jsonStringify) && (binding === null || binding instanceof IntrinsicSymbol)) {
        if (this.directBuiltinCall === null || mae !== this.directBuiltinCall.callee) {
          this.builtinDirectOnlyError(mae.span, namespace.name + '.' + mae.field);
          return TypeErrorType.INSTANCE;
        }
        this.selectedIntrinsics.set(this.directBuiltinCall, objectKeys
          ? IntrinsicOperation.OBJECT_KEYS : IntrinsicOperation.JSON_STRINGIFY);
        this.typeMap.set(obj, TypeTable.INSTANCE);
        return new TypeFunc([TypeUnknown.INSTANCE], objectKeys
          ? Types.array(TypeString.INSTANCE) : Types.optionalRead(TypeString.INSTANCE), false);
      }
      if (numberPredicate && (binding === null || binding instanceof IntrinsicSymbol)) {
        if (this.directBuiltinCall === null || mae !== this.directBuiltinCall.callee) {
          this.builtinDirectOnlyError(mae.span, 'Number.' + mae.field);
          return TypeErrorType.INSTANCE;
        }
        this.selectedIntrinsics.set(this.directBuiltinCall, mae.field === 'isFinite'
          ? IntrinsicOperation.NUMBER_IS_FINITE : IntrinsicOperation.NUMBER_IS_NAN);
        this.typeMap.set(obj, TypeTable.INSTANCE);
        return new TypeFunc([TypeUnknown.INSTANCE], TypeBoolean.INSTANCE, false);
      }
      if (namespaceCall !== null && (binding === null || binding instanceof IntrinsicSymbol)) {
        if (this.directBuiltinCall === null || mae !== this.directBuiltinCall.callee) {
          this.builtinDirectOnlyError(mae.span, namespace.name + '.' + mae.field);
          return TypeErrorType.INSTANCE;
        }
        this.selectedIntrinsics.set(this.directBuiltinCall, namespaceCall.operation);
        this.typeMap.set(obj, TypeTable.INSTANCE);
        return namespaceCall.signature;
      }
      if (builtinNamespaces.indexOf(namespace.name) >= 0
          && (binding === null || binding instanceof IntrinsicSymbol)
          && !numberPredicate && namespaceCall === null
          && !(namespace.name === 'console' && (mae.field === 'log' || mae.field === 'error'))) {
        const members = TypeChecker.builtinNamespaceMembers(namespace.name);
        const supported = members.length === 0 ? 'no namespace members' : members.join(', ');
        const facts = new DiagnosticFacts('builtin.unsupported-member', 'member', supported,
          mae.field, ['Supported ' + namespace.name + ' members: ' + supported
            + '. String(number) and Number(string) are direct conversions; receiver methods require a checked receiver.'])
          .withLanguageDifference(new LanguageDifference('TYPESCRIPT', 'UNSUPPORTED_API', 'builtin-member'));
        this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3003,
          "Builtin member '" + namespace.name + '.' + mae.field
            + "' is unavailable; choose a supported operation", mae.span.range()).withFacts(facts));
        return TypeErrorType.INSTANCE;
      }
    }
    if (obj instanceof IdentifierExpr
        && this.resolveVisibleBinding(obj.name) instanceof ModuleSymbol) {
      const ms = this.resolveVisibleBinding(obj.name) as ModuleSymbol;
      const exportType = ms.exports.get(mae.field);
      if (ms.classSymbols.has(mae.field)) {
        this.error(DiagnosticCode.E3001, 'Class metadata is not a data value', mae.span);
        return TypeErrorType.INSTANCE;
      }
      if (exportType !== undefined) {
        const selected = ms.functionSymbols.get(mae.field);
        if (selected !== undefined) {
          this.selectedMembers.set(mae, selected);
        }
        this.typeMap.set(obj, TypeTable.INSTANCE);
        return exportType;
      }
      this.diagnostics.push(missingExportDiagnostic(ms, mae.field, 'module.member', mae.span));
      return TypeErrorType.INSTANCE;
    }
    if (obj instanceof IdentifierExpr) {
      const namespace = obj as IdentifierExpr;
      if (namespace.name === 'console' && this.resolveVisibleBinding(namespace.name) === null) {
        const consoleField = mae.field;
        if (consoleField === 'log' || consoleField === 'error') {
          if (this.directBuiltinCall === null
              || mae !== this.directBuiltinCall.callee) {
            this.builtinDirectOnlyError(mae.span, 'console.' + consoleField);
            return TypeErrorType.INSTANCE;
          }
          this.selectedIntrinsics.set(this.directBuiltinCall, consoleField === 'log'
            ? IntrinsicOperation.CONSOLE_LOG : IntrinsicOperation.CONSOLE_ERROR);
          this.typeMap.set(obj, TypeTable.INSTANCE);
          return new TypeFunc([TypeString.INSTANCE], TypeVoid.INSTANCE, false);
        }
        this.consoleUnsupportedMemberError(mae, consoleField);
        return TypeErrorType.INSTANCE;
      }
    }
    const objType = this.checkAddressOperand(obj);
    if (objType === TypeErrorType.INSTANCE) {
      return TypeErrorType.INSTANCE;
    }

    const field = mae.field;

    if (objType instanceof TypeNumber && field === 'toFixed') {
      if (this.directBuiltinCall === null || mae !== this.directBuiltinCall.callee) {
        this.receiverDirectOnlyError(mae.span, 'Number.toFixed');
        return TypeErrorType.INSTANCE;
      }
      this.selectedIntrinsics.set(this.directBuiltinCall, IntrinsicOperation.NUMBER_TO_FIXED);
      return new TypeFunc([TypeNumber.INSTANCE], TypeString.INSTANCE, false);
    }
    if (objType instanceof TypeString) {
      const intrinsic = StringIntrinsic.forMember(field);
      if (intrinsic !== null) {
        if (this.directBuiltinCall === null || mae !== this.directBuiltinCall.callee) {
          this.receiverDirectOnlyError(mae.span, 'String.' + field);
          return TypeErrorType.INSTANCE;
        }
        this.selectedIntrinsics.set(this.directBuiltinCall, intrinsic.operation());
        return intrinsic.signature(this.directBuiltinCall.args.length);
      }
    }
    if (objType instanceof TypeString
        && ['substring', 'slice', 'split', 'trim'].includes(field)) {
      const call = this.directBuiltinCall;
      if (call === null || mae !== call.callee) {
        this.receiverDirectOnlyError(mae.span, 'String.' + field);
        return TypeErrorType.INSTANCE;
      }
      const operation = field === 'substring' ? IntrinsicOperation.STRING_SUBSTRING
        : field === 'slice' ? IntrinsicOperation.STRING_SLICE
        : field === 'split' ? IntrinsicOperation.STRING_SPLIT : IntrinsicOperation.STRING_TRIM;
      this.selectedIntrinsics.set(call, operation);
      if (field === 'split') {
        return new TypeFunc([TypeString.INSTANCE], Types.array(TypeString.INSTANCE), false);
      }
      if (field === 'trim') {
        return new TypeFunc([], TypeString.INSTANCE, false);
      }
      return new TypeFunc(call.args.length === 1 ? [TypeNumber.INSTANCE]
        : [TypeNumber.INSTANCE, TypeNumber.INSTANCE], TypeString.INSTANCE, false);
    }
    if (objType instanceof TypeArray && ['map', 'find', 'findIndex', 'filter', 'some', 'every', 'toSorted'].includes(field)) {
      this.receiverDirectOnlyError(mae.span, 'Array.' + field);
      return TypeErrorType.INSTANCE;
    }
    if (objType instanceof TypeArray && ['slice', 'concat', 'includes', 'indexOf'].includes(field)) {
      const call = this.directBuiltinCall;
      if (call === null || mae !== call.callee) {
        this.receiverDirectOnlyError(mae.span, 'Array.' + field);
        return TypeErrorType.INSTANCE;
      }
      const operation = field === 'slice' ? IntrinsicOperation.ARRAY_SLICE
        : field === 'concat' ? IntrinsicOperation.ARRAY_CONCAT
        : field === 'includes' ? IntrinsicOperation.ARRAY_INCLUDES : IntrinsicOperation.ARRAY_INDEX_OF;
      this.selectedIntrinsics.set(call, operation);
      if (field === 'concat') {
        return new TypeFunc([new TypeArray(objType.element, true)], new TypeArray(objType.element), false);
      }
      if (field === 'slice') {
        return new TypeFunc(call.args.length === 0 ? [] : call.args.length === 1 ? [TypeNumber.INSTANCE]
          : [TypeNumber.INSTANCE, TypeNumber.INSTANCE], new TypeArray(objType.element), false);
      }
      return new TypeFunc(call.args.length === 1 ? [objType.element] : [objType.element, TypeNumber.INSTANCE],
        field === 'includes' ? TypeBoolean.INSTANCE : TypeNumber.INSTANCE, false);
    }
    if (objType instanceof TypeArray && field === 'join') {
      if (this.directBuiltinCall === null || mae !== this.directBuiltinCall.callee) {
        this.receiverDirectOnlyError(mae.span, 'Array.join');
        return TypeErrorType.INSTANCE;
      }
      this.selectedIntrinsics.set(this.directBuiltinCall, IntrinsicOperation.ARRAY_JOIN);
      if (!Types.equals(objType.element, TypeString.INSTANCE)) {
        this.error(DiagnosticCode.E3001, 'join requires a string array receiver', mae.span);
        return TypeErrorType.INSTANCE;
      }
      return new TypeFunc([TypeString.INSTANCE], TypeString.INSTANCE, false);
    }
    if (objType instanceof TypeArray && objType.readonly
        && (field === 'push' || field === 'pop' || field === 'splice')) {
      this.mutationError(DiagnosticCode.E3017, 'Readonly array cannot be mutated', mae.span,
        'mutation.readonly-array', 'call', 'readonly array', TypeChecker.typeName(objType),
        obj instanceof IdentifierExpr ? this.bindingDeclarationRange(this.resolveVisibleBinding(obj.name)) : null);
      return TypeErrorType.INSTANCE;
    }
    if (objType instanceof TypeArray && (field === 'push' || field === 'pop' || field === 'splice')) {
      const call = this.directBuiltinCall;
      if (call === null || mae !== call.callee) {
        this.receiverDirectOnlyError(mae.span, 'Array.' + field);
        return TypeErrorType.INSTANCE;
      }
      if (field === 'pop') {
        this.selectedIntrinsics.set(call, IntrinsicOperation.ARRAY_POP);
        return new TypeFunc([], Types.optionalRead(objType.element), false);
      }
      if (field === 'splice') {
        this.selectedIntrinsics.set(call, IntrinsicOperation.ARRAY_SPLICE);
        return new TypeFunc([TypeNumber.INSTANCE, TypeNumber.INSTANCE], objType, false);
      }
      this.selectedIntrinsics.set(call, IntrinsicOperation.ARRAY_PUSH);
      return new TypeFunc([objType.element], TypeNumber.INSTANCE, false);
    }
    if ((objType instanceof TypeArray || objType instanceof TypeString) && field === 'length') {
      return TypeNumber.INSTANCE;
    }

    if (obj instanceof IdentifierExpr) {
      const sym = this.currentScope.resolve(obj.name);
      if (sym instanceof ModuleSymbol) {
        const exportType = sym.exports.get(field);
        if (exportType !== undefined) {
          return exportType;
        }
        this.diagnostics.push(missingExportDiagnostic(sym, field, 'module.member', mae.span));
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
          this.selectedMembers.set(mae, cf);
          let fieldType = this.resolveFieldTypeInClassModule(sym, cf.type);
          this.recordExactClassDecl(mae, fieldType, this.exactFieldClassSymbol(sym, cf.type, fieldType));
          if (cf.optional && !this.assignmentTargetMode) {
            fieldType = Types.optionalRead(fieldType);
          }
          return this.refinePropertyRead(mae, fieldType);
        } else {
          const operation = this.assignmentTargetMode ? 'field.target' : 'field.read';
          let diagnostic = CompilerDiagnostic.error(DiagnosticCode.E4002,
            "Field '" + field + "' not declared in class '" + objType.name + "'", mae.span.range())
            .withFacts(new DiagnosticFacts('access.undeclared-field', operation,
              'declared field of ' + TypeChecker.typeName(objType), field,
              ['Choose a field declared by the selected class; no field or declaration is invented.'],
              [new PathSegment(PathKind.FIELD, field)]));
          const classRange = this.bindingDeclarationRange(sym);
          if (classRange !== null) {
            diagnostic = diagnostic.withNote('Receiver class declaration', classRange);
          }
          this.diagnostics.push(diagnostic);
          return TypeErrorType.INSTANCE;
        }
      }
      return TypeErrorType.INSTANCE;
    }

    if (objType instanceof TypeTable) {
      return this.refinePropertyRead(mae,
        this.assignmentTargetMode ? objType.valueType : Types.optionalRead(objType.valueType));
    }

    if (objType instanceof TypeArray || objType instanceof TypeString || objType instanceof TypeNumber) {
      const supported = objType instanceof TypeArray
        ? 'length, push, pop, splice, map, filter, includes, indexOf, find, findIndex, some, every, concat, toSorted, slice; join only for string arrays'
        : objType instanceof TypeString
          ? 'length, substring, slice, includes, indexOf, lastIndexOf, startsWith, endsWith, replace, split, trim, toLowerCase, toUpperCase'
          : 'toFixed';
      const facts = new DiagnosticFacts('access.unsupported-member', 'field.read', supported, field,
        ['Supported members: ' + supported + '. Receiver methods are direct-call-only; readonly arrays exclude push/pop/splice.'])
        .withLanguageDifference(new LanguageDifference('TYPESCRIPT', 'UNSUPPORTED_API', 'receiver-member'));
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3003,
        "Member '" + field + "' is unavailable on " + TypeChecker.typeName(objType)
          + '; choose a supported member', mae.span.range()).withFacts(facts));
      return TypeErrorType.INSTANCE;
    }
    const facts = new DiagnosticFacts('access.field-receiver',
      this.assignmentTargetMode ? 'field.target' : 'field.read',
      'Record or a declared class receiver; string/array only for supported members',
      TypeChecker.typeName(objType), TypeChecker.receiverReadGuidance(objType),
      [new PathSegment(PathKind.FIELD, field)]);
    const diagnostic = CompilerDiagnostic.error(DiagnosticCode.E3003,
      "Cannot access field '" + field + "' on type " + TypeChecker.typeName(objType), mae.span.range())
      .withFacts(facts);
    this.diagnostics.push(this.withRawRecordReadEvidence(diagnostic, obj));
    return TypeErrorType.INSTANCE;
  }

  // =======================================================================
  // Index expression
  // =======================================================================

  private checkIndex(idx: IndexExpr): DealType {
    const arrayType = this.checkAddressOperand(idx.array);
    const indexType = this.checkAddressOperand(idx.index);
    if (arrayType === TypeErrorType.INSTANCE || indexType === TypeErrorType.INSTANCE) {
      return TypeErrorType.INSTANCE;
    }

    if (arrayType instanceof TypeTable) {
      if (this.assignmentTargetMode) {
        if (indexType instanceof TypeString) {
          return arrayType.valueType;
        }
        this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3018,
          'Table index key must have static type string, got ' + TypeChecker.typeName(indexType),
          idx.index.span.range()).withFacts(new DiagnosticFacts('index.record-key',
          'record.index.target', 'string', TypeChecker.typeName(indexType),
          ['Choose an intended string key; no implicit key conversion is performed.'])));
        return TypeErrorType.INSTANCE;
      }
      if (!(indexType instanceof TypeString)) {
        this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3007,
          'Array index must be int, got ' + TypeChecker.typeName(indexType), idx.index.span.range())
          .withFacts(new DiagnosticFacts('index.record-key', 'record.index.read', 'string',
            TypeChecker.typeName(indexType),
            ['Choose an intended string key; no implicit key conversion is performed.'])));
        return TypeErrorType.INSTANCE;
      }
      return this.refinePropertyRead(idx, Types.optionalRead(arrayType.valueType));
    }

    if (!(indexType instanceof TypeNumber)) {
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3007,
        'Array index must be number, got ' + TypeChecker.typeName(indexType), idx.index.span.range())
        .withFacts(new DiagnosticFacts('index.array-key', 'array.index', 'number',
          TypeChecker.typeName(indexType),
          ['Choose a numeric index; integrality and bounds are validated at runtime, without truncation.'])));
      return TypeErrorType.INSTANCE;
    }
    if (arrayType instanceof TypeArray) {
      this.recordExactClassDecl(idx, arrayType.element, this.exactClassDecls.get(idx.array) === undefined ? null : this.exactClassDecls.get(idx.array) as ClassSymbol);
      return this.refinePropertyRead(idx, arrayType.element);
    }

    const diagnostic = CompilerDiagnostic.error(DiagnosticCode.E3007,
      'Cannot index type ' + TypeChecker.typeName(arrayType), idx.array.span.range())
      .withFacts(new DiagnosticFacts('index.receiver', 'index', 'array or Record',
        TypeChecker.typeName(arrayType), TypeChecker.receiverReadGuidance(arrayType)));
    this.diagnostics.push(this.withRawRecordReadEvidence(diagnostic, idx.array));
    return TypeErrorType.INSTANCE;
  }

  // =======================================================================
  // Array / Object literal
  // =======================================================================

  private checkArrayLiteral(arr: ArrayLiteralExpr): DealType {
    const base = this.expectedType instanceof TypeNullable
      ? this.expectedType.inner : this.expectedType;
    const arrayContext = base instanceof TypeArray ? base : null;
    const unknownContext = base instanceof TypeUnknown;
    const elementContext = arrayContext === null ? null : arrayContext.element;

    const elements = arr.elements;
    if (elements.length === 0) {
      if (arrayContext !== null) return arrayContext;
      if (unknownContext) return Types.array(TypeUnknown.INSTANCE);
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
            this.error(DiagnosticCode.E3011,
              'Mixed types in array literal: ' + TypeChecker.typeName(elementContext)
              + ' and ' + TypeChecker.typeName(elemType), elem.span);
          }
          ok = false;
        }
      }
      if (!ok) {
        return TypeErrorType.INSTANCE;
      }
      return arrayContext as TypeArray;
    }

    let firstType: DealType | null = null;
    let mixed = false;
    let inferredElement: DealType | null = null;
    let invalid = false;
    for (let i = 0; i < elements.length; i++) {
      const savedExpected = this.expectedType;
      this.expectedType = unknownContext ? TypeUnknown.INSTANCE : null;
      const elemType = this.checkExpression(elements[i]);
      this.expectedType = savedExpected;
      if (Types.resultOnly(elemType)) {
        this.voidDataError(DiagnosticCode.E3001, 'Void results cannot be stored in arrays',
          elements[i].span, elements[i], 'array.element');
        invalid = true;
        continue;
      }
      if (elemType === TypeErrorType.INSTANCE) {
        invalid = true;
        continue;
      }
      if (firstType === null) {
        firstType = elemType;
        inferredElement = elemType;
      } else if (!mixed) {
        const combined = TypeChecker.nullishArrayElement(inferredElement as DealType, elemType);
        if (combined !== null) {
          inferredElement = combined;
          continue;
        }
        mixed = true;
        if (!unknownContext) {
          const expectedName = TypeChecker.typeName(firstType);
          const actualName = TypeChecker.typeName(elemType);
          const facts = new DiagnosticFacts('array.mixed-inference', 'array.inference',
            expectedName, actualName,
            ['Without an array target, elements must share a non-nullish base, with optional null/undefined members. Supply an intentional compatible array annotation (for example unknown[]) or separate the values.'])
            .withLanguageDifference(new LanguageDifference('TYPESCRIPT', 'DIFFERENT_SEMANTICS',
              'homogeneous-array-inference'));
          this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3011,
            'Mixed types in array literal: ' + expectedName + ' and ' + actualName,
            elements[i].span.range()).withFacts(facts));
        }
      }
    }
    if (invalid || firstType === null || (mixed && !unknownContext)) {
      return TypeErrorType.INSTANCE;
    }
    return Types.array(mixed ? TypeUnknown.INSTANCE : inferredElement as DealType);
  }

  private static nullishArrayElement(left: DealType, right: DealType): DealType | null {
    if (Types.equals(left, right)) return left;
    if (left instanceof TypeNull) return Types.withNullish(right, false, false);
    if (right instanceof TypeNull) return Types.withNullish(left, false, false);
    if (left instanceof TypeUndefined) return Types.withNullish(right, true, false);
    if (right instanceof TypeUndefined) return Types.withNullish(left, true, false);
    const leftBase = left instanceof TypeNullable ? left.inner : left;
    const rightBase = right instanceof TypeNullable ? right.inner : right;
    if (leftBase instanceof TypeUndefined && left instanceof TypeNullable && left.admitsNull) {
      return Types.withNullish(Types.withNullish(right, false, false), true, false);
    }
    if (rightBase instanceof TypeUndefined && right instanceof TypeNullable && right.admitsNull) {
      return Types.withNullish(Types.withNullish(left, false, false), true, false);
    }
    if (!Types.equals(leftBase, rightBase)) return null;
    let result = leftBase;
    if (left instanceof TypeNullable && left.admitsNull
        || right instanceof TypeNullable && right.admitsNull) {
      result = Types.withNullish(result, false, false);
    }
    if (left instanceof TypeNullable && left.admitsUndefined
        || right instanceof TypeNullable && right.admitsUndefined) {
      result = Types.withNullish(result, true, false);
    }
    return result;
  }

  private checkObjectLiteral(obj: ObjectLiteralExpr): DealType {
    const propertyNames: Set<string> = new Set<string>();
    for (let i = 0; i < obj.properties.length; i++) {
      const property = obj.properties[i];
      const staticName = property.staticName();
      if (staticName !== null) {
        if (propertyNames.has(staticName)) {
          this.error(DiagnosticCode.E3001, "Duplicate property '" + staticName + "'", property.span);
          return TypeErrorType.INSTANCE;
        }
        propertyNames.add(staticName);
      }
    }
    const expected = this.expectedType;
    if (expected instanceof TypeClass) {
      return this.checkClassConstruction(obj, expected);
    }
    if (expected instanceof TypeNullable) {
      const inner = expected.inner;
      if (inner instanceof TypeClass) {
        return this.checkClassConstruction(obj, inner);
      }
    }
    const savedExpected = this.expectedType;
    const base = this.expectedType instanceof TypeNullable ? this.expectedType.inner : this.expectedType;
    const table = base instanceof TypeTable ? base : TypeTable.INSTANCE;
    const tableValueType = table.valueType;
    this.expectedType = null;
    for (let i = 0; i < obj.properties.length; i++) {
      const property = obj.properties[i];
      if (property.key !== null) {
        const key = property.key as ExpressionNode;
        const keyType = this.checkExpression(key);
        if (!(keyType instanceof TypeString) && keyType !== TypeErrorType.INSTANCE) {
          this.error(DiagnosticCode.E3018, 'Record key must be string', key.span);
        }
      }
      this.expectedType = tableValueType;
      const value = this.checkExpression(property.value);
      this.expectedType = null;
      if (Types.resultOnly(value)) {
        this.voidDataError(DiagnosticCode.E3001, 'Void results cannot be stored in records',
          property.value.span, property.value, 'record.field');
      } else if (value !== TypeErrorType.INSTANCE && !this.isAssignable(tableValueType, value)) {
        this.reportAssignabilityError(tableValueType, value, property.value.span, null);
      }
    }
    this.expectedType = savedExpected;
    if (this.expectedType === null) {
      this.error(DiagnosticCode.E3002, obj.properties.length === 0
        ? 'Cannot infer type of empty object literal'
        : 'Object literal requires contextual type', obj.span);
      return TypeErrorType.INSTANCE;
    }
    return table;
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
    for (let i = 0; i < obj.properties.length; i++) {
      if (obj.properties[i].key !== null) {
        const facts = new DiagnosticFacts('construction.computed-key', 'construction.key',
          'static declared-field name', 'computed key',
          ['Choose the intended static field name; class construction does not evaluate computed keys.']);
        this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3001,
          'Computed class keys are not permitted', obj.properties[i].span.range())
          .withFacts(facts.withConstruction(this.constructionContext(cls, null, '', null))));
        return TypeErrorType.INSTANCE;
      }
    }
    let sym: Symbol | null;
    const contextual = this.contextualClassDecl;
    let contextualSelection = false;
    if (contextual !== null
        && contextual.name() === cls.name
        && contextual.identity.equals(cls.identity)
        && TypeChecker.providerAgrees(contextual, cls)) {
      sym = contextual;
      contextualSelection = true;
    } else {
      sym = this.resolveClassSymbol(cls);
    }
    if (!(sym instanceof ClassSymbol)) {
      const facts = new DiagnosticFacts('construction.missing-declaration', 'construction',
        'available exact class declaration', TypeChecker.typeName(cls),
        ['Inspect the selected class provider; no same-spelled declaration or structural substitute is inferred.']);
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3004,
        "Unknown class '" + cls.name + "'", obj.span.range())
        .withFacts(facts.withConstruction(this.constructionContext(cls, null, '', null))));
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
      provided.set(obj.properties[i].name as string, obj.properties[i]);
    }

    const declarations = new Map<string, ClassField>();
    const fieldTypes = new Map<string, DealType>();
    for (const field of classFields) {
      declarations.set(field.name, field);
    }

    provided.forEach((prop: Property, name: string) => {
      if (!declarations.has(name)) {
        const facts = TypeChecker.classFieldFacts('construction.extra-field', name,
          'a declared field of ' + cls.name, name,
          'Choose the intended declared field or revise the intended class contract; no field is inferred.');
        this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E4002,
          "Extra field '" + name + "' in class literal for '" + cls.name + "'", prop.span.range())
          .withFacts(facts.withConstruction(this.constructionContext(cls, cs, name, null))));
      }
    });

    for (const field of classFields) {
      const fieldType = this.resolveFieldTypeInClassModule(cs, field.type);
      fieldTypes.set(field.name, fieldType);
      if (!provided.has(field.name) && !field.optional) {
        const facts = TypeChecker.classFieldFacts('construction.missing-field', field.name,
          TypeChecker.typeName(fieldType), '<absent>',
          'Provide the intended field value; required presence is distinct from null or undefined.');
        this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E4001,
          "Missing required field '" + field.name + "' in class literal for '" + cls.name + "'",
          obj.span.range())
          .withFacts(facts.withConstruction(this.constructionContext(cls, cs, field.name, field)))
          .withNote('Required field declaration', field.span.range()));
      }
    }

    for (const property of obj.properties) {
      const field = declarations.get(property.name as string);
      if (field === undefined) {
        continue;
      }
      this.selectedProperties.set(property, field);
      const fieldType = fieldTypes.get(field.name) as DealType;
      const savedExpected = this.expectedType;
      const savedContextualClass = this.contextualClassDecl;
      this.expectedType = fieldType;
      this.contextualClassDecl = this.exactFieldClassSymbol(cs, field.type, fieldType);
      const valueType = this.checkExpression(property.value);
      this.expectedType = savedExpected;
      this.contextualClassDecl = savedContextualClass;
      if (valueType !== TypeErrorType.INSTANCE && !this.isAssignable(fieldType, valueType)
          && !this.reportClassProviderCrossing(fieldType, valueType, property.span)) {
        const expected = TypeChecker.typeName(fieldType);
        const actual = TypeChecker.typeName(valueType);
        const facts = TypeChecker.classFieldFacts('construction.field-type', field.name,
          expected, actual, 'Choose a value satisfying the declared field type; no coercion is inferred.')
          .withMismatch(TypeChecker.mismatchFact(fieldType, valueType))
          .withConstruction(this.constructionContext(cls, cs, field.name, field));
        this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E4003,
          "Type mismatch for field '" + field.name + "': expected " + expected + ', got ' + actual,
          property.span.range()).withFacts(facts)
          .withNote('Expected field annotation', field.type.span.range()));
      }
    }

    return contextualSelection ? TypeChecker.classTypeOf(cs) : cls;
  }

  private constructionContext(type: TypeClass, declaration: ClassSymbol | null,
                              fieldName: string, field: ClassField | null): ConstructionContext {
    const provider = declaration === null ? type.providerModule : declaration.modulePath;
    return new ConstructionContext(type.name, provider === null ? '' : provider,
      declaration === null ? null : declaration.declarationRange, fieldName,
      field === null ? null : field.optional, field === null ? null : field.span.range(),
      field === null ? null : field.type.span.range());
  }

  private static classFieldFacts(reason: string, field: string, expected: string,
                                 actual: string, guidance: string): DiagnosticFacts {
    return new DiagnosticFacts(reason, 'construction.field', expected, actual,
      [guidance], [new PathSegment(PathKind.FIELD, field)]);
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
    let contextualType = this.expectedType;
    if (contextualType instanceof TypeNullable) {
      contextualType = contextualType.inner;
    }
    const contextualSignature = contextualType instanceof TypeFunc
      ? contextualType : null;
    for (let i = 0; i < fe.params.length; i++) {
      const parameter = fe.params[i];
      if (parameter.type !== null) {
        paramTypes.push(this.nameResolver.resolveTypeNode(parameter.type));
      } else if (contextualSignature !== null
          && i < contextualSignature.paramTypes.length) {
        paramTypes.push(contextualSignature.paramTypes[i]);
      } else {
        const diagnostic = CompilerDiagnostic.error(DiagnosticCode.E3002,
          "Parameter '" + parameter.name
            + "' needs an annotation or a contextual signature", parameter.span.range())
          .withFacts(new DiagnosticFacts('context.parameter-required', 'inference.parameter',
            'explicit parameter type or positional contextual signature',
            'no usable parameter type',
            ['Annotate this parameter or supply a typed function context; DEAL does not infer parameter types from the body.']))
          .withNote('Function result annotations remain required', fe.returnType.span.range());
        this.diagnostics.push(diagnostic);
        paramTypes.push(TypeErrorType.INSTANCE);
      }
    }
    const returnType = this.nameResolver.resolveResultTypeNode(fe.returnType);
    const returnContext = TypeChecker.exactAnnotationClassSymbol(this.currentScope, fe.returnType);
    const funcType = new TypeFunc(paramTypes, returnType, fe.isAsync);

    const savedScope = this.currentScope;
    const feScope = this.scopeMap.get(fe.body);
    if (feScope !== undefined) {
      this.currentScope = feScope;
      this.nameResolver.setCurrentScope(feScope);
      for (let i = 0; i < fe.params.length; i++) {
        const parameter = fe.params[i];
        if (parameter.type === null) {
          const parameterType = paramTypes[i];
          const leaf = TypeChecker.innermostElementType(parameterType);
          const provider = leaf instanceof TypeClass
            ? this.resolveClassSymbol(leaf) : null;
          this.currentScope.defineReplace(parameter.name,
            new VariableSymbol(parameter.name, parameterType, true, provider, null));
          this.nameResolver.selectDeclaration(parameter, this.currentScope.resolveLocal(parameter.name));
        }
      }
    }

    const savedReturnType = this.currentReturnType;
    const savedReturnAnnotation = this.currentReturnAnnotation;
    const savedReturnContext = this.currentReturnContext;
    const savedInsideAsync = this.insideAsyncFunction;
    this.currentReturnType = returnType;
    this.currentReturnAnnotation = fe.returnType;
    this.currentReturnContext = returnContext;
    this.insideAsyncFunction = fe.isAsync;

    this.swapFunctionFlow(fe.span, () => {
      this.walkStatement(fe.body);
    });

    const first = fe.body.statements[0];
    if (fe.expressionBody && returnType instanceof TypeVoid && first instanceof ExpressionStatement) {
      const bodyType = this.typeMap.get(first.expr);
      if (bodyType !== undefined && !(bodyType instanceof TypeVoid) && !(bodyType instanceof TypeNever)) {
        this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E5003,
          'Void arrow body requires a void expression', first.span.range())
          .withFacts(new DiagnosticFacts('return.void-arrow-data', 'return',
            'void', TypeChecker.typeName(bodyType), []))
          .withNote('Declared result annotation', fe.returnType.span.range()));
      }
    }

    if (!(returnType instanceof TypeVoid) && !ReturnAnalysis.definitelyReturnsBlock(fe.body, (expression: ExpressionNode): boolean => this.neverExpression(expression))) {
      this.reportMissingReturn('Function expression must return a value on all paths',
        fe.span, returnType, fe.returnType, fe.body);
    }

    this.currentReturnType = savedReturnType;
    this.currentReturnAnnotation = savedReturnAnnotation;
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
    const source = this.checkWithoutContext(assertion.value);
    const target = this.nameResolver.resolveTypeNode(assertion.target);
    if (target instanceof TypeVoid || source instanceof TypeVoid
        || (!(source instanceof TypeUnknown) && !this.isAssignable(target, source)
            && !this.isAssignable(source, target))) {
      this.error(DiagnosticCode.E3001, 'Incompatible checked assertion', assertion.span);
      return TypeErrorType.INSTANCE;
    }
    this.recordExactClassDecl(assertion, target,
      TypeChecker.exactAnnotationClassSymbol(this.currentScope, assertion.target));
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
      this.presenceError('Object.hasOwn key must be string', has.key.span,
        'presence.key-type', 'string', TypeChecker.typeName(keyType), null, null);
      return TypeErrorType.INSTANCE;
    }
    if (objType instanceof TypeTable) {
      return TypeBoolean.INSTANCE;
    }
    if (objType === TypeErrorType.INSTANCE) {
      return TypeErrorType.INSTANCE;
    }

    if (!(objType instanceof TypeClass)) {
      this.presenceError('Object.hasOwn requires a Record or class instance, got '
        + TypeChecker.typeName(objType), has.span, 'presence.receiver',
        'Record or non-nullish class instance', TypeChecker.typeName(objType), null, null);
      return TypeErrorType.INSTANCE;
    }

    let sym = this.exactReceiverClassSymbol(has.obj, objType);
    if (sym === null) {
      sym = this.resolveClassSymbol(objType);
    }
    if (sym === null) {
      this.presenceError("Class '" + objType.name + "' not found", has.span,
        'presence.missing-declaration', 'available exact class declaration',
        TypeChecker.typeName(objType), has.field, null);
      return TypeErrorType.INSTANCE;
    }

    if (has.field === null) {
      this.presenceError('Class presence tests require a literal declared-field name', has.key.span,
        'presence.class-key', 'literal declared-field name', TypeChecker.typeName(keyType), null, sym);
      return TypeErrorType.INSTANCE;
    }
    const field = findField(sym.fields, has.field);
    if (field === null) {
      this.presenceError("Field '" + has.field + "' not declared in class '" + objType.name + "'",
        has.span, 'presence.undeclared-field', 'declared field of ' + TypeChecker.typeName(objType),
        has.field, has.field, sym);
      return TypeErrorType.INSTANCE;
    }
    return TypeBoolean.INSTANCE;
  }

  private presenceError(message: string, span: Span, reason: string, expected: string,
                        actual: string, field: string | null,
                        declaration: ClassSymbol | null): void {
    const path = field === null ? [] : [new PathSegment(PathKind.FIELD, field)];
    let diagnostic = CompilerDiagnostic.error(DiagnosticCode.E4005, message, span.range())
      .withFacts(new DiagnosticFacts(reason, 'Object.hasOwn', expected, actual,
        ['Presence is distinct from null or undefined and does not narrow a field value; choose a supported receiver and string key, with a literal declared-field name for classes.'],
        path));
    const declarationRange = declaration === null ? null : this.bindingDeclarationRange(declaration);
    if (declarationRange !== null) {
      diagnostic = diagnostic.withNote('Receiver class declaration', declarationRange);
    }
    this.diagnostics.push(diagnostic);
  }

  // =======================================================================
  // Assignment expression
  // =======================================================================

  private checkAssignmentExpr(assign: AssignmentExpr): DealType {
    const target = assign.target;
    const compound = assign.operator !== AssignmentOperator.ASSIGN;
    const savedMode = this.assignmentTargetMode;
    this.assignmentTargetMode = !compound;
    const targetType = this.checkExpression(target);
    this.assignmentTargetMode = savedMode;

    let declaredTarget = targetType;
    if (compound) {
      this.assignmentReads.set(assign, targetType);
    }
    if (target instanceof IdentifierExpr) {
      const declared = this.declaredTypeOf(target.name);
      if (declared !== null && declared !== TypeErrorType.INSTANCE) {
        declaredTarget = declared;
        this.typeMap.set(target, declared);
      }
    }

    let readOnlyTarget = false;
    if (target instanceof IdentifierExpr) {
      const binding = this.resolveVisibleBinding(target.name);
      if (!(binding instanceof VariableSymbol)) {
        const declaration = binding === null ? null : this.nameResolver.declarationSpan(binding);
        this.mutationError(DiagnosticCode.E3017, 'Assignment requires a variable binding', target.span,
          'mutation.non-variable', 'assignment', 'mutable variable binding', target.name,
          declaration === null ? null : declaration.range());
        readOnlyTarget = true;
      } else if (binding.isConst) {
        this.mutationError(DiagnosticCode.E3017,
          "Cannot reassign const binding '" + target.name + "'", target.span,
          'mutation.const-reassignment', 'assignment', 'mutable variable binding',
          'const ' + target.name, binding.declarationRange);
        readOnlyTarget = true;
      }
    }
    let receiver: ExpressionNode | null = null;
    if (target instanceof MemberAccessExpr) {
      receiver = target.obj;
    } else if (target instanceof IndexExpr) {
      receiver = target.array;
    }
    const receiverBinding = receiver instanceof IdentifierExpr ? this.resolveVisibleBinding(receiver.name) : null;
    if (receiverBinding instanceof ModuleSymbol) {
      this.mutationError(DiagnosticCode.E3017, 'Imported exports are read-only', target.span,
        'mutation.import-readonly', 'assignment', 'locally mutable storage', 'imported export',
        receiverBinding.importSpan.range());
      readOnlyTarget = true;
    }
    if (target instanceof MemberAccessExpr && target.field === 'length') {
      const objectType = this.typeOf(target.obj);
      if (objectType instanceof TypeArray || objectType instanceof TypeString) {
        this.mutationError(DiagnosticCode.E3017, 'Length is read-only', target.span,
          'mutation.length-readonly', 'assignment', 'read-only length', TypeChecker.typeName(objectType), null);
        readOnlyTarget = true;
      }
    }

    if (receiver !== null) {
      const receiverType = this.typeOf(receiver);
      if (receiverType instanceof TypeArray && receiverType.readonly) {
        this.mutationError(DiagnosticCode.E3017, 'Readonly array cannot be mutated', target.span,
          'mutation.readonly-array', 'assignment', 'readonly array', TypeChecker.typeName(receiverType),
          receiver instanceof IdentifierExpr
            ? this.bindingDeclarationRange(this.resolveVisibleBinding(receiver.name)) : null);
        readOnlyTarget = true;
      }
    }
    if (target instanceof MemberAccessExpr) {
      const ownerType = this.typeOf(target.obj);
      const owner = ownerType instanceof TypeClass ? this.exactReceiverClassSymbol(target.obj, ownerType) : null;
      const field = owner === null ? null : findField(owner.fields, target.field);
      if (field !== null && field.readonly) {
        this.mutationError(DiagnosticCode.E3017, 'Readonly field cannot be assigned', target.span,
          'mutation.readonly-field', 'assignment', 'readonly field', target.field, field.span.range());
        readOnlyTarget = true;
      }
    }

    const savedExpected = this.expectedType;
    const savedContextualClass = this.contextualClassDecl;
    if (compound) {
      this.expectedType = null;
    } else if (declaredTarget !== null && declaredTarget !== TypeErrorType.INSTANCE) {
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
    let valueType = this.checkContextualReadPosition(assign.value);
    this.expectedType = savedExpected;
    this.contextualClassDecl = savedContextualClass;

    if (compound && valueType !== TypeErrorType.INSTANCE && targetType !== TypeErrorType.INSTANCE) {
      const valid = Types.equals(targetType, valueType)
        && (targetType instanceof TypeNumber
          || assign.operator === AssignmentOperator.ADD && targetType instanceof TypeString);
      if (!valid) {
        this.error(DiagnosticCode.E3010, "Invalid operand types for '" + assign.operator.text
          + "': " + TypeChecker.typeName(targetType) + ' and ' + TypeChecker.typeName(valueType),
          assign.span);
        return TypeErrorType.INSTANCE;
      }
      valueType = targetType;
    }
    if (valueType === TypeErrorType.INSTANCE || targetType === TypeErrorType.INSTANCE) {
      return TypeErrorType.INSTANCE;
    }

    const uncheckedTableFieldWrite = receiver !== null && this.typeOf(receiver) === TypeTable.INSTANCE;
    if (Types.resultOnly(valueType)) {
      this.voidDataError(DiagnosticCode.E3001, 'Result-only values cannot be assigned to storage',
        assign.value.span, assign.value, 'assignment.value');
    } else if (!uncheckedTableFieldWrite && !this.isAssignable(declaredTarget, valueType)
        && !this.reportClassProviderCrossing(declaredTarget, valueType, assign.span)) {
      const binding = target instanceof IdentifierExpr ? this.resolveVisibleBinding(target.name) : null;
      const annotation = binding instanceof VariableSymbol ? binding.declaredType : null;
      const diagnosticIndex = this.diagnostics.length;
      this.reportAssignabilityError(declaredTarget, valueType, assign.span, annotation);
      this.attachReadEvidence(diagnosticIndex, assign.value);
    }

    this.checkClassProvenance(this.declaredClassOf(target), declaredTarget,
      this.declaredClassOf(assign.value), valueType, assign.span);

    if (target instanceof IdentifierExpr) {
      this.recordAssignment(target.name, assign.span);
    }

    if (readOnlyTarget) {
      return TypeErrorType.INSTANCE;
    }
    this.invalidatePropertyNarrowing(assign.span, 'assignment');
    if (target instanceof IdentifierExpr && this.isAssignable(declaredTarget, valueType)) {
      const binding = this.resolveVisibleBinding(target.name);
      if (binding !== null) { this.narrowing.markAssigned(binding); }
      this.refineAssignedBinding(target.name, declaredTarget, valueType);
    }

    return valueType;
  }

  // =======================================================================
  // Assignment compatibility
  // =======================================================================

  private checkAssignment(targetType: DealType, exprType: DealType, span: Span,
                          annotation: TypeNode | null = null): void {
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
      this.reportAssignabilityError(targetType, exprType, span, annotation);
    }
  }

  private reportClassProviderCrossing(expected: DealType, actual: DealType, span: Span): boolean {
    if (!Types.crossesClassDeclarations(expected, actual)) {
      return false;
    }
    const expectedClass = TypeChecker.nonNullClassType(expected);
    const name = expectedClass instanceof TypeClass ? expectedClass.name : TypeChecker.typeName(expected);
    const actualClass = TypeChecker.nonNullClassType(actual);
    this.reportClassCrossing(name, expected, actual,
      expectedClass instanceof TypeClass ? this.resolveClassSymbol(expectedClass) : null,
      actualClass instanceof TypeClass ? this.resolveClassSymbol(actualClass) : null, span);
    return true;
  }

  private checkClassProvenance(targetDecl: ClassSymbol | null, targetType: DealType,
                               valueDecl: ClassSymbol | null, valueType: DealType, span: Span): void {
    const targetClass = TypeChecker.nonNullClassType(targetType);
    const valueClass = TypeChecker.nonNullClassType(valueType);
    if (!(targetClass instanceof TypeClass) || !(valueClass instanceof TypeClass)
        || !Types.equals(targetClass, valueClass)) {
      return;
    }
    if (targetDecl !== null && valueDecl !== null && targetDecl !== valueDecl) {
      this.reportClassCrossing(targetClass.name, targetType, valueType, targetDecl, valueDecl, span);
    }
  }

  private reportClassCrossing(name: string, expected: DealType, actual: DealType,
                              expectedDeclaration: ClassSymbol | null,
                              actualDeclaration: ClassSymbol | null, span: Span): void {
    let diagnostic = CompilerDiagnostic.error(DiagnosticCode.E3019,
      "Cannot assign class '" + name + "' across its distinct declarations of the same-named class", span.range())
      .withFacts(new DiagnosticFacts('type.class-provider', 'assignment.nominal',
        TypeChecker.typeName(expected), TypeChecker.typeName(actual),
        ['Use a value from the intended class declaration; equal names or fields do not retag nominal values.']));
    const expectedRange = expectedDeclaration === null ? null : expectedDeclaration.declarationRange;
    const actualRange = actualDeclaration === null ? null : actualDeclaration.declarationRange;
    if (expectedRange !== null) {
      diagnostic = diagnostic.withNote('Expected class declaration', expectedRange);
    }
    if (actualRange !== null) {
      diagnostic = diagnostic.withNote('Actual class declaration', actualRange);
    }
    this.diagnostics.push(diagnostic);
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

  private reportAssignabilityError(targetType: DealType, actualType: DealType, span: Span,
                                   annotation: TypeNode | null = null): void {
    if (targetType instanceof TypeFunc && actualType instanceof TypeFunc
        && TypeChecker.isReverseArity(actualType, targetType)) {
      this.error(DiagnosticCode.E5004,
        'Arity extension failed: actual function has more parameters ('
        + actualType.paramTypes.length + ') than target (' + targetType.paramTypes.length + ')', span);
    } else {
      this.error(DiagnosticCode.E3001,
        'Cannot assign ' + TypeChecker.typeName(actualType) + ' to ' + TypeChecker.typeName(targetType), span);
    }
    const guidance = TypeChecker.assignmentGuidance(targetType, actualType);
    const facts = new DiagnosticFacts('type.assignability', 'assignment',
      TypeChecker.typeName(targetType), TypeChecker.typeName(actualType), guidance)
      .withMismatch(TypeChecker.mismatchFact(targetType, actualType));
    const index = this.diagnostics.length - 1;
    let diagnostic = this.diagnostics[index].withFacts(facts);
    if (annotation !== null) {
      diagnostic = diagnostic.withNote('Expected binding annotation', annotation.span.range());
    }
    this.diagnostics[index] = diagnostic;
  }

  private static unknownReadGuidance(): string {
    return 'An expected type does not extract an unknown value; choose a checked assertion or supported binding narrowing. '
      + 'Direct typeof tests narrow undefined/boolean/number/string; nominal instanceof tests narrow to the selected class. '
      + 'typeof object/function does not infer a structural type. '
      + 'Presence alone does not distinguish a missing key from a present undefined value or narrow its type. '
      + 'See docs/spec-v1.6.md#narrowing-and-checked-assertions and #reading-and-writing-fields; schematic example: '
      + 'if (typeof value === "string") { consume(value); }. Choose the intended consumer contract explicitly.';
  }

  private attachReadEvidence(index: number, expression: ExpressionNode): void {
    if (index >= this.diagnostics.length) {
      return;
    }
    const lost = this.lostRefinementReads.get(expression);
    if (lost !== undefined) {
      const previous = TypeChecker.typeName(lost.previous);
      const diagnostic = this.diagnostics[index];
      this.diagnostics[index] = diagnostic.withNote('Earlier refinement to ' + previous
        + ' was invalidated by this ' + lost.operation
        + '; inspect or guard the current value again before use', lost.range)
        .withFacts(diagnostic.facts.withCause(new CauseContext('flow.refinement-invalidated',
          lost.operation, lost.range, previous)));
    }
    const receiver = expression instanceof MemberAccessExpr ? expression.obj
      : expression instanceof IndexExpr ? expression.array : null;
    if (receiver === null || !(this.typeMap.get(receiver) instanceof TypeTable)
        || !(this.typeMap.get(expression) instanceof TypeUnknown)) {
      return;
    }
    const diagnostic = this.diagnostics[index];
    const advice = diagnostic.facts.guidance.slice();
    const unknownGuidance = TypeChecker.unknownReadGuidance();
    if (!advice.includes(unknownGuidance)) {
      advice.push(unknownGuidance);
    }
    this.diagnostics[index] = diagnostic.withNote(
      'This raw Record read has type unknown. An expected type does not extract an unknown value; '
        + 'choose a checked assertion or supported binding narrowing. '
        + 'Presence alone does not distinguish a missing key from a present undefined value or narrow its type. ',
      expression.span.range()).withFacts(diagnostic.facts.withGuidance(advice));
  }

  private static assignmentGuidance(expected: DealType, actual: DealType): string[] {
    const advice: string[] = [];
    if (actual instanceof TypeUnknown) {
      advice.push(TypeChecker.unknownReadGuidance());
    }
    if (actual instanceof TypeNull || actual instanceof TypeUndefined || actual instanceof TypeNullable) {
      advice.push('Handle each remaining null/undefined member with an explicit guard or intentional fallback; presence alone does not narrow values. Do not invent a default or widen the declared contract implicitly.');
    }
    let targetBase = expected;
    let actualBase = actual;
    if (targetBase instanceof TypeNullable) targetBase = targetBase.inner;
    if (actualBase instanceof TypeNullable) actualBase = actualBase.inner;
    if (targetBase instanceof TypeArray && actualBase instanceof TypeArray) {
      advice.push(!targetBase.readonly && actualBase.readonly
        ? 'A readonly array view cannot become writable; retain readonly in the receiving contract or create an intentional mutable copy.'
        : 'Writable arrays are invariant in their element type. Choose a compatible readonly view for widening, or construct a fresh array under the intended element annotation; an assertion does not retag existing storage.');
    }
    if ((targetBase instanceof TypeClass && actualBase instanceof TypeTable)
        || (targetBase instanceof TypeTable && actualBase instanceof TypeClass)) {
      advice.push('Classes and Record<string, unknown> do not implicitly convert. Construct the intended target explicitly with its required fields; a checked assertion is not a conversion.');
    }
    if (targetBase instanceof TypeFunc && actualBase instanceof TypeFunc) {
      advice.push('Function compatibility requires matching async status, identical results and corresponding parameter types, with no more source parameters than target parameters. Choose an explicit wrapper if behavior must adapt.');
    }
    if (advice.length === 0) {
      advice.push('Supply a value compatible with the declared type; no coercion, placeholder or signature widening is inferred.');
    }
    return advice;
  }

  private static receiverReadGuidance(receiver: DealType): string[] {
    if (receiver instanceof TypeUnknown) {
      return ['An expected type does not extract an unknown value; choose a checked assertion or supported binding narrowing. Direct typeof tests narrow undefined/boolean/number/string; nominal instanceof tests narrow to the selected class. typeof object/function does not infer a structural type. Presence alone does not distinguish a missing key from a present undefined value or narrow its type. See docs/spec-v1.6.md#narrowing-and-checked-assertions and #reading-and-writing-fields; schematic example: if (typeof value === "string") { consume(value); }. Choose the intended consumer contract explicitly.'];
    }
    if (receiver instanceof TypeNullable || receiver instanceof TypeNull || receiver instanceof TypeUndefined) {
      return ['Establish a non-nullish receiver with a supported guard or choose optional chaining when skipped access is intended. Presence alone does not distinguish a missing key from a present undefined value or narrow its type. See docs/spec-v1.6.md#narrowing-and-checked-assertions and #nullish-coalescing-and-optional-chaining; schematic example: if (value !== null && value !== undefined) { consume(value); }. Choose the intended guard or skipped-access behavior explicitly. Guard each admitted nullish member; optional access deliberately adds undefined for skipped non-void results.'];
    }
    return ['Choose a receiver supporting this access; no conversion or replacement declaration is inferred.'];
  }

  private static builtinNamespaceMembers(namespace: string): string[] {
    if (namespace === 'console') return ['log', 'error'];
    if (namespace === 'Math') return ['floor', 'ceil', 'sqrt', 'abs', 'min', 'max', 'pow', 'round'];
    if (namespace === 'Number') return ['isFinite', 'isNaN'];
    if (namespace === 'Date') return ['now'];
    if (namespace === 'Array') return ['isArray', 'from'];
    if (namespace === 'Object') return ['keys', 'hasOwn'];
    if (namespace === 'JSON') return ['parse', 'stringify'];
    return [];
  }

  private withRawRecordReadEvidence(diagnostic: CompilerDiagnostic,
                                    expression: ExpressionNode): CompilerDiagnostic {
    if (!(this.typeMap.get(expression) instanceof TypeUnknown)) return diagnostic;
    let receiver: ExpressionNode | null = null;
    if (expression instanceof MemberAccessExpr) receiver = expression.obj;
    else if (expression instanceof IndexExpr) receiver = expression.array;
    if (receiver === null || !(this.typeMap.get(receiver) instanceof TypeTable)) return diagnostic;
    const note = 'This raw Record read has type unknown. An expected type does not extract an unknown value; choose a checked assertion or supported binding narrowing. Presence alone does not distinguish a missing key from a present undefined value or narrow its type. ';
    return diagnostic.withNote(note, expression.span.range());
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
    } else if (sym instanceof FunctionSymbol) {
      return sym.funcType;
    } else if (sym instanceof IntrinsicSymbol) {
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

  /** Observe existing lexical/import surfaces only; this never infers an edit or import. */
  private nameAlternatives(missing: string, call: CallExpr | null): NameContext {
    const candidates: NameCandidate[] = [];
    const seenNames: Set<string> = new Set<string>();
    let matchingCount = 0;
    for (let scope: SymbolTable | null = this.currentScope; scope !== null; scope = scope.parent()) {
      const entries = scope.symbols();
      const names = Array.from(entries.keys());
      for (let nameIndex = 0; nameIndex < names.length; nameIndex++) {
        const name = names[nameIndex];
        if (seenNames.has(name)) {
          continue;
        }
        seenNames.add(name);
        const symbol = this.resolveVisibleBinding(name);
        if (!(symbol instanceof VariableSymbol) && !(symbol instanceof FunctionSymbol)) {
          continue;
        }
        const distance = TypeChecker.nearbyNameDistance(missing, name);
        if (distance > 2) {
          continue;
        }
        const type = this.getDeclaredType(symbol);
        if (type === TypeErrorType.INSTANCE || type instanceof TypeVoid) {
          continue;
        }
        let valueType = type;
        if (call !== null) {
          if (!(type instanceof TypeFunc) || type.paramTypes.length !== call.args.length
              || type.isAsync !== (call === this.directAwaitCallee)) {
            continue;
          }
          let compatible = true;
          for (let i = 0; i < call.args.length; i++) {
            const argument = this.typeMap.get(call.args[i]);
            if (argument === undefined || argument === TypeErrorType.INSTANCE
                || !this.isAssignable(type.paramTypes[i], argument)) {
              compatible = false;
              break;
            }
          }
          if (!compatible) {
            continue;
          }
          valueType = type.returnType;
        }
        if (this.expectedType !== null && !this.isAssignable(this.expectedType, valueType)) {
          continue;
        }
        let visibleDepth = 0;
        for (let owner: SymbolTable | null = this.currentScope;
             owner !== null && owner.resolveLocal(name) !== symbol; owner = owner.parent()) {
          visibleDepth++;
        }
        candidates.push(new NameCandidate(name, type instanceof TypeFunc ? 'FUNCTION' : 'VALUE',
          TypeChecker.typeName(type), this.bindingDeclarationRange(symbol), distance, visibleDepth));
        matchingCount++;
      }
    }
    candidates.sort((a: NameCandidate, b: NameCandidate): number => {
      if (a.distance !== b.distance) return a.distance - b.distance;
      if (a.scopeDepth !== b.scopeDepth) return a.scopeDepth - b.scopeDepth;
      return a.name < b.name ? -1 : a.name > b.name ? 1 : 0;
    });
    const observations = this.lookupObservations(missing);
    return new NameContext(candidates.slice(0, Math.min(5, matchingCount)), matchingCount,
      matchingCount > 5, observations.slice(0, Math.min(32, observations.length)), observations.length);
  }

  private lookupObservations(missing: string): NameObservation[] {
    const found: NameObservation[] = [];
    const seen: Set<Symbol> = new Set<Symbol>();
    const visibleAliases: Set<string> = new Set<string>();
    for (let scope: SymbolTable | null = this.currentScope; scope !== null; scope = scope.parent()) {
      const declaration = scope.resolveLocal(missing);
      if (declaration !== null && !seen.has(declaration)
          && this.resolveVisibleBinding(missing) !== declaration) {
        seen.add(declaration);
        found.push(new NameObservation(missing, this.symbolKind(declaration), LookupStatus.DECLARED_LATER,
          this.bindingDeclarationRange(declaration)));
      }
      const entries = scope.symbols();
      const aliases = Array.from(entries.keys()).sort();
      for (let i = 0; i < aliases.length; i++) {
        const alias = aliases[i];
        if (visibleAliases.has(alias)) continue;
        visibleAliases.add(alias);
        const binding = this.resolveVisibleBinding(alias);
        if (!(binding instanceof ModuleSymbol) || !binding.exports.has(missing)) continue;
        const exported = binding.functionSymbols.get(missing);
        const classSymbol = binding.classSymbols.get(missing);
        const exportedType = binding.exports.get(missing);
        const range = exported !== undefined ? this.bindingDeclarationRange(exported)
          : classSymbol !== undefined ? this.bindingDeclarationRange(classSymbol)
          : binding.importSpan.range();
        found.push(new NameObservation(alias + '.' + missing,
          classSymbol !== undefined ? 'CLASS' : exportedType instanceof TypeFunc ? 'FUNCTION' : 'VALUE',
          LookupStatus.IMPORTED_MEMBER, range));
      }
    }
    for (const scope of this.scopeMap.values()) {
      const declaration = scope.resolveLocal(missing);
      if (declaration === null || seen.has(declaration)
          || this.resolveVisibleBinding(missing) === declaration) continue;
      seen.add(declaration);
      found.push(new NameObservation(missing, this.symbolKind(declaration), LookupStatus.OUT_OF_SCOPE,
        this.bindingDeclarationRange(declaration)));
    }
    if (found.length === 0) {
      found.push(new NameObservation(missing, 'UNRESOLVED',
        LookupStatus.NOT_FOUND_IN_LEXICAL_OR_IMPORTED_SURFACES, null));
    }
    found.sort((a: NameObservation, b: NameObservation): number => {
      if (a.status !== b.status) return a.status < b.status ? -1 : 1;
      const aRange = a.declarationRange;
      const bRange = b.declarationRange;
      const aFile = aRange === null ? '' : aRange.file;
      const bFile = bRange === null ? '' : bRange.file;
      if (aFile !== bFile) return aFile < bFile ? -1 : 1;
      const aOffset = aRange === null ? -1 : aRange.startScalarOffset;
      const bOffset = bRange === null ? -1 : bRange.startScalarOffset;
      if (aOffset !== bOffset) return aOffset - bOffset;
      if (a.name !== b.name) return a.name < b.name ? -1 : 1;
      return a.kind < b.kind ? -1 : a.kind > b.kind ? 1 : 0;
    });
    return found;
  }

  private bindingDeclarationRange(symbol: Symbol | null): DiagnosticRange | null {
    if (symbol === null) return null;
    if (symbol instanceof VariableSymbol && symbol.declarationRange !== null) { return symbol.declarationRange; }
    const span = this.nameResolver.declarationSpan(symbol);
    if (span !== null) return span.range();
    if (symbol instanceof ModuleSymbol) return symbol.importSpan.range();
    return null;
  }

  private symbolKind(symbol: Symbol): string {
    if (symbol instanceof ClassSymbol) return 'CLASS';
    if (symbol instanceof ModuleSymbol) return 'MODULE';
    if (symbol instanceof FunctionSymbol) return 'FUNCTION';
    return 'VALUE';
  }

  private static nearbyNameDistance(left: string, right: string): number {
    if (left.length > 64 || right.length > 64 || Math.abs(left.length - right.length) > 2) return 3;
    let previous: number[] = [];
    for (let j = 0; j <= right.length; j++) previous.push(j);
    for (let i = 1; i <= left.length; i++) {
      const next: number[] = [i];
      for (let j = 1; j <= right.length; j++) {
        const substitution = previous[j - 1] + (left.charAt(i - 1) === right.charAt(j - 1) ? 0 : 1);
        next.push(Math.min(previous[j] + 1, next[j - 1] + 1, substitution));
      }
      previous = next;
    }
    return previous[right.length];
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
    if (op === BinaryOp.REM) {
      return '%';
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
    if (op === BinaryOp.COALESCE) {
      return '??';
    }
    return '||';
  }

  private errorWithBuiltinFacts(code: DiagnosticCode, message: string, span: Span,
                                facts: DiagnosticFacts | null): void {
    const diagnostic = CompilerDiagnostic.error(code, message, span.range());
    this.diagnostics.push(facts === null ? diagnostic : diagnostic.withFacts(facts));
  }

  private receiverDirectOnlyError(span: Span, selected: string): void {
    const guidance = [
      'This selected builtin/receiver operation is not a first-class function value. '
        + 'If a callable value is intended, explicitly declare a wrapper with chosen '
        + 'parameter/result annotations and invoke the operation directly inside it; '
        + 'no wrapper signature or capture behavior is inferred. '
        + 'See docs/spec-v1.6.md#function-values-calls-and-wrappers.'
    ];
    const facts = new DiagnosticFacts('call.receiver-direct-only', 'call.form',
      'direct invocation', selected, guidance);
    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3001,
      'Receiver intrinsics support direct calls only', span.range()).withFacts(facts));
  }

  private builtinDirectOnlyError(span: Span, selected: string): void {
    const guidance = [
      'This selected builtin/receiver operation is not a first-class function value. '
        + 'If a callable value is intended, explicitly declare a wrapper with chosen '
        + 'parameter/result annotations and invoke the operation directly inside it; '
        + 'no wrapper signature or capture behavior is inferred. '
        + 'See docs/spec-v1.6.md#function-values-calls-and-wrappers.'
    ];
    const facts = new DiagnosticFacts('call.builtin-direct-only', 'call.form',
      'direct invocation', selected, guidance);
    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3001,
      'Builtin operations support direct calls only', span.range()).withFacts(facts));
  }

  private consoleUnsupportedMemberError(mae: MemberAccessExpr, field: string): void {
    const guidance = [
      'Supported console members: log, error. String(number) and Number(string) are '
        + 'direct conversions; receiver methods require a checked receiver.'
    ];
    const facts = new DiagnosticFacts('builtin.unsupported-member', 'member',
      'log, error', field, guidance).withLanguageDifference(
        new LanguageDifference('TYPESCRIPT', 'UNSUPPORTED_API', 'builtin-member'));
    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3003,
      "Builtin member 'console." + field + "' is unavailable; choose a supported operation",
      mae.span.range()).withFacts(facts));
  }

  private voidDataError(code: DiagnosticCode, message: string, span: Span,
                        producer: ExpressionNode, operation: string): void {
    const never = this.typeMap.get(producer) instanceof TypeNever;
    const result = never ? 'never' : 'void';
    const reason = result + '.data-use';
    if (never) {
      message = message.replace('Void', 'Never');
    }
    let facts = new DiagnosticFacts(reason, operation, 'data value', result, [never
      ? 'Use the never call as a statement or return body; it cannot produce data.'
      : 'Use the void call as a statement, or choose an intended data-producing expression; no result value or return-type change is inferred.']);
    let value = producer instanceof AwaitExpression ? producer.callee : producer;
    if (value instanceof OptionalChainExpr) value = value.expression;
    let declaration: FunctionDeclaration | null = null;
    if (value instanceof CallExpr) {
      const signature = this.typeMap.get(value.callee);
      if (signature instanceof TypeFunc) {
        facts = facts.withCall(this.callDiagnosticFacts(reason, value, signature, -1, 'data value', result).call);
        const symbol = this.calleeDeclarationOf(value);
        declaration = symbol === null ? null : symbol.declaration;
      }
    }
    let diagnostic = CompilerDiagnostic.error(code, message, span.range()).withFacts(facts);
    if (declaration !== null) {
      diagnostic = diagnostic.withNote((never ? 'Never' : 'Void') + ' producer result annotation',
        declaration.returnType.span.range());
    }
    this.diagnostics.push(diagnostic);
  }

  private callDiagnosticFacts(reason: string, call: CallExpr, signature: TypeFunc,
                              argumentIndex: number, expected: string,
                              actual: string): DiagnosticFacts {
    const declaration = this.calleeDeclarationOf(call);
    let callee = declaration === null ? '' : declaration.name();
    if (declaration === null && call.callee instanceof IdentifierExpr
        && this.resolveVisibleBinding(call.callee.name) instanceof IntrinsicSymbol) {
      callee = call.callee.name;
    } else if (declaration === null && call.callee instanceof MemberAccessExpr) {
      const member = call.callee as MemberAccessExpr;
      const objectType = this.typeMap.get(member.obj);
      if (objectType instanceof TypeArray && member.field !== 'concat') {
        // Frozen diagnostic naming excludes toSorted even though selection admits it.
        callee = member.field === 'toSorted' ? '' : 'Array.' + member.field;
      } else if (objectType instanceof TypeNumber && member.field === 'toFixed') {
        callee = 'Number.toFixed';
      } else if (objectType instanceof TypeString) {
        callee = 'String.' + member.field;
      } else if (member.obj instanceof IdentifierExpr && objectType instanceof TypeTable) {
        callee = member.obj.name + '.' + member.field;
      }
    }
    const source = declaration === null ? null : declaration.declaration;
    const parameterNode = declaration !== null && declaration.paramTypeNodes !== null
        && argumentIndex >= 0 && argumentIndex < declaration.paramTypeNodes.length
      ? declaration.paramTypeNodes[argumentIndex] : null;
    const parameter = source !== null && argumentIndex >= 0 && argumentIndex < source.params.length
      ? source.params[argumentIndex] : null;
    let guidance: string[];
    if (reason === 'call.async-requires-await') {
      guidance = ['Call this async function immediately under await inside an async body; async operations cannot be stored or returned as data.'];
    } else if (reason === 'call.async-optional-chain') {
      guidance = ['Async calls cannot use optional chains; guard the nullable callable explicitly, then await the direct call in an async body.'];
    } else {
      guidance = ["Match the selected callable's declared parameter count and types; no omitted value, coercion or signature change is inferred."];
    }
    const declarationRange = source === null
      ? declaration === null ? null : this.bindingDeclarationRange(declaration)
      : source.span.range();
    const parameterRange = parameterNode === null ? null : parameterNode.span.range();
    const context = new CallContext(callee, TypeChecker.signatureText(signature), declarationRange,
      argumentIndex, parameter === null ? '' : parameter.name, signature.paramTypes.length,
      call.args.length, parameterRange);
    return new DiagnosticFacts(reason, 'call', expected, actual, guidance, [], context);
  }

  private builtinCallFacts(call: CallExpr, signature: TypeFunc, argumentIndex: number,
                           expected: string, actual: string, expectedType: DealType | null,
                           actualType: DealType | null): DiagnosticFacts | null {
    let callee = '';
    let conversion = false;
    if (call.callee instanceof IdentifierExpr) {
      const id = call.callee as IdentifierExpr;
      if (id.name !== 'String' && id.name !== 'Number') {
        return null;
      }
      if (!(this.resolveVisibleBinding(id.name) instanceof IntrinsicSymbol)) {
        return null;
      }
      conversion = true;
      callee = id.name === 'String' ? 'String' : '';
    } else if (call.callee instanceof MemberAccessExpr) {
      const mae = call.callee as MemberAccessExpr;
      if (!(mae.obj instanceof IdentifierExpr)) {
        return null;
      }
      const namespace = mae.obj as IdentifierExpr;
      const selected = this.selectedIntrinsics.get(call);
      if (selected !== undefined && BuiltinNamespaceCall.resolve(namespace.name, mae.field) !== null) {
        callee = namespace.name + '.' + mae.field;
      } else {
        if (namespace.name !== 'console' || this.resolveVisibleBinding(namespace.name) !== null
            || (mae.field !== 'log' && mae.field !== 'error')) {
          return null;
        }
        callee = 'console.' + mae.field;
      }
    } else {
      return null;
    }
    const typed = expectedType !== null && actualType !== null;
    const reason = typed ? 'call.argument-type' : 'call.argument-count';
    const guidance = conversion ? [
      'DEAL supports String(value: number): string and Number(text: string): number only; '
        + 'these are not general JavaScript coercions. Choose the intended explicit '
        + 'conversion or guard.'
    ] : [
      "Match the selected callable's declared parameter count and types; no omitted value, "
        + 'coercion or signature change is inferred.'
    ];
    const context = new CallContext(callee, TypeChecker.signatureText(signature), null,
      argumentIndex, '', signature.paramTypes.length, call.args.length, null);
    const facts = new DiagnosticFacts(reason, 'call', expected, actual, guidance, [],
      context);
    return typed ? facts.withMismatch(TypeChecker.mismatchFact(
      expectedType as DealType, actualType as DealType)) : facts;
  }

  private static signatureText(signature: TypeFunc): string {
    const parameters: string[] = [];
    for (let i = 0; i < signature.paramTypes.length; i++) {
      parameters.push(TypeChecker.typeName(signature.paramTypes[i]));
    }
    return (signature.isAsync ? 'async ' : '') + '(' + parameters.join(', ') + ') => '
      + TypeChecker.typeName(signature.returnType);
  }

  private static mismatchFact(expected: DealType, actual: DealType): TypeMismatch {
    const path: TypeComponent[] = [];
    let exact = false;
    let rule = 'type.exact';
    while (true) {
      if (path.length === 32) {
        return new TypeMismatch('type.detail-limit', path, TypeChecker.typeName(expected),
          TypeChecker.typeName(actual), true);
      }
      if (expected instanceof TypeNullable) {
        if (actual instanceof TypeNullable) {
          if (exact || Types.equals(actual.inner, expected.inner)) {
            if (exact ? expected.admitsNull !== actual.admitsNull
              : actual.admitsNull && !expected.admitsNull) { rule = 'type.null-presence'; break; }
            if (exact ? expected.admitsUndefined !== actual.admitsUndefined
              : actual.admitsUndefined && !expected.admitsUndefined) { rule = 'type.undefined-presence'; break; }
          }
          path.push(new TypeComponent(TypeComponentKind.NULLABLE_INNER, -1));
          expected = expected.inner; actual = actual.inner; exact = true; continue;
        }
        if (!exact && actual instanceof TypeNull) { rule = 'type.null-presence'; break; }
        if (!exact && actual instanceof TypeUndefined) { rule = 'type.undefined-presence'; break; }
        if (!exact) {
          path.push(new TypeComponent(TypeComponentKind.NULLABLE_INNER, -1));
          expected = expected.inner; exact = true; continue;
        }
      }
      if (expected instanceof TypeArray && actual instanceof TypeArray) {
        path.push(new TypeComponent(TypeComponentKind.ARRAY_ELEMENT, -1));
        expected = expected.element; actual = actual.element; exact = true; continue;
      }
      if (expected instanceof TypeFunc && actual instanceof TypeFunc) {
        if (expected.isAsync !== actual.isAsync) { rule = 'type.function-async'; break; }
        if (!Types.equals(expected.returnType, actual.returnType)) {
          path.push(new TypeComponent(TypeComponentKind.FUNCTION_RESULT, -1));
          expected = expected.returnType; actual = actual.returnType; exact = true; continue;
        }
        if (exact ? expected.paramTypes.length !== actual.paramTypes.length
          : actual.paramTypes.length > expected.paramTypes.length) {
          rule = 'type.function-arity'; break;
        }
        let index = -1;
        for (let i = 0; i < actual.paramTypes.length; i++) {
          if (!Types.equals(expected.paramTypes[i], actual.paramTypes[i])) { index = i; break; }
        }
        if (index >= 0) {
          path.push(new TypeComponent(TypeComponentKind.FUNCTION_PARAMETER, index));
          expected = expected.paramTypes[index]; actual = actual.paramTypes[index]; exact = true; continue;
        }
      }
      rule = expected instanceof TypeClass && actual instanceof TypeClass ? 'type.nominal'
        : expected instanceof TypeVoid ? 'type.void-result' : 'type.exact';
      break;
    }
    return new TypeMismatch(rule, path, TypeChecker.typeName(expected), TypeChecker.typeName(actual), false);
  }

  static typeName(t: DealType | null, depth: number = 0): string {
    if (t === null) {
      return 'null';
    }
    if (depth >= 32) {
      return '<type truncated at depth 32>';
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
    if (t instanceof TypeNever) {
      return 'never';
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
      return t === TypeTable.STRING ? 'Record<string, string>' : 'Record<string, unknown>';
    }
    if (t instanceof TypeErrorType) {
      return '<error>';
    }
    if (t instanceof TypeArray) {
      const element = TypeChecker.typeName(t.element, depth + 1);
      return (t.readonly ? 'readonly ' : '')
        + (t.element instanceof TypeNullable || t.element instanceof TypeFunc ? '(' + element + ')' : element) + '[]';
    }
    if (t instanceof TypeNullable) {
      const inner = TypeChecker.typeName(t.inner, depth + 1);
      return (t.inner instanceof TypeFunc ? '(' + inner + ')' : inner)
        + (t.admitsNull ? ' | null' : '') + (t.admitsUndefined ? ' | undefined' : '');
    }
    if (t instanceof TypeClass) {
      return t.name;
    }
    if (t instanceof TypeFunc) {
      const parameters = t.paramTypes.map((param: DealType) => TypeChecker.typeName(param, depth + 1));
      return (t.isAsync ? 'async ' : '') + '(' + parameters.join(', ') + ') => '
        + TypeChecker.typeName(t.returnType, depth + 1);
    }
    return '<error>';
  }

  private error(code: DiagnosticCode, message: string, span: Span): void {
    const diagnostic = CompilerDiagnostic.error(code, message, span.range());
    if (code === DiagnosticCode.E3002) {
      const facts = new DiagnosticFacts('context.required', 'inference',
        'explicit contextual type', 'no usable contextual type', [
          'For an empty array, annotate the intended element type; for an object, supply the intended class or Record construction context. '
            + 'See docs/spec-v1.6.md#inference-rules, #array-literals and #record-type-and-semantics; '
            + 'schematic examples: `let values: number[] = [];` and `let fields: Record<string, unknown> = {};`. '
            + 'These annotations are alternatives requiring explicit intent, not inferred types or authorized edits.'
        ]);
      this.diagnostics.push(diagnostic.withFacts(facts));
    } else {
      this.diagnostics.push(diagnostic);
    }
  }
}

class JsonSchemaWork {
  readonly type: DealType;
  readonly path: PathSegment[];
  readonly declaration: Span | null;

  constructor(type: DealType, path: PathSegment[], declaration: Span | null) {
    this.type = type;
    this.path = path;
    this.declaration = declaration;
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
