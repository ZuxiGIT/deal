import { ClassDeclaration, ClassField, ExportDeclaration, FunctionDeclaration, IdentifierExpr, ImportDeclaration,
  ElseBlockBranch, IfStatement, MemberAccessExpr, ProgramNode, ReturnStatement, Span } from '../ast/nodes';
import { ClassSymbol, FunctionSymbol, ModuleSymbol, VariableSymbol } from '../checker/symbols';
import { bridgeSchemaDigest } from './bridge-schema';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import { ModuleDependencyOrder } from '../project/dependency-order';
import { ModuleShapeValidator } from '../project/module-shape';
import { ModuleRegistry, ProjectModuleInput } from '../project/registry';
import { CanonicalClassIdentity, ModuleIdentityProject, ProjectModuleIdentity } from '../identity/identity';
import { DealType, TypeArray, TypeBoolean, TypeClass, TypeErrorType, TypeFunc, TypeNever,
  TypeNull, TypeNullable, TypeNumber, TypeString, TypeTable, TypeUndefined, TypeUnknown,
  TypeVoid, Types } from '../types/types';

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

// A copied read fact at an offset within the translated expression.
export class UiCheckedRefinedRead {
  readonly start: number;
  readonly end: number;
  readonly type: DealType;

  constructor(start: number, end: number, type: DealType) {
    this.start = start;
    this.end = end;
    this.type = copyType(type);
  }
}

// A copied expression fact, without publishing the checker-owned occurrence.
export class UiCheckedExpressionFact {
  readonly type: DealType;
  readonly selectedFieldOptional: boolean | null;
  readonly refinedReads: UiCheckedRefinedRead[];

  constructor(type: DealType, selectedFieldOptional: boolean | null, refinedReads: UiCheckedRefinedRead[]) {
    this.type = copyType(type);
    this.selectedFieldOptional = selectedFieldOptional;
    this.refinedReads = refinedReads.slice();
  }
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

  // Render checked types in this module's lexical namespace, never by short
  // class name or inferred import path. Like SourceAnalysis.typeText, this is
  // source spelling, not diagnostic display or a descriptor encoding.
  typeSpelling(module: string, type: DealType, shadowed: Set<string> = new Set<string>()): string {
    if (type instanceof TypeClass) {
      const symbols = this.registry.checkedResultOf(module).symbolTable.symbols();
      for (const name of Array.from(symbols.keys()).sort()) {
        const symbol = symbols.get(name);
        // The builtin Error annotation is resolved independently of value bindings.
        if (symbol instanceof ClassSymbol && Types.equals(type, symbol.classType())
            && (!shadowed.has(name) || type.providerModule === null)) return name;
      }
      for (const name of Array.from(symbols.keys()).sort()) {
        const symbol = symbols.get(name);
        if (!(symbol instanceof ModuleSymbol) || shadowed.has(name)) continue;
        for (const member of Array.from(symbol.classSymbols.keys()).sort()) {
          const cls = symbol.classSymbols.get(member);
          if (cls !== undefined && Types.equals(type, cls.classType())) return name + '.' + member;
        }
      }
      throw new Error('Type has no accessible source spelling: ' + type.name);
    }
    if (type instanceof TypeArray) {
      return (type.readonly ? 'readonly ' : '') + '(' + this.typeSpelling(module, type.element, shadowed) + ')[]';
    }
    if (type instanceof TypeNullable) {
      return '(' + this.typeSpelling(module, type.inner, shadowed) + ')' + (type.admitsNull ? ' | null' : '')
        + (type.admitsUndefined ? ' | undefined' : '');
    }
    if (type instanceof TypeFunc) {
      const params: string[] = [];
      for (let i: number = 0; i < type.paramTypes.length; i++) {
        params.push('p' + i + ': ' + this.typeSpelling(module, type.paramTypes[i], shadowed));
      }
      const result = this.typeSpelling(module, type.returnType, shadowed);
      return '(' + params.join(', ') + ') => ' + (type.isAsync ? 'Promise<' + result + '>' : result);
    }
    if (type instanceof TypeNull) return 'null';
    if (type instanceof TypeUndefined) return 'undefined';
    if (type instanceof TypeUnknown) return 'unknown';
    if (type instanceof TypeVoid) return 'void';
    if (type instanceof TypeNever) return 'never';
    if (type instanceof TypeBoolean) return 'boolean';
    if (type instanceof TypeNumber) return 'number';
    if (type instanceof TypeString) return 'string';
    if (type instanceof TypeTable) {
      return type.valueType instanceof TypeString ? 'Record<string, string>' : 'Record<string, unknown>';
    }
    throw new Error('Type has no source spelling');
  }

  // Select the exact return operand, not the probe's unknown signature result
  // or a child expression. Check both the hoisted signature and parameter
  // bindings: a parameter can affect lexical resolution of later annotations.
  expressionProbe(module: string, name: string, variables: Map<string, DealType>,
                  branches: boolean[], start: number, end: number): UiCheckedExpressionFact {
    const checked = this.registry.checkedResultOf(module);
    const statements = this.registry.programOf(module).statements;
    const declaration = statements[statements.length - 1];
    if (!(declaration instanceof FunctionDeclaration) || declaration.name !== name
        || declaration.params.length !== variables.size || declaration.body.statements.length !== 1) {
      throw new Error('Missing checked expression probe: ' + module);
    }
    const symbol = checked.selections.declarations.get(declaration);
    if (!(symbol instanceof FunctionSymbol) || symbol.funcType.paramTypes.length !== variables.size) {
      throw new Error('Missing checked probe signature: ' + module);
    }
    for (let i: number = 0; i < declaration.params.length; i++) {
      const param = declaration.params[i];
      const requested = variables.get(param.name);
      const binding = checked.selections.declarations.get(param);
      if (requested === undefined || !(binding instanceof VariableSymbol)
          || !Types.equals(requested, symbol.funcType.paramTypes[i]) || !Types.equals(requested, binding.type)) {
        throw new Error('Checked expression probe scope differs: ' + param.name);
      }
    }
    let body = declaration.body;
    for (const matching of branches) {
      const branch = body.statements[0];
      if (body.statements.length !== 1 || !(branch instanceof IfStatement)
          || !(branch.elseBranch instanceof ElseBlockBranch)) {
        throw new Error('Missing checked expression branch: ' + module);
      }
      body = matching ? branch.thenBlock : branch.elseBranch.value;
    }
    const statement = body.statements[0];
    if (body.statements.length !== 1 || !(statement instanceof ReturnStatement) || statement.expr === null) {
      throw new Error('Missing checked expression operand: ' + module);
    }
    const expression = statement.expr;
    const type = checked.typeMap.get(expression);
    if (type === undefined || type instanceof TypeErrorType) {
      throw new Error('Missing checked expression type: ' + module);
    }
    const member = expression instanceof MemberAccessExpr ? checked.selections.members.get(expression) : undefined;
    const reads: UiCheckedRefinedRead[] = [];
    for (const read of checked.narrowedReads) {
      const span = read.span;
      if (span.startScalarOffset < start || span.endScalarOffset > end) continue;
      const refined = checked.typeMap.get(read);
      if (refined === undefined) throw new Error('Missing checked refined read');
      reads.push(new UiCheckedRefinedRead(span.startScalarOffset - start, span.endScalarOffset - start, refined));
    }
    return new UiCheckedExpressionFact(type, member instanceof ClassField ? member.optional : null, reads);
  }

  localClass(module: string, name: string): TypeClass | null {
    const symbol = this.registry.checkedResultOf(module).symbolTable.resolveLocal(name);
    return symbol instanceof ClassSymbol ? copyClass(symbol.classType()) : null;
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
