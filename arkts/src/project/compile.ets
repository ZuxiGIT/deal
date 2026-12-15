// Project orchestration — the minimal js-backend compile entry: manifest
// parse, module scan, frontend check, lowering, and emission. Port of the
// js-relevant slice of deal.project + deal.module (single-module surface).

import { Lexer } from '../lexer/lexer';
import { renderCheckpointInventory } from '../dealui/checkpoint-inventory';
import { Parser } from '../parser/parser';
import { checkProgram, checkProgramIdentified } from '../checker/checker-driver';
import { ModuleClassification } from '../checker/name-resolver';
import { StdlibStubResolver } from '../checker/checker-driver';
import { ModuleRegistry, ProjectModuleInput, CheckFailed, ExternalDeclaredField } from './registry';
import { ContainerPayloadDescriptors } from '../semantic/container-payload-descriptors';
import { RuntimeDescriptor } from '../semantic/ir/runtime-descriptor';
import {
  ProgramNode, ImportDeclaration, ExportDeclaration, FunctionDeclaration, Span,
  ExpressionNode,
  ClassDeclaration, StatementNode, TypeNode, NamedType
} from '../ast/nodes';
import { ModuleId, OpId, ClassFactoryId, ClassId } from '../semantic/ir/ids';
import { DealType, TypeErrorType } from '../types/types';
import {
  ExternalModuleKind, ResolvedImport, ExportInterface, SemanticProfile
} from '../semantic/ir/module-tail';
import {
  CanonicalModuleIdentity, ModuleIdentityBuiltin, ModuleIdentityProject,
  ProjectModuleIdentity
} from '../identity/identity';
import { CheckedModuleInput, CheckedModuleKind, DescriptorService } from '../semantic/checked-input';
import { ClassSymbol } from '../checker/symbols';
import { SemanticIdAllocator } from '../semantic/ir/id-allocator';
import { lowerModule } from '../semantic/lowerer';
import { ModuleLowerer, ProjectClassFact } from '../semantic/module-lowerer';
import { ClassLayout, ClassFieldLayout } from '../semantic/ir/execution-binding';
import { ConstructionProvider } from '../semantic/ir/selectors';
import { ClassFactoryPayload } from '../semantic/ir/kind-payload';
import { LoweredModuleUnit, ClassFactoryRegistry } from '../semantic/ir/lowered-module-unit';
import { StructuredBodyTable } from '../semantic/ir/module-tail';
import { validateArrayJoinContracts, validateForEachContracts } from '../semantic/ir/semantic-op';
import {
  JsEmissionInput, JsSourceFile, JsProjectEmission, InvalidArtifactPathFailure, emitProductionProject
} from '../backend/js-emitter';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticStructuredOutput } from '../diagnostics/diagnostic-structured-output';
import { DiagnosticCode } from '../diagnostics/diagnostic-code';
import { DiagnosticFacts, LoweringContext } from '../diagnostics/diagnostic-facts';
import { DiagnosticRange } from '../diagnostics/range';
import { SourceMapGenerator, SourceMapPaths } from '../backend/source-map';
import { ModuleShapeValidator } from './module-shape';
import { ModuleDependencyOrder } from './dependency-order';

export class ModuleFacts {
  readonly imports: ResolvedImport[];
  readonly exports: ExportInterface[];

  constructor(imports: ResolvedImport[], exports: ExportInterface[]) {
    this.imports = imports.slice();
    this.exports = exports.slice();
  }
}

export class CompileProjectResult {
  readonly emission: JsProjectEmission | null;
  readonly diagnostics: CompilerDiagnostic[];
  readonly exitCode: number;
  readonly message: string;
  readonly sourceMapJson: string;
  readonly diagnosticsJson: string;

  constructor(emission: JsProjectEmission | null, diagnostics: CompilerDiagnostic[],
              exitCode: number, message: string = '', sourceMapJson: string = '') {
    this.emission = emission;
    this.diagnostics = diagnostics.slice();
    this.exitCode = exitCode;
    this.message = message;
    this.sourceMapJson = sourceMapJson;
    this.diagnosticsJson = DiagnosticStructuredOutput.toJson(diagnostics);
  }
}

function typeTextOf(node: TypeNode | null): string {
  return node === null ? '' : 'type';
}

function collectModuleFacts(program: ProgramNode, sourceFile: string,
                            moduleId: ModuleId, legacyLanguage: boolean,
                            isExternal?: (raw: string) => boolean,
                            resolveModule?: (raw: string) => string | null): ModuleFacts {
  const imports: ResolvedImport[] = [];
  const exports: ExportInterface[] = [];
  for (let i = 0; i < program.statements.length; i++) {
    const stmt = program.statements[i];
    if (stmt instanceof ImportDeclaration) {
      const importDecl = stmt as ImportDeclaration;
      const raw = importDecl.modulePath;
      let kind = ExternalModuleKind.IMPLEMENTATION;
      let resolved: ModuleId;
      if (legacyLanguage && raw.startsWith('std/')) {
        kind = ExternalModuleKind.STDLIB;
        resolved = new ModuleId('std.' + raw.substring('std/'.length));
      } else if (isExternal !== undefined && isExternal(raw)) {
        kind = ExternalModuleKind.HOST;
        resolved = new ModuleId(raw);
      } else if (resolveModule !== undefined) {
        const target = resolveModule(raw);
        if (target === null) { throw new Error('Unresolved implementation import: ' + raw); }
        resolved = new ModuleId(target);
      } else {
        let spec = raw;
        while (spec.startsWith('../')) {
          spec = spec.substring(3);
        }
        while (spec.startsWith('./')) {
          spec = spec.substring(2);
        }
        if (spec.endsWith('.deal')) {
          spec = spec.substring(0, spec.length - '.deal'.length);
        }
        resolved = new ModuleId(spec.replace(/\//g, '.'));
      }
      imports.push(new ResolvedImport(importDecl.alias, raw, resolved, kind));
    } else if (stmt instanceof ExportDeclaration) {
      const declared = (stmt as ExportDeclaration).declaration;
      if (declared instanceof FunctionDeclaration) {
        exports.push(new ExportInterface((declared as FunctionDeclaration).name,
          typeTextOf((declared as FunctionDeclaration).returnType)));
      } else if (declared instanceof ClassDeclaration) {
        const classDecl = declared as ClassDeclaration;
        exports.push(new ExportInterface(classDecl.name, 'class'));
        if (classDecl.isJsonable()) {
          exports.push(new ExportInterface(classDecl.name + '$fromJson',
            '(string) => ' + classDecl.name + ' | null'));
          exports.push(new ExportInterface(classDecl.name + '$toJson',
            '(' + classDecl.name + ') => string'));
        }
      }
    }
  }
  return new ModuleFacts(imports, exports);
}

export function compileProjectSource(sourceText: string, sourceFile: string,
                                     rootDir: string): CompileProjectResult {
  const profile = SemanticProfile.DEAL_V1_5_BINARY64;
  const interfaceHash = '0000000000000000000000000000000000000000000000000000000000000000';
  const capabilityRegistryHash = '0000000000000000000000000000000000000000000000000000000000000000';

  const lexer = new Lexer(sourceText, sourceFile);
  const lexResult = lexer.tokenize();
  const parser = new Parser(lexResult.tokens, sourceFile, lexResult.directiveEvents);
  const parseResult = parser.parse();
  const syntaxDiagnostics = lexResult.diagnostics.concat(parseResult.diagnostics);
  if (syntaxDiagnostics.length > 0) {
    return new CompileProjectResult(null, syntaxDiagnostics, 1);
  }
  const checks = checkProgram(parseResult.program, sourceFile);
  if (checks.diagnostics.length > 0) {
    return new CompileProjectResult(null, checks.diagnostics, 1);
  }
  const moduleId = new ModuleId('main');
  const outputRoot = rootDir.length > 0 ? rootDir : 'out';
  const moduleRoot = SourceMapPaths.dirnameOf(sourceFile);
  const configuredRootText = SourceMapPaths.basenameOf(moduleRoot);
  const relativeComponents = [SourceMapPaths.basenameOf(sourceFile)];
  const projectIdentity = new ProjectModuleIdentity(configuredRootText, '', relativeComponents);
  const classification: ModuleClassification = (path: string) => {
    if (path.length === 0) {
      return ModuleIdentityBuiltin.INSTANCE;
    }
    if (path === moduleId.path || path === sourceFile) {
      return new ModuleIdentityProject(projectIdentity);
    }
    return null;
  };
  const identifiedChecks = checkProgramIdentified(parseResult.program, sourceFile,
    moduleId.path, classification);
  if (identifiedChecks.diagnostics.length > 0) {
    return new CompileProjectResult(null, identifiedChecks.diagnostics, 1);
  }
  const facts = collectModuleFacts(parseResult.program, sourceFile, moduleId, true);
  const input = new CheckedModuleInput(moduleId, sourceFile, parseResult.program,
    identifiedChecks, facts.imports, facts.exports, CheckedModuleKind.IMPLEMENTATION);
  const allocator = SemanticIdAllocator.over([moduleId]);
  const lowering = lowerModule(input, profile, interfaceHash, capabilityRegistryHash,
    allocator);
  if (lowering.unit === null) {
    const message = lowering.diagnostics.length > 0 ? lowering.diagnostics[0] : 'unknown';
    return new CompileProjectResult(null, [], 1, message);
  }
  const units = new Map<ModuleId, LoweredModuleUnit>();
  units.set(moduleId, lowering.unit);
  const tables = new Map<ModuleId, StructuredBodyTable>();
  tables.set(moduleId, lowering.table as StructuredBodyTable);
  const registries = new Map<ModuleId, ClassFactoryRegistry>();
  registries.set(moduleId, lowering.registry as ClassFactoryRegistry);
  const sourceFiles = new Map<ModuleId, JsSourceFile>();
  const displayName = SourceMapPaths.sourceDisplay(sourceFile, outputRoot);
  sourceFiles.set(moduleId, new JsSourceFile(sourceFile, displayName));
  const emission = emitProductionProject(new JsEmissionInput(units, tables, registries,
    sourceFiles, moduleId, true));
  const artifact = emission.modules[0];
  const mapGenerator = new SourceMapGenerator();
  for (let i = 0; i < artifact.mappings.length; i++) {
    const m = artifact.mappings[i];
    mapGenerator.emitStatement(m.generatedLine, m.generatedColumn, m.sourceLine,
      m.sourceColumn);
  }
  const generatedDisplay = SourceMapPaths.generatedDisplay(outputRoot,
    outputRoot.length > 0 && !outputRoot.endsWith('/') ? outputRoot + '/main.js' : 'main.js');
  const sourceMapJson = mapGenerator.toJson(displayName, generatedDisplay);
  return new CompileProjectResult(emission, [], 0, '', sourceMapJson);
}

// ---------------------------------------------------------------------------
// Multi-module lowering: one allocator, one callee-entry index, one
// declared-parameter index across the checked project closure.
// ---------------------------------------------------------------------------

class ProjectLowering {
  readonly units: Map<ModuleId, LoweredModuleUnit> | null;
  readonly tables: Map<ModuleId, StructuredBodyTable>;
  readonly registries: Map<ModuleId, ClassFactoryRegistry>;
  readonly message: string;
  readonly diagnostics: CompilerDiagnostic[];

  constructor(units: Map<ModuleId, LoweredModuleUnit> | null,
              tables: Map<ModuleId, StructuredBodyTable>,
              registries: Map<ModuleId, ClassFactoryRegistry>, message: string,
              diagnostics: CompilerDiagnostic[] = []) {
    this.units = units;
    this.tables = tables;
    this.registries = registries;
    this.message = message;
    this.diagnostics = diagnostics.slice();
  }
}

function lowerProjectModules(registry: ModuleRegistry, ordered: string[],
                             selectedEntry: string, profile: SemanticProfile, interfaceHash: string,
                             capabilityRegistryHash: string,
                             allocator: SemanticIdAllocator,
                             externalsMap: Map<string, string>,
                             hostClassLayouts: Map<string, ClassLayout>,
                             constructionEntries: Map<string, Map<string, number>>): ProjectLowering {
  const tables = new Map<ModuleId, StructuredBodyTable>();
  const registries = new Map<ModuleId, ClassFactoryRegistry>();
  const units = new Map<ModuleId, LoweredModuleUnit>();
  const calleeEntries = new Map<string, Map<string, OpId>>();
  const paramIndex = new Map<string, Map<string, (Span | null)[]>>();
  const paramSourceIds = new Map<string, string>();
  for (let i = 0; i < ordered.length; i++) {
    paramIndex.set(ordered[i], registry.declaredParameterIndex(ordered[i]));
    paramSourceIds.set(ordered[i], registry.sourceFileOf(ordered[i]));
  }
  let currentStage = '';
  const projectClassFacts = new Map<string, ProjectClassFact>();
  try {
    for (let i = 0; i < ordered.length; i++) {
      const probe = registry.checkedResultOf(ordered[i]);
      const probeHits: string[] = [];
      probe.typeMap.forEach((type: DealType, node: Object) => {
        if (type instanceof TypeErrorType) {
          const n = node as ExpressionNode;
          probeHits.push(n.span.startLine + ':' + n.span.startColumn);
        }
      });
      if (probeHits.length > 0) {
        throw new Error('checker sentinel probes in ' + ordered[i] + ': '
          + probeHits.slice(0, 8).join(', '));
      }
      const path = ordered[i];
      currentStage = path;
      const moduleId = new ModuleId(path);
      const checks = registry.checkedResultOf(path);
      const program = registry.programOf(path);
      const facts = collectModuleFacts(program, registry.sourceFileOf(path), moduleId,
        profile !== SemanticProfile.DEAL_V1_6_BINARY64,
        (raw: string): boolean => externalsMap.has(raw),
        (raw: string): string | null => registry.resolveSpecifier(raw, path));
      const lowerer = new ModuleLowerer(moduleId, registry.sourceFileOf(path),
        checks as never, allocator, true, true, true, false, false, false,
        program.span, true, true, profile, path === selectedEntry);
      lowerer.setConstructionEntries(constructionEntries.get(path) as Map<string, number>);
      lowerer.setModuleImports(facts.imports);
      lowerer.setModuleExports(facts.exports);
      lowerer.setCalleeExternalEntries(calleeEntries);
      lowerer.setDeclaredParameterAnnotations(paramIndex, paramSourceIds);
      lowerer.setProjectClassFacts(projectClassFacts);
      lowerer.setHostClassLayouts(hostClassLayouts);
      lowerer.lowerModuleBody(program.statements);
      const imports: ModuleId[] = [];
      for (let j = 0; j < facts.imports.length; j++) {
        imports.push(facts.imports[j].resolvedModuleId);
      }
      const builtUnit = lowerer.buildUnit(imports, profile, interfaceHash,
        capabilityRegistryHash);
      const contractFailure = validateArrayJoinContracts(builtUnit.ops, path,
        profile.name, builtUnit.formatVersion)
        || validateForEachContracts(builtUnit.ops, lowerer.bodyTableOf(), path,
          profile.name, builtUnit.formatVersion);
      if (contractFailure !== null) {
        return new ProjectLowering(null, tables, registries, '', [contractFailure]);
      }
      units.set(moduleId, builtUnit);
      tables.set(moduleId, lowerer.bodyTableOf());
      registries.set(moduleId, builtUnit.classFactories);
      const factoryClassById = new Map<OpId, string>();
      for (let k = 0; k < builtUnit.ops.length; k++) {
        const candidate = builtUnit.ops[k];
        if (candidate.payload instanceof ClassFactoryPayload) {
          factoryClassById.set(candidate.opId,
            (candidate.payload as ClassFactoryPayload).classId.text());
        }
      }
      builtUnit.classLayouts.forEach((layout: ClassLayout, text: string) => {
        if (!projectClassFacts.has(text)) {
          let factoryEntry = -1;
          builtUnit.classFactories.factories.forEach((factoryOpId: OpId,
            entryId: ClassFactoryId) => {
            if (factoryEntry >= 0) {
              return;
            }
            if (factoryClassById.get(factoryOpId) === text) {
              factoryEntry = entryId.id;
            }
          });
          if (factoryEntry >= 0) {
            projectClassFacts.set(text, new ProjectClassFact(path, factoryEntry,
              layout));
          }
        }
      });
      calleeEntries.set(path, lowerer.recordedEntriesOf());
    }
  } catch (error) {
    return new ProjectLowering(null, tables, registries,
      'lowering failed (' + currentStage + '): '
        + (error instanceof Error ? error.message : String(error)));
  }
  return new ProjectLowering(units, tables, registries, '');
}

export function compileProjectJson(projectJson: string): string {
  return compileProjectReport(projectJson, false);
}

// Opt-in projection of the very same admitted, emitted project. Rejected and
// operational reports keep their existing shape and never publish a schema.
export function compileProjectWithCheckpointJson(projectJson: string): string {
  return compileProjectReport(projectJson, true);
}

function compileProjectReport(projectJson: string, checkpoint: boolean): string {
  let descriptor: ProjectDescriptor;
  try {
    descriptor = JSON.parse(projectJson) as ProjectDescriptor;
  } catch (error) {
    return '{"profile":null,"diagnostics":' + DiagnosticStructuredOutput.toJson([])
      + ',"modules":null,"internalError":'
      + JSON.stringify('bad project descriptor: '
        + (error instanceof Error ? error.message : String(error))) + '}';
  }
  try {
    return compileDescriptor(descriptor, false, checkpoint);
  } catch (error) {
    return '{"profile":null,"diagnostics":' + DiagnosticStructuredOutput.toJson([])
      + ',"modules":null,"internalError":'
      + JSON.stringify('compile failed: '
        + (error instanceof Error ? error.message : String(error))) + '}';
  }
}

export function inspectProjectJson(descriptorJson: string): string {
  let descriptor: ProjectDescriptor;
  try {
    descriptor = JSON.parse(descriptorJson) as ProjectDescriptor;
  } catch (error) {
    return '{"profile":null,"diagnostics":' + DiagnosticStructuredOutput.toJson([])
      + ',"modules":null,"internalError":'
      + JSON.stringify('bad project descriptor: '
        + (error instanceof Error ? error.message : String(error))) + '}';
  }
  try {
    return compileDescriptor(descriptor, true);
  } catch (error) {
    return '{"profile":null,"diagnostics":' + DiagnosticStructuredOutput.toJson([])
      + ',"modules":null,"internalError":'
      + JSON.stringify('compile failed: '
        + (error instanceof Error ? error.message : String(error))) + '}';
  }
}

interface ModuleIdentityRoot {
  configuredText: string;
  normalizedPath: string;
  relativeComponents?: string[];
}

class ProjectDependencyGraph {
  readonly nodes: string[];
  readonly edges: Record<string, string[]>;
  readonly implementations: Record<string, string>;
  readonly declarations: Record<string, string>;

  constructor(nodes: string[], edges: Record<string, string[]>,
              implementations: Record<string, string>, declarations: Record<string, string>) {
    this.nodes = nodes;
    this.edges = edges;
    this.implementations = implementations;
    this.declarations = declarations;
  }
}

class ProjectDescriptor {
  readonly languageVersion?: string;
  readonly projectRoot?: string;
  readonly entryModule?: string;
  readonly moduleRootText: string;
  readonly outputRoot: string;
  readonly modules: Record<string, string>;
  readonly sourceFiles: Record<string, string>;
  readonly externals: Record<string, string>;
  readonly externalSourceFiles?: Record<string, string>;
  readonly resolvedImportTargets?: Record<string, Record<string, string>>;
  readonly moduleIdentityRoots?: Record<string, ModuleIdentityRoot>;
  readonly moduleCheckOrder?: string[];
  readonly dependencyGraph?: ProjectDependencyGraph;

  constructor(moduleRootText: string, outputRoot: string, modules: Record<string, string>,
              sourceFiles: Record<string, string>, externals: Record<string, string>) {
    this.moduleRootText = moduleRootText;
    this.outputRoot = outputRoot;
    this.modules = modules;
    this.sourceFiles = sourceFiles;
    this.externals = externals;
  }
}

class ProjectOrder {
  readonly implementations: string[];
  readonly constructionEntries: Map<string, Map<string, number>>;

  constructor(implementations: string[], constructionEntries: Map<string, Map<string, number>>) {
    this.implementations = implementations;
    this.constructionEntries = constructionEntries;
  }
}

function projectOrder(descriptor: ProjectDescriptor, registry: ModuleRegistry,
                      paths: string[]): ProjectOrder {
  const graph = descriptor.dependencyGraph;
  const programs = new Map<string, ProgramNode>();
  const implementationIds = new Map<string, string>();
  const declarationIds = new Map<string, string>();
  const edges = new Map<string, string[]>();
  const nodes: string[] = [];
  if (graph !== undefined) {
    nodes.push(...graph.nodes);
    for (let i = 0; i < nodes.length; i++) {
      const node = nodes[i];
      const implementation = graph.implementations[node];
      const declaration = graph.declarations[node];
      if ((implementation === undefined) === (declaration === undefined)) {
        throw new Error('dependency node must have exactly one provider: ' + node);
      }
      if (implementation !== undefined) { implementationIds.set(node, implementation); }
      else { declarationIds.set(node, declaration); }
      edges.set(node, graph.edges[node] === undefined ? [] : graph.edges[node]);
    }
  } else {
    // Descriptor callers retain their explicit frontend check-order contract.
    // Semantic allocation still follows the complete resolved graph, not the
    // registry's demand-driven checker completion order.
    for (let i = 0; i < paths.length; i++) {
      const node = 'implementation:' + paths[i];
      nodes.push(node);
      implementationIds.set(node, paths[i]);
    }
  }
  for (let i = 0; i < nodes.length; i++) {
    const node = nodes[i];
    const implementation = implementationIds.get(node);
    const declaration = declarationIds.get(node);
    let program: ProgramNode;
    if (implementation !== undefined) {
      const file = registry.sourceFileOf(implementation);
      const lexed = new Lexer(registry.sourceOf(implementation), file, false, true).tokenize();
      program = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse().program;
    } else {
      if (declaration === undefined) { throw new Error('missing declaration provider: ' + node); }
      program = registry.externalProgramOf(declaration);
    }
    programs.set(node, program);
    if (graph !== undefined) { continue; }
    const targets: string[] = [];
    for (let j = 0; j < program.statements.length; j++) {
      const statement = program.statements[j];
      if (!(statement instanceof ImportDeclaration)) { continue; }
      const raw = statement.modulePath;
      if (registry.externalModuleIds().includes(raw)) {
        const target = 'declaration:' + raw;
        if (!declarationIds.has(target)) {
          nodes.push(target);
          declarationIds.set(target, raw);
        }
        targets.push(target);
      } else {
        const selected = registry.resolveSpecifier(raw,
          implementation === undefined ? declaration as string : implementation);
        if (selected !== null) { targets.push('implementation:' + selected); }
      }
    }
    edges.set(node, targets);
  }
  const order = ModuleDependencyOrder.initializationOrder(nodes, edges);
  const ids = order.map((node: string) => new ModuleId(node));
  // This is the checked-project builder's allocator, deliberately separate
  // from the implementation lowering allocator. Coordinates are statement
  // ordinal / CLASS_FACTORY / synthetic ordinal 0, including HOST exports.
  const allocator = SemanticIdAllocator.over(ids);
  const implementations: string[] = [];
  const constructionEntries = new Map<string, Map<string, number>>();
  for (let i = 0; i < order.length; i++) {
    const node = order[i];
    const implementation = implementationIds.get(node);
    const entries = new Map<string, number>();
    const program = programs.get(node);
    if (program === undefined) { throw new Error('missing module facts: ' + node); }
    for (let j = 0; j < program.statements.length; j++) {
      const statement = program.statements[j];
      if (!(statement instanceof ExportDeclaration)) { continue; }
      const declaration = statement.declaration;
      if (declaration instanceof ClassDeclaration) {
        if (entries.has(declaration.name)) { throw new Error('duplicate exported class: ' + declaration.name); }
        entries.set(declaration.name, allocator.nextClassFactoryId(ids[i], j, 0).id);
      }
    }
    if (implementation !== undefined) {
      implementations.push(implementation);
      constructionEntries.set(implementation, entries);
    }
  }
  return new ProjectOrder(implementations, constructionEntries);
}

// RuntimeDeclarationProjection's export map only: Java String comparison is
// UTF-16 code-unit order, not locale or Unicode scalar order. Class/field plans
// and construction entries are deliberately not sorted here.
export function runtimeDeclaredExports(exports: Map<string, DealType>): Map<string, RuntimeDescriptor> {
  const entry = new Map<string, RuntimeDescriptor>();
  const names = Array.from(exports.keys()).sort((left: string, right: string): number => {
    const length = Math.min(left.length, right.length);
    for (let j = 0; j < length; j++) {
      const difference = left.charCodeAt(j) - right.charCodeAt(j);
      if (difference !== 0) { return difference; }
    }
    return left.length - right.length;
  });
  for (let j = 0; j < names.length; j++) {
    const type = exports.get(names[j]);
    if (type === undefined) { throw new Error('missing declared export: ' + names[j]); }
    entry.set(names[j], ContainerPayloadDescriptors.resultDescriptorOf(type));
  }
  return entry;
}

function projectCycleDiagnostics(descriptor: ProjectDescriptor): CompilerDiagnostic[] {
  const graph = descriptor.dependencyGraph;
  if (graph === undefined) { return []; }
  const edges = new Map<string, string[]>();
  const edgeSpans = new Map<string, Map<string, Span>>();
  const programSpans = new Map<string, Span>();
  for (let i = 0; i < graph.nodes.length; i++) {
    const node = graph.nodes[i];
    const implementation = graph.implementations[node];
    const declaration = graph.declarations[node];
    const provider = implementation === undefined ? declaration : implementation;
    const source = implementation === undefined ? descriptor.externals[provider] : descriptor.modules[provider];
    if (source === undefined) { throw new Error('missing dependency source: ' + node); }
    const lexed = new Lexer(source, node, false, true).tokenize();
    const parsed = new Parser(lexed.tokens, node, lexed.directiveEvents, true).parse();
    programSpans.set(node, parsed.program.span);
    const targets = graph.edges[node] === undefined ? [] : graph.edges[node];
    edges.set(node, targets);
    const spans = new Map<string, Span>();
    const resolved = descriptor.resolvedImportTargets === undefined
      ? undefined : descriptor.resolvedImportTargets[provider];
    for (let j = 0; j < parsed.program.statements.length; j++) {
      const statement = parsed.program.statements[j];
      if (!(statement instanceof ImportDeclaration)) { continue; }
      const target = resolved === undefined ? undefined : resolved[statement.modulePath];
      for (let k = 0; k < targets.length; k++) {
        if (graph.implementations[targets[k]] === target || graph.declarations[targets[k]] === target) {
          if (target !== undefined) { spans.set(targets[k], statement.span); }
        }
      }
    }
    edgeSpans.set(node, spans);
  }
  return ModuleDependencyOrder.importCycleDiagnostics(graph.nodes, edges, edgeSpans, programSpans);
}

function externalSourcePaths(descriptor: ProjectDescriptor): Map<string, string> | null {
  const paths = descriptor.externalSourceFiles;
  return paths === undefined ? null : new Map<string, string>(Object.entries(paths));
}

function projectDiagnostics(descriptor: ProjectDescriptor,
                            diagnostics: CompilerDiagnostic[]): string {
  if (descriptor.languageVersion !== '1.6') {
    return DiagnosticStructuredOutput.toJson(diagnostics);
  }
  const sources = new Map<string, string>();
  const keys = Object.keys(descriptor.modules);
  for (let i = 0; i < keys.length; i++) {
    const path = keys[i];
    const file = descriptor.sourceFiles === undefined || descriptor.sourceFiles[path] === undefined
      ? 'src/' + path.replace(/\./g, '/') + '.deal' : descriptor.sourceFiles[path];
    sources.set(file, descriptor.modules[path]);
  }
  const externalSources = externalSourcePaths(descriptor);
  const externalKeys = Object.keys(descriptor.externals);
  for (let i = 0; i < externalKeys.length; i++) {
    const specifier = externalKeys[i];
    const file = externalSources?.get(specifier) ?? specifier + '.d.deal';
    sources.set(file, descriptor.externals[specifier]);
  }
  return DiagnosticStructuredOutput.toV3Json(diagnostics, sources, [], true,
    descriptor.projectRoot);
}

function entryDiagnostics(program: ProgramNode): CompilerDiagnostic[] {
  for (let i = 0; i < program.statements.length; i++) {
    const statement = program.statements[i];
    if (!(statement instanceof ExportDeclaration)) { continue; }
    const declaration = (statement as ExportDeclaration).declaration;
    if (declaration instanceof FunctionDeclaration) {
      const fn = declaration as FunctionDeclaration;
      if (fn.name !== 'main') { continue; }
      if (fn.params.length === 0 && !fn.isAsync && fn.returnType instanceof NamedType
          && (fn.returnType as NamedType).name === 'void') { return []; }
    } else if (!(declaration instanceof ClassDeclaration)
        || (declaration as ClassDeclaration).name !== 'main') { continue; }
    return [CompilerDiagnostic.error(DiagnosticCode.E2011,
      "Entry module 'main' must have non-async signature '(): void'", program.span.range())];
  }
  return [CompilerDiagnostic.error(DiagnosticCode.E2012,
    "Entry module must export 'main' with non-async signature '(): void'", program.span.range())];
}

function parseProjectSource(source: string, file: string,
                            diagnostics: CompilerDiagnostic[]): ProgramNode | null {
  const lexed = new Lexer(source, file, false, true).tokenize();
  diagnostics.push(...lexed.diagnostics);
  if (lexed.diagnostics.some((diagnostic: CompilerDiagnostic) => diagnostic.severity === 'error')) {
    return null;
  }
  const parsed = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse();
  diagnostics.push(...parsed.diagnostics,
    ...ModuleShapeValidator.validate(parsed.program, file.endsWith('.d.deal')));
  return parsed.program;
}

function compileDescriptor(descriptor: ProjectDescriptor, diagnosticsOnly: boolean = false,
                           checkpoint: boolean = false): string {
  const isV16 = descriptor.languageVersion === '1.6';
  const profile = isV16 ? SemanticProfile.DEAL_V1_6_BINARY64 : SemanticProfile.DEAL_V1_5_BINARY64;
  const reportStart = isV16 ? '{"profile":"DEAL_V1_6",' : '{"profile":"DEAL_V1_5",';
  const interfaceHash = '0000000000000000000000000000000000000000000000000000000000000000';
  const capabilityRegistryHash = '0000000000000000000000000000000000000000000000000000000000000000';
  const inputs: ProjectModuleInput[] = [];
  const paths: string[] = [];
  const moduleKeys = Object.keys(descriptor.modules);
  for (let i = 0; i < moduleKeys.length; i++) {
    paths.push(moduleKeys[i]);
    const file = descriptor.sourceFiles === undefined
      ? '' : (descriptor.sourceFiles[moduleKeys[i]] === undefined
        ? '' : descriptor.sourceFiles[moduleKeys[i]]);
    const root = descriptor.moduleIdentityRoots === undefined
      ? undefined : descriptor.moduleIdentityRoots[moduleKeys[i]];
    inputs.push(new ProjectModuleInput(moduleKeys[i], descriptor.modules[moduleKeys[i]], file,
      root === undefined ? '' : root.configuredText,
      root === undefined ? '' : root.normalizedPath,
      root === undefined || root.relativeComponents === undefined ? null : root.relativeComponents));
  }
  const ordered: string[] = [];
  const diagnostics: CompilerDiagnostic[] = [];
  const entry = descriptor.entryModule === undefined ? paths[paths.length - 1] : descriptor.entryModule;
  let entryProgram: ProgramNode | null = null;
  const externalSources = isV16 ? externalSourcePaths(descriptor) : null;
  if (isV16) {
    if (entry === undefined || !paths.includes(entry)) {
      throw new Error('unknown entry module ' + entry);
    }
    const declarationPrograms: ProgramNode[] = [];
    for (const input of inputs) {
      const program = parseProjectSource(input.source, input.sourceFile, diagnostics);
      if (input.path === entry) { entryProgram = program; }
      if (program !== null && input.sourceFile.endsWith('.d.deal')) {
        declarationPrograms.push(program);
      }
    }
    for (const specifier of Object.keys(descriptor.externals)) {
      const file = externalSources?.get(specifier) ?? specifier + '.d.deal';
      const program = parseProjectSource(descriptor.externals[specifier], file, diagnostics);
      if (program !== null && file.endsWith('.d.deal')) {
        declarationPrograms.push(program);
      }
    }
    if (diagnostics.length > 0) {
      return reportStart + '"diagnostics":' + projectDiagnostics(descriptor, diagnostics)
        + ',"modules":null,"internalError":null}';
    }
    // The JVM extracts declaration signatures after discovery, before validating main.
    for (const program of declarationPrograms) {
      diagnostics.push(...ModuleShapeValidator.validateDeclarationFile(program));
    }
    if (diagnostics.length > 0) {
      return reportStart + '"diagnostics":' + projectDiagnostics(descriptor, diagnostics)
        + ',"modules":null,"internalError":null}';
    }
    if (diagnostics.length === 0 && entryProgram !== null) {
      diagnostics.push(...entryDiagnostics(entryProgram));
    }
  }
  if (isV16) {
    const cycles = projectCycleDiagnostics(descriptor);
    if (cycles.length > 0) {
      return reportStart + '"diagnostics":' + projectDiagnostics(descriptor, diagnostics.concat(cycles))
        + ',"modules":null,"internalError":null}';
    }
  }
  const externalsMap = new Map<string, string>(Object.entries(descriptor.externals));
  let resolvedTargets: Map<string, Map<string, string>> | null = null;
  if (isV16 && descriptor.resolvedImportTargets !== undefined) {
    resolvedTargets = new Map<string, Map<string, string>>();
    const importerEntries = Object.entries(descriptor.resolvedImportTargets);
    for (let i = 0; i < importerEntries.length; i++) {
      const importer = importerEntries[i][0];
      const edges = importerEntries[i][1];
      resolvedTargets.set(importer, new Map<string, string>(Object.entries(edges)));
    }
  }
  let registry: ModuleRegistry;
  try {
    registry = new ModuleRegistry(inputs, descriptor.moduleRootText,
      new StdlibStubResolver(), externalsMap, externalSources, !isV16, resolvedTargets);
  } catch (error) {
    if (isV16 && error instanceof CheckFailed) {
      return reportStart + '"diagnostics":' + projectDiagnostics(descriptor, error.diagnostics)
        + ',"modules":null,"internalError":null}';
    }
    if (error instanceof Error) {
      throw error;
    }
    throw new Error(String(error));
  }
  try {
    diagnostics.push(...registry.checkExternalDeclarations());
    const checkOrder = isV16 && descriptor.moduleCheckOrder !== undefined
      ? descriptor.moduleCheckOrder : paths;
    for (let i = 0; i < checkOrder.length; i++) {
      const checked = registry.checkModule(checkOrder[i]);
      for (let j = 0; j < checked.diagnostics.length; j++) {
        diagnostics.push(checked.diagnostics[j]);
      }
    }
    // Completion order is not semantic allocation order.
  } catch (error) {
    if (error instanceof CheckFailed) {
      const failed = error as CheckFailed;
      const doc = projectDiagnostics(descriptor, failed.diagnostics);
      return reportStart + '"diagnostics":' + doc + ',"modules":null,'
        + '"internalError":null}';
    }
    throw new Error(error instanceof Error ? error.message : String(error));
  }
  if (diagnostics.length > 0) {
    const doc = projectDiagnostics(descriptor, diagnostics);
    return reportStart + '"diagnostics":' + doc + ',"modules":null,'
      + '"internalError":null}';
  }
  const emptyDoc = projectDiagnostics(descriptor, []);
  if (diagnosticsOnly) {
    return reportStart + '"diagnostics":' + emptyDoc + ',"modules":null,'
      + '"internalError":null}';
  }
  const plan = projectOrder(descriptor, registry, paths);
  ordered.push(...plan.implementations);
  const allocator = SemanticIdAllocator.over(ordered.map((p: string) => new ModuleId(p)));
  const units = new Map<ModuleId, LoweredModuleUnit>();
  const tables = new Map<ModuleId, StructuredBodyTable>();
  const registries = new Map<ModuleId, ClassFactoryRegistry>();
  const sourceFiles = new Map<ModuleId, JsSourceFile>();
  const hostClassLayouts = new Map<string, ClassLayout>();
  for (let i = 0; i < registry.externalModuleIds().length; i++) {
    const specifier = registry.externalModuleIds()[i];
    registry.externalClassesOf(specifier).forEach((symbol: ClassSymbol, name: string) => {
      const fields = registry.externalClassFieldsOf(specifier, name);
      if (fields === null) {
        return;
      }
      const layouts: ClassFieldLayout[] = [];
      for (let j = 0; j < fields.length; j++) {
        layouts.push(new ClassFieldLayout(fields[j].name, fields[j].descriptor,
          fields[j].required, ConstructionProvider.HOST_DECLARATION, fields[j].readonly));
      }
      const classId = new ClassId(DescriptorService.semanticModulePath(symbol.identity), name);
      hostClassLayouts.set(classId.text(), new ClassLayout(classId, layouts));
    });
  }
  const emittingEntry = isV16 ? entry : ordered[ordered.length - 1];
  const lowered = lowerProjectModules(registry, ordered, emittingEntry, profile, interfaceHash,
    capabilityRegistryHash, allocator, externalsMap, hostClassLayouts, plan.constructionEntries);
  if (lowered.diagnostics.length > 0) {
    return reportStart + '"diagnostics":' + projectDiagnostics(descriptor, lowered.diagnostics)
      + ',"modules":null,"internalError":null}';
  }
  if (lowered.units === null) {
    return reportStart + '"diagnostics":'
      + emptyDoc + ',"modules":null,"internalError":'
      + JSON.stringify(lowered.message) + '}';
  }
  lowered.units.forEach((unit: LoweredModuleUnit, moduleId: ModuleId) => {
    units.set(moduleId, unit);
    const path = moduleId.path;
    tables.set(moduleId, lowered.tables.get(moduleId) as StructuredBodyTable);
    registries.set(moduleId, lowered.registries.get(moduleId) as ClassFactoryRegistry);
    const sourceId = registry.sourceFileOf(path);
    const root = descriptor.outputRoot.length > 0 ? descriptor.outputRoot : 'out';
    sourceFiles.set(moduleId, new JsSourceFile(sourceId,
      SourceMapPaths.sourceDisplay(sourceId, root)));
  });
  const hostDeclarations = new Map<string, Map<string, RuntimeDescriptor>>();
  for (let i = 0; i < registry.externalModuleIds().length; i++) {
    const specifier = registry.externalModuleIds()[i];
    hostDeclarations.set(specifier, runtimeDeclaredExports(registry.externalExportTypesOf(specifier)));
  }
  let emission: JsProjectEmission;
  try {
    emission = emitProductionProject(new JsEmissionInput(units, tables, registries,
      sourceFiles, new ModuleId(emittingEntry), true, hostDeclarations, hostClassLayouts));
  } catch (error) {
    if (!(error instanceof InvalidArtifactPathFailure)) {
      if (error instanceof Error) { throw error; }
      throw new Error(String(error));
    }
    // ProductionProjectEmission owns projection of this originless structural
    // artifact rejection. It is not a filesystem/publication failure.
    const origin = 'ProductionProjectEmission SHARED_EMITTER_COVERAGE (' + error.message + ')';
    const irVersion = LoweredModuleUnit.FORMAT_VERSION;
    const diagnostic = CompilerDiagnostic.error(DiagnosticCode.E6005,
      "Common semantic lowering failed: module '" + emittingEntry
        + "', capability MODULES, validatorRule SHARED_EMITTER_COVERAGE, semanticProfile " + profile.name
        + ', irVersion ' + irVersion + ', origin ' + origin, DiagnosticRange.synthetic(''))
      .withFacts(new DiagnosticFacts('lowering.contract-violation', 'lowering', '', '', [])
        .withLowering(new LoweringContext(emittingEntry, 'MODULES', 'SHARED_EMITTER_COVERAGE',
          profile.name, irVersion, origin)));
    return reportStart + '"diagnostics":' + projectDiagnostics(descriptor, [diagnostic])
      + ',"modules":null,"internalError":null}';
  }
  let modulesJson = '[';
  for (let i = 0; i < emission.modules.length; i++) {
    const artifact = emission.modules[i];
    const moduleSourceFile = sourceFiles.get(artifact.moduleId);
    const displayName = moduleSourceFile === undefined
      ? artifact.moduleId.path : SourceMapPaths.sourceDisplay(moduleSourceFile.sourceId,
        descriptor.outputRoot.length > 0 ? descriptor.outputRoot : 'out');
    const mapGenerator = new SourceMapGenerator();
    for (let j = 0; j < artifact.mappings.length; j++) {
      const m = artifact.mappings[j];
      mapGenerator.emitStatement(m.generatedLine, m.generatedColumn, m.sourceLine,
        m.sourceColumn);
    }
    const root = descriptor.outputRoot.length > 0 ? descriptor.outputRoot : 'out';
    const generatedPath = root.endsWith('/')
      ? root + artifact.artifactRelativePath : root + '/' + artifact.artifactRelativePath;
    const mapJson = mapGenerator.toJson(displayName,
      SourceMapPaths.generatedDisplay(root, generatedPath));
    if (i > 0) {
      modulesJson += ',';
    }
    modulesJson += '{"modulePath":' + JSON.stringify(artifact.moduleId.path)
      + ',"sourcePath":' + JSON.stringify(artifact.artifactRelativePath)
      + ',"js":' + JSON.stringify(artifact.source)
      + ',"mapJson":' + JSON.stringify(mapJson) + '}';
  }
  modulesJson += ']';
  let checkpointJson = '';
  if (checkpoint) {
    for (const artifact of emission.modules) {
      if (artifact.artifactRelativePath === 'checkpoint-schema.js') {
        throw new Error('checkpoint-schema.js conflicts with an implementation artifact');
      }
    }
    checkpointJson = ',"checkpointSchemaJs":' + JSON.stringify(renderCheckpointInventory(hostClassLayouts, units));
  }
  return reportStart + '"diagnostics":' + emptyDoc + ','
    + '"modules":' + modulesJson + ',"internalError":null' + checkpointJson + '}';
}
