// OperationContractSnapshot + SemanticOp — port of the mandatory operation
// header and contract snapshot of deal.semantic-ir/2.

import { SemanticId, SemanticValue, ValueId, OpId } from './ids';
import { SourceOrigin } from './source-origin';
import { FailurePolicyId, IterationMode } from './ir-enums';
import { StructuredBodyTable } from './module-tail';
import { RuntimeDescriptor, DescArray } from './runtime-descriptor';
import { SemanticOpKind } from './semantic-op-kind';
import {
  KindPayload, StdlibCallPayload, UnaryPayload, BinaryPayload, ArrayJoinPayload,
  ArrayHasPayload, ArrayElementGetPayload, ForEachPayload, ArraySearchPayload, ArrayConcatPayload, ArraySlicePayload, ArrayPopPayload, ArraySplicePayload
} from './kind-payload';
import { CompilerDiagnostic } from '../../diagnostics/compiler-diagnostic';
import { DiagnosticCode } from '../../diagnostics/diagnostic-code';
import { DiagnosticFacts, LoweringContext } from '../../diagnostics/diagnostic-facts';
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

// Canonical iteration admission uses the producer in the loop's own block and an owned body.
export function validateForEachContracts(ops: SemanticOp[], bodies: StructuredBodyTable,
                                         modulePath: string, profile: string,
                                         irVersion: string): CompilerDiagnostic | null {
  const preceding: SemanticOp[] = [];
  for (const op of ops) {
    if (op.kind === SemanticOpKind.FOR_EACH) {
      const payload = op.payload;
      let source: SemanticOp | null = null;
      if (payload instanceof ForEachPayload) {
        for (const producer of preceding) {
          if (producer.result instanceof ValueId && producer.result.id === payload.iterable.id
              && bodies.opBlocks.get(op.opId) !== undefined
              && bodies.opBlocks.get(producer.opId) === bodies.opBlocks.get(op.opId)) source = producer;
        }
      }
      const descriptor = source === null ? null : source.resultType;
      if (!(payload instanceof ForEachPayload)
          || (payload.mode !== IterationMode.ARRAY_VALUES && payload.mode !== IterationMode.STRING_SCALARS)
          || source === null || !(descriptor instanceof RuntimeDescriptor)
          || (payload.mode === IterationMode.ARRAY_VALUES
            ? !(descriptor instanceof DescArray) : descriptor.canonicalSpecText() !== 'string')
          || !bodies.blockOps.has(payload.body) || op.failurePolicy !== FailurePolicyId.TYPE_DESCRIPTOR
          || op.result !== null || op.resultType !== null || op.operands.length !== 0 || op.operandTypes.length !== 0) {
        const origin = 'SemanticIrValidator R-ENUM (FOR_EACH requires a preceding iterable of its selected mode, an owned body and TYPE_DESCRIPTOR policy)';
        const message = "Common semantic lowering failed: module '" + modulePath
          + "', capability FOUNDATION_VALUES, validatorRule R-ENUM, semanticProfile " + profile
          + ', irVersion ' + irVersion + ', origin ' + origin;
        return CompilerDiagnostic.error(DiagnosticCode.E6005, message, op.origin.span.range())
          .withFacts(new DiagnosticFacts('lowering.contract-violation', 'lowering', '', '', [])
            .withLowering(new LoweringContext(modulePath, 'FOUNDATION_VALUES', 'R-ENUM', profile, irVersion, origin)));
      }
    }
    preceding.push(op);
  }
  return null;
}

// Array receiver R-ENUM admission ties. ARRAY_JOIN retains its frozen [string]
// requirement; callback reads/presence preserve either mutable or readonly A.
export function validateArrayJoinContracts(ops: SemanticOp[], modulePath: string,
                                          profile: string, irVersion: string): CompilerDiagnostic | null {
  const producers = new Map<number, string>();
  for (const op of ops) {
    if (op.kind === SemanticOpKind.ARRAY_JOIN) {
      const payload = op.payload;
      if (!(payload instanceof ArrayJoinPayload)
          || producers.get(payload.arrayValue.id) !== '[string]'
          || producers.get(payload.separator.id) !== 'string'
          || !(op.resultType instanceof RuntimeDescriptor) || op.resultType.canonicalSpecText() !== 'string'
          || op.operands.length !== 2 || op.operands[0].id !== payload.arrayValue.id
          || op.operands[1].id !== payload.separator.id || op.operandTypes.length !== 2
          || op.operandTypes[0].canonicalSpecText() !== '[string]'
          || op.operandTypes[1].canonicalSpecText() !== 'string') {
        const origin = 'SemanticIrValidator R-ENUM (ARRAY_JOIN requires preceding string-array/string operands and a string result descriptor)';
        const message = "Common semantic lowering failed: module '" + modulePath
          + "', capability CONTAINERS_AND_STRINGS, validatorRule R-ENUM, semanticProfile " + profile
          + ', irVersion ' + irVersion + ', origin ' + origin;
        return CompilerDiagnostic.error(DiagnosticCode.E6005, message, op.origin.span.range())
          .withFacts(new DiagnosticFacts('lowering.contract-violation', 'lowering', '', '', [])
            .withLowering(new LoweringContext(modulePath, 'CONTAINERS_AND_STRINGS', 'R-ENUM',
              profile, irVersion, origin)));
      }
    }
    if (op.kind === SemanticOpKind.ARRAY_HAS || op.kind === SemanticOpKind.ARRAY_ELEMENT_GET) {
      const payload = op.payload;
      const presence = op.kind === SemanticOpKind.ARRAY_HAS;
      let receiver: ValueId | null = null;
      let index: ValueId | null = null;
      if ((presence && payload instanceof ArrayHasPayload)
          || (!presence && payload instanceof ArrayElementGetPayload)) {
        receiver = payload.arrayValue;
        index = payload.index;
      }
      const receiverText = receiver === null ? undefined : producers.get(receiver.id);
      const array = receiverText === undefined ? null : RuntimeDescriptor.parseCanonicalText(receiverText);
      if (receiver === null || index === null || !(array instanceof DescArray)
          || producers.get(index.id) !== 'number'
          || !(op.resultType instanceof RuntimeDescriptor)
          || op.resultType.canonicalSpecText() !== (presence ? 'boolean' : array.element.canonicalSpecText())
          || op.operands.length !== 2 || op.operands[0].id !== receiver.id || op.operands[1].id !== index.id
          || op.operandTypes.length !== 2 || op.operandTypes[0].canonicalSpecText() !== receiverText
          || op.operandTypes[1].canonicalSpecText() !== 'number'
          || op.failurePolicy !== (presence ? FailurePolicyId.NO_DEAL_FAILURE : FailurePolicyId.ARRAY_PRESENT_ELEMENT)) {
        const origin = 'SemanticIrValidator R-ENUM (' + op.kind.name
          + ' requires preceding array/number operands and '
          + (presence ? 'a boolean result descriptor' : 'its element result descriptor') + ')';
        const message = "Common semantic lowering failed: module '" + modulePath
          + "', capability CONTAINERS_AND_STRINGS, validatorRule R-ENUM, semanticProfile " + profile
          + ', irVersion ' + irVersion + ', origin ' + origin;
        return CompilerDiagnostic.error(DiagnosticCode.E6005, message, op.origin.span.range())
          .withFacts(new DiagnosticFacts('lowering.contract-violation', 'lowering', '', '', [])
            .withLowering(new LoweringContext(modulePath, 'CONTAINERS_AND_STRINGS', 'R-ENUM',
              profile, irVersion, origin)));
      }
    }
    if (op.kind === SemanticOpKind.ARRAY_SEARCH || op.kind === SemanticOpKind.ARRAY_CONCAT
        || op.kind === SemanticOpKind.ARRAY_SLICE || op.kind === SemanticOpKind.ARRAY_POP
        || op.kind === SemanticOpKind.ARRAY_SPLICE) {
      const payload = op.payload;
      const payloadMatchesKind = op.kind === SemanticOpKind.ARRAY_SEARCH ? payload instanceof ArraySearchPayload
        : op.kind === SemanticOpKind.ARRAY_CONCAT ? payload instanceof ArrayConcatPayload
        : op.kind === SemanticOpKind.ARRAY_POP ? payload instanceof ArrayPopPayload
        : op.kind === SemanticOpKind.ARRAY_SPLICE ? payload instanceof ArraySplicePayload
        : payload instanceof ArraySlicePayload;
      if (!payloadMatchesKind) {
        const origin = 'SemanticIrValidator R-ENUM (' + op.kind.name + ' requires ' + op.kind.payloadName + ')';
        const message = "Common semantic lowering failed: module '" + modulePath
          + "', capability CONTAINERS_AND_STRINGS, validatorRule R-ENUM, semanticProfile " + profile
          + ', irVersion ' + irVersion + ', origin ' + origin;
        return CompilerDiagnostic.error(DiagnosticCode.E6005, message, op.origin.span.range())
          .withFacts(new DiagnosticFacts('lowering.contract-violation', 'lowering', '', '', [])
            .withLowering(new LoweringContext(modulePath, 'CONTAINERS_AND_STRINGS', 'R-ENUM',
              profile, irVersion, origin)));
      }
      let operands: ValueId[] = [];
      let types: string[] = [];
      let result = '';
      let detail = '';
      const receiver = payload instanceof ArraySearchPayload || payload instanceof ArrayConcatPayload
          || payload instanceof ArraySlicePayload || payload instanceof ArrayPopPayload
          || payload instanceof ArraySplicePayload ? payload.arrayValue : null;
      const receiverText = receiver === null ? undefined : producers.get(receiver.id);
      const array = receiverText === undefined ? null : RuntimeDescriptor.parseCanonicalText(receiverText);
      if (payload instanceof ArraySearchPayload) {
        operands = [payload.arrayValue, payload.value, payload.fromIndex];
        types = array instanceof DescArray ? [array.canonicalSpecText(), array.element.canonicalSpecText(), 'number'] : [];
        result = payload.includes ? 'boolean' : 'number';
        detail = 'ARRAY_SEARCH requires preceding array/element/number operands, a boolean includes mode and its boolean/number result descriptor';
      } else if (payload instanceof ArrayConcatPayload) {
        operands = [payload.arrayValue, payload.other];
        const otherText = producers.get(payload.other.id);
        const other = otherText === undefined ? null : RuntimeDescriptor.parseCanonicalText(otherText);
        if (array instanceof DescArray && other instanceof DescArray
            && RuntimeDescriptor.assignable(other, new DescArray(array.element, true))) {
          types = [array.canonicalSpecText(), other.canonicalSpecText()];
          result = new DescArray(array.element).canonicalSpecText();
        }
        detail = 'ARRAY_CONCAT requires two preceding identical array descriptors and the same result descriptor';
      } else if (payload instanceof ArraySlicePayload) {
        operands = [payload.arrayValue, payload.start, payload.end];
        if (array instanceof DescArray) {
          types = [array.canonicalSpecText(), 'number', 'number'];
          result = new DescArray(array.element).canonicalSpecText();
        }
        detail = 'ARRAY_SLICE requires preceding array/number/number operands and the same array result descriptor';
      } else if (payload instanceof ArrayPopPayload) {
        operands = [payload.arrayValue];
        if (array instanceof DescArray && !array.readonly) {
          types = [array.canonicalSpecText()];
          result = RuntimeDescriptor.optionalRead(array.element).canonicalSpecText();
        }
        detail = 'ARRAY_POP requires one preceding array receiver and its optional element result';
      } else if (payload instanceof ArraySplicePayload) {
        operands = [payload.arrayValue, payload.start, payload.deleteCount];
        if (array instanceof DescArray && !array.readonly) {
          types = [array.canonicalSpecText(), 'number', 'number'];
          result = array.canonicalSpecText();
        }
        detail = 'ARRAY_SPLICE requires preceding array/number/number operands and the same array result descriptor';
      }
      const mutation = payload instanceof ArrayPopPayload || payload instanceof ArraySplicePayload;
      let valid = (!mutation || (op.result instanceof ValueId
        && op.failurePolicy === FailurePolicyId.ARRAY_ELEMENT_DESCRIPTOR)) && operands.length > 0 && operands.length === types.length
        && op.operands.length === operands.length && op.operandTypes.length === types.length
        && op.resultType instanceof RuntimeDescriptor && op.resultType.canonicalSpecText() === result;
      for (let i = 0; valid && i < operands.length; i++) {
        valid = op.operands[i].id === operands[i].id && producers.get(operands[i].id) === types[i]
          && op.operandTypes[i].canonicalSpecText() === types[i];
      }
      if (!valid) {
        const origin = 'SemanticIrValidator R-ENUM (' + detail + ')';
        const message = "Common semantic lowering failed: module '" + modulePath
          + "', capability CONTAINERS_AND_STRINGS, validatorRule R-ENUM, semanticProfile " + profile
          + ', irVersion ' + irVersion + ', origin ' + origin;
        return CompilerDiagnostic.error(DiagnosticCode.E6005, message, op.origin.span.range())
          .withFacts(new DiagnosticFacts('lowering.contract-violation', 'lowering', '', '', [])
            .withLowering(new LoweringContext(modulePath, 'CONTAINERS_AND_STRINGS', 'R-ENUM',
              profile, irVersion, origin)));
      }
    }
    if (op.result instanceof ValueId && op.resultType instanceof RuntimeDescriptor) {
      producers.set(op.result.id, op.resultType.canonicalSpecText());
    }
  }
  return null;
}
