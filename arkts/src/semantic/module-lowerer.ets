// ModuleLowerer — port of SemanticLowerer.ModuleLowerer: the per-module
// lowering walker emitting the executable IR. Ported method-by-method from
// the JVM class; this file grows as the walkers land.

import {
  BindingId, BlockId, FunctionId, ModuleId, OpId, ValueId, ClassFactoryId
} from './ir/ids';
import {
  BindingGeneration, BindingCellKind
} from './ir/selectors';
import { ClassLayout, FunctionExecutionBinding, LoweredBodyBinding, ClassFieldLayout,
  ExternalFunctionBinding, ExternalExecutionOwner, HostFunctionBinding, HostFunctionValueBinding,
  DynamicFunctionValueBinding, AdapterBinding, AdaptValueRef } from './ir/execution-binding';
import {
  LoweredFunction, LoweredModuleUnit, ClassFactoryRegistry
} from './ir/lowered-module-unit';
import { ModuleIdentityBuiltin } from '../identity/identity';
import {
  ClassBindingFacts, ExportPlan, ModuleInitPlan, StructuredBodyTable,
  SemanticProfile, InitializationMode, ExportInterface
} from './ir/module-tail';
import { ConstructKind } from './ir/construct-kind';
import { SemanticOpKind } from './ir/semantic-op-kind';
import { SemanticOp, OperationContractSnapshot, InternalResultType } from './ir/semantic-op';
import {
  KindPayload, BranchPayload, LoopPayload, ForEachPayload, TryCatchPayload,
  StdlibCallPayload, UnaryPayload, BinaryPayload, BindingLoadPayload, ConstPayload,
  StringConcatPayload, BoundaryPayload, BindingAllocPayload, ThrowPayload, BreakPayload,
  ContinuePayload, DiscardPayload, UnreachablePayload, BindingInitPayload, ArrayNewPayload, TableNewPayload,
  ArrayLengthPayload, ObjectKeysPayload, ArrayElementGetPayload, ArrayHasPayload, ArrayJoinPayload,
  ArraySearchPayload, ArrayConcatPayload, ArraySlicePayload, ArrayPopPayload, ArraySplicePayload,
  IndexNormalizePayload, IndexReadPayload, IndexWritePayload, TableEntry,
  MemberReadPayload,
  MemberWritePayload, OptionalReadPayload, ReturnPayload, ExportReadPayload, BindingStorePayload,
  AssignPayload,
  ClosureNewPayload, FunctionAdaptPayload, RecursiveGroupInitPayload, CallPayload, CallCalleeStatic,
  CallCalleeIndirect,
  CallCalleeDynamic, DynamicReturnBoundary,
  ModuleInitPayload, ModuleImportPayload, ClassFactoryPayload, FieldReadPayload,
  FieldWritePayload,
  ExportPublishPayload, ExternalEntryPayload, EntryInvokePayload, ProvidedField,
  FieldBoundary, ClassNewPayload, JsonParsePayload, JsonFromClassPayload, JsonToClassPayload,
  AsyncStartPayload, AwaitPayload, HasFieldPayload, MemberDeletePayload, IndexDeletePayload,
  FieldDeletePayload, DeletePayload
} from './ir/kind-payload';
import { SourceOrigin, SourceSpan, AnchorId, SourceOriginKind } from './ir/source-origin';
import { SemanticIdAllocator, FunctionAllocationIdentity } from './ir/id-allocator';
import { ClassId, SemanticValue } from './ir/ids';
import { AsyncTokenId, AsyncTokenCanonical, AsyncTokenAlias, AsyncTokenOwner, AsyncLinkKind } from './ir/async-token-id';
import { FailurePolicyId, BoundaryKind, IndexMode, ModuleImportKind, IterationMode, ParameterBoundaryMode } from './ir/ir-enums';
import {
  ProgramNode, StatementNode, Block, ExpressionNode, IdentifierExpr, LiteralExpr, FunctionExpr,
  UnaryExpr, BinaryExpr, ConditionalExpr, TemplateLiteralExpr, BinaryOp, UnaryOp, NullLiteral, BooleanLiteral,
  NumberLiteral, StringLiteral, IfStatement, ElseIfBranch, ElseBlockBranch, WhileStatement,
  TryStatement, ThrowStatement, BreakStatement, ContinueStatement, ExpressionStatement,
  ForStatement, ForOfStatement, DeleteStatement, VariableDeclaration, ArrayLiteralExpr, ObjectLiteralExpr,
  AssertionExpr, AwaitExpression,
  IndexExpr, OptionalGuardExpr, OptionalChainExpr, MemberAccessExpr, ReturnStatement, CallExpr, AssignmentExpr, FunctionDeclaration,
  ClassDeclaration, ExportDeclaration, ImportDeclaration, Parameter, ClassField, TypeNode,
  NamedType, QualifiedType, ArrayTypeNode, NullableType, FunctionTypeNode, InstanceofExpr,
  HasExpr, AssignmentOperator
} from '../ast/nodes';
import { CheckResult } from '../checker/check-result';
import { IntrinsicOperation } from '../checker/intrinsic-operation';
import { Span } from '../ast/nodes';
import {
  ClosedSelector, UnarySelector, BinarySelector, ControlSelector, RuntimeValidation,
  DeleteTargetKind,
  StdlibFunctionId, SemanticCapability, AssignTargetKind, CallMode, ConstructionProvider, CaptureMode,
  AsyncStartSource, ExternalAsyncLink
} from './ir/selectors';
import {
  DealType, TypeBoolean, TypeNumber, TypeString, TypeArray, TypeTable, TypeNullable,
  TypeErrorType,
  TypeUndefined, TypeNull, TypeUnknown, TypeVoid, TypeNever, TypeFunc, TypeClass, Types
} from '../types/types';
import {
  DescFunc, DescUndefined, DescVoid, DescNull, DescBoolean, DescNumber, DescString, DescClass, DescArray,
  RuntimeDescriptor
} from './ir/runtime-descriptor';
import {
  ScalarValue, ScalarUndefined, ScalarNull, ScalarBoolean, ScalarNumber, ScalarString
} from './ir/scalar-value';
import { FunctionBindingRegistry } from './function-binding-registry';
import { ContainerPayloadDescriptors } from './container-payload-descriptors';
import { DescriptorService } from './checked-input';
import { ComparisonSelectorLowering } from './comparison-selector-lowering';
import {
  SymbolTable, VariableSymbol, ModuleSymbol, FunctionSymbol, ClassSymbol, IntrinsicSymbol
} from '../checker/symbols';
import { NameResolver } from '../checker/name-resolver';
import { StdlibCallRecognition, StdlibCatalogEntry, StdlibFunctionCatalog } from './stdlib-function-catalog';
import { ExternalModuleKind, ResolvedImport } from './ir/module-tail';
import { LoweringContextHash } from './ir/lowering-context-hash';

export class BlockExitState {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly OPEN: BlockExitState = new BlockExitState('OPEN');
  static readonly RETURN_OR_THROW: BlockExitState = new BlockExitState('RETURN_OR_THROW');
  static readonly TRANSFER: BlockExitState = new BlockExitState('TRANSFER');

  toString(): string {
    return this.name;
  }
}

export class BlockExit {
  static readonly OPEN: BlockExit = new BlockExit(true, false);

  readonly canCompleteNormally: boolean;
  readonly transfers: boolean;

  constructor(canCompleteNormally: boolean, transfers: boolean) {
    this.canCompleteNormally = canCompleteNormally;
    this.transfers = transfers;
  }

  state(): BlockExitState {
    if (this.canCompleteNormally) {
      return BlockExitState.OPEN;
    }
    return this.transfers ? BlockExitState.TRANSFER : BlockExitState.RETURN_OR_THROW;
  }
}

export class BindingProducer {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly FOR_EACH: BindingProducer = new BindingProducer('FOR_EACH');
  static readonly BINDING_ALLOC: BindingProducer = new BindingProducer('BINDING_ALLOC');
  static readonly RECURSIVE_GROUP_INIT: BindingProducer = new BindingProducer('RECURSIVE_GROUP_INIT');

  toString(): string {
    return this.name;
  }
}

export class BindingCoreIncarnation {
  readonly generation: number;
  readonly scope: BlockId;
  readonly cellKind: BindingCellKind;
  readonly mutable: boolean;
  readonly producer: BindingProducer;
  readonly pinnedSharedCell: boolean;

  constructor(generation: number, scope: BlockId, cellKind: BindingCellKind, mutable: boolean,
              producer: BindingProducer, pinnedSharedCell: boolean) {
    if (scope === null) {
      throw new Error('scope must not be null');
    }
    if (cellKind === null) {
      throw new Error('cellKind must not be null');
    }
    if (producer === null) {
      throw new Error('producer must not be null');
    }
    if (generation < 0) {
      throw new Error('generation must be >= 0, got ' + generation);
    }
    this.generation = generation;
    this.scope = scope;
    this.cellKind = cellKind;
    this.mutable = mutable;
    this.producer = producer;
    this.pinnedSharedCell = pinnedSharedCell;
  }
}

export class BindingCoreBinding {
  readonly name: string;
  readonly binding: BindingId;
  readonly incarnations: BindingCoreIncarnation[];

  constructor(name: string, binding: BindingId, incarnations: BindingCoreIncarnation[]) {
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    if (incarnations === null) {
      throw new Error('incarnations must not be null');
    }
    this.name = name;
    this.binding = binding;
    this.incarnations = incarnations.slice();
  }
}

export class BindingCoreFacts {
  readonly bindings: BindingCoreBinding[];

  constructor(bindings: BindingCoreBinding[]) {
    if (bindings === null) {
      throw new Error('bindings must not be null');
    }
    this.bindings = bindings.slice();
  }

  static empty(): BindingCoreFacts {
    return new BindingCoreFacts([]);
  }
}

export class CellKindDerivation {
  private readonly captureReferences: Set<BindingCoreIncarnation> =
    new Set<BindingCoreIncarnation>();

  registerCaptureReference(incarnation: BindingCoreIncarnation): void {
    if (incarnation === null) {
      throw new Error('incarnation must not be null');
    }
    this.captureReferences.add(incarnation);
  }

  isCaptured(incarnation: BindingCoreIncarnation): boolean {
    return this.captureReferences.has(incarnation);
  }

  captureReferenceCount(): number {
    return this.captureReferences.size;
  }

  cellKindOf(incarnation: BindingCoreIncarnation): BindingCellKind {
    if (incarnation === null) {
      throw new Error('incarnation must not be null');
    }
    if (incarnation.pinnedSharedCell || this.isCaptured(incarnation)) {
      return BindingCellKind.SHARED_CELL;
    }
    return BindingCellKind.DIRECT;
  }
}

export class ForEachFrame {
  readonly name: string;
  readonly binding: BindingId;
  readonly generation: number;

  constructor(name: string, binding: BindingId, generation: number) {
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    if (generation < 0) {
      throw new Error('generation must be >= 0, got ' + generation);
    }
    this.name = name;
    this.binding = binding;
    this.generation = generation;
  }
}

export class CatchFrame {
  readonly name: string;
  readonly binding: BindingId;
  readonly outerFrameCount: number;

  constructor(name: string, binding: BindingId, outerFrameCount: number) {
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    this.name = name;
    this.binding = binding;
    this.outerFrameCount = outerFrameCount;
  }
}

export class InvocationShape {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly SOURCE_CALL: InvocationShape = new InvocationShape('SOURCE_CALL');
  static readonly SOURCE_ASYNC: InvocationShape = new InvocationShape('SOURCE_ASYNC');
  static readonly EXTERNAL_ENTRY_SHAPE: InvocationShape = new InvocationShape('EXTERNAL_ENTRY_SHAPE');
  static readonly CALLBACK_SHAPE: InvocationShape = new InvocationShape('CALLBACK_SHAPE');

  toString(): string {
    return this.name;
  }
}

export class FunctionContext {
  readonly functionId: FunctionId;
  readonly bodyBlock: BlockId;
  readonly signature: DescFunc;
  readonly returnBoundaryOpId: OpId;
  readonly callSiteOpId: OpId;
  readonly parameterTypeSpans: (Span | null)[];
  returnBoundaryEmitted: boolean = false;
  returnCellReturnParented: boolean = false;
  callSiteUsed: boolean = false;
  shape: InvocationShape | null = null;
  shapeOpId: OpId | null = null;
  generatedHelper: boolean = false;

  constructor(functionId: FunctionId, bodyBlock: BlockId, signature: DescFunc,
              returnBoundaryOpId: OpId, callSiteOpId: OpId,
              parameterTypeSpans: (Span | null)[]) {
    this.functionId = functionId;
    this.bodyBlock = bodyBlock;
    this.signature = signature;
    this.returnBoundaryOpId = returnBoundaryOpId;
    this.callSiteOpId = callSiteOpId;
    this.parameterTypeSpans = parameterTypeSpans.slice();
  }

  parameterSpan(index: number): Span {
    const span = index < this.parameterTypeSpans.length
      ? this.parameterTypeSpans[index] : null;
    if (span === null) {
      throw new Error('the declared parameter ' + (index + 1) + ' of function id '
        + this.functionId.id + ' has no recorded type annotation');
    }
    return span;
  }

  assignShape(candidate: InvocationShape, candidateOpId: OpId): void {
    if (this.shape === null) {
      this.shape = candidate;
      this.shapeOpId = candidateOpId;
      return;
    }
    if (this.shape !== candidate) {
      throw new Error('function id ' + this.functionId.id
        + ' is invoked under two invocation shapes (' + this.shape + ' and '
        + candidate + ') — the statically-resolved slice admits exactly '
        + 'one shape per function');
    }
  }

  invocationOpId(): OpId {
    return this.shapeOpId !== null ? this.shapeOpId : this.callSiteOpId;
  }
}

export class BindingCell {
  readonly name: string;
  readonly id: BindingId;
  readonly incarnations: BindingCoreIncarnation[] = [];

  constructor(name: string, id: BindingId) {
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (id === null) {
      throw new Error('id must not be null');
    }
    this.name = name;
    this.id = id;
  }
}

export class FrameEntry {
  readonly cell: BindingCell;
  readonly incarnation: BindingCoreIncarnation;

  constructor(cell: BindingCell, incarnation: BindingCoreIncarnation) {
    this.cell = cell;
    this.incarnation = incarnation;
  }
}

export class BindingSite {
  readonly binding: BindingId;
  readonly generation: number;

  constructor(binding: BindingId, generation: number) {
    this.binding = binding;
    this.generation = generation;
  }
}

export class ImportMaterialization {
  readonly binding: FunctionExecutionBinding | null;
  readonly descriptor: RuntimeDescriptor;
  readonly value: ValueId;

  constructor(binding: FunctionExecutionBinding | null, descriptor: RuntimeDescriptor,
              value: ValueId) {
    this.binding = binding;
    this.descriptor = descriptor;
    this.value = value;
  }
}

export class ProjectClassFact {
  readonly ownerModulePath: string;
  readonly factoryEntry: number;
  readonly layout: ClassLayout;

  constructor(ownerModulePath: string, factoryEntry: number, layout: ClassLayout) {
    this.ownerModulePath = ownerModulePath;
    this.factoryEntry = factoryEntry;
    this.layout = layout;
  }
}

export class DeclaredParameterOrigin {
  readonly sourceId: string;
  readonly span: Span;

  constructor(sourceId: string, span: Span) {
    this.sourceId = sourceId;
    this.span = span;
  }
}

export class FrameResolution {
  readonly entry: FrameEntry;
  readonly frameIndex: number;

  constructor(entry: FrameEntry, frameIndex: number) {
    if (entry === null) {
      throw new Error('entry must not be null');
    }
    if (frameIndex < 0) {
      throw new Error('frameIndex must be >= 0, got ' + frameIndex);
    }
    this.entry = entry;
    this.frameIndex = frameIndex;
  }
}

export class CapturedCell {
  readonly cell: BindingCell;
  readonly incarnation: BindingCoreIncarnation;

  constructor(cell: BindingCell, incarnation: BindingCoreIncarnation) {
    this.cell = cell;
    this.incarnation = incarnation;
  }
}

export class ClosureCapture {
  readonly name: string;
  readonly binding: BindingId;
  readonly generation: number;
  readonly scope: BlockId;
  readonly producer: BindingProducer;

  constructor(name: string, binding: BindingId, generation: number, scope: BlockId,
              producer: BindingProducer) {
    this.name = name;
    this.binding = binding;
    this.generation = generation;
    this.scope = scope;
    this.producer = producer;
  }
}

export class ClosureFacts {
  readonly functionId: FunctionId;
  readonly signature: DescFunc;
  readonly bodyBlock: BlockId;
  readonly captures: ClosureCapture[];

  constructor(functionId: FunctionId, signature: DescFunc, bodyBlock: BlockId,
              captures: ClosureCapture[]) {
    this.functionId = functionId;
    this.signature = signature;
    this.bodyBlock = bodyBlock;
    this.captures = captures.slice();
  }
}

export class GroupMemberFacts {
  readonly name: string;
  readonly binding: BindingId;
  readonly functionId: FunctionId;
  readonly identity: ValueId;
  readonly signature: DescFunc;
  readonly bodyBlock: BlockId;
  readonly captures: ClosureCapture[];

  constructor(name: string, binding: BindingId, functionId: FunctionId, identity: ValueId,
              signature: DescFunc, bodyBlock: BlockId, captures: ClosureCapture[]) {
    this.name = name;
    this.binding = binding;
    this.functionId = functionId;
    this.identity = identity;
    this.signature = signature;
    this.bodyBlock = bodyBlock;
    this.captures = captures.slice();
  }
}

export class GroupFacts {
  readonly opId: OpId;
  readonly members: GroupMemberFacts[];
  readonly block: BlockId;

  constructor(opId: OpId, members: GroupMemberFacts[], block: BlockId) {
    this.opId = opId;
    this.members = members.slice();
    this.block = block;
  }
}

export class ClassLayoutPlan {
  readonly layout: ClassLayout;
  readonly declaration: ClassDeclaration;
  readonly descriptors: Map<string, RuntimeDescriptor>;

  constructor(layout: ClassLayout, declaration: ClassDeclaration,
              descriptors: Map<string, RuntimeDescriptor>) {
    this.layout = layout;
    this.declaration = declaration;
    this.descriptors = descriptors;
  }
}

export class ModuleLowerer {
  private readonly module: ModuleId;
  private readonly entryReturn: RuntimeDescriptor;
  private readonly selectedEntry: boolean;
  private readonly sourceId: string;
  private readonly checks: CheckResult;
  private readonly ids: SemanticIdAllocator;
  private readonly moduleInitBlock: BlockId;
  private nextOrdinal: number = 0;
  private readonly ops: SemanticOp[] = [];
  private readonly blockOps: Map<BlockId, OpId[]> = new Map<BlockId, OpId[]>();
  private readonly opBlocks: Map<OpId, BlockId> = new Map<OpId, BlockId>();
  private readonly blockOwners: Map<BlockId, OpId> = new Map<BlockId, OpId>();
  private readonly blockParents: OpId[] = [];
  private readonly loopTargets: OpId[] = [];
  private readonly blockTerminated: Map<BlockId, boolean> = new Map<BlockId, boolean>();
  private readonly blockExits: Map<BlockId, BlockExit> = new Map<BlockId, BlockExit>();
  private readonly chainParents: OpId[] = [];
  private hostClassLayouts: Map<string, ClassLayout> = new Map<string, ClassLayout>();
  private readonly variableBindings: Map<Object, BindingId> = new Map<Object, BindingId>();
  private readonly syntheticTypes: Map<Object, DealType> = new Map<Object, DealType>();
  private readonly optionalValues: Map<ExpressionNode, BindingId> = new Map<ExpressionNode, BindingId>();
  private readonly bindingCore: boolean;
  private readonly closureCore: boolean;
  private readonly groupCore: boolean;
  private readonly proofAnalysis: boolean;
  private readonly creationRuleAnalysis: boolean;
  private readonly shapeMapAnalysis: boolean;
  private readonly fullProgram: boolean;
  private readonly classCore: boolean;
  private readonly classLayouts: Map<ClassId, ClassLayout> = new Map<ClassId, ClassLayout>();
  private readonly functions: Map<FunctionId, LoweredFunction> = new Map<FunctionId, LoweredFunction>();
  private constructionEntries: Map<string, number> | null = null;
  private readonly factoryRegistry: Map<number, OpId> = new Map<number, OpId>();
  private readonly parameterBindings: Set<BindingId> = new Set<BindingId>();
  private readonly importAliasBindings: Set<BindingId> = new Set<BindingId>();
  private readonly importAliasCells: Map<string, BindingId> = new Map<string, BindingId>();
  private readonly blockStack: BlockId[] = [];
  private readonly emitTargets: SemanticOp[][] = [];
  private readonly programSpan: Span;
  private readonly frames: ForEachFrame[] = [];
  private readonly catchFrames: CatchFrame[] = [];
  private readonly cellKinds: CellKindDerivation = new CellKindDerivation();
  private readonly bindingScopes: Map<string, FrameEntry>[] = [];
  private readonly bindingCells: BindingCell[] = [];
  private readonly cellsById: Map<BindingId, BindingCell> = new Map<BindingId, BindingCell>();
  private readonly captureBorders: number[] = [];
  private readonly captureCollectors: CapturedCell[][] = [];
  private readonly assignedNameScopes: Set<string>[] = [];
  private readonly assignedNamesOfBinding: Map<BindingId, Set<string>> =
    new Map<BindingId, Set<string>>();
  private readonly checkerScopeNodes: StatementNode[] = [];
  private readonly registry: FunctionBindingRegistry = new FunctionBindingRegistry();
  private readonly functionIdentity: Map<BindingCoreIncarnation, ValueId> =
    new Map<BindingCoreIncarnation, ValueId>();
  private readonly callArgumentReads: Set<MemberAccessExpr> = new Set<MemberAccessExpr>();
  private readonly functionStack: FunctionContext[] = [];
  private moduleImports: ResolvedImport[] = [];
  private moduleExports: ExportInterface[] = [];
  private readonly functionContexts: Map<BindingCoreIncarnation, FunctionContext> =
    new Map<BindingCoreIncarnation, FunctionContext>();
  private readonly moduleFunctionContexts: Map<string, FunctionContext> =
    new Map<string, FunctionContext>();
  private readonly classLayoutPlans: Map<ClassId, ClassLayoutPlan> =
    new Map<ClassId, ClassLayoutPlan>();
  private readonly hoistedClassDeclarations: Set<ClassDeclaration> =
    new Set<ClassDeclaration>();
  private readonly moduleFunctionIdentities: Map<string, ValueId> =
    new Map<string, ValueId>();
  private currentFunctionName: string = '<module>';
  private calleeExternalEntries: Map<string, Map<string, OpId>> =
    new Map<string, Map<string, OpId>>();
  private declaredParameterAnnotations: Map<string, Map<string, (Span | null)[]>> =
    new Map<string, Map<string, (Span | null)[]>>();
  private declaredParameterSourceIds: Map<string, string> = new Map<string, string>();
  private projectClassFacts: Map<string, ProjectClassFact> =
    new Map<string, ProjectClassFact>();
  private readonly exportedClassIds: Set<ClassId> = new Set<ClassId>();
  private readonly jsonableClassTexts: Set<string> = new Set<string>();
  private readonly contextsByBindingId: Map<BindingId, FunctionContext> =
    new Map<BindingId, FunctionContext>();
  private readonly contextsByFunctionId: Map<FunctionId, FunctionContext> =
    new Map<FunctionId, FunctionContext>();
  private readonly moduleEntryExportNames: Map<FunctionId, string> =
    new Map<FunctionId, string>();
  private readonly nestedGroupMemberBindings: Set<BindingId> = new Set<BindingId>();
  private readonly bodiesPendingCaptures: Set<FunctionId> = new Set<FunctionId>();

  constructor(module: ModuleId, sourceId: string, checks: CheckResult,
              ids: SemanticIdAllocator, bindingCore: boolean, closureCore: boolean,
              groupCore: boolean, proofAnalysis: boolean, creationRuleAnalysis: boolean,
              shapeMapAnalysis: boolean, programSpan: Span, fullProgram: boolean,
              classCore: boolean, profile: SemanticProfile = SemanticProfile.DEAL_V1_5_BINARY64,
              selectedEntry: boolean = true) {
    if (module === null) {
      throw new Error('module must not be null');
    }
    if (sourceId === null) {
      throw new Error('sourceId must not be null');
    }
    if (checks === null) {
      throw new Error('checks must not be null');
    }
    if (ids === null) {
      throw new Error('ids must not be null');
    }
    if (programSpan === null) {
      throw new Error('programSpan must not be null');
    }
    this.module = module;
    // Isolated full-program callers select their sole module by default.
    this.selectedEntry = selectedEntry;
    this.entryReturn = profile === SemanticProfile.DEAL_V1_6_BINARY64
      ? DescVoid.INSTANCE : DescNull.INSTANCE;
    this.sourceId = sourceId;
    this.checks = checks;
    this.ids = ids;
    this.bindingCore = bindingCore;
    this.closureCore = closureCore && bindingCore;
    this.groupCore = groupCore && this.closureCore;
    this.proofAnalysis = proofAnalysis;
    this.creationRuleAnalysis = creationRuleAnalysis;
    this.shapeMapAnalysis = shapeMapAnalysis && this.creationRuleAnalysis;
    this.fullProgram = fullProgram && bindingCore;
    this.classCore = classCore;
    if (this.bindingCore) {
      this.bindingScopes.push(new Map<string, FrameEntry>());
    }
    this.programSpan = programSpan;
    this.moduleInitBlock = ids.nextBlockId(module, this.nextOrdinal++, 0);
    this.blockOps.set(this.moduleInitBlock, []);
    this.blockTerminated.set(this.moduleInitBlock, false);
    this.blockStack.push(this.moduleInitBlock);
    this.emitTargets.push(this.ops);
  }

  private allocateBlock(): BlockId {
    const block = this.ids.nextBlockId(this.module, this.nextOrdinal++, 0);
    this.blockOps.set(block, []);
    this.blockTerminated.set(block, false);
    return block;
  }

  private pushBlock(block: BlockId): void {
    if (!this.blockOps.has(block)) {
      throw new Error('pushing an unregistered block (producer defect)');
    }
    this.blockStack.push(block);
  }

  private popBlock(): void {
    if (this.blockStack.length <= 1) {
      throw new Error('popping the root module-init block (producer defect)');
    }
    this.blockStack.pop();
  }

  private emitTarget(): SemanticOp[] {
    return this.emitTargets[this.emitTargets.length - 1];
  }

  private emit(op: SemanticOp): void {
    this.emitAt(this.emitTarget().length, op);
  }

  private emitUnattached(op: SemanticOp): void {
    this.emitTarget().push(op);
    const owned = ModuleLowerer.ownedBlocksOf(op);
    for (let i = 0; i < owned.length; i++) {
      const ownedBlock = owned[i];
      if (ownedBlock !== null) {
        this.blockOwners.set(ownedBlock, op.opId);
      }
    }
  }

  private emitAt(mark: number, op: SemanticOp): void {
    const target = this.emitTarget();
    target.splice(mark, 0, op);
    const block = this.blockStack[this.blockStack.length - 1];
    if (this.blockOps.has(block)) {
      const opsOfBlock = this.blockOps.get(block);
      if (opsOfBlock !== undefined) {
        opsOfBlock.push(op.opId);
      }
      this.opBlocks.set(op.opId, block);
    }
    const owned = ModuleLowerer.ownedBlocksOf(op);
    for (let i = 0; i < owned.length; i++) {
      const ownedBlock = owned[i];
      if (ownedBlock !== null) {
        this.blockOwners.set(ownedBlock, op.opId);
      }
    }
  }

  private static ownedBlocksOf(op: SemanticOp): BlockId[] {
    const payload = op.payload;
    if (payload instanceof BranchPayload) {
      const branch = payload as BranchPayload;
      if (branch.alternateBlock === null) {
        return [branch.selectedBlock];
      }
      return [branch.selectedBlock, branch.alternateBlock];
    }
    if (payload instanceof LoopPayload) {
      const loop = payload as LoopPayload;
      const blocks: BlockId[] = [];
      if (loop.initBlock !== null) {
        blocks.push(loop.initBlock);
      }
      blocks.push(loop.bodyBlock);
      if (loop.updateBlock !== null) {
        blocks.push(loop.updateBlock);
      }
      return blocks;
    }
    if (payload instanceof ForEachPayload) {
      return [(payload as ForEachPayload).body];
    }
    if (payload instanceof TryCatchPayload) {
      const tryCatch = payload as TryCatchPayload;
      return [tryCatch.tryBlock, tryCatch.catchBlock];
    }
    return [];
  }

  private currentParent(): OpId | null {
    if (this.chainParents.length > 0) {
      return this.chainParents[this.chainParents.length - 1];
    }
    if (this.blockParents.length > 0) {
      return this.blockParents[this.blockParents.length - 1];
    }
    return null;
  }

  private pushBlockParent(structureOpId: OpId): void {
    this.blockParents.push(structureOpId);
  }

  private popBlockParent(): void {
    if (this.blockParents.length === 0) {
      throw new Error('popping an empty block-parent stack (producer defect)');
    }
    this.blockParents.pop();
  }

  private pushLoopTarget(loopOpId: OpId): void {
    this.loopTargets.push(loopOpId);
  }

  private popLoopTarget(): void {
    if (this.loopTargets.length === 0) {
      throw new Error('popping an empty loop-target stack (producer defect)');
    }
    this.loopTargets.pop();
  }

  private terminateBlock(): void {
    this.blockTerminated.set(this.blockStack[this.blockStack.length - 1], true);
    this.markExit(this.blockStack[this.blockStack.length - 1], BlockExitState.RETURN_OR_THROW);
  }

  private transferBlock(): void {
    this.blockTerminated.set(this.blockStack[this.blockStack.length - 1], true);
    this.markExit(this.blockStack[this.blockStack.length - 1], BlockExitState.TRANSFER);
  }

  private exitOf(block: BlockId): BlockExit {
    const exit = this.blockExits.get(block);
    return exit === undefined ? BlockExit.OPEN : exit;
  }

  private exitStateOf(block: BlockId): BlockExitState {
    return this.exitOf(block).state();
  }

  private markExit(block: BlockId, state: BlockExitState): void {
    if (state === BlockExitState.OPEN) {
      return;
    }
    if (state === BlockExitState.RETURN_OR_THROW) {
      this.markStatementExit(block, false, false);
    } else {
      this.markStatementExit(block, false, true);
    }
  }

  private markStatementExit(block: BlockId, canCompleteNormally: boolean,
                            transfers: boolean): void {
    const current = this.exitOf(block);
    if (!current.canCompleteNormally) {
      return;
    }
    this.blockExits.set(block, new BlockExit(canCompleteNormally,
      current.transfers || transfers));
  }

  private buildOp(opId: OpId, kind: SemanticOpKind, payload: KindPayload,
                  result: ValueId | null,
                  resultType: RuntimeDescriptor | InternalResultType | null,
                  failurePolicy: FailurePolicyId, origin: SourceOrigin): SemanticOp {
    return this.buildOpWith(opId, kind, payload, result, resultType, [], [], failurePolicy, origin);
  }

  private buildOpWithValue(opId: OpId, kind: SemanticOpKind, payload: KindPayload,
                            result: SemanticValue | null,
                            resultType: RuntimeDescriptor | InternalResultType | null,
                            operands: ValueId[], operandTypes: RuntimeDescriptor[],
                            failurePolicy: FailurePolicyId, origin: SourceOrigin): SemanticOp {
    const contract = this.contractOf(kind, payload, resultType, operandTypes, failurePolicy);
    return new SemanticOp(opId, kind, origin, result, resultType, operands,
      operandTypes, payload, failurePolicy, contract);
  }

  private buildOpWith(opId: OpId, kind: SemanticOpKind, payload: KindPayload,
                      result: ValueId | null,
                      resultType: RuntimeDescriptor | InternalResultType | null,
                      operands: ValueId[], operandTypes: RuntimeDescriptor[],
                      failurePolicy: FailurePolicyId, origin: SourceOrigin): SemanticOp {
    const contract = this.contractOf(kind, payload, resultType, operandTypes, failurePolicy);
    return new SemanticOp(opId, kind, origin, result, resultType, operands,
      operandTypes, payload, failurePolicy, contract);
  }

  private contractOf(kind: SemanticOpKind, payload: KindPayload,
                     resultType: RuntimeDescriptor | InternalResultType | null,
                     operandTypes: RuntimeDescriptor[], failurePolicy: FailurePolicyId): OperationContractSnapshot {
    let selector: ClosedSelector | null = null;
    if (payload instanceof StdlibCallPayload) {
      selector = payload.selector();
    } else if (payload instanceof UnaryPayload) {
      selector = payload.selector;
    } else if (payload instanceof BinaryPayload) {
      selector = payload.selector;
    }
    return new OperationContractSnapshot(OperationContractSnapshot.VERSION, kind, resultType,
      operandTypes, selector, payload, failurePolicy, []);
  }

  private toSourceSpan(span: Span): SourceSpan {
    return new SourceSpan(span.file, span.startLine, span.startColumn,
      span.endLine, span.endColumn, span.startScalarOffset, span.endScalarOffset);
  }

  private checkedType(expr: Object): DealType {
    const synthetic = this.syntheticTypes.get(expr);
    if (synthetic !== undefined) {
      return synthetic;
    }
    const type = this.checks.typeMap.get(expr as ExpressionNode);
    if (type === undefined || type === null) {
      throw new Error('checked type missing (a missing checker fact is a producer '
        + 'defect — never an invented op)');
    }
    if (type instanceof TypeErrorType) {
      const node = expr as ExpressionNode;
      throw new Error('Type.Error reached the lowering in ' + this.currentFunctionName
        + ' at ' + node.span.startLine + ':' + node.span.startColumn
        + ' (checker sentinel without a diagnostic)');
    }
    return type;
  }

  private emitValueOp(kind: SemanticOpKind, payload: KindPayload, span: Span,
                      resultType: RuntimeDescriptor, failurePolicy: FailurePolicyId): ValueId {
    return this.emitOperandOp(kind, payload, [], [], span, resultType, failurePolicy, null);
  }

  private emitValueOpSlot(kind: SemanticOpKind, payload: KindPayload, span: Span,
                          resultType: RuntimeDescriptor, failurePolicy: FailurePolicyId,
                          slot: ValueId | null): ValueId {
    return this.emitOperandOp(kind, payload, [], [], span, resultType, failurePolicy, slot);
  }

  private emitOperandOp(kind: SemanticOpKind, payload: KindPayload, operands: ValueId[],
                        operandTypes: RuntimeDescriptor[], span: Span,
                        resultType: RuntimeDescriptor, failurePolicy: FailurePolicyId,
                        slot: ValueId | null): ValueId {
    const value = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, kind, payload, value, resultType, operands, operandTypes,
      failurePolicy, origin));
    return value;
  }

  private emitSyntheticValueOp(kind: SemanticOpKind, payload: KindPayload, span: Span,
                               resultType: RuntimeDescriptor, failurePolicy: FailurePolicyId): ValueId {
    const value = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.SYNTHETIC, anchor, null);
    this.emit(this.buildOpWith(opId, kind, payload, value, resultType, [], [], failurePolicy,
      origin));
    return value;
  }

  private producerOpId(value: ValueId): OpId {
    const target = this.emitTarget();
    for (let i = target.length - 1; i >= 0; i--) {
      const op = target[i];
      if (op.result !== null && (op.result as ValueId).id === value.id) {
        return op.opId;
      }
    }
    throw new Error('no produced op publishes value ' + value + ' (producer defect)');
  }

  private pushBindingFrame(): void {
    this.bindingScopes.splice(0, 0, new Map<string, FrameEntry>());
  }

  private popBindingFrame(): void {
    if (this.bindingScopes.length === 0) {
      throw new Error('popBindingFrame without an open binding frame (producer defect)');
    }
    this.bindingScopes.splice(0, 1);
  }

  private registerBinding(name: string, binding: BindingId,
                          incarnation: BindingCoreIncarnation): void {
    let cell = this.cellsById.get(binding);
    if (cell === undefined) {
      cell = new BindingCell(name, binding);
      this.cellsById.set(binding, cell);
      this.bindingCells.push(cell);
    }
    const declaringAssignedNames = this.assignedNameScopes[this.assignedNameScopes.length - 1];
    if (declaringAssignedNames !== undefined && !this.assignedNamesOfBinding.has(binding)) {
      this.assignedNamesOfBinding.set(binding, declaringAssignedNames);
    }
    const frame = this.bindingScopes[0];
    frame.set(name, new FrameEntry(cell, incarnation));
    cell.incarnations.push(incarnation);
  }

  private frameEntryOf(name: string): FrameEntry | null {
    const resolution = this.resolveFrame(name);
    return resolution === null ? null : resolution.entry;
  }

  private bindingSiteOf(name: string): BindingSite | null {
    const entry = this.frameEntryOf(name);
    return entry === null ? null : new BindingSite(entry.cell.id, entry.incarnation.generation);
  }

  private resolveFrame(name: string): FrameResolution | null {
    for (let i = 0; i < this.bindingScopes.length; i++) {
      const entry = this.bindingScopes[i].get(name);
      if (entry !== undefined) {
        return new FrameResolution(entry, i);
      }
    }
    return null;
  }

  private maybeRegisterCapture(name: string, resolution: FrameResolution): void {
    if (!this.closureCore || this.captureBorders.length === 0) {
      return;
    }
    const frameCount = this.bindingScopes.length;
    if (resolution.frameIndex < frameCount
        - this.captureBorders[this.captureBorders.length - 1]) {
      return;
    }
    for (let i = 0; i < this.captureBorders.length && i < this.captureCollectors.length; i++) {
      const border = this.captureBorders[i];
      const collector = this.captureCollectors[i];
      if (resolution.frameIndex < frameCount - border) {
        continue;
      }
      this.registerCaptureReference(resolution.entry, collector);
    }
  }

  private registerCaptureReference(entry: FrameEntry, collector: CapturedCell[] | null): void {
    this.cellKinds.registerCaptureReference(entry.incarnation);
    if (collector === null) {
      return;
    }
    for (let i = 0; i < collector.length; i++) {
      if (collector[i].cell === entry.cell) {
        return;
      }
    }
    collector.push(new CapturedCell(entry.cell, entry.incarnation));
  }

  private emitDynamicAwareLoad(payload: BindingLoadPayload, span: Span,
                               descriptor: RuntimeDescriptor, slot: ValueId | null): ValueId {
    const result = this.emitOperandOp(SemanticOpKind.BINDING_LOAD, payload, [], [], span,
      descriptor, FailurePolicyId.NO_DEAL_FAILURE, slot);
    if (descriptor instanceof DescFunc) {
      this.registerDynamicMaterialization(result, this.producerOpId(result), descriptor);
    }
    return result;
  }

  private registerDynamicMaterialization(result: ValueId, materializingOpId: OpId,
                                         descriptor: RuntimeDescriptor): void {
    if (!(descriptor instanceof DescFunc)) {
      return;
    }
    this.registry.registerDynamicFunctionValue(new FunctionAllocationIdentity(result.id),
      materializingOpId, descriptor as DescFunc);
  }

  private openForEachScope(name: string): ForEachFrame {
    if (name === null) {
      throw new Error('name must not be null');
    }
    const binding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    const frame = new ForEachFrame(name, binding, 0);
    this.frames.splice(0, 0, frame);
    return frame;
  }

  private closeForEachScope(): void {
    if (this.frames.length === 0) {
      throw new Error('closeForEachScope without an open loop-binding frame (producer defect)');
    }
    this.frames.splice(0, 1);
  }

  private assignedFunctionBinding(entry: FrameEntry): boolean {
    return this.assignedBinding(entry.cell.id, entry.cell.name);
  }

  private assignedBinding(binding: BindingId, name: string): boolean {
    const assigned = this.assignedNamesOfBinding.get(binding);
    return assigned !== undefined && assigned.has(name);
  }

  private lowerBindingLoad(identifier: IdentifierExpr, slot: ValueId | null): ValueId {
    const type = this.checkedType(identifier);
    if (identifier.name === 'undefined') {
      return this.emitOperandOp(SemanticOpKind.CONST,
        new ConstPayload(ScalarUndefined.INSTANCE),
        [], [], identifier.span, DescUndefined.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, slot);
    }
    for (let i = 0; i < this.frames.length; i++) {
      const frame = this.frames[i];
      if (frame.name === identifier.name) {
        const loopResolution = this.resolveFrame(frame.name);
        if (loopResolution !== null && loopResolution.entry.cell.id !== frame.binding) {
          break;
        }
        if (this.closureCore && loopResolution !== null) {
          this.maybeRegisterCapture(frame.name, loopResolution);
        }
        return this.emitDynamicAwareLoad(
          new BindingLoadPayload(frame.binding, frame.generation),
          identifier.span, ContainerPayloadDescriptors.resultDescriptorOf(type), slot);
      }
    }
    if (!this.closureCore) {
      for (let i = 0; i < this.catchFrames.length; i++) {
        const frame = this.catchFrames[i];
        if (frame.name === identifier.name) {
          const catchResolution = this.resolveFrame(frame.name);
          const innerFrames = this.bindingScopes.length - frame.outerFrameCount;
          if (catchResolution !== null && catchResolution.frameIndex < innerFrames
              && catchResolution.entry.cell.id !== frame.binding) {
            break;
          }
          return this.emitDynamicAwareLoad(
            new BindingLoadPayload(frame.binding, 0),
            identifier.span, ContainerPayloadDescriptors.resultDescriptorOf(type), slot);
        }
      }
    }
    if (this.closureCore) {
      const resolution = this.resolveFrame(identifier.name);
      if (resolution === null) {
        throw new Error("identifier '" + identifier.name
          + "' is not a declared binding of the closure walk's environment "
          + "(class/module members are E9's/E10's)");
      }
      this.maybeRegisterCapture(identifier.name, resolution);
      return this.emitResolvedLoad(identifier, type, resolution.entry, slot);
    }
    throw new Error("identifier '" + identifier.name
      + "' is not a load of an enclosing for-of loop binding or catch "
      + 'binding in this stage\'s window');
  }

  private emitResolvedLoad(identifier: IdentifierExpr, type: DealType, entry: FrameEntry,
                           slot: ValueId | null): ValueId {
    const descriptor = ContainerPayloadDescriptors.resultDescriptorOf(type);
    let result: ValueId | null = null;
    if (descriptor instanceof DescFunc && !this.assignedFunctionBinding(entry)) {
      const tracked = this.functionIdentity.get(entry.incarnation);
      result = tracked === undefined ? null : tracked;
    }
    const trackedIdentity = result !== null;
    if (result === null) {
      result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(identifier.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, SemanticOpKind.BINDING_LOAD,
      new BindingLoadPayload(entry.cell.id, entry.incarnation.generation),
      result, descriptor, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    if (!trackedIdentity) {
      this.registerDynamicMaterialization(result, opId, descriptor);
    }
    return result;
  }

  private lowerOperand(expr: ExpressionNode, slot: ValueId | null): ValueId {
    return this.emitNarrowedReadCheck(expr, this.lowerExpressionCore(expr, slot), slot);
  }

  private emitNarrowedReadCheck(expr: ExpressionNode, value: ValueId,
                                slot: ValueId | null): ValueId {
    if (!this.checks.narrowedReads.has(expr)
        || expr instanceof MemberAccessExpr || expr instanceof IndexExpr) {
      return value;
    }
    const descriptor = this.valueDescriptorOf(this.checkedType(expr));
    if (descriptor instanceof DescFunc) {
      return this.emitNarrowedConditionCheck(expr, value);
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(expr.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    const admitted = slot !== null ? slot
      : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    this.emit(this.buildOpWith(opId, SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.NARROWED_READ, descriptor, value,
        new RuntimeValidation('runtime-validation')),
      admitted, descriptor, [value], [descriptor],
      ModuleLowerer.descriptorKindPolicy(descriptor), origin));
    return admitted;
  }

  private lowerConst(literal: LiteralExpr, slot: ValueId | null): ValueId {
    const type = this.checkedType(literal);
    let scalar: ScalarValue;
    const value = literal.value;
    if (value instanceof NullLiteral) {
      scalar = ScalarNull.INSTANCE;
    } else if (value instanceof BooleanLiteral) {
      scalar = new ScalarBoolean(value.value);
    } else if (value instanceof NumberLiteral) {
      scalar = new ScalarNumber(value.value);
    } else if (value instanceof StringLiteral) {
      scalar = new ScalarString(value.value);
    } else {
      throw new Error('unexpected literal value shape');
    }
    return this.emitOperandOp(SemanticOpKind.CONST, new ConstPayload(scalar), [], [],
      literal.span, ContainerPayloadDescriptors.resultDescriptorOf(type),
      FailurePolicyId.NO_DEAL_FAILURE, slot);
  }

  private valueDescriptorOf(type: DealType): RuntimeDescriptor {
    try {
      return DescriptorService.describe(type);
    } catch (error) {
      throw new Error('value-slice descriptor position over unrepresentable checked type ('
        + (error instanceof Error ? error.message : String(error)) + ')');
    }
  }

  private static unaryPolicy(selector: UnarySelector): FailurePolicyId {
    return FailurePolicyId.NO_DEAL_FAILURE;
  }

  private static binaryPolicy(selector: BinarySelector): FailurePolicyId {
    return FailurePolicyId.NO_DEAL_FAILURE;
  }

  private lowerUnary(unary: UnaryExpr, slot: ValueId | null): ValueId {
    const operandType = this.checkedType(unary.expr);
    let selector: UnarySelector;
    if (unary.op === UnaryOp.TYPEOF) {
      selector = UnarySelector.TYPEOF;
    } else if (unary.op === UnaryOp.NOT) {
      if (!(operandType instanceof TypeBoolean)) {
        throw new Error("unary '!' over non-boolean checked operand (a missing checker fact "
          + 'is a producer defect)');
      }
      selector = UnarySelector.BOOL_NOT;
    } else if (unary.op === UnaryOp.NEG) {
      if (operandType instanceof TypeNumber) {
        selector = UnarySelector.NUMBER_NEG;
      } else {
        throw new Error("unary '-' over non-number checked operand (a missing checker fact "
          + 'is a producer defect)');
      }
    } else {
      throw new Error('unary operator outside the closed UnarySelector rows (producer defect)');
    }
    const operand = this.lowerOperand(unary.expr, null);
    return this.emitOperandOp(SemanticOpKind.UNARY, new UnaryPayload(selector),
      [operand], [this.valueDescriptorOf(operandType)],
      unary.span, this.valueDescriptorOf(this.checkedType(unary)),
      ModuleLowerer.unaryPolicy(selector), slot);
  }

  private lowerArithmeticBinary(binary: BinaryExpr, slot: ValueId | null): ValueId {
    const leftType = this.checkedType(binary.left);
    let selector: BinarySelector;
    if (leftType instanceof TypeNumber) {
      if (binary.op === BinaryOp.ADD) {
        selector = BinarySelector.NUMBER_ADD;
      } else if (binary.op === BinaryOp.SUB) {
        selector = BinarySelector.NUMBER_SUB;
      } else if (binary.op === BinaryOp.MUL) {
        selector = BinarySelector.NUMBER_MUL;
      } else if (binary.op === BinaryOp.DIV) {
        selector = BinarySelector.NUMBER_DIV_IEEE;
      } else if (binary.op === BinaryOp.REM) {
        selector = BinarySelector.NUMBER_REM;
      } else {
        throw new Error('arithmetic operator outside the number rows (producer defect)');
      }
    } else {
      throw new Error('arithmetic binary over non-number checked operand');
    }
    const left = this.lowerOperand(binary.left, null);
    const right = this.lowerOperand(binary.right, null);
    return this.emitOperandOp(SemanticOpKind.BINARY,
      new BinaryPayload(selector, null, null),
      [left, right],
      [this.valueDescriptorOf(leftType), this.valueDescriptorOf(this.checkedType(binary.right))],
      binary.span, this.valueDescriptorOf(this.checkedType(binary)),
      ModuleLowerer.binaryPolicy(selector), slot);
  }

  private lowerStringConcat(binary: BinaryExpr, slot: ValueId | null): ValueId {
    const left = this.lowerOperand(binary.left, null);
    const right = this.lowerOperand(binary.right, null);
    return this.emitOperandOp(SemanticOpKind.STRING_CONCAT,
      new StringConcatPayload([left, right]), [], [],
      binary.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeString.INSTANCE),
      FailurePolicyId.NO_DEAL_FAILURE, slot);
  }

  // Follow just the postfix spine. Keys/arguments and completed (grouped)
  // subchains have their own evaluation, not guards of this chain.
  private static collectOptionalGuards(expression: ExpressionNode, guards: OptionalGuardExpr[]): void {
    if (expression instanceof OptionalGuardExpr) {
      ModuleLowerer.collectOptionalGuards(expression.value, guards);
      guards.push(expression);
    } else if (expression instanceof MemberAccessExpr) {
      ModuleLowerer.collectOptionalGuards(expression.obj, guards);
    } else if (expression instanceof IndexExpr) {
      ModuleLowerer.collectOptionalGuards(expression.array, guards);
    } else if (expression instanceof CallExpr) {
      ModuleLowerer.collectOptionalGuards(expression.callee, guards);
    }
  }

  private lowerOptionalChain(chain: OptionalChainExpr, slot: ValueId | null, deletion: boolean): ValueId {
    const guards: OptionalGuardExpr[] = [];
    ModuleLowerer.collectOptionalGuards(chain.expression, guards);
    return this.lowerOptionalStep(chain, guards, 0, slot, deletion);
  }

  private lowerOptionalStep(chain: OptionalChainExpr, guards: OptionalGuardExpr[], at: number,
                            slot: ValueId | null, deletion: boolean): ValueId {
    const voidResult = this.checkedType(chain) instanceof TypeVoid;
    if (at === guards.length) {
      if (deletion) {
        this.lowerDelete(new DeleteStatement(chain.span, chain.expression));
      } else {
        const neverResult = this.checkedType(chain.expression) instanceof TypeNever;
        const value = this.lowerExpressionCore(chain.expression, voidResult || neverResult ? null : slot);
        if (neverResult) {
          this.emitNullOp(SemanticOpKind.UNREACHABLE, new UnreachablePayload(value), chain.span,
            FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.SYNTHETIC, this.currentParent());
          this.terminateBlock();
        } else if (!voidResult) {
          return value;
        } else {
          this.emitNullOp(SemanticOpKind.DISCARD, new DiscardPayload(value), chain.span,
            FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.SYNTHETIC, this.currentParent());
        }
      }
      return this.emitValueOpSlot(SemanticOpKind.CONST, new ConstPayload(ScalarUndefined.INSTANCE),
        chain.span, DescUndefined.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, slot);
    }

    const guard = guards[at];
    const saved = this.lowerOperand(guard.value, null);
    const source = this.valueDescriptorOf(this.checkedType(guard.value));
    const condition = this.emitOperandOp(SemanticOpKind.UNARY,
      new UnaryPayload(UnarySelector.IS_NULLISH), [saved], [source], guard.span,
      DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, null);
    const selected = this.allocateBlock();
    const alternate = this.allocateBlock();
    const owner = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const mark = this.emitTarget().length;
    let absent: ValueId;
    let present: ValueId;
    this.pushBlockParent(owner);
    try {
      this.pushBlock(selected);
      try {
        absent = this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(ScalarUndefined.INSTANCE),
          chain.span, DescUndefined.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
      } finally {
        this.popBlock();
      }
      this.pushBlock(alternate);
      try {
        const projected = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
        const projection = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
        const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(guard.span), SourceOriginKind.USER,
          this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0), owner);
        const base = this.valueDescriptorOf(this.checkedType(guard));
        this.emit(this.buildOpWith(projection, SemanticOpKind.UNARY,
          new UnaryPayload(UnarySelector.NON_NULLISH), projected, base, [saved], [source],
          FailurePolicyId.NO_DEAL_FAILURE, origin));
        this.registerDynamicMaterialization(projected, projection, base);
        this.optionalValues.set(guard, this.emitBuiltinBindingValue(projected, guard.span));
        try {
          present = this.lowerOptionalStep(chain, guards, at + 1, null, deletion);
        } finally {
          this.optionalValues.delete(guard);
        }
      } finally {
        this.popBlock();
      }
    } finally {
      this.popBlockParent();
    }
    const target = deletion || voidResult ? DescUndefined.INSTANCE : this.valueDescriptorOf(this.checkedType(chain));
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(chain.span), SourceOriginKind.USER,
      this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0), this.currentParent());
    this.emitAt(mark, this.buildOpWith(owner, SemanticOpKind.BRANCH,
      new BranchPayload(ControlSelector.CONDITIONAL, condition, selected, alternate, absent, present),
      result, target, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    this.registerDynamicMaterialization(result, owner, target);
    return result;
  }

  private lowerCoalesce(binary: BinaryExpr, slot: ValueId | null): ValueId {
    const saved = this.lowerOperand(binary.left, null);
    const source = this.valueDescriptorOf(this.checkedType(binary.left));
    const sourceType = this.checkedType(binary.left);
    const baseType = sourceType instanceof TypeNullable ? sourceType.inner : sourceType;
    if (baseType instanceof TypeNull || baseType instanceof TypeUndefined) {
      return this.lowerOperand(binary.right, slot);
    }
    const condition = this.emitOperandOp(SemanticOpKind.UNARY,
      new UnaryPayload(UnarySelector.IS_NULLISH), [saved], [source],
      binary.left.span, DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, null);
    const selected = this.allocateBlock();
    const alternate = this.allocateBlock();
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const owner = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const target = this.valueDescriptorOf(this.checkedType(binary));
    const mark = this.emitTarget().length;
    let right: ValueId;
    let left: ValueId;
    this.pushBlockParent(owner);
    this.pushBlock(selected);
    try {
      right = this.lowerConditionalArm(binary.right, this.checkedType(binary), owner);
    } finally {
      this.popBlock();
    }
    this.pushBlock(alternate);
    try {
      const base = this.valueDescriptorOf(baseType);
      left = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
      const projection = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      const projectionOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(binary.left.span),
        SourceOriginKind.USER, this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0), owner);
      this.emit(this.buildOpWith(projection, SemanticOpKind.UNARY,
        new UnaryPayload(UnarySelector.NON_NULLISH), left, base, [saved], [source],
        FailurePolicyId.NO_DEAL_FAILURE, projectionOrigin));
      this.registerDynamicMaterialization(left, this.producerOpId(left), base);
      if (baseType instanceof TypeFunc && this.checkedType(binary) instanceof TypeFunc
          && !Types.equals(baseType, this.checkedType(binary))
          && Types.isAssignableFunc(baseType, this.checkedType(binary) as TypeFunc)) {
        left = this.emitFunctionAdapt(new AdaptValueRef(left), base as DescFunc, target as DescFunc,
          binary.left.span);
        this.emitNullOp(SemanticOpKind.BOUNDARY,
          new BoundaryPayload(BoundaryKind.CONDITIONAL_BRANCH, target, left,
            new RuntimeValidation('runtime-validation')),
          binary.left.span, FailurePolicyId.FUNCTION_SIGNATURE, SourceOriginKind.SYNTHETIC, owner);
      }
    } finally {
      this.popBlock();
      this.popBlockParent();
    }
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(binary.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emitAt(mark, this.buildOpWith(owner, SemanticOpKind.BRANCH,
      new BranchPayload(ControlSelector.CONDITIONAL, condition, selected, alternate, right, left),
      result, target, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    this.registerDynamicMaterialization(result, owner, target);
    return result;
  }

  private lowerConditional(conditional: ConditionalExpr, slot: ValueId | null): ValueId {
    const condition = this.lowerOperand(conditional.condition, null);
    const selectedBlock = this.allocateBlock();
    const alternateBlock = this.allocateBlock();
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const mark = this.emitTarget().length;
    let left: ValueId;
    let right: ValueId;
    this.pushBlockParent(opId);
    this.pushBlock(selectedBlock);
    try {
      left = this.lowerConditionalArm(conditional.consequent, this.checkedType(conditional), opId);
    } finally {
      this.popBlock();
    }
    this.pushBlock(alternateBlock);
    try {
      right = this.lowerConditionalArm(conditional.alternate, this.checkedType(conditional), opId);
    } finally {
      this.popBlock();
      this.popBlockParent();
    }
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(conditional.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    const target = this.valueDescriptorOf(this.checkedType(conditional));
    this.emitAt(mark, this.buildOpWith(opId, SemanticOpKind.BRANCH,
      new BranchPayload(ControlSelector.CONDITIONAL, condition, selectedBlock,
        alternateBlock, left, right),
      result, target, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    this.registerDynamicMaterialization(result, opId, target);
    return result;
  }

  private lowerConditionalArm(arm: ExpressionNode, resultType: DealType,
                              owner: OpId): ValueId {
    const target = this.valueDescriptorOf(resultType);
    if (!(target instanceof DescFunc)) {
      return this.lowerOperand(arm, null);
    }
    const value = this.lowerOperand(arm, null);
    this.emitNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.CONDITIONAL_BRANCH, target, value,
        new RuntimeValidation('runtime-validation')),
      arm.span, FailurePolicyId.FUNCTION_SIGNATURE,
      SourceOriginKind.SYNTHETIC, owner);
    return value;
  }

  private lowerLogicalBranch(binary: BinaryExpr, slot: ValueId | null): ValueId {
    if (!(this.checkedType(binary.left) instanceof TypeBoolean)
        || !(this.checkedType(binary.right) instanceof TypeBoolean)) {
      throw new Error('logical operator over a non-boolean checked operand (producer defect)');
    }
    const selector = binary.op === BinaryOp.AND
      ? ControlSelector.LOGICAL_AND : ControlSelector.LOGICAL_OR;
    const left = this.lowerOperand(binary.left, null);
    const selectedBlock = this.allocateBlock();
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const mark = this.emitTarget().length;
    this.pushBlockParent(opId);
    this.pushBlock(selectedBlock);
    let right: ValueId;
    try {
      right = this.lowerOperand(binary.right, slot);
    } finally {
      this.popBlock();
      this.popBlockParent();
    }
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(binary.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emitAt(mark, this.buildOpWith(opId, SemanticOpKind.BRANCH,
      new BranchPayload(selector, left, selectedBlock, null),
      right, ContainerPayloadDescriptors.resultDescriptorOf(TypeBoolean.INSTANCE), [], [],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    return right;
  }

  private lowerTemplate(template: TemplateLiteralExpr, slot: ValueId | null): ValueId {
    const fragments: ValueId[] = [];
    const parts = template.parts;
    for (let i = 0; i < parts.length; i++) {
      const part = parts[i];
      if (i % 2 === 0) {
        if (!(part instanceof LiteralExpr) || !((part as LiteralExpr).value instanceof StringLiteral)) {
          throw new Error('template literal part is not a literal string fragment');
        }
        fragments.push(this.lowerConst(part as LiteralExpr, null));
      } else {
        let value = this.lowerOperand(part, null);
        if (this.checkedType(part) instanceof TypeNumber) {
          value = this.emitOperandOp(SemanticOpKind.UNARY,
            new UnaryPayload(UnarySelector.NUMBER_TO_STRING),
            [value], [this.valueDescriptorOf(TypeNumber.INSTANCE)], part.span,
            this.valueDescriptorOf(TypeString.INSTANCE), FailurePolicyId.NO_DEAL_FAILURE, null);
        }
        fragments.push(value);
      }
    }
    return this.emitOperandOp(SemanticOpKind.STRING_CONCAT,
      new StringConcatPayload(fragments), [], [],
      template.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeString.INSTANCE),
      FailurePolicyId.NO_DEAL_FAILURE, slot);
  }

  private lowerComparisonBinary(binary: BinaryExpr, slot: ValueId | null): ValueId {
    const left = this.lowerOperand(binary.left, null);
    const right = this.lowerOperand(binary.right, null);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(binary.span),
      SourceOriginKind.USER, anchor,
      this.chainParents.length > 0 ? this.chainParents[this.chainParents.length - 1] : null);
    let comparison = ComparisonSelectorLowering.produce(this.module, binary.op,
      this.checkedType(binary.left), this.checkedType(binary.right), left, right, origin,
      this.ids, this.nextOrdinal, 0);
    this.nextOrdinal++;
    if (slot !== null && (comparison.result === null
        || (comparison.result as ValueId).id !== slot.id)) {
      comparison = new SemanticOp(comparison.opId, comparison.kind, comparison.origin, slot,
        comparison.resultType, comparison.operands, comparison.operandTypes,
        comparison.payload, comparison.failurePolicy, comparison.contract);
    }
    this.emit(comparison);
    return comparison.result as ValueId;
  }

  private lowerExpressionCore(expr: ExpressionNode, slot: ValueId | null): ValueId {
    const saved = this.optionalValues.get(expr);
    if (saved !== undefined) {
      return this.emitBuiltinLoad(saved, this.valueDescriptorOf(this.checkedType(expr)), expr.span, slot);
    }
    if (expr instanceof OptionalChainExpr) return this.lowerOptionalChain(expr, slot, false);
    if (expr instanceof OptionalGuardExpr) throw new Error('Optional guard outside its chain');
    if (expr instanceof FunctionExpr && this.closureCore) {
      return this.lowerClosureExpr(expr as FunctionExpr, slot);
    }
    if (expr instanceof InstanceofExpr) {
      const test = expr as InstanceofExpr;
      const target = this.checks.instanceofTargets.get(test);
      if (target === undefined || target === null) {
        throw new Error('Missing instanceof class fact (producer defect)');
      }
      const value = this.lowerExpressionCore(test.value, null);
      return this.emitOperandOp(SemanticOpKind.UNARY,
        new UnaryPayload(UnarySelector.INSTANCEOF, this.valueDescriptorOf(target)),
        [value], [this.valueDescriptorOf(this.checkedType(test.value))],
        test.span, DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, slot);
    }
    if (expr instanceof HasExpr) {
      const has = expr as HasExpr;
      const receiver = this.lowerOperand(has.obj, null);
      const key = has.field === null ? this.lowerExpressionCore(has.key, null) : null;
      return this.emitValueOpSlot(SemanticOpKind.HAS_FIELD,
        new HasFieldPayload(receiver, has.field === null ? null : has.field, key),
        has.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeBoolean.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE, slot);
    }
    if (expr instanceof LiteralExpr) {
      return this.lowerConst(expr, slot);
    }
    if (expr instanceof IdentifierExpr) {
      return this.lowerBindingLoad(expr, slot);
    }
    if (expr instanceof UnaryExpr) {
      return this.lowerUnary(expr, slot);
    }
    if (expr instanceof BinaryExpr) {
      if (expr.op === BinaryOp.COALESCE) {
        return this.lowerCoalesce(expr, slot);
      }
      const type = this.checkedType(expr);
      if (expr.op === BinaryOp.ADD && type instanceof TypeString) {
        return this.lowerStringConcat(expr, slot);
      }
      if (expr.op === BinaryOp.AND || expr.op === BinaryOp.OR) {
        return this.lowerLogicalBranch(expr, slot);
      }
      if (expr.op === BinaryOp.EQ || expr.op === BinaryOp.NEQ
          || expr.op === BinaryOp.LT || expr.op === BinaryOp.LTE
          || expr.op === BinaryOp.GT || expr.op === BinaryOp.GTE) {
        return this.lowerComparisonBinary(expr, slot);
      }
      if (expr.op === BinaryOp.ADD || expr.op === BinaryOp.SUB
          || expr.op === BinaryOp.MUL || expr.op === BinaryOp.DIV
          || expr.op === BinaryOp.REM || expr.op === BinaryOp.POW) {
        return this.lowerArithmeticBinary(expr, slot);
      }
      throw new Error('binary selector outside the closed rows (producer defect)');
    }
    if (expr instanceof ConditionalExpr) {
      return this.lowerConditional(expr as ConditionalExpr, slot);
    }
    if (expr instanceof TemplateLiteralExpr) {
      return this.lowerTemplate(expr, slot);
    }
    if (expr instanceof ArrayLiteralExpr) {
      return this.lowerArrayNew(expr as ArrayLiteralExpr, slot);
    }
    if (expr instanceof ObjectLiteralExpr) {
      return this.lowerTableNew(expr as ObjectLiteralExpr, slot);
    }
    if (expr instanceof CallExpr) {
      return this.lowerCallSite(expr, slot);
    }
    if (expr instanceof IndexExpr) {
      const objectType = this.checkedType((expr as IndexExpr).array);
      if (objectType instanceof TypeTable) {
        return this.lowerTableIndexRead(expr as IndexExpr, slot);
      }
      return this.lowerIndexRead(expr as IndexExpr, slot);
    }
    if (expr instanceof MemberAccessExpr) {
      return this.lowerMemberAccess(expr as MemberAccessExpr, slot);
    }
    if (expr instanceof AssignmentExpr) {
      return this.lowerAssignment(expr as AssignmentExpr, slot);
    }
    if (expr instanceof AwaitExpression) {
      return this.lowerAwaitExpression(expr as AwaitExpression, slot);
    }
    if (expr instanceof AssertionExpr) {
      const value = this.lowerExpressionCore((expr as AssertionExpr).value, null);
      const descriptor = this.valueDescriptorOf(this.checkedType(expr));
      const result = this.emitOperandOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.ASSERTION, descriptor, value,
          new RuntimeValidation('runtime-validation')),
        [], [], (expr as AssertionExpr).span, descriptor,
        ModuleLowerer.descriptorKindPolicy(descriptor), slot);
      this.registerDynamicMaterialization(result, this.producerOpId(result), descriptor);
      return result;
    }
    throw new Error('expression construct outside the ported walker window: '
      + (expr.constructor !== undefined && expr.constructor.name !== undefined
        ? expr.constructor.name : '?') + ' expression');
  }

  private lowerClosureExpr(functionExpr: FunctionExpr, slot: ValueId | null): ValueId {
    const bodyBlock = this.allocateBlock();
    const functionId = this.ids.nextFunctionId(this.module, this.nextOrdinal++, 0);
    const checkedFunctionType = this.checkedType(functionExpr);
    if (!(checkedFunctionType instanceof TypeFunc)) {
      throw new Error('function expression of non-function checked type '
        + checkedFunctionType.toString() + ' (a checked FunctionExpr must be function-typed)');
    }
    const signature = ContainerPayloadDescriptors.resultDescriptorOf(checkedFunctionType) as DescFunc;
    const bodyOps: SemanticOp[] = [];
    const captured: CapturedCell[] = [];
    this.emitTargets.push(bodyOps);
    this.captureBorders.push(this.bindingScopes.length);
    this.captureCollectors.push(captured);
    try {
      this.checkerScopeNodes.push(functionExpr.body);
      this.pushBindingFrame();
      this.pushAssignedNameScope(functionExpr.body.statements);
      this.blockStack.push(bodyBlock);
      let reservedClosureContext: FunctionContext | null = null;
      reservedClosureContext = new FunctionContext(functionId, bodyBlock,
        signature, this.ids.nextOpId(this.module, this.nextOrdinal++, 0),
        this.ids.nextOpId(this.module, this.nextOrdinal++, 0),
        ModuleLowerer.parameterTypeSpans(functionExpr.params));
      this.contextsByFunctionId.set(functionId, reservedClosureContext);
      this.functionStack.push(reservedClosureContext);
      this.lowerParameterBindings(bodyBlock, functionExpr.params);
      let closureBodyComplete = false;
      try {
        this.lowerFullStatements(functionExpr.body.statements, false);
        closureBodyComplete = true;
      } finally {
        if (reservedClosureContext !== null) {
          if (closureBodyComplete
              && this.exitStateOf(bodyBlock) === BlockExitState.OPEN) {
            if (!(signature.returnType instanceof DescVoid)) {
              throw new Error('closure body is not terminated and its return type is not void '
                + '(implicit completion is resultless only)');
            }
            this.lowerImplicitReturn(reservedClosureContext, functionExpr.body.span);
          }
          this.functionStack.pop();
        }
        this.blockStack.pop();
        this.popBindingFrame();
        this.popAssignedNameScope();
        this.checkerScopeNodes.pop();
      }
    } finally {
      this.captureCollectors.pop();
      this.captureBorders.pop();
      this.emitTargets.pop();
    }
    const captureIds = ModuleLowerer.captureGenerations(captured);
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    this.emitClosureNew(functionId, result, signature, captureIds, bodyBlock,
      functionExpr.span, captured, null);
    for (let i = 0; i < bodyOps.length; i++) {
      this.emitTarget().push(bodyOps[i]);
    }
    return result;
  }

  private emitNullOp(kind: SemanticOpKind, payload: KindPayload, span: Span,
                     policy: FailurePolicyId, originKind: SourceOriginKind,
                     parent: OpId | null): OpId {
    const op = this.buildNullOp(kind, payload, span, policy, originKind, parent);
    this.emit(op);
    return op.opId;
  }

  private buildNullOp(kind: SemanticOpKind, payload: KindPayload, span: Span,
                      policy: FailurePolicyId, originKind: SourceOriginKind,
                      parent: OpId | null): SemanticOp {
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span), originKind,
      anchor, parent);
    return this.buildOpWith(opId, kind, payload, null, null, [], [], policy, origin);
  }

  private static descriptorKindPolicy(descriptor: RuntimeDescriptor): FailurePolicyId {
    return descriptor instanceof DescFunc
      ? FailurePolicyId.FUNCTION_SIGNATURE : FailurePolicyId.TYPE_DESCRIPTOR;
  }

  private emitNarrowedConditionCheck(expr: ExpressionNode, value: ValueId): ValueId {
    if (!this.checks.narrowedReads.has(expr)
        || expr instanceof MemberAccessExpr || expr instanceof IndexExpr) {
      return value;
    }
    const descriptor = ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(expr));
    this.emit(this.buildNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.NARROWED_READ, descriptor, value,
        new RuntimeValidation('runtime-validation')),
      expr.span, ModuleLowerer.descriptorKindPolicy(descriptor),
      SourceOriginKind.USER, this.currentParent()));
    return value;
  }

  private walkScopedBody(body: Block): void {
    this.checkerScopeNodes.push(body);
    this.pushBindingFrame();
    try {
      this.lowerFullStatements(body.statements, false);
    } finally {
      this.popBindingFrame();
      this.checkerScopeNodes.pop();
    }
  }

  private static isLiteralTrue(expression: ExpressionNode): boolean {
    return expression instanceof LiteralExpr
      && (expression as LiteralExpr).value instanceof BooleanLiteral
      && ((expression as LiteralExpr).value as BooleanLiteral).value;
  }

  private lowerIfStatement(statement: IfStatement): void {
    const condition = this.emitNarrowedConditionCheck(statement.condition,
      this.lowerExpressionCore(statement.condition, null));
    const selectedBlock = this.allocateBlock();
    const hasElse = statement.elseBranch !== null;
    const alternateBlock = hasElse ? this.allocateBlock() : null;
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(statement.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, SemanticOpKind.BRANCH,
      new BranchPayload(ControlSelector.IF, condition, selectedBlock, alternateBlock),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    this.pushBlockParent(opId);
    this.pushBlock(selectedBlock);
    try {
      this.walkScopedBody(statement.thenBlock);
    } finally {
      this.popBlock();
    }
    if (hasElse && alternateBlock !== null) {
      this.pushBlock(alternateBlock);
      try {
        if (statement.elseBranch instanceof ElseIfBranch) {
          this.lowerIfStatement((statement.elseBranch as ElseIfBranch).value);
        } else {
          this.walkScopedBody((statement.elseBranch as ElseBlockBranch).value);
        }
      } finally {
        this.popBlock();
      }
      this.markCompositeExit(this.blockStack[this.blockStack.length - 1],
        selectedBlock, alternateBlock);
    } else {
      this.markStatementExit(this.blockStack[this.blockStack.length - 1], true,
        this.exitOf(selectedBlock).transfers);
    }
    this.popBlockParent();
  }

  private lowerForStatement(statement: ForStatement): void {
    this.checkerScopeNodes.push(statement);
    this.pushBindingFrame();
    try {
      if (statement.initializer !== null) { this.lowerFullStatements([statement.initializer], false); }
      const copies: BindingGeneration[] = [];
      if (statement.initializer instanceof VariableDeclaration && !statement.initializer.isConst) {
        const entry = this.frameEntryOf(statement.initializer.name);
        if (entry === null) { throw new Error('for initializer binding missing (producer defect)'); }
        copies.push(new BindingGeneration(entry.cell.id, entry.incarnation.generation));
      }
      const conditionBlock = this.allocateBlock();
      const bodyBlock = this.allocateBlock();
      const updateBlock = this.allocateBlock();
      const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      const mark = this.emitTarget().length;
      this.pushBlockParent(opId);
      this.pushBlock(conditionBlock);
      let condition: ValueId;
      try {
        condition = statement.condition === null
          ? this.emitOperandOp(SemanticOpKind.CONST, new ConstPayload(new ScalarBoolean(true)), [], [],
            statement.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeBoolean.INSTANCE),
            FailurePolicyId.NO_DEAL_FAILURE, null)
          : this.emitNarrowedConditionCheck(statement.condition, this.lowerExpressionCore(statement.condition, null));
      } finally { this.popBlock(); }
      this.pushLoopTarget(opId);
      this.pushBlock(bodyBlock);
      try { this.walkScopedBody(statement.body); } finally { this.popBlock(); }
      this.pushBlock(updateBlock);
      try {
        if (statement.update !== null) {
          this.lowerDiscard(new ExpressionStatement(statement.update.span, statement.update));
        }
      } finally { this.popBlock(); this.popLoopTarget(); this.popBlockParent(); }
      if ((statement.condition === null || ModuleLowerer.isLiteralTrue(statement.condition))
          && this.exitStateOf(bodyBlock) === BlockExitState.RETURN_OR_THROW) {
        this.markExit(this.currentBlock(), BlockExitState.RETURN_OR_THROW);
      }
      this.emitAt(mark, this.buildOpWith(opId, SemanticOpKind.LOOP,
        new LoopPayload(ControlSelector.FOR, conditionBlock, condition, bodyBlock, updateBlock, copies),
        null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE,
        new SourceOrigin(this.sourceId, this.toSourceSpan(statement.span), SourceOriginKind.USER,
          this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0), this.currentParent())));
    } finally { this.popBindingFrame(); this.checkerScopeNodes.pop(); }
  }

  private lowerWhileStatement(statement: WhileStatement): void {
    const initBlock = this.allocateBlock();
    const bodyBlock = this.allocateBlock();
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const mark = this.emitTarget().length;
    this.pushBlockParent(opId);
    this.pushBlock(initBlock);
    let condition: ValueId;
    try {
      condition = this.emitNarrowedConditionCheck(statement.condition,
        this.lowerExpressionCore(statement.condition, null));
    } finally {
      this.popBlock();
    }
    this.pushBlock(bodyBlock);
    this.pushLoopTarget(opId);
    try {
      this.walkScopedBody(statement.body);
    } finally {
      this.popLoopTarget();
      this.popBlock();
    }
    if (ModuleLowerer.isLiteralTrue(statement.condition)
        && this.exitStateOf(bodyBlock) === BlockExitState.RETURN_OR_THROW) {
      this.markExit(this.blockStack[this.blockStack.length - 1],
        BlockExitState.RETURN_OR_THROW);
    }
    this.popBlockParent();
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(statement.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emitAt(mark, this.buildOpWith(opId, SemanticOpKind.LOOP,
      new LoopPayload(ControlSelector.WHILE, initBlock, condition, bodyBlock, null),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
  }

  private lowerTryCatch(statement: TryStatement): void {
    const tryBlock = this.allocateBlock();
    const catchBlock = this.allocateBlock();
    const catchBinding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const mark = this.emitTarget().length;
    this.pushBlockParent(opId);
    this.pushBlock(tryBlock);
    try {
      this.walkScopedBody(statement.tryBlock);
    } finally {
      this.popBlock();
    }
    this.catchFrames.splice(0, 0, new CatchFrame(statement.catchVar, catchBinding,
      this.bindingScopes.length));
    const catchIncarnation = new BindingCoreIncarnation(0, catchBlock, BindingCellKind.DIRECT,
      true, BindingProducer.FOR_EACH, false);
    if (this.bindingCore) {
      this.pushBindingFrame();
      this.registerBinding(statement.catchVar, catchBinding, catchIncarnation);
    }
    this.pushBlock(catchBlock);
    try {
      this.emitNullOp(SemanticOpKind.BINDING_ALLOC,
        new BindingAllocPayload(catchBinding, catchBlock, true,
          this.cellKinds.cellKindOf(catchIncarnation), 0),
        statement.span, FailurePolicyId.NO_DEAL_FAILURE,
        SourceOriginKind.SYNTHETIC, this.currentParent());
      this.walkScopedBody(statement.catchBlock);
    } finally {
      this.popBlock();
      if (this.bindingCore) {
        this.popBindingFrame();
      }
      this.catchFrames.splice(0, 1);
    }
    this.markCompositeExit(this.blockStack[this.blockStack.length - 1], tryBlock, catchBlock);
    this.popBlockParent();
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(statement.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emitAt(mark, this.buildOpWith(opId, SemanticOpKind.TRY_CATCH,
      new TryCatchPayload(tryBlock, catchBinding, catchBlock),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
  }

  private lowerThrow(statement: ThrowStatement): void {
    const errorValue = this.lowerOperand(statement.expr, null);
    this.emitNullOp(SemanticOpKind.THROW,
      new ThrowPayload(errorValue), statement.span,
      FailurePolicyId.THROW_TRANSFER, SourceOriginKind.USER, this.currentParent());
    this.terminateBlock();
  }

  private lowerBreak(statement: BreakStatement): void {
    const target = this.loopTargets[this.loopTargets.length - 1];
    if (target === undefined) {
      throw new Error('break without an enclosing loop target (producer defect)');
    }
    this.emitNullOp(SemanticOpKind.BREAK,
      new BreakPayload(target), statement.span,
      FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.USER, this.currentParent());
    this.transferBlock();
  }

  private lowerContinue(statement: ContinueStatement): void {
    const target = this.loopTargets[this.loopTargets.length - 1];
    if (target === undefined) {
      throw new Error('continue without an enclosing loop target (producer defect)');
    }
    this.emitNullOp(SemanticOpKind.CONTINUE,
      new ContinuePayload(target), statement.span,
      FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.USER, this.currentParent());
    this.transferBlock();
  }

  private lowerDiscard(statement: ExpressionStatement): void {
    if (this.checkedType(statement.expr) instanceof TypeNever) {
      this.lowerReturn(new ReturnStatement(statement.span, statement.expr));
      return;
    }
    const value = this.lowerExpressionCore(statement.expr, null);
    this.emitNullOp(SemanticOpKind.DISCARD,
      new DiscardPayload(value), statement.span,
      FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.SYNTHETIC,
      this.currentParent());
  }

  private markCompositeExit(block: BlockId, first: BlockId, second: BlockId): void {
    const left = this.exitOf(first);
    const right = this.exitOf(second);
    this.markStatementExit(block,
      left.canCompleteNormally || right.canCompleteNormally,
      left.transfers || right.transfers);
  }

  private currentCheckerScope(): SymbolTable {
    if (this.checkerScopeNodes.length === 0) {
      return this.checks.symbolTable;
    }
    const table = this.checks.scopeMap.get(
      this.checkerScopeNodes[this.checkerScopeNodes.length - 1]);
    return table === undefined ? this.checks.symbolTable : table;
  }

  private currentBlock(): BlockId {
    return this.blockStack[this.blockStack.length - 1];
  }

  private declaredTypeOf(decl: VariableDeclaration): DealType {
    const scope = this.currentCheckerScope();
    if (scope !== null) {
      const symbol = scope.resolveLocal(decl.name);
      if (symbol instanceof VariableSymbol && symbol.type !== null) {
        return symbol.type;
      }
    }
    if (decl.initializer !== null) { return this.checkedType(decl.initializer); }
    throw new Error('Uninitialized declaration has no declared checker type');
  }

  private emitUserNullOp(kind: SemanticOpKind, payload: KindPayload, span: Span,
                         policy: FailurePolicyId): OpId {
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.USER, anchor,
      this.chainParents.length > 0 ? this.chainParents[this.chainParents.length - 1] : null);
    this.emit(this.buildOpWith(opId, kind, payload, null, null, [], [], policy, origin));
    return opId;
  }

  private descriptorOf(value: ValueId): RuntimeDescriptor {
    const target = this.emitTarget();
    for (let i = target.length - 1; i >= 0; i--) {
      const op = target[i];
      if (op.result !== null && (op.result as ValueId).id === value.id
          && op.resultType instanceof RuntimeDescriptor) {
        return op.resultType as RuntimeDescriptor;
      }
    }
    throw new Error('no produced op publishes value ' + value + ' (producer defect)');
  }

  private containerElementDescriptor(element: DealType): RuntimeDescriptor {
    return ContainerPayloadDescriptors.elementDescriptorOf(element);
  }

  private lowerBindingVarDecl(decl: VariableDeclaration): void {
    const binding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    const incarnation = new BindingCoreIncarnation(0, this.currentBlock(), BindingCellKind.DIRECT,
      true, BindingProducer.FOR_EACH, false);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(binding, this.currentBlock(), true,
        this.cellKinds.cellKindOf(incarnation), 0, decl.initializer === null),
      decl.span, FailurePolicyId.NO_DEAL_FAILURE);
    if (decl.initializer instanceof FunctionExpr) {
      this.registerBinding(decl.name, binding, incarnation);
    }
    if (decl.initializer === null) {
      this.registerBinding(decl.name, binding, incarnation);
      return;
    }
    this.lowerDeclaredInitializer(decl, binding, incarnation);
  }

  private lowerDeclaredInitializer(decl: VariableDeclaration, binding: BindingId,
                                   incarnation: BindingCoreIncarnation): void {
    if (decl.initializer === null) { throw new Error('Initializer lowering requires an initializer'); }
    const targetType = this.declaredTypeOf(decl);
    const sourceType = this.checkedType(decl.initializer);
    if (this.closureCore && targetType instanceof TypeFunc && sourceType instanceof TypeFunc
        && !Types.equals(targetType, sourceType)
        && Types.isAssignableFunc(sourceType, targetType)) {
      const sourceValue = this.lowerExpressionCore(decl.initializer, null);
      this.registerBinding(decl.name, binding, incarnation);
      const sourceSignature = ContainerPayloadDescriptors.resultDescriptorOf(sourceType) as DescFunc;
      const targetSignature = ContainerPayloadDescriptors.resultDescriptorOf(targetType) as DescFunc;
      const adapterIdentity = this.emitFunctionAdapt(new AdaptValueRef(sourceValue),
        sourceSignature, targetSignature, decl.span);
      if (decl.typeAnnotation !== null) {
        this.emitNullOp(SemanticOpKind.BOUNDARY,
          new BoundaryPayload(BoundaryKind.VARIABLE_DECLARATION, targetSignature, adapterIdentity,
            new RuntimeValidation('runtime-validation')),
          decl.typeAnnotation.span, FailurePolicyId.FUNCTION_SIGNATURE,
          SourceOriginKind.SYNTHETIC, null);
      }
      this.functionIdentity.set(incarnation, adapterIdentity);
      this.emitUserNullOp(SemanticOpKind.BINDING_INIT,
        new BindingInitPayload(binding, 0, adapterIdentity), decl.span,
        FailurePolicyId.NO_DEAL_FAILURE);
      return;
    }
    const value = this.lowerExpressionCore(decl.initializer, null);
    this.registerBinding(decl.name, binding, incarnation);
    if (decl.typeAnnotation !== null) {
      const descriptor = this.variableBoundaryDescriptor(decl);
      const boundaryPolicy = descriptor instanceof DescFunc
        ? FailurePolicyId.FUNCTION_SIGNATURE : FailurePolicyId.TYPE_DESCRIPTOR;
      this.emitNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.VARIABLE_DECLARATION, descriptor, value,
          new RuntimeValidation('runtime-validation')),
        decl.typeAnnotation.span, boundaryPolicy, SourceOriginKind.SYNTHETIC, null);
    }
    if (this.closureCore && this.descriptorOf(value) instanceof DescFunc) {
      this.functionIdentity.set(incarnation, value);
    }
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT,
      new BindingInitPayload(binding, 0, value),
      decl.span, FailurePolicyId.NO_DEAL_FAILURE);
  }

  private static extendsFunctionArity(source: DescFunc, target: DescFunc): boolean {
    if (source.isAsync !== target.isAsync || source.paramTypes.length >= target.paramTypes.length
        || source.returnType.canonicalSpecText() !== target.returnType.canonicalSpecText()) {
      return false;
    }
    for (let i = 0; i < source.paramTypes.length; i++) {
      if (source.paramTypes[i].canonicalSpecText() !== target.paramTypes[i].canonicalSpecText()) {
        return false;
      }
    }
    return true;
  }

  private emitFunctionAdapt(source: AdaptValueRef, sourceSignature: DescFunc,
                            targetSignature: DescFunc, span: Span): ValueId {
    const result = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.USER, anchor, this.currentParent());
    const payload = new FunctionAdaptPayload(sourceSignature, targetSignature,
      CaptureMode.VALUE, source);
    this.emit(this.buildOpWith(opId, SemanticOpKind.FUNCTION_ADAPT, payload,
      result, targetSignature, [source.value], [sourceSignature],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    this.registry.registerAdapter(new FunctionAllocationIdentity(result.id), opId,
      CaptureMode.VALUE, source, sourceSignature, targetSignature);
    return result;
  }

  private variableBoundaryDescriptor(decl: VariableDeclaration): RuntimeDescriptor {
    return ContainerPayloadDescriptors.resultDescriptorOf(this.declaredTypeOf(decl));
  }

  private lowerArrayNew(literal: ArrayLiteralExpr, slot: ValueId | null): ValueId {
    const type = this.checkedType(literal);
    if (!(type instanceof TypeArray)) {
      throw new Error('array literal of non-array checked type (producer defect)');
    }
    const elementDescriptor = this.containerElementDescriptor((type as TypeArray).element);
    const values: ValueId[] = [];
    for (let i = 0; i < literal.elements.length; i++) {
      values.push(this.lowerExpressionCore(literal.elements[i], null));
    }
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const boundaryIds: OpId[] = [];
    const children: SemanticOp[] = [];
    for (let i = 0; i < literal.elements.length; i++) {
      const child = this.buildNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.ARRAY_LITERAL_ELEMENT, elementDescriptor, values[i],
          new RuntimeValidation('runtime-validation')),
        literal.elements[i].span, FailurePolicyId.ARRAY_ELEMENT_DESCRIPTOR,
        SourceOriginKind.SYNTHETIC, opId);
      boundaryIds.push(child.opId);
      children.push(child);
    }
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(literal.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, SemanticOpKind.ARRAY_NEW,
      new ArrayNewPayload(elementDescriptor, values, boundaryIds),
      result, ContainerPayloadDescriptors.resultDescriptorOf(type as TypeArray),
      [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    for (let i = 0; i < children.length; i++) {
      this.emit(children[i]);
    }
    return result;
  }

  private lowerTableNew(literal: ObjectLiteralExpr, slot: ValueId | null): ValueId {
    const type = this.checkedType(literal);
    if (type instanceof TypeClass) {
      return this.lowerClassLiteral(literal, slot, type as TypeClass);
    }
    if (!(type instanceof TypeTable)) {
      throw new Error('object literal of non-table checked type (producer defect)');
    }
    for (let i = 0; i < literal.properties.length; i++) {
      if (literal.properties[i].key !== null) {
        return this.lowerComputedRecord(literal, slot);
      }
    }
    const entries: TableEntry[] = [];
    for (let i = 0; i < literal.properties.length; i++) {
      const property = literal.properties[i];
      const value = this.lowerExpressionCore(property.value, null);
      entries.push(new TableEntry(property.name as string, value));
    }
    return this.emitOperandOp(SemanticOpKind.TABLE_NEW,
      new TableNewPayload(entries), [], [],
      literal.span, ContainerPayloadDescriptors.resultDescriptorOf(type),
      FailurePolicyId.NO_DEAL_FAILURE, slot);
  }

  private lowerComputedRecord(literal: ObjectLiteralExpr, slot: ValueId | null): ValueId {
    const span = literal.span;
    const table = this.valueDescriptorOf(this.checkedType(literal));
    const storage = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(storage, this.currentBlock(), true, BindingCellKind.DIRECT, 0),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    const empty = this.emitValueOp(SemanticOpKind.TABLE_NEW, new TableNewPayload([]),
      span, table, FailurePolicyId.NO_DEAL_FAILURE);
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT,
      new BindingInitPayload(storage, 0, empty),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    for (let i = 0; i < literal.properties.length; i++) {
      const property = literal.properties[i];
      const entrySpan = property.span;
      const key = property.key === null ? this.emitRecordKey(property.name as string, entrySpan)
        : this.lowerOperand(property.key as ExpressionNode, null);
      const value = this.lowerExpressionCore(property.value, null);
      const receiver = this.emitBuiltinLoad(storage, table, entrySpan, null);
      const duplicate = this.emitValueOp(SemanticOpKind.HAS_FIELD,
        new HasFieldPayload(receiver, null, key), entrySpan,
        DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
      const rejected = this.allocateBlock();
      const branch = this.emitUserNullOp(SemanticOpKind.BRANCH,
        new BranchPayload(ControlSelector.IF, duplicate, rejected, null),
        entrySpan, FailurePolicyId.NO_DEAL_FAILURE);
      this.pushBlockParent(branch);
      this.pushBlock(rejected);
      try {
        const error = this.emitDuplicateRecordError(entrySpan);
        this.emitNullOp(SemanticOpKind.THROW, new ThrowPayload(error), entrySpan,
          FailurePolicyId.THROW_TRANSFER, SourceOriginKind.SYNTHETIC, this.currentParent());
        this.terminateBlock();
      } finally {
        this.popBlock();
        this.popBlockParent();
      }
      const chain = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      this.chainParents.push(chain);
      let stored: ValueId;
      let children: OpId[];
      try {
        const destination = this.emitBuiltinLoad(storage, table, entrySpan, null);
        const savedKey = this.saveRecordOperand(key, DescString.INSTANCE, entrySpan);
        stored = this.saveRecordOperand(value,
          this.valueDescriptorOf(this.checkedType(property.value)), entrySpan);
        const normalized = this.emitChainChildOp(SemanticOpKind.INDEX_NORMALIZE,
          new IndexNormalizePayload(IndexMode.TABLE_WRITE, savedKey, savedKey), entrySpan,
          DescString.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
        const commit = this.emitNullOp(SemanticOpKind.INDEX_WRITE,
          new IndexWritePayload(destination, normalized, stored), entrySpan,
          FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.SYNTHETIC, chain);
        children = [this.producerOpId(destination), this.producerOpId(savedKey),
          this.producerOpId(stored), this.producerOpId(normalized), commit];
      } finally {
        this.chainParents.pop();
      }
      const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
      const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(entrySpan),
        SourceOriginKind.SYNTHETIC, anchor, this.currentParent());
      this.emit(this.buildOpWith(chain, SemanticOpKind.ASSIGN,
        new AssignPayload(AssignTargetKind.TABLE_SLOT, children), stored,
        this.valueDescriptorOf(this.checkedType(property.value)),
        [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    }
    return this.emitBuiltinLoad(storage, table, span, slot);
  }

  private emitBuiltinLoad(binding: BindingId, descriptor: RuntimeDescriptor, span: Span,
                          slot: ValueId | null): ValueId {
    const value = this.emitValueOpSlot(SemanticOpKind.BINDING_LOAD,
      new BindingLoadPayload(binding, 0), span, descriptor,
      FailurePolicyId.NO_DEAL_FAILURE, slot);
    this.registerDynamicMaterialization(value, this.producerOpId(value), descriptor);
    return value;
  }

  private emitBuiltinBinding(value: ValueId, descriptor: RuntimeDescriptor,
                             span: Span): BindingId {
    const binding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(binding, this.currentBlock(), true, BindingCellKind.DIRECT, 0),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    this.emitNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.VARIABLE_DECLARATION, descriptor, value,
        new RuntimeValidation('runtime-validation')), span,
      FailurePolicyId.TYPE_DESCRIPTOR, SourceOriginKind.SYNTHETIC, null);
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT,
      new BindingInitPayload(binding, 0, value), span, FailurePolicyId.NO_DEAL_FAILURE);
    return binding;
  }

  private emitBuiltinBindingValue(value: ValueId, span: Span): BindingId {
    const binding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(binding, this.currentBlock(), true, BindingCellKind.DIRECT, 0),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT,
      new BindingInitPayload(binding, 0, value), span, FailurePolicyId.NO_DEAL_FAILURE);
    return binding;
  }

  private saveRecordOperand(value: ValueId, descriptor: RuntimeDescriptor,
                            span: Span): ValueId {
    const saved = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(saved, this.currentBlock(), true, BindingCellKind.DIRECT, 0),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT,
      new BindingInitPayload(saved, 0, value),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    return this.emitBuiltinLoad(saved, descriptor, span, null);
  }

  private emitRecordKey(text: string, span: Span): ValueId {
    return this.emitValueOp(SemanticOpKind.CONST,
      new ConstPayload(new ScalarString(text)), span,
      DescString.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
  }

  private emitDuplicateRecordError(span: Span): ValueId {
    const name = this.emitRecordKey('Error', span);
    const message = this.emitRecordKey('Duplicate Record key', span);
    const owner = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const boundaries: FieldBoundary[] = [];
    const checks: SemanticOp[] = [];
    const layout = ClassLayout.BUILTIN_ERROR;
    for (let i = 0; i < layout.fields.length; i++) {
      const field = layout.fields[i];
      const check = this.buildFieldBoundary(BoundaryKind.CLASS_LITERAL_FIELD,
        field.descriptor, field.name === 'name' ? name : message, span, owner);
      checks.push(check);
      boundaries.push(new FieldBoundary(field.name, BoundaryKind.CLASS_LITERAL_FIELD,
        check.opId));
    }
    const result = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.SYNTHETIC,
      this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0), this.currentParent());
    this.emit(this.buildOp(owner, SemanticOpKind.CLASS_NEW,
      new ClassNewPayload(ClassId.ERROR, layout, [
        new ProvidedField('name', name), new ProvidedField('message', message)],
        ConstructionProvider.BUILTIN_ERROR, null, boundaries),
      result, new DescClass(ClassId.ERROR), FailurePolicyId.CLASS_CONSTRUCTION, origin));
    for (let i = 0; i < checks.length; i++) {
      this.emit(checks[i]);
    }
    return result;
  }

  private layoutOfClassText(classIdText: string): ClassLayout | null {
    let found: ClassLayout | null = null;
    this.classLayouts.forEach((layout: ClassLayout, classId: ClassId) => {
      if (found === null && classId.text() === classIdText) {
        found = layout;
      }
    });
    return found;
  }

  // The checked canonical identity selects the declaring layout: local, shared
  // provider, then declaration seeds. Never reconstruct a layout from a read type.
  private fieldLayoutOfClass(classId: ClassId): ClassLayout | null {
    const local = this.layoutOfClassText(classId.text());
    if (local !== null) {
      return local;
    }
    const shared = this.projectClassFacts.get(classId.text());
    if (shared !== undefined) {
      return shared.layout;
    }
    const declared = this.hostClassLayouts.get(classId.text());
    if (declared !== undefined) {
      return declared;
    }
    return classId.text() === ClassId.ERROR.text() ? ClassLayout.BUILTIN_ERROR : null;
  }

  private lowerClassLiteral(literal: ObjectLiteralExpr, slot: ValueId | null,
                            classType: TypeClass): ValueId {
    const classId = new ClassId(DescriptorService.semanticModulePath(classType.identity),
      classType.name);
    let layout = this.layoutOfClassText(classId.text());
    let constructionProvider = ConstructionProvider.LOCAL;
    let classFactoryRef: ClassFactoryId | null = null;
    if (layout === null && classType.identity.moduleIdentity instanceof ModuleIdentityBuiltin) {
      layout = ClassLayout.BUILTIN_ERROR;
      constructionProvider = ConstructionProvider.BUILTIN_ERROR;
    }
    if (layout === null) {
      const shared = this.projectClassFacts.get(classId.text());
      if (shared !== undefined) {
        layout = shared.layout;
        constructionProvider = ConstructionProvider.SHARED_FACTORY;
        classFactoryRef = new ClassFactoryId(shared.factoryEntry);
      }
    }
    if (layout === null) {
      const hostLayout = this.hostClassLayouts.get(classId.text());
      if (hostLayout !== undefined) {
        layout = hostLayout;
        constructionProvider = ConstructionProvider.HOST_DECLARATION;
      }
    }
    if (layout === null) {
      throw new Error('class literal of ' + classId
        + ' is attributed to this module\'s own declared class, but the unit carries'
        + ' no lowered layout for it (a producer defect)');
    }
    const providedFields: ProvidedField[] = [];
    const providedValues = new Map<string, ValueId>();
    const fieldDescriptors = new Map<string, RuntimeDescriptor>();
    for (const field of layout.fields) {
      fieldDescriptors.set(field.name, field.descriptor);
    }
    for (const property of literal.properties) {
      const name = property.name as string;
      const target = fieldDescriptors.get(name);
      let value = this.lowerExpressionCore(property.value, null);
      if ((this.shapeMapAnalysis || this.fullProgram) && target instanceof DescFunc) {
        const source = ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(property.value));
        if (source instanceof DescFunc && ModuleLowerer.extendsFunctionArity(source, target)) {
          value = this.emitFunctionAdapt(new AdaptValueRef(value), source, target, property.value.span);
        }
      }
      providedFields.push(new ProvidedField(name, value));
      providedValues.set(name, value);
    }
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const boundaries: FieldBoundary[] = [];
    const children: SemanticOp[] = [];
    for (let i = 0; i < layout.fields.length; i++) {
      const field = layout.fields[i];
      const provided = providedValues.get(field.name);
      if (provided !== undefined) {
        const child = this.buildFieldBoundary(BoundaryKind.CLASS_LITERAL_FIELD,
          field.descriptor, provided, literal.span, opId);
        boundaries.push(new FieldBoundary(field.name, BoundaryKind.CLASS_LITERAL_FIELD,
          child.opId));
        children.push(child);
      } else if (field.required) {
        throw new Error("omitted required-present field '" + field.name + "' of class "
          + classId + ' (producer defect)');
      }
    }
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(literal.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, SemanticOpKind.CLASS_NEW,
      new ClassNewPayload(classId, layout, providedFields,
        constructionProvider, classFactoryRef, boundaries),
      result, ContainerPayloadDescriptors.resultDescriptorOf(classType), [], [],
      FailurePolicyId.CLASS_CONSTRUCTION, origin));
    for (let i = 0; i < children.length; i++) {
      this.emit(children[i]);
    }
    return result;
  }

  private buildFieldBoundary(kind: BoundaryKind, descriptor: RuntimeDescriptor,
                             input: ValueId, span: Span, classNewOpId: OpId): SemanticOp {
    return this.buildNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(kind, descriptor, input,
        new RuntimeValidation('runtime-validation')),
      span, ModuleLowerer.descriptorKindPolicy(descriptor), SourceOriginKind.SYNTHETIC,
      classNewOpId);
  }

  private storageReadType(expression: ExpressionNode): DealType {
    return this.checks.declaredPropertyTypes.get(expression) ?? this.checkedType(expression);
  }

  private finishPropertyRead(expression: ExpressionNode, value: ValueId, slot: ValueId | null): ValueId {
    if (!this.checks.narrowedReads.has(expression)) return value;
    const storage = ContainerPayloadDescriptors.resultDescriptorOf(this.storageReadType(expression));
    const refined = ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(expression));
    const admitted = this.emitOperandOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.NARROWED_READ, refined, value,
        new RuntimeValidation('runtime-validation')),
      [value], [storage], expression.span, refined, ModuleLowerer.descriptorKindPolicy(refined), slot);
    this.registerDynamicMaterialization(admitted, this.producerOpId(admitted), refined);
    return admitted;
  }

  private lowerIndexRead(index: IndexExpr, slot: ValueId | null): ValueId {
    const objectType = this.checkedType(index.array);
    if (objectType instanceof TypeTable) {
      return this.lowerTableIndexRead(index, slot);
    }
    if (!(objectType instanceof TypeArray)) {
      throw new Error('index read on a non-array checked type (producer defect)');
    }
    const resultType = ContainerPayloadDescriptors.resultDescriptorOf(this.storageReadType(index));
    const container = this.lowerOperand(index.array, null);
    const key = this.lowerOperand(index.index, null);
    const length = this.emitOperandOp(SemanticOpKind.ARRAY_LENGTH,
      new ArrayLengthPayload(container), [], [],
      index.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
      FailurePolicyId.NO_DEAL_FAILURE, null);
    const intDescriptor = ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE);
    const normalize = this.emitOperandOp(SemanticOpKind.INDEX_NORMALIZE,
      new IndexNormalizePayload(IndexMode.ARRAY_READ, key, length),
      [key, length],
      [ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(index.index)),
        intDescriptor],
      index.span, intDescriptor, FailurePolicyId.NO_DEAL_FAILURE, null);
    const result = slot !== null && !this.checks.narrowedReads.has(index)
      ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const boundaryAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const boundaryOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(index.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, SemanticOpKind.INDEX_READ,
      new IndexReadPayload(container, normalize, boundaryOpId),
      result, resultType, [container, normalize],
      [ContainerPayloadDescriptors.resultDescriptorOf(objectType), intDescriptor],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    const boundaryOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(index.span),
      SourceOriginKind.SYNTHETIC, boundaryAnchor, opId);
    this.emit(this.buildOpWith(boundaryOpId, SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.ARRAY_ELEMENT_READ, resultType, result,
        new RuntimeValidation('runtime-validation')),
      null, null, [], [], FailurePolicyId.ARRAY_READ_INDEX_THEN_DESCRIPTOR,
      boundaryOrigin));
    return this.finishPropertyRead(index, result, slot);
  }

  private lowerArrayLength(access: MemberAccessExpr, slot: ValueId | null): ValueId {
    const receiver = this.lowerOperand(access.obj, null);
    return this.emitOperandOp(SemanticOpKind.ARRAY_LENGTH,
      new ArrayLengthPayload(receiver), [], [],
      access.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
      FailurePolicyId.NO_DEAL_FAILURE, slot);
  }

  private lowerTableRead(receiver: ValueId, key: string, readSpan: Span,
                         contextualType: DealType, slot: ValueId | null,
                         callArgumentAccess: MemberAccessExpr | null): ValueId {
    const resultType = ContainerPayloadDescriptors.resultDescriptorOf(contextualType);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(readSpan),
      SourceOriginKind.USER, anchor, this.currentParent());
    const childPolicy = resultType instanceof DescFunc
      ? FailurePolicyId.FUNCTION_SIGNATURE : FailurePolicyId.TYPE_DESCRIPTOR;
    if (contextualType instanceof TypeNullable) {
      const inner = ContainerPayloadDescriptors.resultDescriptorOf(
        (contextualType as TypeNullable).inner);
      const readResult = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
      this.emit(this.buildOpWith(opId, SemanticOpKind.MEMBER_READ,
        new MemberReadPayload(receiver, key),
        readResult, InternalResultType.INTERNAL_MISSING, [], [],
        FailurePolicyId.NO_DEAL_FAILURE, origin));
      const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
      const optionalAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
      const optionalOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      const optionalOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(readSpan),
        SourceOriginKind.USER, optionalAnchor, this.currentParent());
      this.emit(this.buildOpWith(optionalOpId, SemanticOpKind.OPTIONAL_READ,
        new OptionalReadPayload(readResult, true, inner),
        result, resultType, [readResult], [resultType],
        FailurePolicyId.NO_DEAL_FAILURE, optionalOrigin));
      this.emitNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.CONTEXTUAL_TABLE_READ, resultType, result,
          new RuntimeValidation('runtime-validation')),
        readSpan, childPolicy, SourceOriginKind.SYNTHETIC, optionalOpId);
      return result;
    }
    const readResult = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    this.emit(this.buildOpWith(opId, SemanticOpKind.MEMBER_READ,
      new MemberReadPayload(receiver, key),
      readResult, resultType, [], [],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    if (callArgumentAccess !== null && this.callArgumentReads.has(callArgumentAccess)
        && ModuleLowerer.consumingCellOwnsKindCheck(resultType)) {
      // The declared callee's parameter cell owns this check and its annotation origin.
      this.registerDynamicMaterialization(readResult, opId, resultType);
      return readResult;
    }
    this.emitNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.CONTEXTUAL_TABLE_READ, resultType, readResult,
        new RuntimeValidation('runtime-validation')),
      readSpan, childPolicy, SourceOriginKind.SYNTHETIC, opId);
    this.registerDynamicMaterialization(readResult, opId, resultType);
    return readResult;
  }

  private static consumingCellOwnsKindCheck(descriptor: RuntimeDescriptor): boolean {
    return !(descriptor instanceof DescFunc) && !(descriptor instanceof DescArray);
  }

  private lowerTableIndexRead(index: IndexExpr, slot: ValueId | null): ValueId {
    if (index.index instanceof LiteralExpr
        && (index.index as LiteralExpr).value instanceof StringLiteral) {
      const value = this.lowerTableRead(this.lowerOperand(index.array, null),
        ((index.index as LiteralExpr).value as StringLiteral).value,
        index.span, this.storageReadType(index), this.checks.narrowedReads.has(index) ? null : slot, null);
      return this.finishPropertyRead(index, value, slot);
    }
    return this.lowerDynamicTableIndexRead(index, slot);
  }

  private lowerDynamicTableIndexRead(index: IndexExpr, slot: ValueId | null): ValueId {
    const contextualType = this.storageReadType(index);
    const resultType = ContainerPayloadDescriptors.resultDescriptorOf(contextualType);
    const tableDescriptor = ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(index.array));
    const stringDescriptor = ContainerPayloadDescriptors.resultDescriptorOf(TypeString.INSTANCE);
    const container = this.lowerOperand(index.array, null);
    const key = this.lowerOperand(index.index, null);
    const normalizedSlot = this.emitOperandOp(SemanticOpKind.INDEX_NORMALIZE,
      new IndexNormalizePayload(IndexMode.TABLE_READ, key, key),
      [key, key], [stringDescriptor, stringDescriptor],
      index.span, stringDescriptor, FailurePolicyId.NO_DEAL_FAILURE, null);
    const result = slot !== null && !this.checks.narrowedReads.has(index)
      ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const boundaryAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const boundaryOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(index.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, SemanticOpKind.INDEX_READ,
      new IndexReadPayload(container, normalizedSlot, boundaryOpId),
      result, resultType, [container, normalizedSlot],
      [tableDescriptor, stringDescriptor],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    const childPolicy = resultType instanceof DescFunc
      ? FailurePolicyId.FUNCTION_SIGNATURE : FailurePolicyId.TYPE_DESCRIPTOR;
    const boundaryOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(index.span),
      SourceOriginKind.SYNTHETIC, boundaryAnchor, opId);
    this.emit(this.buildOpWith(boundaryOpId, SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.CONTEXTUAL_TABLE_READ, resultType, result,
        new RuntimeValidation('runtime-validation')),
      null, null, [], [], childPolicy, boundaryOrigin));
    this.registerDynamicMaterialization(result, opId, resultType);
    return this.finishPropertyRead(index, result, slot);
  }

  private lowerMemberAccess(access: MemberAccessExpr, slot: ValueId | null): ValueId {
    if (access.obj instanceof IdentifierExpr
        && this.isModuleSymbol((access.obj as IdentifierExpr).name)) {
      return this.materializeImportRead(access, access.obj as IdentifierExpr, slot).value;
    }
    const objectType = this.checkedType(access.obj);
    if (objectType instanceof TypeString && access.field === 'length') {
      const entry = StdlibFunctionCatalog.forFunction(StdlibFunctionId.STRING_LENGTH);
      if (entry === null) {
        throw new Error('the closed stdlib catalog does not carry STRING_LENGTH');
      }
      return this.emitStdlibAlgorithm(entry, [this.lowerOperand(access.obj, null)], access.span, slot);
    }
    if (objectType instanceof TypeArray && access.field === 'length') {
      return this.lowerArrayLength(access, slot);
    }
    if (objectType instanceof TypeTable) {
      const refined = this.checks.narrowedReads.has(access);
      const value = this.lowerTableRead(this.lowerOperand(access.obj, null), access.field,
        access.span, this.storageReadType(access), refined ? null : slot, refined ? null : access);
      return this.finishPropertyRead(access, value, slot);
    }
    if (objectType instanceof TypeClass) {
      return this.lowerFieldRead(access, objectType as TypeClass, slot);
    }
    throw new Error('module member access not ported yet (E10 arm)');
  }

  private isModuleSymbol(name: string): boolean {
    const scope = this.currentCheckerScope();
    return scope !== null && scope.resolve(name) instanceof ModuleSymbol;
  }

  private materializeImportRead(access: MemberAccessExpr, alias: IdentifierExpr,
                                slot: ValueId | null): ImportMaterialization {
    const scope = this.currentCheckerScope();
    const aliasSymbol = scope === null ? null : scope.resolve(alias.name);
    if (!(aliasSymbol instanceof ModuleSymbol)) {
      throw new Error("member read '" + alias.name + '.' + access.field
        + "' has a non-module base '" + alias.name + "'");
    }
    const moduleSymbol = aliasSymbol as ModuleSymbol;
    const importFact = this.importByAlias(alias.name);
    if (importFact === null) {
      throw new Error("import alias '" + alias.name + "' of '" + alias.name + '.'
        + access.field + "' without a resolved import fact (a producer defect)");
    }
    if (!moduleSymbol.exports.has(access.field)) {
      throw new Error("module member '" + alias.name + '.' + access.field
        + "' is not a declared export of module '" + importFact.resolvedModuleId.path
        + "'");
    }
    const checked = ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(access));
    if (checked instanceof DescClass) {
      throw new Error("module member '" + alias.name + '.' + access.field
        + "' of module '" + importFact.resolvedModuleId.path
        + "' is a class-descriptor read (outside the closed runtime value domain)");
    }
    const kind = ModuleLowerer.moduleImportKindOf(importFact);
    if (kind === ModuleImportKind.STDLIB) {
      const row = StdlibFunctionCatalog.lookup(importFact.resolvedModuleId.path,
        access.field);
      if (row === null) {
        throw new Error("stdlib member '" + alias.name + '.' + access.field
          + "' of module '" + importFact.resolvedModuleId.path
          + "' is outside the closed stdlib catalog");
      }
    }
    const exportValue = slot !== null
      ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const exportAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const exportOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const exportOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(access.span),
      SourceOriginKind.USER, exportAnchor, this.currentParent());
    const descriptor = checked instanceof DescFunc ? checked : checked;
    const exportPayload = new ExportReadPayload(importFact.resolvedModuleId, access.field,
      descriptor, exportValue);
    this.emit(this.buildOpWith(exportOpId, SemanticOpKind.EXPORT_READ, exportPayload,
      exportValue, descriptor, [], [], FailurePolicyId.NO_DEAL_FAILURE, exportOrigin));
    if (!(descriptor instanceof DescFunc)) {
      return new ImportMaterialization(null, descriptor, exportValue);
    }
    const functionDescriptor = descriptor as DescFunc;
    if (kind === ModuleImportKind.STDLIB) {
      this.registry.registerHostOrExternalImport(
        new FunctionAllocationIdentity(exportValue.id), exportPayload,
        importFact.resolvedModuleId, access.field, functionDescriptor, null);
    } else if (kind === ModuleImportKind.HOST) {
      const importCell = this.importAliasCells.get(alias.name);
      if (importCell === undefined) {
        throw new Error("import alias '" + alias.name + "' of '" + alias.name + '.'
          + access.field + ' without a hoisted alias cell (a producer defect)');
      }
      this.registry.registerHostOrExternalImport(
        new FunctionAllocationIdentity(exportValue.id), exportPayload,
        importFact.resolvedModuleId, access.field, functionDescriptor, importCell);
    } else {
      this.registry.registerExternalImport(
        new FunctionAllocationIdentity(exportValue.id), importFact.resolvedModuleId,
        access.field, functionDescriptor);
    }
    const binding = this.registry.bindingOf(new FunctionAllocationIdentity(exportValue.id));
    if (binding === null) {
      throw new Error("the import materialization of '" + alias.name + '.' + access.field
        + "' registered no binding (producer defect)");
    }
    return new ImportMaterialization(binding, descriptor, exportValue);
  }

  private lowerUserCallImport(call: CallExpr, slot: ValueId | null,
                              access: MemberAccessExpr, alias: IdentifierExpr): ValueId {
    const materialization = this.materializeImportRead(access, alias, null);
    if (!(materialization.descriptor instanceof DescFunc)
        || materialization.binding === null) {
      throw new Error("import call callee '" + alias.name + '.' + access.field
        + "' is not a function-typed export");
    }
    return this.lowerImportCall(call, slot, materialization.binding,
      materialization.descriptor as DescFunc);
  }

  private lowerImportCall(call: CallExpr, slot: ValueId | null,
                          binding: FunctionExecutionBinding,
                          descriptor: DescFunc): ValueId {
    if (descriptor.isAsync) {
      throw new Error('async import call outside await (the await arm owns async starts)');
    }
    const args: ValueId[] = [];
    const argTypes: RuntimeDescriptor[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerParameterArgument(call, i, true));
      argTypes.push(ContainerPayloadDescriptors.resultDescriptorOf(
        this.checkedType(call.args[i])));
    }
    if (args.length !== descriptor.paramTypes.length) {
      throw new Error('import call with ' + args.length + ' arguments for '
        + descriptor.paramTypes.length + ' parameters (the checker admits exact arity only)');
    }
    const resultType = descriptor.returnType;
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const callOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(call.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    const parameterBoundaryOps: SemanticOp[] = [];
    const parameterBoundaryIds: OpId[] = [];
    let host = binding instanceof HostFunctionBinding;
    if (binding instanceof ExternalFunctionBinding) {
      const external = binding as ExternalFunctionBinding;
      for (let i = 0; i < args.length; i++) {
        const declared = this.declaredParameterSpan(external.moduleId, external.exportName,
          args.length, i);
        const boundary = this.buildChildBoundaryFrom(
          BoundaryKind.EXTERNAL_PARAMETER, descriptor.paramTypes[i], args[i],
          declared === null ? call.span : declared.span,
          declared === null ? this.sourceId : declared.sourceId, callOpId);
        parameterBoundaryOps.push(boundary);
        parameterBoundaryIds.push(boundary.opId);
      }
    } else if (host) {
      for (let i = 0; i < args.length; i++) {
        const boundary = this.buildChildBoundaryWithPolicy(BoundaryKind.DEAL_TO_HOST,
          descriptor.paramTypes[i], FailurePolicyId.HOST_PARAMETER, args[i], call.span,
          callOpId);
        parameterBoundaryOps.push(boundary);
        parameterBoundaryIds.push(boundary.opId);
      }
    } else {
      throw new Error('import call binding shape (producer defect)');
    }
    let returnBoundaryOpId: OpId | null = null;
    let externalEntryRef: OpId | null = null;
    if (host) {
      const hostCrossing = this.buildChildBoundaryWithPolicy(BoundaryKind.HOST_TO_DEAL,
        descriptor.returnType, FailurePolicyId.HOST_SYNC_RETURN, result, call.span,
        callOpId);
      this.emit(hostCrossing);
      returnBoundaryOpId = hostCrossing.opId;
    } else if (binding instanceof ExternalFunctionBinding) {
      const external = binding as ExternalFunctionBinding;
      if (external.executionOwner === ExternalExecutionOwner.SHARED_BODY) {
        externalEntryRef = this.externalEntryRefOf(external);
      }
    }
    const mode = host ? CallMode.HOST : CallMode.EXTERNAL;
    this.emit(this.buildOpWith(callOpId, SemanticOpKind.CALL,
      new CallPayload(mode, new CallCalleeStatic(binding), descriptor, parameterBoundaryIds,
        returnBoundaryOpId, null, null, externalEntryRef),
      result, resultType, args, argTypes, FailurePolicyId.NO_DEAL_FAILURE, origin));
    for (let i = 0; i < parameterBoundaryOps.length; i++) {
      this.emit(parameterBoundaryOps[i]);
    }
    this.registerDynamicMaterialization(result, callOpId, resultType);
    return result;
  }

  private externalEntryRefOf(external: ExternalFunctionBinding): OpId {
    const moduleEntries = this.calleeExternalEntries.get(external.moduleId.path);
    if (moduleEntries === undefined) {
      throw new Error('the imported callee ' + external.moduleId.path + '.'
        + external.exportName + ' has no recorded external entries of its module');
    }
    const entry = moduleEntries.get(external.exportName);
    if (entry === undefined) {
      throw new Error('the imported callee ' + external.moduleId.path + '.'
        + external.exportName + ' has no recorded EXTERNAL_ENTRY');
    }
    return entry;
  }

  private lowerAwaitExpression(awaitExpression: AwaitExpression,
                               slot: ValueId | null): ValueId {
    if (!(awaitExpression.callee instanceof CallExpr)) {
      throw new Error("await callee shape " + awaitExpression.callee.constructor.name
        + " (the parser's E1042 pins await over a call)");
    }
    return this.lowerAwaitCall(awaitExpression.callee as CallExpr, slot,
      awaitExpression.span);
  }

  private lowerAwaitCall(call: CallExpr, slot: ValueId | null, awaitSpan: Span): ValueId {
    if (call.callee instanceof IdentifierExpr) {
      const identifier = call.callee as IdentifierExpr;
      const site = this.bindingSiteOf(identifier.name);
      if (site !== null) {
        const context = this.contextsByBindingId.get(site.binding);
        if (context !== undefined) {
          if (this.captureCarriedInvocation(site.binding, context)) {
            return this.lowerAwaitCarrier(call, slot, awaitSpan, identifier);
          }
          return this.lowerAwaitDeclared(call, slot, awaitSpan, identifier, context);
        }
      }
      const resolution = this.resolveFrame(identifier.name);
      const identity = resolution === null
          || this.assignedFunctionBinding(resolution.entry)
        ? undefined : this.functionIdentity.get(resolution.entry.incarnation);
      if (identity === undefined) {
        const calleeValue = this.lowerExpressionCore(identifier, null);
        return this.lowerDynamicAwait(call, slot, awaitSpan, identifier.name, calleeValue);
      }
      const calleeValue = this.lowerExpressionCore(identifier, null);
      const binding = this.registry.bindingOf(
        new FunctionAllocationIdentity(calleeValue.id));
      if (binding === null) {
        throw new Error("await callee '" + identifier.name + "' identity " + calleeValue
          + ' has no registered FunctionExecutionBinding (producer defect)');
      }
      if (binding instanceof DynamicFunctionValueBinding) {
        return this.lowerDynamicAwait(call, slot, awaitSpan, identifier.name, calleeValue);
      }
      if (binding instanceof AdapterBinding) {
        return this.lowerAdapterOverAsync(call, slot, awaitSpan, binding, identifier.name);
      }
      if (binding instanceof LoweredBodyBinding && this.valueCarriedClosure(binding)) {
        return this.lowerAsyncStart(call, slot, awaitSpan, binding, calleeValue);
      }
      return this.lowerAsyncStart(call, slot, awaitSpan, binding);
    }
    if (call.callee instanceof MemberAccessExpr) {
      const access = call.callee as MemberAccessExpr;
      if (access.obj instanceof IdentifierExpr
          && this.isModuleSymbol((access.obj as IdentifierExpr).name)) {
        const materialization = this.materializeImportRead(access,
          access.obj as IdentifierExpr, null);
        if (!(materialization.descriptor instanceof DescFunc)
            || materialization.binding === null) {
          throw new Error("await callee '" + (access.obj as IdentifierExpr).name + '.'
            + access.field + "' is not a function-typed export");
        }
        const descriptor = materialization.descriptor as DescFunc;
        if (!descriptor.isAsync) {
          throw new Error('await of non-async function \'' + access.field + "'");
        }
        return this.lowerAsyncStart(call, slot, awaitSpan, materialization.binding);
      }
    }
    const dynamicCallee = this.lowerExpressionCore(call.callee, null);
    const registration = this.registry.bindingOf(
      new FunctionAllocationIdentity(dynamicCallee.id));
    if (registration instanceof AdapterBinding) {
      return this.lowerAdapterOverAsync(call, slot, awaitSpan, registration,
        ModuleLowerer.describeDynamicCallee(call.callee));
    }
    if (registration !== null
        && !(registration instanceof LoweredBodyBinding)
        && !(registration instanceof DynamicFunctionValueBinding)) {
      return this.lowerAsyncStart(call, slot, awaitSpan, registration);
    }
    return this.lowerDynamicAwait(call, slot, awaitSpan,
      ModuleLowerer.describeDynamicCallee(call.callee), dynamicCallee);
  }

  private lowerDynamicAwait(call: CallExpr, slot: ValueId | null, awaitSpan: Span,
                            calleeName: string, calleeValue: ValueId): ValueId {
    const signature = this.dynamicCalleeSignature(call.callee, "await of '" + calleeName + "'");
    if (!signature.isAsync) {
      throw new Error("await of non-async callee '" + calleeName
        + "' (the checker's E3013 pins the shape)");
    }
    const args: ValueId[] = [];
    const argTypes: RuntimeDescriptor[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerParameterArgument(call, i, false));
      argTypes.push(ContainerPayloadDescriptors.resultDescriptorOf(
        this.checkedType(call.args[i])));
    }
    if (args.length !== signature.paramTypes.length) {
      throw new Error("async call of '" + calleeName + "' with " + args.length
        + ' arguments for ' + signature.paramTypes.length + ' parameters');
    }
    const completion = signature.returnType;
    const awaitResult = slot !== null
      ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const calleeBody = this.sameWalkCalleeBody(calleeValue);
    let startOpId: OpId;
    let taskCellOpId: OpId;
    if (calleeBody !== null) {
      calleeBody.assignShape(InvocationShape.SOURCE_ASYNC, calleeBody.callSiteOpId);
      startOpId = calleeBody.callSiteUsed
        ? this.ids.nextOpId(this.module, this.nextOrdinal++, 0) : calleeBody.callSiteOpId;
      calleeBody.callSiteUsed = true;
      taskCellOpId = calleeBody.returnBoundaryOpId;
    } else {
      startOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      taskCellOpId = this.emitCallOwnedReturnBoundary(signature, awaitResult,
        call.span, startOpId);
    }
    const token = new AsyncTokenCanonical(
      this.ids.nextTokenId(this.module, this.nextOrdinal++, 0),
      AsyncTokenOwner.DEAL_BODY_TASK);
    const parameterBoundaryOps: SemanticOp[] = [];
    const parameterBoundaryIds: OpId[] = [];
    for (let i = 0; i < args.length; i++) {
      const boundary = this.buildChildBoundary(BoundaryKind.FUNCTION_PARAMETER,
        signature.paramTypes[i], args[i], call.span, startOpId);
      parameterBoundaryOps.push(boundary);
      parameterBoundaryIds.push(boundary.opId);
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(call.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWithValue(startOpId, SemanticOpKind.ASYNC_START,
      new AsyncStartPayload(new CallCalleeDynamic(calleeValue),
        AsyncStartSource.DEAL_BODY, ParameterBoundaryMode.RUN,
        parameterBoundaryIds, completion, taskCellOpId, null, null),
      token, InternalResultType.INTERNAL_ASYNC, args, argTypes,
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    for (let i = 0; i < parameterBoundaryOps.length; i++) {
      this.emit(parameterBoundaryOps[i]);
    }
    return this.lowerAwait(token, completion, awaitSpan, awaitResult);
  }

  private lowerAwaitCarrier(call: CallExpr, slot: ValueId | null, awaitSpan: Span,
                            identifier: IdentifierExpr): ValueId {
    const calleeValue = this.lowerExpressionCore(identifier, null);
    const binding = this.registry.bindingOf(
      new FunctionAllocationIdentity(calleeValue.id));
    if (binding === null) {
      throw new Error("await callee '" + identifier.name + "' identity " + calleeValue
        + ' has no registered FunctionExecutionBinding (producer defect)');
    }
    if (binding instanceof DynamicFunctionValueBinding) {
      return this.lowerDynamicAwait(call, slot, awaitSpan, identifier.name, calleeValue);
    }
    if (!(binding instanceof LoweredBodyBinding)) {
      throw new Error("await callee '" + identifier.name + "' identity " + calleeValue
        + ' resolves a non-body static class instead of the declaration\'s published '
        + 'carrier (producer defect)');
    }
    return this.lowerAsyncStart(call, slot, awaitSpan, binding, calleeValue);
  }

  private lowerAwaitDeclared(call: CallExpr, slot: ValueId | null, awaitSpan: Span,
                             identifier: IdentifierExpr, context: FunctionContext): ValueId {
    if (!context.signature.isAsync) {
      throw new Error("await of non-async function '" + identifier.name
        + "' (the checker's E3013 pins the shape)");
    }
    const entryExportName = this.moduleEntryExportName(context);
    if (entryExportName !== null) {
      this.lowerExpressionCore(identifier, null);
      return this.lowerModuleEntryAsyncStart(call, slot, awaitSpan, context, entryExportName);
    }
    context.assignShape(InvocationShape.SOURCE_ASYNC, context.callSiteOpId);
    this.lowerExpressionCore(identifier, null);
    return this.lowerAsyncStart(call, slot, awaitSpan,
      new LoweredBodyBinding(context.functionId, context.bodyBlock));
  }

  // Realize the exported declaration's reserved entry over its shared body,
  // preserving its one return cell and declaration-owned parameter origins.
  private lowerModuleEntryAsyncStart(call: CallExpr, slot: ValueId | null, awaitSpan: Span,
                                     context: FunctionContext, exportName: string): ValueId {
    const signature = context.signature;
    const args: ValueId[] = [];
    const argTypes: RuntimeDescriptor[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerParameterArgument(call, i, true));
      argTypes.push(ContainerPayloadDescriptors.resultDescriptorOf(
        this.checkedType(call.args[i])));
    }
    const startOpId = context.callSiteUsed
      ? this.ids.nextOpId(this.module, this.nextOrdinal++, 0) : context.callSiteOpId;
    context.callSiteUsed = true;
    const calleeToken = new AsyncTokenCanonical(context.shapeOpId!.id,
      AsyncTokenOwner.DEAL_BODY_TASK);
    const token = new AsyncTokenAlias(
      this.ids.nextTokenId(this.module, this.nextOrdinal++, 0), calleeToken,
      AsyncLinkKind.EXTERNAL_LINK);
    const externalAsyncLink = new ExternalAsyncLink(this.module, exportName, calleeToken);
    if (args.length !== signature.paramTypes.length) {
      throw new Error("async call of the exported '" + exportName + "' with " + args.length
        + ' arguments for ' + signature.paramTypes.length + ' parameters');
    }
    const completion = signature.returnType;
    const awaitResult = slot !== null
      ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const parameterBoundaryOps: SemanticOp[] = [];
    const parameterBoundaryIds: OpId[] = [];
    for (let i = 0; i < args.length; i++) {
      const boundary = this.buildChildBoundary(BoundaryKind.EXTERNAL_PARAMETER,
        signature.paramTypes[i], args[i], context.parameterSpan(i), startOpId);
      parameterBoundaryOps.push(boundary);
      parameterBoundaryIds.push(boundary.opId);
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(call.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWithValue(startOpId, SemanticOpKind.ASYNC_START,
      new AsyncStartPayload(new CallCalleeStatic(new ExternalFunctionBinding(this.module,
        exportName, signature, ExternalExecutionOwner.SHARED_BODY)),
        AsyncStartSource.EXTERNAL, ParameterBoundaryMode.RUN, parameterBoundaryIds,
        completion, null, null, externalAsyncLink),
      token, InternalResultType.INTERNAL_ASYNC, args, argTypes,
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    for (let i = 0; i < parameterBoundaryOps.length; i++) {
      this.emit(parameterBoundaryOps[i]);
    }
    return this.lowerAwait(token, completion, awaitSpan, awaitResult);
  }

  private lowerAsyncStart(call: CallExpr, slot: ValueId | null, awaitSpan: Span,
                          binding: FunctionExecutionBinding,
                          carrierCallee?: ValueId | null): ValueId {
    const carrier = carrierCallee === undefined ? null : carrierCallee;
    if (binding instanceof LoweredBodyBinding) {
      const entryContext = this.contextsByFunctionId.get(binding.functionId);
      const entryExportName = entryContext === undefined
        ? null : this.moduleEntryExportName(entryContext);
      if (entryContext !== undefined && entryExportName !== null) {
        return this.lowerModuleEntryAsyncStart(call, slot, awaitSpan, entryContext, entryExportName);
      }
    }
    let source: AsyncStartSource = AsyncStartSource.DEAL_BODY;
    let startOpId: OpId;
    let returnBoundaryOpId: OpId | null = null;
    let hostOperationLabel: string | null = null;
    let externalAsyncLink: ExternalAsyncLink | null = null;
    let token: AsyncTokenId;
    let policy = FailurePolicyId.NO_DEAL_FAILURE;
    const parameterBoundaryOps: SemanticOp[] = [];
    const parameterBoundaryIds: OpId[] = [];
    const args: ValueId[] = [];
    const argTypes: RuntimeDescriptor[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerParameterArgument(call, i, true));
      argTypes.push(ContainerPayloadDescriptors.resultDescriptorOf(
        this.checkedType(call.args[i])));
    }
    let signature: DescFunc;
    if (binding instanceof LoweredBodyBinding) {
      const body = binding as LoweredBodyBinding;
      const context = this.contextsByFunctionId.get(body.functionId);
      if (context === undefined) {
        throw new Error("the async body binding's function " + body.functionId.id
          + ' has no lowering context (producer defect)');
      }
      context.assignShape(InvocationShape.SOURCE_ASYNC, context.callSiteOpId);
      startOpId = context.callSiteUsed
        ? this.ids.nextOpId(this.module, this.nextOrdinal++, 0) : context.callSiteOpId;
      context.callSiteUsed = true;
      returnBoundaryOpId = context.returnBoundaryOpId;
      signature = context.signature;
      token = new AsyncTokenCanonical(
        this.ids.nextTokenId(this.module, this.nextOrdinal++, 0),
        AsyncTokenOwner.DEAL_BODY_TASK);
      if (args.length !== context.signature.paramTypes.length) {
        throw new Error('async call with ' + args.length + ' arguments for '
          + context.signature.paramTypes.length + ' parameters');
      }
      for (let i = 0; i < args.length; i++) {
        const boundary = this.buildChildBoundary(BoundaryKind.FUNCTION_PARAMETER,
          context.signature.paramTypes[i], args[i], context.parameterSpan(i), startOpId);
        parameterBoundaryOps.push(boundary);
        parameterBoundaryIds.push(boundary.opId);
      }
    } else if (binding instanceof HostFunctionBinding) {
      const host = binding as HostFunctionBinding;
      source = AsyncStartSource.HOST;
      startOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      hostOperationLabel = host.hostModuleId.path + '.' + host.exportName;
      signature = host.descriptor;
      token = new AsyncTokenCanonical(
        this.ids.nextTokenId(this.module, this.nextOrdinal++, 0),
        AsyncTokenOwner.HOST_OPERATION);
      policy = FailurePolicyId.ASYNC_OPERATION_HANDLE;
      if (args.length !== host.descriptor.paramTypes.length) {
        throw new Error('async host call with ' + args.length + ' arguments for '
          + host.descriptor.paramTypes.length + ' parameters');
      }
      for (let i = 0; i < args.length; i++) {
        const boundary = this.buildChildBoundaryWithPolicy(BoundaryKind.DEAL_TO_HOST,
          host.descriptor.paramTypes[i], FailurePolicyId.HOST_PARAMETER, args[i], call.span,
          startOpId);
        parameterBoundaryOps.push(boundary);
        parameterBoundaryIds.push(boundary.opId);
      }
    } else if (binding instanceof ExternalFunctionBinding) {
      const external = binding as ExternalFunctionBinding;
      source = AsyncStartSource.EXTERNAL;
      startOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      signature = external.descriptor;
      const moduleEntries = this.calleeExternalEntries.get(external.moduleId.path);
      const entryOp = moduleEntries === undefined ? undefined
        : moduleEntries.get(external.exportName);
      if (entryOp === undefined) {
        throw new Error('the async external call of \'' + external.moduleId.path + '.\''
          + external.exportName + "' has no recorded EXTERNAL_ENTRY in the callee unit");
      }
      const calleeToken = new AsyncTokenCanonical(entryOp.id, AsyncTokenOwner.DEAL_BODY_TASK);
      token = new AsyncTokenAlias(
        this.ids.nextTokenId(this.module, this.nextOrdinal++, 0), calleeToken,
        AsyncLinkKind.EXTERNAL_LINK);
      externalAsyncLink = new ExternalAsyncLink(external.moduleId, external.exportName,
        calleeToken);
      if (args.length !== external.descriptor.paramTypes.length) {
        throw new Error('async external call with ' + args.length + ' arguments for '
          + external.descriptor.paramTypes.length + ' parameters');
      }
      for (let i = 0; i < args.length; i++) {
        const declared = this.declaredParameterSpan(external.moduleId, external.exportName,
          args.length, i);
        const boundary = this.buildChildBoundaryFrom(BoundaryKind.EXTERNAL_PARAMETER,
          external.descriptor.paramTypes[i], args[i],
          declared === null ? call.span : declared.span,
          declared === null ? this.sourceId : declared.sourceId, startOpId);
        parameterBoundaryOps.push(boundary);
        parameterBoundaryIds.push(boundary.opId);
      }
    } else {
      throw new Error('async start binding shape outside the ported window');
    }
    const completion = signature.returnType;
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(call.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWithValue(startOpId, SemanticOpKind.ASYNC_START,
      new AsyncStartPayload(carrier === null
        ? new CallCalleeStatic(binding) : new CallCalleeIndirect(carrier),
        source, ParameterBoundaryMode.RUN,
        parameterBoundaryIds, completion, returnBoundaryOpId, hostOperationLabel, externalAsyncLink),
      token, InternalResultType.INTERNAL_ASYNC, args, argTypes, policy, origin));
    for (let i = 0; i < parameterBoundaryOps.length; i++) {
      this.emit(parameterBoundaryOps[i]);
    }
    return this.lowerAwait(token, completion, awaitSpan, slot);
  }

  private lowerAdapterOverAsync(call: CallExpr, slot: ValueId | null, awaitSpan: Span,
                                adapter: AdapterBinding, calleeName: string): ValueId {
    const sourceRef = adapter.sourceRef;
    if (!(sourceRef instanceof AdaptValueRef)) {
      throw new Error('the adapter async source has no retained value (producer defect)');
    }
    const sourceIdentity = sourceRef.value;
    const source = this.registry.bindingOf(new FunctionAllocationIdentity(sourceIdentity.id));
    const nestedAdapterSource = source instanceof AdapterBinding;
    const runtimeResolved = source === null || source instanceof DynamicFunctionValueBinding
      || nestedAdapterSource;
    const runtimeSourceIdentity = !runtimeResolved ? null : nestedAdapterSource
      ? this.ids.nextValueId(this.module, this.nextOrdinal++, 0) : sourceIdentity;
    const target = adapter.targetSignature;
    const sourceSignature = adapter.sourceSignature;
    const args: ValueId[] = [];
    const argTypes: RuntimeDescriptor[] = [];
    for (let i: number = 0; i < call.args.length; i++) {
      args.push(this.lowerParameterArgument(call, i, false));
      argTypes.push(ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(call.args[i])));
    }
    if (args.length !== target.paramTypes.length) {
      throw new Error("adapter-over-async call of '" + calleeName + "' with " + args.length
        + ' arguments for ' + target.paramTypes.length + ' target parameters');
    }
    const m: number = sourceSignature.paramTypes.length;
    const outerOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const outerAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    let nestedOpId: OpId;
    let sourceToken: AsyncTokenId;
    let nestedReturnBoundary: OpId | null = null;
    let nestedHostLabel: string | null = null;
    let nestedLink: ExternalAsyncLink | null = null;
    let nestedSource: AsyncStartSource;
    let nestedBinding: FunctionExecutionBinding | null = source;
    let nestedCalleeIdentity: ValueId | null = null;
    let nestedPolicy = FailurePolicyId.NO_DEAL_FAILURE;
    const awaitResult = runtimeResolved
      ? (slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0)) : slot;
    if (runtimeResolved) {
      nestedOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      nestedReturnBoundary = this.emitCallOwnedReturnBoundary(sourceSignature, awaitResult!,
        call.span, nestedOpId);
      nestedSource = AsyncStartSource.DEAL_BODY;
      sourceToken = new AsyncTokenCanonical(
        this.ids.nextTokenId(this.module, this.nextOrdinal++, 0), AsyncTokenOwner.DEAL_BODY_TASK);
    } else if (source instanceof LoweredBodyBinding) {
      const context = this.contextsByFunctionId.get(source.functionId);
      if (context === undefined) {
        throw new Error("the adapter's body-source binding has no lowering context (producer defect)");
      }
      const entryExportName = this.moduleEntryExportName(context);
      if (entryExportName === null) {
        context.assignShape(InvocationShape.SOURCE_ASYNC, context.callSiteOpId);
        nestedOpId = context.callSiteUsed
          ? this.ids.nextOpId(this.module, this.nextOrdinal++, 0) : context.callSiteOpId;
        context.callSiteUsed = true;
        nestedReturnBoundary = context.returnBoundaryOpId;
        nestedSource = AsyncStartSource.DEAL_BODY;
        // Invoke the retained carrier with its creation-site captured cells.
        nestedCalleeIdentity = sourceIdentity;
        sourceToken = new AsyncTokenCanonical(
          this.ids.nextTokenId(this.module, this.nextOrdinal++, 0), AsyncTokenOwner.DEAL_BODY_TASK);
      } else {
        nestedOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
        nestedBinding = new ExternalFunctionBinding(this.module, entryExportName,
          context.signature, ExternalExecutionOwner.SHARED_BODY);
        nestedSource = AsyncStartSource.EXTERNAL;
        const calleeToken = new AsyncTokenCanonical(context.shapeOpId!.id,
          AsyncTokenOwner.DEAL_BODY_TASK);
        sourceToken = new AsyncTokenCanonical(
          this.ids.nextTokenId(this.module, this.nextOrdinal++, 0), AsyncTokenOwner.DEAL_BODY_TASK);
        nestedLink = new ExternalAsyncLink(this.module, entryExportName, calleeToken);
      }
    } else if (source instanceof HostFunctionBinding || source instanceof HostFunctionValueBinding) {
      nestedOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      nestedHostLabel = source.hostModuleId.path + '.'
        + (source instanceof HostFunctionBinding ? source.exportName : '@value');
      nestedSource = AsyncStartSource.HOST;
      nestedPolicy = FailurePolicyId.ASYNC_OPERATION_HANDLE;
      sourceToken = new AsyncTokenCanonical(
        this.ids.nextTokenId(this.module, this.nextOrdinal++, 0), AsyncTokenOwner.HOST_OPERATION);
    } else if (source instanceof ExternalFunctionBinding) {
      nestedOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      const entries = this.calleeExternalEntries.get(source.moduleId.path);
      const entryOp = entries === undefined ? undefined : entries.get(source.exportName);
      if (entryOp === undefined) {
        throw new Error("the adapter's async external source '" + source.moduleId.path + "'."
          + source.exportName + ' has no recorded EXTERNAL_ENTRY in the callee unit');
      }
      const calleeToken = new AsyncTokenCanonical(entryOp.id, AsyncTokenOwner.DEAL_BODY_TASK);
      sourceToken = new AsyncTokenCanonical(
        this.ids.nextTokenId(this.module, this.nextOrdinal++, 0), AsyncTokenOwner.DEAL_BODY_TASK);
      nestedLink = new ExternalAsyncLink(source.moduleId, source.exportName, calleeToken);
      nestedSource = AsyncStartSource.EXTERNAL;
    } else {
      throw new Error('the adapter-over-async source reaches the statically fixed arm (producer defect)');
    }
    const outerToken = new AsyncTokenAlias(
      this.ids.nextTokenId(this.module, this.nextOrdinal++, 0), sourceToken, AsyncLinkKind.ADAPTER_INNER);
    const nestedAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const nestedOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(call.span),
      SourceOriginKind.SYNTHETIC, nestedAnchor, outerOpId);
    this.emit(this.buildOpWithValue(nestedOpId, SemanticOpKind.ASYNC_START,
      new AsyncStartPayload(runtimeResolved ? new CallCalleeDynamic(runtimeSourceIdentity!)
        : nestedCalleeIdentity === null ? new CallCalleeStatic(nestedBinding!)
          : new CallCalleeIndirect(nestedCalleeIdentity), nestedSource,
        ParameterBoundaryMode.ELIDED_BY_ADAPTER, [], sourceSignature.returnType,
        nestedReturnBoundary, nestedHostLabel, nestedLink),
      sourceToken, InternalResultType.INTERNAL_ASYNC, args.slice(0, m), argTypes.slice(0, m),
      nestedPolicy, nestedOrigin));
    const parameterBoundaryOps: SemanticOp[] = [];
    const parameterBoundaryIds: OpId[] = [];
    for (let i: number = 0; i < args.length; i++) {
      const boundary = this.buildChildBoundary(BoundaryKind.FUNCTION_PARAMETER,
        target.paramTypes[i], args[i], call.span, outerOpId);
      parameterBoundaryOps.push(boundary);
      parameterBoundaryIds.push(boundary.opId);
    }
    const outerOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(call.span),
      SourceOriginKind.USER, outerAnchor, this.currentParent());
    this.emit(this.buildOpWithValue(outerOpId, SemanticOpKind.ASYNC_START,
      new AsyncStartPayload(new CallCalleeStatic(adapter), AsyncStartSource.DEAL_BODY,
        ParameterBoundaryMode.RUN, parameterBoundaryIds, target.returnType, null, null, null),
      outerToken, InternalResultType.INTERNAL_ASYNC, args, argTypes,
      FailurePolicyId.NO_DEAL_FAILURE, outerOrigin));
    for (let i: number = 0; i < parameterBoundaryOps.length; i++) {
      this.emit(parameterBoundaryOps[i]);
    }
    return this.lowerAwait(outerToken, target.returnType, awaitSpan, awaitResult);
  }

  private lowerAwait(token: AsyncTokenId, completion: RuntimeDescriptor, awaitSpan: Span,
                     slot: ValueId | null): ValueId {
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const awaitAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const awaitOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const awaitOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(awaitSpan),
      SourceOriginKind.USER, awaitAnchor, this.currentParent());
    const completionBoundary = this.buildChildBoundaryWithPolicy(
      BoundaryKind.ASYNC_COMPLETION, completion, FailurePolicyId.ASYNC_COMPLETION,
      result, awaitSpan, awaitOpId);
    this.emit(this.buildOpWith(awaitOpId, SemanticOpKind.AWAIT,
      new AwaitPayload(token, completion, completionBoundary.opId),
      result, completion, [], [], FailurePolicyId.NO_DEAL_FAILURE, awaitOrigin));
    this.emit(completionBoundary);
    this.registerDynamicMaterialization(result, awaitOpId, completion);
    return result;
  }

  private declaredParameterSpan(calleeModule: ModuleId, functionName: string, arity: number,
                                parameterIndex: number): DeclaredParameterOrigin | null {    const moduleIndex = this.declaredParameterAnnotations.get(calleeModule.path);
    if (moduleIndex === undefined) {
      return null;
    }
    const spans = moduleIndex.get(functionName);
    if (spans === undefined) {
      throw new Error("the declared callee '" + functionName + "' of module '"
        + calleeModule.path + "' has no recorded parameter annotation");
    }
    if (spans.length !== arity || parameterIndex >= spans.length) {
      throw new Error("the declared callee '" + functionName + "' of module '"
        + calleeModule.path + "' arity mismatch");
    }
    const span = spans[parameterIndex];
    if (span === null) {
      throw new Error("the declared parameter " + (parameterIndex + 1) + " of '"
        + functionName + "' of module '" + calleeModule.path
        + "' has no recorded type annotation");
    }
    const sourceId = this.declaredParameterSourceIds.get(calleeModule.path);
    if (sourceId === undefined) {
      throw new Error("the declared callee's module '" + calleeModule.path
        + "' has no recorded source id (producer defect)");
    }
    return new DeclaredParameterOrigin(sourceId, span);
  }

  private ensureReturnBoundary(context: FunctionContext, value: ValueId, span: Span,
                               returnOpId: OpId): void {
    if (context.returnBoundaryEmitted) {
      return;
    }
    context.returnBoundaryEmitted = true;
    context.returnCellReturnParented = true;
    const returnType = context.signature.returnType;
    const policy = ModuleLowerer.descriptorKindPolicy(returnType);
    const kind = this.returnBoundaryKind(context);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.SYNTHETIC, anchor, returnOpId);
    this.emit(this.buildOpWith(context.returnBoundaryOpId, SemanticOpKind.BOUNDARY,
      new BoundaryPayload(kind, returnType, value,
        new RuntimeValidation('runtime-validation')),
      null, null, [], [], policy, origin));
  }

  private returnBoundaryKind(context: FunctionContext): BoundaryKind {
    if (context.shape === null
        || context.shape === InvocationShape.SOURCE_CALL
        || context.shape === InvocationShape.SOURCE_ASYNC) {
      return BoundaryKind.FUNCTION_RETURN;
    }
    if (context.shape === InvocationShape.CALLBACK_SHAPE) {
      return BoundaryKind.DEAL_TO_HOST;
    }
    if (context.shape === InvocationShape.EXTERNAL_ENTRY_SHAPE) {
      return context.signature.isAsync
        ? BoundaryKind.FUNCTION_RETURN : BoundaryKind.EXTERNAL_RETURN;
    }
    return BoundaryKind.FUNCTION_RETURN;
  }

  private buildChildBoundary(kind: BoundaryKind, descriptor: RuntimeDescriptor,
                             input: ValueId, span: Span, parent: OpId): SemanticOp {
    const policy = ModuleLowerer.descriptorKindPolicy(descriptor);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.SYNTHETIC, anchor, parent);
    return this.buildOpWith(opId, SemanticOpKind.BOUNDARY,
      new BoundaryPayload(kind, descriptor, input,
        new RuntimeValidation('runtime-validation')),
      null, null, [], [], policy, origin);
  }

  private buildChildBoundaryFrom(kind: BoundaryKind, descriptor: RuntimeDescriptor,
                                 input: ValueId, span: Span, sourceId: string,
                                 parent: OpId): SemanticOp {
    const policy = ModuleLowerer.descriptorKindPolicy(descriptor);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(sourceId, new SourceSpan(span.file, span.startLine,
      span.startColumn, span.endLine, span.endColumn, span.startScalarOffset,
      span.endScalarOffset), SourceOriginKind.SYNTHETIC, anchor, parent);
    return this.buildOpWith(opId, SemanticOpKind.BOUNDARY,
      new BoundaryPayload(kind, descriptor, input,
        new RuntimeValidation('runtime-validation')),
      null, null, [], [], policy, origin);
  }

  private buildChildBoundaryWithPolicy(kind: BoundaryKind, descriptor: RuntimeDescriptor,
                                       policy: FailurePolicyId, input: ValueId, span: Span,
                                       parent: OpId): SemanticOp {
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.SYNTHETIC, anchor, parent);
    return this.buildOpWith(opId, SemanticOpKind.BOUNDARY,
      new BoundaryPayload(kind, descriptor, input,
        new RuntimeValidation('runtime-validation')),
      null, null, [], [], policy, origin);
  }

  private emitChildBoundary(kind: BoundaryKind, descriptor: RuntimeDescriptor,
                            input: ValueId, span: Span, parent: OpId): void {
    this.emit(this.buildChildBoundary(kind, descriptor, input, span, parent));
  }

  private lowerParameterArgument(call: CallExpr, index: number, asCallArgument: boolean): ValueId {
    const argument = call.args[index];
    const calleeType = this.checkedType(call.callee);
    if ((this.shapeMapAnalysis || this.fullProgram) && calleeType instanceof TypeFunc) {
      const signature = ContainerPayloadDescriptors.resultDescriptorOf(calleeType) as DescFunc;
      const target = signature.paramTypes[index];
      const sourceType = this.checkedType(argument);
      const targetType = calleeType.paramTypes[index];
      if (target !== undefined && target instanceof DescFunc && targetType instanceof TypeFunc
          && sourceType instanceof TypeFunc && !Types.equals(sourceType, targetType)
          && Types.isAssignableFunc(sourceType, targetType)) {
        const source = ContainerPayloadDescriptors.resultDescriptorOf(sourceType) as DescFunc;
        const original = asCallArgument ? this.lowerCallArgument(argument)
          : this.lowerExpressionCore(argument, null);
        return this.emitFunctionAdapt(new AdaptValueRef(original), source, target, argument.span);
      }
    }
    return asCallArgument ? this.lowerCallArgument(argument) : this.lowerExpressionCore(argument, null);
  }

  private lowerCallArgument(argument: ExpressionNode): ValueId {
    if (!(argument instanceof MemberAccessExpr)) {
      return this.lowerExpressionCore(argument, null);
    }
    this.callArgumentReads.add(argument);
    try {
      return this.lowerExpressionCore(argument, null);
    } finally {
      this.callArgumentReads.delete(argument);
    }
  }

  private lowerCallSite(call: CallExpr, slot: ValueId | null): ValueId {
    // Namespace meaning is selected by the checker at this exact call occurrence.
    if (this.checks.selections.intrinsics.get(call) === IntrinsicOperation.ARRAY_FROM) {
      return this.lowerArrayFrom(call, slot);
    }
    const namespaceFunction = ModuleLowerer.namespaceFunction(this.checks.selections.intrinsics.get(call));
    if (namespaceFunction !== null) {
      return this.lowerBuiltinAlgorithm(call, slot, namespaceFunction);
    }
    const stdlibEntry = StdlibCallRecognition.recognize(call.callee,
      this.currentCheckerScope(), this.moduleImports);
    if (stdlibEntry !== null) {
      return this.lowerStdlibCall(call, slot, stdlibEntry);
    }
    if (call.callee instanceof IdentifierExpr) {
      const identifier = call.callee as IdentifierExpr;
      const symbol = this.currentCheckerScope().resolve(identifier.name);
      if (symbol instanceof IntrinsicSymbol) {
        if (identifier.name === 'String') {
          return this.lowerStringIntrinsic(call, slot);
        }
        if (identifier.name === 'Number') {
          return this.lowerNumberIntrinsic(call, slot);
        }
      }
      return this.lowerUserCall(call, slot, identifier);
    }
    if (call.callee instanceof MemberAccessExpr) {
      const access = call.callee as MemberAccessExpr;
      if (access.obj instanceof IdentifierExpr) {
        const namespace = access.obj as IdentifierExpr;
        if (this.isModuleSymbol(namespace.name)) {
          return this.lowerUserCallImport(call, slot, access, namespace);
        }
        if (namespace.name === 'JSON' && access.field === 'parse'
            && this.currentCheckerScope().resolve(namespace.name) === null) {
          const text = this.lowerIntrinsicOperand(call.args[0]);
          const target = this.valueDescriptorOf(this.checkedType(call));
          return this.emitOperandOp(SemanticOpKind.JSON_PARSE, new JsonParsePayload(text, target),
            [text], [DescString.INSTANCE], call.span, target, FailurePolicyId.JSON_RECONSTRUCTION, slot);
        }
        if (namespace.name === 'console'
            && (access.field === 'log' || access.field === 'error')
            && this.currentCheckerScope().resolve(namespace.name) === null) {
          return this.lowerBuiltinConsole(call, slot, access.field);
        }
        const namespaceSymbol = this.currentCheckerScope().resolve(namespace.name);
        if (namespace.name === 'Object' && access.field === 'keys'
            && (namespaceSymbol === null || namespaceSymbol instanceof IntrinsicSymbol)) {
          const argument = call.args[0];
          const receiver = this.lowerOperand(argument, null);
          return this.emitOperandOp(SemanticOpKind.OBJECT_KEYS, new ObjectKeysPayload(receiver),
            [receiver], [ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(argument))],
            call.span, new DescArray(DescString.INSTANCE), FailurePolicyId.NO_DEAL_FAILURE, slot);
        }
        if (namespace.name === 'JSON' && access.field === 'stringify'
            && (namespaceSymbol === null || namespaceSymbol instanceof IntrinsicSymbol)) {
          return this.lowerBuiltinAlgorithm(call, slot, StdlibFunctionId.JSON_STRINGIFY);
        }
        if (namespace.name === 'Number'
            && (access.field === 'isFinite' || access.field === 'isNaN')
            && (namespaceSymbol === null || namespaceSymbol instanceof IntrinsicSymbol)) {
          return this.lowerBuiltinNumberPredicate(call, slot, access.field);
        }
        // Math and Array.isArray are handled exclusively by checked selection above.
      }
      const selected = this.checks.selections.intrinsics.get(call);
      if (selected === IntrinsicOperation.STRING_INCLUDES
          || selected === IntrinsicOperation.STRING_STARTS_WITH
          || selected === IntrinsicOperation.STRING_ENDS_WITH) {
        return this.lowerStringPredicate(call, access, selected, slot);
      }
      if (selected === IntrinsicOperation.ARRAY_INCLUDES || selected === IntrinsicOperation.ARRAY_INDEX_OF) {
        return this.lowerArraySearch(call, access, selected === IntrinsicOperation.ARRAY_INCLUDES, slot);
      }
      if (selected === IntrinsicOperation.ARRAY_CONCAT) {
        let receiver = this.lowerOperand(access.obj, null);
        const saved = this.emitBuiltinBindingValue(receiver, call.span);
        const other = this.lowerOperand(call.args[0], null);
        const descriptor = this.valueDescriptorOf(this.checkedType(access.obj));
        receiver = this.emitBuiltinLoad(saved, descriptor, call.span, null);
        return this.emitOperandOp(SemanticOpKind.ARRAY_CONCAT, new ArrayConcatPayload(receiver, other),
          [receiver, other], [descriptor, this.valueDescriptorOf(this.checkedType(call.args[0]))], call.span,
          this.valueDescriptorOf(this.checkedType(call)), FailurePolicyId.ARRAY_ELEMENT_DESCRIPTOR, slot);
      }
      if (selected === IntrinsicOperation.ARRAY_SLICE) {
        const receiver = this.lowerOperand(access.obj, null);
        const start = call.args.length === 0
          ? this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(new ScalarNumber(0)), call.span,
            DescNumber.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE) : this.lowerOperand(call.args[0], null);
        const end = call.args.length < 2
          ? this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(new ScalarNumber(Infinity)), call.span,
            DescNumber.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE) : this.lowerOperand(call.args[1], null);
        const descriptor = ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(access.obj));
        return this.emitOperandOp(SemanticOpKind.ARRAY_SLICE, new ArraySlicePayload(receiver, start, end),
          [receiver, start, end], [descriptor, DescNumber.INSTANCE, DescNumber.INSTANCE], call.span,
          this.valueDescriptorOf(this.checkedType(call)), FailurePolicyId.ARRAY_ELEMENT_DESCRIPTOR, slot);
      }
      if (selected === IntrinsicOperation.ARRAY_POP) {
        const receiver = this.lowerOperand(access.obj, null);
        const descriptor = ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(access.obj)) as DescArray;
        return this.emitOperandOp(SemanticOpKind.ARRAY_POP, new ArrayPopPayload(receiver),
          [receiver], [descriptor], call.span, RuntimeDescriptor.optionalRead(descriptor.element),
          FailurePolicyId.ARRAY_ELEMENT_DESCRIPTOR, slot);
      }
      if (selected === IntrinsicOperation.ARRAY_SPLICE) {
        const receiver = this.lowerOperand(access.obj, null);
        const start = this.lowerOperand(call.args[0], null);
        const count = this.lowerOperand(call.args[1], null);
        const descriptor = ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(access.obj));
        return this.emitOperandOp(SemanticOpKind.ARRAY_SPLICE, new ArraySplicePayload(receiver, start, count),
          [receiver, start, count], [descriptor, DescNumber.INSTANCE, DescNumber.INSTANCE], call.span,
          descriptor, FailurePolicyId.ARRAY_ELEMENT_DESCRIPTOR, slot);
      }
      if (this.checkedType(access.obj) instanceof TypeArray && access.field === 'push') {
        return this.lowerArrayPush(call, access, this.checkedType(access.obj) as TypeArray, slot);
      }
      if (this.checkedType(access.obj) instanceof TypeArray) {
        if (selected === IntrinsicOperation.ARRAY_TO_SORTED) {
          return this.lowerArrayToSorted(call, access, slot);
        }
        if (['map', 'find', 'findIndex', 'filter', 'some', 'every'].includes(access.field)) {
          return this.lowerArrayCallback(call, access, slot);
        }
        if (access.field === 'join') {
          const descriptor = this.valueDescriptorOf(this.checkedType(access.obj));
          let receiver = this.lowerOperand(access.obj, null);
          const saved = this.emitBuiltinBindingValue(receiver, call.span);
          const separator = this.lowerOperand(call.args[0], null);
          receiver = this.emitBuiltinLoad(saved, descriptor, call.span, null);
          return this.emitOperandOp(SemanticOpKind.ARRAY_JOIN, new ArrayJoinPayload(receiver, separator),
            [receiver, separator], [descriptor, DescString.INSTANCE], call.span, DescString.INSTANCE,
            FailurePolicyId.ARRAY_ELEMENT_DESCRIPTOR, slot);
        }
      }
      if (selected === IntrinsicOperation.NUMBER_TO_FIXED) {
        const entry = StdlibFunctionCatalog.forFunction(StdlibFunctionId.NUMBER_TO_FIXED);
        if (entry === null) { throw new Error('missing number toFixed algorithm (producer defect)'); }
        const fixedArgs: ValueId[] = [this.lowerOperand(access.obj, null),
          this.lowerOperand(call.args[0], null)];
        return this.emitStdlibAlgorithm(entry, fixedArgs, call.span, slot);
      }
      if (selected === IntrinsicOperation.STRING_SUBSTRING || selected === IntrinsicOperation.STRING_SLICE
          || selected === IntrinsicOperation.STRING_SPLIT || selected === IntrinsicOperation.STRING_TRIM
          || selected === IntrinsicOperation.STRING_REPLACE
          || selected === IntrinsicOperation.STRING_INDEX_OF || selected === IntrinsicOperation.STRING_LAST_INDEX_OF
          || selected === IntrinsicOperation.STRING_TO_LOWER_CASE || selected === IntrinsicOperation.STRING_TO_UPPER_CASE) {
        const functionId = selected === IntrinsicOperation.STRING_SUBSTRING ? StdlibFunctionId.STRING_SUBSTRING
          : selected === IntrinsicOperation.STRING_SLICE ? StdlibFunctionId.STRING_SLICE
          : selected === IntrinsicOperation.STRING_INDEX_OF ? StdlibFunctionId.STRING_INDEX_OF
          : selected === IntrinsicOperation.STRING_LAST_INDEX_OF ? StdlibFunctionId.STRING_LAST_INDEX_OF
          : selected === IntrinsicOperation.STRING_TO_LOWER_CASE ? StdlibFunctionId.STRING_TO_LOWER_CASE
          : selected === IntrinsicOperation.STRING_TO_UPPER_CASE ? StdlibFunctionId.STRING_TO_UPPER_CASE
          : selected === IntrinsicOperation.STRING_SPLIT ? StdlibFunctionId.STRING_SPLIT
          : selected === IntrinsicOperation.STRING_REPLACE ? StdlibFunctionId.STRING_REPLACE
          : StdlibFunctionId.STRING_TRIM;
        const entry = StdlibFunctionCatalog.forFunction(functionId);
        if (entry === null) { throw new Error('missing string algorithm (producer defect)'); }
        const args: ValueId[] = [this.lowerOperand(access.obj, null)];
        for (let i = 0; i < call.args.length; i++) {
          args.push(this.lowerOperand(call.args[i], null));
        }
        if ((selected === IntrinsicOperation.STRING_SUBSTRING || selected === IntrinsicOperation.STRING_SLICE)
            && call.args.length === 1) {
          args.push(this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(new ScalarNumber(Infinity)),
            call.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
            FailurePolicyId.NO_DEAL_FAILURE));
        }
        if ((selected === IntrinsicOperation.STRING_INDEX_OF || selected === IntrinsicOperation.STRING_LAST_INDEX_OF)
            && call.args.length === 1) {
          const position = selected === IntrinsicOperation.STRING_LAST_INDEX_OF ? Infinity : 0;
          args.push(this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(new ScalarNumber(position)),
            call.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
            FailurePolicyId.NO_DEAL_FAILURE));
        }
        return this.emitStdlibAlgorithm(entry, args, call.span, slot);
      }
    }
    const dynamicCallee = this.lowerExpressionCore(call.callee, null);
    const registration = this.registry.bindingOf(
      new FunctionAllocationIdentity(dynamicCallee.id));
    if (registration !== null
        && !(registration instanceof LoweredBodyBinding)
        && !(registration instanceof DynamicFunctionValueBinding)) {
      return this.lowerIndirectCall(call, slot, registration, dynamicCallee,
        ModuleLowerer.describeDynamicCallee(call.callee), false);
    }
    return this.lowerDynamicCall(call, slot,
      ModuleLowerer.describeDynamicCallee(call.callee), dynamicCallee);
  }

  private lowerUserCall(call: CallExpr, slot: ValueId | null,
                        identifier: IdentifierExpr): ValueId {
    const site = this.bindingSiteOf(identifier.name);
    if (site === null) {
      return this.lowerUserCallBinding(call, slot, identifier);
    }
    const context = this.contextsByBindingId.get(site.binding);
    if (context === undefined) {
      return this.lowerUserCallBinding(call, slot, identifier);
    }
    if (this.captureCarriedInvocation(site.binding, context)) {
      return this.lowerUserCallBinding(call, slot, identifier);
    }
    return this.lowerDirectCall(call, slot, identifier, context);
  }

  private lowerUserCallBinding(call: CallExpr, slot: ValueId | null,
                               identifier: IdentifierExpr): ValueId {
    const resolution = this.resolveFrame(identifier.name);
    const identity = resolution === null || this.assignedFunctionBinding(resolution.entry)
      ? undefined : this.functionIdentity.get(resolution.entry.incarnation);
    if (identity === undefined) {
      const calleeValue = this.lowerExpressionCore(identifier, null);
      return this.lowerDynamicCall(call, slot, identifier.name, calleeValue);
    }
    const calleeValue = this.lowerExpressionCore(identifier, null);
    const binding = this.registry.bindingOf(
      new FunctionAllocationIdentity(calleeValue.id));
    if (binding === null) {
      throw new Error("callee '" + identifier.name + "' identity " + calleeValue
        + ' has no registered FunctionExecutionBinding (producer defect)');
    }
    if (binding instanceof DynamicFunctionValueBinding) {
      return this.lowerDynamicCall(call, slot, identifier.name, calleeValue);
    }
    return this.lowerIndirectCall(call, slot, binding, calleeValue, identifier.name,
      this.valueCarriedClosure(binding));
  }

  private static describeDynamicCallee(callee: ExpressionNode): string {
    if (callee instanceof IdentifierExpr) {
      return (callee as IdentifierExpr).name;
    }
    if (callee instanceof MemberAccessExpr) {
      return (callee as MemberAccessExpr).field;
    }
    return callee.constructor !== undefined && callee.constructor.name !== undefined
      ? callee.constructor.name : '?';
  }

  private dynamicCalleeSignature(callee: ExpressionNode, site: string): DescFunc {
    const calleeType = this.checkedType(callee);
    if (!(calleeType instanceof TypeFunc)
        || !(ContainerPayloadDescriptors.resultDescriptorOf(calleeType) instanceof DescFunc)) {
      throw new Error(site + ' without a function-typed checked descriptor (producer defect)');
    }
    return ContainerPayloadDescriptors.resultDescriptorOf(calleeType) as DescFunc;
  }

  private sameWalkCalleeBody(calleeValue: ValueId): FunctionContext | null {
    const binding = this.registry.bindingOf(new FunctionAllocationIdentity(calleeValue.id));
    if (!(binding instanceof LoweredBodyBinding)) {
      return null;
    }
    const context = this.contextsByFunctionId.get(
      (binding as LoweredBodyBinding).functionId);
    if (context === undefined || !context.returnCellReturnParented) {
      return null;
    }
    return context;
  }

  private emitCallOwnedReturnBoundary(signature: DescFunc, result: ValueId, span: Span,
                                      callOpId: OpId): OpId {
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const returnOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const boundaryOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const boundaryAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const reservedRecordFunction = this.ids.nextFunctionId(this.module, this.nextOrdinal++, 0);
    const returnOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.SYNTHETIC, anchor, null);
    const boundaryOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.SYNTHETIC, boundaryAnchor, returnOpId);
    this.emitUnattached(this.buildOpWith(returnOpId, SemanticOpKind.RETURN,
      new ReturnPayload(result, reservedRecordFunction, callOpId, boundaryOpId),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, returnOrigin));
    this.emit(this.buildOpWith(boundaryOpId, SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.FUNCTION_RETURN, signature.returnType, result,
        new RuntimeValidation('runtime-validation')),
      null, null, [], [], ModuleLowerer.descriptorKindPolicy(signature.returnType),
      boundaryOrigin));
    return boundaryOpId;
  }

  private emitHostReturnBoundary(descriptor: DescFunc, result: ValueId, span: Span,
                                 callOpId: OpId): OpId {
    const boundary = this.buildChildBoundaryWithPolicy(BoundaryKind.HOST_TO_DEAL,
      descriptor.returnType, FailurePolicyId.HOST_SYNC_RETURN, result, span, callOpId);
    this.emit(boundary);
    return boundary.opId;
  }

  private emitExternalReturnBoundary(descriptor: DescFunc, result: ValueId, span: Span,
                                     callOpId: OpId): OpId {
    const boundary = this.buildChildBoundary(BoundaryKind.EXTERNAL_RETURN,
      descriptor.returnType, result, span, callOpId);
    this.emit(boundary);
    return boundary.opId;
  }

  private lowerDynamicCall(call: CallExpr, slot: ValueId | null, calleeName: string,
                           calleeValue: ValueId): ValueId {
    const signature = this.dynamicCalleeSignature(call.callee, "call of '" + calleeName + "'");
    if (signature.isAsync) {
      throw new Error("call of async callee '" + calleeName
        + "' outside await (the await arm owns async starts)");
    }
    const args: ValueId[] = [];
    const argTypes: RuntimeDescriptor[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerParameterArgument(call, i, false));
      argTypes.push(ContainerPayloadDescriptors.resultDescriptorOf(
        this.checkedType(call.args[i])));
    }
    if (args.length !== signature.paramTypes.length) {
      throw new Error("call of '" + calleeName + "' with " + args.length
        + ' arguments for ' + signature.paramTypes.length + ' parameters');
    }
    return this.emitDynamicInvocation(signature, calleeValue, args, argTypes, call.span, slot);
  }

  private emitDynamicInvocation(signature: DescFunc, calleeValue: ValueId, args: ValueId[],
                                argTypes: RuntimeDescriptor[], span: Span, slot: ValueId | null): ValueId {
    const resultType = signature.returnType;
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.USER, anchor, this.currentParent());
    const calleeBody = this.sameWalkCalleeBody(calleeValue);
    let callOpId: OpId;
    let dealBodyBoundaryOpId: OpId;
    if (calleeBody !== null) {
      calleeBody.assignShape(InvocationShape.SOURCE_CALL, calleeBody.callSiteOpId);
      callOpId = calleeBody.callSiteUsed
        ? this.ids.nextOpId(this.module, this.nextOrdinal++, 0) : calleeBody.callSiteOpId;
      calleeBody.callSiteUsed = true;
      dealBodyBoundaryOpId = calleeBody.returnBoundaryOpId;
    } else {
      callOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      dealBodyBoundaryOpId = this.emitCallOwnedReturnBoundary(signature, result,
        span, callOpId);
    }
    const hostBoundaryOpId = this.emitHostReturnBoundary(signature, result, span,
      callOpId);
    const externalBoundaryOpId = this.emitExternalReturnBoundary(signature, result,
      span, callOpId);
    const parameterBoundaryOps: SemanticOp[] = [];
    const parameterBoundaryIds: OpId[] = [];
    for (let i = 0; i < args.length; i++) {
      const boundary = this.buildChildBoundary(BoundaryKind.FUNCTION_PARAMETER,
        signature.paramTypes[i], args[i], span, callOpId);
      parameterBoundaryOps.push(boundary);
      parameterBoundaryIds.push(boundary.opId);
    }
    this.emit(this.buildOpWith(callOpId, SemanticOpKind.CALL,
      new CallPayload(CallMode.INDIRECT,
        new CallCalleeDynamic(calleeValue), signature,
        parameterBoundaryIds, null,
        new DynamicReturnBoundary(dealBodyBoundaryOpId, hostBoundaryOpId,
          externalBoundaryOpId),
        null, null),
      result, resultType, args, argTypes, FailurePolicyId.NO_DEAL_FAILURE, origin));
    for (let i = 0; i < parameterBoundaryOps.length; i++) {
      this.emit(parameterBoundaryOps[i]);
    }
    this.registerDynamicMaterialization(result, callOpId, resultType);
    return result;
  }

  private lowerIndirectCall(call: CallExpr, slot: ValueId | null,
                            binding: FunctionExecutionBinding, calleeValue: ValueId,
                            calleeName: string, valueCarried: boolean): ValueId {
    const signature = ContainerPayloadDescriptors.resultDescriptorOf(
      this.checkedType(call.callee)) as DescFunc;
    if (signature.isAsync) {
      throw new Error("call of async callee '" + calleeName
        + "' outside await (the await arm owns async starts)");
    }
    if (binding instanceof LoweredBodyBinding) {
      const body = binding as LoweredBodyBinding;
      const entryContext = this.contextsByFunctionId.get(body.functionId);
      if (entryContext !== undefined && this.moduleEntryExportName(entryContext) !== null) {
        return this.emitDeclaredBodyInvocation(call, slot, entryContext, calleeName, true);
      }
    }
    const args: ValueId[] = [];
    const argTypes: RuntimeDescriptor[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerParameterArgument(call, i, binding instanceof LoweredBodyBinding));
      argTypes.push(ContainerPayloadDescriptors.resultDescriptorOf(
        this.checkedType(call.args[i])));
    }
    const adapter = binding instanceof AdapterBinding ? binding : null;
    const adapterSource = adapter?.sourceRef instanceof AdaptValueRef
      ? this.registry.bindingOf(new FunctionAllocationIdentity(adapter.sourceRef.value.id)) : null;
    let expectedParams = 0;
    if (adapter !== null) {
      expectedParams = adapter.targetSignature.paramTypes.length;
    } else if (binding instanceof LoweredBodyBinding) {
      const context = this.contextsByFunctionId.get(
        (binding as LoweredBodyBinding).functionId);
      if (context === undefined) {
        throw new Error("the LoweredBody binding of '" + calleeName
          + "' has no lowering context (producer defect)");
      }
      expectedParams = context.signature.paramTypes.length;
    } else if (binding instanceof HostFunctionBinding) {
      expectedParams = (binding as HostFunctionBinding).descriptor.paramTypes.length;
    } else if (binding instanceof ExternalFunctionBinding) {
      expectedParams = (binding as ExternalFunctionBinding).descriptor.paramTypes.length;
    } else {
      throw new Error('indirect call binding shape outside the ported window');
    }
    if (args.length !== expectedParams) {
      throw new Error("call of '" + calleeName + "' with " + args.length
        + ' arguments for ' + expectedParams + ' parameters');
    }
    const resultType = signature.returnType;
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(call.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    const body = binding instanceof LoweredBodyBinding ? binding
      : adapterSource instanceof LoweredBodyBinding ? adapterSource : null;
    let sourceContext: FunctionContext | null = null;
    let callOpId: OpId;
    if (body !== null) {
      const context = this.contextsByFunctionId.get(body.functionId);
      if (context === undefined) {
        throw new Error("the LoweredBody binding of '" + calleeName
          + "' has no lowering context (producer defect)");
      }
      sourceContext = context;
      if (adapter === null || this.moduleEntryExportName(context) === null) {
        this.assignSourceCallShape(context);
      }
      callOpId = context.callSiteUsed
        ? this.ids.nextOpId(this.module, this.nextOrdinal++, 0)
        : context.callSiteOpId;
      context.callSiteUsed = true;
    } else {
      callOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    }
    const parameterBoundaryOps: SemanticOp[] = [];
    const parameterBoundaryIds: OpId[] = [];
    if (binding instanceof LoweredBodyBinding || adapter !== null) {
      for (let i = 0; i < args.length; i++) {
        const boundary = this.buildChildBoundary(BoundaryKind.FUNCTION_PARAMETER,
          signature.paramTypes[i], args[i],
          adapter !== null || sourceContext === null ? call.span : sourceContext.parameterSpan(i),
          callOpId);
        parameterBoundaryOps.push(boundary);
        parameterBoundaryIds.push(boundary.opId);
      }
    } else if (binding instanceof HostFunctionBinding) {
      const host = binding as HostFunctionBinding;
      for (let i = 0; i < args.length; i++) {
        const boundary = this.buildChildBoundaryWithPolicy(BoundaryKind.DEAL_TO_HOST,
          host.descriptor.paramTypes[i], FailurePolicyId.HOST_PARAMETER, args[i], call.span,
          callOpId);
        parameterBoundaryOps.push(boundary);
        parameterBoundaryIds.push(boundary.opId);
      }
    } else {
      const external = binding as ExternalFunctionBinding;
      for (let i = 0; i < args.length; i++) {
        const declared = this.declaredParameterSpan(external.moduleId, external.exportName,
          args.length, i);
        const boundary = this.buildChildBoundaryFrom(BoundaryKind.EXTERNAL_PARAMETER,
          external.descriptor.paramTypes[i], args[i],
          declared === null ? call.span : declared.span,
          declared === null ? this.sourceId : declared.sourceId, callOpId);
        parameterBoundaryOps.push(boundary);
        parameterBoundaryIds.push(boundary.opId);
      }
    }
    let returnBoundaryOpId: OpId | null = null;
    let externalEntryRef: OpId | null = null;
    let bodyBlock: BlockId | null = null;
    if (sourceContext !== null) {
      returnBoundaryOpId = sourceContext.returnBoundaryOpId;
      if (adapter === null) {
        bodyBlock = sourceContext.bodyBlock;
      }
    } else if (adapter !== null) {
      if (adapterSource instanceof ExternalFunctionBinding) {
        if (adapterSource.executionOwner === ExternalExecutionOwner.SHARED_BODY) {
          externalEntryRef = this.externalEntryRefOf(adapterSource);
        } else {
          returnBoundaryOpId = this.emitExternalReturnBoundary(
            adapterSource.descriptor, result, call.span, callOpId);
        }
      } else {
        returnBoundaryOpId = this.emitHostReturnBoundary(
          adapter.sourceSignature, result, call.span, callOpId);
      }
    } else if (binding instanceof HostFunctionBinding) {
      const hostCrossing = this.buildChildBoundaryWithPolicy(BoundaryKind.HOST_TO_DEAL,
        signature.returnType, FailurePolicyId.HOST_SYNC_RETURN, result, call.span, callOpId);
      this.emit(hostCrossing);
      returnBoundaryOpId = hostCrossing.opId;
    } else {
      const external = binding as ExternalFunctionBinding;
      if (external.executionOwner === ExternalExecutionOwner.SHARED_BODY) {
        externalEntryRef = this.externalEntryRefOf(external);
      }
    }
    this.emit(this.buildOpWith(callOpId, SemanticOpKind.CALL,
      new CallPayload(CallMode.INDIRECT,
        valueCarried ? new CallCalleeIndirect(calleeValue) : new CallCalleeStatic(binding),
        signature,
        parameterBoundaryIds, returnBoundaryOpId, null, bodyBlock, externalEntryRef),
      result, resultType, args, argTypes, FailurePolicyId.NO_DEAL_FAILURE, origin));
    for (let i = 0; i < parameterBoundaryOps.length; i++) {
      this.emit(parameterBoundaryOps[i]);
    }
    this.registerDynamicMaterialization(result, callOpId, resultType);
    return result;
  }

  private moduleEntryExportName(context: FunctionContext): string | null {
    if (context.generatedHelper) {
      return null;
    }
    const recorded = this.moduleEntryExportNames.get(context.functionId);
    return recorded === undefined ? null : recorded;
  }

  private lowerDirectCall(call: CallExpr, slot: ValueId | null,
                          identifier: IdentifierExpr, context: FunctionContext): ValueId {
    const entryInvocation = !context.generatedHelper
      && context.shape === InvocationShape.EXTERNAL_ENTRY_SHAPE;
    if (!entryInvocation) {
      this.assignSourceCallShape(context);
    }
    this.lowerExpressionCore(identifier, null);
    return this.emitDeclaredBodyInvocation(call, slot, context, identifier.name,
      entryInvocation);
  }

  private assignSourceCallShape(context: FunctionContext): void {
    if (!context.generatedHelper) {
      context.assignShape(InvocationShape.SOURCE_CALL, context.callSiteOpId);
    }
  }

  private valueCarriedClosure(binding: FunctionExecutionBinding): boolean {
    if (!(binding instanceof LoweredBodyBinding)) {
      return false;
    }
    const body = binding as LoweredBodyBinding;
    const loweredFn = this.functions.get(body.functionId);
    if (loweredFn === undefined) {
      return this.bodiesPendingCaptures.has(body.functionId);
    }
    return loweredFn.captures.length > 0;
  }

  private captureCarriedInvocation(binding: BindingId, context: FunctionContext): boolean {
    if (!context.generatedHelper && context.shape === InvocationShape.EXTERNAL_ENTRY_SHAPE) {
      return false;
    }
    if (this.nestedGroupMemberBindings.has(binding)) {
      return true;
    }
    if (context.generatedHelper) {
      return false;
    }
    if (this.bodiesPendingCaptures.has(context.functionId)) {
      return true;
    }
    const loweredFn = this.functions.get(context.functionId);
    return loweredFn !== undefined && loweredFn.captures.length > 0;
  }

  private emitDeclaredBodyInvocation(call: CallExpr, slot: ValueId | null,
                                     context: FunctionContext, calleeName: string,
                                     entryInvocation: boolean): ValueId {
    let entryExportName: string;
    if (entryInvocation) {
      const recorded = this.moduleEntryExportNames.get(context.functionId);
      if (recorded === undefined) {
        throw new Error("the exported entry invocation of '" + calleeName
          + "' has no recorded module export name (producer defect)");
      }
      entryExportName = recorded;
    } else {
      entryExportName = '';
    }
    const callOpId = context.callSiteUsed
      ? this.ids.nextOpId(this.module, this.nextOrdinal++, 0)
      : context.callSiteOpId;
    context.callSiteUsed = true;
    const args: ValueId[] = [];
    const argTypes: RuntimeDescriptor[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerParameterArgument(call, i, true));
      argTypes.push(ContainerPayloadDescriptors.resultDescriptorOf(
        this.checkedType(call.args[i])));
    }
    if (args.length !== context.signature.paramTypes.length) {
      throw new Error('call of \'' + calleeName + '\' with ' + args.length
        + ' arguments for ' + context.signature.paramTypes.length
        + ' parameters (the checker admits exact arity only)');
    }
    const resultType = context.signature.returnType;
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(call.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    const parameterBoundaryOps: SemanticOp[] = [];
    const parameterBoundaryIds: OpId[] = [];
    for (let i = 0; i < args.length; i++) {
      const boundary = this.buildChildBoundary(
        entryInvocation ? BoundaryKind.EXTERNAL_PARAMETER : BoundaryKind.FUNCTION_PARAMETER,
        context.signature.paramTypes[i], args[i], context.parameterSpan(i), callOpId);
      parameterBoundaryOps.push(boundary);
      parameterBoundaryIds.push(boundary.opId);
    }
    this.emit(this.buildOpWith(callOpId, SemanticOpKind.CALL,
      entryInvocation
        ? new CallPayload(CallMode.EXTERNAL,
            new CallCalleeStatic(new ExternalFunctionBinding(this.module,
              entryExportName, context.signature, ExternalExecutionOwner.SHARED_BODY)),
            context.signature, parameterBoundaryIds, null, null, null,
            context.shapeOpId)
        : new CallPayload(CallMode.DIRECT,
            new CallCalleeStatic(new LoweredBodyBinding(context.functionId,
              context.bodyBlock)),
            context.signature, parameterBoundaryIds, context.returnBoundaryOpId, null,
            context.bodyBlock, null),
      result, resultType, args, argTypes, FailurePolicyId.NO_DEAL_FAILURE, origin));
    for (let i = 0; i < parameterBoundaryOps.length; i++) {
      this.emit(parameterBoundaryOps[i]);
    }
    this.registerDynamicMaterialization(result, callOpId, resultType);
    return result;
  }

  private lowerStdlibCall(call: CallExpr, slot: ValueId | null,
                          entry: StdlibCatalogEntry): ValueId {
    const field = entry.exportName;
    const stdlibModule = new ModuleId(entry.modulePath);
    const exportDescriptor = ContainerPayloadDescriptors.resultDescriptorOf(
      this.checkedType(call.callee)) as DescFunc;
    const exportValue = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const exportAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const exportOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const exportOrigin = new SourceOrigin(this.sourceId,
      this.toSourceSpan(call.callee.span), SourceOriginKind.USER, exportAnchor,
      this.currentParent());
    this.emit(this.buildOpWith(exportOpId, SemanticOpKind.EXPORT_READ,
      new ExportReadPayload(stdlibModule, field, exportDescriptor, exportValue),
      exportValue, exportDescriptor, [], [],
      FailurePolicyId.NO_DEAL_FAILURE, exportOrigin));
    this.registry.registerHostOrExternalImport(
      new FunctionAllocationIdentity(exportValue.id),
      new ExportReadPayload(stdlibModule, field, exportDescriptor, exportValue),
      stdlibModule, field, exportDescriptor, null);
    const args: ValueId[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerParameterArgument(call, i, false));
    }
    return this.emitStdlibAlgorithm(entry, args, call.span, slot);
  }

  private lowerStringIntrinsic(call: CallExpr, slot: ValueId | null): ValueId {
    const value = this.lowerIntrinsicOperand(call.args[0]);
    return this.emitOperandOp(SemanticOpKind.UNARY,
      new UnaryPayload(UnarySelector.NUMBER_TO_STRING),
      [value], [this.valueDescriptorOf(TypeNumber.INSTANCE)], call.span,
      this.valueDescriptorOf(TypeString.INSTANCE), FailurePolicyId.NO_DEAL_FAILURE, slot);
  }

  private lowerStringPredicate(call: CallExpr, member: MemberAccessExpr,
                                selected: IntrinsicOperation, slot: ValueId | null): ValueId {
    const positioned = call.args.length === 2;
    const functionId = selected === IntrinsicOperation.STRING_INCLUDES
      ? positioned ? StdlibFunctionId.STRING_INCLUDES_POSITION : StdlibFunctionId.STRING_CONTAINS
      : selected === IntrinsicOperation.STRING_STARTS_WITH
        ? positioned ? StdlibFunctionId.STRING_STARTS_WITH_POSITION : StdlibFunctionId.STRING_STARTS_WITH
        : positioned ? StdlibFunctionId.STRING_ENDS_WITH_POSITION : StdlibFunctionId.STRING_ENDS_WITH;
    const entry = StdlibFunctionCatalog.forFunction(functionId);
    if (entry === null) {
      throw new Error('the closed stdlib catalog does not carry ' + functionId.name);
    }
    const args: ValueId[] = [this.lowerOperand(member.obj, null)];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerOperand(call.args[i], null));
    }
    return this.emitStdlibAlgorithm(entry, args, call.span, slot);
  }

  private lowerNumberIntrinsic(call: CallExpr, slot: ValueId | null): ValueId {
    const entry = StdlibFunctionCatalog.forFunction(StdlibFunctionId.STRING_TO_NUMBER);
    if (entry === null) {
      throw new Error('the closed stdlib catalog does not carry STRING_TO_NUMBER');
    }
    return this.emitStdlibAlgorithm(entry, [this.lowerIntrinsicOperand(call.args[0])],
      call.span, slot);
  }

  private lowerBuiltinConsole(call: CallExpr, slot: ValueId | null,
                              field: string): ValueId {
    const entry = StdlibFunctionCatalog.forFunction(field === 'log'
      ? StdlibFunctionId.CONSOLE_LOG : StdlibFunctionId.CONSOLE_ERROR);
    if (entry === null) {
      throw new Error('the closed stdlib catalog does not carry console.' + field);
    }
    const args: ValueId[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerIntrinsicOperand(call.args[i]));
    }
    return this.emitStdlibAlgorithm(entry, args, call.span, slot);
  }

  private lowerBuiltinNumberPredicate(call: CallExpr, slot: ValueId | null,
                                      field: string): ValueId {
    const entry = StdlibFunctionCatalog.forFunction(field === 'isFinite'
      ? StdlibFunctionId.NUMBER_IS_FINITE : StdlibFunctionId.NUMBER_IS_NAN);
    if (entry === null) {
      throw new Error('the closed stdlib catalog does not carry Number.' + field);
    }
    const args: ValueId[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerOperand(call.args[i], null));
    }
    return this.emitStdlibAlgorithm(entry, args, call.span, slot);
  }

  private static namespaceFunction(operation: IntrinsicOperation | undefined): StdlibFunctionId | null {
    if (operation === IntrinsicOperation.MATH_FLOOR) return StdlibFunctionId.MATH_FLOOR;
    if (operation === IntrinsicOperation.MATH_CEIL) return StdlibFunctionId.MATH_CEIL;
    if (operation === IntrinsicOperation.MATH_SQRT) return StdlibFunctionId.MATH_SQRT;
    if (operation === IntrinsicOperation.MATH_ABS) return StdlibFunctionId.MATH_ABS_NUMBER;
    if (operation === IntrinsicOperation.MATH_MIN) return StdlibFunctionId.MATH_MIN;
    if (operation === IntrinsicOperation.MATH_MAX) return StdlibFunctionId.MATH_MAX;
    if (operation === IntrinsicOperation.MATH_POW) return StdlibFunctionId.MATH_POW;
    if (operation === IntrinsicOperation.MATH_ROUND) return StdlibFunctionId.MATH_ROUND;
    if (operation === IntrinsicOperation.DATE_NOW) return StdlibFunctionId.TIME_NOW_MILLIS;
    if (operation === IntrinsicOperation.ARRAY_IS_ARRAY) return StdlibFunctionId.ARRAY_IS_ARRAY;
    return null;
  }

  private lowerBuiltinAlgorithm(call: CallExpr, slot: ValueId | null,
                                functionId: StdlibFunctionId): ValueId {
    const entry = StdlibFunctionCatalog.forFunction(functionId);
    if (entry === null) {
      throw new Error('the closed stdlib catalog does not carry ' + functionId.name);
    }
    const args: ValueId[] = [];
    for (let i = 0; i < call.args.length; i++) {
      args.push(this.lowerOperand(call.args[i], null));
    }
    return this.emitStdlibAlgorithm(entry, args, call.span, slot);
  }

  // Array.from uses the canonical live FOR_EACH, not map's captured-length loop.
  private lowerArrayFrom(call: CallExpr, slot: ValueId | null): ValueId {
    const span = call.span;
    const output = this.valueDescriptorOf(this.checkedType(call)) as DescArray;
    const sourceType = this.valueDescriptorOf(this.checkedType(call.args[0])) as DescArray;
    const mapperType = (this.valueDescriptorOf(this.checkedType(call.callee)) as DescFunc).paramTypes[1] as DescFunc;
    const source = this.lowerOperand(call.args[0], null);
    const mapperBinding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(mapperBinding, this.currentBlock(), true, BindingCellKind.DIRECT, 0),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    const expression = call.args[1];
    let mapper = this.lowerOperand(expression, null);
    const sourceSignature = this.valueDescriptorOf(this.checkedType(expression)) as DescFunc;
    if (sourceSignature.canonicalSpecText() !== mapperType.canonicalSpecText()) {
      mapper = this.emitFunctionAdapt(new AdaptValueRef(mapper), sourceSignature, mapperType, expression.span);
    }
    this.emitNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.VARIABLE_DECLARATION, mapperType, mapper,
        new RuntimeValidation('runtime-validation')), expression.span,
      FailurePolicyId.FUNCTION_SIGNATURE, SourceOriginKind.SYNTHETIC, null);
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT, new BindingInitPayload(mapperBinding, 0, mapper),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    const resultBinding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(resultBinding, this.currentBlock(), true, BindingCellKind.DIRECT, 0),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    const empty = this.emitValueOp(SemanticOpKind.ARRAY_NEW, new ArrayNewPayload(output.element, [], []),
      span, output, FailurePolicyId.NO_DEAL_FAILURE);
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT, new BindingInitPayload(resultBinding, 0, empty),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    const elementBinding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    const body = this.allocateBlock();
    const loop = this.emitUserNullOp(SemanticOpKind.FOR_EACH,
      new ForEachPayload(IterationMode.ARRAY_VALUES, source, elementBinding, 0, body),
      span, FailurePolicyId.TYPE_DESCRIPTOR);
    this.pushBlockParent(loop);
    this.pushBlock(body);
    try {
      const chain = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      this.chainParents.push(chain);
      let mapped: ValueId;
      let children: OpId[];
      try {
        const destination = this.emitBuiltinLoad(resultBinding, output, span, null);
        const index = this.emitChainChildOp(SemanticOpKind.ARRAY_LENGTH, new ArrayLengthPayload(destination),
          span, DescNumber.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
        const currentMapper = this.emitBuiltinLoad(mapperBinding, mapperType, span, null);
        const element = this.emitBuiltinLoad(elementBinding, sourceType.element, span, null);
        mapped = this.emitDynamicInvocation(mapperType, currentMapper, [element, index],
          [sourceType.element, DescNumber.INSTANCE], span, null);
        children = this.emitBuiltinAppendCommit(destination, index, mapped, output, span, chain);
      } finally { this.chainParents.pop(); }
      const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
      this.emit(this.buildOpWith(chain, SemanticOpKind.ASSIGN,
        new AssignPayload(AssignTargetKind.ARRAY_SLOT, children), mapped, output.element, [], [],
        FailurePolicyId.NO_DEAL_FAILURE, new SourceOrigin(this.sourceId, this.toSourceSpan(span),
          SourceOriginKind.SYNTHETIC, anchor, this.currentParent())));
    } finally { this.popBlock(); this.popBlockParent(); }
    return this.emitBuiltinLoad(resultBinding, output, span, slot);
  }

  private lowerArraySearch(call: CallExpr, member: MemberAccessExpr, includes: boolean,
                           slot: ValueId | null): ValueId {
    const descriptor = ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(member.obj)) as DescArray;
    let receiver = this.lowerOperand(member.obj, null);
    const receiverBinding = this.emitBuiltinBindingValue(receiver, call.span);
    const saved = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(saved, this.currentBlock(), true, BindingCellKind.DIRECT, 0),
      call.span, FailurePolicyId.NO_DEAL_FAILURE);
    const expression = call.args[0];
    // The element boundary below owns the adapter, not general call lowering.
    let value = this.lowerCallArgument(expression);
    const sourceSignature = this.valueDescriptorOf(this.checkedType(expression));
    if (sourceSignature instanceof DescFunc && descriptor.element instanceof DescFunc
        && sourceSignature.canonicalSpecText() !== descriptor.element.canonicalSpecText()) {
      value = this.emitFunctionAdapt(new AdaptValueRef(value), sourceSignature, descriptor.element, expression.span);
    }
    this.emitUserNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.VARIABLE_DECLARATION, descriptor.element, value,
        new RuntimeValidation('runtime-validation')), call.span, ModuleLowerer.descriptorKindPolicy(descriptor.element));
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT, new BindingInitPayload(saved, 0, value),
      call.span, FailurePolicyId.NO_DEAL_FAILURE);
    const from = call.args.length === 2 ? this.lowerOperand(call.args[1], null)
      : this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(new ScalarNumber(0)), call.span,
        DescNumber.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
    receiver = this.emitBuiltinLoad(receiverBinding, descriptor, call.span, null);
    value = this.emitBuiltinLoad(saved, descriptor.element, call.span, null);
    return this.emitOperandOp(SemanticOpKind.ARRAY_SEARCH, new ArraySearchPayload(receiver, value, from, includes),
      [receiver, value, from], [descriptor, descriptor.element, DescNumber.INSTANCE], call.span,
      includes ? DescBoolean.INSTANCE : DescNumber.INSTANCE, FailurePolicyId.ARRAY_ELEMENT_DESCRIPTOR, slot);
  }

  // Canonical stable bottom-up merge sort over a fully read snapshot.
  private lowerArrayToSorted(call: CallExpr, member: MemberAccessExpr, slot: ValueId | null): ValueId {
    const span = call.span;
    const type = this.valueDescriptorOf(this.checkedType(call)) as DescArray;
    const comparatorType = (this.valueDescriptorOf(this.checkedType(member)) as DescFunc).paramTypes[0] as DescFunc;
    const source = this.emitBuiltinBindingValue(this.lowerOperand(member.obj, null), span);
    const compare = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(compare, this.currentBlock(), true, BindingCellKind.DIRECT, 0),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    const expression = call.args[0];
    let comparator = this.lowerOperand(expression, null);
    const sourceSignature = this.valueDescriptorOf(this.checkedType(expression)) as DescFunc;
    if (sourceSignature.canonicalSpecText() !== comparatorType.canonicalSpecText()) {
      comparator = this.emitFunctionAdapt(new AdaptValueRef(comparator), sourceSignature, comparatorType, expression.span);
    }
    this.emitNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.VARIABLE_DECLARATION, comparatorType, comparator,
        new RuntimeValidation('runtime-validation')), expression.span,
      FailurePolicyId.FUNCTION_SIGNATURE, SourceOriginKind.SYNTHETIC, null);
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT, new BindingInitPayload(compare, 0, comparator),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    const length = this.emitValueOp(SemanticOpKind.ARRAY_LENGTH,
      new ArrayLengthPayload(this.emitBuiltinLoad(source, type, span, null)), span,
      DescNumber.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
    const limit = this.emitBuiltinBindingValue(length, span);
    const input = this.emitBuiltinBindingValue(this.emitValueOp(SemanticOpKind.ARRAY_NEW,
      new ArrayNewPayload(type.element, [], []), span, type, FailurePolicyId.NO_DEAL_FAILURE), span);
    const index = this.emitBuiltinBindingValue(this.builtinNumber(0, span), span);
    this.emitBuiltinWhile(() => this.builtinBinary(BinarySelector.NUMBER_LT,
      this.builtinNumberLoad(index, span), this.builtinNumberLoad(limit, span), span), () => {
      const array = this.emitBuiltinLoad(source, type, span, null);
      const at = this.builtinNumberLoad(index, span);
      const present = this.emitOperandOp(SemanticOpKind.ARRAY_HAS, new ArrayHasPayload(array, at),
        [array, at], [type, DescNumber.INSTANCE], span, DescBoolean.INSTANCE,
        FailurePolicyId.NO_DEAL_FAILURE, null);
      this.pushBuiltinIf(present, span);
      try { this.emitBuiltinAppend(input, type, this.emitBuiltinArrayRead(array, type, at, span), span); }
      finally { this.popBlock(); this.popBlockParent(); }
      const absent = this.emitOperandOp(SemanticOpKind.UNARY, new UnaryPayload(UnarySelector.BOOL_NOT, null),
        [present], [DescBoolean.INSTANCE], span, DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, null);
      this.pushBuiltinIf(absent, span);
      try {
        const missing = this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(ScalarUndefined.INSTANCE),
          span, DescUndefined.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
        this.emitBuiltinAppend(input, type, missing, span);
      } finally { this.popBlock(); this.popBlockParent(); }
      this.builtinStore(index, this.builtinBinary(BinarySelector.NUMBER_ADD,
        this.builtinNumberLoad(index, span), this.builtinNumber(1, span), span), span);
    }, span);
    const width = this.emitBuiltinBindingValue(this.builtinNumber(1, span), span);
    this.emitBuiltinWhile(() => this.builtinBinary(BinarySelector.NUMBER_LT,
      this.builtinNumberLoad(width, span), this.builtinNumberLoad(limit, span), span), () => {
      const output = this.emitBuiltinBindingValue(this.emitValueOp(SemanticOpKind.ARRAY_NEW,
        new ArrayNewPayload(type.element, [], []), span, type, FailurePolicyId.NO_DEAL_FAILURE), span);
      const start = this.emitBuiltinBindingValue(this.builtinNumber(0, span), span);
      this.emitBuiltinWhile(() => this.builtinBinary(BinarySelector.NUMBER_LT,
        this.builtinNumberLoad(start, span), this.builtinNumberLoad(limit, span), span), () => {
        const middle = this.emitBuiltinBindingValue(this.builtinBinary(BinarySelector.NUMBER_ADD,
          this.builtinNumberLoad(start, span), this.builtinNumberLoad(width, span), span), span);
        this.builtinClamp(middle, limit, span);
        const end = this.emitBuiltinBindingValue(this.builtinBinary(BinarySelector.NUMBER_ADD,
          this.builtinNumberLoad(middle, span), this.builtinNumberLoad(width, span), span), span);
        this.builtinClamp(end, limit, span);
        const left = this.emitBuiltinBindingValue(this.builtinNumberLoad(start, span), span);
        const right = this.emitBuiltinBindingValue(this.builtinNumberLoad(middle, span), span);
        this.emitBuiltinWhile(() => this.builtinBinary(BinarySelector.NUMBER_LT,
          this.builtinNumberLoad(left, span), this.builtinNumberLoad(middle, span), span), () => {
          const takeRight = this.emitBuiltinBindingValue(this.emitValueOp(SemanticOpKind.CONST,
            new ConstPayload(new ScalarBoolean(false)), span, DescBoolean.INSTANCE,
            FailurePolicyId.NO_DEAL_FAILURE), span);
          this.pushBuiltinIf(this.builtinBinary(BinarySelector.NUMBER_LT,
            this.builtinNumberLoad(right, span), this.builtinNumberLoad(end, span), span), span);
          try {
            const a = this.emitBuiltinArrayRead(this.emitBuiltinLoad(input, type, span, null), type,
              this.builtinNumberLoad(left, span), span);
            const b = this.emitBuiltinArrayRead(this.emitBuiltinLoad(input, type, span, null), type,
              this.builtinNumberLoad(right, span), span);
            const selected = this.builtinSortAfter(compare, comparatorType, a, b, type.element, span);
            this.builtinStore(takeRight, selected, span);
          } finally { this.popBlock(); this.popBlockParent(); }
          const chosen = this.emitBuiltinBindingValue(this.builtinNumberLoad(left, span), span);
          this.pushBuiltinIf(this.emitBuiltinLoad(takeRight, DescBoolean.INSTANCE, span, null), span);
          try { this.builtinStore(chosen, this.builtinNumberLoad(right, span), span); }
          finally { this.popBlock(); this.popBlockParent(); }
          this.emitBuiltinAppend(output, type, this.emitBuiltinArrayRead(
            this.emitBuiltinLoad(input, type, span, null), type, this.builtinNumberLoad(chosen, span), span), span);
          this.pushBuiltinIf(this.emitBuiltinLoad(takeRight, DescBoolean.INSTANCE, span, null), span);
          try { this.builtinStore(right, this.builtinBinary(BinarySelector.NUMBER_ADD,
            this.builtinNumberLoad(right, span), this.builtinNumber(1, span), span), span); }
          finally { this.popBlock(); this.popBlockParent(); }
          const notRight = this.emitOperandOp(SemanticOpKind.UNARY, new UnaryPayload(UnarySelector.BOOL_NOT, null),
            [this.emitBuiltinLoad(takeRight, DescBoolean.INSTANCE, span, null)], [DescBoolean.INSTANCE],
            span, DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, null);
          this.pushBuiltinIf(notRight, span);
          try { this.builtinStore(left, this.builtinBinary(BinarySelector.NUMBER_ADD,
            this.builtinNumberLoad(left, span), this.builtinNumber(1, span), span), span); }
          finally { this.popBlock(); this.popBlockParent(); }
        }, span);
        this.emitBuiltinWhile(() => this.builtinBinary(BinarySelector.NUMBER_LT,
          this.builtinNumberLoad(right, span), this.builtinNumberLoad(end, span), span), () => {
          this.emitBuiltinAppend(output, type, this.emitBuiltinArrayRead(
            this.emitBuiltinLoad(input, type, span, null), type, this.builtinNumberLoad(right, span), span), span);
          this.builtinStore(right, this.builtinBinary(BinarySelector.NUMBER_ADD,
            this.builtinNumberLoad(right, span), this.builtinNumber(1, span), span), span);
        }, span);
        this.builtinStore(start, this.builtinNumberLoad(end, span), span);
      }, span);
      this.builtinStore(input, this.emitBuiltinLoad(output, type, span, null), span);
      this.builtinStore(width, this.builtinBinary(BinarySelector.NUMBER_MUL,
        this.builtinNumberLoad(width, span), this.builtinNumber(2, span), span), span);
    }, span);
    return this.emitBuiltinLoad(input, type, span, slot);
  }

  private builtinSortAfter(comparator: BindingId, signature: DescFunc, left: ValueId, right: ValueId,
                           element: RuntimeDescriptor, span: Span): ValueId {
    const leftMissing = this.builtinIsUndefined(left, element, span);
    const rightMissing = this.builtinIsUndefined(right, element, span);
    const rightPresent = this.emitOperandOp(SemanticOpKind.UNARY, new UnaryPayload(UnarySelector.BOOL_NOT, null),
      [rightMissing], [DescBoolean.INSTANCE], span, DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, null);
    const after = this.emitBuiltinBindingValue(this.emitValueOp(SemanticOpKind.CONST,
      new ConstPayload(new ScalarBoolean(false)), span, DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE), span);
    this.pushBuiltinIf(rightPresent, span);
    try {
      this.builtinStore(after, leftMissing, span);
      const leftPresent = this.emitOperandOp(SemanticOpKind.UNARY, new UnaryPayload(UnarySelector.BOOL_NOT, null),
        [leftMissing], [DescBoolean.INSTANCE], span, DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, null);
      this.pushBuiltinIf(leftPresent, span);
      try {
        const result = this.emitDynamicInvocation(signature, this.emitBuiltinLoad(comparator, signature, span, null),
          [left, right], [element, element], span, null);
        this.builtinStore(after, this.builtinBinary(BinarySelector.NUMBER_GT, result, this.builtinNumber(0, span), span), span);
      } finally { this.popBlock(); this.popBlockParent(); }
    } finally { this.popBlock(); this.popBlockParent(); }
    return this.emitBuiltinLoad(after, DescBoolean.INSTANCE, span, null);
  }

  private builtinIsUndefined(value: ValueId, type: RuntimeDescriptor, span: Span): ValueId {
    const kind = this.emitOperandOp(SemanticOpKind.UNARY, new UnaryPayload(UnarySelector.TYPEOF, null),
      [value], [type], span, DescString.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, null);
    const expected = this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(new ScalarString('undefined')),
      span, DescString.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
    return this.emitOperandOp(SemanticOpKind.BINARY, new BinaryPayload(BinarySelector.STRING_EQ, null, null),
      [kind, expected], [DescString.INSTANCE, DescString.INSTANCE], span, DescBoolean.INSTANCE,
      ModuleLowerer.binaryPolicy(BinarySelector.STRING_EQ), null);
  }

  private builtinNumber(value: number, span: Span): ValueId {
    return this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(new ScalarNumber(value)), span,
      DescNumber.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
  }

  private builtinNumberLoad(binding: BindingId, span: Span): ValueId {
    return this.emitBuiltinLoad(binding, DescNumber.INSTANCE, span, null);
  }

  private builtinStore(binding: BindingId, value: ValueId, span: Span): void {
    this.emitUserNullOp(SemanticOpKind.BINDING_STORE, new BindingStorePayload(binding, 0, value),
      span, FailurePolicyId.NO_DEAL_FAILURE);
  }

  private builtinBinary(selector: BinarySelector, left: ValueId, right: ValueId, span: Span): ValueId {
    const comparison = selector === BinarySelector.NUMBER_LT || selector === BinarySelector.NUMBER_GT;
    return this.emitOperandOp(SemanticOpKind.BINARY, new BinaryPayload(selector, null, null), [left, right],
      [DescNumber.INSTANCE, DescNumber.INSTANCE], span, comparison ? DescBoolean.INSTANCE : DescNumber.INSTANCE,
      ModuleLowerer.binaryPolicy(selector), null);
  }

  private builtinClamp(position: BindingId, limit: BindingId, span: Span): void {
    this.pushBuiltinIf(this.builtinBinary(BinarySelector.NUMBER_GT,
      this.builtinNumberLoad(position, span), this.builtinNumberLoad(limit, span), span), span);
    try { this.builtinStore(position, this.builtinNumberLoad(limit, span), span); }
    finally { this.popBlock(); this.popBlockParent(); }
  }

  private emitBuiltinWhile(condition: () => ValueId, body: () => void, span: Span): void {
    const conditionBlock = this.allocateBlock();
    const bodyBlock = this.allocateBlock();
    const loop = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const mark = this.emitTarget().length;
    this.pushBlockParent(loop);
    let test: ValueId;
    this.pushBlock(conditionBlock);
    try { test = condition(); } finally { this.popBlock(); }
    this.pushBlock(bodyBlock);
    try { body(); } finally { this.popBlock(); this.popBlockParent(); }
    this.emitAt(mark, this.buildOpWith(loop, SemanticOpKind.LOOP,
      new LoopPayload(ControlSelector.WHILE, conditionBlock, test, bodyBlock, null), null, null, [], [],
      FailurePolicyId.NO_DEAL_FAILURE, new SourceOrigin(this.sourceId, this.toSourceSpan(span),
        SourceOriginKind.SYNTHETIC, this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0), this.currentParent())));
  }

  private emitBuiltinArrayRead(array: ValueId, type: DescArray, index: ValueId, span: Span): ValueId {
    const value = this.emitOperandOp(SemanticOpKind.ARRAY_ELEMENT_GET, new ArrayElementGetPayload(array, index),
      [array, index], [type, DescNumber.INSTANCE], span, type.element, FailurePolicyId.ARRAY_PRESENT_ELEMENT, null);
    this.registerDynamicMaterialization(value, this.producerOpId(value), type.element);
    return value;
  }

  private lowerArrayCallback(call: CallExpr, member: MemberAccessExpr, slot: ValueId | null): ValueId {
    const span = call.span;
    const sourceType = this.valueDescriptorOf(this.checkedType(member.obj)) as DescArray;
    const map = member.field === 'map';
    const findIndex = member.field === 'findIndex';
    const filter = member.field === 'filter';
    const every = member.field === 'every';
    const booleanResult = every || member.field === 'some';
    const skipMissing = filter || booleanResult;
    const resultType = this.valueDescriptorOf(this.checkedType(call));
    const output = map || filter ? resultType as DescArray : null;
    const mapperType = (this.valueDescriptorOf(this.checkedType(member)) as DescFunc).paramTypes[0] as DescFunc;
    let source = this.lowerOperand(member.obj, null);
    const sourceBinding = this.emitBuiltinBindingValue(source, span);
    const mapperBinding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(mapperBinding, this.currentBlock(), true, BindingCellKind.DIRECT, 0),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    const expression = call.args[0];
    let mapper = this.lowerOperand(expression, null);
    const sourceSignature = this.valueDescriptorOf(this.checkedType(expression)) as DescFunc;
    if (sourceSignature.canonicalSpecText() !== mapperType.canonicalSpecText()) {
      mapper = this.emitFunctionAdapt(new AdaptValueRef(mapper), sourceSignature, mapperType, expression.span);
    }
    this.emitNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.VARIABLE_DECLARATION, mapperType, mapper,
        new RuntimeValidation('runtime-validation')), expression.span,
      FailurePolicyId.FUNCTION_SIGNATURE, SourceOriginKind.SYNTHETIC, null);
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT, new BindingInitPayload(mapperBinding, 0, mapper),
      span, FailurePolicyId.NO_DEAL_FAILURE);
    source = this.emitBuiltinLoad(sourceBinding, sourceType, span, null);
    const length = this.emitValueOp(SemanticOpKind.ARRAY_LENGTH, new ArrayLengthPayload(source), span,
      this.valueDescriptorOf(TypeNumber.INSTANCE), FailurePolicyId.NO_DEAL_FAILURE);
    const lengthBinding = this.emitBuiltinBindingValue(length, span);
    const initial = output !== null
      ? this.emitValueOp(SemanticOpKind.ARRAY_NEW, new ArrayNewPayload(output.element, [], []), span,
        output, FailurePolicyId.NO_DEAL_FAILURE)
      : this.emitValueOp(SemanticOpKind.CONST,
        new ConstPayload(booleanResult ? new ScalarBoolean(every)
          : findIndex ? new ScalarNumber(-1) : ScalarUndefined.INSTANCE), span,
        booleanResult ? DescBoolean.INSTANCE : findIndex ? DescNumber.INSTANCE : DescUndefined.INSTANCE,
        FailurePolicyId.NO_DEAL_FAILURE);
    const resultBinding = output !== null ? this.emitBuiltinBindingValue(initial, span)
      : this.emitBuiltinBinding(initial, resultType, span);
    const numberType = this.valueDescriptorOf(TypeNumber.INSTANCE);
    const zero = this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(new ScalarNumber(0)), span,
      numberType, FailurePolicyId.NO_DEAL_FAILURE);
    const indexBinding = this.emitBuiltinBindingValue(zero, span);
    const conditionBlock = this.allocateBlock();
    const bodyBlock = this.allocateBlock();
    const loop = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const mark = this.emitTarget().length;
    this.pushBlockParent(loop);
    let condition: ValueId;
    this.pushBlock(conditionBlock);
    try {
      const index = this.emitBuiltinLoad(indexBinding, numberType, span, null);
      const limit = this.emitBuiltinLoad(lengthBinding, numberType, span, null);
      condition = this.emitOperandOp(SemanticOpKind.BINARY,
        new BinaryPayload(BinarySelector.NUMBER_LT, null, null), [index, limit], [numberType, numberType],
        span, DescBoolean.INSTANCE, ModuleLowerer.binaryPolicy(BinarySelector.NUMBER_LT), null);
    } finally { this.popBlock(); }
    this.pushBlock(bodyBlock);
    try {
      const index = this.emitBuiltinLoad(indexBinding, numberType, span, null);
      const currentSource = this.emitBuiltinLoad(sourceBinding, sourceType, span, null);
      if (skipMissing) {
        const present = this.emitOperandOp(SemanticOpKind.ARRAY_HAS,
          new ArrayHasPayload(currentSource, index), [currentSource, index], [sourceType, numberType], span,
          DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, null);
        this.pushBuiltinIf(present, span);
      }
      try {
        const element = this.emitOperandOp(SemanticOpKind.ARRAY_ELEMENT_GET,
          new ArrayElementGetPayload(currentSource, index), [currentSource, index], [sourceType, numberType],
          span, sourceType.element, FailurePolicyId.ARRAY_PRESENT_ELEMENT, null);
        this.registerDynamicMaterialization(element, this.producerOpId(element), sourceType.element);
        const currentMapper = this.emitBuiltinLoad(mapperBinding, mapperType, span, null);
        let mapped = this.emitDynamicInvocation(mapperType, currentMapper, [element, index, currentSource],
          [sourceType.element, numberType, sourceType], span, null);
        if (map) {
          this.emitBuiltinAppend(resultBinding, output as DescArray, mapped, span);
        } else {
          if (every) {
            mapped = this.emitOperandOp(SemanticOpKind.UNARY,
              new UnaryPayload(UnarySelector.BOOL_NOT, null), [mapped], [DescBoolean.INSTANCE], span,
              DescBoolean.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE, null);
          }
          const selected = this.allocateBlock();
          const branch = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
          const branchAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
          this.emit(this.buildOpWith(branch, SemanticOpKind.BRANCH,
            new BranchPayload(ControlSelector.IF, mapped, selected, null), null, null, [], [],
            FailurePolicyId.NO_DEAL_FAILURE, new SourceOrigin(this.sourceId, this.toSourceSpan(span),
              SourceOriginKind.SYNTHETIC, branchAnchor, this.currentParent())));
          this.pushBlockParent(branch);
          this.pushBlock(selected);
          try {
            if (filter) {
              this.emitBuiltinAppend(resultBinding, output as DescArray, element, span);
            } else {
              const result = booleanResult ? this.emitValueOp(SemanticOpKind.CONST,
                new ConstPayload(new ScalarBoolean(!every)), span, DescBoolean.INSTANCE,
                FailurePolicyId.NO_DEAL_FAILURE) : findIndex ? index : element;
              this.emitUserNullOp(SemanticOpKind.BINDING_STORE,
                new BindingStorePayload(resultBinding, 0, result), span, FailurePolicyId.NO_DEAL_FAILURE);
              const limit = this.emitBuiltinLoad(lengthBinding, numberType, span, null);
              this.emitUserNullOp(SemanticOpKind.BINDING_STORE,
                new BindingStorePayload(indexBinding, 0, limit), span, FailurePolicyId.NO_DEAL_FAILURE);
            }
          } finally { this.popBlock(); this.popBlockParent(); }
        }
      } finally {
        if (skipMissing) { this.popBlock(); this.popBlockParent(); }
      }
      const one = this.emitValueOp(SemanticOpKind.CONST, new ConstPayload(new ScalarNumber(1)), span,
        numberType, FailurePolicyId.NO_DEAL_FAILURE);
      const currentIndex = this.emitBuiltinLoad(indexBinding, numberType, span, null);
      const next = this.emitOperandOp(SemanticOpKind.BINARY,
        new BinaryPayload(BinarySelector.NUMBER_ADD, null, null), [currentIndex, one], [numberType, numberType],
        span, numberType, ModuleLowerer.binaryPolicy(BinarySelector.NUMBER_ADD), null);
      this.emitUserNullOp(SemanticOpKind.BINDING_STORE, new BindingStorePayload(indexBinding, 0, next),
        span, FailurePolicyId.NO_DEAL_FAILURE);
    } finally { this.popBlock(); this.popBlockParent(); }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    this.emitAt(mark, this.buildOpWith(loop, SemanticOpKind.LOOP,
      new LoopPayload(ControlSelector.WHILE, conditionBlock, condition, bodyBlock, null), null, null, [], [],
      FailurePolicyId.NO_DEAL_FAILURE, new SourceOrigin(this.sourceId, this.toSourceSpan(span),
        SourceOriginKind.SYNTHETIC, anchor, this.currentParent())));
    return this.emitBuiltinLoad(resultBinding, resultType, span, slot);
  }

  private pushBuiltinIf(condition: ValueId, span: Span): void {
    const body = this.allocateBlock();
    const branch = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    this.emit(this.buildOpWith(branch, SemanticOpKind.BRANCH,
      new BranchPayload(ControlSelector.IF, condition, body, null), null, null, [], [],
      FailurePolicyId.NO_DEAL_FAILURE, new SourceOrigin(this.sourceId, this.toSourceSpan(span),
        SourceOriginKind.SYNTHETIC, anchor, this.currentParent())));
    this.pushBlockParent(branch);
    this.pushBlock(body);
  }

  private emitBuiltinAppend(resultBinding: BindingId, output: DescArray, value: ValueId, span: Span): void {
    const chain = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chain);
    let children: OpId[];
    const numberType = this.valueDescriptorOf(TypeNumber.INSTANCE);
    try {
      const destination = this.emitBuiltinLoad(resultBinding, output, span, null);
      const index = this.emitChainChildOp(SemanticOpKind.ARRAY_LENGTH, new ArrayLengthPayload(destination),
        span, numberType, FailurePolicyId.NO_DEAL_FAILURE);
      const saved = this.emitBuiltinBindingValue(value, span);
      const stored = this.emitBuiltinLoad(saved, output.element, span, null);
      value = stored;
      children = this.emitBuiltinAppendCommit(destination, index, stored, output, span, chain);
    } finally { this.chainParents.pop(); }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    this.emit(this.buildOpWith(chain, SemanticOpKind.ASSIGN,
      new AssignPayload(AssignTargetKind.ARRAY_SLOT, children), value, output.element, [], [],
      FailurePolicyId.NO_DEAL_FAILURE, new SourceOrigin(this.sourceId, this.toSourceSpan(span),
        SourceOriginKind.SYNTHETIC, anchor, this.currentParent())));
  }

  // Shared checked append tail: from computes its callback inside the chain, map republishes it.
  private emitBuiltinAppendCommit(destination: ValueId, index: ValueId, value: ValueId,
                                  output: DescArray, span: Span, chain: OpId): OpId[] {
    const length = this.emitChainChildOp(SemanticOpKind.ARRAY_LENGTH, new ArrayLengthPayload(destination),
      span, DescNumber.INSTANCE, FailurePolicyId.NO_DEAL_FAILURE);
    const position = this.emitChainChildOp(SemanticOpKind.INDEX_NORMALIZE,
      new IndexNormalizePayload(IndexMode.ARRAY_WRITE, index, length), span, DescNumber.INSTANCE,
      FailurePolicyId.NO_DEAL_FAILURE);
    const boundary = this.emitNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.ARRAY_ELEMENT_ASSIGNMENT, output.element, value,
        new RuntimeValidation('runtime-validation')), span,
      FailurePolicyId.ARRAY_WRITE_BOUNDS_THEN_ELEMENT, SourceOriginKind.SYNTHETIC, chain);
    const commit = this.emitNullOp(SemanticOpKind.INDEX_WRITE,
      new IndexWritePayload(destination, position, value), span,
      FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.SYNTHETIC, chain);
    return [this.producerOpId(destination), this.producerOpId(index), this.producerOpId(value),
      this.producerOpId(length), this.producerOpId(position), boundary, commit];
  }

  private lowerArrayPush(call: CallExpr, member: MemberAccessExpr, array: TypeArray,
                         slot: ValueId | null): ValueId {
    const span = call.span;
    const descriptor = this.valueDescriptorOf(array);
    if (!(descriptor instanceof DescArray)) {
      throw new Error('array push receiver without an array descriptor (producer defect)');
    }
    const arrayDescriptor = descriptor as DescArray;
    const receiver = this.lowerOperand(member.obj, null);
    const argument = call.args[0];
    const original = this.lowerOperand(argument, null);
    const receiverBinding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    const valueBinding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
    const sourceDescriptor = this.valueDescriptorOf(this.checkedType(argument));
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(receiverBinding, this.currentBlock(), true,
        BindingCellKind.DIRECT, 0), span, FailurePolicyId.NO_DEAL_FAILURE);
    this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
      new BindingAllocPayload(valueBinding, this.currentBlock(), true,
        BindingCellKind.DIRECT, 0), span, FailurePolicyId.NO_DEAL_FAILURE);
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT,
      new BindingInitPayload(receiverBinding, 0, receiver), span,
      FailurePolicyId.NO_DEAL_FAILURE);
    this.emitUserNullOp(SemanticOpKind.BINDING_INIT,
      new BindingInitPayload(valueBinding, 0, original), span,
      FailurePolicyId.NO_DEAL_FAILURE);
    const chain = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const children: OpId[] = [];
    let container: ValueId;
    let value: ValueId;
    this.chainParents.push(chain);
    try {
      container = this.emitBuiltinLoad(receiverBinding, descriptor, span, null);
      children.push(this.producerOpId(container));
      const index = this.emitChainChildOp(SemanticOpKind.ARRAY_LENGTH,
        new ArrayLengthPayload(container), span,
        ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE);
      children.push(this.producerOpId(index));
      value = this.emitBuiltinLoad(valueBinding, sourceDescriptor, argument.span, null);
      children.push(this.producerOpId(value));
      const length = this.emitChainChildOp(SemanticOpKind.ARRAY_LENGTH,
        new ArrayLengthPayload(container), span,
        ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE);
      children.push(this.producerOpId(length));
      const position = this.emitChainChildOp(SemanticOpKind.INDEX_NORMALIZE,
        new IndexNormalizePayload(IndexMode.ARRAY_WRITE, index, length), span,
        ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE);
      children.push(this.producerOpId(position));
      children.push(this.emitNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.ARRAY_ELEMENT_ASSIGNMENT,
          arrayDescriptor.element, value, new RuntimeValidation('runtime-validation')),
        span, FailurePolicyId.ARRAY_WRITE_BOUNDS_THEN_ELEMENT,
        SourceOriginKind.SYNTHETIC, chain));
      children.push(this.emitNullOp(SemanticOpKind.INDEX_WRITE,
        new IndexWritePayload(container, position, value), span,
        FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.SYNTHETIC, chain));
    } finally {
      this.chainParents.pop();
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    this.emit(this.buildOpWith(chain, SemanticOpKind.ASSIGN,
      new AssignPayload(AssignTargetKind.ARRAY_SLOT, children), value,
      sourceDescriptor, [], [], FailurePolicyId.NO_DEAL_FAILURE,
      new SourceOrigin(this.sourceId, this.toSourceSpan(span),
        SourceOriginKind.SYNTHETIC, anchor, this.currentParent())));
    return this.emitValueOpSlot(SemanticOpKind.ARRAY_LENGTH,
      new ArrayLengthPayload(container), span,
      ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
      FailurePolicyId.NO_DEAL_FAILURE, slot);
  }

  private lowerIntrinsicOperand(expr: ExpressionNode): ValueId {
    return this.lowerOperand(expr, null);
  }

  private emitStdlibAlgorithm(entry: StdlibCatalogEntry, args: ValueId[], span: Span,
                              slot: ValueId | null): ValueId {
    const functionId = entry.function;
    const parameterDescriptors = entry.parameterDescriptors;
    if (args.length !== parameterDescriptors.length) {
      throw new Error('stdlib call ' + functionId + ' (' + entry.modulePath + '.'
        + entry.exportName + ') with ' + args.length + ' arguments for '
        + parameterDescriptors.length + ' declared parameters');
    }
    const resultType = entry.returnDescriptor;
    const result = slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, SemanticOpKind.STDLIB_CALL,
      new StdlibCallPayload(functionId, args, SemanticCapability.STDLIB_SEMANTICS),
      result, resultType, args, parameterDescriptors,
      ModuleLowerer.stdlibPolicy(functionId), origin));
    for (let i = 0; i < args.length; i++) {
      this.emitChildBoundary(BoundaryKind.STDLIB_PARAMETER, parameterDescriptors[i],
        args[i], span, opId);
    }
    this.emitChildBoundary(BoundaryKind.STDLIB_RETURN, resultType, result, span, opId);
    return result;
  }

  private static stdlibPolicy(functionId: StdlibFunctionId): FailurePolicyId {
    if (functionId === StdlibFunctionId.CONSOLE_LOG || functionId === StdlibFunctionId.CONSOLE_ERROR) {
      return FailurePolicyId.INFRASTRUCTURE_ONLY;
    }
    if (functionId === StdlibFunctionId.JSON_PARSE) {
      return FailurePolicyId.JSON_PARSE_SYNTAX;
    }
    if (functionId === StdlibFunctionId.JSON_STRINGIFY) {
      return FailurePolicyId.JSON_TO_ERROR;
    }
    if (functionId === StdlibFunctionId.NUMBER_TO_FIXED) {
      return FailurePolicyId.NUMBER_FIXED_DIGITS;
    }
    return FailurePolicyId.NO_DEAL_FAILURE;
  }

  private chainChildOp(value: ValueId): OpId {
    let opId = this.producerOpId(value);
    const enclosing = this.blockStack[this.blockStack.length - 1];
    for (let steps = 0; steps < this.opBlocks.size; steps++) {
      const block = this.opBlocks.get(opId);
      if (block === undefined || block === enclosing) {
        return opId;
      }
      const owner = this.blockOwners.get(block);
      if (owner === undefined) {
        return opId;
      }
      opId = owner;
    }
    throw new Error('the chain child value ' + value
      + ' has no enclosing structure op inside the emitting block (producer defect)');
  }

  private lowerVariableAssign(assignment: AssignmentExpr, target: IdentifierExpr,
                              slot: ValueId | null): ValueId {
    let frame: ForEachFrame | null = null;
    for (let i = 0; i < this.frames.length; i++) {
      if (this.frames[i].name === target.name) {
        frame = this.frames[i];
        break;
      }
    }
    const site = this.bindingSiteOf(target.name);
    let binding: BindingId;
    let generation: number;
    if (frame !== null) {
      binding = frame.binding;
      generation = frame.generation;
    } else if (site !== null) {
      binding = site.binding;
      generation = site.generation;
    } else {
      const symbol = this.checks.symbolTable.resolve(target.name);
      if (symbol instanceof VariableSymbol) {
        let existing = this.variableBindings.get(symbol);
        if (existing === undefined) {
          existing = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
          this.variableBindings.set(symbol, existing);
        }
        binding = existing;
        generation = 0;
      } else {
        throw new Error("assignment target '" + target.name
          + "' is not a variable binding in this stage's window");
      }
    }
    return this.emitVariableAssignChain(assignment, target, binding, generation, slot);
  }

  private emitVariableAssignChain(assignment: AssignmentExpr, target: IdentifierExpr,
                                  binding: BindingId, generation: number,
                                  slot: ValueId | null): ValueId {
    const targetType = this.checkedType(target);
    const targetDescriptor = ContainerPayloadDescriptors.resultDescriptorOf(targetType);
    const sourceType = this.checkedType(assignment.value);
    if (targetType instanceof TypeFunc && sourceType instanceof TypeFunc
        && !Types.equals(targetType, sourceType) && Types.isAssignableFunc(sourceType, targetType)) {
      return this.emitAdaptedVariableAssignChain(assignment, target, binding, generation,
        this.valueDescriptorOf(sourceType) as DescFunc, targetDescriptor as DescFunc);
    }
    const chainOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chainOpId);
    let value: ValueId;
    let valueOp: OpId;
    let boundaryOp: OpId;
    let commitOp: OpId;
    try {
      value = this.lowerExpressionCore(assignment.value, slot);
      valueOp = this.chainChildOp(value);
      const boundaryPolicy = targetDescriptor instanceof DescFunc
        ? FailurePolicyId.FUNCTION_SIGNATURE : FailurePolicyId.TYPE_DESCRIPTOR;
      boundaryOp = this.emitNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.VARIABLE_ASSIGNMENT, targetDescriptor, value,
          new RuntimeValidation('runtime-validation')),
        target.span, boundaryPolicy, SourceOriginKind.SYNTHETIC, chainOpId);
      commitOp = this.emitNullOp(SemanticOpKind.BINDING_STORE,
        new BindingStorePayload(binding, generation, value),
        target.span, FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.SYNTHETIC, chainOpId);
    } finally {
      this.chainParents.pop();
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(assignment.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(chainOpId, SemanticOpKind.ASSIGN,
      new AssignPayload(AssignTargetKind.VARIABLE, [valueOp, boundaryOp, commitOp]),
      value, this.valueDescriptorOf(this.checkedType(assignment)), [], [],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    return value;
  }

  private emitAdaptedVariableAssignChain(assignment: AssignmentExpr, target: IdentifierExpr,
                                         binding: BindingId, generation: number,
                                         sourceType: DescFunc, targetType: DescFunc): ValueId {
    const chain = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chain);
    let original: ValueId;
    let children: OpId[];
    try {
      original = this.lowerExpressionCore(assignment.value, null);
      const sourceOp = this.producerOpId(original);
      const adapted = this.emitFunctionAdapt(new AdaptValueRef(original), sourceType, targetType,
        assignment.value.span);
      const adapterOp = this.producerOpId(adapted);
      const boundary = this.emitNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.VARIABLE_ASSIGNMENT, targetType, adapted,
          new RuntimeValidation('runtime-validation')), target.span, FailurePolicyId.FUNCTION_SIGNATURE,
        SourceOriginKind.SYNTHETIC, chain);
      const commit = this.emitNullOp(SemanticOpKind.BINDING_STORE,
        new BindingStorePayload(binding, generation, adapted), target.span, FailurePolicyId.NO_DEAL_FAILURE,
        SourceOriginKind.SYNTHETIC, chain);
      children = [sourceOp, adapterOp, boundary, commit];
    } finally { this.chainParents.pop(); }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    this.emit(this.buildOpWith(chain, SemanticOpKind.ASSIGN,
      new AssignPayload(AssignTargetKind.VARIABLE, children), original, sourceType, [], [],
      FailurePolicyId.NO_DEAL_FAILURE, new SourceOrigin(this.sourceId, this.toSourceSpan(assignment.span),
        SourceOriginKind.USER, anchor, this.currentParent())));
    return original;
  }

  private lowerCompoundAssignment(assignment: AssignmentExpr, slot: ValueId | null): ValueId {
    const target = assignment.target;
    const readType = this.checks.assignmentReads.get(assignment);
    if (readType === undefined) {
      throw new Error('compound assignment without its checked read type');
    }
    const saved: Map<ExpressionNode, BindingId> = new Map<ExpressionNode, BindingId>();
    const previous: Map<ExpressionNode, BindingId> = new Map<ExpressionNode, BindingId>();
    try {
      if (target instanceof MemberAccessExpr) {
        const receiver = this.lowerOperand(target.obj, null);
        saved.set(target.obj, this.emitBuiltinBindingValue(receiver, target.obj.span));
      } else if (target instanceof IndexExpr) {
        const receiver = this.lowerOperand(target.array, null);
        saved.set(target.array, this.emitBuiltinBindingValue(receiver, target.array.span));
        const key = this.lowerOperand(target.index, null);
        saved.set(target.index, this.emitBuiltinBindingValue(key, target.index.span));
      }
      saved.forEach((binding: BindingId, expression: ExpressionNode): void => {
        const prior = this.optionalValues.get(expression);
        if (prior !== undefined) {
          previous.set(expression, prior);
        }
        this.optionalValues.set(expression, binding);
      });
      try {
        this.syntheticTypes.set(target, readType);
        const old = this.lowerOperand(target, null);
        this.syntheticTypes.delete(target);
        const oldBinding = this.emitBuiltinBinding(old,
          this.valueDescriptorOf(readType), target.span);
        const oldExpr = new IdentifierExpr(target.span, '<compound-read>');
        this.syntheticTypes.set(oldExpr, readType);
        this.optionalValues.set(oldExpr, oldBinding);
        const binary = new BinaryExpr(assignment.span, oldExpr,
          assignment.operator.binary as BinaryOp, assignment.value);
        this.syntheticTypes.set(binary, readType);
        const store = new AssignmentExpr(assignment.span, target, binary);
        this.syntheticTypes.set(store, readType);
        try {
          const updated = this.lowerAssignment(store,
            assignment.operator.postfix() ? null : slot);
          return assignment.operator.postfix()
            ? this.emitBuiltinLoad(oldBinding, this.valueDescriptorOf(readType),
              assignment.span, slot)
            : updated;
        } finally {
          this.syntheticTypes.delete(store);
          this.syntheticTypes.delete(binary);
          this.syntheticTypes.delete(oldExpr);
          this.optionalValues.delete(oldExpr);
        }
      } finally {
        this.syntheticTypes.delete(target);
        saved.forEach((binding: BindingId, expression: ExpressionNode): void => {
          const prior = previous.get(expression);
          if (prior !== undefined) {
            this.optionalValues.set(expression, prior);
          } else {
            this.optionalValues.delete(expression);
          }
        });
      }
    } finally {
      this.syntheticTypes.delete(target);
    }
  }

  private lowerAssignment(assignment: AssignmentExpr, slot: ValueId | null): ValueId {
    if (assignment === null) {
      throw new Error('assignment must not be null');
    }
    if (assignment.operator !== AssignmentOperator.ASSIGN) {
      return this.lowerCompoundAssignment(assignment, slot);
    }
    const target = assignment.target;
    if (target instanceof IdentifierExpr) {
      return this.lowerVariableAssign(assignment, target as IdentifierExpr, slot);
    }
    if (target instanceof MemberAccessExpr) {
      const objectType = this.checkedType((target as MemberAccessExpr).obj);
      if (objectType instanceof TypeTable) {
        return this.lowerTableMemberAssign(assignment, target as MemberAccessExpr, slot);
      }
      if (objectType instanceof TypeClass) {
        return this.lowerClassFieldAssign(assignment, target as MemberAccessExpr,
          objectType as TypeClass, slot);
      }
      throw new Error('assignment target \'' + (target as MemberAccessExpr).field
        + '\' on a non-table receiver shape (no closed chain shape)');
    }
    if (target instanceof IndexExpr) {
      const containerType = this.checkedType((target as IndexExpr).array);
      if (containerType instanceof TypeTable) {
        return this.lowerTableIndexAssign(assignment, target as IndexExpr, slot);
      }
      if (containerType instanceof TypeArray) {
        return this.lowerArrayIndexAssign(assignment, target as IndexExpr,
          containerType as TypeArray, slot);
      }
      throw new Error('assignment target index on a non-table container (no closed chain shape)');
    }
    throw new Error('assignment target chain outside the ported window (table/index/class arms)');
  }

  private lowerClassFieldAssign(assignment: AssignmentExpr, access: MemberAccessExpr,
                                classType: TypeClass, slot: ValueId | null): ValueId {
    const classId = new ClassId(DescriptorService.semanticModulePath(classType.identity),
      classType.name);
    const fieldDescriptor = ContainerPayloadDescriptors.resultDescriptorOf(
      this.checkedType(access));
    const layout = this.fieldLayoutOfClass(classId);
    if (layout === null) {
      throw new Error('class field write \'' + access.field + '\' on ' + classId
        + ' without a resolvable provider layout');
    }
    let declaredDescriptor: RuntimeDescriptor | null = null;
    for (let i = 0; i < layout.fields.length; i++) {
      if (layout.fields[i].name === access.field) {
        declaredDescriptor = layout.fields[i].descriptor;
        break;
      }
    }
    if (declaredDescriptor === null) {
      throw new Error('class field write \'' + access.field + '\' on ' + classId
        + ' names an undeclared field');
    }
    const classDescriptor = DescriptorService.describe(classType);
    const chainOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chainOpId);
    let value: ValueId;
    let containerOp: OpId;
    let valueOp: OpId;
    let commitOp: OpId;
    let originalRhs: ValueId;
    let rhsOp: OpId | null = null;
    let adapterOp: OpId | null = null;
    try {
      const container = this.lowerOperand(access.obj, null);
      containerOp = this.chainChildOp(container);
      originalRhs = this.lowerExpressionCore(assignment.value, slot);
      const sourceType = this.checkedType(assignment.value);
      const targetType = this.checkedType(access);
      if (this.classCore && (this.shapeMapAnalysis || this.fullProgram)
          && declaredDescriptor instanceof DescFunc && sourceType instanceof TypeFunc
          && targetType instanceof TypeFunc && !Types.equals(sourceType, targetType)
          && Types.isAssignableFunc(sourceType, targetType)) {
        const source = ContainerPayloadDescriptors.resultDescriptorOf(sourceType) as DescFunc;
        value = this.emitFunctionAdapt(new AdaptValueRef(originalRhs), source,
          declaredDescriptor, assignment.value.span);
        adapterOp = this.chainChildOp(value);
        rhsOp = this.chainChildOp(originalRhs);
      } else {
        value = originalRhs;
      }
      valueOp = this.chainChildOp(value);
      commitOp = this.emitNullOp(SemanticOpKind.FIELD_WRITE,
        new FieldWritePayload(container, classId, access.field, value, null),
        access.span, FailurePolicyId.NO_DEAL_FAILURE,
        SourceOriginKind.SYNTHETIC, chainOpId);
      this.emitNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.UNTYPED_CLASS_INPUT, classDescriptor, container,
          new RuntimeValidation('runtime-validation')),
        access.span, ModuleLowerer.descriptorKindPolicy(classDescriptor),
        SourceOriginKind.SYNTHETIC, commitOp);
      this.emitNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.CLASS_FIELD_ASSIGNMENT,
          declaredDescriptor as RuntimeDescriptor, value,
          new RuntimeValidation('runtime-validation')),
        access.span, ModuleLowerer.descriptorKindPolicy(declaredDescriptor as RuntimeDescriptor),
        SourceOriginKind.SYNTHETIC, commitOp);
    } finally {
      this.chainParents.pop();
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(assignment.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(chainOpId, SemanticOpKind.ASSIGN,
      new AssignPayload(AssignTargetKind.CLASS_FIELD, adapterOp !== null && rhsOp !== null
        ? [containerOp, rhsOp, adapterOp, commitOp] : [containerOp, valueOp, commitOp]),
      originalRhs, this.valueDescriptorOf(this.checkedType(assignment)), [], [],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    return originalRhs;
  }

  private lowerArrayIndexAssign(assignment: AssignmentExpr, index: IndexExpr,
                                arrayType: TypeArray, slot: ValueId | null): ValueId {
    const elementDescriptor = this.containerElementDescriptor(arrayType.element);
    const chainOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chainOpId);
    let value: ValueId;
    let containerOp: OpId;
    let keyOp: OpId;
    let valueOp: OpId;
    let lengthOp: OpId;
    let normalizeOp: OpId;
    let boundaryOp: OpId;
    let commitOp: OpId;
    let originalRhs: ValueId;
    let rhsOp: OpId | null = null;
    let adapterOp: OpId | null = null;
    try {
      const container = this.lowerOperand(index.array, null);
      containerOp = this.chainChildOp(container);
      const key = this.lowerOperand(index.index, null);
      keyOp = this.chainChildOp(key);
      originalRhs = this.lowerExpressionCore(assignment.value, slot);
      const sourceType = this.checkedType(assignment.value);
      const targetType = arrayType.element;
      if ((this.shapeMapAnalysis || this.fullProgram) && elementDescriptor instanceof DescFunc
          && sourceType instanceof TypeFunc && targetType instanceof TypeFunc
          && !Types.equals(sourceType, targetType)
          && Types.isAssignableFunc(sourceType, targetType)) {
        const source = ContainerPayloadDescriptors.resultDescriptorOf(sourceType) as DescFunc;
        value = this.emitFunctionAdapt(new AdaptValueRef(originalRhs), source,
          elementDescriptor, assignment.value.span);
        adapterOp = this.chainChildOp(value);
        rhsOp = this.chainChildOp(originalRhs);
      } else {
        value = originalRhs;
      }
      valueOp = this.chainChildOp(value);
      const length = this.emitChainChildOp(SemanticOpKind.ARRAY_LENGTH,
        new ArrayLengthPayload(container), index.span,
        ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE);
      lengthOp = this.producerOpId(length);
      const normalizedSlot = this.emitChainChildOp(SemanticOpKind.INDEX_NORMALIZE,
        new IndexNormalizePayload(IndexMode.ARRAY_WRITE, key, length),
        index.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE);
      normalizeOp = this.producerOpId(normalizedSlot);
      boundaryOp = this.emitNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.ARRAY_ELEMENT_ASSIGNMENT, elementDescriptor, value,
          new RuntimeValidation('runtime-validation')),
        index.span, FailurePolicyId.ARRAY_WRITE_BOUNDS_THEN_ELEMENT,
        SourceOriginKind.SYNTHETIC, chainOpId);
      commitOp = this.emitNullOp(SemanticOpKind.INDEX_WRITE,
        new IndexWritePayload(container, normalizedSlot, value),
        index.span, FailurePolicyId.NO_DEAL_FAILURE,
        SourceOriginKind.SYNTHETIC, chainOpId);
    } finally {
      this.chainParents.pop();
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(assignment.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(chainOpId, SemanticOpKind.ASSIGN,
      new AssignPayload(AssignTargetKind.ARRAY_SLOT, adapterOp !== null && rhsOp !== null
        ? [containerOp, keyOp, rhsOp, adapterOp, lengthOp, normalizeOp, boundaryOp, commitOp]
        : [containerOp, keyOp, valueOp, lengthOp, normalizeOp, boundaryOp, commitOp]),
      originalRhs, this.valueDescriptorOf(this.checkedType(assignment)), [], [],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    return originalRhs;
  }

  private lowerTableMemberAssign(assignment: AssignmentExpr, access: MemberAccessExpr,
                                 slot: ValueId | null): ValueId {
    const chainOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chainOpId);
    let value: ValueId;
    let containerOp: OpId;
    let valueOp: OpId;
    let commitOp: OpId;
    try {
      const container = this.lowerOperand(access.obj, null);
      containerOp = this.chainChildOp(container);
      value = this.lowerExpressionCore(assignment.value, slot);
      valueOp = this.chainChildOp(value);
      commitOp = this.emitNullOp(SemanticOpKind.MEMBER_WRITE,
        new MemberWritePayload(container, access.field, value),
        access.span, FailurePolicyId.NO_DEAL_FAILURE,
        SourceOriginKind.SYNTHETIC, chainOpId);
    } finally {
      this.chainParents.pop();
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(assignment.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(chainOpId, SemanticOpKind.ASSIGN,
      new AssignPayload(AssignTargetKind.TABLE_SLOT, [containerOp, valueOp, commitOp]),
      value, this.valueDescriptorOf(this.checkedType(assignment)), [], [],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    return value;
  }

  private lowerDelete(statement: DeleteStatement): void {
    const target = statement.target;
    if (target instanceof OptionalChainExpr) {
      this.lowerOptionalChain(target, null, true);
      return;
    }
    if (target instanceof MemberAccessExpr) {
      const objectType = this.checkedType((target as MemberAccessExpr).obj);
      if (objectType instanceof TypeTable) {
        this.lowerTableMemberDelete(statement, target as MemberAccessExpr);
        return;
      }
      if (objectType instanceof TypeClass) {
        this.lowerClassFieldDelete(statement, target as MemberAccessExpr,
          objectType as TypeClass);
        return;
      }
      throw new Error('delete target \'' + (target as MemberAccessExpr).field + '\' on '
        + 'an unsupported receiver (no closed delete shape)');
    }
    if (target instanceof IndexExpr) {
      const containerType = this.checkedType((target as IndexExpr).array);
      if (containerType instanceof TypeTable) {
        this.lowerTableIndexDelete(statement, target as IndexExpr);
        return;
      }
      if (containerType instanceof TypeArray) {
        this.lowerArrayIndexDelete(statement, target as IndexExpr,
          containerType as TypeArray);
        return;
      }
      throw new Error('delete target index on an unsupported container (no closed delete '
        + 'shape)');
    }
    throw new Error('delete target outside the closed delete shapes (no closed delete '
      + 'shape)');
  }

  private lowerTableMemberDelete(statement: DeleteStatement, access: MemberAccessExpr): void {
    const chainOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chainOpId);
    let containerOp: OpId;
    let commitOp: OpId;
    try {
      const container = this.lowerOperand(access.obj, null);
      containerOp = this.chainChildOp(container);
      commitOp = this.emitNullOp(SemanticOpKind.MEMBER_DELETE,
        new MemberDeletePayload(container, access.field),
        access.span, FailurePolicyId.NO_DEAL_FAILURE,
        SourceOriginKind.SYNTHETIC, chainOpId);
    } finally {
      this.chainParents.pop();
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(statement.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(chainOpId, SemanticOpKind.DELETE,
      new DeletePayload(DeleteTargetKind.TABLE_SLOT, [containerOp, commitOp]),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
  }

  private lowerTableIndexDelete(statement: DeleteStatement, index: IndexExpr): void {
    if (!(this.checkedType(index.index) instanceof TypeString)) {
      throw new Error('table index delete key of non-string checked type (producer defect)');
    }
    const chainOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chainOpId);
    let containerOp: OpId;
    let keyOp: OpId;
    let normalizeOp: OpId;
    let commitOp: OpId;
    try {
      const container = this.lowerOperand(index.array, null);
      containerOp = this.chainChildOp(container);
      const key = this.lowerOperand(index.index, null);
      keyOp = this.chainChildOp(key);
      const normalizedSlot = this.emitChainChildOp(SemanticOpKind.INDEX_NORMALIZE,
        new IndexNormalizePayload(IndexMode.TABLE_WRITE, key, key),
        index.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeString.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE);
      normalizeOp = this.producerOpId(normalizedSlot);
      commitOp = this.emitNullOp(SemanticOpKind.INDEX_DELETE,
        new IndexDeletePayload(container, normalizedSlot),
        index.span, FailurePolicyId.NO_DEAL_FAILURE,
        SourceOriginKind.SYNTHETIC, chainOpId);
    } finally {
      this.chainParents.pop();
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(statement.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(chainOpId, SemanticOpKind.DELETE,
      new DeletePayload(DeleteTargetKind.TABLE_SLOT,
        [containerOp, keyOp, normalizeOp, commitOp]),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
  }

  private lowerArrayIndexDelete(statement: DeleteStatement, index: IndexExpr,
                                arrayType: TypeArray): void {
    const elementDescriptor = this.containerElementDescriptor(arrayType.element);
    const chainOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chainOpId);
    let containerOp: OpId;
    let keyOp: OpId;
    let lengthOp: OpId;
    let normalizeOp: OpId;
    let boundaryOp: OpId;
    let commitOp: OpId;
    try {
      const container = this.lowerOperand(index.array, null);
      containerOp = this.chainChildOp(container);
      const key = this.lowerOperand(index.index, null);
      keyOp = this.chainChildOp(key);
      const length = this.emitChainChildOp(SemanticOpKind.ARRAY_LENGTH,
        new ArrayLengthPayload(container), index.span,
        ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE);
      lengthOp = this.producerOpId(length);
      const normalizedSlot = this.emitChainChildOp(SemanticOpKind.INDEX_NORMALIZE,
        new IndexNormalizePayload(IndexMode.ARRAY_WRITE, key, length),
        index.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeNumber.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE);
      normalizeOp = this.producerOpId(normalizedSlot);
      boundaryOp = this.emitNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.ARRAY_ELEMENT_DELETE, elementDescriptor,
          normalizedSlot, new RuntimeValidation('runtime-validation')),
        index.span, FailurePolicyId.ARRAY_DELETE_BOUNDS,
        SourceOriginKind.SYNTHETIC, chainOpId);
      commitOp = this.emitNullOp(SemanticOpKind.INDEX_DELETE,
        new IndexDeletePayload(container, normalizedSlot),
        index.span, FailurePolicyId.NO_DEAL_FAILURE,
        SourceOriginKind.SYNTHETIC, chainOpId);
    } finally {
      this.chainParents.pop();
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(statement.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(chainOpId, SemanticOpKind.DELETE,
      new DeletePayload(DeleteTargetKind.ARRAY_SLOT,
        [containerOp, keyOp, lengthOp, normalizeOp, boundaryOp, commitOp]),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
  }

  private lowerClassFieldDelete(statement: DeleteStatement, access: MemberAccessExpr,
                                classType: TypeClass): void {
    const classId = new ClassId(DescriptorService.semanticModulePath(classType.identity),
      classType.name);
    const classDescriptor = DescriptorService.describe(classType);
    const chainOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chainOpId);
    let containerOp: OpId;
    let commitOp: OpId;
    try {
      const container = this.lowerOperand(access.obj, null);
      containerOp = this.chainChildOp(container);
      commitOp = this.emitNullOp(SemanticOpKind.FIELD_DELETE,
        new FieldDeletePayload(container, classId, access.field, null),
        access.span, FailurePolicyId.NO_DEAL_FAILURE,
        SourceOriginKind.SYNTHETIC, chainOpId);
      this.emitNullOp(SemanticOpKind.BOUNDARY,
        new BoundaryPayload(BoundaryKind.UNTYPED_CLASS_INPUT, classDescriptor, container,
          new RuntimeValidation('runtime-validation')),
        access.span, ModuleLowerer.descriptorKindPolicy(classDescriptor),
        SourceOriginKind.SYNTHETIC, commitOp);
    } finally {
      this.chainParents.pop();
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(statement.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(chainOpId, SemanticOpKind.DELETE,
      new DeletePayload(DeleteTargetKind.CLASS_FIELD, [containerOp, commitOp]),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
  }

  private lowerReturn(statement: ReturnStatement): void {
    const context = this.functionStack[this.functionStack.length - 1];
    if (context === undefined) {
      throw new Error('return statement outside a function body');
    }
    let value: ValueId;
    if (statement.expr !== null) {
      const expr = statement.expr;
      if (this.checkedType(expr) instanceof TypeNever) {
        const completion = this.lowerExpressionCore(expr, null);
        this.emitNullOp(SemanticOpKind.UNREACHABLE, new UnreachablePayload(completion),
          statement.span, FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.SYNTHETIC, this.currentParent());
        this.terminateBlock();
        return;
      }
      value = this.lowerExpressionCore(expr, null);
    } else {
      if (!(context.signature.returnType instanceof DescVoid)) {
        throw new Error('bare return requires a void result');
      }
      value = this.emitOperandOp(SemanticOpKind.CONST,
        new ConstPayload(ScalarUndefined.INSTANCE), [], [],
        statement.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeUndefined.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE, null);
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const returnOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(statement.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.ensureReturnBoundary(context, value, statement.span, returnOpId);
    this.emit(this.buildOpWith(returnOpId, SemanticOpKind.RETURN,
      new ReturnPayload(value, context.functionId, context.invocationOpId(),
        context.returnBoundaryOpId),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    this.terminateBlock();
  }

  private lowerBindingForOf(statement: ForOfStatement): void {
    const iterableType = this.checkedType(statement.iterable);
    let mode: IterationMode = IterationMode.STRING_SCALARS;
    if (iterableType instanceof TypeArray) {
      mode = IterationMode.ARRAY_VALUES;
      this.containerElementDescriptor((iterableType as TypeArray).element);
    } else if (!(iterableType instanceof TypeString)) {
      throw new Error('for-of over a non-string, non-array iterable '
        + '(this stage lowers string and array iterables only)');
    }
    const bodyBlock = this.allocateBlock();
    const iterable = this.lowerOperand(statement.iterable, null);
    const frame = this.openForEachScope(statement.varName);
    this.openForEachBindingFrame(statement.varName, frame, bodyBlock);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(statement.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, SemanticOpKind.FOR_EACH,
      new ForEachPayload(mode, iterable,
        frame.binding, frame.generation, bodyBlock),
      null, null, [], [], FailurePolicyId.TYPE_DESCRIPTOR, origin));
    this.pushBlockParent(opId);
    this.pushBlock(bodyBlock);
    this.pushLoopTarget(opId);
    this.checkerScopeNodes.push(statement.body);
    try {
      this.lowerFullStatements(statement.body.statements, false);
    } finally {
      this.checkerScopeNodes.pop();
      this.popLoopTarget();
      this.popBlock();
      this.popBlockParent();
      this.closeForEachBindingFrame();
      this.closeForEachScope();
    }
  }

  private openForEachBindingFrame(name: string, frame: ForEachFrame,
                                  bodyBlock: BlockId): void {
    if (!this.closureCore) {
      return;
    }
    this.pushBindingFrame();
    const iteration = new BindingCoreIncarnation(frame.generation, bodyBlock,
      BindingCellKind.SHARED_CELL, false, BindingProducer.FOR_EACH, true);
    this.registerBinding(name, frame.binding, iteration);
  }

  private closeForEachBindingFrame(): void {
    if (!this.closureCore) {
      return;
    }
    this.popBindingFrame();
  }

  private emitChainChildOp(kind: SemanticOpKind, payload: KindPayload, span: Span,
                           resultType: RuntimeDescriptor, policy: FailurePolicyId): ValueId {
    const parent = this.chainParents.length > 0
      ? this.chainParents[this.chainParents.length - 1] : null;
    if (parent === null) {
      throw new Error('chain child emission outside an address chain (producer defect)');
    }
    const value = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.SYNTHETIC, anchor, parent);
    this.emit(this.buildOpWith(opId, kind, payload, value, resultType, [], [],
      policy, origin));
    return value;
  }

  private lowerTableIndexAssign(assignment: AssignmentExpr, index: IndexExpr,
                                slot: ValueId | null): ValueId {
    if (!(this.checkedType(index.index) instanceof TypeString)) {
      throw new Error('table index assignment key of non-string checked type (producer defect)');
    }
    const chainOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    this.chainParents.push(chainOpId);
    let value: ValueId;
    let containerOp: OpId;
    let keyOp: OpId;
    let valueOp: OpId;
    let normalizeOp: OpId;
    let commitOp: OpId;
    try {
      const container = this.lowerOperand(index.array, null);
      containerOp = this.chainChildOp(container);
      const key = this.lowerOperand(index.index, null);
      keyOp = this.chainChildOp(key);
      value = this.lowerExpressionCore(assignment.value, slot);
      valueOp = this.chainChildOp(value);
      const normalizedSlot = this.emitChainChildOp(SemanticOpKind.INDEX_NORMALIZE,
        new IndexNormalizePayload(IndexMode.TABLE_WRITE, key, key),
        index.span, ContainerPayloadDescriptors.resultDescriptorOf(TypeString.INSTANCE),
        FailurePolicyId.NO_DEAL_FAILURE);
      normalizeOp = this.producerOpId(normalizedSlot);
      commitOp = this.emitNullOp(SemanticOpKind.INDEX_WRITE,
        new IndexWritePayload(container, normalizedSlot, value),
        index.span, FailurePolicyId.NO_DEAL_FAILURE,
        SourceOriginKind.SYNTHETIC, chainOpId);
    } finally {
      this.chainParents.pop();
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(assignment.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(chainOpId, SemanticOpKind.ASSIGN,
      new AssignPayload(AssignTargetKind.TABLE_SLOT,
        [containerOp, keyOp, valueOp, normalizeOp, commitOp]),
      value, this.valueDescriptorOf(this.checkedType(assignment)), [], [],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    return value;
  }

  private lowerStatements(statements: StatementNode[]): void {
    for (let i = 0; i < statements.length; i++) {
      const statement = statements[i];
      if (statement instanceof VariableDeclaration) {
        this.lowerBindingVarDecl(statement as VariableDeclaration);
        continue;
      }
      if (statement instanceof ReturnStatement) {
        this.lowerReturn(statement as ReturnStatement);
        continue;
      }
      if (statement instanceof ForOfStatement) {
        this.lowerBindingForOf(statement as ForOfStatement);
        continue;
      }
      if (statement instanceof DeleteStatement) {
        this.lowerDelete(statement as DeleteStatement);
        continue;
      }
      if (statement instanceof Block) {
        this.checkerScopeNodes.push(statement);
        this.lowerFullStatements((statement as Block).statements, false);
        this.checkerScopeNodes.pop();
        continue;
      }
      if (statement instanceof IfStatement) {
        this.lowerIfStatement(statement as IfStatement);
        continue;
      }
      if (statement instanceof ForStatement) {
        this.lowerForStatement(statement as ForStatement);
        continue;
      }
      if (statement instanceof WhileStatement) {
        this.lowerWhileStatement(statement as WhileStatement);
        continue;
      }
      if (statement instanceof TryStatement) {
        this.lowerTryCatch(statement as TryStatement);
        continue;
      }
      if (statement instanceof ThrowStatement) {
        this.lowerThrow(statement as ThrowStatement);
        continue;
      }
      if (statement instanceof BreakStatement) {
        this.lowerBreak(statement as BreakStatement);
        continue;
      }
      if (statement instanceof ContinueStatement) {
        this.lowerContinue(statement as ContinueStatement);
        continue;
      }
      if (statement instanceof ExpressionStatement) {
        this.lowerDiscard(statement as ExpressionStatement);
        continue;
      }
      throw new Error('statement construct outside the ported walker window: '
        + (statement.constructor !== undefined && statement.constructor.name !== undefined
          ? statement.constructor.name : '?') + ' statement');
    }
  }

  private registerDeclaredBody(identity: FunctionAllocationIdentity, functionId: FunctionId,
                               bodyBlock: BlockId): void {
    const previous = this.registry.registrationOf(identity);
    if (previous === null) {
      this.registry.registerClosure(identity, functionId, bodyBlock);
      return;
    }
    if (!(previous instanceof LoweredBodyBinding)
        || (previous as LoweredBodyBinding).functionId !== functionId
        || (previous as LoweredBodyBinding).blockId !== bodyBlock) {
      throw new Error('the declared body\'s allocation identity ' + identity
        + ' carries a different function-binding registration (' + previous + ') than the '
        + 'declared body (producer defect)');
    }
  }

  private lowerParameterBindings(bodyBlock: BlockId, params: Parameter[]): void {
    for (let i = 0; i < params.length; i++) {
      const parameter = params[i];
      const binding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
      const incarnation = new BindingCoreIncarnation(0, bodyBlock, BindingCellKind.DIRECT,
        true, BindingProducer.FOR_EACH, false);
      this.registerBinding(parameter.name, binding, incarnation);
      this.parameterBindings.add(binding);
      this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
        new BindingAllocPayload(binding, bodyBlock, true,
          this.cellKinds.cellKindOf(incarnation), 0),
        parameter.span, FailurePolicyId.NO_DEAL_FAILURE);
    }
  }

  private functionSignatureOf(functionDecl: FunctionDeclaration): DescFunc {
    const scope = this.checks.scopeMap.get(functionDecl);
    let table: SymbolTable | null;
    if (scope === undefined || scope === null) {
      table = this.checks.symbolTable;
    } else {
      const parentScope = scope.parent();
      table = parentScope === null ? this.checks.symbolTable : parentScope;
    }
    const symbol = table.resolveLocal(functionDecl.name);
    if (symbol instanceof FunctionSymbol) {
      return ContainerPayloadDescriptors.resultDescriptorOf(symbol.funcType) as DescFunc;
    }
    throw new Error("function declaration '" + functionDecl.name
      + "' without a checked FunctionSymbol fact (a missing checker fact is a producer defect)");
  }

  private static parameterTypeSpans(params: Parameter[]): (Span | null)[] {
    const spans: (Span | null)[] = [];
    for (let i = 0; i < params.length; i++) {
      const parameterType = params[i].type;
      spans.push(parameterType === null ? params[i].span : parameterType.span);
    }
    return spans;
  }

  private pushAssignedNameScope(body: StatementNode[]): void {
    this.assignedNameScopes.push(ModuleLowerer.assignedNamesIn(body));
  }

  private popAssignedNameScope(): void {
    if (this.assignedNameScopes.length > 0) {
      this.assignedNameScopes.pop();
    }
  }

  private static assignedNamesIn(statements: StatementNode[]): Set<string> {
    const assigned = new Set<string>();
    ModuleLowerer.collectAssignedNames(statements, assigned);
    return assigned;
  }

  private static collectAssignedNames(statements: StatementNode[], assigned: Set<string>): void {
    for (let i = 0; i < statements.length; i++) {
      ModuleLowerer.collectAssignedNamesStmt(statements[i], assigned);
    }
  }

  private static collectAssignedNamesStmt(statement: StatementNode, assigned: Set<string>): void {
    if (statement instanceof VariableDeclaration) {
      ModuleLowerer.collectAssignedNamesExpr((statement as VariableDeclaration).initializer, assigned);
    } else if (statement instanceof FunctionDeclaration) {
      ModuleLowerer.collectAssignedNames((statement as FunctionDeclaration).body.statements, assigned);
    } else if (statement instanceof Block) {
      ModuleLowerer.collectAssignedNames((statement as Block).statements, assigned);
    } else if (statement instanceof IfStatement) {
      const ifStmt = statement as IfStatement;
      ModuleLowerer.collectAssignedNamesExpr(ifStmt.condition, assigned);
      ModuleLowerer.collectAssignedNames(ifStmt.thenBlock.statements, assigned);
      if (ifStmt.elseBranch !== null) {
        if (ifStmt.elseBranch instanceof ElseIfBranch) {
          ModuleLowerer.collectAssignedNamesStmt((ifStmt.elseBranch as ElseIfBranch).value, assigned);
        } else {
          ModuleLowerer.collectAssignedNames((ifStmt.elseBranch as ElseBlockBranch).value.statements, assigned);
        }
      }
    } else if (statement instanceof ForStatement) {
      const loop = statement as ForStatement;
      if (loop.initializer !== null) { ModuleLowerer.collectAssignedNamesStmt(loop.initializer, assigned); }
      if (loop.condition !== null) { ModuleLowerer.collectAssignedNamesExpr(loop.condition, assigned); }
      if (loop.update !== null) { ModuleLowerer.collectAssignedNamesExpr(loop.update, assigned); }
      ModuleLowerer.collectAssignedNames(loop.body.statements, assigned);
    } else if (statement instanceof WhileStatement) {
      const whileStmt = statement as WhileStatement;
      ModuleLowerer.collectAssignedNamesExpr(whileStmt.condition, assigned);
      ModuleLowerer.collectAssignedNames(whileStmt.body.statements, assigned);
    } else if (statement instanceof ForOfStatement) {
      const forOf = statement as ForOfStatement;
      ModuleLowerer.collectAssignedNamesExpr(forOf.iterable, assigned);
      ModuleLowerer.collectAssignedNames(forOf.body.statements, assigned);
    } else if (statement instanceof TryStatement) {
      const tryStmt = statement as TryStatement;
      ModuleLowerer.collectAssignedNames(tryStmt.tryBlock.statements, assigned);
      ModuleLowerer.collectAssignedNames(tryStmt.catchBlock.statements, assigned);
    } else if (statement instanceof ExpressionStatement) {
      ModuleLowerer.collectAssignedNamesExpr((statement as ExpressionStatement).expr, assigned);
    } else if (statement instanceof ReturnStatement) {
      const ret = statement as ReturnStatement;
      if (ret.expr !== null) {
        ModuleLowerer.collectAssignedNamesExpr(ret.expr, assigned);
      }
    } else if (statement instanceof ThrowStatement) {
      ModuleLowerer.collectAssignedNamesExpr((statement as ThrowStatement).expr, assigned);
    } else if (statement instanceof DeleteStatement) {
      ModuleLowerer.collectAssignedNamesExpr((statement as DeleteStatement).target, assigned);
    } else if (statement instanceof ExportDeclaration) {
      ModuleLowerer.collectAssignedNamesStmt((statement as ExportDeclaration).declaration, assigned);
    }
  }

  private static collectAssignedNamesExpr(expr: ExpressionNode | null, assigned: Set<string>): void {
    if (expr === null) { return; }
    if (expr instanceof LiteralExpr || expr instanceof IdentifierExpr) {
      return;
    }
    if (expr instanceof BinaryExpr) {
      const b = expr as BinaryExpr;
      ModuleLowerer.collectAssignedNamesExpr(b.left, assigned);
      ModuleLowerer.collectAssignedNamesExpr(b.right, assigned);
    } else if (expr instanceof UnaryExpr) {
      ModuleLowerer.collectAssignedNamesExpr((expr as UnaryExpr).expr, assigned);
    } else if (expr instanceof ConditionalExpr) {
      const conditional = expr as ConditionalExpr;
      ModuleLowerer.collectAssignedNamesExpr(conditional.condition, assigned);
      ModuleLowerer.collectAssignedNamesExpr(conditional.consequent, assigned);
      ModuleLowerer.collectAssignedNamesExpr(conditional.alternate, assigned);
    } else if (expr instanceof CallExpr) {
      const c = expr as CallExpr;
      ModuleLowerer.collectAssignedNamesExpr(c.callee, assigned);
      for (let i = 0; i < c.args.length; i++) {
        ModuleLowerer.collectAssignedNamesExpr(c.args[i], assigned);
      }
    } else if (expr instanceof OptionalGuardExpr) {
      ModuleLowerer.collectAssignedNamesExpr(expr.value, assigned);
    } else if (expr instanceof OptionalChainExpr) {
      ModuleLowerer.collectAssignedNamesExpr(expr.expression, assigned);
    } else if (expr instanceof MemberAccessExpr) {
      ModuleLowerer.collectAssignedNamesExpr((expr as MemberAccessExpr).obj, assigned);
    } else if (expr instanceof IndexExpr) {
      const idx = expr as IndexExpr;
      ModuleLowerer.collectAssignedNamesExpr(idx.array, assigned);
      ModuleLowerer.collectAssignedNamesExpr(idx.index, assigned);
    } else if (expr instanceof ArrayLiteralExpr) {
      const arr = expr as ArrayLiteralExpr;
      for (let i = 0; i < arr.elements.length; i++) {
        ModuleLowerer.collectAssignedNamesExpr(arr.elements[i], assigned);
      }
    } else if (expr instanceof ObjectLiteralExpr) {
      const objLit = expr as ObjectLiteralExpr;
      for (let i = 0; i < objLit.properties.length; i++) {
        ModuleLowerer.collectAssignedNamesExpr(objLit.properties[i].value, assigned);
      }
    } else if (expr instanceof FunctionExpr) {
      ModuleLowerer.collectAssignedNames(expr.body.statements, assigned);
    } else if (expr instanceof AssignmentExpr) {
      const assign = expr as AssignmentExpr;
      if (assign.target instanceof IdentifierExpr) {
        assigned.add((assign.target as IdentifierExpr).name);
      }
      ModuleLowerer.collectAssignedNamesExpr(assign.target, assigned);
      ModuleLowerer.collectAssignedNamesExpr(assign.value, assigned);
    } else if (expr instanceof TemplateLiteralExpr) {
      const tmpl = expr as TemplateLiteralExpr;
      for (let i = 0; i < tmpl.parts.length; i++) {
        ModuleLowerer.collectAssignedNamesExpr(tmpl.parts[i], assigned);
      }
    }
  }

  private finalizeCellKinds(): void {
    for (let i = 0; i < this.ops.length; i++) {
      const op = this.ops[i];
      if (!(op.payload instanceof BindingAllocPayload)) {
        continue;
      }
      const alloc = op.payload as BindingAllocPayload;
      const cell = this.cellsById.get(alloc.binding);
      if (cell === undefined) {
        continue;
      }
      let incarnation: BindingCoreIncarnation | null = null;
      for (let j = 0; j < cell.incarnations.length; j++) {
        const candidate = cell.incarnations[j];
        if (candidate.generation === alloc.generation && candidate.scope === alloc.scope) {
          incarnation = candidate;
          break;
        }
      }
      if (incarnation === null) {
        throw new Error('BINDING_ALLOC of ' + alloc.binding + ' generation ' + alloc.generation
          + ' in ' + alloc.scope + ' matches no registered incarnation (producer defect)');
      }
      const finalKind = this.cellKinds.cellKindOf(incarnation);
      if (finalKind === alloc.cellKind) {
        continue;
      }
      this.ops.splice(i, 1, this.rebuildAllocOp(op, finalKind));
    }
  }

  private rebuildAllocOp(op: SemanticOp, finalKind: BindingCellKind): SemanticOp {
    const alloc = op.payload as BindingAllocPayload;
    const rebuilt = new BindingAllocPayload(alloc.binding, alloc.scope, alloc.mutable, finalKind,
      alloc.generation, alloc.delayed);
    const contract = this.contractOf(op.kind, rebuilt, op.resultType, op.operandTypes,
      op.failurePolicy);
    return new SemanticOp(op.opId, op.kind, op.origin, op.result, op.resultType, op.operands,
      op.operandTypes, rebuilt, op.failurePolicy, contract);
  }

  private lowerImplicitReturn(context: FunctionContext, span: Span): void {
    const value = this.emitOperandOp(SemanticOpKind.CONST,
      new ConstPayload(ScalarUndefined.INSTANCE), [], [],
      span, ContainerPayloadDescriptors.resultDescriptorOf(TypeUndefined.INSTANCE),
      FailurePolicyId.NO_DEAL_FAILURE, null);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const returnOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.SYNTHETIC, anchor, this.currentParent());
    this.ensureReturnBoundary(context, value, span, returnOpId);
    this.emit(this.buildOpWith(returnOpId, SemanticOpKind.RETURN,
      new ReturnPayload(value, context.functionId, context.invocationOpId(),
        context.returnBoundaryOpId),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    this.terminateBlock();
  }

  private static captureGenerations(captured: CapturedCell[]): BindingGeneration[] {
    const captures: BindingGeneration[] = [];
    for (let i = 0; i < captured.length; i++) {
      captures.push(new BindingGeneration(captured[i].cell.id,
        captured[i].incarnation.generation));
    }
    return captures;
  }

  private emitClosureNew(functionId: FunctionId, result: ValueId, signature: DescFunc,
                         captures: BindingGeneration[], bodyBlock: BlockId, span: Span,
                         captured: CapturedCell[], sourceName: string | null): void {
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const binding = new LoweredBodyBinding(functionId, bodyBlock);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, SemanticOpKind.CLOSURE_NEW,
      new ClosureNewPayload(functionId, signature, captures, binding),
      result, signature, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    this.functions.set(functionId, new LoweredFunction(functionId, signature, captures,
      bodyBlock, sourceName));
    const identity = new FunctionAllocationIdentity(result.id);
    const previous = this.registry.registrationOf(identity);
    if (previous === null) {
      this.registry.registerClosure(identity, functionId, bodyBlock);
    } else if (!(previous instanceof LoweredBodyBinding)
        || (previous as LoweredBodyBinding).functionId !== functionId
        || (previous as LoweredBodyBinding).blockId !== bodyBlock) {
      throw new Error('the allocation identity ' + result
        + ' carries a different function-binding registration (producer defect)');
    }
  }

  private lowerBindingFunctionDecl(functionDecl: FunctionDeclaration, moduleLevel: boolean): void {
    this.currentFunctionName = functionDecl.name;
    let nameIncarnation: BindingCoreIncarnation | null = null;
    let nameBinding: BindingId | null = null;
    if (!moduleLevel) {
      nameBinding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
      nameIncarnation = new BindingCoreIncarnation(0, this.currentBlock(), BindingCellKind.DIRECT,
        true, BindingProducer.FOR_EACH, false);
      this.registerBinding(functionDecl.name, nameBinding, nameIncarnation);
      this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
        new BindingAllocPayload(nameBinding, this.currentBlock(), true,
          this.cellKinds.cellKindOf(nameIncarnation), 0),
        functionDecl.span, FailurePolicyId.NO_DEAL_FAILURE);
    }
    if (!this.closureCore) {
      const bodyBlock = this.allocateBlock();
      this.checkerScopeNodes.push(functionDecl);
      this.pushBindingFrame();
      this.pushAssignedNameScope(functionDecl.body.statements);
      this.blockStack.push(bodyBlock);
      this.lowerParameterBindings(bodyBlock, functionDecl.params);
      this.checkerScopeNodes.push(functionDecl.body);
      try {
        this.lowerFullStatements(functionDecl.body.statements, false);
      } finally {
        this.popAssignedNameScope();
        this.checkerScopeNodes.pop();
        this.blockStack.pop();
        this.popBindingFrame();
        this.checkerScopeNodes.pop();
      }
      return;
    }
    let hoisted: FrameEntry | null = null;
    if (moduleLevel) {
      hoisted = this.frameEntryOf(functionDecl.name);
      if (hoisted === null) {
        throw new Error("hoisted module-level function ALLOC missing for '"
          + functionDecl.name + "' (producer defect)");
      }
      nameBinding = hoisted.cell.id;
      nameIncarnation = hoisted.incarnation;
    }
    let reservedContext = this.functionContexts.get(nameIncarnation as BindingCoreIncarnation);
    const bodyBlock = reservedContext !== undefined
      ? reservedContext.bodyBlock : this.allocateBlock();
    const functionId = reservedContext !== undefined
      ? reservedContext.functionId : this.ids.nextFunctionId(this.module, this.nextOrdinal++, 0);
    if (reservedContext === undefined && !moduleLevel && nameIncarnation !== null) {
      reservedContext = new FunctionContext(functionId, bodyBlock,
        this.functionSignatureOf(functionDecl),
        this.ids.nextOpId(this.module, this.nextOrdinal++, 0),
        this.ids.nextOpId(this.module, this.nextOrdinal++, 0),
        ModuleLowerer.parameterTypeSpans(functionDecl.params));
      this.contextsByFunctionId.set(functionId, reservedContext);
      this.contextsByBindingId.set(nameBinding as BindingId, reservedContext);
    }
    if (nameIncarnation !== null) {
      let closureIdentity = this.functionIdentity.get(nameIncarnation);
      if (closureIdentity === undefined) {
        closureIdentity = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
        this.functionIdentity.set(nameIncarnation, closureIdentity);
      }
      const signature = this.functionSignatureOf(functionDecl);
      this.registerDeclaredBody(new FunctionAllocationIdentity(closureIdentity.id),
        functionId, bodyBlock);
      this.bodiesPendingCaptures.add(functionId);
      const bodyOps: SemanticOp[] = [];
      const captured: CapturedCell[] = [];
      this.emitTargets.push(bodyOps);
      this.captureBorders.push(this.bindingScopes.length);
      this.captureCollectors.push(captured);
      try {
        this.checkerScopeNodes.push(functionDecl);
        this.pushBindingFrame();
        this.pushAssignedNameScope(functionDecl.body.statements);
        this.blockStack.push(bodyBlock);
        this.lowerParameterBindings(bodyBlock, functionDecl.params);
        this.checkerScopeNodes.push(functionDecl.body);
        if (reservedContext !== undefined) {
          this.functionStack.push(reservedContext);
        }
        let bodyComplete = false;
        try {
          this.lowerFullStatements(functionDecl.body.statements, false);
          bodyComplete = true;
        } finally {
          if (reservedContext !== undefined) {
            if (bodyComplete && this.exitStateOf(bodyBlock) === BlockExitState.OPEN) {
              if (!(reservedContext.signature.returnType instanceof DescVoid)) {
                throw new Error("function '" + functionDecl.name
                  + "' body is not terminated and its return type is not null");
              }
              this.lowerImplicitReturn(reservedContext, functionDecl.body.span);
            }
            this.functionStack.pop();
          }
          this.checkerScopeNodes.pop();
          this.blockStack.pop();
          this.popBindingFrame();
          this.popAssignedNameScope();
          this.checkerScopeNodes.pop();
        }
      } finally {
        this.captureCollectors.pop();
        this.captureBorders.pop();
        this.emitTargets.pop();
      }
      const captureIds = ModuleLowerer.captureGenerations(captured);
      this.emitClosureNew(functionId, closureIdentity, signature, captureIds, bodyBlock,
        functionDecl.span, captured, functionDecl.name);
      this.bodiesPendingCaptures.delete(functionId);
      this.emitUserNullOp(SemanticOpKind.BINDING_INIT,
        new BindingInitPayload(nameBinding as BindingId, 0, closureIdentity),
        functionDecl.span, FailurePolicyId.NO_DEAL_FAILURE);
      for (let i = 0; i < bodyOps.length; i++) {
        this.emitTarget().push(bodyOps[i]);
      }
    }
  }

  private groupMembership(statements: StatementNode[]): Map<FunctionDeclaration, FunctionDeclaration[]> {
    const declarations: FunctionDeclaration[] = [];
    for (let i = 0; i < statements.length; i++) {
      if (statements[i] instanceof FunctionDeclaration) {
        declarations.push(statements[i] as FunctionDeclaration);
      }
    }
    const memberGroups = new Map<FunctionDeclaration, FunctionDeclaration[]>();
    const sccs = ModuleLowerer.partitionFunctionDeclarations(declarations);
    for (let i = 0; i < sccs.length; i++) {
      if (sccs[i].length >= 2) {
        for (let j = 0; j < sccs[i].length; j++) {
          memberGroups.set(sccs[i][j], sccs[i]);
        }
      }
    }
    return memberGroups;
  }

  private skipGroupedFunctionDecl(functionDecl: FunctionDeclaration,
                                  memberGroups: Map<FunctionDeclaration, FunctionDeclaration[]>,
                                  moduleLevel: boolean): boolean {
    const group = memberGroups.get(functionDecl);
    if (group === undefined) {
      return false;
    }
    if (!moduleLevel && group[0] === functionDecl) {
      this.lowerGroup(group, false);
    }
    return true;
  }

  private lowerGroup(members: FunctionDeclaration[], moduleLevel: boolean): void {
    const memberBindings: BindingId[] = [];
    const memberFunctions: FunctionId[] = [];
    const memberIdentities: ValueId[] = [];
    const memberEntries: FrameEntry[] = [];
    for (let i = 0; i < members.length; i++) {
      const member = members[i];
      let entry: FrameEntry;
      let identity: ValueId;
      if (moduleLevel) {
        const resolved = this.frameEntryOf(member.name);
        if (resolved === null) {
          throw new Error("hoisted module-level member registration missing for '"
            + member.name + "' (producer defect)");
        }
        entry = resolved;
        const tracked = this.functionIdentity.get(entry.incarnation);
        if (tracked === undefined) {
          throw new Error("pre-assigned member identity missing for '" + member.name
            + "' (producer defect)");
        }
        identity = tracked;
      } else {
        const binding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
        const incarnation = new BindingCoreIncarnation(0, this.currentBlock(),
          BindingCellKind.SHARED_CELL, true, BindingProducer.RECURSIVE_GROUP_INIT, true);
        this.registerBinding(member.name, binding, incarnation);
        identity = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
        this.functionIdentity.set(incarnation, identity);
        const resolved = this.frameEntryOf(member.name);
        if (resolved === null) {
          throw new Error('group member frame missing (producer defect)');
        }
        entry = resolved;
      }
      memberBindings.push(entry.cell.id);
      memberIdentities.push(identity);
      memberEntries.push(entry);
    }
    const memberContexts: (FunctionContext | null)[] = [];
    for (let i = 0; i < members.length; i++) {
      const member = members[i];
      let context: FunctionContext | null = null;
      if (moduleLevel) {
        const tracked = this.functionContexts.get(memberEntries[i].incarnation);
        context = tracked === undefined ? null : tracked;
        if (context === null) {
          throw new Error("hoisted module-level member context missing for '" + member.name
            + "' (producer defect)");
        }
      } else {
        const memberFunctionId = this.ids.nextFunctionId(this.module, this.nextOrdinal++, 0);
        const memberBodyBlock = this.allocateBlock();
        context = new FunctionContext(memberFunctionId, memberBodyBlock,
          this.functionSignatureOf(member),
          this.ids.nextOpId(this.module, this.nextOrdinal++, 0),
          this.ids.nextOpId(this.module, this.nextOrdinal++, 0),
          ModuleLowerer.parameterTypeSpans(member.params));
        this.contextsByFunctionId.set(memberFunctionId, context);
        this.contextsByBindingId.set(memberBindings[i], context);
        this.nestedGroupMemberBindings.add(memberBindings[i]);
      }
      if (context !== null) {
        this.registerDeclaredBody(new FunctionAllocationIdentity(memberIdentities[i].id),
          context.functionId, context.bodyBlock);
        this.bodiesPendingCaptures.add(context.functionId);
      }
      memberContexts.push(context);
    }
    const bodyOpLists: SemanticOp[][] = [];
    const captureIdLists: BindingGeneration[][] = [];
    const bodyBlocks: BlockId[] = [];
    const signatures: DescFunc[] = [];
    const capturedLists: CapturedCell[][] = [];
    for (let memberIndex = 0; memberIndex < members.length; memberIndex++) {
      const member = members[memberIndex];
      const reservedContext = memberContexts[memberIndex];
      const bodyBlock = reservedContext !== null
        ? reservedContext.bodyBlock : this.allocateBlock();
      const functionId = reservedContext !== null
        ? reservedContext.functionId : this.ids.nextFunctionId(this.module, this.nextOrdinal++, 0);
      const signature = this.functionSignatureOf(member);
      const bodyOps: SemanticOp[] = [];
      const captured: CapturedCell[] = [];
      this.emitTargets.push(bodyOps);
      this.captureBorders.push(this.bindingScopes.length);
      this.captureCollectors.push(captured);
      try {
        this.checkerScopeNodes.push(member);
        this.pushBindingFrame();
        this.pushAssignedNameScope(member.body.statements);
        this.blockStack.push(bodyBlock);
        if (reservedContext !== null) {
          this.functionStack.push(reservedContext);
        }
        this.lowerParameterBindings(bodyBlock, member.params);
        this.checkerScopeNodes.push(member.body);
        let bodyComplete = false;
        try {
          this.lowerFullStatements(member.body.statements, false);
          bodyComplete = true;
        } finally {
          if (reservedContext !== null) {
            if (bodyComplete && this.exitStateOf(bodyBlock) === BlockExitState.OPEN) {
              if (!(reservedContext.signature.returnType instanceof DescVoid)) {
                throw new Error("group member '" + member.name
                  + "' body is not terminated and its return type is not null");
              }
              this.lowerImplicitReturn(reservedContext, member.body.span);
            }
            this.functionStack.pop();
          }
          this.checkerScopeNodes.pop();
          this.blockStack.pop();
          this.popBindingFrame();
          this.popAssignedNameScope();
          this.checkerScopeNodes.pop();
        }
      } finally {
        this.captureCollectors.pop();
        this.captureBorders.pop();
        this.emitTargets.pop();
      }
      const captureIds = ModuleLowerer.captureGenerations(captured);
      memberFunctions.push(functionId);
      bodyOpLists.push(bodyOps);
      captureIdLists.push(captureIds);
      bodyBlocks.push(bodyBlock);
      signatures.push(signature);
      capturedLists.push(captured);
      if (reservedContext !== null) {
        this.functions.set(functionId, new LoweredFunction(functionId, signature, captureIds,
          bodyBlock, member.name));
        this.bodiesPendingCaptures.delete(functionId);
      }
    }
    const groupSpan = members[0].span;
    const groupAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const groupOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const groupOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(groupSpan),
      SourceOriginKind.USER, groupAnchor, this.currentParent());
    this.emit(this.buildOpWith(groupOpId, SemanticOpKind.RECURSIVE_GROUP_INIT,
      new RecursiveGroupInitPayload(memberBindings, memberFunctions),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, groupOrigin));
    for (let i = 0; i < members.length; i++) {
      const member = members[i];
      const functionId = memberFunctions[i];
      const captureIds = captureIdLists[i];
      const bodyBlock = bodyBlocks[i];
      const signature = signatures[i];
      const identity = memberIdentities[i];
      if (memberContexts[i] === null) {
        this.functions.set(functionId, new LoweredFunction(functionId, signature, captureIds,
          bodyBlock, member.name));
        this.registry.registerGroupMember(new FunctionAllocationIdentity(identity.id),
          functionId, bodyBlock);
      }
    }
    for (let i = 0; i < bodyOpLists.length; i++) {
      const bodyOps = bodyOpLists[i];
      for (let j = 0; j < bodyOps.length; j++) {
        this.emitTarget().push(bodyOps[j]);
      }
    }
  }

  private static partitionFunctionDeclarations(
      declarations: FunctionDeclaration[]): FunctionDeclaration[][] {
    const sccs: FunctionDeclaration[][] = [];
    if (declarations.length === 0) {
      return sccs;
    }
    const position = new Map<FunctionDeclaration, number>();
    for (let i = 0; i < declarations.length; i++) {
      position.set(declarations[i], i);
    }
    const names = new Set<string>();
    for (let i = 0; i < declarations.length; i++) {
      names.add(declarations[i].name);
    }
    const edges = new Map<FunctionDeclaration, Set<FunctionDeclaration>>();
    for (let i = 0; i < declarations.length; i++) {
      const declaration = declarations[i];
      const targets = new Set<FunctionDeclaration>();
      const referenced = ModuleLowerer.freeNameReferences(declaration);
      referenced.forEach((name: string) => {
        if (!names.has(name) || name === declaration.name) {
          return;
        }
        for (let j = 0; j < declarations.length; j++) {
          if (declarations[j].name === name) {
            targets.add(declarations[j]);
          }
        }
      });
      edges.set(declaration, targets);
    }
    const index = new Map<FunctionDeclaration, number>();
    const lowlink = new Map<FunctionDeclaration, number>();
    const stack: FunctionDeclaration[] = [];
    const onStack = new Set<FunctionDeclaration>();
    const nextIndex: number[] = [0];
    for (let i = 0; i < declarations.length; i++) {
      if (!index.has(declarations[i])) {
        ModuleLowerer.strongConnect(declarations[i], edges, index, lowlink, stack, onStack,
          nextIndex, sccs);
      }
    }
    for (let i = 0; i < sccs.length; i++) {
      sccs[i].sort((a: FunctionDeclaration, b: FunctionDeclaration): number =>
        (position.get(a) as number) - (position.get(b) as number));
    }
    sccs.sort((a: FunctionDeclaration[], b: FunctionDeclaration[]): number =>
      (position.get(a[0]) as number) - (position.get(b[0]) as number));
    return sccs;
  }

  private static strongConnect(node: FunctionDeclaration,
                               edges: Map<FunctionDeclaration, Set<FunctionDeclaration>>,
                               index: Map<FunctionDeclaration, number>,
                               lowlink: Map<FunctionDeclaration, number>,
                               stack: FunctionDeclaration[],
                               onStack: Set<FunctionDeclaration>, nextIndex: number[],
                               sccs: FunctionDeclaration[][]): void {
    index.set(node, nextIndex[0]);
    lowlink.set(node, nextIndex[0]);
    nextIndex[0]++;
    stack.push(node);
    onStack.add(node);
    const targets = edges.get(node);
    if (targets !== undefined) {
      targets.forEach((target: FunctionDeclaration) => {
        if (!index.has(target)) {
          ModuleLowerer.strongConnect(target, edges, index, lowlink, stack, onStack,
            nextIndex, sccs);
          lowlink.set(node, Math.min(lowlink.get(node) as number, lowlink.get(target) as number));
        } else if (onStack.has(target)) {
          lowlink.set(node, Math.min(lowlink.get(node) as number, index.get(target) as number));
        }
      });
    }
    if (lowlink.get(node) === index.get(node)) {
      const scc: FunctionDeclaration[] = [];
      let member: FunctionDeclaration;
      do {
        member = stack.pop() as FunctionDeclaration;
        onStack.delete(member);
        scc.push(member);
      } while (member !== node);
      sccs.push(scc);
    }
  }

  private static freeNameReferences(declaration: FunctionDeclaration): Set<string> {
    const references = new Set<string>();
    const bound = new Set<string>();
    for (let i = 0; i < declaration.params.length; i++) {
      bound.add(declaration.params[i].name);
    }
    ModuleLowerer.walkReferenceBlock(declaration.body, bound, references);
    return references;
  }

  private static walkReferenceBlock(block: Block, bound: Set<string>,
                                    references: Set<string>): void {
    const local = new Set<string>(bound);
    for (let i = 0; i < block.statements.length; i++) {
      const declared = ModuleLowerer.declaredNameOf(block.statements[i]);
      if (declared !== null) {
        local.add(declared);
      }
    }
    for (let i = 0; i < block.statements.length; i++) {
      ModuleLowerer.walkReferenceStatement(block.statements[i], local, references);
    }
  }

  private static declaredNameOf(statement: StatementNode): string | null {
    if (statement instanceof VariableDeclaration) {
      return (statement as VariableDeclaration).name;
    }
    if (statement instanceof FunctionDeclaration) {
      return (statement as FunctionDeclaration).name;
    }
    return null;
  }

  private static walkReferenceStatement(statement: StatementNode, bound: Set<string>,
                                        references: Set<string>): void {
    if (statement instanceof VariableDeclaration) {
      ModuleLowerer.walkReferenceExpr((statement as VariableDeclaration).initializer, bound, references);
    } else if (statement instanceof FunctionDeclaration) {
      const fn = statement as FunctionDeclaration;
      const inner = new Set<string>(bound);
      for (let i = 0; i < fn.params.length; i++) {
        inner.add(fn.params[i].name);
      }
      ModuleLowerer.walkReferenceBlock(fn.body, inner, references);
    } else if (statement instanceof Block) {
      ModuleLowerer.walkReferenceBlock(statement as Block, bound, references);
    } else if (statement instanceof IfStatement) {
      const ifStmt = statement as IfStatement;
      ModuleLowerer.walkReferenceExpr(ifStmt.condition, bound, references);
      ModuleLowerer.walkReferenceBlock(ifStmt.thenBlock, bound, references);
      if (ifStmt.elseBranch !== null) {
        if (ifStmt.elseBranch instanceof ElseIfBranch) {
          ModuleLowerer.walkReferenceStatement((ifStmt.elseBranch as ElseIfBranch).value, bound, references);
        } else {
          ModuleLowerer.walkReferenceBlock((ifStmt.elseBranch as ElseBlockBranch).value, bound, references);
        }
      }
    } else if (statement instanceof ForStatement) {
      const loop = statement as ForStatement;
      const loopBound = new Set<string>(bound);
      if (loop.initializer !== null) { ModuleLowerer.walkReferenceStatement(loop.initializer, loopBound, references); }
      if (loop.initializer instanceof VariableDeclaration) { loopBound.add(loop.initializer.name); }
      if (loop.condition !== null) { ModuleLowerer.walkReferenceExpr(loop.condition, loopBound, references); }
      if (loop.update !== null) { ModuleLowerer.walkReferenceExpr(loop.update, loopBound, references); }
      ModuleLowerer.walkReferenceBlock(loop.body, loopBound, references);
    } else if (statement instanceof WhileStatement) {
      const whileStmt = statement as WhileStatement;
      ModuleLowerer.walkReferenceExpr(whileStmt.condition, bound, references);
      ModuleLowerer.walkReferenceBlock(whileStmt.body, bound, references);
    } else if (statement instanceof ForOfStatement) {
      const forOf = statement as ForOfStatement;
      ModuleLowerer.walkReferenceExpr(forOf.iterable, bound, references);
      const loopBound = new Set<string>(bound);
      loopBound.add(forOf.varName);
      ModuleLowerer.walkReferenceBlock(forOf.body, loopBound, references);
    } else if (statement instanceof TryStatement) {
      const tryStmt = statement as TryStatement;
      ModuleLowerer.walkReferenceBlock(tryStmt.tryBlock, bound, references);
      const catchBound = new Set<string>(bound);
      catchBound.add(tryStmt.catchVar);
      ModuleLowerer.walkReferenceBlock(tryStmt.catchBlock, catchBound, references);
    } else if (statement instanceof ExpressionStatement) {
      ModuleLowerer.walkReferenceExpr((statement as ExpressionStatement).expr, bound, references);
    } else if (statement instanceof ReturnStatement) {
      const ret = statement as ReturnStatement;
      if (ret.expr !== null) {
        ModuleLowerer.walkReferenceExpr(ret.expr, bound, references);
      }
    } else if (statement instanceof ThrowStatement) {
      ModuleLowerer.walkReferenceExpr((statement as ThrowStatement).expr, bound, references);
    } else if (statement instanceof DeleteStatement) {
      ModuleLowerer.walkReferenceExpr((statement as DeleteStatement).target, bound, references);
    }
  }

  private static walkReferenceExpr(expr: ExpressionNode | null, bound: Set<string>,
                                   references: Set<string>): void {
    if (expr === null) { return; }
    if (expr instanceof LiteralExpr) {
      return;
    }
    if (expr instanceof IdentifierExpr) {
      if (!bound.has((expr as IdentifierExpr).name)) {
        references.add((expr as IdentifierExpr).name);
      }
    } else if (expr instanceof BinaryExpr) {
      const b = expr as BinaryExpr;
      ModuleLowerer.walkReferenceExpr(b.left, bound, references);
      ModuleLowerer.walkReferenceExpr(b.right, bound, references);
    } else if (expr instanceof UnaryExpr) {
      ModuleLowerer.walkReferenceExpr((expr as UnaryExpr).expr, bound, references);
    } else if (expr instanceof AssertionExpr || expr instanceof InstanceofExpr) {
      ModuleLowerer.walkReferenceExpr(expr.value, bound, references);
    } else if (expr instanceof AwaitExpression) {
      ModuleLowerer.walkReferenceExpr(expr.callee, bound, references);
    } else if (expr instanceof ConditionalExpr) {
      const conditional = expr as ConditionalExpr;
      ModuleLowerer.walkReferenceExpr(conditional.condition, bound, references);
      ModuleLowerer.walkReferenceExpr(conditional.consequent, bound, references);
      ModuleLowerer.walkReferenceExpr(conditional.alternate, bound, references);
    } else if (expr instanceof CallExpr) {
      const c = expr as CallExpr;
      ModuleLowerer.walkReferenceExpr(c.callee, bound, references);
      for (let i = 0; i < c.args.length; i++) {
        ModuleLowerer.walkReferenceExpr(c.args[i], bound, references);
      }
    } else if (expr instanceof OptionalGuardExpr) {
      ModuleLowerer.walkReferenceExpr(expr.value, bound, references);
    } else if (expr instanceof OptionalChainExpr) {
      ModuleLowerer.walkReferenceExpr(expr.expression, bound, references);
    } else if (expr instanceof MemberAccessExpr) {
      ModuleLowerer.walkReferenceExpr((expr as MemberAccessExpr).obj, bound, references);
    } else if (expr instanceof IndexExpr) {
      const idx = expr as IndexExpr;
      ModuleLowerer.walkReferenceExpr(idx.array, bound, references);
      ModuleLowerer.walkReferenceExpr(idx.index, bound, references);
    } else if (expr instanceof ArrayLiteralExpr) {
      const arr = expr as ArrayLiteralExpr;
      for (let i = 0; i < arr.elements.length; i++) {
        ModuleLowerer.walkReferenceExpr(arr.elements[i], bound, references);
      }
    } else if (expr instanceof ObjectLiteralExpr) {
      const objLit = expr as ObjectLiteralExpr;
      for (let i = 0; i < objLit.properties.length; i++) {
        ModuleLowerer.walkReferenceExpr(objLit.properties[i].key, bound, references);
        ModuleLowerer.walkReferenceExpr(objLit.properties[i].value, bound, references);
      }
    } else if (expr instanceof FunctionExpr) {
      const inner = new Set<string>(bound);
      for (let i = 0; i < expr.params.length; i++) { inner.add(expr.params[i].name); }
      ModuleLowerer.walkReferenceBlock(expr.body, inner, references);
    } else if (expr instanceof HasExpr) {
      ModuleLowerer.walkReferenceExpr(expr.obj, bound, references);
      ModuleLowerer.walkReferenceExpr(expr.key, bound, references);
    } else if (expr instanceof AssignmentExpr) {
      const assign = expr as AssignmentExpr;
      ModuleLowerer.walkReferenceExpr(assign.target, bound, references);
      ModuleLowerer.walkReferenceExpr(assign.value, bound, references);
    } else if (expr instanceof TemplateLiteralExpr) {
      const tmpl = expr as TemplateLiteralExpr;
      for (let i = 0; i < tmpl.parts.length; i++) {
        ModuleLowerer.walkReferenceExpr(tmpl.parts[i], bound, references);
      }
    }
  }

  private hoistModuleLevelAllocs(statements: StatementNode[],
                                groupMembers: Set<FunctionDeclaration> = new Set<FunctionDeclaration>()): void {
    if (this.assignedNameScopes.length === 0) {
      this.pushAssignedNameScope(statements);
    }
    this.hoistModuleLevelClassLayouts(statements);
    for (let i = 0; i < statements.length; i++) {
      let statement = statements[i];
      if (statement instanceof ExportDeclaration
          && (statement as ExportDeclaration).declaration instanceof FunctionDeclaration) {
        statement = (statement as ExportDeclaration).declaration;
      }
      if (statement instanceof FunctionDeclaration) {
        const functionDecl = statement as FunctionDeclaration;
        const binding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
        const grouped = groupMembers.has(functionDecl);
        const incarnation = new BindingCoreIncarnation(0, this.moduleInitBlock,
          grouped ? BindingCellKind.SHARED_CELL : BindingCellKind.DIRECT, true,
          grouped ? BindingProducer.RECURSIVE_GROUP_INIT : BindingProducer.BINDING_ALLOC, grouped);
        this.registerBinding(functionDecl.name, binding, incarnation);
        const functionId = this.ids.nextFunctionId(this.module, this.nextOrdinal++, 0);
        const bodyBlock = this.allocateBlock();
        const signature = this.functionSignatureOf(functionDecl);
        const returnBoundaryOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
        const callSiteOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
        const context = new FunctionContext(functionId, bodyBlock, signature,
          returnBoundaryOpId, callSiteOpId, ModuleLowerer.parameterTypeSpans(functionDecl.params));
        this.functionContexts.set(incarnation, context);
        this.moduleFunctionContexts.set(functionDecl.name, context);
        this.contextsByBindingId.set(binding, context);
        this.contextsByFunctionId.set(functionId, context);
        if (this.isExported(functionDecl.name) && !this.isSelectedEntryMain(functionDecl.name)) {
          const shapeOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
          context.assignShape(InvocationShape.EXTERNAL_ENTRY_SHAPE, shapeOpId);
          this.moduleEntryExportNames.set(functionId, functionDecl.name);
        }
        const closureIdentity = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
        this.functionIdentity.set(incarnation, closureIdentity);
        this.moduleFunctionIdentities.set(functionDecl.name, closureIdentity);
        if (grouped) {
          // Every group carrier is pending before the first group's body walk.
          this.bodiesPendingCaptures.add(functionId);
          continue;
        }
        this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
          new BindingAllocPayload(binding, this.moduleInitBlock, true,
            this.cellKinds.cellKindOf(incarnation), 0),
          functionDecl.span, FailurePolicyId.NO_DEAL_FAILURE);
      } else if (statement instanceof ImportDeclaration) {
        const importDecl = statement as ImportDeclaration;
        const binding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
        const incarnation = new BindingCoreIncarnation(0, this.moduleInitBlock,
          BindingCellKind.DIRECT, false, BindingProducer.FOR_EACH, false);
        this.registerBinding(importDecl.alias, binding, incarnation);
        this.importAliasBindings.add(binding);
        this.importAliasCells.set(importDecl.alias, binding);
        this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
          new BindingAllocPayload(binding, this.moduleInitBlock, false,
            this.cellKinds.cellKindOf(incarnation), 0),
          importDecl.span, FailurePolicyId.NO_DEAL_FAILURE);
      }
    }
    this.functionContexts.forEach((context: FunctionContext, incarnation: BindingCoreIncarnation) => {
      const identity = this.functionIdentity.get(incarnation);
      if (identity === undefined) {
        throw new Error('hoisted module-level allocation identity missing (producer defect)');
      }
      this.registerDeclaredBody(new FunctionAllocationIdentity(identity.id),
        context.functionId, context.bodyBlock);
    });
    this.hoistJsonHelperAllocs(statements);
    if (this.fullProgram && this.classCore) {
      let nextEntry: number = 0;
      for (let i = 0; i < statements.length; i++) {
        let declaration = statements[i];
        let exported: boolean = false;
        if (declaration instanceof ExportDeclaration) {
          declaration = (declaration as ExportDeclaration).declaration;
          exported = true;
        }
        if (!(declaration instanceof ClassDeclaration)) { continue; }
        const cls = declaration as ClassDeclaration;
        this.lowerClassDeclaration(cls, exported, nextEntry);
        if (exported) { nextEntry++; }
        this.hoistedClassDeclarations.add(cls);
      }
    }
  }

  private hoistJsonHelperAllocs(statements: StatementNode[]): void {
    const scope = this.currentCheckerScope();
    for (let i = 0; i < statements.length; i++) {
      let declaration = statements[i];
      if (declaration instanceof ExportDeclaration) {
        declaration = (declaration as ExportDeclaration).declaration;
      }
      if (!(declaration instanceof ClassDeclaration)
          || !(declaration as ClassDeclaration).isJsonable()) {
        continue;
      }
      const classDeclaration = declaration as ClassDeclaration;
      const helpers = [true, false];
      for (let h = 0; h < helpers.length; h++) {
        const fromJson = helpers[h];
        const name = classDeclaration.name + (fromJson ? '$fromJson' : '$toJson');
        const symbol = scope === null ? null : scope.resolve(name);
        if (!(symbol instanceof FunctionSymbol)) {
          throw new Error("the @jsonable class '" + classDeclaration.name
            + "' has no checked " + name + ' function symbol (a fact defect)');
        }
        const signature = ContainerPayloadDescriptors.resultDescriptorOf(
          (symbol as FunctionSymbol).funcType) as DescFunc;
        const binding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
        const incarnation = new BindingCoreIncarnation(0, this.moduleInitBlock,
          BindingCellKind.DIRECT, true, BindingProducer.FOR_EACH, false);
        this.registerBinding(name, binding, incarnation);
        const functionId = this.ids.nextFunctionId(this.module, this.nextOrdinal++, 0);
        const bodyBlock = this.allocateBlock();
        const returnBoundaryOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
        const callSiteOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
        const context = new FunctionContext(functionId, bodyBlock, signature,
          returnBoundaryOpId, callSiteOpId, [classDeclaration.span]);
        context.generatedHelper = true;
        if (this.isExported(name)) {
          const shapeOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
          context.assignShape(InvocationShape.EXTERNAL_ENTRY_SHAPE, shapeOpId);
        }
        this.functionContexts.set(incarnation, context);
        this.moduleFunctionContexts.set(name, context);
        this.contextsByBindingId.set(binding, context);
        this.contextsByFunctionId.set(functionId, context);
        const closureIdentity = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
        this.functionIdentity.set(incarnation, closureIdentity);
        this.moduleFunctionIdentities.set(name, closureIdentity);
        this.emitUserNullOp(SemanticOpKind.BINDING_ALLOC,
          new BindingAllocPayload(binding, this.moduleInitBlock, true,
            this.cellKinds.cellKindOf(incarnation), 0),
          classDeclaration.span, FailurePolicyId.NO_DEAL_FAILURE);
      }
    }
  }

  private isExported(name: string): boolean {
    for (let i = 0; i < this.moduleExports.length; i++) {
      if (this.moduleExports[i].name === name) {
        return true;
      }
    }
    return false;
  }

  private isSelectedEntryMain(name: string): boolean {
    return this.selectedEntry && name === 'main' && this.isExported(name);
  }

  private entryMainForDelegation(delegatedFrom: string): FunctionContext | null {
    if (!this.isSelectedEntryMain('main')) {
      return null;
    }
    const main = this.moduleFunctionContexts.get('main');
    if (main === undefined) {
      return null;
    }
    if (main.signature.paramTypes.length > 0
        || main.signature.returnType !== this.entryReturn
        || main.signature.isAsync) {
      throw new Error("entry main must have the pinned non-async signature '(): "
        + this.entryReturn.canonicalSpecText() + "'");
    }
    if (main.callSiteUsed) {
      throw new Error('entry main is called from source and delegated from ' + delegatedFrom);
    }
    main.callSiteUsed = true;
    return main;
  }

  private emitEntryMainCall(): void {
    const main = this.entryMainForDelegation('module init');
    if (main === null) {
      return;
    }
    const result = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(this.programSpan),
      SourceOriginKind.SYNTHETIC, anchor, this.currentParent());
    this.emit(this.buildOpWith(main.callSiteOpId, SemanticOpKind.CALL,
      new CallPayload(CallMode.DIRECT,
        new CallCalleeStatic(new LoweredBodyBinding(main.functionId, main.bodyBlock)),
        main.signature, [], main.returnBoundaryOpId, null, main.bodyBlock, null),
      result, this.entryReturn, [], [],
      FailurePolicyId.NO_DEAL_FAILURE, origin));
    this.emitNullOp(SemanticOpKind.DISCARD, new DiscardPayload(result),
      this.programSpan, FailurePolicyId.NO_DEAL_FAILURE, SourceOriginKind.SYNTHETIC, null);
  }

  setModuleImports(imports: ResolvedImport[]): void {
    this.moduleImports = imports.slice();
  }

  setModuleExports(exports: ExportInterface[]): void {
    this.moduleExports = exports.slice();
  }

  private importByAlias(alias: string): ResolvedImport | null {
    for (let i = 0; i < this.moduleImports.length; i++) {
      if (this.moduleImports[i].alias === alias) {
        return this.moduleImports[i];
      }
    }
    return null;
  }

  private static moduleImportKindOf(importFact: ResolvedImport): ModuleImportKind {
    if (importFact.kind === ExternalModuleKind.STDLIB) {
      return ModuleImportKind.STDLIB;
    }
    if (importFact.kind === ExternalModuleKind.HOST) {
      return ModuleImportKind.HOST;
    }
    return ModuleImportKind.COMPILED;
  }

  private lowerFullStatements(statements: StatementNode[], moduleLevel: boolean): void {
    const memberGroups = this.groupCore ? this.groupMembership(statements)
      : new Map<FunctionDeclaration, FunctionDeclaration[]>();
    for (let i = 0; i < statements.length; i++) {
      const statement = statements[i];
      if (statement instanceof VariableDeclaration) {
        this.lowerBindingVarDecl(statement as VariableDeclaration);
        continue;
      }
      if (statement instanceof FunctionDeclaration) {
        if (this.skipGroupedFunctionDecl(statement, memberGroups, moduleLevel)) {
          continue;
        }
        this.lowerBindingFunctionDecl(statement as FunctionDeclaration, moduleLevel);
        continue;
      }
      if (statement instanceof ClassDeclaration) {
        this.lowerClassDeclaration(statement as ClassDeclaration, false, i);
        continue;
      }
      if (statement instanceof ExportDeclaration) {
        const declared = (statement as ExportDeclaration).declaration;
        if (declared instanceof FunctionDeclaration) {
          this.lowerBindingFunctionDecl(declared as FunctionDeclaration, moduleLevel);
        } else if (declared instanceof ClassDeclaration) {
          this.lowerClassDeclaration(declared as ClassDeclaration, true, i);
        }
        continue;
      }
      if (statement instanceof ImportDeclaration) {
        const importFact = this.importByAlias((statement as ImportDeclaration).alias);
        if (importFact === null) {
          throw new Error("import '" + (statement as ImportDeclaration).alias
            + "' without a resolved import fact (a missing checker fact is a producer defect)");
        }
        const aliasCell = this.importAliasCells.get((statement as ImportDeclaration).alias);
        if (aliasCell === undefined) {
          throw new Error("import '" + (statement as ImportDeclaration).alias
            + "' without a hoisted alias cell (a missing hoist fact is a producer defect)");
        }
        this.emitNullOp(SemanticOpKind.MODULE_IMPORT,
          new ModuleImportPayload(importFact.modulePath, importFact.resolvedModuleId,
            ModuleLowerer.moduleImportKindOf(importFact), [aliasCell]),
          (statement as ImportDeclaration).span, FailurePolicyId.NO_DEAL_FAILURE,
          SourceOriginKind.USER, this.currentParent());
        continue;
      }
      if (statement instanceof ReturnStatement) {
        this.lowerReturn(statement as ReturnStatement);
        continue;
      }
      if (statement instanceof ForOfStatement) {
        this.lowerBindingForOf(statement as ForOfStatement);
        continue;
      }
      if (statement instanceof DeleteStatement) {
        this.lowerDelete(statement as DeleteStatement);
        continue;
      }
      if (statement instanceof Block) {
        this.checkerScopeNodes.push(statement);
        this.pushBindingFrame();
        try {
          this.lowerFullStatements((statement as Block).statements, false);
        } finally {
          this.popBindingFrame();
          this.checkerScopeNodes.pop();
        }
        continue;
      }
      if (statement instanceof IfStatement) {
        this.lowerIfStatement(statement as IfStatement);
        continue;
      }
      if (statement instanceof ForStatement) {
        this.lowerForStatement(statement as ForStatement);
        continue;
      }
      if (statement instanceof WhileStatement) {
        this.lowerWhileStatement(statement as WhileStatement);
        continue;
      }
      if (statement instanceof TryStatement) {
        this.lowerTryCatch(statement as TryStatement);
        continue;
      }
      if (statement instanceof ThrowStatement) {
        this.lowerThrow(statement as ThrowStatement);
        continue;
      }
      if (statement instanceof BreakStatement) {
        this.lowerBreak(statement as BreakStatement);
        continue;
      }
      if (statement instanceof ContinueStatement) {
        this.lowerContinue(statement as ContinueStatement);
        continue;
      }
      if (statement instanceof ExpressionStatement) {
        this.lowerDiscard(statement as ExpressionStatement);
        continue;
      }
      throw new Error('statement construct outside the ported walker window: '
        + (statement.constructor !== undefined && statement.constructor.name !== undefined
          ? statement.constructor.name : '?') + ' statement');
    }
  }

  lowerModuleBody(statements: StatementNode[]): void {
    const memberGroups = this.groupCore ? this.groupMembership(statements)
      : new Map<FunctionDeclaration, FunctionDeclaration[]>();
    const groupMembers = new Set<FunctionDeclaration>();
    const groups: FunctionDeclaration[][] = [];
    for (let i = 0; i < statements.length; i++) {
      const statement = statements[i];
      if (!(statement instanceof FunctionDeclaration)) { continue; }
      const group = memberGroups.get(statement);
      if (group !== undefined && group[0] === statement) {
        groups.push(group);
        for (let j = 0; j < group.length; j++) { groupMembers.add(group[j]); }
      }
    }
    this.hoistModuleLevelAllocs(statements, groupMembers);
    // Canonical module-init-top groups precede the ordinary statement walk.
    for (let i = 0; i < groups.length; i++) { this.lowerGroup(groups[i], true); }
    this.lowerFullStatements(statements, true);
    this.emitE7Terminals();
    this.finalizeInvocationIdentities();
    this.finalizeCellKinds();
  }

  hoistOnly(statements: StatementNode[]): void {
    this.hoistModuleLevelAllocs(statements);
  }

  lowerBodies(statements: StatementNode[]): void {
    this.lowerFullStatements(statements, true);
    this.emitE7Terminals();
    this.finalizeInvocationIdentities();
    this.finalizeCellKinds();
  }

  setCalleeExternalEntries(entries: Map<string, Map<string, OpId>>): void {
    this.calleeExternalEntries = entries;
  }

  setDeclaredParameterAnnotations(index: Map<string, Map<string, (Span | null)[]>>,
                                  sourceIds: Map<string, string>): void {
    this.declaredParameterAnnotations = index;
    this.declaredParameterSourceIds = sourceIds;
  }

  setConstructionEntries(entries: Map<string, number>): void {
    this.constructionEntries = entries;
  }

  setProjectClassFacts(facts: Map<string, ProjectClassFact>): void {
    this.projectClassFacts = facts;
  }

  setHostClassLayouts(layouts: Map<string, ClassLayout>): void {
    this.hostClassLayouts = layouts;
  }

  recordedEntriesOf(): Map<string, OpId> {
    const recorded = new Map<string, OpId>();
    this.moduleFunctionContexts.forEach((context: FunctionContext, name: string) => {
      if (this.isExported(name) && context.shapeOpId !== null
          && context.shape === InvocationShape.EXTERNAL_ENTRY_SHAPE) {
        recorded.set(name, context.shapeOpId as OpId);
      }
    });
    return recorded;
  }

  private finalizeInvocationIdentities(): void {
    const occurrences = new Map<number, number>();
    for (const op of this.ops) {
      occurrences.set(op.opId.id, (occurrences.get(op.opId.id) || 0) + 1);
    }
    for (const context of this.contextsByFunctionId.values()) {
      const identity = context.invocationOpId();
      const count = occurrences.get(identity.id) || 0;
      if (count === 1) continue;
      if (count > 1) {
        throw new Error('function id ' + context.functionId.id + ' carries ' + count
          + ' emitted ops under its reserved invocation identity ' + identity.toString()
          + " (a body's identity names exactly one invocation op)");
      }
      const materialized = this.materializeCreationIdentity(context);
      if (occurrences.get(materialized.id) !== 1) {
        throw new Error('function id ' + context.functionId.id
          + ' carries no emitted op under its materialized invocation identity '
          + materialized.toString() + ' (producer defect)');
      }
    }
  }

  private materializeCreationIdentity(context: FunctionContext): OpId {
    for (const op of this.ops) {
      if (op.kind === SemanticOpKind.CLOSURE_NEW && op.payload instanceof ClosureNewPayload
          && op.payload.function.id === context.functionId.id) {
        this.rekeyReturnIdentity(context.functionId, op.opId);
        return op.opId;
      }
      if (op.kind === SemanticOpKind.RECURSIVE_GROUP_INIT && op.payload instanceof RecursiveGroupInitPayload
          && op.payload.functions.some((fn: FunctionId): boolean => fn.id === context.functionId.id)) {
        this.rekeyReturnIdentity(context.functionId, op.opId);
        return op.opId;
      }
    }
    throw new Error('function id ' + context.functionId.id
      + ' is never called and carries no function-value creation op of its own'
      + ' (the CLOSURE_NEW of its function id or the RECURSIVE_GROUP_INIT publishing it);'
      + ' a lowered body always carries exactly one (producer defect)');
  }

  private rekeyReturnIdentity(functionId: FunctionId, identity: OpId): void {
    for (let i = 0; i < this.ops.length; i++) {
      const op = this.ops[i];
      const payload = op.payload;
      if (op.kind !== SemanticOpKind.RETURN || !(payload instanceof ReturnPayload)
          || payload.function.id !== functionId.id || payload.enclosingInvocationOpId.id === identity.id) continue;
      this.ops[i] = this.buildOpWithValue(op.opId, op.kind,
        new ReturnPayload(payload.value, payload.function, identity, payload.returnBoundaryOpId),
        op.result, op.resultType, op.operands, op.operandTypes, op.failurePolicy, op.origin);
    }
  }

  private emitExportPublish(name: string, context: FunctionContext): void {
    const functionValue = this.moduleFunctionIdentities.get(name);
    if (functionValue === undefined) {
      throw new Error("the exported function identity of '" + name
        + "' was not recorded at hoist (producer defect)");
    }
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const publishOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const publishOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(this.programSpan),
      SourceOriginKind.SYNTHETIC, anchor, null);
    this.emit(this.buildOpWith(publishOpId, SemanticOpKind.EXPORT_PUBLISH,
      new ExportPublishPayload(this.module, name, context.signature, functionValue),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, publishOrigin));
    this.emit(this.buildChildBoundary(BoundaryKind.MODULE_EXPORT, context.signature,
      functionValue, this.programSpan, publishOpId));
  }

  private emitExternalEntry(name: string, context: FunctionContext): void {
    const entryOpId = context.shapeOpId as OpId;
    const completion = context.signature.isAsync ? context.signature.returnType : null;
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(this.programSpan),
      SourceOriginKind.SYNTHETIC, anchor, null);
    this.emitTarget().push(this.buildOpWith(entryOpId, SemanticOpKind.EXTERNAL_ENTRY,
      new ExternalEntryPayload(name, context.functionId, context.signature,
        context.signature.isAsync, context.returnBoundaryOpId, completion),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
  }

  private emitEntryInvokeDelegation(): void {
    const main = this.entryMainForDelegation('the entry (the ENTRY_INVOKE delegation is main\'s call site)');
    if (main === null) {
      return;
    }
    main.assignShape(InvocationShape.SOURCE_CALL, main.callSiteOpId);
    const entryAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const entryOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const entryOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(this.programSpan),
      SourceOriginKind.SYNTHETIC, entryAnchor, null);
    const result = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const callAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const callOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(this.programSpan),
      SourceOriginKind.SYNTHETIC, callAnchor, entryOpId);
    this.emit(this.buildOpWith(entryOpId, SemanticOpKind.ENTRY_INVOKE,
      new EntryInvokePayload(this.module, main.functionId),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, entryOrigin));
    this.emit(this.buildOpWith(main.callSiteOpId, SemanticOpKind.CALL,
      new CallPayload(CallMode.DIRECT,
        new CallCalleeStatic(new LoweredBodyBinding(main.functionId, main.bodyBlock)),
        main.signature, [], main.returnBoundaryOpId, null, main.bodyBlock, null),
      result, this.entryReturn, [], [],
      FailurePolicyId.NO_DEAL_FAILURE, callOrigin));
  }

  private emitE7Terminals(): void {
    this.moduleFunctionContexts.forEach((context: FunctionContext, name: string) => {
      if (!this.isExported(name)) {
        return;
      }
      this.emitExportPublish(name, context);
      if (this.isSelectedEntryMain(name)) {
        return;
      }
      this.emitExternalEntry(name, context);
    });
    this.emitEntryInvokeDelegation();
    const pending: FunctionContext[] = [];
    for (const context of this.contextsByFunctionId.values()) {
      if (!context.returnBoundaryEmitted && context.shapeOpId !== null) {
        pending.push(context);
      }
    }
    pending.sort((left: FunctionContext, right: FunctionContext): number => left.functionId.id - right.functionId.id);
    for (const context of pending) {
      context.returnBoundaryEmitted = true;
      const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
      const input = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
      const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(this.programSpan),
        SourceOriginKind.SYNTHETIC, anchor, context.shapeOpId);
      this.emit(this.buildOpWith(context.returnBoundaryOpId, SemanticOpKind.BOUNDARY,
        new BoundaryPayload(this.returnBoundaryKind(context), context.signature.returnType, input,
          new RuntimeValidation('runtime-validation')),
        null, null, [], [], ModuleLowerer.descriptorKindPolicy(context.signature.returnType), origin));
    }
  }

  private lastBuiltUnit: LoweredModuleUnit | null = null;

  get lastUnit(): LoweredModuleUnit {
    if (this.lastBuiltUnit === null) {
      throw new Error('buildUnit was not called');
    }
    return this.lastBuiltUnit;
  }

  buildUnit(imports: ModuleId[], profile: SemanticProfile, interfaceHash: string,
            capabilityRegistryHash: string): LoweredModuleUnit {
    if (imports === null) {
      throw new Error('imports must not be null');
    }
    if (profile === null) {
      throw new Error('profile must not be null');
    }
    if (interfaceHash === null) {
      throw new Error('interfaceHash must not be null');
    }
    if (capabilityRegistryHash === null) {
      throw new Error('capabilityRegistryHash must not be null');
    }
    const moduleInitAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const moduleInitOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const moduleInitOrigin = new SourceOrigin(this.sourceId,
      this.toSourceSpan(this.programSpan), SourceOriginKind.SYNTHETIC, moduleInitAnchor, null);
    this.emitTarget().push(this.buildOpWith(moduleInitOpId, SemanticOpKind.MODULE_INIT,
      new ModuleInitPayload(this.module, imports, this.moduleInitBlock),
      null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, moduleInitOrigin));
    const produced = this.ops.slice();
    const claims = new Set<SemanticCapability>([
      SemanticCapability.FOUNDATION_VALUES, SemanticCapability.DESCRIPTORS,
      SemanticCapability.BOUNDARIES, SemanticCapability.CONTAINERS_AND_STRINGS,
      SemanticCapability.EVALUATION_ORDER, SemanticCapability.BINDINGS,
      SemanticCapability.CALLS, SemanticCapability.STDLIB_SEMANTICS,
      SemanticCapability.CLASSES, SemanticCapability.MODULES
    ]);
    const coverage = new Map<ConstructKind, SemanticOpKind[]>();
    coverage.set(ConstructKind.SCALAR_LITERAL, ConstructKind.SCALAR_LITERAL.mappedOpKinds);
    coverage.set(ConstructKind.IDENTIFIER, ConstructKind.IDENTIFIER.mappedOpKinds);
    coverage.set(ConstructKind.UNARY_ARITHMETIC_COMPARISON, ConstructKind.UNARY_ARITHMETIC_COMPARISON.mappedOpKinds);
    coverage.set(ConstructKind.CHECKED_ASSERTION, ConstructKind.CHECKED_ASSERTION.mappedOpKinds);
    coverage.set(ConstructKind.STRING_CONCAT_TEMPLATE, ConstructKind.STRING_CONCAT_TEMPLATE.mappedOpKinds);
    coverage.set(ConstructKind.CALL, ConstructKind.CALL.mappedOpKinds);
    coverage.set(ConstructKind.CROSS_MODULE_CALL, ConstructKind.CROSS_MODULE_CALL.mappedOpKinds);
    coverage.set(ConstructKind.MEMBER_ACCESS, ConstructKind.MEMBER_ACCESS.mappedOpKinds);
    coverage.set(ConstructKind.INDEX_ACCESS, ConstructKind.INDEX_ACCESS.mappedOpKinds);
    coverage.set(ConstructKind.ARRAY_OBJECT_LITERAL, ConstructKind.ARRAY_OBJECT_LITERAL.mappedOpKinds);
    coverage.set(ConstructKind.CLASS_OBJECT_LITERAL, ConstructKind.CLASS_OBJECT_LITERAL.mappedOpKinds);
    coverage.set(ConstructKind.FUNCTION_DECLARATION_EXPRESSION, ConstructKind.FUNCTION_DECLARATION_EXPRESSION.mappedOpKinds);
    coverage.set(ConstructKind.ASSIGNMENT, ConstructKind.ASSIGNMENT.mappedOpKinds);
    coverage.set(ConstructKind.DELETE, ConstructKind.DELETE.mappedOpKinds);
    coverage.set(ConstructKind.HAS, ConstructKind.HAS.mappedOpKinds);
    coverage.set(ConstructKind.AWAIT_ASYNC_CALL, ConstructKind.AWAIT_ASYNC_CALL.mappedOpKinds);
    coverage.set(ConstructKind.VARIABLE_DECLARATION, ConstructKind.VARIABLE_DECLARATION.mappedOpKinds);
    coverage.set(ConstructKind.RETURN_EXPRESSION_STATEMENT, ConstructKind.RETURN_EXPRESSION_STATEMENT.mappedOpKinds);
    coverage.set(ConstructKind.IF_WHILE_FOR_FOR_OF, ConstructKind.IF_WHILE_FOR_FOR_OF.mappedOpKinds);
    coverage.set(ConstructKind.BREAK_CONTINUE, ConstructKind.BREAK_CONTINUE.mappedOpKinds);
    coverage.set(ConstructKind.TRY_CATCH_THROW, ConstructKind.TRY_CATCH_THROW.mappedOpKinds);
    coverage.set(ConstructKind.CLASS_DECLARATION, ConstructKind.CLASS_DECLARATION.mappedOpKinds);
    coverage.set(ConstructKind.IMPORT_EXPORT_ENTRY, ConstructKind.IMPORT_EXPORT_ENTRY.mappedOpKinds);
    coverage.set(ConstructKind.STDLIB_TIME_NOW_MILLIS, ConstructKind.STDLIB_TIME_NOW_MILLIS.mappedOpKinds);
    const classLayoutsMap = new Map<string, ClassLayout>();
    this.classLayouts.forEach((layout: ClassLayout, classId: ClassId) => {
      classLayoutsMap.set(classId.text(), layout);
    });
    const functionsMap = new Map<FunctionId, LoweredFunction>(this.functions);
    const registryBindings = this.registry.bindings();
    const bodyTable = new StructuredBodyTable(this.blockOps, this.opBlocks);
    const factoryMap = new Map<ClassFactoryId, OpId>();
    this.factoryRegistry.forEach((value: OpId, key: number) => {
      factoryMap.set(new ClassFactoryId(key), value);
    });
    const factoryRegistry = new ClassFactoryRegistry(factoryMap);
    const bindingFacts = new ClassBindingFacts(this.parameterBindings, this.importAliasBindings);
    const exportedTexts: string[] = [];
    this.exportedClassIds.forEach((classId: ClassId) => {
      exportedTexts.push(classId.text());
    });
    const jsonableTexts: string[] = [];
    this.jsonableClassTexts.forEach((text: string) => {
      jsonableTexts.push(text);
    });
    const unit = new LoweredModuleUnit(
      LoweredModuleUnit.FORMAT_VERSION, profile, this.module, interfaceHash,
      LoweringContextHash.of(profile, capabilityRegistryHash), claims, coverage,
      classLayoutsMap, functionsMap,
      new ModuleInitPlan(imports, this.moduleInitBlock),
      ExportPlan.empty(), registryBindings, this.ops.slice(), bodyTable,
      factoryRegistry, bindingFacts, exportedTexts, jsonableTexts);
    this.lastBuiltUnit = unit;
    return unit;
  }

  opsList(): SemanticOp[] {
    return this.ops.slice();
  }

  bodyTableOf(): StructuredBodyTable {
    return new StructuredBodyTable(this.blockOps, this.opBlocks);
  }

  private classIdOf(declaration: ClassDeclaration): ClassId {
    const scope = this.currentCheckerScope();
    const symbol = scope === null ? null : scope.resolve(declaration.name);
    if (!(symbol instanceof ClassSymbol)) {
      throw new Error("class declaration '" + declaration.name
        + "' has no checked ClassSymbol (a missing checker fact is a producer defect)");
    }
    return new ClassId(DescriptorService.semanticModulePath(symbol.identity), symbol.symbolName);
  }

  private classDescriptorOf(name: string): RuntimeDescriptor {
    const scope = this.currentCheckerScope();
    const symbol = scope === null ? null : scope.resolve(name);
    if (!(symbol instanceof ClassSymbol)) {
      throw new Error("class declaration '" + name
        + "' has no checked ClassSymbol (a missing checker fact is a producer defect)");
    }
    return DescriptorService.describe(Types.classType(symbol.symbolName, symbol.identity,
      Types.providerModuleOf(symbol.modulePath)));
  }

  private fieldTypeOf(node: TypeNode): DealType {
    if (node instanceof NamedType) {
      return this.resolveNamedFieldType(node as NamedType);
    }
    if (node instanceof QualifiedType) {
      return this.resolveQualifiedFieldType(node as QualifiedType);
    }
    if (node instanceof ArrayTypeNode) {
      return Types.array(this.fieldTypeOf((node as ArrayTypeNode).elementType), node.readonly);
    }
    if (node instanceof NullableType) {
      const nullable = node as NullableType;
      return Types.withNullish(this.fieldTypeOf(nullable.innerType), nullable.undefinedMember, true);
    }
    if (node instanceof FunctionTypeNode) {
      const fn = node as FunctionTypeNode;
      const paramTypes: DealType[] = [];
      for (let i = 0; i < fn.params.length; i++) {
        paramTypes.push(this.fieldTypeOf(fn.params[i].type));
      }
      return new TypeFunc(paramTypes, this.fieldTypeOf(fn.returnType), fn.isAsync);
    }
    throw new Error('unexpected type annotation node shape');
  }

  private resolveNamedFieldType(named: NamedType): DealType {
    const name = named.name;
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
    if (name === 'undefined') {
      return TypeUndefined.INSTANCE;
    }
    if (name === 'unknown') {
      return TypeUnknown.INSTANCE;
    }
    if (name === 'never') {
      return TypeNever.INSTANCE;
    }
    if (name === 'void') {
      return TypeVoid.INSTANCE;
    }
    if (name === 'Error') {
      return Types.classType('Error', NameResolver.intrinsicErrorIdentity(), null);
    }
    const symbol = this.resolveScopeName(name);
    if (symbol instanceof ClassSymbol) {
      return Types.classType(symbol.symbolName, symbol.identity,
        Types.providerModuleOf(symbol.modulePath));
    }
    throw new Error("class-field type annotation names unknown type '" + name + "'");
  }

  private resolveQualifiedFieldType(qualified: QualifiedType): DealType {
    const moduleSym = this.resolveScopeName(qualified.moduleName);
    if (moduleSym instanceof ModuleSymbol) {
      const exported = (moduleSym as ModuleSymbol).exports.get(qualified.typeName);
      if (exported !== undefined) {
        return exported;
      }
      const cls = (moduleSym as ModuleSymbol).classSymbols.get(qualified.typeName);
      if (cls !== undefined) {
        return Types.classType(cls.symbolName, cls.identity,
          Types.providerModuleOf(cls.modulePath));
      }
    }
    const symbol = this.resolveScopeName(qualified.typeName);
    if (symbol instanceof ClassSymbol) {
      return Types.classType(symbol.symbolName, symbol.identity,
        Types.providerModuleOf(symbol.modulePath));
    }
    throw new Error("qualified class-field type annotation names unknown type '"
      + qualified.moduleName + '.' + qualified.typeName + "'");
  }

  private resolveScopeName(name: string): Object | null {
    const scope = this.currentCheckerScope();
    return scope === null ? null : scope.resolve(name);
  }

  private hoistModuleLevelClassLayouts(statements: StatementNode[]): void {
    for (let i = 0; i < statements.length; i++) {
      let statement = statements[i];
      if (statement instanceof ExportDeclaration) {
        statement = (statement as ExportDeclaration).declaration;
      }
      if (!(statement instanceof ClassDeclaration)) {
        continue;
      }
      const declaration = statement as ClassDeclaration;
      const classId = this.classIdOf(declaration);
      if (this.classLayoutPlans.has(classId)) {
        throw new Error("duplicate class declaration '" + declaration.name
          + "' (a fact defect)");
      }
      const plan = this.computeClassLayout(classId, declaration);
      this.classLayoutPlans.set(classId, plan);
      this.classLayouts.set(classId, plan.layout);
    }
  }

  private computeClassLayout(classId: ClassId, declaration: ClassDeclaration): ClassLayoutPlan {
    const fields: ClassFieldLayout[] = [];
    const descriptors = new Map<string, RuntimeDescriptor>();
    for (let i = 0; i < declaration.fields.length; i++) {
      const field = declaration.fields[i];
      const fieldType = this.fieldTypeOf(field.type);
      const descriptor = DescriptorService.describe(fieldType);
      fields.push(new ClassFieldLayout(field.name, descriptor, !field.optional,
        ConstructionProvider.LOCAL, field.readonly));
      descriptors.set(field.name, descriptor);
    }
    return new ClassLayoutPlan(new ClassLayout(classId, fields), declaration, descriptors);
  }

  private lowerClassDeclaration(declaration: ClassDeclaration, exported: boolean,
                                sourceOrdinal: number): void {
    if (this.hoistedClassDeclarations.has(declaration)) {
      return;
    }
    const classId = this.classIdOf(declaration);
    let plan = this.classLayoutPlans.get(classId);
    if (plan === undefined) {
      plan = this.computeClassLayout(classId, declaration);
      this.classLayoutPlans.set(classId, plan);
      this.classLayouts.set(classId, plan.layout);
    }
    if (declaration.isJsonable()) {
      this.jsonableClassTexts.add(classId.text());
      this.lowerJsonFunctions(declaration, plan.layout);
    }
    if (!exported) {
      return;
    }
    this.exportedClassIds.add(classId);
    const callerOpRef = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const result = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(declaration.span),
      SourceOriginKind.SYNTHETIC, anchor, null);
    this.emitTarget().push(this.buildOpWith(opId, SemanticOpKind.CLASS_FACTORY,
      new ClassFactoryPayload(classId, callerOpRef),
      result, this.classDescriptorOf(declaration.name), [], [],
      FailurePolicyId.CLASS_CONSTRUCTION, origin));
    const entry = this.constructionEntries === null ? sourceOrdinal : this.constructionEntries.get(declaration.name);
    if (entry === undefined) { throw new Error('Missing construction entry: ' + declaration.name); }
    this.factoryRegistry.set(entry, opId);
  }

  private lowerJsonFunctions(declaration: ClassDeclaration, layout: ClassLayout): void {
    const scope = this.currentCheckerScope();
    const fromSymbol = scope === null ? null
      : scope.resolve(declaration.name + '$fromJson');
    const toSymbol = scope === null ? null
      : scope.resolve(declaration.name + '$toJson');
    if (!(fromSymbol instanceof FunctionSymbol) || !(toSymbol instanceof FunctionSymbol)) {
      throw new Error("the @jsonable class '" + declaration.name
        + "' has no checked $fromJson/$toJson function symbols (a fact defect)");
    }
    const fromSignature = ContainerPayloadDescriptors.resultDescriptorOf(
      (fromSymbol as FunctionSymbol).funcType) as DescFunc;
    const toSignature = ContainerPayloadDescriptors.resultDescriptorOf(
      (toSymbol as FunctionSymbol).funcType) as DescFunc;
    this.lowerJsonFunction(declaration, layout, fromSignature,
      fromSignature.paramTypes[0], fromSignature.returnType,
      FailurePolicyId.JSON_FROM_NULL, true);
    this.lowerJsonFunction(declaration, layout, toSignature,
      toSignature.paramTypes[0], toSignature.returnType,
      FailurePolicyId.JSON_TO_ERROR, false);
  }

  private lowerJsonFunction(declaration: ClassDeclaration, layout: ClassLayout,
                            signature: DescFunc, parameterDescriptor: RuntimeDescriptor,
                            jsonResultType: RuntimeDescriptor, jsonPolicy: FailurePolicyId,
                            fromJson: boolean): void {
    const helperName = declaration.name + (fromJson ? '$fromJson' : '$toJson');
    const helperContext = this.moduleFunctionContexts.get(helperName);
    const bodyBlock = helperContext !== undefined ? helperContext.bodyBlock : this.allocateBlock();
    const functionId = helperContext !== undefined
      ? helperContext.functionId : this.ids.nextFunctionId(this.module, this.nextOrdinal++, 0);
    let closureIdentity: ValueId;
    let helperBinding: BindingId | null = null;
    if (helperContext !== undefined) {
      const hoisted = this.frameEntryOf(helperName);
      if (hoisted === null) {
        throw new Error('hoisted @jsonable helper registration missing for \'' + helperName
          + '\' (producer defect)');
      }
      helperBinding = hoisted.cell.id;
      const identity = this.functionIdentity.get(hoisted.incarnation);
      if (identity === undefined) {
        throw new Error('pre-assigned @jsonable helper identity missing for \'' + helperName
          + '\' (producer defect)');
      }
      closureIdentity = identity;
    } else {
      closureIdentity = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    }
    const bodyOps: SemanticOp[] = [];
    this.emitTargets.push(bodyOps);
    this.blockStack.push(bodyBlock);
    try {
      const parameterBinding = this.ids.nextBindingId(this.module, this.nextOrdinal++, 0);
      const incarnation = new BindingCoreIncarnation(0, bodyBlock, BindingCellKind.DIRECT,
        true, BindingProducer.FOR_EACH, false);
      this.parameterBindings.add(parameterBinding);
      const allocAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
      const allocOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      const allocOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(declaration.span),
        SourceOriginKind.SYNTHETIC, allocAnchor, null);
      this.emit(this.buildOpWith(allocOpId, SemanticOpKind.BINDING_ALLOC,
        new BindingAllocPayload(parameterBinding, bodyBlock, true,
          this.cellKinds.cellKindOf(incarnation), 0),
        null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, allocOrigin));
      const loadValue = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
      const loadAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
      const loadOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      const loadOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(declaration.span),
        SourceOriginKind.SYNTHETIC, loadAnchor, null);
      this.emit(this.buildOpWith(loadOpId, SemanticOpKind.BINDING_LOAD,
        new BindingLoadPayload(parameterBinding, 0),
        loadValue, parameterDescriptor, [], [], FailurePolicyId.NO_DEAL_FAILURE, loadOrigin));
      const jsonResult = this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
      const jsonAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
      const jsonOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
      const jsonOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(declaration.span),
        SourceOriginKind.SYNTHETIC, jsonAnchor, null);
      const payload = fromJson
        ? new JsonFromClassPayload(layout, loadValue)
        : new JsonToClassPayload(loadValue, layout);
      this.emit(this.buildOpWith(jsonOpId,
        fromJson ? SemanticOpKind.JSON_FROM_CLASS : SemanticOpKind.JSON_TO_CLASS,
        payload, jsonResult, jsonResultType, [], [], jsonPolicy, jsonOrigin));
      if (helperContext !== undefined) {
        const returnAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
        const returnOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
        const returnOrigin = new SourceOrigin(this.sourceId,
          this.toSourceSpan(declaration.span), SourceOriginKind.SYNTHETIC, returnAnchor, null);
        this.ensureReturnBoundary(helperContext, jsonResult, declaration.span, returnOpId);
        this.emit(this.buildOpWith(returnOpId, SemanticOpKind.RETURN,
          new ReturnPayload(jsonResult, helperContext.functionId,
            helperContext.invocationOpId(), helperContext.returnBoundaryOpId),
          null, null, [], [], FailurePolicyId.NO_DEAL_FAILURE, returnOrigin));
        this.terminateBlock();
      }
    } finally {
      this.blockStack.pop();
      this.emitTargets.pop();
    }
    const closureAnchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const closureOpId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const binding = new LoweredBodyBinding(functionId, bodyBlock);
    const closureOrigin = new SourceOrigin(this.sourceId, this.toSourceSpan(declaration.span),
      SourceOriginKind.SYNTHETIC, closureAnchor, this.currentParent());
    this.emit(this.buildOpWith(closureOpId, SemanticOpKind.CLOSURE_NEW,
      new ClosureNewPayload(functionId, signature, [], binding),
      closureIdentity, signature, [], [], FailurePolicyId.NO_DEAL_FAILURE, closureOrigin));
    if (helperBinding !== null) {
      this.emitUserNullOp(SemanticOpKind.BINDING_INIT,
        new BindingInitPayload(helperBinding, 0, closureIdentity),
        declaration.span, FailurePolicyId.NO_DEAL_FAILURE);
    }
    this.functions.set(functionId, new LoweredFunction(functionId, signature, [],
      bodyBlock, helperName));
    this.registerDeclaredBody(new FunctionAllocationIdentity(closureIdentity.id),
      functionId, bodyBlock);
    for (let i = 0; i < bodyOps.length; i++) {
      this.emitTarget().push(bodyOps[i]);
    }
  }

  private lowerFieldRead(access: MemberAccessExpr, classType: TypeClass,
                         slot: ValueId | null): ValueId {
    const classId = new ClassId(DescriptorService.semanticModulePath(classType.identity),
      classType.name);
    const classDescriptor = DescriptorService.describe(classType);
    const refined = this.checks.narrowedReads.has(access);
    const readType = refined ? this.checks.declaredPropertyTypes.get(access) : this.checkedType(access);
    if (readType === undefined) {
      throw new Error('Missing declared field layout');
    }
    const resultDescriptor = ContainerPayloadDescriptors.resultDescriptorOf(readType);
    const savedReceiver = this.optionalValues.get(access.obj);
    const receiver = savedReceiver === undefined ? this.lowerExpressionCore(access.obj, null)
      : this.emitBuiltinLoad(savedReceiver, this.valueDescriptorOf(this.checkedType(access.obj)), access.obj.span, null);
    const result = !refined && slot !== null ? slot : this.ids.nextValueId(this.module, this.nextOrdinal++, 0);
    const anchor = this.ids.nextAnchorId(this.module, this.nextOrdinal++, 0);
    const opId = this.ids.nextOpId(this.module, this.nextOrdinal++, 0);
    const receiverBoundary = this.buildNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.UNTYPED_CLASS_INPUT, classDescriptor, receiver,
        new RuntimeValidation('runtime-validation')),
      access.span, ModuleLowerer.descriptorKindPolicy(classDescriptor),
      SourceOriginKind.SYNTHETIC, opId);
    const fieldBoundary = this.buildNullOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.OPTIONAL_FIELD_READ, resultDescriptor, result,
        new RuntimeValidation('runtime-validation')),
      access.span, ModuleLowerer.descriptorKindPolicy(resultDescriptor),
      SourceOriginKind.SYNTHETIC, opId);
    const origin = new SourceOrigin(this.sourceId, this.toSourceSpan(access.span),
      SourceOriginKind.USER, anchor, this.currentParent());
    this.emit(this.buildOpWith(opId, SemanticOpKind.FIELD_READ,
      new FieldReadPayload(receiver, classId, access.field),
      result, resultDescriptor, [], [], FailurePolicyId.NO_DEAL_FAILURE, origin));
    this.emit(receiverBoundary);
    this.emit(fieldBoundary);
    this.registerDynamicMaterialization(result, opId, resultDescriptor);
    if (!refined) {
      return result;
    }
    const refinedDescriptor = ContainerPayloadDescriptors.resultDescriptorOf(this.checkedType(access));
    const admitted = this.emitOperandOp(SemanticOpKind.BOUNDARY,
      new BoundaryPayload(BoundaryKind.NARROWED_READ, refinedDescriptor, result,
        new RuntimeValidation('runtime-validation')),
      [result], [resultDescriptor], access.span, refinedDescriptor,
      ModuleLowerer.descriptorKindPolicy(refinedDescriptor), slot);
    this.registerDynamicMaterialization(admitted, this.producerOpId(admitted), refinedDescriptor);
    return admitted;
  }
}
