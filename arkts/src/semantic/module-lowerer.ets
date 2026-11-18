// ModuleLowerer — port of SemanticLowerer.ModuleLowerer: the per-module
// lowering walker emitting the executable IR. Ported method-by-method from
// the JVM class; this file grows as the walkers land.

import {
  BindingId, BlockId, FunctionId, ModuleId, OpId, ValueId
} from './ir/ids';
import {
  BindingGeneration, BindingCellKind, SemanticCapability
} from './ir/selectors';
import { DescFunc, RuntimeDescriptor } from './ir/runtime-descriptor';
import { ClassLayout, FunctionExecutionBinding } from './ir/execution-binding';
import {
  LoweredFunction, LoweredModuleUnit, ClassFactoryRegistry
} from './ir/lowered-module-unit';
import {
  ClassBindingFacts, ExportPlan, ModuleInitPlan, StructuredBodyTable,
  SemanticProfile, ExternalModuleKind, InitializationMode, ResolvedImport,
  ExportInterface
} from './ir/module-tail';
import { ConstructKind } from './ir/construct-kind';
import { SemanticOpKind } from './ir/semantic-op-kind';
import { SemanticOp, OperationContractSnapshot, InternalResultType } from './ir/semantic-op';
import {
  KindPayload, BranchPayload, LoopPayload, ForEachPayload, TryCatchPayload,
  StdlibCallPayload, UnaryPayload, BinaryPayload
} from './ir/kind-payload';
import { SourceOrigin, SourceSpan, AnchorId, SourceOriginKind } from './ir/source-origin';
import { SemanticIdAllocator } from './ir/id-allocator';
import { ClassId } from './ir/ids';
import { FailurePolicyId, BoundaryKind } from './ir/ir-enums';
import { ProgramNode, StatementNode, Block, ExpressionNode } from '../ast/nodes';
import { CheckResult } from '../checker/check-result';
import { Span } from '../ast/nodes';
import { ClosedSelector } from './ir/selectors';
import { DealType } from '../types/types';
import { ContractSnapshotCanonicalizer } from './ir/contract-canonicalizer';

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

export class ModuleLowerer {
  private readonly module: ModuleId;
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
  private readonly variableBindings: Map<Object, BindingId> = new Map<Object, BindingId>();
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
  private readonly factoryRegistry: Map<number, OpId> = new Map<number, OpId>();
  private readonly parameterBindings: Set<BindingId> = new Set<BindingId>();
  private readonly importAliasBindings: Set<BindingId> = new Set<BindingId>();
  private readonly importAliasCells: Map<string, BindingId> = new Map<string, BindingId>();
  private readonly blockStack: BlockId[] = [];
  private readonly emitTargets: SemanticOp[][] = [];
  private readonly programSpan: Span;

  constructor(module: ModuleId, sourceId: string, checks: CheckResult,
              ids: SemanticIdAllocator, bindingCore: boolean, closureCore: boolean,
              groupCore: boolean, proofAnalysis: boolean, creationRuleAnalysis: boolean,
              shapeMapAnalysis: boolean, programSpan: Span, fullProgram: boolean,
              classCore: boolean) {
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

  private buildOpWith(opId: OpId, kind: SemanticOpKind, payload: KindPayload,
                      result: ValueId | null,
                      resultType: RuntimeDescriptor | InternalResultType | null,
                      operands: ValueId[], operandTypes: RuntimeDescriptor[],
                      failurePolicy: FailurePolicyId, origin: SourceOrigin): SemanticOp {
    const placeholder = this.contractOf(kind, payload, resultType, operandTypes, failurePolicy,
      'placeholder');
    const digest = ContractSnapshotCanonicalizer.digest(placeholder);
    const contract = this.contractOf(kind, payload, resultType, operandTypes, failurePolicy,
      digest);
    return new SemanticOp(opId, kind, origin, result, resultType, operands,
      operandTypes, payload, failurePolicy, contract);
  }

  private contractOf(kind: SemanticOpKind, payload: KindPayload,
                     resultType: RuntimeDescriptor | InternalResultType | null,
                     operandTypes: RuntimeDescriptor[], failurePolicy: FailurePolicyId,
                     digest: string): OperationContractSnapshot {
    let selector: ClosedSelector | null = null;
    if (payload instanceof StdlibCallPayload) {
      selector = payload.selector();
    } else if (payload instanceof UnaryPayload) {
      selector = payload.selector;
    } else if (payload instanceof BinaryPayload) {
      selector = payload.selector;
    }
    return new OperationContractSnapshot(OperationContractSnapshot.VERSION, kind, resultType,
      operandTypes, selector, payload, failurePolicy, [], digest);
  }

  private toSourceSpan(span: Span): SourceSpan {
    return new SourceSpan(span.file, span.startLine, span.startColumn,
      span.endLine, span.endColumn, span.startScalarOffset, span.endScalarOffset);
  }

  private checkedType(expr: Object): DealType {
    const type = this.checks.typeMap.get(expr as ExpressionNode);
    if (type === undefined || type === null) {
      throw new Error('checked type missing (a missing checker fact is a producer '
        + 'defect — never an invented op)');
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
}
