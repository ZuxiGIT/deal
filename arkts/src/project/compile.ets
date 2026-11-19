// Project orchestration — the minimal js-backend compile entry: manifest
// parse, module scan, frontend check, lowering, and emission. Port of the
// js-relevant slice of deal.project + deal.module (single-module surface).

import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import { checkProgram, checkProgramIdentified } from '../checker/checker-driver';
import { ModuleClassification } from '../checker/name-resolver';
import {
  ProgramNode, ImportDeclaration, ExportDeclaration, FunctionDeclaration,
  ClassDeclaration, StatementNode, TypeNode
} from '../ast/nodes';
import { ModuleId } from '../semantic/ir/ids';
import {
  ExternalModuleKind, ResolvedImport, ExportInterface, SemanticProfile
} from '../semantic/ir/module-tail';
import {
  CanonicalModuleIdentity, ModuleIdentityBuiltin, ModuleIdentityProject,
  ProjectModuleIdentity
} from '../identity/identity';
import { CheckedModuleInput, CheckedModuleKind } from '../semantic/checked-input';
import { SemanticIdAllocator } from '../semantic/ir/id-allocator';
import { lowerModule } from '../semantic/lowerer';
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
                            moduleId: ModuleId): ModuleFacts {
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
      } else {
        let spec = raw;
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
  if (parseResult.diagnostics.length > 0) {
    return new CompileProjectResult(null, parseResult.diagnostics, 1);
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
