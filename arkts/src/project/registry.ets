// ModuleRegistry — the multi-module compile registry: parses every module of
// one project, resolves imports across implementation modules and the pinned
// stdlib catalog, checks modules lazily in dependency order, and publishes
// their checked export surfaces (types, class symbols, function symbols).

import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import {
  ProgramNode, ExportDeclaration, FunctionDeclaration, ClassDeclaration, StatementNode,
  TypeNode, Span
} from '../ast/nodes';
import {
  DealType, TypeFunc, TypeClass, Types
} from '../types/types';
import { CheckResult } from '../checker/check-result';
import { checkProgramIdentified } from '../checker/checker-driver';
import { NameResolver, ModuleClassification } from '../checker/name-resolver';
import { ModuleResolver } from '../checker/module-resolver';
import { ClassSymbol, FunctionSymbol, Symbol, SymbolTable } from '../checker/symbols';
import {
  CanonicalClassIdentity, CanonicalModuleIdentity, ModuleIdentityBuiltin,
  ModuleIdentityProject, ProjectModuleIdentity
} from '../identity/identity';
import { TypeChecker } from '../checker/type-checker';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';

export class ProjectModuleInput {
  readonly path: string;
  readonly source: string;
  readonly sourceFile: string;

  constructor(path: string, source: string, sourceFile: string) {
    this.path = path;
    this.source = source;
    this.sourceFile = sourceFile.length > 0 ? sourceFile : 'src/' + path.replace(/\./g, '/') + '.deal';
  }
}

export class ModuleRegistry implements ModuleResolver {
  private readonly modules: Map<string, ProjectModuleInput> = new Map<string, ProjectModuleInput>();
  private readonly parsed: Map<string, ProgramNode> = new Map<string, ProgramNode>();
  private readonly checked: Map<string, CheckResult> = new Map<string, CheckResult>();
  private readonly exportTypes: Map<string, Map<string, DealType>> =
    new Map<string, Map<string, DealType>>();
  private readonly exportClasses: Map<string, Map<string, ClassSymbol>> =
    new Map<string, Map<string, ClassSymbol>>();
  private readonly exportFunctions: Map<string, Map<string, FunctionSymbol>> =
    new Map<string, Map<string, FunctionSymbol>>();
  private readonly checking: Set<string> = new Set<string>();
  private readonly moduleRootText: string;
  private readonly stdlibResolver: ModuleResolver;

  constructor(modules: ProjectModuleInput[], moduleRootText: string,
              stdlibResolver: ModuleResolver) {
    this.moduleRootText = moduleRootText;
    this.stdlibResolver = stdlibResolver;
    for (let i = 0; i < modules.length; i++) {
      if (modules[i].path.length === 0) {
        throw new Error('module path must not be empty');
      }
      this.modules.set(modules[i].path, modules[i]);
    }
  }

  modulePaths(): string[] {
    const paths: string[] = [];
    this.modules.forEach((input: ProjectModuleInput, path: string) => {
      paths.push(path);
    });
    return paths;
  }

  sourceOf(path: string): string {
    const input = this.modules.get(path);
    if (input === undefined) {
      throw new Error('unknown module ' + path);
    }
    return input.source;
  }

  sourceFileOf(path: string): string {
    const input = this.modules.get(path);
    return input === undefined ? 'src/' + path.replace(/\./g, '/') + '.deal'
      : input.sourceFile;
  }

  // ---------------------------------------------------------------------------
  // Import resolution
  // ---------------------------------------------------------------------------

  private resolveSpecifier(raw: string, importingModule: string): string | null {
    let spec = raw;
    if (spec.startsWith('./')) {
      spec = spec.substring(2);
    }
    if (spec.endsWith('.deal')) {
      spec = spec.substring(0, spec.length - '.deal'.length);
    }
    const path = spec.replace(/\//g, '.');
    return this.modules.has(path) ? path : null;
  }

  private isStdlibSpecifier(raw: string): boolean {
    return raw.startsWith('std/');
  }

  // ---------------------------------------------------------------------------
  // Lazy check
  // ---------------------------------------------------------------------------

  private classificationOf(modulePath: string): ModuleClassification {
    const fileOf = this.sourceFileOf(modulePath);
    const projectIdentity = new ProjectModuleIdentity(this.moduleRootText, '',
      [fileOf.substring(fileOf.lastIndexOf('/') + 1)]);
    return (path: string): CanonicalModuleIdentity | null => {
      if (path.length === 0) {
        return ModuleIdentityBuiltin.INSTANCE;
      }
      if (path === modulePath) {
        return new ModuleIdentityProject(projectIdentity);
      }
      return null;
    };
  }

  private requireChecked(modulePath: string): CheckResult {
    const existing = this.checked.get(modulePath);
    if (existing !== undefined) {
      return existing;
    }
    if (this.checking.has(modulePath)) {
      throw new Error('import cycle over ' + modulePath + ' (the multi-module slice '
        + 'is acyclic; cyclic policies stay on the TeaVM lane)');
    }
    this.checking.add(modulePath);
    try {
      const input = this.modules.get(modulePath);
      if (input === undefined) {
        throw new Error('unknown module ' + modulePath);
      }
      const lexer = new Lexer(input.source, this.sourceFileOf(modulePath));
      const lexResult = lexer.tokenize();
      const parser = new Parser(lexResult.tokens, this.sourceFileOf(modulePath),
        lexResult.directiveEvents);
      const parseResult = parser.parse();
      if (parseResult.diagnostics.length > 0) {
        throw new CheckFailed(modulePath, parseResult.diagnostics);
      }
      this.parsed.set(modulePath, parseResult.program);
      const resolver = new NameResolver(modulePath, this, null,
        this.classificationOf(modulePath));
      const symbols = resolver.resolve(parseResult.program);
      const result = TypeChecker.check(modulePath, symbols, resolver, parseResult.program);
      this.checked.set(modulePath, result);
      this.indexExports(modulePath, parseResult.program, symbols);
      return result;
    } finally {
      this.checking.delete(modulePath);
    }
  }

  checkModule(modulePath: string): CheckResult {
    return this.requireChecked(modulePath);
  }

  checkedOrder(): string[] {
    const ordered: string[] = [];
    this.checked.forEach((result: CheckResult, path: string) => {
      ordered.push(path);
    });
    return ordered;
  }

  checkedResultOf(modulePath: string): CheckResult {
    const result = this.checked.get(modulePath);
    if (result === undefined) {
      throw new Error('module ' + modulePath + ' was not checked');
    }
    return result;
  }

  programOf(modulePath: string): ProgramNode {
    const program = this.parsed.get(modulePath);
    if (program === undefined) {
      throw new Error('module ' + modulePath + ' was not parsed');
    }
    return program;
  }

  private indexExports(modulePath: string, program: ProgramNode,
                       symbols: SymbolTable): void {
    const types = new Map<string, DealType>();
    const classes = new Map<string, ClassSymbol>();
    const functions = new Map<string, FunctionSymbol>();
    for (let i = 0; i < program.statements.length; i++) {
      const stmt = program.statements[i];
      if (!(stmt instanceof ExportDeclaration)) {
        continue;
      }
      const declared = (stmt as ExportDeclaration).declaration;
      if (declared instanceof FunctionDeclaration) {
        const fn = declared as FunctionDeclaration;
        const symbol = symbols.resolve(fn.name);
        if (symbol instanceof FunctionSymbol) {
          types.set(fn.name, (symbol as FunctionSymbol).funcType);
          functions.set(fn.name, symbol as FunctionSymbol);
        }
      } else if (declared instanceof ClassDeclaration) {
        const cd = declared as ClassDeclaration;
        const symbol = symbols.resolve(cd.name);
        if (symbol instanceof ClassSymbol) {
          const cls = symbol as ClassSymbol;
          types.set(cd.name, cls.classType());
          classes.set(cd.name, cls);
        }
      }
    }
    this.exportTypes.set(modulePath, types);
    this.exportClasses.set(modulePath, classes);
    this.exportFunctions.set(modulePath, functions);
  }

  exportTypesOf(modulePath: string): Map<string, DealType> {
    this.requireChecked(modulePath);
    const map = this.exportTypes.get(modulePath);
    return map === undefined ? new Map<string, DealType>() : map;
  }

  // The declared-parameter index of one module: exported function name ->
  // parameter type-annotation spans in declaration order (null for an
  // unannotated parameter), plus the generated @jsonable helper entries.
  declaredParameterIndex(modulePath: string): Map<string, (Span | null)[]> {
    this.requireChecked(modulePath);
    const program = this.parsed.get(modulePath);
    const byName = new Map<string, (Span | null)[]>();
    if (program === undefined) {
      return byName;
    }
    for (let i = 0; i < program.statements.length; i++) {
      let statement = program.statements[i];
      if (statement instanceof ExportDeclaration) {
        statement = (statement as ExportDeclaration).declaration;
      }
      if (statement instanceof FunctionDeclaration) {
        const fn = statement as FunctionDeclaration;
        const spans: (Span | null)[] = [];
        for (let j = 0; j < fn.params.length; j++) {
          spans.push(fn.params[j].type === null ? null : fn.params[j].type.span);
        }
        byName.set(fn.name, spans);
      } else if (statement instanceof ClassDeclaration
          && (statement as ClassDeclaration).isJsonable()) {
        const cd = statement as ClassDeclaration;
        byName.set(cd.name + '$fromJson', [cd.span]);
        byName.set(cd.name + '$toJson', [cd.span]);
      }
    }
    return byName;
  }

  // ---------------------------------------------------------------------------
  // ModuleResolver (the checker's import surface)
  // ---------------------------------------------------------------------------

  resolveModule(modulePath: string, importingModule: string,
                modulesInProgress: Set<string>): Map<string, DealType> {
    if (this.isStdlibSpecifier(modulePath)) {
      return this.stdlibResolver.resolveModule(modulePath, importingModule,
        modulesInProgress);
    }
    const resolved = this.resolveSpecifier(modulePath, importingModule);
    if (resolved === null) {
      throw new Error('module-not-found: ' + modulePath);
    }
    return this.exportTypesOf(resolved);
  }

  resolveModuleClassSymbols(modulePath: string, importingModule: string,
                            modulesInProgress: Set<string>): Map<string, ClassSymbol> {
    if (this.isStdlibSpecifier(modulePath)) {
      return this.stdlibResolver.resolveModuleClassSymbols(modulePath, importingModule,
        modulesInProgress);
    }
    const resolved = this.resolveSpecifier(modulePath, importingModule);
    if (resolved === null) {
      throw new Error('module-not-found: ' + modulePath);
    }
    this.requireChecked(resolved);
    const map = this.exportClasses.get(resolved);
    return map === undefined ? new Map<string, ClassSymbol>() : map;
  }

  resolveModuleFunctionSymbols(modulePath: string, importingModule: string,
                               modulesInProgress: Set<string>): Map<string, FunctionSymbol> {
    if (this.isStdlibSpecifier(modulePath)) {
      return this.stdlibResolver.resolveModuleFunctionSymbols(modulePath, importingModule,
        modulesInProgress);
    }
    const resolved = this.resolveSpecifier(modulePath, importingModule);
    if (resolved === null) {
      throw new Error('module-not-found: ' + modulePath);
    }
    this.requireChecked(resolved);
    const map = this.exportFunctions.get(resolved);
    return map === undefined ? new Map<string, FunctionSymbol>() : map;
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

export class CheckFailed extends Error {
  readonly modulePath: string;
  readonly diagnostics: CompilerDiagnostic[];

  constructor(modulePath: string, diagnostics: CompilerDiagnostic[]) {
    super('check failed for ' + modulePath);
    this.modulePath = modulePath;
    this.diagnostics = diagnostics.slice();
  }
}
