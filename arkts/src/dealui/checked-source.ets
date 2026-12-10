import { ClassDeclaration, ExportDeclaration, FunctionDeclaration, IdentifierExpr, ImportDeclaration,
  ProgramNode, Span } from '../ast/nodes';
import { ClassSymbol, FunctionSymbol, ModuleSymbol } from '../checker/symbols';
import { bridgeSchemaDigest } from './bridge-schema';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import { ModuleDependencyOrder } from '../project/dependency-order';
import { ModuleShapeValidator } from '../project/module-shape';
import { ModuleRegistry, ProjectModuleInput } from '../project/registry';
import { CanonicalClassIdentity, ModuleIdentityProject, ProjectModuleIdentity } from '../identity/identity';
import { DealType, TypeArray, TypeClass, TypeFunc, TypeNullable, Types } from '../types/types';

// Keep checker-owned mutable parameter and identity arrays inside the context.
function copyClass(type: TypeClass): TypeClass {
  const identity = type.identity;
  const module = identity.moduleIdentity;
  if (!(module instanceof ModuleIdentityProject)) return type;
  const project = module.projectIdentity;
  return new TypeClass(type.name, new CanonicalClassIdentity(new ModuleIdentityProject(
    new ProjectModuleIdentity(project.configuredRootText, project.normalizedRootPath,
      project.relativeModuleComponents)), identity.className), type.providerModule);
}

function copySignature(type: TypeFunc): TypeFunc {
  return new TypeFunc(type.paramTypes.map(copyType), copyType(type.returnType), type.isAsync);
}

function copyType(type: DealType): DealType {
  if (type instanceof TypeClass) return copyClass(type);
  if (type instanceof TypeFunc) return copySignature(type);
  if (type instanceof TypeArray) return new TypeArray(copyType(type.element), type.readonly);
  if (type instanceof TypeNullable) {
    return new TypeNullable(copyType(type.inner), type.admitsNull, type.admitsUndefined);
  }
  return type;
}

export class UiCheckedField {
  readonly name: string;
  readonly type: DealType;
  readonly optional: boolean;
  readonly readonly: boolean;
  readonly span: Span;

  constructor(name: string, type: DealType, optional: boolean, readonly: boolean, span: Span) {
    this.name = name;
    this.type = type;
    this.optional = optional;
    this.readonly = readonly;
    this.span = span;
  }
}

export class UiCheckedClass {
  readonly type: TypeClass;
  readonly fields: UiCheckedField[];
  readonly exported: boolean;

  constructor(type: TypeClass, fields: UiCheckedField[], exported: boolean) {
    this.type = type;
    this.fields = fields.slice();
    this.exported = exported;
  }
}

export class UiCheckedImport {
  readonly alias: string;
  readonly specifier: string;
  readonly target: string;
  readonly startOffset: number;

  constructor(alias: string, specifier: string, target: string, startOffset: number) {
    this.alias = alias;
    this.specifier = specifier;
    this.target = target;
    this.startOffset = startOffset;
  }
}

// Standalone, request-local facts for a future generator. Not a SourceSnapshot,
// a borrow check, or a semantic admission decision. The caller supplies all
// parser-ready implementation AND declaration bytes keyed by defining source
// id, and the authoritative raw-import -> source-id choices for each unit.
// No implicit stdlib, discovery, or external declaration fallback.
export class UiCheckedSource {
  private readonly registry: ModuleRegistry;
  private constructor(registry: ModuleRegistry) {
    this.registry = registry;
  }

  static check(sources: Map<string, string>, importTargets: Map<string, Map<string, string>>): UiCheckedSourceResult {
    const paths: string[] = Array.from(sources.keys()).sort();
    const inputs: ProjectModuleInput[] = [];
    const programs = new Map<string, ProgramNode>();
    const edges = new Map<string, string[]>();
    const edgeSpans = new Map<string, Map<string, Span>>();
    const programSpans = new Map<string, Span>();
    const targets = new Map<string, Map<string, string>>();
    const diagnostics: CompilerDiagnostic[] = [];
    if (paths.length === 0) { throw new Error('No supplied source units'); }
    for (const file of paths) {
      const source = sources.get(file);
      const selected = importTargets.get(file);
      if (source === undefined || !file.endsWith('.deal') || selected === undefined) {
        throw new Error('Missing supplied source or import inventory: ' + file);
      }
      inputs.push(new ProjectModuleInput(file, source, file));
      const lexed = new Lexer(source, file, false, true).tokenize();
      const parsed = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse();
      const program = parsed.program;
      diagnostics.push(...lexed.diagnostics, ...parsed.diagnostics);
      const declaration = file.endsWith('.d.deal');
      diagnostics.push(...ModuleShapeValidator.validate(program, declaration));
      if (declaration) diagnostics.push(...ModuleShapeValidator.validateDeclarationFile(program));
      programs.set(file, program);
      programSpans.set(file, program.span);
      const spans = new Map<string, Span>();
      const imports = new Map<string, string>();
      for (const statement of program.statements) {
        if (statement instanceof ImportDeclaration) {
          const target = selected.get(statement.modulePath);
          if (target !== undefined && sources.has(target)) {
            imports.set(statement.modulePath, target);
            spans.set(target, statement.span);
          }
        }
      }
      targets.set(file, imports);
      edges.set(file, Array.from(spans.keys()));
      edgeSpans.set(file, spans);
    }
    if (diagnostics.length > 0) return new UiCheckedSourceResult(null, diagnostics);
    diagnostics.push(...ModuleDependencyOrder.importCycleDiagnostics(paths, edges, edgeSpans, programSpans));
    if (diagnostics.length > 0) return new UiCheckedSourceResult(null, diagnostics);
    const registry = ModuleRegistry.forSuppliedSource(inputs, programs, targets);
    for (const file of ModuleDependencyOrder.initializationOrder(paths, edges)) {
      const checked = registry.checkModule(file);
      diagnostics.push(...checked.diagnostics);
      // Do not consume incomplete exports from a failed provider.
      if (checked.diagnostics.some((diagnostic: CompilerDiagnostic) => diagnostic.severity === 'error')) {
        return new UiCheckedSourceResult(null, diagnostics);
      }
    }
    return new UiCheckedSourceResult(new UiCheckedSource(registry), diagnostics);
  }

  // Return exactly the parser input, not the original UI directive text.
  parserSourceOf(module: string): string {
    return this.registry.sourceOf(module);
  }

  schemaDigest(module: string, rootStateType: string, declarations: Map<string, string>,
               packDigests: Map<string, string>): string {
    return bridgeSchemaDigest(this.registry.programOf(module), rootStateType, declarations, packDigests);
  }

  imports(module: string): UiCheckedImport[] {
    const imports: UiCheckedImport[] = [];
    for (const statement of this.registry.programOf(module).statements) {
      if (!(statement instanceof ImportDeclaration)) continue;
      const target = this.registry.resolveSpecifier(statement.modulePath, module);
      if (target === null) throw new Error('Missing checked import target: ' + statement.modulePath);
      imports.push(new UiCheckedImport(statement.alias, statement.modulePath, target,
        statement.span.startScalarOffset));
    }
    return imports;
  }

  // Copy only occurrence geometry for references to this checked namespace.
  namespaceReferences(module: string, alias: string): Span[] {
    const checked = this.registry.checkedResultOf(module);
    const namespace = checked.symbolTable.resolveLocal(alias);
    if (!(namespace instanceof ModuleSymbol)) throw new Error('Missing checked namespace: ' + alias);
    const references: Span[] = [];
    for (const entry of checked.selections.namespaceTargets.entries()) {
      if (entry[1] === namespace) references.push(entry[0].span);
    }
    for (const entry of checked.selections.members.entries()) {
      const member = entry[0];
      if (member.obj instanceof IdentifierExpr && member.obj.name === alias
          && namespace.functionSymbols.get(member.field) === entry[1]) {
        references.push(member.span);
      }
    }
    return references;
  }

  // The caller associates its own update/effect metadata with this exact
  // exported declaration. Names here select declarations, never nominal types.
  handlerSignature(module: string, name: string): TypeFunc | null {
    const checked = this.registry.checkedResultOf(module);
    for (const statement of this.registry.programOf(module).statements) {
      if (!(statement instanceof ExportDeclaration)) continue;
      const declaration = statement.declaration;
      if (declaration instanceof FunctionDeclaration && declaration.name === name) {
        const symbol = checked.selections.declarations.get(declaration);
        if (!(symbol instanceof FunctionSymbol)) throw new Error('Missing checked function declaration: ' + name);
        return copySignature(symbol.funcType);
      }
    }
    return null;
  }

  declaration(type: TypeClass): UiCheckedClass | null {
    const provider = type.providerModule;
    if (provider === null || !this.registry.modulePaths().includes(provider)) return null;
    const checked = this.registry.checkedResultOf(provider);
    for (const statement of this.registry.programOf(provider).statements) {
      const exported = statement instanceof ExportDeclaration;
      const declaration = statement instanceof ExportDeclaration ? statement.declaration : statement;
      if (!(declaration instanceof ClassDeclaration)) continue;
      const symbol = checked.selections.declarations.get(declaration);
      if (!(symbol instanceof ClassSymbol)) throw new Error('Missing checked class declaration');
      if (!Types.equals(type, symbol.classType())) continue;
      const fields: UiCheckedField[] = [];
      for (const field of symbol.fields) {
        const annotation = checked.selections.resolvedAnnotations.get(field.type);
        if (annotation === undefined) throw new Error('Missing checked field annotation: ' + field.name);
        fields.push(new UiCheckedField(field.name, copyType(annotation), field.optional, field.readonly, field.span));
      }
      return new UiCheckedClass(copyClass(symbol.classType()), fields, exported);
    }
    return null;
  }
}

export class UiCheckedSourceResult {
  readonly context: UiCheckedSource | null;
  readonly diagnostics: CompilerDiagnostic[];

  constructor(context: UiCheckedSource | null, diagnostics: CompilerDiagnostic[]) {
    this.context = context;
    this.diagnostics = diagnostics.slice();
  }
}
