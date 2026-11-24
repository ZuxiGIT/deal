// Project orchestration — the minimal js-backend compile entry: manifest
// parse, module scan, frontend check, lowering, and emission. Port of the
// js-relevant slice of deal.project + deal.module (single-module surface).

import { Lexer } from '../lexer/lexer';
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
  ClassDeclaration, StatementNode, TypeNode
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
import { CheckedModuleInput, CheckedModuleKind } from '../semantic/checked-input';
import { ClassSymbol } from '../checker/symbols';
import { SemanticIdAllocator } from '../semantic/ir/id-allocator';
import { lowerModule } from '../semantic/lowerer';
import { ModuleLowerer, ProjectClassFact } from '../semantic/module-lowerer';
import { ClassLayout, ClassFieldLayout } from '../semantic/ir/execution-binding';
import { ConstructionProvider } from '../semantic/ir/selectors';
import { ClassFactoryPayload } from '../semantic/ir/kind-payload';
import { LoweredModuleUnit, ClassFactoryRegistry } from '../semantic/ir/lowered-module-unit';
import { StructuredBodyTable } from '../semantic/ir/module-tail';
import {
  JsEmissionInput, JsSourceFile, JsProjectEmission, emitProductionProject
} from '../backend/js-emitter';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticStructuredOutput } from '../diagnostics/diagnostic-structured-output';
import { SourceMapGenerator, SourceMapPaths } from '../backend/source-map';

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
                            moduleId: ModuleId,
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
      if (raw.startsWith('std/')) {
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
  const facts = collectModuleFacts(parseResult.program, sourceFile, moduleId);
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

  constructor(units: Map<ModuleId, LoweredModuleUnit> | null,
              tables: Map<ModuleId, StructuredBodyTable>,
              registries: Map<ModuleId, ClassFactoryRegistry>, message: string) {
    this.units = units;
    this.tables = tables;
    this.registries = registries;
    this.message = message;
  }
}

function lowerProjectModules(registry: ModuleRegistry, ordered: string[],
                             profile: SemanticProfile, interfaceHash: string,
                             capabilityRegistryHash: string,
                             allocator: SemanticIdAllocator,
                             externalsMap: Map<string, string>,
                             hostClassLayouts: Map<string, ClassLayout>): ProjectLowering {
  const tables = new Map<ModuleId, StructuredBodyTable>();
  const registries = new Map<ModuleId, ClassFactoryRegistry>();
  const units = new Map<ModuleId, LoweredModuleUnit>();
  const calleeEntries = new Map<string, Map<string, OpId>>();
  const paramIndex = new Map<string, Map<string, (Span | null)[]>>();
  for (let i = 0; i < ordered.length; i++) {
    paramIndex.set(ordered[i], registry.declaredParameterIndex(ordered[i]));
  }
  let currentStage = '';
  const projectClassFacts = new Map<string, ProjectClassFact>();
  const constructionEntries = new Map<string, Map<string, number>>();
  let nextConstructionEntry: number = 0;
  for (let i = 0; i < ordered.length; i++) {
    const entries = new Map<string, number>();
    const statements = registry.programOf(ordered[i]).statements;
    for (let j = 0; j < statements.length; j++) {
      const statement = statements[j];
      if (!(statement instanceof ExportDeclaration)) { continue; }
      const declaration = (statement as ExportDeclaration).declaration;
      if (declaration instanceof ClassDeclaration) {
        entries.set((declaration as ClassDeclaration).name, nextConstructionEntry++);
      }
    }
    constructionEntries.set(ordered[i], entries);
  }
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
        (raw: string): boolean => externalsMap.has(raw),
        (raw: string): string | null => registry.resolveSpecifier(raw, path));
      const lowerer = new ModuleLowerer(moduleId, registry.sourceFileOf(path),
        checks as never, allocator, true, true, true, false, false, false,
        program.span, true, true);
      lowerer.setConstructionEntries(constructionEntries.get(path) as Map<string, number>);
      lowerer.setModuleImports(facts.imports);
      lowerer.setModuleExports(facts.exports);
      lowerer.setCalleeExternalEntries(calleeEntries);
      lowerer.setDeclaredParameterAnnotations(paramIndex);
      lowerer.setProjectClassFacts(projectClassFacts);
      lowerer.setHostClassLayouts(hostClassLayouts);
      lowerer.lowerModuleBody(program.statements);
      const imports: ModuleId[] = [];
      for (let j = 0; j < facts.imports.length; j++) {
        imports.push(facts.imports[j].resolvedModuleId);
      }
      const builtUnit = lowerer.buildUnit(imports, profile, interfaceHash,
        capabilityRegistryHash);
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
    return compileDescriptor(descriptor);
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

class ProjectDescriptor {
  readonly moduleRootText: string;
  readonly outputRoot: string;
  readonly modules: Record<string, string>;
  readonly sourceFiles: Record<string, string>;
  readonly externals: Record<string, string>;

  constructor(moduleRootText: string, outputRoot: string, modules: Record<string, string>,
              sourceFiles: Record<string, string>, externals: Record<string, string>) {
    this.moduleRootText = moduleRootText;
    this.outputRoot = outputRoot;
    this.modules = modules;
    this.sourceFiles = sourceFiles;
    this.externals = externals;
  }
}

function compileDescriptor(descriptor: ProjectDescriptor, diagnosticsOnly: boolean = false): string {
  const profile = SemanticProfile.DEAL_V1_5_BINARY64;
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
    inputs.push(new ProjectModuleInput(moduleKeys[i], descriptor.modules[moduleKeys[i]], file));
  }
  const externalsMap = new Map<string, string>(Object.entries(descriptor.externals));
  const registry = new ModuleRegistry(inputs, descriptor.moduleRootText,
    new StdlibStubResolver(), externalsMap);
  const ordered: string[] = [];
  const diagnostics: CompilerDiagnostic[] = [];
  try {
    for (let i = 0; i < paths.length; i++) {
      const checked = registry.checkModule(paths[i]);
      for (let j = 0; j < checked.diagnostics.length; j++) {
        diagnostics.push(checked.diagnostics[j]);
      }
    }
    ordered.push(...registry.checkedOrder());
  } catch (error) {
    if (error instanceof CheckFailed) {
      const failed = error as CheckFailed;
      const doc = DiagnosticStructuredOutput.toJson(failed.diagnostics);
      return '{"profile":"DEAL_V1_5","diagnostics":' + doc + ',"modules":null,'
        + '"internalError":null}';
    }
    throw new Error(error instanceof Error ? error.message : String(error));
  }
  if (diagnostics.length > 0) {
    const doc = DiagnosticStructuredOutput.toJson(diagnostics);
    return '{"profile":"DEAL_V1_5","diagnostics":' + doc + ',"modules":null,'
      + '"internalError":null}';
  }
  const emptyDoc = DiagnosticStructuredOutput.toJson([]);
  if (diagnosticsOnly) {
    return '{"profile":"DEAL_V1_5","diagnostics":' + emptyDoc + ',"modules":null,'
      + '"internalError":null}';
  }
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
          fields[j].required, ConstructionProvider.HOST_DECLARATION));
      }
      hostClassLayouts.set('@$external/' + specifier + '/' + name,
        new ClassLayout(new ClassId('@$external/' + specifier, name), layouts));
    });
  }
  const lowered = lowerProjectModules(registry, ordered, profile, interfaceHash,
    capabilityRegistryHash, allocator, externalsMap, hostClassLayouts);
  if (lowered.units === null) {
    return '{"profile":"DEAL_V1_5","diagnostics":'
      + DiagnosticStructuredOutput.toJson([]) + ',"modules":null,"internalError":'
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
    const entry = new Map<string, RuntimeDescriptor>();
    registry.externalExportTypesOf(specifier).forEach((type: DealType, name: string) => {
      entry.set(name, ContainerPayloadDescriptors.resultDescriptorOf(type));
    });
    hostDeclarations.set(specifier, entry);
  }
  const emission = emitProductionProject(new JsEmissionInput(units, tables, registries,
    sourceFiles, new ModuleId(ordered[ordered.length - 1]), true, hostDeclarations,
    hostClassLayouts));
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
  return '{"profile":"DEAL_V1_5","diagnostics":' + emptyDoc + ','
    + '"modules":' + modulesJson + ',"internalError":null}';
}
