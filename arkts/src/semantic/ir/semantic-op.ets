// OperationContractSnapshot + SemanticOp — port of the mandatory operation
// header and contract snapshot of deal.semantic-ir/2.

import { SemanticId, SemanticValue, ValueId, OpId } from './ids';
import { SourceOrigin } from './source-origin';
import { FailurePolicyId } from './ir-enums';
import { RuntimeDescriptor } from './runtime-descriptor';
import { SemanticOpKind } from './semantic-op-kind';
import { KindPayload, StdlibCallPayload, UnaryPayload, BinaryPayload } from './kind-payload';
import { ClosedSelector } from './selectors';
import { ContractSnapshotCanonicalizer } from './contract-canonicalizer';

export class InternalResultType {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly INTERNAL_MISSING: InternalResultType = new InternalResultType('INTERNAL_MISSING');
  static readonly INTERNAL_ASYNC: InternalResultType = new InternalResultType('INTERNAL_ASYNC');

  toString(): string {
    return this.name;
  }
}

export class OperationContractSnapshot {
  static readonly VERSION: number = 1;

  readonly version: number;
  readonly opKind: SemanticOpKind;
  readonly resultType: RuntimeDescriptor | InternalResultType | null;
  readonly operandTypes: RuntimeDescriptor[];
  readonly selector: ClosedSelector | null;
  readonly payload: KindPayload;
  readonly failurePolicy: FailurePolicyId;
  readonly referencedSemanticIds: SemanticId[];
  private digestCache: string | null = null;

  constructor(version: number, opKind: SemanticOpKind,
              resultType: RuntimeDescriptor | InternalResultType | null,
              operandTypes: RuntimeDescriptor[], selector: ClosedSelector | null,
              payload: KindPayload, failurePolicy: FailurePolicyId,
              referencedSemanticIds: SemanticId[]) {
    if (version !== OperationContractSnapshot.VERSION) {
      throw new Error('version must be ' + OperationContractSnapshot.VERSION
        + ' in deal.semantic-ir/2, got ' + version);
    }
    if (opKind === null) {
      throw new Error('opKind must not be null');
    }
    if (payload === null) {
      throw new Error('payload must not be null');
    }
    if (failurePolicy === null) {
      throw new Error('failurePolicy must not be null');
    }
    this.version = version;
    this.opKind = opKind;
    this.resultType = resultType;
    this.operandTypes = operandTypes.slice();
    this.selector = selector;
    this.payload = payload;
    this.failurePolicy = failurePolicy;
    this.referencedSemanticIds = referencedSemanticIds.slice();
  }

  // Lazily computed: the digest is a pure function of the snapshot's other
  // fields, so it is computed only on first access and cached. The JS backend
  // never reads it, so it is normally never computed at all.
  get canonicalDigest(): string {
    if (this.digestCache === null) {
      this.digestCache = ContractSnapshotCanonicalizer.digest(this);
    }
    return this.digestCache;
  }

  static of(op: SemanticOp, referencedSemanticIds: SemanticId[]): OperationContractSnapshot {
    if (op === null) {
      throw new Error('op must not be null');
    }
    let selector: ClosedSelector | null = null;
    const payload = op.payload;
    if (payload instanceof StdlibCallPayload) {
      selector = payload.selector();
    } else if (payload instanceof UnaryPayload) {
      selector = payload.selector;
    } else if (payload instanceof BinaryPayload) {
      selector = payload.selector;
    }
    return new OperationContractSnapshot(OperationContractSnapshot.VERSION, op.kind, op.resultType,
      op.operandTypes, selector, payload, op.failurePolicy, referencedSemanticIds);
  }
}

export class SemanticOp {
  readonly opId: OpId;
  readonly kind: SemanticOpKind;
  readonly origin: SourceOrigin;
  readonly result: SemanticValue | null;
  readonly resultType: RuntimeDescriptor | InternalResultType | null;
  readonly operands: ValueId[];
  readonly operandTypes: RuntimeDescriptor[];
  readonly payload: KindPayload;
  readonly failurePolicy: FailurePolicyId;
  readonly contract: OperationContractSnapshot;

  constructor(opId: OpId, kind: SemanticOpKind, origin: SourceOrigin,
              result: SemanticValue | null,
              resultType: RuntimeDescriptor | InternalResultType | null,
              operands: ValueId[], operandTypes: RuntimeDescriptor[], payload: KindPayload,
              failurePolicy: FailurePolicyId, contract: OperationContractSnapshot) {
    if (opId === null) {
      throw new Error('opId must not be null');
    }
    if (kind === null) {
      throw new Error('kind must not be null');
    }
    if (origin === null) {
      throw new Error('origin must not be null');
    }
    this.operands = operands.slice();
    this.operandTypes = operandTypes.slice();
    if (this.operands.length !== this.operandTypes.length) {
      throw new Error('operands (' + this.operands.length + ') and operandTypes ('
        + this.operandTypes.length + ') must have the same length');
    }
    if (payload === null) {
      throw new Error('payload must not be null');
    }
    if (failurePolicy === null) {
      throw new Error('failurePolicy must not be null');
    }
    if (contract === null) {
      throw new Error('contract must not be null');
    }
    if (contract.opKind !== kind) {
      throw new Error('contract opKind ' + contract.opKind + ' must equal op kind ' + kind);
    }
    if (contract.payload !== payload) {
      throw new Error('contract payload must be the op\'s own payload instance');
    }
    if (contract.resultType !== resultType) {
      throw new Error('contract resultType must equal the op\'s resultType');
    }
    let typesEqual = contract.operandTypes.length === this.operandTypes.length;
    for (let i = 0; typesEqual && i < this.operandTypes.length; i++) {
      if (contract.operandTypes[i] !== this.operandTypes[i]) {
        typesEqual = false;
      }
    }
    if (!typesEqual) {
      throw new Error('contract operandTypes must equal the op\'s operandTypes');
    }
    if (contract.failurePolicy !== failurePolicy) {
      throw new Error('contract failurePolicy must equal the op\'s failurePolicy');
    }
    this.opId = opId;
    this.kind = kind;
    this.origin = origin;
    this.result = result;
    this.resultType = resultType;
    this.payload = payload;
    this.failurePolicy = failurePolicy;
    this.contract = contract;
  }
}
