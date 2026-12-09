// ModuleRegistry — the multi-module compile registry: parses every module of
// one project, resolves imports across implementation modules and the pinned
// stdlib catalog, checks modules lazily in dependency order, and publishes
// their checked export surfaces (types, class symbols, function symbols).

import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import {
  ProgramNode, ExportDeclaration, FunctionDeclaration, ClassDeclaration, StatementNode,
  TypeNode, Span, NamedType, ArrayTypeNode, NullableType, ClassField, QualifiedType,
  ImportDeclaration, FunctionTypeNode
} from '../ast/nodes';
import {
  DealType, TypeFunc, TypeClass, Types, TypeNull, TypeBoolean, TypeNumber, TypeString,
  TypeErrorType,
  TypeTable, TypeUnknown, TypeUndefined, TypeVoid, TypeNever
} from '../types/types';
import { CheckResult } from '../checker/check-result';
import { checkProgramIdentified } from '../checker/checker-driver';
import { NameResolver, ModuleClassification } from '../checker/name-resolver';
import { ClosedModuleResolver, ModuleResolver, ModuleNotFoundException } from '../checker/module-resolver';
import { RuntimeDescriptor } from '../semantic/ir/runtime-descriptor';
import { ContainerPayloadDescriptors } from '../semantic/container-payload-descriptors';
import { DescriptorService } from '../semantic/checked-input';
import { ClassSymbol, FunctionSymbol, Symbol, SymbolTable } from '../checker/symbols';
import {
  CanonicalClassIdentity, CanonicalModuleIdentity, ModuleIdentityBuiltin,
  ModuleIdentityExternal, ModuleIdentityProject, ProjectModuleIdentity
} from '../identity/identity';
import { TypeChecker } from '../checker/type-checker';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticCode } from '../diagnostics/diagnostic-code';

export class ExternalDeclaredField {
  readonly name: string;
  readonly descriptor: RuntimeDescriptor;
  readonly required: boolean;
  readonly readonly: boolean;

  constructor(name: string, descriptor: RuntimeDescriptor, required: boolean, readonly: boolean = false) {
    this.name = name;
    this.descriptor = descriptor;
    this.required = required;
    this.readonly = readonly;
  }
}

export class ProjectModuleInput {
  readonly path: string;
  readonly source: string;
  readonly sourceFile: string;
  readonly identityRootText: string;
  readonly identityRootPath: string;
  readonly identityComponents: string[] | null;

  constructor(path: string, source: string, sourceFile: string,
              identityRootText: string = '', identityRootPath: string = '',
              identityComponents: string[] | null = null) {
    this.path = path;
    this.source = source;
    this.sourceFile = sourceFile.length > 0 ? sourceFile : 'src/' + path.replace(/\./g, '/') + '.deal';
    this.identityRootText = identityRootText;
    this.identityRootPath = identityRootPath;
    if (identityComponents !== null && (identityRootText.length === 0 || identityRootPath.length === 0
        || identityComponents.length === 0 || identityComponents.some((component: string) =>
          component.length === 0 || component === '.' || component === '..'
          || component.includes('/') || component.includes('\\')))) {
      throw new Error('invalid canonical classifier provenance for module ' + path);
    }
    this.identityComponents = identityComponents === null ? null : identityComponents.slice();
  }
}

export class ModuleRegistry implements ModuleResolver {
  private readonly modules: Map<string, ProjectModuleInput> = new Map<string, ProjectModuleInput>();
  private readonly externalDecls: Map<string, string> = new Map<string, string>();
  private readonly externalExportTypes: Map<string, Map<string, DealType>> =
    new Map<string, Map<string, DealType>>();
  private readonly externalExportClasses: Map<string, Map<string, ClassSymbol>> =
    new Map<string, Map<string, ClassSymbol>>();
  private readonly externalDeclaredClasses: Map<string, Map<string, ClassSymbol>> =
    new Map<string, Map<string, ClassSymbol>>();
  private readonly externalExportFunctions: Map<string, Map<string, FunctionSymbol>> =
    new Map<string, Map<string, FunctionSymbol>>();
  private readonly parsed: Map<string, ProgramNode> = new Map<string, ProgramNode>();
  private readonly checked: Map<string, CheckResult> = new Map<string, CheckResult>();
  private readonly exportTypes: Map<string, Map<string, DealType>> =
    new Map<string, Map<string, DealType>>();
  private readonly exportClasses: Map<string, Map<string, ClassSymbol>> =
    new Map<string, Map<string, ClassSymbol>>();
  private readonly moduleResolvers: Map<string, NameResolver> = new Map<string, NameResolver>();
  private readonly exportFunctions: Map<string, Map<string, FunctionSymbol>> =
    new Map<string, Map<string, FunctionSymbol>>();
  private readonly checking: Set<string> = new Set<string>();
  private readonly externalPrograms: Map<string, ProgramNode> = new Map<string, ProgramNode>();
  private readonly moduleRootText: string;
  private readonly stdlibResolver: ModuleResolver;
  private readonly externalSourceFiles: Map<string, string>;
  private readonly resolvedImportTargets: Map<string, Map<string, string>>;
  private readonly legacyLanguage: boolean;
  private readonly suppliedPrograms: Map<string, ProgramNode> | null;

  // All units, including declaration files, use the same checked-source path.
  // The caller has parsed/validated these exact bytes and selected all imports.
  static forSuppliedSource(modules: ProjectModuleInput[], programs: Map<string, ProgramNode>,
                           targets: Map<string, Map<string, string>>): ModuleRegistry {
    return new ModuleRegistry(modules, '', new ClosedModuleResolver(), null, null,
      false, targets, programs);
  }

  constructor(modules: ProjectModuleInput[], moduleRootText: string,
              stdlibResolver: ModuleResolver, externalDecls: Map<string, string> | null = null,
              externalSourceFiles: Map<string, string> | null = null,
              legacyLanguage: boolean = true,
              resolvedImportTargets: Map<string, Map<string, string>> | null = null,
              suppliedPrograms: Map<string, ProgramNode> | null = null) {
    this.suppliedPrograms = suppliedPrograms === null ? null : new Map<string, ProgramNode>(suppliedPrograms);
    this.moduleRootText = moduleRootText;
    this.stdlibResolver = stdlibResolver;
    this.legacyLanguage = legacyLanguage;
    this.externalSourceFiles = externalSourceFiles === null
      ? new Map<string, string>() : externalSourceFiles;
    this.resolvedImportTargets = resolvedImportTargets === null
      ? new Map<string, Map<string, string>>() : resolvedImportTargets;
    for (let i = 0; i < modules.length; i++) {
      if (modules[i].path.length === 0) {
        throw new Error('module path must not be empty');
      }
      this.modules.set(modules[i].path, modules[i]);
    }
    if (externalDecls !== null) {
      externalDecls.forEach((decl: string, specifier: string) => {
        this.externalDecls.set(specifier, decl);
        this.indexExternalDecl(specifier, decl);
      });
      externalDecls.forEach((decl: string, specifier: string) => {
        this.indexExternalFunctions(specifier);
      });
    }
  }

  checkExternalDeclarations(): CompilerDiagnostic[] {
    const diagnostics: CompilerDiagnostic[] = [];
    if (!this.legacyLanguage) {
      for (const specifier of this.externalModuleIds()) {
        diagnostics.push(...this.checkExternalDeclaration(specifier));
      }
    }
    return diagnostics;
  }

  private checkExternalDeclaration(specifier: string): CompilerDiagnostic[] {
    const program = this.externalProgramOf(specifier);
    const resolver = new NameResolver(specifier, this, null,
      (path: string): CanonicalModuleIdentity | null => {
        if (path.length === 0) { return ModuleIdentityBuiltin.INSTANCE; }
        return path === specifier ? new ModuleIdentityExternal(specifier) : null;
      }, true);
    resolver.resolve(program);
    for (const statement of program.statements) {
      const declaration = statement instanceof ExportDeclaration ? statement.declaration : statement;
      if (declaration instanceof ClassDeclaration) {
        for (const field of declaration.fields) { resolver.resolveTypeNode(field.type); }
      }
    }
    return resolver.diagnosticsValue();
  }

  externalModuleIds(): string[] {
    const ids: string[] = [];
    this.externalDecls.forEach((decl: string, specifier: string) => {
      ids.push(specifier);
    });
    return ids;
  }

  externalProgramOf(specifier: string): ProgramNode {
    const program = this.externalPrograms.get(specifier);
    if (program === undefined) { throw new Error('unknown external module ' + specifier); }
    return program;
  }

  externalExportTypesOf(specifier: string): Map<string, DealType> {
    const map = this.externalExportTypes.get(specifier);
    return map === undefined ? new Map<string, DealType>() : map;
  }

  externalClassesOf(specifier: string): Map<string, ClassSymbol> {
    const map = this.externalDeclaredClasses.get(specifier);
    return map === undefined ? new Map<string, ClassSymbol>() : map;
  }

  externalClassFieldsOf(specifier: string,
                        className: string): ExternalDeclaredField[] | null {
    const classes = this.externalDeclaredClasses.get(specifier);
    if (classes === undefined) {
      return null;
    }
    const symbol = classes.get(className);
    if (symbol === undefined) {
      return null;
    }
    const fields: ExternalDeclaredField[] = [];
    for (let i = 0; i < symbol.fields.length; i++) {
      const field = symbol.fields[i];
      const type = this.resolveDeclType(field.type,
        this.externalClassNames(specifier), specifier);
      fields.push(new ExternalDeclaredField(field.name,
        ContainerPayloadDescriptors.resultDescriptorOf(type), !field.optional, field.readonly));
    }
    return fields;
  }

  private externalClassNames(specifier: string): Map<string, ClassSymbol> {
    const classes = this.externalDeclaredClasses.get(specifier);
    return classes === undefined ? new Map<string, ClassSymbol>() : classes;
  }

  private indexExternalDecl(specifier: string, declSource: string): void {
    const sourceFile = this.externalSourceFiles.get(specifier);
    const file = sourceFile === undefined ? specifier + '.d.deal' : sourceFile;
    const lexer = new Lexer(declSource, file, this.legacyLanguage, !this.legacyLanguage);
    const lexResult = lexer.tokenize();
    const parser = new Parser(lexResult.tokens, file,
      lexResult.directiveEvents, !this.legacyLanguage);
    const parseResult = parser.parse();
    const diagnostics = lexResult.diagnostics.concat(parseResult.diagnostics);
    if (diagnostics.length > 0) { throw new CheckFailed(specifier, diagnostics); }
    this.externalPrograms.set(specifier, parseResult.program);
    const classes = new Map<string, ClassSymbol>();
    const externalIdentity = new ModuleIdentityExternal(specifier);
    const classNames = new Map<string, ClassSymbol>();
    for (let i = 0; i < parseResult.program.statements.length; i++) {
      const stmt = parseResult.program.statements[i];
      const declared = stmt instanceof ExportDeclaration ? stmt.declaration : stmt;
      if (declared instanceof ClassDeclaration) {
        const cd = declared as ClassDeclaration;
        const fields: ClassField[] = [];
        for (let j = 0; j < cd.fields.length; j++) {
          fields.push(new ClassField(cd.fields[j].span, cd.fields[j].name,
            cd.fields[j].optional, cd.fields[j].nullable, cd.fields[j].type, cd.fields[j].readonly));
        }
        const symbol = new ClassSymbol(cd.name, fields, specifier,
          new CanonicalClassIdentity(externalIdentity, cd.name), cd.span.range());
        if (!classNames.has(cd.name)) { classNames.set(cd.name, symbol); }
        if (stmt instanceof ExportDeclaration) {
          classes.set(cd.name, symbol);
        }
      }
    }
    this.externalDeclaredClasses.set(specifier, classNames);
    this.externalExportClasses.set(specifier, classes);
  }

  private indexExternalFunctions(specifier: string): void {
    const program = this.externalPrograms.get(specifier) as ProgramNode;
    const classNames = this.externalClassNames(specifier);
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
        const fd = declared as FunctionDeclaration;
        const paramTypes: DealType[] = [];
        for (let j = 0; j < fd.params.length; j++) {
          paramTypes.push(this.resolveDeclType(fd.params[j].type, classNames, specifier));
        }
        const returnType = this.resolveDeclType(fd.returnType, classNames, specifier);
        const funcType = new TypeFunc(paramTypes, returnType, fd.isAsync);
        types.set(fd.name, funcType);
        functions.set(fd.name, new FunctionSymbol(fd.name, funcType, null, null));
      } else if (declared instanceof ClassDeclaration) {
        const cd = declared as ClassDeclaration;
        const dataDiagnostics: CompilerDiagnostic[] = [];
        for (const field of cd.fields) {
          this.checkDeclaredDataAnnotation(field.type, dataDiagnostics);
        }
        if (this.legacyLanguage && dataDiagnostics.length > 0) {
          throw new CheckFailed(specifier, dataDiagnostics);
        }
        const symbol = classNames.get(cd.name);
        if (symbol !== undefined) {
          const classType = Types.classType(cd.name, symbol.identity, specifier);
          types.set(cd.name, classType);
          classes.set(cd.name, symbol);
        }
      }
    }
    this.externalExportTypes.set(specifier, types);
    this.externalExportClasses.set(specifier, classes);
    this.externalExportFunctions.set(specifier, functions);
  }

  private checkDeclaredDataAnnotation(node: TypeNode, diagnostics: CompilerDiagnostic[]): void {
    if (node instanceof NamedType && (node.name === 'void' || node.name === 'never')) {
      diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E3005,
        node.name + ' is allowed only in function result positions', node.span.range()));
    } else if (node instanceof ArrayTypeNode) {
      this.checkDeclaredDataAnnotation(node.elementType, diagnostics);
    } else if (node instanceof NullableType) {
      this.checkDeclaredDataAnnotation(node.innerType, diagnostics);
    } else if (node instanceof FunctionTypeNode) {
      for (const parameter of node.params) {
        this.checkDeclaredDataAnnotation(parameter.type, diagnostics);
      }
      const result = node.returnType;
      if (!(result instanceof NamedType && (result.name === 'void' || result.name === 'never'))) {
        this.checkDeclaredDataAnnotation(result, diagnostics);
      }
    }
  }

  private resolveDeclType(typeNode: TypeNode | null,
                          classes: Map<string, ClassSymbol>, specifier: string): DealType {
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
      if (name === 'Error') {
        return Types.classType('Error', NameResolver.intrinsicErrorIdentity(), null);
      }
      const symbol = classes.get(name);
      if (symbol !== undefined) {
        return Types.classType(name, symbol.identity, symbol.modulePath);
      }
      throw new Error('unknown declaration type ' + name);
    }
    if (typeNode instanceof ArrayTypeNode) {
      const element = this.resolveDeclType((typeNode as ArrayTypeNode).elementType, classes, specifier);
      return Types.array(element, typeNode.readonly);
    }
    if (typeNode instanceof NullableType) {
      const inner = this.resolveDeclType((typeNode as NullableType).innerType, classes, specifier);
      return Types.withNullish(inner, (typeNode as NullableType).undefinedMember, true);
    }
    if (typeNode instanceof QualifiedType) {
      const qualified = typeNode as QualifiedType;
      const program = this.externalPrograms.get(specifier) as ProgramNode;
      for (let i = 0; i < program.statements.length; i++) {
        const statement = program.statements[i];
        if (!(statement instanceof ImportDeclaration)) { continue; }
        const imported = statement as ImportDeclaration;
        if (imported.alias !== qualified.moduleName) { continue; }
        const target = this.importTarget(imported.modulePath, specifier);
        let symbol: ClassSymbol | undefined;
        if (this.externalDecls.has(target)) {
          symbol = this.externalExportClasses.get(target)?.get(qualified.typeName);
        } else {
          this.requireChecked(target);
          symbol = this.exportClasses.get(target)?.get(qualified.typeName);
        }
        if (symbol !== undefined) { return symbol.classType(); }
        throw new Error('unknown declaration type ' + qualified.moduleName + '.' + qualified.typeName);
      }
    }
    if (typeNode instanceof FunctionTypeNode) {
      const fn = typeNode as FunctionTypeNode;
      const parameters: DealType[] = [];
      for (let i = 0; i < fn.params.length; i++) {
        parameters.push(this.resolveDeclType(fn.params[i].type, classes, specifier));
      }
      return new TypeFunc(parameters, this.resolveDeclType(fn.returnType, classes, specifier), fn.isAsync);
    }
    throw new Error('unsupported declaration type node');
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

  private importTarget(raw: string, importer: string): string {
    const selected = this.resolvedImportTargets.get(importer)?.get(raw);
    if (selected !== undefined) { return selected; }
    if (!this.externalDecls.has(importer)) { return raw; }
    // In-memory descriptors do not have to supply filesystem-resolved edges.
    let target = raw;
    while (target.startsWith('./')) { target = target.substring(2); }
    if (target.endsWith('.deal')) { target = target.substring(0, target.length - 5); }
    if (this.externalDecls.has(target)) { return target; }
    const parent = importer.substring(0, importer.lastIndexOf('/') + 1);
    if (this.externalDecls.has(parent + target)) { return parent + target; }
    const implementation = target.replace(/\//g, '.');
    return this.modules.has(implementation) ? implementation : raw;
  }

  resolveSpecifier(raw: string, importingModule: string): string | null {
    const selected = this.resolvedImportTargets.get(importingModule)?.get(raw);
    if (selected !== undefined) {
      return this.modules.has(selected) ? selected : null;
    }
    if (this.suppliedPrograms !== null) { return null; }
    if (this.externalDecls.has(importingModule)) {
      const target = this.importTarget(raw, importingModule);
      if (this.modules.has(target) && !this.externalDecls.has(target)) { return target; }
    }
    let spec = raw;
    if (spec.endsWith('.deal')) { spec = spec.substring(0, spec.length - 5); }
    const parts: string[] = [];
    if (spec.startsWith('./') || spec.startsWith('../')) {
      const input = this.sourceFileOf(importingModule).replace(/\\/g, '/');
      const file = input.substring(input.lastIndexOf('/') + 1);
      // Dotted module names can originate from a dotted filename rather than
      // a directory; remove the complete basename before resolving siblings.
      const basename = file.endsWith('.deal') ? file.substring(0, file.length - 5) : file;
      const prefix = importingModule.substring(0, importingModule.length - basename.length);
      if (prefix.length > 0) { parts.push(...prefix.substring(0, prefix.length - 1).split('.')); }
    }
    const segments = spec.split('/');
    for (let i = 0; i < segments.length; i++) {
      const segment = segments[i];
      if (segment === '.' || segment === '') { continue; }
      if (segment === '..') { if (parts.length === 0) { return null; } parts.pop(); }
      else { parts.push(segment); }
    }
    const path = parts.join('.');
    return this.modules.has(path) ? path : null;
  }

  private isStdlibSpecifier(raw: string): boolean {
    return this.legacyLanguage && raw.startsWith('std/');
  }

  // ---------------------------------------------------------------------------
  // Lazy check
  // ---------------------------------------------------------------------------

  private classificationOf(modulePath: string): ModuleClassification {
    if (this.suppliedPrograms !== null) {
      return NameResolver.standaloneClassification(modulePath);
    }
    const fileOf = this.sourceFileOf(modulePath);
    const filename = fileOf.substring(fileOf.lastIndexOf('/') + 1);
    const basename = filename.substring(0, filename.length - '.deal'.length);
    const prefix = modulePath.substring(0, modulePath.length - basename.length);
    const publishedComponents = this.modules.get(modulePath)?.identityComponents;
    const components: string[] = publishedComponents === undefined || publishedComponents === null
      ? (prefix.length === 0 ? [] : prefix.substring(0, prefix.length - 1).split('.'))
      : publishedComponents.slice();
    if (publishedComponents === undefined || publishedComponents === null) { components.push(filename); }
    const identityRootText = this.modules.get(modulePath)?.identityRootText;
    const identityRootPath = this.modules.get(modulePath)?.identityRootPath;
    const projectIdentity = new ProjectModuleIdentity(
      identityRootText === undefined || identityRootText.length === 0
        ? this.moduleRootText : identityRootText,
      identityRootPath === undefined ? '' : identityRootPath, components);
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
      throw new Error('import cycle over ' + modulePath);
    }
    this.checking.add(modulePath);
    try {
      const input = this.modules.get(modulePath);
      if (input === undefined) {
        throw new Error('unknown module ' + modulePath);
      }
      const program = this.programForCheck(input);
      this.parsed.set(modulePath, program);
      const resolver = new NameResolver(modulePath, this, null,
        this.classificationOf(modulePath), this.suppliedPrograms !== null);
      this.moduleResolvers.set(modulePath, resolver);
      const symbols = resolver.resolve(program);
      const result = TypeChecker.check(modulePath, symbols, resolver, program);
      this.checked.set(modulePath, result);
      this.indexExports(modulePath, program, symbols);
      return result;
    } finally {
      this.checking.delete(modulePath);
    }
  }

  private programForCheck(input: ProjectModuleInput): ProgramNode {
    if (this.suppliedPrograms !== null) {
      const program = this.suppliedPrograms.get(input.path);
      if (program === undefined) { throw new Error('missing supplied program: ' + input.path); }
      return program;
    }
    const lexResult = new Lexer(input.source, input.sourceFile, this.legacyLanguage, !this.legacyLanguage).tokenize();
    const parseResult = new Parser(lexResult.tokens, input.sourceFile,
      lexResult.directiveEvents, !this.legacyLanguage).parse();
    const syntaxDiagnostics = lexResult.diagnostics.concat(parseResult.diagnostics);
    if (syntaxDiagnostics.length > 0) { throw new CheckFailed(input.path, syntaxDiagnostics); }
    return parseResult.program;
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
          const parameterType = fn.params[j].type;
          spans.push(parameterType === null ? null : parameterType.span);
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
    const target = this.importTarget(modulePath, importingModule);
    const external = this.externalExportTypes.get(target);
    if (external !== undefined) {
      return external;
    }
    const resolved = this.resolveSpecifier(modulePath, importingModule);
    if (resolved === null) {
      throw new ModuleNotFoundException('module-not-found: ' + modulePath);
    }
    return this.exportTypesOf(resolved);
  }

  resolveModuleClassSymbols(modulePath: string, importingModule: string,
                            modulesInProgress: Set<string>): Map<string, ClassSymbol> {
    if (this.isStdlibSpecifier(modulePath)) {
      return this.stdlibResolver.resolveModuleClassSymbols(modulePath, importingModule,
        modulesInProgress);
    }
    const target = this.importTarget(modulePath, importingModule);
    const external = this.externalExportClasses.get(target);
    if (external !== undefined) {
      return external;
    }
    const resolved = this.resolveSpecifier(modulePath, importingModule);
    if (resolved === null) {
      throw new ModuleNotFoundException('module-not-found: ' + modulePath);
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
    const target = this.importTarget(modulePath, importingModule);
    const external = this.externalExportFunctions.get(target);
    if (external !== undefined) {
      return external;
    }
    const resolved = this.resolveSpecifier(modulePath, importingModule);
    if (resolved === null) {
      throw new ModuleNotFoundException('module-not-found: ' + modulePath);
    }
    this.requireChecked(resolved);
    const map = this.exportFunctions.get(resolved);
    return map === undefined ? new Map<string, FunctionSymbol>() : map;
  }

  resolveClassSymbol(className: string, modulePath: string,
                     importingModule: string): ClassSymbol | null {
    // This lookup follows an already checked type's provider, not an import.
    const external = this.externalDeclaredClasses.get(modulePath);
    if (external !== undefined) {
      const symbol = external.get(className);
      return symbol === undefined ? null : symbol;
    }
    if (modulePath.length === 0 || modulePath === importingModule
        || !this.modules.has(modulePath)) {
      return null;
    }
    const checked = this.requireChecked(modulePath);
    if (this.suppliedPrograms !== null) {
      // A checked field type can name a private class from the owning unit.
      // Import visibility still comes from resolveModuleClassSymbols/exports.
      const symbol = checked.symbolTable.resolveLocal(className);
      return symbol instanceof ClassSymbol ? symbol : null;
    }
    const map = this.exportClasses.get(modulePath);
    if (map === undefined) {
      return null;
    }
    const symbol = map.get(className);
    return symbol === undefined ? null : symbol;
  }

  resolveClassSymbolByIdentity(className: string, declaringModule: CanonicalModuleIdentity,
                               importingModule: string): ClassSymbol | null {
    if (declaringModule instanceof ModuleIdentityExternal) {
      const classes = this.externalDeclaredClasses.get((declaringModule as ModuleIdentityExternal).rawImportSpecifier);
      const symbol = classes === undefined ? undefined : classes.get(className);
      return symbol === undefined ? null : symbol;
    }
    if (this.suppliedPrograms !== null) {
      for (const checked of this.checked.values()) {
        const symbol = checked.symbolTable.resolveLocal(className);
        if (symbol instanceof ClassSymbol && symbol.identity.moduleIdentity.equals(declaringModule)) {
          return symbol;
        }
      }
      return null;
    }
    for (const entry of this.exportClasses.entries()) {
      const path = entry[0];
      const symbols = entry[1];
      const symbol = symbols.get(className);
      if (symbol !== undefined && symbol.identity.moduleIdentity.equals(declaringModule)) {
        return symbol;
      }
    }
    return null;
  }

  resolveTypeNodeInModule(typeNode: TypeNode, modulePath: string,
                          importingModule: string): DealType | null {
    if (this.isStdlibSpecifier(modulePath) || modulePath === importingModule) {
      return null;
    }
    if (this.suppliedPrograms !== null) {
      const selected = this.requireChecked(modulePath).selections.resolvedAnnotations.get(typeNode);
      return selected === undefined || selected instanceof TypeErrorType ? null : selected;
    }
    const external = this.externalExportTypes.get(modulePath);
    if (external !== undefined) {
      return this.resolveExternalTypeNode(typeNode, modulePath);
    }
    try {
      this.requireChecked(modulePath);
    } catch (error) {
      return null;
    }
    const resolver = this.moduleResolvers.get(modulePath);
    if (resolver === undefined) {
      return null;
    }
    const resolved = resolver.resolveTypeNode(typeNode);
    return resolved instanceof TypeErrorType ? null : resolved;
  }

  resolveTypeNodeClassSymbolInModule(typeNode: TypeNode, modulePath: string,
                                     importingModule: string): ClassSymbol | null {
    if (this.isStdlibSpecifier(modulePath) || modulePath === importingModule) {
      return null;
    }
    if (this.suppliedPrograms !== null) {
      const checked = this.requireChecked(modulePath);
      let leaf: TypeNode = typeNode;
      while (leaf instanceof NullableType || leaf instanceof ArrayTypeNode) {
        leaf = leaf instanceof NullableType ? leaf.innerType : leaf.elementType;
      }
      const selected = checked.selections.typeTargets.get(leaf);
      return selected instanceof ClassSymbol ? selected : null;
    }
    const external = this.externalExportClasses.get(modulePath);
    if (external !== undefined) {
      return this.resolveExternalClassSymbol(typeNode, modulePath);
    }
    try {
      this.requireChecked(modulePath);
    } catch (error) {
      return null;
    }
    const resolver = this.moduleResolvers.get(modulePath);
    if (resolver === undefined) {
      return null;
    }
    return resolver.resolveTypeNodeClassSymbol(typeNode);
  }

  isFunctionExportedFromModule(declaringModule: CanonicalModuleIdentity,
                               functionName: string,
                               importingModule: string): boolean {
    let modulePath: string;
    if (declaringModule instanceof ModuleIdentityExternal) {
      modulePath = (declaringModule as ModuleIdentityExternal).rawImportSpecifier;
    } else if (declaringModule instanceof ModuleIdentityProject) {
      const project = (declaringModule as ModuleIdentityProject).projectIdentity;
      let sb = project.configuredRootText;
      for (let i = 0; i < project.relativeModuleComponents.length; i++) {
        sb += '/' + project.relativeModuleComponents[i];
      }
      modulePath = sb;
    } else {
      return false;
    }
    const functions = this.exportFunctions.get(modulePath);
    if (functions !== undefined) {
      return functions.has(functionName);
    }
    const external = this.externalExportFunctions.get(modulePath);
    if (external !== undefined) {
      return external.has(functionName);
    }
    return false;
  }

  private resolveExternalTypeNode(typeNode: TypeNode, specifier: string): DealType | null {
    return this.resolveDeclType(typeNode, this.externalClassNames(specifier), specifier);
  }

  private resolveExternalClassSymbol(typeNode: TypeNode, specifier: string): ClassSymbol | null {
    const type = this.resolveDeclType(typeNode, this.externalClassNames(specifier), specifier);
    const inner = TypeChecker.innermostElementType(type);
    if (!(inner instanceof TypeClass)) { return null; }
    const cls = inner as TypeClass;
    if (cls.identity === null) { return null; }
    return this.resolveClassSymbolByIdentity(cls.name, cls.identity.moduleIdentity, specifier);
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
