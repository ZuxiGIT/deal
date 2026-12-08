// ChainOperandCompletion — port of the chain-operand index: which child
// producers a chain (ASSIGN/DELETE) executes before its children.

import { BlockId, OpId, ValueId } from '../semantic/ir/ids';
import { SemanticOp } from '../semantic/ir/semantic-op';
import { LoweredModuleUnit } from '../semantic/ir/lowered-module-unit';
import {
  KindPayload, AssignPayload, DeletePayload, ArrayNewPayload, CallPayload,
  AsyncStartPayload, CallbackInvokePayload, ExternalEntryPayload, AwaitPayload,
  IndexReadPayload, ReturnPayload, StdlibCallPayload, ExportPublishPayload,
  MemberReadPayload, OptionalReadPayload, FieldReadPayload, FieldWritePayload,
  FieldDeletePayload, EntryInvokePayload, ClassNewPayload, BranchPayload, LoopPayload,
  ForEachPayload, TryCatchPayload
} from '../semantic/ir/kind-payload';
import { AsyncTokenId, AsyncTokenAlias, AsyncTokenCanonical } from '../semantic/ir/async-token-id';

export class ChainOperandCompletion {
  static index(unit: LoweredModuleUnit): ChainIndex {
    return new ChainIndex(unit, ChainOperandCompletion.structuralOwners(unit));
  }

  static structuralOwners(unit: LoweredModuleUnit): Set<OpId> {
    const owned = new Set<OpId>();
    const children = new Map<OpId, SemanticOp[]>();
    for (let i = 0; i < unit.ops.length; i++) {
      const op = unit.ops[i];
      if (op.origin.parentOpId !== null) {
        let list = children.get(op.origin.parentOpId as OpId);
        if (list === undefined) {
          list = [];
          children.set(op.origin.parentOpId as OpId, list);
        }
        list.push(op);
      }
    }
    for (let i = 0; i < unit.ops.length; i++) {
      const op = unit.ops[i];
      const payload = op.payload;
      if (payload instanceof AssignPayload) {
        (payload as AssignPayload).childOps.forEach((id: OpId) => owned.add(id));
      } else if (payload instanceof DeletePayload) {
        (payload as DeletePayload).childOps.forEach((id: OpId) => owned.add(id));
      } else if (payload instanceof ArrayNewPayload) {
        (payload as ArrayNewPayload).elementBoundaryOpIds.forEach((id: OpId) => owned.add(id));
      } else if (payload instanceof CallPayload) {
        const call = payload as CallPayload;
        call.parameterBoundaryOpIds.forEach((id: OpId) => owned.add(id));
        if (call.returnBoundaryOpId !== null) {
          owned.add(call.returnBoundaryOpId);
        }
        if (call.dynamicReturnBoundary !== null) {
          owned.add(call.dynamicReturnBoundary.dealBodyBoundaryOpId);
          owned.add(call.dynamicReturnBoundary.hostBoundaryOpId);
          owned.add(call.dynamicReturnBoundary.externalBoundaryOpId);
        }
      } else if (payload instanceof AsyncStartPayload) {
        const start = payload as AsyncStartPayload;
        start.parameterBoundaryOpIds.forEach((id: OpId) => owned.add(id));
        if (start.returnBoundaryOpId !== null) {
          owned.add(start.returnBoundaryOpId);
        }
      } else if (payload instanceof CallbackInvokePayload) {
        const callback = payload as CallbackInvokePayload;
        callback.parameterBoundaryOpIds.forEach((id: OpId) => owned.add(id));
        owned.add(callback.returnBoundaryOpId);
      } else if (payload instanceof ExternalEntryPayload) {
        owned.add((payload as ExternalEntryPayload).returnBoundaryOpId);
      } else if (payload instanceof AwaitPayload) {
        owned.add((payload as AwaitPayload).completionBoundaryOpId);
      } else if (payload instanceof IndexReadPayload) {
        owned.add((payload as IndexReadPayload).elementBoundaryOpId);
      } else if (payload instanceof ReturnPayload) {
        owned.add((payload as ReturnPayload).returnBoundaryOpId);
      } else if (payload instanceof ClassNewPayload) {
        const classNew = payload as ClassNewPayload;
        for (let j = 0; j < classNew.fieldBoundaries.length; j++) {
          owned.add(classNew.fieldBoundaries[j].boundaryOpId);
        }
      } else if (payload instanceof StdlibCallPayload
          || payload instanceof ExportPublishPayload
          || payload instanceof MemberReadPayload
          || payload instanceof OptionalReadPayload
          || payload instanceof FieldReadPayload
          || payload instanceof FieldWritePayload
          || payload instanceof FieldDeletePayload) {
        const list = children.get(op.opId);
        if (list !== undefined) {
          for (let j = 0; j < list.length; j++) {
            if (list[j].kind.name === 'BOUNDARY') {
              owned.add(list[j].opId);
            }
          }
        }
      } else if (payload instanceof EntryInvokePayload) {
        const list = children.get(op.opId);
        if (list !== undefined) {
          for (let j = 0; j < list.length; j++) {
            if (list[j].kind.name === 'CALL') {
              owned.add(list[j].opId);
            }
          }
        }
      }
    }
    return owned;
  }
}

export class ChainIndex {
  private readonly unit: LoweredModuleUnit;
  private readonly structuralOwned: Set<OpId>;
  private readonly opsById = new Map<OpId, SemanticOp>();
  private readonly order = new Map<OpId, number>();
  private readonly producers = new Map<number, SemanticOp[]>();
  private readonly opBlocks: Map<OpId, BlockId>;
  private readonly blockOwners = new Map<BlockId, SemanticOp>();
  private readonly starts = new Map<number, SemanticOp>();
  private readonly closures = new Map<OpId, SemanticOp[]>();

  constructor(unit: LoweredModuleUnit, structuralOwned: Set<OpId>) {
    this.unit = unit;
    this.structuralOwned = new Set<OpId>(structuralOwned);
    this.opBlocks = unit.bodyTable.opBlocks;
    const ops = unit.ops;
    for (let i = 0; i < ops.length; i++) {
      const op = ops[i];
      if (!this.opsById.has(op.opId)) {
        this.opsById.set(op.opId, op);
      }
      if (!this.order.has(op.opId)) {
        this.order.set(op.opId, i);
      }
      if (op.result instanceof ValueId) {
        const value = op.result as ValueId;
        let list = this.producers.get(value.id);
        if (list === undefined) {
          list = [];
          this.producers.set(value.id, list);
        }
        list.push(op);
      }
      const result = op.result;
      if (op.kind.name === 'ASYNC_START' && result instanceof AsyncTokenCanonical
          && !this.starts.has(result.tokenId())) {
        this.starts.set(result.tokenId(), op);
      }
      const payload = op.payload;
      if (payload instanceof BranchPayload) {
        this.blockOwners.set((payload as BranchPayload).selectedBlock, op);
        if ((payload as BranchPayload).alternateBlock !== null) {
          this.blockOwners.set((payload as BranchPayload).alternateBlock as BlockId, op);
        }
      } else if (payload instanceof LoopPayload) {
        const loop = payload as LoopPayload;
        if (loop.initBlock !== null) {
          this.blockOwners.set(loop.initBlock, op);
        }
        this.blockOwners.set(loop.bodyBlock, op);
        if (loop.updateBlock !== null) {
          this.blockOwners.set(loop.updateBlock, op);
        }
      } else if (payload instanceof ForEachPayload) {
        this.blockOwners.set((payload as ForEachPayload).body, op);
      } else if (payload instanceof TryCatchPayload) {
        const tryCatch = payload as TryCatchPayload;
        this.blockOwners.set(tryCatch.tryBlock, op);
        this.blockOwners.set(tryCatch.catchBlock, op);
      }
    }
  }

  structuralOwnersOf(): Set<OpId> {
    return this.structuralOwned;
  }

  registerChainOperandOwners(skipSet: Set<OpId>): void {
    for (let i = 0; i < this.unit.ops.length; i++) {
      const op = this.unit.ops[i];
      const payload = op.payload;
      let children: OpId[] = [];
      if (payload instanceof AssignPayload) {
        children = (payload as AssignPayload).childOps;
      } else if (payload instanceof DeletePayload) {
        children = (payload as DeletePayload).childOps;
      }
      for (let j = 0; j < children.length; j++) {
        const child = this.opsById.get(children[j]);
        if (child !== undefined) {
          const producers = this.operandProducersOf(child);
          for (let k = 0; k < producers.length; k++) {
            skipSet.add(producers[k].opId);
          }
        }
      }
    }
  }

  operandProducersOf(child: SemanticOp): SemanticOp[] {
    let closure = this.closures.get(child.opId);
    if (closure === undefined) {
      closure = this.computeClosure(child);
      this.closures.set(child.opId, closure);
    }
    return closure;
  }

  private precedingProducer(value: ValueId, before: number): SemanticOp | null {
    const history = this.producers.get(value.id);
    if (history === undefined) {
      return null;
    }
    let low = 0;
    let high = history.length;
    while (low < high) {
      const mid = Math.floor((low + high) / 2);
      if ((this.order.get(history[mid].opId) as number) < before) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low === 0 ? null : history[low - 1];
  }

  private computeClosure(child: SemanticOp): SemanticOp[] {
    const before = this.order.get(child.opId);
    const orderBefore = before === undefined ? 2147483647 : before;
    const childBlock = this.opBlocks.get(child.opId);
    const childBlockOrNull = childBlock === undefined ? null : childBlock;
    const closure: SemanticOp[] = [];
    const done = new Set<number>();
    const work: ValueId[] = [];
    // AWAIT's token is not an operand. Complete its canonical publishing start
    // and arguments at the RHS position, after receiver and key.
    const payload = child.payload;
    if (payload instanceof AwaitPayload) {
      let token: AsyncTokenId = payload.token;
      while (token instanceof AsyncTokenAlias) {
        token = token.referent;
      }
      if (token instanceof AsyncTokenCanonical) {
        const start = this.starts.get(token.tokenId());
        if (start !== undefined && !this.structuralOwned.has(start.opId)) {
          closure.push(start);
          for (let i = 0; i < start.operands.length; i++) {
            const operand = start.operands[i];
            if (!done.has(operand.id)) {
              done.add(operand.id);
              work.push(operand);
            }
          }
        }
      }
    }
    for (let i = 0; i < this.operandsIncludingCondition(child).length; i++) {
      const operand = this.operandsIncludingCondition(child)[i];
      if (!done.has(operand.id)) {
        done.add(operand.id);
        work.push(operand);
      }
    }
    while (work.length > 0) {
      const value = work.shift() as ValueId;
      const producer = this.precedingProducer(value, orderBefore);
      if (producer === null) {
        continue;
      }
      const execution = this.executedAt(producer, childBlockOrNull);
      if (this.structuralOwned.has(execution.opId)) {
        continue;
      }
      closure.push(execution);
      const executionOperands = this.operandsIncludingCondition(execution);
      for (let i = 0; i < executionOperands.length; i++) {
        const operand = executionOperands[i];
        if (!done.has(operand.id)) {
          done.add(operand.id);
          work.push(operand);
        }
      }
    }
    closure.sort((a: SemanticOp, b: SemanticOp): number =>
      (this.order.get(a.opId) as number) - (this.order.get(b.opId) as number));
    return closure;
  }

  private executedAt(producer: SemanticOp, childBlock: BlockId | null): SemanticOp {
    let current = producer;
    for (let steps = 0; steps <= this.blockOwners.size; steps++) {
      const block = this.opBlocks.get(current.opId);
      if (block === undefined || childBlock === null || block === childBlock) {
        return current;
      }
      const owner = this.blockOwners.get(block);
      if (owner === undefined) {
        return producer;
      }
      current = owner;
    }
    return producer;
  }

  private operandsIncludingCondition(op: SemanticOp): ValueId[] {
    if (op.payload instanceof BranchPayload) {
      const values = op.operands.slice();
      values.push((op.payload as BranchPayload).condition);
      return values;
    }
    return op.operands.slice();
  }
}
