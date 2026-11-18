// ComparisonSelectorLowering — port of the closed comparison selector
// producer: BINARY selectors for EQ/NEQ/LT/LTE/GT/GTE over the closed
// checked-type rows.

import { BinaryOp } from '../ast/nodes';
import {
  DealType, TypeNumber, TypeString, TypeBoolean, TypeUndefined, TypeUnknown, TypeVoid,
  TypeNull, TypeNullable, TypeArray, TypeTable, TypeClass, TypeFunc, TypeErrorType, Types
} from '../types/types';
import { ModuleId, OpId, ValueId } from './ir/ids';
import {
  BinarySelector, ClosedSelector
} from './ir/selectors';
import { NullableSide } from './ir/ir-enums';
import { RuntimeDescriptor, DescUnknown } from './ir/runtime-descriptor';
import { BinaryPayload, KindPayload } from './ir/kind-payload';
import { SourceOrigin } from './ir/source-origin';
import { SemanticOpKind } from './ir/semantic-op-kind';
import { SemanticOp, OperationContractSnapshot } from './ir/semantic-op';
import { FailurePolicyId } from './ir/ir-enums';
import { ContractSnapshotCanonicalizer } from './ir/contract-canonicalizer';
import { SemanticIdAllocator } from './ir/id-allocator';
import { DescriptorService } from './checked-input';

export class ComparisonSelectorDefect extends Error {
  constructor(message: string) {
    super(message);
  }
}

export class ComparisonSelectorLowering {
  static readonly COMPARISON_SELECTOR: string = 'COMPARISON_SELECTOR';

  static payloadOf(op: BinaryOp, leftType: DealType, rightType: DealType): BinaryPayload {
    if (op === null) {
      throw new Error('op must not be null');
    }
    if (leftType === null) {
      throw new Error('leftType must not be null');
    }
    if (rightType === null) {
      throw new Error('rightType must not be null');
    }
    if (leftType instanceof TypeErrorType || rightType instanceof TypeErrorType) {
      throw new ComparisonSelectorDefect('a comparison operand\'s checked type is the internal Error sentinel: '
        + 'no closed comparison selector row exists (COMPARISON_SELECTOR)');
    }
    if (op === BinaryOp.EQ) {
      return ComparisonSelectorLowering.equalityPayload(leftType, rightType, false);
    }
    if (op === BinaryOp.NEQ) {
      return ComparisonSelectorLowering.equalityPayload(leftType, rightType, true);
    }
    if (op === BinaryOp.LT) {
      return ComparisonSelectorLowering.relationalPayload(leftType, rightType,
        BinarySelector.STRING_LT, BinarySelector.NUMBER_LT);
    }
    if (op === BinaryOp.LTE) {
      return ComparisonSelectorLowering.relationalPayload(leftType, rightType,
        BinarySelector.STRING_LE, BinarySelector.NUMBER_LE);
    }
    if (op === BinaryOp.GT) {
      return ComparisonSelectorLowering.relationalPayload(leftType, rightType,
        BinarySelector.STRING_GT, BinarySelector.NUMBER_GT);
    }
    if (op === BinaryOp.GTE) {
      return ComparisonSelectorLowering.relationalPayload(leftType, rightType,
        BinarySelector.STRING_GE, BinarySelector.NUMBER_GE);
    }
    if (op === BinaryOp.AND || op === BinaryOp.OR) {
      throw new ComparisonSelectorDefect("the logical operator " + op
        + " reached the comparison producer: '&&'/'||' never lower to BINARY");
    }
    throw new ComparisonSelectorDefect('the arithmetic operator ' + op
      + ' reached the comparison producer (COMPARISON_SELECTOR)');
  }

  private static equalityPayload(leftType: DealType, rightType: DealType,
                                 negated: boolean): BinaryPayload {
    if (Types.equals(leftType, rightType)) {
      let selector: BinarySelector | null = null;
      if (leftType instanceof TypeNumber) {
        selector = negated ? BinarySelector.NUMBER_NE : BinarySelector.NUMBER_EQ;
      } else if (leftType instanceof TypeString) {
        selector = negated ? BinarySelector.STRING_NE : BinarySelector.STRING_EQ;
      } else if (leftType instanceof TypeBoolean) {
        selector = negated ? BinarySelector.BOOLEAN_NE : BinarySelector.BOOLEAN_EQ;
      } else if (leftType instanceof TypeUndefined) {
        selector = negated ? BinarySelector.UNDEFINED_NE : BinarySelector.UNDEFINED_EQ;
      } else if (leftType instanceof TypeUnknown) {
        selector = negated ? BinarySelector.UNKNOWN_NE : BinarySelector.UNKNOWN_EQ;
      } else if (leftType instanceof TypeVoid) {
        throw new ComparisonSelectorDefect('Void cannot be compared');
      } else if (leftType instanceof TypeNull) {
        selector = negated ? BinarySelector.NULL_NE : BinarySelector.NULL_EQ;
      } else if (leftType instanceof TypeNullable) {
        selector = negated ? BinarySelector.NULLABLE_NE : BinarySelector.NULLABLE_EQ;
      } else if (leftType instanceof TypeArray || leftType instanceof TypeTable
          || leftType instanceof TypeClass || leftType instanceof TypeFunc) {
        selector = negated ? BinarySelector.REFERENCE_NE : BinarySelector.REFERENCE_EQ;
      }
      if (selector === null) {
        throw new ComparisonSelectorDefect('unreachable: no equality row for the pair');
      }
      return ComparisonSelectorLowering.payloadFor(selector, leftType, rightType, null);
    }
    if ((leftType instanceof TypeNullable || leftType instanceof TypeUnknown)
        && rightType instanceof TypeUndefined) {
      return new BinaryPayload(
        negated ? BinarySelector.NULLABLE_UNDEFINED_NE : BinarySelector.NULLABLE_UNDEFINED_EQ,
        ComparisonSelectorLowering.describeShared(leftType), NullableSide.LEFT);
    }
    if ((rightType instanceof TypeNullable || rightType instanceof TypeUnknown)
        && leftType instanceof TypeUndefined) {
      return new BinaryPayload(
        negated ? BinarySelector.NULLABLE_UNDEFINED_NE : BinarySelector.NULLABLE_UNDEFINED_EQ,
        ComparisonSelectorLowering.describeShared(rightType), NullableSide.RIGHT);
    }
    if (leftType instanceof TypeUnknown && rightType instanceof TypeNull) {
      return new BinaryPayload(
        negated ? BinarySelector.NULLABLE_NULL_NE : BinarySelector.NULLABLE_NULL_EQ,
        DescUnknown.INSTANCE, NullableSide.LEFT);
    }
    if (rightType instanceof TypeUnknown && leftType instanceof TypeNull) {
      return new BinaryPayload(
        negated ? BinarySelector.NULLABLE_NULL_NE : BinarySelector.NULLABLE_NULL_EQ,
        DescUnknown.INSTANCE, NullableSide.RIGHT);
    }
    if (leftType instanceof TypeNullable && rightType instanceof TypeNull) {
      return ComparisonSelectorLowering.payloadFor(
        negated ? BinarySelector.NULLABLE_NULL_NE : BinarySelector.NULLABLE_NULL_EQ,
        leftType, rightType, NullableSide.LEFT);
    }
    if (rightType instanceof TypeNullable && leftType instanceof TypeNull) {
      return ComparisonSelectorLowering.payloadFor(
        negated ? BinarySelector.NULLABLE_NULL_NE : BinarySelector.NULLABLE_NULL_EQ,
        leftType, rightType, NullableSide.RIGHT);
    }
    throw new ComparisonSelectorDefect('mixed comparison pair with no closed equality row');
  }

  private static relationalPayload(leftType: DealType, rightType: DealType,
                                   stringSelector: BinarySelector,
                                   numberSelector: BinarySelector): BinaryPayload {
    if (!Types.equals(leftType, rightType)) {
      throw new ComparisonSelectorDefect('mixed relational pair with no closed comparison row');
    }
    let selector: BinarySelector;
    if (leftType instanceof TypeNumber) {
      selector = numberSelector;
    } else if (leftType instanceof TypeString) {
      selector = stringSelector;
    } else {
      throw new ComparisonSelectorDefect('relational comparison over a non-orderable type');
    }
    return ComparisonSelectorLowering.payloadFor(selector, leftType, rightType, null);
  }

  private static payloadFor(selector: BinarySelector, leftType: DealType, rightType: DealType,
                            side: NullableSide | null): BinaryPayload {
    let innerDescriptor: RuntimeDescriptor | null = null;
    let effectiveSide: NullableSide | null = null;
    if (selector === BinarySelector.NULLABLE_EQ || selector === BinarySelector.NULLABLE_NE) {
      const inner = (leftType as TypeNullable).inner;
      innerDescriptor = ComparisonSelectorLowering.describeInner(inner);
      effectiveSide = NullableSide.BOTH;
    } else if (selector === BinarySelector.NULLABLE_NULL_EQ
        || selector === BinarySelector.NULLABLE_NULL_NE) {
      const nullableSide = side === NullableSide.LEFT ? leftType : rightType;
      const inner = (nullableSide as TypeNullable).inner;
      innerDescriptor = ComparisonSelectorLowering.describeInner(inner);
      effectiveSide = side;
    } else if (selector === BinarySelector.REFERENCE_EQ
        || selector === BinarySelector.REFERENCE_NE) {
      innerDescriptor = ComparisonSelectorLowering.describeShared(leftType);
    }
    return new BinaryPayload(selector, innerDescriptor, effectiveSide);
  }

  private static describeInner(inner: DealType): RuntimeDescriptor {
    try {
      return DescriptorService.describe(inner);
    } catch (error) {
      throw new ComparisonSelectorDefect('the NULLABLE_* inner type is not descriptor-representable: '
        + (error instanceof Error ? error.message : String(error)));
    }
  }

  private static describeShared(shared: DealType): RuntimeDescriptor {
    try {
      return DescriptorService.describe(shared);
    } catch (error) {
      throw new ComparisonSelectorDefect('the REFERENCE_* checked type is not descriptor-representable: '
        + (error instanceof Error ? error.message : String(error)));
    }
  }

  static produce(module: ModuleId, op: BinaryOp, leftType: DealType, rightType: DealType,
                 leftOperand: ValueId, rightOperand: ValueId, origin: SourceOrigin,
                 allocator: SemanticIdAllocator, sourceOrdinal: number,
                 syntheticOrdinal: number): SemanticOp {
    if (module === null) {
      throw new Error('module must not be null');
    }
    if (leftOperand === null) {
      throw new Error('leftOperand must not be null');
    }
    if (rightOperand === null) {
      throw new Error('rightOperand must not be null');
    }
    if (origin === null) {
      throw new Error('origin must not be null');
    }
    if (allocator === null) {
      throw new Error('allocator must not be null');
    }
    if (sourceOrdinal < 0) {
      throw new Error('sourceOrdinal must be >= 0, got ' + sourceOrdinal);
    }
    if (syntheticOrdinal < 0) {
      throw new Error('syntheticOrdinal must be >= 0, got ' + syntheticOrdinal);
    }
    const payload = ComparisonSelectorLowering.payloadOf(op, leftType, rightType);
    const leftDescriptor = ComparisonSelectorLowering.describeOperand(leftType);
    const rightDescriptor = ComparisonSelectorLowering.describeOperand(rightType);
    const booleanDescriptor = DescriptorService.describe(TypeBoolean.INSTANCE);
    const result = allocator.nextValueId(module, sourceOrdinal, syntheticOrdinal);
    const opId = allocator.nextOpId(module, sourceOrdinal, syntheticOrdinal);
    const operands = [leftOperand, rightOperand];
    const operandTypes = [leftDescriptor, rightDescriptor];
    let contract = ComparisonSelectorLowering.contractFor(SemanticOpKind.BINARY, payload,
      booleanDescriptor, operandTypes, FailurePolicyId.NO_DEAL_FAILURE, 'placeholder');
    const digest = ContractSnapshotCanonicalizer.digest(contract);
    contract = ComparisonSelectorLowering.contractFor(SemanticOpKind.BINARY, payload,
      booleanDescriptor, operandTypes, FailurePolicyId.NO_DEAL_FAILURE, digest);
    return new SemanticOp(opId, SemanticOpKind.BINARY, origin, result, booleanDescriptor,
      operands, operandTypes, payload, FailurePolicyId.NO_DEAL_FAILURE, contract);
  }

  private static describeOperand(operandType: DealType): RuntimeDescriptor {
    try {
      return DescriptorService.describe(operandType);
    } catch (error) {
      throw new ComparisonSelectorDefect('a comparison operand type is not descriptor-representable: '
        + (error instanceof Error ? error.message : String(error)));
    }
  }

  private static contractFor(kind: SemanticOpKind, payload: KindPayload,
                             resultType: RuntimeDescriptor, operandTypes: RuntimeDescriptor[],
                             policy: FailurePolicyId, digest: string): OperationContractSnapshot {
    let selector: ClosedSelector | null = null;
    if (payload instanceof BinaryPayload) {
      selector = payload.selector;
    }
    return new OperationContractSnapshot(OperationContractSnapshot.VERSION, kind, resultType,
      operandTypes, selector, payload, policy, [], digest);
  }
}
