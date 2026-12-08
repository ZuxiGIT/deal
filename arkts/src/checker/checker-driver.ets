// Checker driver — the frontend pipeline (lex → parse → resolve → check) plus
// a hardcoded stdlib module resolver for the six spec-listed modules. The JVM
// resolves the same surfaces by parsing their .d.deal declarations; these
// hardcoded maps are byte-identical to those signatures.

import { ProgramNode, ExpressionNode, StatementNode, InstanceofExpr } from '../ast/nodes';
import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import {
  DealType, TypeBoolean, TypeNumber, TypeString, TypeTable, TypeUnknown, TypeVoid, TypeNever,
  TypeFunc, TypeNullable, TypeNull, TypeUndefined, TypeClass, Types
} from '../types/types';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { CheckResult } from './check-result';
import { ModuleResolver, ModuleNotFoundException } from './module-resolver';
import { NameResolver } from './name-resolver';
import { ClassSymbol, FunctionSymbol, SymbolTable } from './symbols';
import { TypeChecker } from './type-checker';
import { ModuleClassification } from './name-resolver';
import { CanonicalModuleIdentity } from '../identity/identity';
import {
  TypeNode, NamedType, ArrayTypeNode, NullableType, ExportDeclaration,
  ClassDeclaration, FunctionDeclaration, ClassField, FunctionTypeNode
} from '../ast/nodes';
import {
  CanonicalClassIdentity, ModuleIdentityExternal
} from '../identity/identity';

function fn(paramTypes: DealType[], returnType: DealType): TypeFunc {
  return new TypeFunc(paramTypes, returnType, false);
}

export class StdlibStubResolver implements ModuleResolver {
  private modules: Map<string, Map<string, DealType>> = new Map<string, Map<string, DealType>>();

  constructor() {
    this.modules.set('std/console', new Map<string, DealType>([
      ['log', fn([TypeString.INSTANCE], TypeVoid.INSTANCE)],
      ['error', fn([TypeString.INSTANCE], TypeVoid.INSTANCE)]
    ]));
    this.modules.set('std/json', new Map<string, DealType>([
      ['stringify', fn([TypeUnknown.INSTANCE], new TypeNullable(TypeString.INSTANCE, false, true))],
      ['parse', fn([TypeString.INSTANCE], TypeTable.INSTANCE)]
    ]));
    this.modules.set('std/math', new Map<string, DealType>([
      ['floor', fn([TypeNumber.INSTANCE], TypeNumber.INSTANCE)],
      ['ceil', fn([TypeNumber.INSTANCE], TypeNumber.INSTANCE)],
      ['sqrt', fn([TypeNumber.INSTANCE], TypeNumber.INSTANCE)],
      ['absNumber', fn([TypeNumber.INSTANCE], TypeNumber.INSTANCE)]
    ]));
    this.modules.set('std/string', new Map<string, DealType>([
      ['length', fn([TypeString.INSTANCE], TypeNumber.INSTANCE)],
      ['substring', fn([TypeString.INSTANCE, TypeNumber.INSTANCE, TypeNumber.INSTANCE], TypeString.INSTANCE)],
      ['contains', fn([TypeString.INSTANCE, TypeString.INSTANCE], TypeBoolean.INSTANCE)],
      ['startsWith', fn([TypeString.INSTANCE, TypeString.INSTANCE], TypeBoolean.INSTANCE)],
      ['endsWith', fn([TypeString.INSTANCE, TypeString.INSTANCE], TypeBoolean.INSTANCE)],
      ['replace', fn([TypeString.INSTANCE, TypeString.INSTANCE, TypeString.INSTANCE], TypeString.INSTANCE)],
      ['split', fn([TypeString.INSTANCE, TypeString.INSTANCE], Types.array(TypeString.INSTANCE))],
      ['trim', fn([TypeString.INSTANCE], TypeString.INSTANCE)]
    ]));
    this.modules.set('std/table', new Map<string, DealType>([
      ['keys', fn([TypeTable.INSTANCE], Types.array(TypeString.INSTANCE))]
    ]));
    this.modules.set('std/time', new Map<string, DealType>([
      ['nowMillis', fn([], TypeNumber.INSTANCE)]
    ]));
  }

  resolveModule(modulePath: string, importingModule: string,
                modulesInProgress: Set<string>): Map<string, DealType> {
    const m = this.modules.get(modulePath);
    if (m === undefined) {
      throw new ModuleNotFoundException("module not found: '" + modulePath + "'");
    }
    return new Map<string, DealType>(m);
  }

  resolveModuleClassSymbols(modulePath: string, importingModule: string,
                            modulesInProgress: Set<string>): Map<string, ClassSymbol> {
    return new Map<string, ClassSymbol>();
  }

  resolveModuleFunctionSymbols(modulePath: string, importingModule: string,
                               modulesInProgress: Set<string>): Map<string, FunctionSymbol> {
    return new Map<string, FunctionSymbol>();
  }

  resolveTypeNodeClassSymbolInModule(typeNode: TypeNode, modulePath: string,
                                     importingModule: string): ClassSymbol | null {
    return null;
  }

  resolveClassSymbol(className: string, modulePath: string,
                     importingModule: string): ClassSymbol | null {
    return null;
  }

  resolveClassSymbolByIdentity(className: string, declaringModule: CanonicalModuleIdentity,
                               importingModule: string): ClassSymbol | null {
    return null;
  }

  isFunctionExportedFromModule(declaringModule: CanonicalModuleIdentity, functionName: string,
                               importingModule: string): boolean {
    return false;
  }

  resolveTypeNodeInModule(typeNode: TypeNode, modulePath: string,
                          importingModule: string): DealType | null {
    return null;
  }
}

function syntaxFailure(diagnostics: CompilerDiagnostic[]): CheckResult {
  return new CheckResult(new Map<ExpressionNode, DealType>(), new SymbolTable(null),
    new Map<StatementNode, SymbolTable>(), diagnostics, new Map<ClassDeclaration, SymbolTable>(),
    new Map<ExpressionNode, ClassDeclaration>(), new Map<ExpressionNode, ClassSymbol>(),
    new Set<ExpressionNode>(), new Map<InstanceofExpr, TypeClass>());
}

// Runs the full frontend: lex → parse → resolve → check. Returns the checker's
// result (typeMap + diagnostics) for a single source module.
export function checkSource(source: string, file: string): CheckResult {
  const lexer = new Lexer(source, file);
  const lexResult = lexer.tokenize();
  const parser = new Parser(lexResult.tokens, file, lexResult.directiveEvents);
  const parseResult = parser.parse();
  const diagnostics = lexResult.diagnostics.concat(parseResult.diagnostics);
  if (diagnostics.length > 0) { return syntaxFailure(diagnostics); }
  return checkProgram(parseResult.program, file);
}

// Resolves and checks an already-parsed program in place: the caller keeps
// the same AST nodes, so the checker's typeMap keys are the caller's nodes.
export function checkProgram(program: ProgramNode, file: string): CheckResult {
  const resolver = new NameResolver(file, new StdlibStubResolver(), null, null);
  const symbols = resolver.resolve(program);
  return TypeChecker.check(file, symbols, resolver, program);
}

// Checks one source with the embedding's host capability declarations as the
// import surface ({moduleName: declSource} JSON): capability-module imports
// resolve against the declared exports exactly like the compile lane's
// externals, so the gate only reports real diagnostics.
export function checkSourceWithHostDecls(source: string, file: string,
                                         hostDeclsJson: string): CheckResult {
  const parsed = JSON.parse(hostDeclsJson) as Record<string, string>;
  const decls = new Map<string, string>();
  const modulePaths = Object.keys(parsed);
  for (let i = 0; i < modulePaths.length; i++) {
    decls.set(modulePaths[i], parsed[modulePaths[i]]);
  }
  const lexer = new Lexer(source, file);
  const lexResult = lexer.tokenize();
  const parser = new Parser(lexResult.tokens, file, lexResult.directiveEvents);
  const parseResult = parser.parse();
  const diagnostics = lexResult.diagnostics.concat(parseResult.diagnostics);
  if (diagnostics.length > 0) { return syntaxFailure(diagnostics); }
  const resolver = new NameResolver(file, new HostDeclModuleResolver(decls), null, null);
  const symbols = resolver.resolve(parseResult.program);
  return TypeChecker.check(file, symbols, resolver, parseResult.program);
}

// Resolves and checks an already-parsed program under one module identity:
// the module wiring path ('main') plus the canonical classification closure
// the class identities and descriptors resolve through.
export function checkProgramIdentified(program: ProgramNode, file: string,
                                       modulePath: string,
                                       classification: ModuleClassification): CheckResult {
  const resolver = new NameResolver(modulePath, new StdlibStubResolver(), null,
    classification);
  const symbols = resolver.resolve(program);
  return TypeChecker.check(modulePath, symbols, resolver, program);
}

// HostDeclModuleResolver — the check gate's capability-module surface: the
// host declarations ({moduleName: declSource}) an embedding registers for its
// capability modules. Serves the declared exports (functions + classes) beside
// the stdlib stub, so a candidate importing a capability module resolves
// exactly like the full compile lane's externals do.
export class HostDeclModuleResolver implements ModuleResolver {
  private readonly stdlib: StdlibStubResolver = new StdlibStubResolver();
  private readonly modules = new Map<string, Map<string, DealType>>();
  private readonly moduleFunctions = new Map<string, Map<string, FunctionSymbol>>();
  private readonly moduleClasses = new Map<string, Map<string, ClassSymbol>>();

  constructor(hostDecls: Map<string, string>) {
    hostDecls.forEach((declSource: string, modulePath: string) => {
      this.indexDecl(modulePath, declSource);
    });
  }

  private indexDecl(modulePath: string, declSource: string): void {
    const types = new Map<string, DealType>();
    const functions = new Map<string, FunctionSymbol>();
    const classes = new Map<string, ClassSymbol>();
    const lexer = new Lexer(declSource, modulePath + '.d.deal');
    const lexResult = lexer.tokenize();
    const parser = new Parser(lexResult.tokens, modulePath + '.d.deal',
      lexResult.directiveEvents);
    const parseResult = parser.parse();
    for (let i = 0; i < parseResult.program.statements.length; i++) {
      const stmt = parseResult.program.statements[i];
      if (!(stmt instanceof ExportDeclaration)) {
        continue;
      }
      const declared = (stmt as ExportDeclaration).declaration;
      if (declared instanceof ClassDeclaration) {
        const cd = declared as ClassDeclaration;
        const fields: ClassField[] = [];
        for (let j = 0; j < cd.fields.length; j++) {
          fields.push(new ClassField(cd.fields[j].span, cd.fields[j].name,
            cd.fields[j].optional, cd.fields[j].nullable, cd.fields[j].type, cd.fields[j].readonly));
        }
        const symbol = new ClassSymbol(cd.name, fields, modulePath,
          HostDeclModuleResolver.externalIdentity(modulePath, cd.name), cd.span.range());
        classes.set(cd.name, symbol);
        types.set(cd.name, Types.classType(cd.name, symbol.identity, modulePath));
      }
    }
    for (let i = 0; i < parseResult.program.statements.length; i++) {
      const stmt = parseResult.program.statements[i];
      if (!(stmt instanceof ExportDeclaration)) {
        continue;
      }
      const declared = (stmt as ExportDeclaration).declaration;
      if (declared instanceof FunctionDeclaration) {
        const fd = declared as FunctionDeclaration;
        const paramTypes: DealType[] = [];
        for (let j = 0; j < fd.params.length; j++) {
          paramTypes.push(HostDeclModuleResolver.resolveDeclType(fd.params[j].type,
            classes));
        }
        const returnType = HostDeclModuleResolver.resolveDeclType(fd.returnType, classes);
        const funcType = new TypeFunc(paramTypes, returnType, fd.isAsync);
        types.set(fd.name, funcType);
        functions.set(fd.name, new FunctionSymbol(fd.name, funcType, null, null));
      }
    }
    this.modules.set(modulePath, types);
    this.moduleFunctions.set(modulePath, functions);
    this.moduleClasses.set(modulePath, classes);
  }

  static externalIdentity(modulePath: string, name: string): CanonicalClassIdentity {
    const external = new ModuleIdentityExternal(modulePath);
    return new CanonicalClassIdentity(external, name);
  }

  static resolveDeclType(typeNode: TypeNode | null,
                         classes: Map<string, ClassSymbol>): DealType {
    if (typeNode === null) {
      return TypeUnknown.INSTANCE;
    }
    if (typeNode instanceof NamedType) {
      const name = (typeNode as NamedType).name;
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
      if (name === 'Record<string, string>') {
        return TypeTable.STRING;
      }
      if (name === 'unknown') {
        return TypeUnknown.INSTANCE;
      }
      if (name === 'undefined') {
        return TypeUndefined.INSTANCE;
      }
      if (name === 'void') {
        return TypeVoid.INSTANCE;
      }
      if (name === 'never') {
        return TypeNever.INSTANCE;
      }
      const symbol = classes.get(name);
      if (symbol !== undefined) {
        return Types.classType(name, symbol.identity, symbol.modulePath);
      }
      return TypeUnknown.INSTANCE;
    }
    if (typeNode instanceof FunctionTypeNode) {
      const parameters: DealType[] = [];
      for (const parameter of typeNode.params) {
        parameters.push(HostDeclModuleResolver.resolveDeclType(parameter.type, classes));
      }
      return new TypeFunc(parameters,
        HostDeclModuleResolver.resolveDeclType(typeNode.returnType, classes), typeNode.isAsync);
    }
    if (typeNode instanceof ArrayTypeNode) {
      return Types.array(HostDeclModuleResolver.resolveDeclType(
        (typeNode as ArrayTypeNode).elementType, classes), typeNode.readonly);
    }
    if (typeNode instanceof NullableType) {
      return new TypeNullable(HostDeclModuleResolver.resolveDeclType(
        (typeNode as NullableType).innerType, classes), false, true);
    }
    return TypeUnknown.INSTANCE;
  }

  resolveModule(modulePath: string, importingModule: string,
                modulesInProgress: Set<string>): Map<string, DealType> {
    if (modulePath.startsWith('std/')) {
      return this.stdlib.resolveModule(modulePath, importingModule, modulesInProgress);
    }
    const m = this.modules.get(modulePath);
    if (m === undefined) {
      throw new ModuleNotFoundException("module not found: '" + modulePath + "'");
    }
    return new Map<string, DealType>(m);
  }

  resolveModuleClassSymbols(modulePath: string, importingModule: string,
                            modulesInProgress: Set<string>): Map<string, ClassSymbol> {
    const m = this.moduleClasses.get(modulePath);
    return m === undefined ? new Map<string, ClassSymbol>() : new Map<string, ClassSymbol>(m);
  }

  resolveModuleFunctionSymbols(modulePath: string, importingModule: string,
                               modulesInProgress: Set<string>): Map<string, FunctionSymbol> {
    const m = this.moduleFunctions.get(modulePath);
    return m === undefined ? new Map<string, FunctionSymbol>() : new Map<string, FunctionSymbol>(m);
  }

  resolveTypeNodeClassSymbolInModule(typeNode: TypeNode, modulePath: string,
                                     importingModule: string): ClassSymbol | null {
    const classes = this.moduleClasses.get(modulePath);
    if (classes === undefined) {
      return null;
    }
    if (typeNode instanceof NamedType) {
      const symbol = classes.get((typeNode as NamedType).name);
      return symbol === undefined ? null : symbol;
    }
    return null;
  }

  resolveClassSymbol(className: string, modulePath: string,
                     importingModule: string): ClassSymbol | null {
    const classes = this.moduleClasses.get(modulePath);
    if (classes === undefined) {
      return null;
    }
    const symbol = classes.get(className);
    return symbol === undefined ? null : symbol;
  }

  resolveClassSymbolByIdentity(className: string, declaringModule: CanonicalModuleIdentity,
                               importingModule: string): ClassSymbol | null {
    let found: ClassSymbol | null = null;
    this.moduleClasses.forEach((classes: Map<string, ClassSymbol>) => {
      const symbol = classes.get(className);
      if (symbol !== undefined && symbol.identity.moduleIdentity.kind
          === declaringModule.kind) {
        found = symbol;
      }
    });
    return found;
  }

  isFunctionExportedFromModule(declaringModule: CanonicalModuleIdentity, functionName: string,
                               importingModule: string): boolean {
    let found = false;
    this.moduleFunctions.forEach((functions: Map<string, FunctionSymbol>,
      modulePath: string) => {
      if (found) {
        return;
      }
      if (modulePath.length > 0
          && functions.has(functionName)
          && declaringModule instanceof ModuleIdentityExternal
          && (declaringModule as ModuleIdentityExternal).rawImportSpecifier
            === modulePath) {
        found = true;
      }
    });
    return found;
  }

  resolveTypeNodeInModule(typeNode: TypeNode, modulePath: string,
                          importingModule: string): DealType | null {
    const classes = this.moduleClasses.get(modulePath);
    if (classes === undefined) {
      return null;
    }
    return HostDeclModuleResolver.resolveDeclType(typeNode, classes);
  }
}
