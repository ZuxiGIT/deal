// JS emitter — port of deal.codegen.js.JsSemanticEmitter: the JavaScript
// semantic-IR renderer (byte-parity target).

import { JavaDouble } from './java-double';
import {
  BindingId, BlockId, ClassFactoryId, ClassId, FunctionId, ModuleId, OpId, ValueId
} from '../semantic/ir/ids';
import {
  FunctionAllocationIdentity, SemanticIdAllocator
} from '../semantic/ir/id-allocator';
import {
  RuntimeDescriptor, DescFunc, DescNumber, DescNull, DescVoid, DescNullable,
  DescUndefined, DescBoolean, DescString, DescTable, DescClass
} from '../semantic/ir/runtime-descriptor';
import { DescArray } from '../semantic/ir/runtime-descriptor';
import {
  ScalarValue, ScalarNull, ScalarUndefined, ScalarBoolean, ScalarNumber, ScalarString
} from '../semantic/ir/scalar-value';
import {
  KindPayload, ConstPayload, UnaryPayload, BinaryPayload, StringConcatPayload,
  ArrayNewPayload, TableNewPayload, ArrayLengthPayload, ObjectKeysPayload, ArrayElementGetPayload, ArrayHasPayload, ArrayJoinPayload,
  ArraySearchPayload, ArrayConcatPayload, ArraySlicePayload, ArrayPopPayload, ArraySplicePayload,
  MemberReadPayload,
  MemberWritePayload, MemberDeletePayload, IndexNormalizePayload, IndexReadPayload,
  IndexWritePayload, IndexDeletePayload, OptionalReadPayload, HasFieldPayload,
  BoundaryPayload, BindingAllocPayload, BindingInitPayload, BindingLoadPayload,
  BindingStorePayload, RecursiveGroupInitPayload, ClosureNewPayload,
  FunctionAdaptPayload, AssignPayload, DeletePayload, CallPayload, ExternalEntryPayload,
  CallbackInvokePayload, StdlibCallPayload, AsyncStartPayload, AwaitPayload,
  BranchPayload, LoopPayload, ForEachPayload, TryCatchPayload, ThrowPayload,
  ReturnPayload, BreakPayload, ContinuePayload, DiscardPayload, ClassNewPayload,
  ClassFactoryPayload, FieldReadPayload, FieldWritePayload, FieldDeletePayload,
  JsonParsePayload, JsonFromClassPayload, JsonToClassPayload, ModuleInitPayload, ModuleImportPayload,
  ExportReadPayload, ExportPublishPayload, EntryInvokePayload, TableEntry,
  CallCallee, CallCalleeStatic, CallCalleeIndirect, CallCalleeDynamic,
  DynamicReturnBoundary, ProvidedField, FieldBoundary
} from '../semantic/ir/kind-payload';
import {
  UnarySelector, BinarySelector, ControlSelector, StdlibFunctionId, ClosedSelector,
  SemanticCapability, ExternalAsyncLink
} from '../semantic/ir/selectors';
import {
  IndexMode, FailurePolicyId, NullableSide, IterationMode, ModuleImportKind,
  BoundaryKind, ParameterBoundaryMode
} from '../semantic/ir/ir-enums';
import {
  FunctionExecutionBinding, LoweredBodyBinding, AdapterBinding, HostFunctionBinding,
  HostFunctionValueBinding, ExternalFunctionBinding, DynamicFunctionValueBinding,
  AdaptSourceRef, AdaptValueRef, ClassLayout, ClassFieldLayout
} from '../semantic/ir/execution-binding';
import { SemanticOp, InternalResultType, OperationContractSnapshot } from '../semantic/ir/semantic-op';
import { SemanticOpKind } from '../semantic/ir/semantic-op-kind';
import {
  LoweredModuleUnit, LoweredFunction, ClassFactoryRegistry
} from '../semantic/ir/lowered-module-unit';
import { SemanticProfile, StructuredBodyTable } from '../semantic/ir/module-tail';
import { ExternalExecutionOwner } from '../semantic/ir/execution-binding';
import { SourceSpan, SourceOrigin } from '../semantic/ir/source-origin';
import { StdlibCatalogEntry, StdlibFunctionCatalog } from '../semantic/stdlib-function-catalog';
import { AsyncTokenId, AsyncTokenAlias, AsyncTokenCanonical } from '../semantic/ir/async-token-id';
import { ChainOperandCompletion, ChainIndex } from './chain-operand-completion';
import { SourceMapRecorder, SourceMapping } from './source-map';

export class JsSourceFile {
  readonly sourceId: string;
  readonly displayName: string;

  constructor(sourceId: string, displayName: string) {
    if (sourceId === null) {
      throw new Error('sourceId must not be null');
    }
    if (displayName === null) {
      throw new Error('displayName must not be null');
    }
    this.sourceId = sourceId;
    this.displayName = displayName;
  }
}

export class JsModuleArtifact {
  readonly moduleId: ModuleId;
  readonly artifactRelativePath: string;
  readonly source: string;
  readonly mappings: SourceMapping[];

  constructor(moduleId: ModuleId, artifactRelativePath: string, source: string,
              mappings: SourceMapping[]) {
    if (moduleId === null) {
      throw new Error('moduleId must not be null');
    }
    if (artifactRelativePath === null) {
      throw new Error('artifactRelativePath must not be null');
    }
    if (source === null) {
      throw new Error('source must not be null');
    }
    if (mappings === null) {
      throw new Error('mappings must not be null');
    }
    JsProjectEmission.requireStagerRelativePath(artifactRelativePath);
    this.moduleId = moduleId;
    this.artifactRelativePath = artifactRelativePath;
    this.source = source;
    this.mappings = mappings.slice();
  }
}

export class JsProjectEmission {
  readonly entryArtifactRelativePath: string;
  readonly modules: JsModuleArtifact[];

  constructor(entryArtifactRelativePath: string, modules: JsModuleArtifact[]) {
    if (entryArtifactRelativePath === null) {
      throw new Error('entryArtifactRelativePath must not be null');
    }
    if (modules === null) {
      throw new Error('modules must not be null');
    }
    JsProjectEmission.requireStagerRelativePath(entryArtifactRelativePath);
    this.entryArtifactRelativePath = entryArtifactRelativePath;
    this.modules = modules.slice();
  }

  static requireStagerRelativePath(path: string): void {
    if (path.length === 0) {
      throw new InvalidArtifactPathFailure('a stager-relative artifact path must not be empty');
    }
    if (path.startsWith('/') || path.startsWith('\\') || path.includes('\\') || path.includes('\0')) {
      throw new InvalidArtifactPathFailure("the artifact path '" + path
        + "' is not a stager-relative path: a relative '/' separated spelling inside the output root is required");
    }
    if (path.endsWith('/')) {
      throw new InvalidArtifactPathFailure("the artifact path '" + path + "' names a directory, not an artifact");
    }
    if (path.length >= 2 && path.charAt(1) === ':') {
      throw new InvalidArtifactPathFailure("the artifact path '" + path
        + "' carries a drive-letter prefix and is not a stager-relative path");
    }
    const segments = path.split('/');
    for (let i = 0; i < segments.length; i++) {
      const segment = segments[i];
      if (segment.length === 0 || segment === '.' || segment === '..') {
        throw new InvalidArtifactPathFailure("the artifact path '" + path + "' carries the invalid segment '"
          + segment + "': artifact paths are canonical relative paths inside the output root");
      }
    }
  }
}

export class InvalidArtifactPathFailure extends Error {
  constructor(message: string) {
    super(message);
  }
}

export class JsEmissionInput {
  readonly modules: Map<ModuleId, LoweredModuleUnit>;
  readonly tables: Map<ModuleId, StructuredBodyTable>;
  readonly registries: Map<ModuleId, ClassFactoryRegistry>;
  readonly sourceFiles: Map<ModuleId, JsSourceFile>;
  readonly entryModule: ModuleId;
  readonly sourceMap: boolean;
  readonly hostDeclarations: Map<string, Map<string, RuntimeDescriptor>>;
  readonly hostClassLayouts: Map<string, ClassLayout>;

  constructor(modules: Map<ModuleId, LoweredModuleUnit>,
              tables: Map<ModuleId, StructuredBodyTable>,
              registries: Map<ModuleId, ClassFactoryRegistry>,
              sourceFiles: Map<ModuleId, JsSourceFile>, entryModule: ModuleId,
              sourceMap: boolean,
              hostDeclarations: Map<string, Map<string, RuntimeDescriptor>> | null = null,
              hostClassLayouts: Map<string, ClassLayout> | null = null) {
    if (modules === null) {
      throw new Error('modules must not be null');
    }
    if (tables === null) {
      throw new Error('tables must not be null');
    }
    if (registries === null) {
      throw new Error('registries must not be null');
    }
    if (sourceFiles === null) {
      throw new Error('sourceFiles must not be null');
    }
    this.hostDeclarations = hostDeclarations === null
      ? new Map<string, Map<string, RuntimeDescriptor>>() : hostDeclarations;
    this.hostClassLayouts = hostClassLayouts === null
      ? new Map<string, ClassLayout>() : hostClassLayouts;
    if (entryModule === null) {
      throw new Error('entryModule must not be null');
    }
    this.modules = new Map<ModuleId, LoweredModuleUnit>(modules);
    this.tables = new Map<ModuleId, StructuredBodyTable>(tables);
    this.registries = new Map<ModuleId, ClassFactoryRegistry>(registries);
    this.sourceFiles = new Map<ModuleId, JsSourceFile>(sourceFiles);
    this.entryModule = entryModule;
    this.sourceMap = sourceMap;
  }
}

export class SharedEmissionFailure extends Error {
  constructor(message: string) {
    super(message);
  }
}

export class JsEmitterSession {
  static classLayoutEquals(left: ClassLayout, right: ClassLayout): boolean {
    if (left.classId.text() !== right.classId.text()) {
      return false;
    }
    if (left.fields.length !== right.fields.length) {
      return false;
    }
    for (let i = 0; i < left.fields.length; i++) {
      const l = left.fields[i];
      const r = right.fields[i];
      if (l.name !== r.name
          || l.required !== r.required
          || l.descriptor.canonicalSpecText() !== r.descriptor.canonicalSpecText()
          || l.constructionProvider.name !== r.constructionProvider.name || l.readonly !== r.readonly) {
        return false;
      }
    }
    return true;
  }

  private readonly input: JsEmissionInput;
  private readonly units = new Map<ModuleId, LoweredModuleUnit>();
  private readonly tables = new Map<ModuleId, StructuredBodyTable>();
  private readonly registries = new Map<ModuleId, ClassFactoryRegistry>();
  private readonly sourceFiles = new Map<ModuleId, JsSourceFile>();
  private readonly opsById = new Map<OpId, SemanticOp>();
  private readonly opModule = new Map<OpId, ModuleId>();
  private readonly opBlock = new Map<OpId, BlockId>();
  private readonly blockTableOf = new Map<BlockId, StructuredBodyTable>();
  private readonly producerByValue = new Map<number, SemanticOp>();
  private readonly importKinds = new Map<string, ModuleImportKind>();
  private readonly stdlibSurfaces = new Map<string, string>();
  private readonly hostOccurrences = new Map<string, BindingId>();
  private readonly closureBindings = new Map<number, string>();
  private readonly functions = new Map<number, LoweredFunction>();
  private readonly functionParameters = new Map<number, BindingId[]>();
  private readonly catchBindings = new Set<BindingId>();
  private readonly boundaryChildren = new Map<OpId, SemanticOp[]>();
  private readonly bindingDeclarations = new Map<BlockId, SemanticOp[]>();
  private readonly chainOperands = new Map<ModuleId, ChainIndex>();
  private readonly startByTokenId = new Map<number, OpId>();
  private readonly nestedStartOwner = new Map<OpId, OpId>();
  private readonly awaitOfStart = new Map<OpId, SemanticOp>();
  private readonly classPlanExprs = new Map<string, string>();
  private readonly classFieldsExprs = new Map<string, string>();
  private readonly ownedChildren = new Set<OpId>();
  private readonly skippedOps = new Set<OpId>();
  private out: string[] = [];
  private indent = 0;
  private line = 1;
  private currentModule: ModuleId | null = null;
  private sourceMapRecorder: SourceMapRecorder | null = null;
  private currentCallSpan: string | null = null;

  constructor(input: JsEmissionInput) {
    this.input = input;
    input.modules.forEach((unit: LoweredModuleUnit, module: ModuleId) => {
      this.units.set(module, unit);
      const table = input.tables.get(module);
      if (table !== undefined) {
        this.tables.set(module, table);
      }
      const registry = input.registries.get(module);
      if (registry !== undefined) {
        this.registries.set(module, registry);
      }
      const sourceFile = input.sourceFiles.get(module);
      if (sourceFile !== undefined) {
        this.sourceFiles.set(module, sourceFile);
      }
      this.registerUnit(unit);
    });
    this.markNonEntryModuleDelegations();
    this.sourceMapRecorder = input.sourceMap ? new SourceMapRecorder(this.displaySourceNames()) : null;
  }

  private markNonEntryModuleDelegations(): void {
    this.units.forEach((unit: LoweredModuleUnit, module: ModuleId) => {
      if (module.path === this.input.entryModule.path) {
        return;
      }
      for (let i = 0; i < unit.ops.length; i++) {
        const op = unit.ops[i];
        if (op.kind.name !== 'ENTRY_INVOKE') {
          continue;
        }
        this.skippedOps.add(op.opId);
        for (let j = 0; j < unit.ops.length; j++) {
          const candidate = unit.ops[j];
          if (candidate.origin.parentOpId === op.opId) {
            this.skippedOps.add(candidate.opId);
          }
        }
      }
    });
  }

  private displaySourceNames(): Map<ModuleId, string> {
    const names = new Map<ModuleId, string>();
    this.sourceFiles.forEach((sourceFile: JsSourceFile, module: ModuleId) => {
      names.set(module, sourceFile.displayName);
    });
    return names;
  }

  emit(): JsProjectEmission {
    const artifacts: JsModuleArtifact[] = [];
    this.units.forEach((unit: LoweredModuleUnit, module: ModuleId) => {
      artifacts.push(this.emitModule(module));
    });
    const entryPath = JsEmitterSession.artifactRelativePath(this.input.entryModule);
    return new JsProjectEmission(entryPath, artifacts);
  }

  private registerUnit(unit: LoweredModuleUnit): void {
    const table = this.tables.get(unit.moduleId);
    if (table !== undefined) {
      table.blockOps.forEach((opIds: OpId[], block: BlockId) => {
        this.blockTableOf.set(block, table);
        for (let i = 0; i < opIds.length; i++) {
          if (!this.opBlock.has(opIds[i])) {
            this.opBlock.set(opIds[i], block);
          }
        }
      });
    }
    for (let i = 0; i < unit.ops.length; i++) {
      const op = unit.ops[i];
      this.opsById.set(op.opId, op);
      this.opModule.set(op.opId, unit.moduleId);
      if (op.result instanceof ValueId) {
        if (!this.producerByValue.has((op.result as ValueId).id)) {
          this.producerByValue.set((op.result as ValueId).id, op);
        }
      }
      if (op.payload instanceof TryCatchPayload) {
        this.catchBindings.add((op.payload as TryCatchPayload).catchBinding);
      }
      if (op.kind.name === 'BOUNDARY' && op.origin.parentOpId !== null) {
        let children = this.boundaryChildren.get(op.origin.parentOpId as OpId);
        if (children === undefined) {
          children = [];
          this.boundaryChildren.set(op.origin.parentOpId as OpId, children);
        }
        children.push(op);
      }
      let declarationBlock: BlockId | null = null;
      if (op.payload instanceof BindingAllocPayload) {
        declarationBlock = (op.payload as BindingAllocPayload).scope;
      } else {
        const block = this.opBlock.get(op.opId);
        declarationBlock = block === undefined ? null : block;
      }
      if (declarationBlock !== null
          && (op.kind.name === 'BINDING_ALLOC' || op.kind.name === 'RECURSIVE_GROUP_INIT'
              || op.kind.name === 'MODULE_IMPORT')) {
        let declarations = this.bindingDeclarations.get(declarationBlock);
        if (declarations === undefined) {
          declarations = [];
          this.bindingDeclarations.set(declarationBlock, declarations);
        }
        declarations.push(op);
      }
      if (op.payload instanceof ModuleImportPayload) {
        const importPayload = op.payload as ModuleImportPayload;
        if (!this.importKinds.has(importPayload.resolvedModule.path)) {
          this.importKinds.set(importPayload.resolvedModule.path, importPayload.kind);
        }
      }
    }
    unit.functions.forEach((fn: LoweredFunction, id: FunctionId) => {
      this.functions.set(id.id, fn);
    });
    for (let i = 0; i < unit.ops.length; i++) {
      const op = unit.ops[i];
      if (op.kind.name === 'ASYNC_START' && op.result instanceof AsyncTokenId) {
        this.startByTokenId.set((op.result as AsyncTokenId).tokenId(), op.opId);
      }
      if (op.kind.name !== 'CLOSURE_NEW' || !(op.result instanceof ValueId)) {
        continue;
      }
      const payload = op.payload as ClosureNewPayload;
      if (!this.closureBindings.has(payload.function.id)) {
        this.closureBindings.set(payload.function.id, JsEmitterSession.slot(op.result as ValueId));
      }
    }
    for (let i = 0; i < unit.ops.length; i++) {
      const op = unit.ops[i];
      if (op.kind.name !== 'RECURSIVE_GROUP_INIT'
          || !(op.payload instanceof RecursiveGroupInitPayload)) {
        continue;
      }
      const group = op.payload as RecursiveGroupInitPayload;
      for (let j = 0; j < group.functions.length; j++) {
        if (!this.closureBindings.has(group.functions[j].id)) {
          this.closureBindings.set(group.functions[j].id,
            JsEmitterSession.cell(group.bindings[j], 0));
        }
      }
    }
    unit.functions.forEach((fn: LoweredFunction, id: FunctionId) => {
      const parameters: BindingId[] = [];
      const declarations = this.bindingDeclarations.get(fn.body);
      if (declarations !== undefined) {
        for (let i = 0; i < declarations.length; i++) {
          const op = declarations[i];
          if (op.kind.name === 'BINDING_ALLOC' && op.payload instanceof BindingAllocPayload) {
            const payload = op.payload as BindingAllocPayload;
            if (unit.classBindingFacts.parameters.has(payload.binding)
                && payload.scope === fn.body) {
              parameters.push(payload.binding);
            }
          }
        }
      }
      this.functionParameters.set(id.id, parameters.slice());
    });
    for (let i: number = 0; i < unit.ops.length; i++) {
      const op = unit.ops[i];
      if (op.kind.name === 'ASYNC_START') {
        const parentId = op.origin === null ? null : op.origin.parentOpId;
        const parent = parentId === null ? undefined : this.opsById.get(parentId);
        if (parent !== undefined && parent.kind.name === 'ASYNC_START') {
          if (!(op.result instanceof AsyncTokenCanonical)) {
            throw new Error('the nested ASYNC_START carries no canonical token result (producer defect)');
          }
          // The adapter invocation publishes this operation; never start its source twice.
          this.nestedStartOwner.set(op.opId, parentId!);
          this.skippedOps.add(op.opId);
        }
      }
    }
    for (let i = 0; i < unit.ops.length; i++) {
      const op = unit.ops[i];
      if (op.kind.name !== 'AWAIT') {
        continue;
      }
      const payload = op.payload as AwaitPayload;
      const startOp = this.publishingStart(op, payload.token);
      if (!this.awaitOfStart.has(startOp)) {
        this.awaitOfStart.set(startOp, op);
      }
    }
    const chainIndex = ChainOperandCompletion.index(unit);
    this.chainOperands.set(unit.moduleId, chainIndex);
    chainIndex.structuralOwnersOf().forEach((opId: OpId) => {
      this.ownedChildren.add(opId);
    });
    chainIndex.registerChainOperandOwners(this.ownedChildren);
  }

  // HOST occurrences belong to one artifact, in recorded source order. ModuleId
  // is a value record on the JVM, so group equivalent native keys by path here.
  private indexArtifactImports(unit: LoweredModuleUnit): void {
    this.hostOccurrences.clear();
    for (let i = 0; i < unit.ops.length; i++) {
      const op = unit.ops[i];
      if (op.kind.name !== 'MODULE_IMPORT' || !(op.payload instanceof ModuleImportPayload)) {
        continue;
      }
      const payload = op.payload as ModuleImportPayload;
      if (payload.kind === ModuleImportKind.HOST && payload.aliasCells.length > 0
          && !this.hostOccurrences.has(payload.resolvedModule.path)) {
        this.hostOccurrences.set(payload.resolvedModule.path, payload.aliasCells[0]);
      }
    }
  }

  private emitModule(module: ModuleId): JsModuleArtifact {
    const unit = this.units.get(module);
    if (unit === undefined) {
      throw new Error('module not registered');
    }
    this.currentModule = module;
    this.out = [];
    this.line = 1;
    this.indent = 0;
    this.indexArtifactImports(unit);
    const sourceFile = this.sourceFiles.get(module);
    const displayName = sourceFile === undefined ? module.path : sourceFile.displayName;
    this.emitLine('// Generated by DEAL compiler — JavaScript semantic-IR renderer. DO NOT EDIT.');
    this.emitLine('// Source: ' + displayName);
    this.emitLine('"use strict";');
    this.emitLine('const $require = require; const $module = module; const $exports = exports;');
    this.emitLine('const $rt = $require(' + JsEmitterSession.jsString(
      JsEmitterSession.runtimeSpecifier(module)) + ');');
    this.emitLine('');
    this.emitLine('// The module\'s private implementation record is registered before any');
    this.emitLine('// implementation dependency is required; a failed initialization stays sticky');
    this.emitLine('// and never publishes a partial surface.');
    const moduleInitOp = this.moduleInitOpOf(unit);
    if (moduleInitOp !== null) {
      this.beginMappedGroup(moduleInitOp);
    }
    this.emitLine('$rt.initModule(' + JsEmitterSession.jsString(module.path) + ', () => {');
    this.indent++;
    this.input.hostClassLayouts.forEach((layout: ClassLayout, classId: string) => {
      this.emitLine('$rt.registerClassPlan(' + JsEmitterSession.jsString(classId) + ', '
        + this.boundaryPlanText(layout) + ');');
    });
    this.emitModuleInitBody(unit, unit.moduleInit.initBlock);
    this.indent--;
    this.emitLine('});');
    this.emitLine('$module.exports = $rt.moduleSurface(' + JsEmitterSession.jsString(module.path)
      + ');');
    const recorder = this.sourceMapRecorder;
    let mappings: SourceMapping[] = [];
    if (recorder !== null) {
      const generator = recorder.generatorFor(module);
      if (generator !== null) {
        mappings = generator.mappings();
      }
    }
    return new JsModuleArtifact(module, JsEmitterSession.artifactRelativePath(module),
      this.out.join('\n') + '\n', mappings);
  }

  private moduleInitOpOf(unit: LoweredModuleUnit): SemanticOp | null {
    for (let i = 0; i < unit.ops.length; i++) {
      if (unit.ops[i].kind.name === 'MODULE_INIT') {
        return unit.ops[i];
      }
    }
    return null;
  }

  private emitFunctionBody(unit: LoweredModuleUnit, block: BlockId): void {
    this.emitSlotDeclarations(unit, block);
    this.declareBlockBindings(unit, block);
    this.emitOps(unit, block, null);
  }

  private emitModuleInitBody(unit: LoweredModuleUnit, block: BlockId): void {
    this.emitSlotDeclarations(unit, block);
    this.declareBlockBindings(unit, block);
    const entryOps: SemanticOp[] = [];
    this.emitOps(unit, block, entryOps);
    this.emitClassMachinery(unit);
    for (let i = 0; i < entryOps.length; i++) {
      this.emitOp(unit, entryOps[i]);
    }
  }

  private emitClassMachinery(unit: LoweredModuleUnit): void {
    let emitted = false;
    const registry = this.registries.get(unit.moduleId);
    if (registry !== undefined) {
      registry.factories.forEach((opId: OpId, factoryId: ClassFactoryId) => {
        const factoryOp = this.opsById.get(opId);
        if (factoryOp === undefined || factoryOp.kind.name !== 'CLASS_FACTORY') {
          throw new Error('the class-factory registry of module \'' + unit.moduleId.path
            + '\' binds ' + factoryId + ' to ' + opId
            + ', which is not a recorded CLASS_FACTORY (producer defect)');
        }
        this.emitClassFactoryEntry(unit, factoryId, factoryOp);
        emitted = true;
      });
    }
    const exported = unit.exportedClasses;
    unit.classLayouts.forEach((layout: ClassLayout, text: string) => {
      if (exported.indexOf(text) < 0) {
        this.emitLine('$rt.registerClassPlan(' + JsEmitterSession.jsString(text) + ', '
          + this.boundaryPlanText(layout) + ');');
      }
    });
    for (let i = 0; i < exported.length; i++) {
      const classIdText = exported[i];
      const layout = unit.classLayouts.get(classIdText);
      if (layout === undefined) {
        throw new Error('the exported class ' + classIdText + ' has no recorded layout');
      }
      this.beginMappedClassGroup(unit, classIdText);
      this.emitClassPlan(classIdText, layout);
      if (unit.jsonableClasses.indexOf(classIdText) >= 0) {
        this.emitClassFieldsArray(classIdText, layout);
      }
    }
    if (exported.length > 0) {
      if (unit.semanticProfile === SemanticProfile.DEAL_V1_6_BINARY64) {
        this.emitLine('// The public class surface: META and full-construction C$new.');
      } else {
        this.emitLine('// The public class surface: the META value, the full-construction C$new,'
          + ' and (for a @jsonable class)');
        this.emitLine('// the hidden C$fields descriptor export.');
      }
      for (let i = 0; i < exported.length; i++) {
        const classIdText = exported[i];
        const name = classIdText.substring(classIdText.lastIndexOf('/') + 1);
        this.beginMappedClassGroup(unit, classIdText);
        this.emitLine('$rt.publishModule(' + JsEmitterSession.jsString(unit.moduleId.path)
          + ', ' + JsEmitterSession.jsString(name)
          + ', { $kind: "class", $classname: ' + JsEmitterSession.jsString(classIdText)
          + ' });');
        const planExpr = this.classPlanExprs.get(classIdText);
        if (planExpr === undefined) {
          throw new Error('class plan expression missing for ' + classIdText);
        }
        this.emitLine('$rt.publishModule(' + JsEmitterSession.jsString(unit.moduleId.path)
          + ', ' + JsEmitterSession.jsString(name + '$new')
          + ', (provided, $file, $line, $column) => $rt.classPlan('
          + JsEmitterSession.jsString(classIdText) + ', ' + planExpr
          + ', provided, $file, $line, $column));');
        if (unit.jsonableClasses.indexOf(classIdText) >= 0) {
          const fieldsExpr = this.classFieldsExprs.get(classIdText);
          if (fieldsExpr === undefined) {
            throw new Error('class fields expression missing for ' + classIdText);
          }
          this.emitLine('$rt.publishModule(' + JsEmitterSession.jsString(unit.moduleId.path)
            + ', ' + JsEmitterSession.jsString(name + '$fields') + ', ' + fieldsExpr + ');');
        }
      }
    }
    if (emitted) {
      this.emitLine('');
    }
  }

  private emitClassFactoryEntry(unit: LoweredModuleUnit, factoryId: ClassFactoryId,
                                factoryOp: SemanticOp): void {
    const payload = factoryOp.payload as ClassFactoryPayload;
    const transfer = '$t' + factoryOp.opId.id;
    this.beginMappedGroup(factoryOp);
    this.emitLine('// The declaring provider transfer of ' + payload.classId.text() + '.');
    this.emitLine('$rt.registerFactory(' + JsEmitterSession.jsString(unit.moduleId.path)
      + ', ' + factoryId.id + ', ($provided) => {');
    this.indent++;
    this.emitLine('const ' + transfer + ' = {};');
    this.emitLine('return ' + transfer + ';');
    this.indent--;
    this.emitLine('});');
  }

  private emitClassPlan(classIdText: string, layout: ClassLayout): void {
    const name = classIdText.substring(classIdText.lastIndexOf('/') + 1);
    const planName = '$p' + name;
    this.emitLine('const ' + planName + ' = ' + this.boundaryPlanText(layout) + ';');
    this.classPlanExprs.set(classIdText, planName);
    this.emitLine('$rt.registerClassPlan(' + JsEmitterSession.jsString(classIdText) + ', '
      + planName + ');');
  }

  private boundaryPlanText(layout: ClassLayout): string {
    let plan = '[';
    for (let i = 0; i < layout.fields.length; i++) {
      const field = layout.fields[i];
      if (i > 0) {
        plan += ', ';
      }
      plan += '{ name: ' + JsEmitterSession.jsString(field.name)
        + ', descriptor: ' + JsEmitterSession.jsString(field.descriptor.canonicalSpecText())
        + ', optional: ' + (!field.required) + ' }';
    }
    plan += ']';
    return plan;
  }

  private beginMappedClassGroup(unit: LoweredModuleUnit, classIdText: string): void {
    const declaration = this.classFactoryOpOf(unit, classIdText);
    if (declaration !== null) {
      this.beginMappedGroup(declaration);
    }
  }

  private classFactoryOpOf(unit: LoweredModuleUnit, classIdText: string): SemanticOp | null {
    const registry = this.registries.get(unit.moduleId);
    if (registry === undefined) {
      return null;
    }
    let found: SemanticOp | null = null;
    registry.factories.forEach((opId: OpId) => {
      const op = this.opsById.get(opId);
      if (op !== undefined
          && (op.payload as ClassFactoryPayload).classId.text() === classIdText) {
        found = op;
      }
    });
    return found;
  }

  private emitSlotDeclarations(unit: LoweredModuleUnit, block: BlockId): void {
    const slots = new Set<string>();
    this.collectSlots(unit, block, slots);
    if (slots.size > 0) {
      let declaration = '';
      slots.forEach((slotName: string) => {
        if (declaration.length > 0) {
          declaration += ', ';
        }
        declaration += slotName;
      });
      this.emitLine('let ' + declaration + ';');
    }
  }

  private collectSlots(unit: LoweredModuleUnit, block: BlockId, slots: Set<string>): void {
    const members = this.memberOps(unit, block);
    if (members === null) {
      return;
    }
    for (let i = 0; i < members.length; i++) {
      const op = this.opsById.get(members[i]);
      if (op === undefined) {
        continue;
      }
      if (op.result instanceof ValueId) {
        slots.add(JsEmitterSession.slot(op.result as ValueId));
      }
      if (op.kind.name === 'ASYNC_START' && !this.skippedOps.has(op.opId)) {
        slots.add(JsEmitterSession.startSlot(op.opId));
      }
      if (op.payload instanceof IndexNormalizePayload) {
        slots.add(JsEmitterSession.lengthSlot(op.opId));
      }
      const payload = op.payload;
      if (payload instanceof BranchPayload) {
        this.collectSlots(unit, payload.selectedBlock, slots);
        if (payload.alternateBlock !== null) {
          this.collectSlots(unit, payload.alternateBlock, slots);
        }
      } else if (payload instanceof LoopPayload) {
        if (payload.initBlock !== null) {
          this.collectSlots(unit, payload.initBlock, slots);
        }
        this.collectSlots(unit, payload.bodyBlock, slots);
        if (payload.updateBlock !== null) {
          this.collectSlots(unit, payload.updateBlock, slots);
        }
      } else if (payload instanceof ForEachPayload) {
        this.collectSlots(unit, payload.body, slots);
      } else if (payload instanceof TryCatchPayload) {
        this.collectSlots(unit, payload.tryBlock, slots);
        this.collectSlots(unit, payload.catchBlock, slots);
      }
    }
  }

  private memberOps(unit: LoweredModuleUnit, block: BlockId): OpId[] | null {
    const table = this.blockTableOf.get(block);
    if (table === undefined) {
      return null;
    }
    const members = table.blockOps.get(block);
    return members === undefined ? null : members;
  }

  private emitOps(unit: LoweredModuleUnit, block: BlockId,
                  postponedEntries: SemanticOp[] | null): void {
    const members = this.memberOps(unit, block);
    if (members === null) {
      throw new Error('block ' + block + ' has no membership row in its owning unit\'s table');
    }
    for (let i = 0; i < members.length; i++) {
      const opId = members[i];
      if (this.ownedChildren.has(opId) || this.skippedOps.has(opId)) {
        continue;
      }
      const op = this.opsById.get(opId);
      if (op === undefined) {
        throw new Error('block ' + block + ' names the unknown op ' + opId);
      }
      if (postponedEntries !== null && op.kind.name === 'ENTRY_INVOKE') {
        postponedEntries.push(op);
        continue;
      }
      this.emitOp(unit, op);
    }
  }

  private emitScopedBlock(unit: LoweredModuleUnit, block: BlockId): void {
    this.emitLine('{');
    this.indent++;
    this.emitBlockContent(unit, block);
    this.indent--;
    this.emitLine('}');
  }

  private emitBlockContent(unit: LoweredModuleUnit, block: BlockId): void {
    this.declareBlockBindings(unit, block);
    this.emitOps(unit, block, null);
  }

  private declareBlockBindings(unit: LoweredModuleUnit, block: BlockId): void {
    const declared = new Set<string>();
    const declarations = this.bindingDeclarations.get(block);
    if (declarations !== undefined) {
      for (let i = 0; i < declarations.length; i++) {
        const op = declarations[i];
        if (op.kind.name === 'BINDING_ALLOC' && op.payload instanceof BindingAllocPayload) {
          const alloc = op.payload as BindingAllocPayload;
          if (alloc.scope === block) {
            if (unit.classBindingFacts.parameters.has(alloc.binding)
                || this.isCatchBinding(alloc.binding)) {
              continue;
            }
            declared.add(JsEmitterSession.cell(alloc.binding, alloc.generation));
          }
        }
        if (op.kind.name === 'RECURSIVE_GROUP_INIT'
            && op.payload instanceof RecursiveGroupInitPayload) {
          const group = op.payload as RecursiveGroupInitPayload;
          const ownerBlock = this.opBlock.get(op.opId);
          if (ownerBlock !== undefined && ownerBlock === block) {
            for (let j = 0; j < group.bindings.length; j++) {
              declared.add(JsEmitterSession.cell(group.bindings[j], 0));
            }
          }
        }
        if (op.kind.name === 'MODULE_IMPORT' && op.payload instanceof ModuleImportPayload) {
          const importPayload = op.payload as ModuleImportPayload;
          const ownerBlock = this.opBlock.get(op.opId);
          if (ownerBlock !== undefined && ownerBlock === block) {
            for (let j = 0; j < importPayload.aliasCells.length; j++) {
              declared.add(JsEmitterSession.cell(importPayload.aliasCells[j], 0));
            }
          }
        }
      }
    }
    if (declared.size > 0) {
      let declaration = '';
      declared.forEach((name: string) => {
        if (declaration.length > 0) {
          declaration += ', ';
        }
        declaration += name;
      });
      this.emitLine('let ' + declaration + ';');
    }
  }

  private isCatchBinding(binding: BindingId): boolean {
    return this.catchBindings.has(binding);
  }

  private emitOp(unit: LoweredModuleUnit, op: SemanticOp): void {
    this.beginMappedGroup(op);
    switch (op.kind.name) {
      case 'CONST': this.emitConst(op); break;
      case 'UNARY': this.emitUnary(op); break;
      case 'BINARY': this.emitBinary(op); break;
      case 'STRING_CONCAT': this.emitConcat(op); break;
      case 'ARRAY_NEW': this.emitArrayNew(op); break;
      case 'TABLE_NEW': this.emitTableNew(op); break;
      case 'ARRAY_LENGTH': this.emitArrayLength(op); break;
      case 'ARRAY_ELEMENT_GET': this.emitArrayElementGet(op); break;
      case 'ARRAY_JOIN': this.emitArrayJoin(op); break;
      case 'ARRAY_SEARCH': this.emitArraySearch(op); break;
      case 'ARRAY_CONCAT': this.emitArrayConcat(op); break;
      case 'ARRAY_POP': this.emitArrayPop(op); break;
      case 'ARRAY_SPLICE': this.emitArraySplice(op); break;
      case 'ARRAY_SLICE': this.emitArraySlice(op); break;
      case 'ARRAY_HAS': {
        const payload = op.payload as ArrayHasPayload;
        this.emitLine(this.slotOf(op) + ' = $rt.arrayPositionPresent('
          + JsEmitterSession.slot(payload.arrayValue) + ', '
          + JsEmitterSession.numeric(JsEmitterSession.slot(payload.index)) + ');');
        break;
      }
      case 'OBJECT_KEYS':
        this.emitLine(this.slotOf(op) + ' = $rt.objectKeys('
          + JsEmitterSession.slot((op.payload as ObjectKeysPayload).receiver) + ');');
        break;
      case 'MEMBER_READ': this.emitMemberRead(op); break;
      case 'MEMBER_WRITE': this.emitMemberWrite(op); break;
      case 'MEMBER_DELETE': this.emitMemberDelete(op); break;
      case 'INDEX_NORMALIZE': this.emitNormalize(op); break;
      case 'INDEX_READ': this.emitIndexRead(op); break;
      case 'INDEX_WRITE': this.emitIndexWrite(op); break;
      case 'INDEX_DELETE': this.emitIndexDelete(op); break;
      case 'OPTIONAL_READ': this.emitOptionalRead(op); break;
      case 'HAS_FIELD': this.emitHasField(op); break;
      case 'BOUNDARY': this.emitFreeBoundary(op); break;
      case 'BINDING_ALLOC': this.emitBindingAlloc(op); break;
      case 'BINDING_INIT': this.emitBindingInit(op); break;
      case 'BINDING_LOAD': this.emitBindingLoad(op); break;
      case 'BINDING_STORE': this.emitBindingStore(op); break;
      case 'RECURSIVE_GROUP_INIT': this.emitRecursiveGroupInit(op); break;
      case 'CLOSURE_NEW': this.emitClosureNew(op); break;
      case 'FUNCTION_ADAPT': this.emitFunctionAdapt(op); break;
      case 'ASSIGN': this.emitAssign(op); break;
      case 'DELETE': this.emitDelete(op); break;
      case 'CALL': this.emitCall(op); break;
      case 'ASYNC_START': this.emitAsyncStart(op); break;
      case 'AWAIT': this.emitAwait(op); break;
      case 'BRANCH': this.emitBranch(op); break;
      case 'LOOP': this.emitLoop(op); break;
      case 'FOR_EACH': this.emitForEach(op); break;
      case 'TRY_CATCH': this.emitTryCatch(op); break;
      case 'THROW': this.emitThrow(op); break;
      case 'RETURN': this.emitReturn(op); break;
      case 'BREAK': this.emitBreakContinue(op, true); break;
      case 'CONTINUE': this.emitBreakContinue(op, false); break;
      case 'DISCARD': this.emitDiscard(op); break;
      case 'UNREACHABLE':
        this.emitLine('$rt.fail("E8001", "expected never", ' + JsEmitterSession.spanArgs(op) + ', "never", "undefined");');
        break;
      case 'MODULE_IMPORT': this.emitModuleImport(op); break;
      case 'EXPORT_READ': this.emitExportRead(op); break;
      case 'STDLIB_CALL': this.emitStdlibCall(op); break;
      case 'EXPORT_PUBLISH': this.emitExportPublish(op); break;
      case 'ENTRY_INVOKE': this.emitEntryInvoke(unit, op); break;
      case 'MODULE_INIT':
        this.emitLine('// The artifact\'s registered record and init body carry this record.');
        break;
      case 'EXTERNAL_ENTRY':
        this.emitLine('// EXTERNAL_ENTRY \'' + (op.payload as ExternalEntryPayload).exportName
          + '\': the published CommonJS export is the invocation record; the callee\'s callable'
          + ' body carries its crossing checks.');
        break;
      case 'CALLBACK_INVOKE':
        throw new SharedEmissionFailure('the CALLBACK_INVOKE ' + op.opId
          + ' is an unattached host-driven dispatch record (producer defect)');
      case 'CLASS_NEW': this.emitClassNew(op); break;
      case 'FIELD_READ': this.emitFieldRead(op); break;
      case 'FIELD_WRITE': this.emitFieldWrite(op); break;
      case 'FIELD_DELETE': this.emitFieldDelete(op); break;
      case 'JSON_PARSE': {
        const payload = op.payload as JsonParsePayload;
        this.emitLine(this.slotOf(op) + ' = $rt.jsonDecode(' + JsEmitterSession.slot(payload.jsonString)
          + ', ' + JsEmitterSession.jsString(payload.target.canonicalSpecText()) + ', '
          + JsEmitterSession.spanArgs(op) + ');');
        break;
      }
      case 'JSON_FROM_CLASS': this.emitJsonFromClass(op); break;
      case 'JSON_TO_CLASS': this.emitJsonToClass(op); break;
      case 'CLASS_FACTORY':
        throw new SharedEmissionFailure('the detached CLASS_FACTORY ' + op.opId
          + ' executes only under its triggering constructor arm');
      default:
        throw new SharedEmissionFailure('unhandled op kind ' + op.kind.name);
    }
  }

  private emitConst(op: SemanticOp): void {
    const payload = op.payload as ConstPayload;
    const scalar = payload.value;
    let literal: string;
    if (scalar instanceof ScalarNull) {
      literal = 'null';
    } else if (scalar instanceof ScalarUndefined) {
      literal = 'undefined';
    } else if (scalar instanceof ScalarBoolean) {
      literal = scalar.value ? 'true' : 'false';
    } else if (scalar instanceof ScalarNumber) {
      literal = JsEmitterSession.numberLiteral(scalar.value);
    } else {
      literal = JsEmitterSession.jsString((scalar as ScalarString).value);
    }
    this.emitLine(this.slotOf(op) + ' = ' + literal + ';');
  }

  private emitUnary(op: SemanticOp): void {
    const payload = op.payload as UnaryPayload;
    const operand = JsEmitterSession.slot(op.operands[0]);
    const selector = payload.selector;
    let expression: string;
    if (selector === UnarySelector.BOOL_NOT) {
      expression = '!' + operand;
    } else if (selector === UnarySelector.TYPEOF) {
      expression = '$rt.typeOf(' + operand + ')';
    } else if (selector === UnarySelector.INSTANCEOF) {
      expression = '$rt.isInstance(' + operand + ', '
        + JsEmitterSession.jsString((payload.target as RuntimeDescriptor).canonicalSpecText())
        + ')';
    } else if (selector === UnarySelector.NUMBER_TO_STRING) {
      expression = 'String(' + JsEmitterSession.numeric(operand) + ')';
    } else if (selector === UnarySelector.IS_NULLISH) {
      expression = '(' + operand + ' === null || ' + operand + ' === undefined)';
    } else if (selector === UnarySelector.NON_NULLISH) {
      expression = operand;
    } else if (selector === UnarySelector.NUMBER_NEG) {
      expression = '-' + JsEmitterSession.numeric(operand);
    } else {
      throw new Error('unary selector outside the closed emission rows');
    }
    this.emitLine(this.slotOf(op) + ' = ' + expression + ';');
  }

  private emitBinary(op: SemanticOp): void {
    const payload = op.payload as BinaryPayload;
    const left = JsEmitterSession.slot(op.operands[0]);
    const right = JsEmitterSession.slot(op.operands[1]);
    const selector = payload.selector;
    const num = JsEmitterSession.numeric;
    let expression: string;
    if (selector === BinarySelector.NUMBER_ADD) {
      expression = '(' + num(left) + ' + ' + num(right) + ')';
    } else if (selector === BinarySelector.NUMBER_SUB) {
      expression = '(' + num(left) + ' - ' + num(right) + ')';
    } else if (selector === BinarySelector.NUMBER_MUL) {
      expression = '(' + num(left) + ' * ' + num(right) + ')';
    } else if (selector === BinarySelector.NUMBER_DIV_IEEE) {
      expression = '(' + num(left) + ' / ' + num(right) + ')';
    } else if (selector === BinarySelector.NUMBER_REM) {
      expression = '(' + num(left) + ' % ' + num(right) + ')';
    } else if (selector === BinarySelector.NUMBER_EQ) {
      expression = '(' + num(left) + ' === ' + num(right) + ')';
    } else if (selector === BinarySelector.BOOLEAN_EQ || selector === BinarySelector.REFERENCE_EQ
        || selector === BinarySelector.STRING_EQ) {
      expression = '(' + left + ' === ' + right + ')';
    } else if (selector === BinarySelector.NUMBER_NE) {
      expression = '(' + num(left) + ' !== ' + num(right) + ')';
    } else if (selector === BinarySelector.BOOLEAN_NE || selector === BinarySelector.REFERENCE_NE
        || selector === BinarySelector.STRING_NE) {
      expression = '(' + left + ' !== ' + right + ')';
    } else if (selector === BinarySelector.NUMBER_LT) {
      expression = '(' + num(left) + ' < ' + num(right) + ')';
    } else if (selector === BinarySelector.NUMBER_LE) {
      expression = '(' + num(left) + ' <= ' + num(right) + ')';
    } else if (selector === BinarySelector.NUMBER_GT) {
      expression = '(' + num(left) + ' > ' + num(right) + ')';
    } else if (selector === BinarySelector.NUMBER_GE) {
      expression = '(' + num(left) + ' >= ' + num(right) + ')';
    } else if (selector === BinarySelector.STRING_LT) {
      expression = '($rt.strCompare(' + left + ', ' + right + ') < 0)';
    } else if (selector === BinarySelector.STRING_LE) {
      expression = '($rt.strCompare(' + left + ', ' + right + ') <= 0)';
    } else if (selector === BinarySelector.STRING_GT) {
      expression = '($rt.strCompare(' + left + ', ' + right + ') > 0)';
    } else if (selector === BinarySelector.STRING_GE) {
      expression = '($rt.strCompare(' + left + ', ' + right + ') >= 0)';
    } else if (selector === BinarySelector.UNKNOWN_EQ) {
      expression = '($rt.scalarOf(' + left + ') === $rt.scalarOf(' + right + '))';
    } else if (selector === BinarySelector.UNKNOWN_NE) {
      expression = '($rt.scalarOf(' + left + ') !== $rt.scalarOf(' + right + '))';
    } else if (selector === BinarySelector.UNDEFINED_EQ
        || selector === BinarySelector.NULLABLE_UNDEFINED_EQ) {
      expression = '(' + left + ' === ' + right + ')';
    } else if (selector === BinarySelector.UNDEFINED_NE
        || selector === BinarySelector.NULLABLE_UNDEFINED_NE) {
      expression = '(' + left + ' !== ' + right + ')';
    } else if (selector === BinarySelector.NULL_EQ) {
      expression = '(' + left + ' === null)';
    } else if (selector === BinarySelector.NULL_NE) {
      expression = '(' + left + ' !== null)';
    } else if (selector === BinarySelector.NULLABLE_EQ) {
      expression = '((' + this.nullableOperand(op, 0, left) + ' === '
        + this.nullableOperand(op, 1, right) + ') || ($rt.isNilEquivalent(' + left
        + ') && $rt.isNilEquivalent(' + right + ')))';
    } else if (selector === BinarySelector.NULLABLE_NE) {
      expression = '!((' + this.nullableOperand(op, 0, left) + ' === '
        + this.nullableOperand(op, 1, right) + ') || ($rt.isNilEquivalent(' + left
        + ') && $rt.isNilEquivalent(' + right + ')))';
    } else if (selector === BinarySelector.NULLABLE_NULL_EQ) {
      expression = '$rt.isNilEquivalent('
        + JsEmitterSession.nullableSideExpr(payload.side as NullableSide, left, right) + ')';
    } else {
      expression = '!$rt.isNilEquivalent('
        + JsEmitterSession.nullableSideExpr(payload.side as NullableSide, left, right) + ')';
    }
    this.emitLine(this.slotOf(op) + ' = ' + expression + ';');
  }

  private nullableOperand(op: SemanticOp, index: number, operand: string): string {
    if (op.operandTypes.length <= index) {
      return operand;
    }
    const descriptor = op.operandTypes[index];
    const inner = descriptor instanceof DescNullable
      ? (descriptor as DescNullable).inner : descriptor;
    return inner === DescNumber.INSTANCE ? JsEmitterSession.numeric(operand) : operand;
  }

  private emitConcat(op: SemanticOp): void {
    const payload = op.payload as StringConcatPayload;
    let expression = '';
    for (let i = 0; i < payload.fragments.length; i++) {
      if (expression.length > 0) {
        expression += ' + ';
      }
      expression += JsEmitterSession.slot(payload.fragments[i]);
    }
    this.emitLine(this.slotOf(op) + ' = ' + (expression.length === 0 ? '""' : expression) + ';');
  }

  private emitArrayNew(op: SemanticOp): void {
    const payload = op.payload as ArrayNewPayload;
    for (let i = 0; i < payload.values.length; i++) {
      const value = payload.values[i];
      const boundary = this.opsById.get(payload.elementBoundaryOpIds[i]);
      if (boundary === undefined) {
        throw new Error('an element boundary child is missing (producer defect)');
      }
      const input = JsEmitterSession.slot(value);
      this.emitLine(input + ' = $rt.arrayElementCheck('
        + JsEmitterSession.jsString(payload.elementDescriptor.canonicalSpecText())
        + ', ' + (i + 1) + ', ' + input + ', ' + JsEmitterSession.spanArgs(boundary) + ');');
    }
    let expression = '[';
    for (let i = 0; i < payload.values.length; i++) {
      if (i > 0) {
        expression += ', ';
      }
      expression += JsEmitterSession.slot(payload.values[i]);
    }
    expression += ']';
    this.emitLine(this.slotOf(op) + ' = $rt.tagArray(' + expression + ', '
      + JsEmitterSession.jsString(payload.elementDescriptor.canonicalSpecText()) + ');');
  }

  private emitTableNew(op: SemanticOp): void {
    const payload = op.payload as TableNewPayload;
    let expression = '$rt.makeTable({';
    for (let i = 0; i < payload.entries.length; i++) {
      if (i > 0) {
        expression += ', ';
      }
      expression += '[' + JsEmitterSession.jsString(payload.entries[i].key) + ']: '
        + JsEmitterSession.slot(payload.entries[i].value);
    }
    const descriptor = op.resultType as RuntimeDescriptor;
    const valueDescriptor = descriptor instanceof DescTable
      ? descriptor.valueDescriptor.canonicalSpecText() : descriptor.canonicalSpecText();
    expression += '}, ' + JsEmitterSession.jsString(valueDescriptor) + ')';
    this.emitLine(this.slotOf(op) + ' = ' + expression + ';');
  }

  private emitArrayLength(op: SemanticOp): void {
    const payload = op.payload as ArrayLengthPayload;
    this.emitLine(this.slotOf(op) + ' = $rt.arrayLength('
      + JsEmitterSession.slot(payload.arrayValue) + ');');
  }

  private emitArrayElementGet(op: SemanticOp): void {
    const payload = op.payload as ArrayElementGetPayload;
    this.emitLine(this.slotOf(op) + ' = $rt.arrayElementGet('
      + JsEmitterSession.slot(payload.arrayValue) + ', '
      + JsEmitterSession.numeric(JsEmitterSession.slot(payload.index)) + ', '
      + JsEmitterSession.jsString((op.resultType as RuntimeDescriptor).canonicalSpecText())
      + ', ' + JsEmitterSession.spanArgs(op) + ');');
  }

  private emitArrayJoin(op: SemanticOp): void {
    const payload = op.payload as ArrayJoinPayload;
    this.emitLine(this.slotOf(op) + ' = $rt.arrayJoin('
      + JsEmitterSession.slot(payload.arrayValue) + ', ' + JsEmitterSession.slot(payload.separator)
      + ', ' + JsEmitterSession.spanArgs(op) + ');');
  }

  private emitArraySearch(op: SemanticOp): void {
    const payload = op.payload;
    if (!(payload instanceof ArraySearchPayload)) {
      throw new Error('ARRAY_SEARCH requires ArraySearchPayload (producer defect)');
    }
    const element = (op.operandTypes[0] as DescArray).element;
    this.emitLine(this.slotOf(op) + ' = $rt.arraySearch(' + JsEmitterSession.slot(payload.arrayValue) + ', '
      + JsEmitterSession.slot(payload.value) + ', ' + JsEmitterSession.numeric(JsEmitterSession.slot(payload.fromIndex))
      + ', ' + payload.includes + ', ' + JsEmitterSession.jsString(element.canonicalSpecText())
      + ', ' + JsEmitterSession.spanArgs(op) + ');');
  }

  private emitArrayConcat(op: SemanticOp): void {
    const payload = op.payload;
    if (!(payload instanceof ArrayConcatPayload)) {
      throw new Error('ARRAY_CONCAT requires ArrayConcatPayload (producer defect)');
    }
    const element = (op.operandTypes[0] as DescArray).element;
    this.emitLine(this.slotOf(op) + ' = $rt.arrayConcat(' + JsEmitterSession.slot(payload.arrayValue) + ', '
      + JsEmitterSession.slot(payload.other) + ', ' + JsEmitterSession.jsString(element.canonicalSpecText())
      + ', ' + JsEmitterSession.spanArgs(op) + ');');
  }

  private emitArrayPop(op: SemanticOp): void {
    const payload = op.payload;
    if (!(payload instanceof ArrayPopPayload)) {
      throw new Error('ARRAY_POP requires ArrayPopPayload (producer defect)');
    }
    const element = (op.operandTypes[0] as DescArray).element;
    this.emitLine(this.slotOf(op) + ' = $rt.arrayPop(' + JsEmitterSession.slot(payload.arrayValue) + ', '
      + JsEmitterSession.jsString(element.canonicalSpecText()) + ', ' + JsEmitterSession.spanArgs(op) + ');');
  }

  private emitArraySplice(op: SemanticOp): void {
    const payload = op.payload;
    if (!(payload instanceof ArraySplicePayload)) {
      throw new Error('ARRAY_SPLICE requires ArraySplicePayload (producer defect)');
    }
    const element = (op.operandTypes[0] as DescArray).element;
    this.emitLine(this.slotOf(op) + ' = $rt.arraySplice(' + JsEmitterSession.slot(payload.arrayValue) + ', '
      + JsEmitterSession.numeric(JsEmitterSession.slot(payload.start)) + ', '
      + JsEmitterSession.numeric(JsEmitterSession.slot(payload.deleteCount)) + ', '
      + JsEmitterSession.jsString(element.canonicalSpecText()) + ', ' + JsEmitterSession.spanArgs(op) + ');');
  }

  private emitArraySlice(op: SemanticOp): void {
    const payload = op.payload;
    if (!(payload instanceof ArraySlicePayload)) {
      throw new Error('ARRAY_SLICE requires ArraySlicePayload (producer defect)');
    }
    const element = (op.operandTypes[0] as DescArray).element;
    this.emitLine(this.slotOf(op) + ' = $rt.arraySlice(' + JsEmitterSession.slot(payload.arrayValue) + ', '
      + JsEmitterSession.numeric(JsEmitterSession.slot(payload.start)) + ', '
      + JsEmitterSession.numeric(JsEmitterSession.slot(payload.end)) + ', '
      + JsEmitterSession.jsString(element.canonicalSpecText()) + ', ' + JsEmitterSession.spanArgs(op) + ');');
  }

  private emitMemberRead(op: SemanticOp): void {
    const payload = op.payload as MemberReadPayload;
    const target = this.slotOf(op);
    this.emitLine(target + ' = $rt.tableGet(' + JsEmitterSession.slot(payload.table) + ', '
      + JsEmitterSession.jsString(payload.key) + ', ' + JsEmitterSession.spanArgs(op) + ');');
    const boundary = this.boundaryChildOf(op);
    if (boundary !== null && !this.defersContextualRead(boundary)) {
      this.emitBoundaryCheck(boundary, target, this.descriptorOf(boundary));
    }
  }

  private emitMemberWrite(op: SemanticOp): void {
    const payload = op.payload as MemberWritePayload;
    this.emitLine('$rt.tableSet(' + JsEmitterSession.slot(payload.table) + ', '
      + JsEmitterSession.jsString(payload.key) + ', ' + JsEmitterSession.slot(payload.value)
      + ', ' + JsEmitterSession.spanArgs(op) + ');');
  }

  private emitMemberDelete(op: SemanticOp): void {
    const payload = op.payload as MemberDeletePayload;
    this.emitLine(JsEmitterSession.slot(payload.table) + '.delete('
      + JsEmitterSession.jsString(payload.key) + ');');
  }

  private emitNormalize(op: SemanticOp): void {
    const payload = op.payload as IndexNormalizePayload;
    this.emitLine(this.slotOf(op) + ' = ' + JsEmitterSession.slot(payload.rawKey) + ';');
    this.emitLine(JsEmitterSession.lengthSlot(op.opId) + ' = '
      + JsEmitterSession.slot(payload.currentLength) + ';');
  }

  private emitIndexRead(op: SemanticOp): void {
    const payload = op.payload as IndexReadPayload;
    const boundary = this.opsById.get(payload.elementBoundaryOpId);
    const container = JsEmitterSession.slot(payload.container);
    const index = JsEmitterSession.slot(payload.slot);
    const target = this.slotOf(op);
    const mode = this.normalizeMode(payload.slot);
    if (mode === IndexMode.TABLE_READ) {
      this.emitLine(target + ' = $rt.tableGet(' + container + ', ' + index + ', '
        + JsEmitterSession.spanArgs(op) + ');');
    } else {
      const length = this.normalizeLengthSlot(payload.slot);
      this.emitLine('if (!Number.isInteger(' + index + ') || ' + index + ' < 0 || ' + index
        + ' >= ' + length + ') { $rt.arrayReadFailure(' + index + ', ' + length + ', '
        + JsEmitterSession.spanArgs(boundary as SemanticOp) + '); }');
      this.emitLine(target + ' = $rt.arrayAt(' + container + ', ' + index + ', '
        + (this.isNumberDescriptor(op.resultType) ? 'true' : 'false') + ');');
    }
    if (boundary !== undefined && boundary.payload instanceof BoundaryPayload
        && (boundary.payload as BoundaryPayload).kind === BoundaryKind.ARRAY_ELEMENT_READ) {
      return;
    }
    if (boundary !== undefined && !this.defersContextualRead(boundary)) {
      this.emitBoundaryCheck(boundary, target, this.descriptorOf(boundary));
    }
  }

  private defersContextualRead(boundary: SemanticOp): boolean {
    if (boundary === null || !(boundary.payload instanceof BoundaryPayload)) {
      return false;
    }
    const payload = boundary.payload as BoundaryPayload;
    if (payload.kind !== BoundaryKind.CONTEXTUAL_TABLE_READ) {
      return false;
    }
    const descriptor = payload.descriptor;
    const inner = descriptor instanceof DescNullable
      ? (descriptor as DescNullable).inner : descriptor;
    return inner instanceof DescFunc || (inner instanceof RuntimeDescriptor
      && inner instanceof DescArray);
  }

  private emitIndexWrite(op: SemanticOp): void {
    const payload = op.payload as IndexWritePayload;
    const container = JsEmitterSession.slot(payload.container);
    const index = JsEmitterSession.slot(payload.slot);
    const value = JsEmitterSession.slot(payload.value);
    if (this.normalizeMode(payload.slot) === IndexMode.TABLE_WRITE) {
      this.emitLine('$rt.tableSet(' + container + ', ' + index + ', ' + value + ', '
        + JsEmitterSession.spanArgs(op) + ');');
    } else {
      this.emitLine('$rt.arraySet(' + container + ', ' + index + ', ' + value + ', '
        + (this.isNumberDescriptor(this.producerResultType(payload.value)) ? 'true' : 'false')
        + ');');
    }
  }

  private emitIndexDelete(op: SemanticOp): void {
    const payload = op.payload as IndexDeletePayload;
    const container = JsEmitterSession.slot(payload.container);
    const index = JsEmitterSession.slot(payload.slot);
    if (this.normalizeMode(payload.slot) === IndexMode.TABLE_WRITE) {
      this.emitLine('$rt.tableDelete(' + container + ', ' + index + ');');
    } else {
      const length = this.normalizeLengthSlot(payload.slot);
      this.emitLine('if (' + index + ' < ' + length + ') { $rt.arrayDelete('
        + container + ', ' + index + '); }');
    }
  }

  private normalizeMode(slotValue: ValueId): IndexMode {
    const producer = this.producerByValue.get(slotValue.id);
    if (producer === undefined || !(producer.payload instanceof IndexNormalizePayload)) {
      throw new Error('the index slot ' + slotValue
        + ' has no INDEX_NORMALIZE producer (producer defect)');
    }
    return (producer.payload as IndexNormalizePayload).mode;
  }

  private producerResultType(value: ValueId): RuntimeDescriptor | InternalResultType | null {
    const producer = this.producerByValue.get(value.id);
    return producer === undefined ? null : producer.resultType;
  }

  private isNumberDescriptor(resultType: RuntimeDescriptor | InternalResultType | null): boolean {
    if (!(resultType instanceof RuntimeDescriptor)) {
      return false;
    }
    const inner = resultType instanceof DescNullable
      ? (resultType as DescNullable).inner : resultType;
    return inner === DescNumber.INSTANCE;
  }

  private normalizeLengthSlot(slotValue: ValueId): string {
    const producer = this.producerByValue.get(slotValue.id);
    if (producer === undefined || !(producer.payload instanceof IndexNormalizePayload)) {
      throw new Error('the index slot ' + slotValue
        + ' has no INDEX_NORMALIZE producer (producer defect)');
    }
    return JsEmitterSession.lengthSlot(producer.opId);
  }

  private emitOptionalRead(op: SemanticOp): void {
    const payload = op.payload as OptionalReadPayload;
    const target = this.slotOf(op);
    if (payload.value === null) {
      this.emitLine(target + ' = undefined;');
    } else {
      this.emitLine(target + ' = $rt.optRead(' + JsEmitterSession.slot(payload.value) + ');');
    }
    const boundary = this.boundaryChildOf(op);
    if (boundary !== null && !this.defersContextualRead(boundary)) {
      this.emitBoundaryCheck(boundary, target, this.descriptorOf(boundary));
    }
  }

  private emitHasField(op: SemanticOp): void {
    const payload = op.payload as HasFieldPayload;
    this.emitLine(this.slotOf(op) + ' = $rt.has(' + JsEmitterSession.slot(payload.receiver)
      + ', ' + (payload.dynamicKey === null ? JsEmitterSession.jsString(payload.key as string)
        : JsEmitterSession.slot(payload.dynamicKey)) + ');');
  }

  private emitFreeBoundary(op: SemanticOp): void {
    const payload = op.payload as BoundaryPayload;
    if (op.result instanceof ValueId) {
      this.emitLine(JsEmitterSession.slot(op.result as ValueId) + ' = '
        + this.boundaryCheckExpr(op, JsEmitterSession.slot(payload.input)) + ';');
      return;
    }
    this.emitBoundaryCheck(op, JsEmitterSession.slot(payload.input), payload.descriptor);
  }

  private emitBoundaryCheck(boundary: SemanticOp, inputSlot: string,
                            descriptor: RuntimeDescriptor): void {
    this.emitLine(inputSlot + ' = ' + this.boundaryCheckExpr(boundary, inputSlot) + ';');
  }

  private boundaryCheckExpr(boundary: SemanticOp, input: string): string {
    const kind = (boundary.payload as BoundaryPayload).kind;
    const assertion = kind === BoundaryKind.ASSERTION;
    return (assertion ? '$rt.assertType(' : '$rt.checkType(')
      + JsEmitterSession.jsString(this.descriptorOf(boundary).canonicalSpecText()) + ', '
      + input + ', ' + JsEmitterSession.spanArgs(boundary) + ')';
  }

  private emitDynamicCall(op: SemanticOp, payload: CallPayload,
                          callee: CallCalleeDynamic): void {
    const cells = payload.dynamicReturnBoundary;
    if (cells === null) {
      throw new Error('the dynamic CALL ' + op.opId
        + ' records no DynamicReturnBoundary cell set (producer defect)');
    }
    const dealCell = this.opsById.get(cells.dealBodyBoundaryOpId);
    const hostCell = this.opsById.get(cells.hostBoundaryOpId);
    if (dealCell === undefined || hostCell === undefined
        || !((hostCell.payload as BoundaryPayload).kind === BoundaryKind.HOST_TO_DEAL)) {
      throw new Error('the dynamic CALL ' + op.opId
        + ' records a return-cell set that resolves to no'
        + ' FUNCTION_RETURN/HOST_TO_DEAL pair (producer defect)');
    }
    const arguments_: string[] = [];
    for (let i = 0; i < payload.parameterBoundaryOpIds.length; i++) {
      const boundary = this.opsById.get(payload.parameterBoundaryOpIds[i]);
      if (boundary === undefined) {
        throw new Error('boundary missing');
      }
      const boundaryPayload = boundary.payload as BoundaryPayload;
      this.emitCallParameter(boundary, JsEmitterSession.slot(boundaryPayload.input),
        boundaryPayload.descriptor, i + 1);
      arguments_.push(JsEmitterSession.slot(boundaryPayload.input));
    }
    const callOwned = this.callOwnedCell(dealCell);
    const id = op.opId.id.toString();
    const carrier = '$dc' + id;
    const classSlot = '$dk' + id;
    const sourceClass = '$ds' + id;
    const result = this.slotOf(op);
    const invoke = carrier + '.$f('
      + (arguments_.length === 0 ? '' : arguments_.join(', ') + ', ')
      + JsEmitterSession.spanArgs(op) + ')';
    this.emitLine('{');
    this.indent++;
    this.emitLine('const ' + carrier + ' = ' + JsEmitterSession.slot(callee.callee) + ';');
    this.emitLine('const ' + classSlot + ' = $rt.dynClass(' + carrier + ');');
    this.emitLine('if (' + classSlot + ' === "DEAL_BODY") {');
    this.indent++;
    this.emitLine(result + ' = ' + invoke + ';');
    if (callOwned) {
      this.emitBoundaryCheck(dealCell, result, this.descriptorOf(dealCell));
    }
    this.indent--;
    this.emitLine('} else if (' + classSlot + ' === "ADAPTER") {');
    this.indent++;
    this.emitLine(result + ' = ' + invoke + ';');
    this.emitLine('const ' + sourceClass + ' = $rt.dynClass(' + carrier + '.$src);');
    this.emitLine('if (' + sourceClass + ' === null) {');
    this.indent++;
    this.emitLine('$rt.dynFail(' + carrier + '.$src, ' + JsEmitterSession.spanArgs(op) + ');');
    this.indent--;
    this.emitLine('} else if (' + sourceClass + ' === "DEAL_BODY") {');
    this.indent++;
    if (callOwned) {
      this.emitBoundaryCheck(dealCell, result, this.descriptorOf(dealCell));
    }
    this.indent--;
    this.emitLine('} else if (' + sourceClass + ' === "HOST") {');
    this.indent++;
    this.emitBoundaryCheck(hostCell, result, this.descriptorOf(hostCell));
    this.indent--;
    this.emitLine('}');
    this.indent--;
    this.emitLine('} else if (' + classSlot + ' === "HOST") {');
    this.indent++;
    this.emitLine(result + ' = ' + invoke + ';');
    this.emitBoundaryCheck(hostCell, result, this.descriptorOf(hostCell));
    this.indent--;
    this.emitLine('} else {');
    this.indent++;
    this.emitLine('$rt.dynFail(' + carrier + ', ' + JsEmitterSession.spanArgs(op) + ');');
    this.indent--;
    this.emitLine('}');
    this.indent--;
    this.emitLine('}');
  }

  private callOwnedCell(cell: SemanticOp): boolean {
    const parentId = cell.origin === null ? null : cell.origin.parentOpId;
    const parent = parentId === null ? undefined : this.opsById.get(parentId);
    if (parent === undefined || parent.kind !== SemanticOpKind.RETURN
        || !(parent.payload instanceof ReturnPayload)) {
      return false;
    }
    const returned = parent.payload as ReturnPayload;
    let found = false;
    this.units.forEach((unit: LoweredModuleUnit) => {
      if (!found && unit.functions.has(returned.function)) {
        found = true;
      }
    });
    return !found;
  }

  private emitCallParameter(boundary: SemanticOp, inputSlot: string,
                            descriptor: RuntimeDescriptor, index: number): void {
    if (boundary.failurePolicy === FailurePolicyId.HOST_PARAMETER) {
      this.emitLine(inputSlot + ' = $rt.hostParam(' + index + ', '
        + JsEmitterSession.jsString(descriptor.canonicalSpecText()) + ', ' + inputSlot + ', '
        + JsEmitterSession.spanArgs(boundary) + ');');
      return;
    }
    this.emitBoundaryCheck(boundary, inputSlot, descriptor);
  }

  private descriptorOf(boundary: SemanticOp): RuntimeDescriptor {
    return (boundary.payload as BoundaryPayload).descriptor;
  }

  private emitBindingAlloc(op: SemanticOp): void {
    const payload = op.payload as BindingAllocPayload;
    const module = this.opModule.get(op.opId);
    if (module !== undefined) {
      const unit = this.units.get(module);
      if (unit !== undefined && unit.classBindingFacts.parameters.has(payload.binding)) {
        return;
      }
    }
    if (this.isCatchBinding(payload.binding)) {
      return;
    }
    this.emitLine(JsEmitterSession.cell(payload.binding, payload.generation)
      + ' = $rt.undefined;');
  }

  private emitBindingInit(op: SemanticOp): void {
    const payload = op.payload as BindingInitPayload;
    this.emitLine(JsEmitterSession.cell(payload.binding, payload.generation) + ' = '
      + this.bindingValueExpr(payload.binding, payload.generation, payload.value) + ';');
  }

  private bindingValueExpr(binding: BindingId, generation: number,
                           valueId: ValueId | null): string {
    if (valueId !== null && this.producerByValue.has(valueId.id)) {
      return JsEmitterSession.slot(valueId);
    }
    throw new Error('the producer-less value ' + valueId
      + ' names no registered intrinsic identity (a producer defect)');
  }

  private emitBindingLoad(op: SemanticOp): void {
    const payload = op.payload as BindingLoadPayload;
    this.emitLine(this.slotOf(op) + ' = '
      + JsEmitterSession.cell(payload.binding, payload.generation) + ';');
  }

  private emitBindingStore(op: SemanticOp): void {
    const payload = op.payload as BindingStorePayload;
    this.emitLine(JsEmitterSession.cell(payload.binding, payload.generation) + ' = '
      + JsEmitterSession.slot(payload.value) + ';');
  }

  private emitClosureNew(op: SemanticOp): void {
    const payload = op.payload as ClosureNewPayload;
    this.emitClosureExpression(this.slotOf(op) + ' = ', payload.function, ');');
  }

  private emitClosureExpression(prefix: string, functionId: FunctionId, suffix: string): void {
    const fn = this.functions.get(functionId.id);
    if (fn === undefined) {
      throw new Error('the closure function ' + functionId
        + ' has no LoweredFunction record (producer defect)');
    }
    const owner = this.ownerOfFunction(functionId);
    const parameters = this.functionParameters.get(functionId.id);
    const paramList = parameters === undefined ? [] : parameters;
    const callSpan = this.needsCallSpan(owner, fn.body);
    let params = '';
    for (let i = 0; i < paramList.length; i++) {
      if (i > 0) {
        params += ', ';
      }
      params += JsEmitterSession.cell(paramList[i], 0);
    }
    if (callSpan) {
      if (params.length > 0) {
        params += ', ';
      }
      params += '$file, $line, $column';
    }
    const keyword = fn.descriptor.isAsync ? 'async ' : '';
    const name = fn.sourceName === null ? null : fn.sourceName + '$f';
    this.emitLine(prefix + '$rt.function('
      + JsEmitterSession.jsString(fn.descriptor.canonicalSpecText()) + ', '
      + keyword + (name === null
        ? '(' + params + ') => {'
        : 'function ' + name + '(' + params + ') {'));
    this.indent++;
    const previousSpan = this.currentCallSpan;
    this.currentCallSpan = callSpan ? '$file, $line, $column' : null;
    try {
      this.emitFunctionBody(owner, fn.body);
    } finally {
      this.currentCallSpan = previousSpan;
    }
    this.indent--;
    this.emitLine('}, ' + JsEmitterSession.jsString('DEAL_BODY') + suffix);
  }

  private emitRecursiveGroupInit(op: SemanticOp): void {
    const payload = op.payload as RecursiveGroupInitPayload;
    const temporaries: string[] = [];
    for (let i = 0; i < payload.functions.length; i++) {
      const temporary = '$t' + op.opId.id + '_' + i;
      this.emitClosureExpression('const ' + temporary + ' = ', payload.functions[i], ');');
      temporaries.push(temporary);
    }
    for (let i = 0; i < payload.bindings.length; i++) {
      this.emitLine(JsEmitterSession.cell(payload.bindings[i], 0) + ' = '
        + temporaries[i] + ';');
    }
  }

  private emitFunctionAdapt(op: SemanticOp): void {
    const payload = op.payload as FunctionAdaptPayload;
    let sourceExpr: string | null = null;
    if (payload.source instanceof AdaptValueRef) {
      const local = '$av' + op.opId.id;
      this.emitLine('const ' + local + ' = ' + this.adaptValueExpr(payload.source as AdaptValueRef)
        + ';');
      sourceExpr = local;
    }
    const targetArity = payload.targetSignature.paramTypes.length;
    const sourceArity = payload.sourceSignature.paramTypes.length;
    const keyword = payload.targetSignature.isAsync ? 'async ' : '';
    const wrapper = '$aw' + op.opId.id;
    this.emitLine('{');
    this.indent++;
    this.emitLine('const ' + wrapper + ' = $rt.function('
      + JsEmitterSession.jsString(payload.targetSignature.canonicalSpecText())
      + ', ' + keyword + '(' + JsEmitterSession.adapterParameters(targetArity) + ') => {');
    this.indent++;
    for (let i = 0; i < targetArity; i++) {
      this.emitLine('$p' + i + ' = $rt.checkType('
        + JsEmitterSession.jsString(payload.targetSignature.paramTypes[i].canonicalSpecText())
        + ', $p' + i + ', $file, $line, $column);');
    }
    this.emitLine('const $src = ' + sourceExpr + ';');
    this.emitLine(wrapper + '.$src = $src;');
    this.emitLine('$rt.checkFunctionSig('
      + JsEmitterSession.jsString(payload.sourceSignature.canonicalSpecText())
      + ', $src.$sig, $src, $file, $line, $column);');
    this.emitLine('return $src.$f(' + JsEmitterSession.adapterInnerArguments(sourceArity) + ');');
    this.indent--;
    this.emitLine('}, ' + JsEmitterSession.jsString('ADAPTER') + ');');
    this.emitLine(this.slotOf(op) + ' = ' + wrapper + ';');
    this.indent--;
    this.emitLine('}');
  }

  private adaptValueExpr(value: AdaptValueRef): string {
    const valueId = value.value;
    if (this.producerByValue.has(valueId.id)) {
      return JsEmitterSession.slot(valueId);
    }
    throw new Error('the adaptation source value ' + valueId
      + ' has no producer (producer defect)');
  }

  private emitAssign(op: SemanticOp): void {
    const payload = op.payload as AssignPayload;
    this.emitChainChildren(op, payload.childOps);
  }

  private emitDelete(op: SemanticOp): void {
    const payload = op.payload as DeletePayload;
    this.emitChainChildren(op, payload.childOps);
  }

  private emitChainChildren(chain: SemanticOp, childIds: OpId[]): void {
    const module = this.opModule.get(chain.opId);
    if (module === undefined) {
      throw new Error('chain module missing');
    }
    const unit = this.units.get(module);
    if (unit === undefined) {
      throw new Error('chain unit missing');
    }
    const chainIndex = this.chainOperands.get(module);
    for (let i = 0; i < childIds.length; i++) {
      const child = this.opsById.get(childIds[i]);
      if (child === undefined) {
        throw new Error('the chain ' + chain.opId + ' names the unknown child ' + childIds[i]);
      }
      if (chainIndex !== undefined) {
        const producers = chainIndex.operandProducersOf(child);
        for (let j = 0; j < producers.length; j++) {
          this.emitOp(unit, producers[j]);
        }
      }
      if (child.kind.name === 'BOUNDARY') {
        this.emitChainBoundary(chain, child);
      } else {
        this.emitOp(unit, child);
      }
    }
  }

  private emitChainBoundary(chain: SemanticOp, boundary: SemanticOp): void {
    const payload = boundary.payload as BoundaryPayload;
    const input = JsEmitterSession.slot(payload.input);
    if (payload.kind === BoundaryKind.ARRAY_ELEMENT_ASSIGNMENT) {
      const index = this.chainIndexSlot(chain);
      const length = this.chainLengthSlot(chain);
      this.emitLine('if (!Number.isInteger(' + index + ') || ' + index + ' < 0 || ' + index
        + ' > ' + length + ') { $rt.arrayPositionFailure(' + index + ', ' + length
        + ', "write-range", ' + JsEmitterSession.spanArgs(boundary) + '); }');
      this.emitLine(input + ' = $rt.checkType('
        + JsEmitterSession.jsString(payload.descriptor.canonicalSpecText()) + ', ' + input + ', '
        + JsEmitterSession.spanArgs(boundary) + ');');
    } else if (payload.kind === BoundaryKind.ARRAY_ELEMENT_DELETE) {
      const index = this.chainIndexSlot(chain);
      const length = this.chainLengthSlot(chain);
      this.emitLine('if (!Number.isInteger(' + index + ') || ' + index + ' < 0 || ' + index
        + ' > ' + length + ') { $rt.arrayPositionFailure(' + index + ', ' + length
        + ', "delete-range", ' + JsEmitterSession.spanArgs(boundary) + '); }');
    } else {
      const checked = '$rt.checkType('
        + JsEmitterSession.jsString(payload.descriptor.canonicalSpecText()) + ', ' + input + ', '
        + JsEmitterSession.spanArgs(boundary) + ')';
      if (boundary.result instanceof ValueId) {
        this.emitLine(JsEmitterSession.slot(boundary.result as ValueId) + ' = ' + checked + ';');
      } else {
        this.emitLine(input + ' = ' + checked + ';');
      }
    }
  }

  private chainIndexSlot(chain: SemanticOp): string {
    for (let i = 0; i < this.chainChildIds(chain).length; i++) {
      const child = this.opsById.get(this.chainChildIds(chain)[i]);
      if (child !== undefined && child.kind.name === 'INDEX_NORMALIZE'
          && child.result instanceof ValueId) {
        return JsEmitterSession.slot(child.result as ValueId);
      }
    }
    throw new Error('the chain ' + chain.opId + ' carries no INDEX_NORMALIZE child');
  }

  private chainLengthSlot(chain: SemanticOp): string {
    for (let i = 0; i < this.chainChildIds(chain).length; i++) {
      const child = this.opsById.get(this.chainChildIds(chain)[i]);
      if (child !== undefined && child.kind.name === 'INDEX_NORMALIZE'
          && child.result instanceof ValueId) {
        return this.normalizeLengthSlot(child.result as ValueId);
      }
    }
    throw new Error('the chain ' + chain.opId + ' carries no INDEX_NORMALIZE child');
  }

  private chainChildIds(chain: SemanticOp): OpId[] {
    if (chain.payload instanceof AssignPayload) {
      return (chain.payload as AssignPayload).childOps;
    }
    if (chain.payload instanceof DeletePayload) {
      return (chain.payload as DeletePayload).childOps;
    }
    return [];
  }

  private emitCall(op: SemanticOp): void {
    const payload = op.payload as CallPayload;
    if (payload.callee instanceof CallCalleeDynamic) {
      this.emitDynamicCall(op, payload, payload.callee as CallCalleeDynamic);
      return;
    }
    const binding = this.resolvedBinding(op, payload);
    if (binding instanceof ExternalFunctionBinding) {
      const external = binding as ExternalFunctionBinding;
      const externalArguments: string[] = [];
      for (let i = 0; i < payload.parameterBoundaryOpIds.length; i++) {
        const boundary = this.opsById.get(payload.parameterBoundaryOpIds[i]);
        if (boundary === undefined) {
          throw new Error('boundary missing');
        }
        const boundaryPayload = boundary.payload as BoundaryPayload;
        this.emitBoundaryCheck(boundary, JsEmitterSession.slot(boundaryPayload.input),
          boundaryPayload.descriptor);
        externalArguments.push(JsEmitterSession.slot(boundaryPayload.input));
      }
      this.emitLine(this.slotOf(op) + ' = $rt.callExport('
        + JsEmitterSession.jsString(external.moduleId.path) + ', '
        + JsEmitterSession.jsString(external.exportName) + ', ['
        + externalArguments.join(', ') + '], ' + JsEmitterSession.spanArgs(op) + ');');
      return;
    }
    const arguments_: string[] = [];
    for (let i = 0; i < payload.parameterBoundaryOpIds.length; i++) {
      const boundary = this.opsById.get(payload.parameterBoundaryOpIds[i]);
      if (boundary === undefined) {
        throw new Error('boundary missing');
      }
      const boundaryPayload = boundary.payload as BoundaryPayload;
      this.emitCallParameter(boundary, JsEmitterSession.slot(boundaryPayload.input),
        boundaryPayload.descriptor, i + 1);
      arguments_.push(JsEmitterSession.slot(boundaryPayload.input));
    }
    const callArguments = arguments_.slice();
    callArguments.push(JsEmitterSession.spanArgs(op));
    if (binding instanceof HostFunctionBinding || binding instanceof HostFunctionValueBinding) {
      this.emitLine(this.slotOf(op) + ' = ' + this.hostCalleeExpr(op, binding) + '.$f('
        + callArguments.join(', ') + ');');
      const returnBoundary = payload.returnBoundaryOpId === null
        ? null : this.opsById.get(payload.returnBoundaryOpId);
      if (returnBoundary !== undefined && returnBoundary !== null) {
        this.emitBoundaryCheck(returnBoundary, this.slotOf(op), this.descriptorOf(returnBoundary));
      }
      return;
    }
    this.emitLine(this.slotOf(op) + ' = ' + this.calleeExpr(op, payload) + '.$f('
      + callArguments.join(', ') + ');');
  }

  private hostCalleeExpr(op: SemanticOp, binding: FunctionExecutionBinding): string {
    if (binding instanceof HostFunctionBinding) {
      const host = binding as HostFunctionBinding;
      if (host.importCell !== null) {
        return JsEmitterSession.cell(host.importCell, 0) + '['
          + JsEmitterSession.jsString(host.exportName) + ']';
      }
      if (this.importKindOf(host.hostModuleId) === ModuleImportKind.STDLIB) {
        return this.stdlibSurface(op, host.hostModuleId) + '['
          + JsEmitterSession.jsString(host.exportName) + ']';
      }
      throw new SharedEmissionFailure('the CALL ' + op.opId + ' resolves the host export \''
        + host.hostModuleId.path + '#' + host.exportName + '\' whose binding records no source'
        + ' import occurrence cell');
    }
    if (binding instanceof HostFunctionValueBinding) {
      const value = binding as HostFunctionValueBinding;
      const crossing = this.opsById.get(value.materializingBoundaryOpId);
      if (crossing === undefined || !(crossing.payload instanceof BoundaryPayload)) {
        throw new SharedEmissionFailure('host-materialized function value not a boundary op');
      }
      return JsEmitterSession.slot((crossing.payload as BoundaryPayload).input);
    }
    throw new Error('host callee resolution accepts HostFunction or HostFunctionValue only');
  }

  private calleeExpr(op: SemanticOp, payload: CallPayload): string {
    if (payload.callee instanceof CallCalleeStatic) {
      const binding = (payload.callee as CallCalleeStatic).binding;
      if (binding instanceof LoweredBodyBinding) {
        const cell = this.closureBindings.get((binding as LoweredBodyBinding).functionId.id);
        if (cell === undefined) {
          throw new SharedEmissionFailure('the static CALL ' + op.opId
            + ' names a lowered body with no recorded binding cell');
        }
        return cell;
      }
      if (binding instanceof AdapterBinding) {
        const adaptOp = this.opsById.get((binding as AdapterBinding).adaptOpId);
        if (adaptOp === undefined || !(adaptOp.result instanceof ValueId)) {
          throw new SharedEmissionFailure('adapter creation op carries no result value');
        }
        return JsEmitterSession.slot(adaptOp.result as ValueId);
      }
    }
    if (payload.callee instanceof CallCalleeIndirect) {
      return JsEmitterSession.slot((payload.callee as CallCalleeIndirect).callee);
    }
    throw new SharedEmissionFailure('the CALL ' + op.opId + ' carries no statically resolved callee');
  }

  private resolvedBinding(op: SemanticOp, payload: CallPayload): FunctionExecutionBinding | null {
    if (payload.callee instanceof CallCalleeStatic) {
      return (payload.callee as CallCalleeStatic).binding;
    }
    if (payload.callee instanceof CallCalleeIndirect) {
      return this.bindingOfIdentity(op, (payload.callee as CallCalleeIndirect).callee);
    }
    return null;
  }

  private bindingOfIdentity(op: SemanticOp, identity: ValueId): FunctionExecutionBinding | null {
    const owner = this.opModule.get(op.opId);
    if (owner !== undefined) {
      const unit = this.units.get(owner);
      if (unit !== undefined) {
        const own = unit.functionBindings.get(identity.id);
        if (own !== undefined) {
          return own;
        }
      }
    }
    let found: FunctionExecutionBinding | null = null;
    this.units.forEach((unit: LoweredModuleUnit) => {
      if (found === null) {
        const candidate = unit.functionBindings.get(identity.id);
        if (candidate !== undefined) {
          found = candidate;
        }
      }
    });
    return found;
  }

  private emitAsyncStart(op: SemanticOp): void {
    const payload = op.payload as AsyncStartPayload;
    if (this.nestedStartOwner.has(op.opId)) {
      throw new Error('the nested adapter-source ASYNC_START must execute inside its owner (producer defect)');
    }
    const arguments_: string[] = [];
    for (let i = 0; i < payload.parameterBoundaryOpIds.length; i++) {
      const boundary = this.opsById.get(payload.parameterBoundaryOpIds[i]);
      if (boundary === undefined) {
        throw new Error('boundary missing');
      }
      const boundaryPayload = boundary.payload as BoundaryPayload;
      this.emitCallParameter(boundary, JsEmitterSession.slot(boundaryPayload.input),
        boundaryPayload.descriptor, i + 1);
      arguments_.push(JsEmitterSession.slot(boundaryPayload.input));
    }
    const target = JsEmitterSession.startSlot(op.opId);
    const awaiting = this.awaitOfStart.get(op.opId);
    if (payload.callee instanceof CallCalleeDynamic) {
      this.emitDynamicAsyncStart(op, payload, payload.callee as CallCalleeDynamic,
        arguments_, awaiting);
      return;
    }
    const binding = this.resolvedBindingOf(op, payload.callee);
    if (binding instanceof ExternalFunctionBinding) {
      const external = binding as ExternalFunctionBinding;
      this.emitLine(target + ' = $rt.callExport('
        + JsEmitterSession.jsString(external.moduleId.path) + ', '
        + JsEmitterSession.jsString(external.exportName) + ', ['
        + arguments_.join(', ') + ']);');
      return;
    }
    const callArguments = arguments_.slice();
    callArguments.push(JsEmitterSession.spanArgs(op));
    if (awaiting !== undefined) {
      callArguments.push(JsEmitterSession.spanArgs(awaiting));
    }
    this.emitLine(target + ' = ' + this.asyncCalleeExpr(op, payload, binding) + '.$f('
      + callArguments.join(', ') + ');');
  }

  private emitDynamicAsyncStart(op: SemanticOp, payload: AsyncStartPayload,
                                callee: CallCalleeDynamic, arguments_: string[],
                                awaiting: SemanticOp | undefined): void {
    const taskCell = payload.returnBoundaryOpId === null
      ? undefined : this.opsById.get(payload.returnBoundaryOpId);
    const callOwned = taskCell !== undefined && this.callOwnedCell(taskCell);
    const id = op.opId.id.toString();
    const carrier = '$dc' + id;
    const classSlot = '$dk' + id;
    const sourceClass = '$ds' + id;
    const value = '$dv' + id;
    const target = JsEmitterSession.startSlot(op.opId);
    const callArguments = arguments_.slice();
    callArguments.push(JsEmitterSession.spanArgs(op));
    if (awaiting !== undefined) {
      callArguments.push(JsEmitterSession.spanArgs(awaiting));
    }
    const joined = callArguments.join(', ');
    this.emitLine('{');
    this.indent++;
    this.emitLine('const ' + carrier + ' = ' + JsEmitterSession.slot(callee.callee) + ';');
    this.emitLine('const ' + classSlot + ' = $rt.dynClass(' + carrier + ');');
    this.emitLine('if (' + classSlot + ' === "DEAL_BODY") {');
    this.indent++;
    if (callOwned && taskCell !== undefined) {
      this.emitLine(target + ' = (async () => {');
      this.indent++;
      this.emitLine('const ' + value + ' = await ' + carrier + '.$f(' + joined + ');');
      this.emitLine('return ' + this.boundaryCheckExpr(taskCell, value) + ';');
      this.indent--;
      this.emitLine('})();');
    } else {
      this.emitLine(target + ' = ' + carrier + '.$f(' + joined + ');');
    }
    this.indent--;
    this.emitLine('} else if (' + classSlot + ' === "ADAPTER") {');
    this.indent++;
    this.emitLine(target + ' = (async () => {');
    this.indent++;
    this.emitLine('const ' + value + ' = await ' + carrier + '.$f(' + joined + ');');
    this.emitLine('const ' + sourceClass + ' = $rt.dynClass(' + carrier + '.$src);');
    this.emitLine('if (' + sourceClass + ' === null) {');
    this.indent++;
    this.emitLine('$rt.dynFail(' + carrier + '.$src, ' + JsEmitterSession.spanArgs(op) + ');');
    this.indent--;
    this.emitLine('}');
    if (callOwned && taskCell !== undefined) {
      this.emitLine('if (' + sourceClass + ' === "DEAL_BODY") {');
      this.indent++;
      this.emitLine('return ' + this.boundaryCheckExpr(taskCell, value) + ';');
      this.indent--;
      this.emitLine('}');
    }
    this.emitLine('return ' + value + ';');
    this.indent--;
    this.emitLine('})();');
    this.indent--;
    this.emitLine('} else if (' + classSlot + ' === "HOST") {');
    this.indent++;
    this.emitLine(target + ' = ' + carrier + '.$f(' + joined + ');');
    this.indent--;
    this.emitLine('} else {');
    this.indent++;
    this.emitLine('$rt.dynFail(' + carrier + ', ' + JsEmitterSession.spanArgs(op) + ');');
    this.indent--;
    this.emitLine('}');
    this.indent--;
    this.emitLine('}');
  }

  private resolvedBindingOf(op: SemanticOp,
                            callee: CallCallee): FunctionExecutionBinding | null {
    if (callee instanceof CallCalleeStatic) {
      return (callee as CallCalleeStatic).binding;
    }
    if (callee instanceof CallCalleeIndirect) {
      return this.bindingOfIdentity(op, (callee as CallCalleeIndirect).callee);
    }
    return null;
  }

  private asyncCalleeExpr(op: SemanticOp, payload: AsyncStartPayload,
                          binding: FunctionExecutionBinding | null): string {
    if (binding instanceof HostFunctionBinding || binding instanceof HostFunctionValueBinding) {
      return this.hostCalleeExpr(op, binding);
    }
    const indirect = payload.callee instanceof CallCalleeIndirect;
    if (binding instanceof LoweredBodyBinding) {
      if (indirect) {
        return JsEmitterSession.slot((payload.callee as CallCalleeIndirect).callee);
      }
      const closure = this.closureBindings.get((binding as LoweredBodyBinding).functionId.id);
      if (closure === undefined) {
        throw new SharedEmissionFailure('static ASYNC_START names a lowered body with no cell');
      }
      return closure;
    }
    if (binding instanceof AdapterBinding) {
      if (indirect) {
        return JsEmitterSession.slot((payload.callee as CallCalleeIndirect).callee);
      }
      const adaptOp = this.opsById.get((binding as AdapterBinding).adaptOpId);
      if (adaptOp === undefined || !(adaptOp.result instanceof ValueId)) {
        throw new SharedEmissionFailure('adapter creation op carries no result value');
      }
      return JsEmitterSession.slot(adaptOp.result as ValueId);
    }
    throw new SharedEmissionFailure('the ASYNC_START ' + op.opId
      + ' resolves a binding outside the emitted slice');
  }

  private publishingStart(awaitingOp: SemanticOp, token: AsyncTokenId): OpId {
    let found = this.startByTokenId.get(token.tokenId());
    if (found === undefined && token instanceof AsyncTokenAlias) {
      found = this.startByTokenId.get((token as AsyncTokenAlias).referent.tokenId());
    }
    if (found === undefined) {
      throw new Error('the async token ' + token + ' resolves to no started operation');
    }
    const owner = this.nestedStartOwner.get(found);
    return owner === undefined ? found : owner;
  }

  private emitAwait(op: SemanticOp): void {
    const payload = op.payload as AwaitPayload;
    const target = this.slotOf(op);
    this.emitLine(target + ' = await '
      + JsEmitterSession.startSlot(this.publishingStart(op, payload.token)) + ';');
    const boundary = this.opsById.get(payload.completionBoundaryOpId);
    if (boundary === undefined) {
      throw new SharedEmissionFailure('the AWAIT ' + op.opId
        + ' names no recorded ASYNC_COMPLETION boundary');
    }
    this.emitBoundaryCheck(boundary, target, this.descriptorOf(boundary));
  }

  private emitBranch(op: SemanticOp): void {
    const payload = op.payload as BranchPayload;
    const module = this.opModule.get(op.opId);
    if (module === undefined) {
      throw new Error('branch module missing');
    }
    const unit = this.units.get(module);
    if (unit === undefined) {
      throw new Error('branch unit missing');
    }
    const condition = JsEmitterSession.slot(payload.condition);
    if (payload.selector === ControlSelector.IF) {
      this.emitLine('if (' + condition + ') {');
      this.indent++;
      this.emitBlockContent(unit, payload.selectedBlock);
      this.indent--;
      if (payload.alternateBlock !== null) {
        this.emitLine('} else {');
        this.indent++;
        this.emitBlockContent(unit, payload.alternateBlock);
        this.indent--;
      }
      this.emitLine('}');
      return;
    }
    if (payload.selector === ControlSelector.CONDITIONAL) {
      if (payload.selectedValue === null || payload.alternateValue === null
          || payload.alternateBlock === null) {
        throw new Error('conditional branch payload incomplete');
      }
      this.emitLine('if (' + condition + ') {');
      this.indent++;
      this.emitBlockContent(unit, payload.selectedBlock);
      this.emitLine(this.slotOf(op) + ' = ' + JsEmitterSession.slot(payload.selectedValue) + ';');
      this.indent--;
      this.emitLine('} else {');
      this.indent++;
      this.emitBlockContent(unit, payload.alternateBlock);
      this.emitLine(this.slotOf(op) + ' = ' + JsEmitterSession.slot(payload.alternateValue) + ';');
      this.indent--;
      this.emitLine('}');
      return;
    }
    const target = this.slotOf(op);
    this.emitLine(target + ' = ' + condition + ';');
    this.emitLine(payload.selector === ControlSelector.LOGICAL_AND
      ? 'if (' + condition + ') {' : 'if (!' + condition + ') {');
    this.indent++;
    this.emitBlockContent(unit, payload.selectedBlock);
    this.indent--;
    this.emitLine('}');
  }

  private emitLoop(op: SemanticOp): void {
    const payload = op.payload as LoopPayload;
    const module = this.opModule.get(op.opId);
    if (module === undefined) {
      throw new Error('loop module missing');
    }
    const unit = this.units.get(module);
    if (unit === undefined) {
      throw new Error('loop unit missing');
    }
    const label = JsEmitterSession.loopLabel(op.opId);
    const condition = JsEmitterSession.slot(payload.condition);
    if (payload.selector === ControlSelector.FOR) {
      const copies: string[] = [];
      for (const binding of payload.perIteration) {
        this.emitLine('const $seed' + binding.binding.id + ' = '
          + JsEmitterSession.cell(binding.binding, binding.generation) + ';');
        copies.push(JsEmitterSession.cell(binding.binding, binding.generation) + ' = $seed' + binding.binding.id);
      }
      this.emitLine('let $first' + op.opId.id + ' = true;');
      this.emitLine(label + ': for (' + (copies.length === 0 ? '' : 'let ' + copies.join(', ')) + '; ; ) {');
      this.indent++;
      this.emitLine('if ($first' + op.opId.id + ') { $first' + op.opId.id + ' = false; } else {');
      this.indent++;
      if (payload.updateBlock !== null) { this.emitScopedBlock(unit, payload.updateBlock); }
      this.indent--;
      this.emitLine('}');
      if (payload.initBlock !== null) { this.emitScopedBlock(unit, payload.initBlock); }
      this.emitLine('if (!' + condition + ') break ' + label + ';');
      this.emitLine('$cont' + op.opId.id + ': {');
      this.indent++;
      this.emitScopedBlock(unit, payload.bodyBlock);
      this.indent--;
      this.emitLine('}');
      this.indent--;
      this.emitLine('}');
      return;
    }
    this.emitLine(label + ': while (true) {');
    this.indent++;
    if (payload.initBlock !== null) {
      this.emitScopedBlock(unit, payload.initBlock);
    }
    this.emitLine('if (!' + condition + ') { break ' + label + '; }');
    this.emitScopedBlock(unit, payload.bodyBlock);
    this.indent--;
    this.emitLine('}');
  }

  private emitForEach(op: SemanticOp): void {
    const payload = op.payload as ForEachPayload;
    const module = this.opModule.get(op.opId);
    if (module === undefined) {
      throw new Error('for-each module missing');
    }
    const unit = this.units.get(module);
    if (unit === undefined) {
      throw new Error('for-each unit missing');
    }
    const iterable = '$i' + op.opId.id;
    const cellName = JsEmitterSession.cell(payload.binding, payload.generation);
    const label = JsEmitterSession.loopLabel(op.opId);
    this.emitLine('{');
    this.indent++;
    this.emitLine('const ' + iterable + ' = ' + JsEmitterSession.slot(payload.iterable) + ';');
    if (payload.mode === IterationMode.ARRAY_VALUES) {
      const index = '$x' + op.opId.id;
      const element = '$e' + op.opId.id;
      this.emitLine(label + ': for (let ' + index + ' = 0; ; ' + index + '++) {');
      this.indent++;
      this.emitLine('if (!$rt.arrayHas(' + iterable + ', ' + index + ')) { break ' + label
        + '; }');
      this.emitLine('const ' + element + ' = $rt.arrayAt(' + iterable + ', ' + index + ');');
      this.emitLine('let ' + cellName + ' = ' + element + ';');
      this.emitBlockContent(unit, payload.body);
      this.indent--;
      this.emitLine('}');
    } else {
      this.emitLine(label + ': for (let ' + cellName + ' of $rt.scalars(' + iterable + ')) {');
      this.indent++;
      this.emitBlockContent(unit, payload.body);
      this.indent--;
      this.emitLine('}');
    }
    this.indent--;
    this.emitLine('}');
  }

  private emitTryCatch(op: SemanticOp): void {
    const payload = op.payload as TryCatchPayload;
    const module = this.opModule.get(op.opId);
    if (module === undefined) {
      throw new Error('try module missing');
    }
    const unit = this.units.get(module);
    if (unit === undefined) {
      throw new Error('try unit missing');
    }
    const caught = '$c' + op.opId.id;
    this.emitLine('try {');
    this.indent++;
    this.emitScopedBlock(unit, payload.tryBlock);
    this.indent--;
    this.emitLine('} catch (' + caught + ') {');
    this.indent++;
    this.emitLine('let ' + JsEmitterSession.cell(payload.catchBinding, 0)
      + ' = $rt.reifyError(' + caught + ');');
    this.emitScopedBlock(unit, payload.catchBlock);
    this.indent--;
    this.emitLine('}');
  }

  private emitThrow(op: SemanticOp): void {
    const payload = op.payload as ThrowPayload;
    this.emitLine('throw $rt.throwValue(' + JsEmitterSession.slot(payload.errorValue) + ', '
      + JsEmitterSession.spanArgs(op) + ');');
  }

  private emitReturn(op: SemanticOp): void {
    const payload = op.payload as ReturnPayload;
    const value = payload.value === null ? null : JsEmitterSession.slot(payload.value);
    if (value !== null) {
      const boundary = this.opsById.get(payload.returnBoundaryOpId);
      if (boundary !== undefined) {
        this.emitBoundaryCheck(boundary, value, this.descriptorOf(boundary));
      }
    }
    this.emitLine('return ' + (value === null ? 'null' : value) + ';');
  }

  private emitBreakContinue(op: SemanticOp, isBreak: boolean): void {
    const loopId = isBreak ? (op.payload as BreakPayload).loopId
      : (op.payload as ContinuePayload).loopId;
    const target = this.opsById.get(loopId);
    if (!isBreak && target !== undefined && target.payload instanceof LoopPayload
        && target.payload.selector === ControlSelector.FOR) {
      this.emitLine('break $cont' + loopId.id + ';');
    } else {
      this.emitLine((isBreak ? 'break ' : 'continue ') + JsEmitterSession.loopLabel(loopId) + ';');
    }
  }

  private emitDiscard(op: SemanticOp): void {
    const payload = op.payload as DiscardPayload;
    this.emitLine('// discarded: ' + JsEmitterSession.slot(payload.value));
  }

  private emitModuleImport(op: SemanticOp): void {
    const payload = op.payload as ModuleImportPayload;
    const module = this.opModule.get(op.opId);
    const modulePath = module === undefined ? '' : module.path;
    if (payload.kind === ModuleImportKind.COMPILED) {
      const specifier = JsEmitterSession.relativeSpecifier(modulePath,
        payload.resolvedModule.path);
      this.emitLine('const $d' + op.opId.id + ' = $require('
        + JsEmitterSession.jsString(specifier) + ');');
      for (let i = 0; i < payload.aliasCells.length; i++) {
        this.emitLine(JsEmitterSession.cell(payload.aliasCells[i], 0)
          + ' = $rt.moduleSurface('
          + JsEmitterSession.jsString(payload.resolvedModule.path) + ');');
      }
    } else if (payload.kind === ModuleImportKind.STDLIB) {
      const loaded = '$d' + op.opId.id;
      this.emitLine('const ' + loaded + ' = $require('
        + JsEmitterSession.jsString(this.importSpecifier(payload.rawSpecifier)) + ');');
      for (let i = 0; i < payload.aliasCells.length; i++) {
        this.emitLine(JsEmitterSession.cell(payload.aliasCells[i], 0) + ' = ' + loaded + ';');
      }
      this.stdlibSurfaces.set(payload.resolvedModule.path, loaded);
    } else if (payload.kind === ModuleImportKind.HOST) {
      const loaded = '$d' + op.opId.id;
      this.emitLine('const ' + loaded + ' = $require('
        + JsEmitterSession.jsString(this.importSpecifier(payload.rawSpecifier)) + ');');
      const declaredMap = this.declaredHostMap(payload.resolvedModule.path);
      const isV16 = module !== undefined
        && this.units.get(module)?.semanticProfile === SemanticProfile.DEAL_V1_6_BINARY64;
      const declarationModule = isV16
        ? ', ' + JsEmitterSession.jsString(payload.resolvedModule.path.replace(/\//g, '.')) : '';
      const call = '$rt.loadHost(' + loaded + ', ' + declaredMap + ', '
        + JsEmitterSession.jsString(payload.rawSpecifier) + ', '
        + JsEmitterSession.spanArgs(op) + declarationModule + ')';
      for (let i = 0; i < payload.aliasCells.length; i++) {
        this.emitLine(JsEmitterSession.cell(payload.aliasCells[i], 0) + ' = ' + call + ';');
      }
    } else {
      throw new SharedEmissionFailure('HOST MODULE_IMPORT not ported yet');
    }
  }

  private declaredHostMap(modulePath: string): string {
    const declared = this.input.hostDeclarations.get(modulePath);
    if (declared === undefined) {
      throw new SharedEmissionFailure('the HOST MODULE_IMPORT resolves the declaration'
        + ' module \'' + modulePath + '\' which the structural declaration surface does'
        + ' not carry (producer defect)');
    }
    let map = '{';
    let first = true;
    declared.forEach((descriptor: RuntimeDescriptor, name: string) => {
      if (!first) {
        map += ', ';
      }
      first = false;
      if (descriptor instanceof DescClass) {
        map += JsEmitterSession.jsString(name) + ': { $k: "class", $d: '
          + JsEmitterSession.jsString(descriptor.canonicalSpecText()) + ', $fields: '
          + this.declaredHostFields(modulePath, name) + ' }';
      } else {
        map += JsEmitterSession.jsString(name) + ': { $k: "function", $d: '
          + JsEmitterSession.jsString(descriptor.canonicalSpecText()) + ' }';
      }
    });
    return map + '}';
  }

  private declaredHostFields(modulePath: string, className: string): string {
    const layout = this.input.hostClassLayouts.get('@$external/' + modulePath + '/'
      + className);
    if (layout === undefined) {
      throw new SharedEmissionFailure('the declared host class \'' + className
        + '\' of \'' + modulePath + '\' has no host-declaration layout (producer defect)');
    }
    let fields = '[';
    for (let i = 0; i < layout.fields.length; i++) {
      const field = layout.fields[i];
      if (i > 0) {
        fields += ', ';
      }
      fields += '{ name: ' + JsEmitterSession.jsString(field.name)
        + ', $d: ' + JsEmitterSession.jsString(field.descriptor.canonicalSpecText())
        + ', optional: ' + (!field.required ? 'true' : 'false')
        + ', nullable: ' + (field.descriptor instanceof DescNullable ? 'true' : 'false')
        + ' }';
    }
    return fields + ']';
  }

  private emitExportRead(op: SemanticOp): void {
    const payload = op.payload as ExportReadPayload;
    const kind = this.importKindOf(payload.module);
    if (kind === ModuleImportKind.HOST) {
      this.emitLine(this.slotOf(op) + ' = ' + this.hostReadSurface(op) + '['
        + JsEmitterSession.jsString(payload.name) + '];');
      return;
    }
    if (kind === ModuleImportKind.STDLIB) {
      this.emitLine(this.slotOf(op) + ' = ' + this.stdlibSurface(op, payload.module) + '['
        + JsEmitterSession.jsString(payload.name) + '];');
      return;
    }
    this.emitLine(this.slotOf(op) + ' = $rt.readModule('
      + JsEmitterSession.jsString(payload.module.path) + ', '
      + JsEmitterSession.jsString(payload.name) + ');');
  }

  private hostReadSurface(op: SemanticOp): string {
    if (!(op.result instanceof ValueId)) {
      throw new Error('the host EXPORT_READ ' + op.opId + ' publishes no value identity');
    }
    const binding = this.bindingOfIdentity(op, op.result as ValueId);
    if (!(binding instanceof HostFunctionBinding)
        || (binding as HostFunctionBinding).importCell === null) {
      throw new Error('the host EXPORT_READ ' + op.opId
        + ' records no owning import-occurrence cell (producer defect)');
    }
    return JsEmitterSession.cell((binding as HostFunctionBinding).importCell as BindingId, 0);
  }

  private stdlibSurface(op: SemanticOp, module: ModuleId): string {
    const surface = this.stdlibSurfaces.get(module.path);
    if (surface === undefined) {
      throw new SharedEmissionFailure('the ' + op.kind.name + ' ' + op.opId
        + ' resolves the stdlib module \'' + module.path + '\' which no MODULE_IMPORT'
        + ' of this artifact imports');
    }
    return surface;
  }

  private emitStdlibCall(op: SemanticOp): void {
    const payload = op.payload as StdlibCallPayload;
    const row = this.stdlibRowOf(op, payload.function);
    const parameterBoundaries = this.stdlibParamBoundaries(op);
    if (!(op.resultType instanceof RuntimeDescriptor)
        || op.resultType.canonicalSpecText() !== row.returnDescriptor.canonicalSpecText()
        || payload.args.length !== row.parameterDescriptors.length
        || parameterBoundaries.length !== payload.args.length) {
      throw new SharedEmissionFailure('the STDLIB_CALL ' + op.opId
        + ' disagrees with its closed catalog signature (producer defect)');
    }
    const callArguments: string[] = [];
    for (let i = 0; i < parameterBoundaries.length; i++) {
      const boundary = parameterBoundaries[i];
      const boundaryPayload = boundary.payload as BoundaryPayload;
      if (boundaryPayload.input !== payload.args[i]
          || boundaryPayload.descriptor.canonicalSpecText() !== row.parameterDescriptors[i].canonicalSpecText()) {
        throw new SharedEmissionFailure('the STDLIB_CALL ' + op.opId
          + ' parameter cell disagrees with argument ' + (i + 1) + ' (producer defect)');
      }
      this.emitBoundaryCheck(boundary, JsEmitterSession.slot(boundaryPayload.input),
        boundaryPayload.descriptor);
      callArguments.push(JsEmitterSession.slot(boundaryPayload.input));
    }
    callArguments.push(JsEmitterSession.spanArgs(op));
    if (payload.function === StdlibFunctionId.JSON_STRINGIFY) {
      this.emitLine(this.slotOf(op) + ' = $rt.jsonStringifyText('
        + callArguments[0] + ', [], ' + JsEmitterSession.spanArgs(op) + ');');
    } else if (payload.function === StdlibFunctionId.CONSOLE_LOG
        || payload.function === StdlibFunctionId.CONSOLE_ERROR) {
      this.emitLine('console.' + row.exportName + '(' + callArguments[0] + ');');
      this.emitLine(this.slotOf(op) + ' = undefined;');
    } else if (payload.function === StdlibFunctionId.NUMBER_TO_FIXED) {
      this.emitLine(this.slotOf(op) + ' = $rt.numberToFixed(' + callArguments[0]
        + ', ' + callArguments[1] + ', ' + JsEmitterSession.spanArgs(op) + ');');
    } else if (payload.function === StdlibFunctionId.NUMBER_IS_FINITE
        || payload.function === StdlibFunctionId.NUMBER_IS_NAN) {
      this.emitLine(this.slotOf(op) + ' = Number.' + row.exportName + '('
        + callArguments[0] + ');');
    } else if (payload.function === StdlibFunctionId.TIME_NOW_MILLIS) {
      this.emitLine(this.slotOf(op) + ' = Date.now();');
    } else if (payload.function === StdlibFunctionId.ARRAY_IS_ARRAY) {
      this.emitLine(this.slotOf(op) + ' = $rt.isArray(' + callArguments[0] + ');');
    } else if (row.modulePath === 'builtin.math') {
      this.emitLine(this.slotOf(op) + ' = Math.' + row.exportName + '('
        + callArguments.slice(0, parameterBoundaries.length).join(', ') + ');');
    } else if (((payload.function === StdlibFunctionId.STRING_CONTAINS
        || payload.function === StdlibFunctionId.STRING_STARTS_WITH
        || payload.function === StdlibFunctionId.STRING_ENDS_WITH)
        && !this.stdlibSurfaces.has(row.modulePath))
        || payload.function === StdlibFunctionId.STRING_INCLUDES_POSITION
        || payload.function === StdlibFunctionId.STRING_STARTS_WITH_POSITION
        || payload.function === StdlibFunctionId.STRING_ENDS_WITH_POSITION) {
      const method = payload.function === StdlibFunctionId.STRING_CONTAINS ? 'includes' : row.exportName;
      this.emitLine(this.slotOf(op) + ' = ' + callArguments[0] + '.' + method + '('
        + callArguments.slice(1, parameterBoundaries.length).join(', ') + ');');
    } else if (payload.function === StdlibFunctionId.STRING_TO_LOWER_CASE
        || payload.function === StdlibFunctionId.STRING_TO_UPPER_CASE) {
      this.emitLine(this.slotOf(op) + ' = $rt.stringChangeCase(' + callArguments[0] + ', '
        + (payload.function === StdlibFunctionId.STRING_TO_UPPER_CASE ? 'true' : 'false') + ');');
    } else if (payload.function === StdlibFunctionId.STRING_INDEX_OF
        || payload.function === StdlibFunctionId.STRING_LAST_INDEX_OF) {
      this.emitLine(this.slotOf(op) + ' = ' + callArguments[0] + '.' + row.exportName + '('
        + callArguments[1] + ', ' + callArguments[2] + ');');
    } else if (payload.function === StdlibFunctionId.STRING_TO_NUMBER) {
      this.emitLine(this.slotOf(op) + ' = Number(' + callArguments[0] + ');');
    } else if (payload.function === StdlibFunctionId.STRING_SLICE) {
      this.emitLine(this.slotOf(op) + ' = ' + callArguments[0] + '.slice('
        + callArguments[1] + ', ' + callArguments[2] + ');');
    } else if (payload.function === StdlibFunctionId.STRING_SUBSTRING
        || payload.function === StdlibFunctionId.STRING_SPLIT
        || payload.function === StdlibFunctionId.STRING_REPLACE
        || payload.function === StdlibFunctionId.STRING_TRIM) {
      let expression = callArguments[0] + '.' + row.exportName + '('
        + callArguments.slice(1, parameterBoundaries.length).join(', ') + ')';
      if (payload.function === StdlibFunctionId.STRING_SPLIT) {
        expression = '$rt.tagArray(' + expression + ", 'string')";
      }
      this.emitLine(this.slotOf(op) + ' = ' + expression + ';');
    } else if (payload.function === StdlibFunctionId.STRING_LENGTH
        && !this.stdlibSurfaces.has(row.modulePath)) {
      this.emitLine(this.slotOf(op) + ' = ' + callArguments[0] + '.length;');
    } else {
      const stdlibModule = new ModuleId(row.modulePath);
      this.emitLine(this.slotOf(op) + ' = ' + this.stdlibSurface(op, stdlibModule) + '['
        + JsEmitterSession.jsString(row.exportName) + '].$f('
        + callArguments.join(', ') + ');');
    }
    const returnBoundary = this.stdlibReturnBoundary(op);
    if (returnBoundary === null) {
      throw new SharedEmissionFailure('the STDLIB_CALL ' + op.opId
        + ' has no STDLIB_RETURN cell (producer defect)');
    }
    const returnPayload = returnBoundary.payload as BoundaryPayload;
    if (returnPayload.input !== op.result
        || returnPayload.descriptor.canonicalSpecText() !== row.returnDescriptor.canonicalSpecText()) {
      throw new SharedEmissionFailure('the STDLIB_CALL ' + op.opId
        + ' return cell disagrees with its closed catalog signature (producer defect)');
    }
    this.emitBoundaryCheck(returnBoundary, this.slotOf(op), returnPayload.descriptor);
  }

  private stdlibRowOf(op: SemanticOp, functionId: StdlibFunctionId): StdlibCatalogEntry {
    for (let i = 0; i < StdlibFunctionCatalog.ENTRIES.length; i++) {
      if (StdlibFunctionCatalog.ENTRIES[i].function === functionId) {
        return StdlibFunctionCatalog.ENTRIES[i];
      }
    }
    throw new SharedEmissionFailure('the STDLIB_CALL ' + op.opId + ' resolves '
      + functionId + ' which the closed stdlib catalog does not carry');
  }

  private stdlibParamBoundaries(op: SemanticOp): SemanticOp[] {
    const boundaries: SemanticOp[] = [];
    this.opsById.forEach((candidate: SemanticOp) => {
      if (candidate.kind.name === 'BOUNDARY' && candidate.origin.parentOpId !== null
          && candidate.origin.parentOpId === op.opId
          && (candidate.payload as BoundaryPayload).kind === BoundaryKind.STDLIB_PARAMETER) {
        boundaries.push(candidate);
      }
    });
    boundaries.sort((a: SemanticOp, b: SemanticOp): number => a.opId.id - b.opId.id);
    return boundaries;
  }

  private stdlibReturnBoundary(op: SemanticOp): SemanticOp | null {
    let found: SemanticOp | null = null;
    this.opsById.forEach((candidate: SemanticOp) => {
      if (candidate.kind.name === 'BOUNDARY' && candidate.origin.parentOpId !== null
          && candidate.origin.parentOpId === op.opId
          && (candidate.payload as BoundaryPayload).kind === BoundaryKind.STDLIB_RETURN) {
        if (found === null || candidate.opId.id < (found as SemanticOp).opId.id) {
          found = candidate;
        }
      }
    });
    return found;
  }

  private importSpecifier(rawSpecifier: string): string {
    if (rawSpecifier.startsWith('./') || rawSpecifier.startsWith('../')) {
      return rawSpecifier;
    }
    return JsEmitterSession.relativeSpecifier(
      this.currentModule === null ? '' : this.currentModule.path, rawSpecifier);
  }

  private emitExportPublish(op: SemanticOp): void {
    const payload = op.payload as ExportPublishPayload;
    const boundary = this.boundaryChildOf(op);
    if (boundary !== null) {
      this.emitBoundaryCheck(boundary, JsEmitterSession.slot(payload.value),
        payload.descriptor);
    }
    this.emitLine('$rt.publishModule(' + JsEmitterSession.jsString(payload.module.path) + ', '
      + JsEmitterSession.jsString(payload.name) + ', ' + JsEmitterSession.slot(payload.value)
      + ');');
  }

  private emitEntryInvoke(unit: LoweredModuleUnit, op: SemanticOp): void {
    const payload = op.payload as EntryInvokePayload;
    if (unit.moduleId.path !== payload.module.path) {
      throw new SharedEmissionFailure('the ENTRY_INVOKE ' + op.opId + ' names module '
        + payload.module + ' but belongs to ' + unit.moduleId);
    }
    for (let i = 0; i < unit.ops.length; i++) {
      const candidate = unit.ops[i];
      if (candidate.kind.name === 'CALL' && candidate.origin.parentOpId !== null
          && candidate.origin.parentOpId === op.opId) {
        if (unit.moduleId.path === this.input.entryModule.path) {
          this.emitLine('if ($require.main === $module) {');
          this.indent++;
          this.emitLine('try {');
          this.indent++;
          this.emitCall(candidate);
          this.indent--;
          this.emitLine('} catch ($entryError) {');
          this.indent++;
          this.emitLine('const $err = $rt.reifyError($entryError);');
          this.emitLine('$rt.reportUncaught($err.file !== $rt.undefined'
            + ' ? $rt.errorValue($err.code, $err.message + " at " + $err.file + ":"'
            + ' + $err.line + ":" + $err.column, $err.file, $err.line, $err.column)'
            + ' : $err, $err);');
          this.indent--;
          this.emitLine('}');
          this.indent--;
          this.emitLine('}');
        }
        return;
      }
    }
    throw new SharedEmissionFailure('the ENTRY_INVOKE ' + op.opId
      + ' carries no delegated CALL child');
  }

  private emitClassNew(op: SemanticOp): void {
    const payload = op.payload as ClassNewPayload;
    if (payload.constructionProvider.name === 'LOCAL') {
      this.emitClassNewLocal(op, payload);
      return;
    }
    if (payload.constructionProvider.name === 'SHARED_FACTORY') {
      this.emitClassNewSharedFactory(op, payload);
      return;
    }
    if (payload.constructionProvider.name === 'BUILTIN_ERROR') {
      this.emitBuiltinErrorConstruction(op, payload);
      return;
    }
    if (payload.constructionProvider.name === 'HOST_DECLARATION') {
      this.emitClassNewHost(op, payload);
      return;
    }
    throw new SharedEmissionFailure('the CLASS_NEW ' + op.opId
      + ' construction provider ' + payload.constructionProvider.name
      + ' is not ported yet (HOST_DECLARATION arm)');
  }

  private emitClassNewHost(op: SemanticOp, payload: ClassNewPayload): void {
    const layout = payload.layout;
    const registered = this.input.hostClassLayouts.get(payload.classId.text());
    if (registered === undefined
        || !JsEmitterSession.classLayoutEquals(registered, layout)) {
      throw new SharedEmissionFailure('the CLASS_NEW ' + op.opId
        + ' carries a host-declaration layout for ' + payload.classId.text()
        + ' that differs from the declaration module\'s registered layout '
        + '(producer defect)');
    }
    const declared = this.declaredHostClassOf(payload.classId);
    const provided = '$pv' + op.opId.id;
    this.emitLine('const ' + provided + ' = {};');
    for (let i = 0; i < payload.providedFields.length; i++) {
      const field = payload.providedFields[i];
      this.emitLine('$rt.setProp(' + provided + ', '
        + JsEmitterSession.jsString(field.name) + ', '
        + JsEmitterSession.slot(field.valueOpId) + ');');
    }
    const target = this.slotOf(op);
    this.emitLine(target + ' = ' + JsEmitterSession.cell(declared, 0) + '['
      + JsEmitterSession.jsString(payload.classId.name + '$new') + '](' + provided + ', '
      + JsEmitterSession.spanArgs(op) + ');');
    for (let i = 0; i < payload.fieldBoundaries.length; i++) {
      const entry = payload.fieldBoundaries[i];
      const boundary = this.opsById.get(entry.boundaryOpId);
      if (boundary === undefined) {
        throw new SharedEmissionFailure('the CLASS_NEW ' + op.opId
          + ' names the unknown boundary ' + entry.boundaryOpId);
      }
      const boundaryPayload = boundary.payload as BoundaryPayload;
      if (!(boundaryPayload.kind === BoundaryKind.CLASS_LITERAL_FIELD)) {
        throw new SharedEmissionFailure('the CLASS_NEW ' + op.opId
          + ' host-declaration construction carries the '
          + boundaryPayload.kind + ' boundary cell ' + boundary.opId);
      }
      const admitted = '$h' + boundary.opId.id;
      this.emitLine('const ' + admitted + ' = '
        + this.boundaryCheckExpr(boundary, JsEmitterSession.slot(boundaryPayload.input))
        + ';');
      this.emitLine('$rt.setProp(' + target + ', ' + JsEmitterSession.jsString(entry.field)
        + ', ' + admitted + ');');
    }
  }

  private declaredHostClassOf(classId: ClassId): BindingId {
    let found: BindingId | null = null;
    this.hostOccurrences.forEach((cell: BindingId, modulePath: string) => {
      if (found === null && classId.text() === '@$external/' + modulePath + '/'
          + classId.name) {
        found = cell;
      }
    });
    if (found === null) {
      throw new SharedEmissionFailure('the CLASS_NEW of ' + classId.text()
        + ' has no HOST import occurrence in the artifact (producer defect)');
    }
    return found;
  }

  private emitClassNewSharedFactory(op: SemanticOp, payload: ClassNewPayload): void {
    const factoryRef = payload.classFactoryRef;
    if (factoryRef === null) {
      throw new SharedEmissionFailure('the SHARED_FACTORY CLASS_NEW ' + op.opId
        + ' carries no classFactoryRef (producer defect)');
    }
    let factoryOpId: OpId | null;
    try {
      factoryOpId = ClassFactoryRegistry.ownerFactoryOp(this.registries, factoryRef);
    } catch (error) {
      throw new SharedEmissionFailure('the construction entry ' + factoryRef
        + ' resolves through no unique factory registration: '
        + (error instanceof Error ? error.message : String(error)));
    }
    if (factoryOpId === null) {
      throw new SharedEmissionFailure('the CLASS_NEW ' + op.opId
        + ' classFactoryRef ' + factoryRef
        + ' resolves in no module\'s ClassFactoryRegistry in the closure (producer defect)');
    }
    const factoryOp = this.opsById.get(factoryOpId);
    if (factoryOp === undefined || factoryOp.kind.name !== 'CLASS_FACTORY') {
      throw new SharedEmissionFailure('the construction entry ' + factoryRef
        + ' binds no CLASS_FACTORY operation (producer defect)');
    }
    const ownerPath = factoryOpId.module.path;
    const providedNames = new Set<string>();
    let names = '';
    for (let i = 0; i < payload.providedFields.length; i++) {
      const field = payload.providedFields[i];
      providedNames.add(field.name);
      if (names.length > 0) {
        names += ', ';
      }
      names += JsEmitterSession.jsString(field.name);
    }
    this.emitLine('$rt.callFactory(' + JsEmitterSession.jsString(ownerPath) + ', '
      + factoryRef.id + ', [' + names + '], ' + JsEmitterSession.spanArgs(op) + ');');
    const layout = payload.layout;
    const fieldValues = new Map<string, string>();
    for (let i = 0; i < payload.fieldBoundaries.length; i++) {
      const entry = payload.fieldBoundaries[i];
      const boundary = this.opsById.get(entry.boundaryOpId);
      if (boundary === undefined) {
        throw new Error('the CLASS_NEW ' + op.opId + ' names the unknown boundary '
          + entry.boundaryOpId);
      }
      const boundaryPayload = boundary.payload as BoundaryPayload;
      const input = JsEmitterSession.slot(boundaryPayload.input);
      this.emitBoundaryCheck(boundary, input, boundaryPayload.descriptor);
      fieldValues.set(entry.field, input);
    }
    this.emitInstance(op, payload, layout, providedNames, fieldValues);
  }

  private emitClassNewLocal(op: SemanticOp, payload: ClassNewPayload): void {
    const layout = payload.layout;
    const providedNames = new Set<string>();
    for (let i = 0; i < payload.providedFields.length; i++) {
      providedNames.add(payload.providedFields[i].name);
    }
    const fieldValues = new Map<string, string>();
    for (let i = 0; i < payload.fieldBoundaries.length; i++) {
      const entry = payload.fieldBoundaries[i];
      const boundary = this.opsById.get(entry.boundaryOpId);
      if (boundary === undefined) {
        throw new Error('the CLASS_NEW ' + op.opId + ' names the unknown boundary '
          + entry.boundaryOpId);
      }
      const boundaryPayload = boundary.payload as BoundaryPayload;
      const input = JsEmitterSession.slot(boundaryPayload.input);
      this.emitBoundaryCheck(boundary, input, boundaryPayload.descriptor);
      fieldValues.set(entry.field, input);
    }
    this.emitInstance(op, payload, layout, providedNames, fieldValues);
  }

  private emitInstance(op: SemanticOp, payload: ClassNewPayload, layout: ClassLayout,
                       providedNames: Set<string>, fieldValues: Map<string, string>): void {
    const target = this.slotOf(op);
    this.emitLine(target + ' = {};');
    for (let i = 0; i < payload.providedFields.length; i++) {
      const field = payload.providedFields[i];
      const value = fieldValues.get(field.name);
      if (value === undefined) {
        throw new Error('the CLASS_NEW ' + op.opId + ' carries no boundary for the provided'
          + ' field \'' + field.name + '\' (producer defect)');
      }
      this.emitLine('$rt.setProp(' + target + ', ' + JsEmitterSession.jsString(field.name)
        + ', ' + value + ');');
    }
    for (let i = 0; i < layout.fields.length; i++) {
      const field = layout.fields[i];
      if (providedNames.has(field.name)) {
        continue;
      }
      const value = fieldValues.get(field.name);
      if (value !== undefined) {
        this.emitLine('$rt.setProp(' + target + ', ' + JsEmitterSession.jsString(field.name)
          + ', ' + value + ');');
      } else if (!field.required) {
        this.emitLine('$rt.setProp(' + target + ', ' + JsEmitterSession.jsString(field.name)
          + ', $rt.MISSING);');
      }
    }
    this.emitLine('$rt.setProp(' + target + ', "$kind", "class");');
    this.emitLine('$rt.setProp(' + target + ', "$classname", '
      + JsEmitterSession.jsString(payload.classId.text()) + ');');
    let names = '';
    for (let i = 0; i < layout.fields.length; i++) {
      if (i > 0) {
        names += ', ';
      }
      names += JsEmitterSession.jsString(layout.fields[i].name);
    }
    this.emitLine('$rt.registerClassFields(' + target + ', [' + names + ']);');
    this.emitLine('$rt.registerInstancePlan(' + target + ', ' + this.boundaryPlanText(layout)
      + ');');
  }

  private emitBuiltinErrorConstruction(op: SemanticOp, payload: ClassNewPayload): void {
    for (let i = 0; i < payload.fieldBoundaries.length; i++) {
      const fieldBoundary = payload.fieldBoundaries[i];
      const boundary = this.opsById.get(fieldBoundary.boundaryOpId);
      const value = this.providedValue(payload, fieldBoundary.field);
      if (value === null || boundary === undefined) {
        continue;
      }
      this.emitBoundaryCheck(boundary, JsEmitterSession.slot(value),
        this.descriptorOf(boundary));
    }
    let provided = '{';
    for (let i = 0; i < payload.providedFields.length; i++) {
      const field = payload.providedFields[i];
      if (i > 0) {
        provided += ', ';
      }
      provided += '[' + JsEmitterSession.jsString(field.name) + ']: '
        + JsEmitterSession.slot(field.valueOpId);
    }
    provided += '}';
    let plan = '[';
    const fields = payload.layout.fields;
    for (let i = 0; i < fields.length; i++) {
      if (i > 0) {
        plan += ', ';
      }
      plan += '{name: ' + JsEmitterSession.jsString(fields[i].name)
        + ', descriptor: '
        + JsEmitterSession.jsString(fields[i].descriptor.canonicalSpecText())
        + ', optional: ' + (!fields[i].required) + '}';
    }
    plan += ']';
    this.emitLine(this.slotOf(op) + ' = $rt.classPlan('
      + JsEmitterSession.jsString(payload.classId.text()) + ', ' + plan + ', ' + provided
      + ', ' + JsEmitterSession.spanArgs(op) + ');');
  }

  private providedValue(payload: ClassNewPayload, field: string): ValueId | null {
    for (let i = 0; i < payload.providedFields.length; i++) {
      const provided = payload.providedFields[i];
      if (provided.name === field) {
        return provided.valueOpId;
      }
    }
    return null;
  }

  private emitFieldRead(op: SemanticOp): void {
    const payload = op.payload as FieldReadPayload;
    const receiver = this.boundaryChildOfKind(op, BoundaryKind.UNTYPED_CLASS_INPUT);
    const fieldBoundary = this.boundaryChildOfKind(op, BoundaryKind.OPTIONAL_FIELD_READ);
    if (receiver === null || fieldBoundary === null) {
      throw new Error('FIELD_READ ' + op.opId + ' lacks its receiver/field boundary children');
    }
    const receiverDescriptor = this.descriptorOf(receiver).canonicalSpecText();
    const target = this.slotOf(op);
    this.emitLine(target + ' = $rt.optRead($rt.checkType('
      + JsEmitterSession.jsString(receiverDescriptor) + ', '
      + JsEmitterSession.slot(payload.classValue) + ', '
      + JsEmitterSession.spanArgs(receiver) + ')[' + JsEmitterSession.jsString(payload.field)
      + ']);');
    this.emitBoundaryCheck(fieldBoundary, target, this.descriptorOf(fieldBoundary));
  }

  private boundaryChildOfKind(op: SemanticOp, kind: BoundaryKind): SemanticOp | null {
    const children = this.boundaryChildren.get(op.opId);
    if (children === undefined) {
      return null;
    }
    for (let i = 0; i < children.length; i++) {
      const candidate = children[i];
      if (candidate.kind.name !== 'BOUNDARY' || candidate.origin.parentOpId === null
          || candidate.origin.parentOpId !== op.opId) {
        continue;
      }
      const payload = candidate.payload as BoundaryPayload;
      if (payload.kind === kind) {
        return candidate;
      }
    }
    return null;
  }

  private emitFieldWrite(op: SemanticOp): void {
    const payload = op.payload as FieldWritePayload;
    const receiver = this.boundaryChildOfKind(op, BoundaryKind.UNTYPED_CLASS_INPUT);
    const fieldBoundary = this.boundaryChildOfKind(op, BoundaryKind.CLASS_FIELD_ASSIGNMENT);
    if (receiver === null || fieldBoundary === null) {
      throw new Error('FIELD_WRITE ' + op.opId + ' lacks its receiver/field boundary children');
    }
    const instance = '$w' + op.opId.id;
    this.emitLine('const ' + instance + ' = $rt.checkType('
      + JsEmitterSession.jsString(this.descriptorOf(receiver).canonicalSpecText()) + ', '
      + JsEmitterSession.slot(payload.classValue) + ', '
      + JsEmitterSession.spanArgs(receiver) + ');');
    this.emitBoundaryCheck(fieldBoundary, JsEmitterSession.slot(payload.value),
      this.descriptorOf(fieldBoundary));
    this.emitLine('$rt.setProp(' + instance + ', ' + JsEmitterSession.jsString(payload.field)
      + ', ' + JsEmitterSession.slot(payload.value) + ');');
  }

  private emitFieldDelete(op: SemanticOp): void {
    const payload = op.payload as FieldDeletePayload;
    const receiver = this.boundaryChildOfKind(op, BoundaryKind.UNTYPED_CLASS_INPUT);
    if (receiver === null) {
      throw new Error('FIELD_DELETE ' + op.opId + ' lacks its receiver boundary child');
    }
    const instance = '$x' + op.opId.id;
    this.emitLine('const ' + instance + ' = $rt.checkType('
      + JsEmitterSession.jsString(this.descriptorOf(receiver).canonicalSpecText()) + ', '
      + JsEmitterSession.slot(payload.classValue) + ', '
      + JsEmitterSession.spanArgs(receiver) + ');');
    this.emitLine('$rt.setProp(' + instance + ', ' + JsEmitterSession.jsString(payload.field)
      + ', $rt.MISSING);');
  }

  private emitJsonFromClass(op: SemanticOp): void {
    const payload = op.payload as JsonFromClassPayload;
    this.emitLine(this.slotOf(op) + ' = $rt.jsonFromJson('
      + JsEmitterSession.jsString(payload.layout.classId.text()) + ', '
      + this.classFieldsExpr(payload.layout.classId) + ', '
      + JsEmitterSession.slot(payload.jsonString) + ', '
      + this.callSpanArgs(op) + ');');
  }

  private emitJsonToClass(op: SemanticOp): void {
    const payload = op.payload as JsonToClassPayload;
    this.emitLine(this.slotOf(op) + ' = $rt.jsonToJson('
      + JsEmitterSession.jsString(payload.layout.classId.text()) + ', '
      + JsEmitterSession.slot(payload.classValue) + ', '
      + this.classFieldsExpr(payload.layout.classId) + ', '
      + this.callSpanArgs(op) + ');');
  }

  private classFieldsExpr(classId: ClassId): string {
    return '$f' + classId.name;
  }

  private callSpanArgs(op: SemanticOp): string {
    return this.currentCallSpan !== null ? this.currentCallSpan : JsEmitterSession.spanArgs(op);
  }

  private emitClassFieldsArray(classIdText: string, layout: ClassLayout): void {
    const name = classIdText.substring(classIdText.lastIndexOf('/') + 1);
    const arrayName = '$f' + name;
    this.emitLine('const ' + arrayName + ' = ' + this.fieldsArrayText(layout) + ';');
    this.classFieldsExprs.set(classIdText, arrayName);
  }

  private fieldsArrayText(layout: ClassLayout): string {
    let array = '[';
    for (let i = 0; i < layout.fields.length; i++) {
      if (i > 0) {
        array += ', ';
      }
      array += this.fieldEntryText(layout.fields[i]);
    }
    array += ']';
    return array;
  }

  private fieldEntryText(field: ClassFieldLayout): string {
    const descriptor = field.descriptor;
    let nullable = false;
    let base = descriptor;
    if (descriptor instanceof DescNullable) {
      const n = descriptor as DescNullable;
      nullable = n.admitsNull;
      base = n.inner;
    }
    let entry = '{ name: ' + JsEmitterSession.jsString(field.name)
      + ', jtype: ' + JsEmitterSession.jsString(JsEmitterSession.jsonJType(base));
    entry += ', optional: ' + (!field.required)
      + ', nullable: ' + nullable
      + ', undefinedable: ' + (descriptor instanceof DescUndefined
        || (descriptor instanceof DescNullable
          && ((descriptor as DescNullable).admitsUndefined
            || (descriptor as DescNullable).inner instanceof DescUndefined)));
    return entry + ' }';
  }

  private static jsonJType(descriptor: RuntimeDescriptor): string {
    if (descriptor instanceof DescUndefined) {
      return 'undefined';
    }
    if (descriptor instanceof DescNull) {
      return 'null';
    }
    if (descriptor instanceof DescBoolean) {
      return 'boolean';
    }
    if (descriptor instanceof DescNumber) {
      return 'number';
    }
    if (descriptor instanceof DescString) {
      return 'string';
    }
    if (descriptor instanceof DescTable) {
      return 'table';
    }
    if (descriptor instanceof DescClass) {
      return 'class';
    }
    if (descriptor instanceof DescArray) {
      return 'array';
    }
    return 'unknown';
  }

  private needsCallSpan(unit: LoweredModuleUnit, block: BlockId): boolean {
    return this.needsCallSpanSeen(unit, block, new Set<BlockId>());
  }

  private needsCallSpanSeen(unit: LoweredModuleUnit, block: BlockId,
                            seen: Set<BlockId>): boolean {
    if (block === null || seen.has(block)) {
      return false;
    }
    seen.add(block);
    const members = this.memberOps(unit, block);
    if (members === null) {
      return false;
    }
    for (let i = 0; i < members.length; i++) {
      const op = this.opsById.get(members[i]);
      if (op === undefined) {
        continue;
      }
      if (op.kind.name === 'JSON_TO_CLASS') {
        return true;
      }
      const payload = op.payload;
      if (payload instanceof BranchPayload) {
        if (this.needsCallSpanSeen(unit, payload.selectedBlock, seen)
            || this.needsCallSpanSeen(unit, payload.alternateBlock as BlockId, seen)) {
          return true;
        }
      } else if (payload instanceof LoopPayload) {
        if (this.needsCallSpanSeen(unit, payload.initBlock as BlockId, seen)
            || this.needsCallSpanSeen(unit, payload.bodyBlock, seen)
            || this.needsCallSpanSeen(unit, payload.updateBlock as BlockId, seen)) {
          return true;
        }
      } else if (payload instanceof ForEachPayload) {
        if (this.needsCallSpanSeen(unit, payload.body, seen)) {
          return true;
        }
      } else if (payload instanceof TryCatchPayload) {
        if (this.needsCallSpanSeen(unit, payload.tryBlock, seen)
            || this.needsCallSpanSeen(unit, payload.catchBlock, seen)) {
          return true;
        }
      }
    }
    return false;
  }

  private importKindOf(module: ModuleId): ModuleImportKind | undefined {
    return this.importKinds.get(module.path);
  }

  private boundaryChildOf(op: SemanticOp): SemanticOp | null {
    const children = this.boundaryChildren.get(op.opId);
    if (children === undefined) {
      return null;
    }
    let found: SemanticOp | null = null;
    for (let i = 0; i < children.length; i++) {
      const candidate = children[i];
      if (candidate.kind.name !== 'BOUNDARY' || candidate.origin.parentOpId === null
          || candidate.origin.parentOpId !== op.opId) {
        continue;
      }
      if (found === null || candidate.opId.id < (found as SemanticOp).opId.id) {
        found = candidate;
      }
    }
    return found;
  }

  private ownerOfFunction(functionId: FunctionId): LoweredModuleUnit {
    let found: LoweredModuleUnit | null = null;
    this.units.forEach((unit: LoweredModuleUnit) => {
      if (found === null && unit.functions.has(functionId)) {
        found = unit;
      }
    });
    if (found === null) {
      throw new Error('the function ' + functionId + ' is outside the session\'s closure');
    }
    return found;
  }

  private slotOf(op: SemanticOp): string {
    return JsEmitterSession.slot(op.result as ValueId);
  }

  private emitLine(text: string): void {
    let lineText = '';
    for (let i = 0; i < this.indent; i++) {
      lineText += '  ';
    }
    lineText += text;
    this.out.push(lineText);
    this.line++;
  }

  private beginMappedGroup(op: SemanticOp): void {
    if (this.sourceMapRecorder === null || this.currentModule === null) {
      return;
    }
    const span = this.localMappingSpan(op);
    if (span === null) {
      return;
    }
    const generatedLine = this.line;
    const generatedColumn = this.indent * 2 + 1;
    const sourceFile = this.sourceFiles.get(this.currentModule);
    const fallback = span.file;
    const display = this.sourceMapRecorder.displayName(this.currentModule, fallback);
    this.emitLine('// ' + JsEmitterSession.sourceCommentText(display)
      + ':' + span.startLine + ':' + span.startColumn);
    this.sourceMapRecorder.record(this.currentModule, generatedLine, generatedColumn,
      span.startLine, span.startColumn);
  }

  private localMappingSpan(op: SemanticOp): SourceSpan | null {
    if (op.origin === null || op.origin.span === null) {
      return null;
    }
    if (this.isLocalOrigin(op)) {
      return op.origin.span;
    }
    const parentId = op.origin.parentOpId;
    if (parentId === null) {
      return null;
    }
    const parent = this.opsById.get(parentId);
    if (parent === undefined || parent.origin === null || !this.isLocalOrigin(parent)) {
      return null;
    }
    return parent.origin.span;
  }

  private isLocalOrigin(op: SemanticOp): boolean {
    const sourceFile = this.currentModule === null
      ? undefined : this.sourceFiles.get(this.currentModule);
    if (sourceFile === undefined || op.origin === null) {
      return false;
    }
    return sourceFile.sourceId === op.origin.sourceId;
  }

  private static sourceCommentText(text: string): string {
    let escaped = '';
    for (let i = 0; i < text.length; i++) {
      const c = text.charAt(i);
      if (c === '\\') {
        escaped += '\\\\';
      } else if (c === '\n') {
        escaped += '\\n';
      } else if (c === '\r') {
        escaped += '\\r';
      } else {
        escaped += c;
      }
    }
    return escaped;
  }

  static slot(id: ValueId): string {
    return '$s' + id.id;
  }

  static cell(id: BindingId, generation: number): string {
    return generation === 0 ? '$g' + id.id : '$g' + id.id + '_' + generation;
  }

  static lengthSlot(opId: OpId): string {
    return '$n' + opId.id;
  }

  static startSlot(opId: OpId): string {
    return '$a' + opId.id;
  }

  static loopLabel(loopId: OpId): string {
    return '$L' + loopId.id;
  }

  static numberLiteral(value: number): string {
    if (value !== value) {
      return 'NaN';
    }
    if (value === Infinity) {
      return 'Infinity';
    }
    if (value === -Infinity) {
      return '-Infinity';
    }
    return JavaDouble.toString(value);
  }

  static artifactRelativePath(module: ModuleId): string {
    return module.path.replace(/\./g, '/') + '.js';
  }

  static runtimeSpecifier(module: ModuleId): string {
    return JsEmitterSession.relativeSpecifier(module.path, 'deal/runtime');
  }

  static relativeSpecifier(fromModulePath: string, targetPath: string): string {
    const moduleArtifact = (fromModulePath === null ? '' : fromModulePath).replace(/\./g, '/');
    const targetArtifact = targetPath.replace(/\./g, '/');
    const moduleLast = moduleArtifact.lastIndexOf('/');
    const moduleDir = moduleLast < 0 ? '' : moduleArtifact.substring(0, moduleLast);
    const targetLast = targetArtifact.lastIndexOf('/');
    const targetDir = targetLast < 0 ? '' : targetArtifact.substring(0, targetLast);
    const targetName = targetLast < 0 ? targetArtifact : targetArtifact.substring(targetLast + 1);
    const moduleSegs = moduleDir.length === 0 ? [] : moduleDir.split('/');
    const targetSegs = targetDir.length === 0 ? [] : targetDir.split('/');
    let common = 0;
    while (common < moduleSegs.length && common < targetSegs.length
        && moduleSegs[common] === targetSegs[common]) {
      common++;
    }
    let specifier = '';
    for (let i = common; i < moduleSegs.length; i++) {
      if (specifier.length > 0) {
        specifier += '/';
      }
      specifier += '..';
    }
    for (let i = common; i < targetSegs.length; i++) {
      if (specifier.length > 0) {
        specifier += '/';
      }
      specifier += targetSegs[i];
    }
    if (specifier.length > 0) {
      specifier += '/';
    }
    specifier += targetName;
    return specifier.startsWith('.') ? specifier : './' + specifier;
  }

  static numeric(operand: string): string {
    return '$rt.numOf(' + operand + ')';
  }

  static nullableSideExpr(side: NullableSide, left: string, right: string): string {
    if (side === NullableSide.LEFT) {
      return left;
    }
    if (side === NullableSide.RIGHT) {
      return right;
    }
    throw new Error('a nullable-null comparison carries side LEFT or RIGHT, got ' + side);
  }

  static adapterParameters(targetArity: number): string {
    let params = '';
    for (let i = 0; i < targetArity; i++) {
      if (params.length > 0) {
        params += ', ';
      }
      params += '$p' + i;
    }
    if (params.length > 0) {
      params += ', ';
    }
    params += '$file, $line, $column';
    return params;
  }

  static adapterInnerArguments(sourceArity: number): string {
    let args = '';
    for (let i = 0; i < sourceArity; i++) {
      if (args.length > 0) {
        args += ', ';
      }
      args += '$p' + i;
    }
    if (args.length > 0) {
      args += ', ';
    }
    args += '$file, $line, $column';
    return args;
  }

  static spanArgs(op: SemanticOp): string {
    const span = op.origin === null ? null : op.origin.span;
    if (span === null) {
      return '$rt.undefined, $rt.undefined, $rt.undefined';
    }
    return JsEmitterSession.jsString(span.file) + ', ' + span.startLine + ', '
      + span.startColumn;
  }

  static jsString(text: string): string {
    let sb = '"';
    for (let i = 0; i < text.length; i++) {
      const c = text.charAt(i);
      const code = text.charCodeAt(i);
      if (c === '"') {
        sb += '\\"';
      } else if (c === '\\') {
        sb += '\\\\';
      } else if (c === '\n') {
        sb += '\\n';
      } else if (c === '\r') {
        sb += '\\r';
      } else if (c === '\t') {
        sb += '\\t';
      } else if (c === '\b') {
        sb += '\\b';
      } else if (c === '\f') {
        sb += '\\f';
      } else if (c === '\u2028') {
        sb += '\\u2028';
      } else if (c === '\u2029') {
        sb += '\\u2029';
      } else if (code < 0x20 || (code >= 0xD800 && code <= 0xDFFF)) {
        sb += '\\u' + ('000' + code.toString(16)).slice(-4);
      } else {
        sb += c;
      }
    }
    sb += '"';
    return sb;
  }
}

export function emitProductionProject(input: JsEmissionInput): JsProjectEmission {
  if (input === null) {
    throw new Error('input must not be null');
  }
  return new JsEmitterSession(input).emit();
}
