// KindPayload — port of deal.semantic.ir.KindPayload: the closed per-op-kind
// payload family. Each record becomes a final class with readonly fields and
// constructor validation mirroring the JVM records.

import {
  ValueId, OpId, BindingId, BlockId, FunctionId, ModuleId, ClassId, ClassFactoryId
} from './ids';
import { ScalarValue } from './scalar-value';
import {
  RuntimeDescriptor, DescFunc, DescClass
} from './runtime-descriptor';
import {
  UnarySelector, BinarySelector, ControlSelector, BoundaryRealization, BindingCellKind,
  BindingGeneration, CaptureMode, AssignTargetKind, DeleteTargetKind, CallMode, AsyncStartSource,
  ExternalAsyncLink, ConstructionProvider, SemanticCapability, StdlibFunctionId, ClosedSelector,
  BindingImmutabilityProof
} from './selectors';
import {
  IndexMode, IterationMode, NullableSide, ParameterBoundaryMode, ModuleImportKind,
  BoundaryKind
} from './ir-enums';
import { AsyncTokenId } from './async-token-id';
import { ClassLayout } from './execution-binding';
import { FunctionExecutionBinding } from './execution-binding';
import { AdaptSourceRef } from './execution-binding';

export abstract class KindPayload {
}

// CallCallee closed family.
export abstract class CallCallee {
}

export class CallCalleeStatic extends CallCallee {
  readonly binding: FunctionExecutionBinding;

  constructor(binding: FunctionExecutionBinding) {
    super();
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    this.binding = binding;
  }
}

export class CallCalleeIndirect extends CallCallee {
  readonly callee: ValueId;

  constructor(callee: ValueId) {
    super();
    if (callee === null) {
      throw new Error('callee must not be null');
    }
    this.callee = callee;
  }
}

export class CallCalleeDynamic extends CallCallee {
  readonly callee: ValueId;

  constructor(callee: ValueId) {
    super();
    if (callee === null) {
      throw new Error('callee must not be null');
    }
    this.callee = callee;
  }
}

export class DynamicReturnBoundary {
  readonly dealBodyBoundaryOpId: OpId;
  readonly hostBoundaryOpId: OpId;
  readonly externalBoundaryOpId: OpId;

  constructor(dealBodyBoundaryOpId: OpId, hostBoundaryOpId: OpId, externalBoundaryOpId: OpId) {
    if (dealBodyBoundaryOpId === null) {
      throw new Error('dealBodyBoundaryOpId must not be null');
    }
    if (hostBoundaryOpId === null) {
      throw new Error('hostBoundaryOpId must not be null');
    }
    if (externalBoundaryOpId === null) {
      throw new Error('externalBoundaryOpId must not be null');
    }
    this.dealBodyBoundaryOpId = dealBodyBoundaryOpId;
    this.hostBoundaryOpId = hostBoundaryOpId;
    this.externalBoundaryOpId = externalBoundaryOpId;
  }
}

export class TableEntry {
  readonly key: string;
  readonly value: ValueId;

  constructor(key: string, value: ValueId) {
    if (key === null) {
      throw new Error('key must not be null');
    }
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.key = key;
    this.value = value;
  }
}

export class ProvidedField {
  readonly name: string;
  readonly valueOpId: ValueId;

  constructor(name: string, valueOpId: ValueId) {
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (valueOpId === null) {
      throw new Error('valueOpId must not be null');
    }
    this.name = name;
    this.valueOpId = valueOpId;
  }
}

export class FieldBoundary {
  readonly field: string;
  readonly kind: BoundaryKind;
  readonly boundaryOpId: OpId;

  constructor(field: string, kind: BoundaryKind, boundaryOpId: OpId) {
    if (field === null) {
      throw new Error('field must not be null');
    }
    if (kind === null) {
      throw new Error('kind must not be null');
    }
    if (boundaryOpId === null) {
      throw new Error('boundaryOpId must not be null');
    }
    this.field = field;
    this.kind = kind;
    this.boundaryOpId = boundaryOpId;
  }
}

export class ConstPayload extends KindPayload {
  readonly value: ScalarValue;

  constructor(value: ScalarValue) {
    super();
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.value = value;
  }
}

export class UnaryPayload extends KindPayload {
  readonly selector: UnarySelector;
  readonly target: RuntimeDescriptor | null;

  constructor(selector: UnarySelector, target?: RuntimeDescriptor | null) {
    super();
    const t = target === undefined ? null : target;
    if (selector === null) {
      throw new Error('selector must not be null');
    }
    if (selector === UnarySelector.INSTANCEOF ? !(t instanceof DescClass) : t !== null) {
      throw new Error('INSTANCEOF requires a nominal class target; other unary selectors forbid targets');
    }
    this.selector = selector;
    this.target = t;
  }
}

export class BinaryPayload extends KindPayload {
  readonly selector: BinarySelector;
  readonly innerDescriptor: RuntimeDescriptor | null;
  readonly side: NullableSide | null;

  constructor(selector: BinarySelector, innerDescriptor?: RuntimeDescriptor | null,
              side?: NullableSide | null) {
    super();
    if (selector === null) {
      throw new Error('selector must not be null');
    }
    this.selector = selector;
    this.innerDescriptor = innerDescriptor === undefined ? null : innerDescriptor;
    this.side = side === undefined ? null : side;
  }
}

export class StringConcatPayload extends KindPayload {
  readonly fragments: ValueId[];

  constructor(fragments: ValueId[]) {
    super();
    this.fragments = fragments.slice();
  }
}

export class ArrayNewPayload extends KindPayload {
  readonly elementDescriptor: RuntimeDescriptor;
  readonly values: ValueId[];
  readonly elementBoundaryOpIds: OpId[];

  constructor(elementDescriptor: RuntimeDescriptor, values: ValueId[], elementBoundaryOpIds: OpId[]) {
    super();
    if (elementDescriptor === null) {
      throw new Error('elementDescriptor must not be null');
    }
    this.elementDescriptor = elementDescriptor;
    this.values = values.slice();
    this.elementBoundaryOpIds = elementBoundaryOpIds.slice();
  }
}

export class TableNewPayload extends KindPayload {
  readonly entries: TableEntry[];

  constructor(entries: TableEntry[]) {
    super();
    this.entries = entries.slice();
  }
}

export class ArrayLengthPayload extends KindPayload {
  readonly arrayValue: ValueId;

  constructor(arrayValue: ValueId) {
    super();
    if (arrayValue === null) {
      throw new Error('arrayValue must not be null');
    }
    this.arrayValue = arrayValue;
  }
}

export class ArrayElementGetPayload extends KindPayload {
  readonly arrayValue: ValueId;
  readonly index: ValueId;

  constructor(arrayValue: ValueId, index: ValueId) {
    super();
    if (arrayValue === null || index === null) {
      throw new Error('arrayValue and index must not be null');
    }
    this.arrayValue = arrayValue;
    this.index = index;
  }
}

export class ArrayHasPayload extends KindPayload {
  readonly arrayValue: ValueId;
  readonly index: ValueId;

  constructor(arrayValue: ValueId, index: ValueId) {
    super();
    if (arrayValue === null || index === null) {
      throw new Error('arrayValue and index must not be null');
    }
    this.arrayValue = arrayValue;
    this.index = index;
  }
}

export class ArrayJoinPayload extends KindPayload {
  readonly arrayValue: ValueId;
  readonly separator: ValueId;

  constructor(arrayValue: ValueId, separator: ValueId) {
    super();
    if (arrayValue === null || separator === null) {
      throw new Error('arrayValue and separator must not be null');
    }
    this.arrayValue = arrayValue;
    this.separator = separator;
  }
}

export class ArraySearchPayload extends KindPayload {
  readonly arrayValue: ValueId;
  readonly value: ValueId;
  readonly fromIndex: ValueId;
  readonly includes: boolean;

  constructor(arrayValue: ValueId, value: ValueId, fromIndex: ValueId, includes: boolean) {
    super();
    if (arrayValue === null || value === null || fromIndex === null) {
      throw new Error('arrayValue, value and fromIndex must not be null');
    }
    this.arrayValue = arrayValue;
    this.value = value;
    this.fromIndex = fromIndex;
    this.includes = includes;
  }
}

export class ArrayConcatPayload extends KindPayload {
  readonly arrayValue: ValueId;
  readonly other: ValueId;

  constructor(arrayValue: ValueId, other: ValueId) {
    super();
    if (arrayValue === null || other === null) {
      throw new Error('arrayValue and other must not be null');
    }
    this.arrayValue = arrayValue;
    this.other = other;
  }
}

export class ArrayPopPayload extends KindPayload {
  readonly arrayValue: ValueId;

  constructor(arrayValue: ValueId) {
    super();
    if (arrayValue === null) {
      throw new Error('arrayValue must not be null');
    }
    this.arrayValue = arrayValue;
  }
}

export class ArraySplicePayload extends KindPayload {
  readonly arrayValue: ValueId;
  readonly start: ValueId;
  readonly deleteCount: ValueId;

  constructor(arrayValue: ValueId, start: ValueId, deleteCount: ValueId) {
    super();
    if (arrayValue === null || start === null || deleteCount === null) {
      throw new Error('arrayValue, start and deleteCount must not be null');
    }
    this.arrayValue = arrayValue;
    this.start = start;
    this.deleteCount = deleteCount;
  }
}

export class ArraySlicePayload extends KindPayload {
  readonly arrayValue: ValueId;
  readonly start: ValueId;
  readonly end: ValueId;

  constructor(arrayValue: ValueId, start: ValueId, end: ValueId) {
    super();
    if (arrayValue === null || start === null || end === null) {
      throw new Error('arrayValue, start and end must not be null');
    }
    this.arrayValue = arrayValue;
    this.start = start;
    this.end = end;
  }
}

export class ObjectKeysPayload extends KindPayload {
  readonly receiver: ValueId;

  constructor(receiver: ValueId) {
    super();
    if (receiver === null) {
      throw new Error('receiver must not be null');
    }
    this.receiver = receiver;
  }
}

export class MemberReadPayload extends KindPayload {
  readonly table: ValueId;
  readonly key: string;

  constructor(table: ValueId, key: string) {
    super();
    if (table === null) {
      throw new Error('table must not be null');
    }
    if (key === null) {
      throw new Error('key must not be null');
    }
    this.table = table;
    this.key = key;
  }
}

export class MemberWritePayload extends KindPayload {
  readonly table: ValueId;
  readonly key: string;
  readonly value: ValueId;

  constructor(table: ValueId, key: string, value: ValueId) {
    super();
    if (table === null) {
      throw new Error('table must not be null');
    }
    if (key === null) {
      throw new Error('key must not be null');
    }
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.table = table;
    this.key = key;
    this.value = value;
  }
}

export class MemberDeletePayload extends KindPayload {
  readonly table: ValueId;
  readonly key: string;

  constructor(table: ValueId, key: string) {
    super();
    if (table === null) {
      throw new Error('table must not be null');
    }
    if (key === null) {
      throw new Error('key must not be null');
    }
    this.table = table;
    this.key = key;
  }
}

export class IndexNormalizePayload extends KindPayload {
  readonly mode: IndexMode;
  readonly rawKey: ValueId;
  readonly currentLength: ValueId;

  constructor(mode: IndexMode, rawKey: ValueId, currentLength: ValueId) {
    super();
    if (mode === null) {
      throw new Error('mode must not be null');
    }
    if (rawKey === null) {
      throw new Error('rawKey must not be null');
    }
    if (currentLength === null) {
      throw new Error('currentLength must not be null');
    }
    this.mode = mode;
    this.rawKey = rawKey;
    this.currentLength = currentLength;
  }
}

export class IndexReadPayload extends KindPayload {
  readonly container: ValueId;
  readonly slot: ValueId;
  readonly elementBoundaryOpId: OpId;

  constructor(container: ValueId, slot: ValueId, elementBoundaryOpId: OpId) {
    super();
    if (container === null) {
      throw new Error('container must not be null');
    }
    if (slot === null) {
      throw new Error('slot must not be null');
    }
    if (elementBoundaryOpId === null) {
      throw new Error('elementBoundaryOpId must not be null');
    }
    this.container = container;
    this.slot = slot;
    this.elementBoundaryOpId = elementBoundaryOpId;
  }
}

export class IndexWritePayload extends KindPayload {
  readonly container: ValueId;
  readonly slot: ValueId;
  readonly value: ValueId;

  constructor(container: ValueId, slot: ValueId, value: ValueId) {
    super();
    if (container === null) {
      throw new Error('container must not be null');
    }
    if (slot === null) {
      throw new Error('slot must not be null');
    }
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.container = container;
    this.slot = slot;
    this.value = value;
  }
}

export class IndexDeletePayload extends KindPayload {
  readonly container: ValueId;
  readonly slot: ValueId;

  constructor(container: ValueId, slot: ValueId) {
    super();
    if (container === null) {
      throw new Error('container must not be null');
    }
    if (slot === null) {
      throw new Error('slot must not be null');
    }
    this.container = container;
    this.slot = slot;
  }
}

export class OptionalReadPayload extends KindPayload {
  readonly value: ValueId;
  readonly present: boolean;
  readonly descriptor: RuntimeDescriptor;

  constructor(value: ValueId, present: boolean, descriptor: RuntimeDescriptor) {
    super();
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    this.value = value;
    this.present = present;
    this.descriptor = descriptor;
  }
}

export class HasFieldPayload extends KindPayload {
  readonly receiver: ValueId;
  readonly key: string | null;
  readonly dynamicKey: ValueId | null;

  constructor(receiver: ValueId, key?: string | null, dynamicKey?: ValueId | null) {
    super();
    const k = key === undefined ? null : key;
    const dk = dynamicKey === undefined ? null : dynamicKey;
    if (receiver === null) {
      throw new Error('receiver must not be null');
    }
    if ((k === null) === (dk === null)) {
      throw new Error('Exactly one key representation required');
    }
    this.receiver = receiver;
    this.key = k;
    this.dynamicKey = dk;
  }
}

export class BoundaryPayload extends KindPayload {
  readonly kind: BoundaryKind;
  readonly descriptor: RuntimeDescriptor;
  readonly input: ValueId;
  readonly realization: BoundaryRealization;

  constructor(kind: BoundaryKind, descriptor: RuntimeDescriptor, input: ValueId,
              realization: BoundaryRealization) {
    super();
    if (kind === null) {
      throw new Error('kind must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    if (input === null) {
      throw new Error('input must not be null');
    }
    if (realization === null) {
      throw new Error('realization must not be null');
    }
    this.kind = kind;
    this.descriptor = descriptor;
    this.input = input;
    this.realization = realization;
  }
}

export class BindingAllocPayload extends KindPayload {
  readonly binding: BindingId;
  readonly scope: BlockId;
  readonly mutable: boolean;
  readonly cellKind: BindingCellKind;
  readonly generation: number;
  readonly delayed: boolean;

  constructor(binding: BindingId, scope: BlockId, mutable: boolean,
              cellKind: BindingCellKind, generation: number, delayed: boolean = false) {
    super();
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    if (scope === null) {
      throw new Error('scope must not be null');
    }
    if (cellKind === null) {
      throw new Error('cellKind must not be null');
    }
    if (generation < 0) {
      throw new Error('generation must be >= 0, got ' + generation);
    }
    this.binding = binding;
    this.scope = scope;
    this.mutable = mutable;
    this.cellKind = cellKind;
    this.generation = generation;
    this.delayed = delayed;
  }
}

export class BindingInitPayload extends KindPayload {
  readonly binding: BindingId;
  readonly generation: number;
  readonly value: ValueId;

  constructor(binding: BindingId, generation: number, value: ValueId) {
    super();
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    if (generation < 0) {
      throw new Error('generation must be >= 0, got ' + generation);
    }
    this.binding = binding;
    this.generation = generation;
    this.value = value;
  }
}

export class BindingLoadPayload extends KindPayload {
  readonly binding: BindingId;
  readonly generation: number;

  constructor(binding: BindingId, generation: number) {
    super();
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    if (generation < 0) {
      throw new Error('generation must be >= 0, got ' + generation);
    }
    this.binding = binding;
    this.generation = generation;
  }
}

export class BindingStorePayload extends KindPayload {
  readonly binding: BindingId;
  readonly generation: number;
  readonly value: ValueId;

  constructor(binding: BindingId, generation: number, value: ValueId) {
    super();
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    if (generation < 0) {
      throw new Error('generation must be >= 0, got ' + generation);
    }
    this.binding = binding;
    this.generation = generation;
    this.value = value;
  }
}

export class RecursiveGroupInitPayload extends KindPayload {
  readonly bindings: BindingId[];
  readonly functions: FunctionId[];

  constructor(bindings: BindingId[], functions: FunctionId[]) {
    super();
    this.bindings = bindings.slice();
    this.functions = functions.slice();
  }
}

export class ClosureNewPayload extends KindPayload {
  readonly function: FunctionId;
  readonly signature: DescFunc;
  readonly captures: BindingGeneration[];
  readonly binding: FunctionExecutionBinding;

  constructor(functionId: FunctionId, signature: DescFunc, captures: BindingGeneration[],
              binding: FunctionExecutionBinding) {
    super();
    if (functionId === null) {
      throw new Error('function must not be null');
    }
    if (signature === null) {
      throw new Error('signature must not be null');
    }
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    this.function = functionId;
    this.signature = signature;
    this.captures = captures.slice();
    this.binding = binding;
  }

  captureBindings(): BindingId[] {
    const out: BindingId[] = [];
    for (let i = 0; i < this.captures.length; i++) {
      out.push(this.captures[i].binding);
    }
    return out;
  }
}

export class FunctionAdaptPayload extends KindPayload {
  readonly sourceSignature: DescFunc;
  readonly targetSignature: DescFunc;
  readonly mode: CaptureMode;
  readonly source: AdaptSourceRef;
  readonly proof: BindingImmutabilityProof | null;

  constructor(sourceSignature: DescFunc, targetSignature: DescFunc, mode: CaptureMode,
              source: AdaptSourceRef, proof?: BindingImmutabilityProof | null) {
    super();
    if (sourceSignature === null) {
      throw new Error('sourceSignature must not be null');
    }
    if (targetSignature === null) {
      throw new Error('targetSignature must not be null');
    }
    if (mode === null) {
      throw new Error('mode must not be null');
    }
    if (source === null) {
      throw new Error('source must not be null');
    }
    this.sourceSignature = sourceSignature;
    this.targetSignature = targetSignature;
    this.mode = mode;
    this.source = source;
    this.proof = proof === undefined ? null : proof;
  }
}

export class AssignPayload extends KindPayload {
  readonly targetKind: AssignTargetKind;
  readonly childOps: OpId[];

  constructor(targetKind: AssignTargetKind, childOps: OpId[]) {
    super();
    if (targetKind === null) {
      throw new Error('targetKind must not be null');
    }
    this.targetKind = targetKind;
    this.childOps = childOps.slice();
  }
}

export class DeletePayload extends KindPayload {
  readonly targetKind: DeleteTargetKind;
  readonly childOps: OpId[];

  constructor(targetKind: DeleteTargetKind, childOps: OpId[]) {
    super();
    if (targetKind === null) {
      throw new Error('targetKind must not be null');
    }
    this.targetKind = targetKind;
    this.childOps = childOps.slice();
  }
}

export class CallPayload extends KindPayload {
  readonly mode: CallMode;
  readonly callee: CallCallee;
  readonly signature: DescFunc;
  readonly parameterBoundaryOpIds: OpId[];
  readonly returnBoundaryOpId: OpId | null;
  readonly dynamicReturnBoundary: DynamicReturnBoundary | null;
  readonly bodyBlock: BlockId | null;
  readonly externalEntryRef: OpId | null;

  constructor(mode: CallMode, callee: CallCallee, signature: DescFunc,
              parameterBoundaryOpIds: OpId[], returnBoundaryOpId: OpId | null,
              dynamicReturnBoundary: DynamicReturnBoundary | null,
              bodyBlock: BlockId | null, externalEntryRef: OpId | null) {
    super();
    if (mode === null) {
      throw new Error('mode must not be null');
    }
    if (callee === null) {
      throw new Error('callee must not be null');
    }
    if (signature === null) {
      throw new Error('signature must not be null');
    }
    const dynamic = callee instanceof CallCalleeDynamic;
    if (dynamic && mode !== CallMode.INDIRECT) {
      throw new Error('a Dynamic callee is admissible only under CallMode INDIRECT, got ' + mode);
    }
    if (dynamic && dynamicReturnBoundary === null) {
      throw new Error('a Dynamic callee must record its dynamic return-boundary set');
    }
    if (dynamic && returnBoundaryOpId !== null) {
      throw new Error('a Dynamic callee records no single returnBoundaryOpId (the dynamic return-boundary set replaces it)');
    }
    if (!dynamic && dynamicReturnBoundary !== null) {
      throw new Error('only a Dynamic callee records the dynamic return-boundary set');
    }
    this.mode = mode;
    this.callee = callee;
    this.signature = signature;
    this.parameterBoundaryOpIds = parameterBoundaryOpIds.slice();
    this.returnBoundaryOpId = returnBoundaryOpId;
    this.dynamicReturnBoundary = dynamicReturnBoundary;
    this.bodyBlock = bodyBlock;
    this.externalEntryRef = externalEntryRef;
  }
}

export class ExternalEntryPayload extends KindPayload {
  readonly exportName: string;
  readonly function: FunctionId;
  readonly signature: DescFunc;
  readonly async: boolean;
  readonly returnBoundaryOpId: OpId;
  readonly completionDescriptor: RuntimeDescriptor | null;

  constructor(exportName: string, functionId: FunctionId, signature: DescFunc, async: boolean,
              returnBoundaryOpId: OpId, completionDescriptor?: RuntimeDescriptor | null) {
    super();
    if (exportName === null) {
      throw new Error('exportName must not be null');
    }
    if (functionId === null) {
      throw new Error('function must not be null');
    }
    if (signature === null) {
      throw new Error('signature must not be null');
    }
    if (returnBoundaryOpId === null) {
      throw new Error('returnBoundaryOpId must not be null');
    }
    this.exportName = exportName;
    this.function = functionId;
    this.signature = signature;
    this.async = async;
    this.returnBoundaryOpId = returnBoundaryOpId;
    this.completionDescriptor = completionDescriptor === undefined ? null : completionDescriptor;
  }
}

export class CallbackInvokePayload extends KindPayload {
  readonly function: ValueId;
  readonly descriptor: DescFunc;
  readonly parameterBoundaryOpIds: OpId[];
  readonly returnBoundaryOpId: OpId;

  constructor(functionValue: ValueId, descriptor: DescFunc, parameterBoundaryOpIds: OpId[],
              returnBoundaryOpId: OpId) {
    super();
    if (functionValue === null) {
      throw new Error('function must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    if (returnBoundaryOpId === null) {
      throw new Error('returnBoundaryOpId must not be null');
    }
    this.function = functionValue;
    this.descriptor = descriptor;
    this.parameterBoundaryOpIds = parameterBoundaryOpIds.slice();
    this.returnBoundaryOpId = returnBoundaryOpId;
  }
}

export class StdlibCallPayload extends KindPayload {
  readonly function: StdlibFunctionId;
  readonly args: ValueId[];
  readonly effectCapability: SemanticCapability;

  constructor(functionId: StdlibFunctionId, args: ValueId[], effectCapability: SemanticCapability) {
    super();
    if (functionId === null) {
      throw new Error('function must not be null');
    }
    if (effectCapability === null) {
      throw new Error('effectCapability must not be null');
    }
    this.function = functionId;
    this.args = args.slice();
    this.effectCapability = effectCapability;
  }

  selector(): ClosedSelector {
    return this.function;
  }
}

export class AsyncStartPayload extends KindPayload {
  readonly callee: CallCallee;
  readonly source: AsyncStartSource;
  readonly parameterBoundaryMode: ParameterBoundaryMode;
  readonly parameterBoundaryOpIds: OpId[];
  readonly completionDescriptor: RuntimeDescriptor;
  readonly returnBoundaryOpId: OpId | null;
  readonly hostOperationLabel: string | null;
  readonly externalAsyncLink: ExternalAsyncLink | null;

  constructor(callee: CallCallee, source: AsyncStartSource,
              parameterBoundaryMode: ParameterBoundaryMode, parameterBoundaryOpIds: OpId[],
              completionDescriptor: RuntimeDescriptor, returnBoundaryOpId: OpId | null,
              hostOperationLabel: string | null, externalAsyncLink: ExternalAsyncLink | null) {
    super();
    if (callee === null) {
      throw new Error('callee must not be null');
    }
    if (source === null) {
      throw new Error('source must not be null');
    }
    if (parameterBoundaryMode === null) {
      throw new Error('parameterBoundaryMode must not be null');
    }
    if (completionDescriptor === null) {
      throw new Error('completionDescriptor must not be null');
    }
    if (callee instanceof CallCalleeDynamic && source !== AsyncStartSource.DEAL_BODY) {
      throw new Error('a Dynamic ASYNC_START records source DEAL_BODY (the only resolution whose caller-recorded return boundary executes); the runtime derives the effective source from the resolved binding');
    }
    this.callee = callee;
    this.source = source;
    this.parameterBoundaryMode = parameterBoundaryMode;
    this.parameterBoundaryOpIds = parameterBoundaryOpIds.slice();
    this.completionDescriptor = completionDescriptor;
    this.returnBoundaryOpId = returnBoundaryOpId;
    this.hostOperationLabel = hostOperationLabel;
    this.externalAsyncLink = externalAsyncLink;
  }
}

export class AwaitPayload extends KindPayload {
  readonly token: AsyncTokenId;
  readonly completionDescriptor: RuntimeDescriptor;
  readonly completionBoundaryOpId: OpId;

  constructor(token: AsyncTokenId, completionDescriptor: RuntimeDescriptor,
              completionBoundaryOpId: OpId) {
    super();
    if (token === null) {
      throw new Error('token must not be null');
    }
    if (completionDescriptor === null) {
      throw new Error('completionDescriptor must not be null');
    }
    if (completionBoundaryOpId === null) {
      throw new Error('completionBoundaryOpId must not be null');
    }
    this.token = token;
    this.completionDescriptor = completionDescriptor;
    this.completionBoundaryOpId = completionBoundaryOpId;
  }
}

export class BranchPayload extends KindPayload {
  readonly selector: ControlSelector;
  readonly condition: ValueId;
  readonly selectedBlock: BlockId;
  readonly alternateBlock: BlockId | null;
  readonly selectedValue: ValueId | null;
  readonly alternateValue: ValueId | null;

  constructor(selector: ControlSelector, condition: ValueId, selectedBlock: BlockId,
              alternateBlock?: BlockId | null, selectedValue?: ValueId | null,
              alternateValue?: ValueId | null) {
    super();
    if (selector === null) {
      throw new Error('selector must not be null');
    }
    if (condition === null) {
      throw new Error('condition must not be null');
    }
    if (selectedBlock === null) {
      throw new Error('selectedBlock must not be null');
    }
    const alternate = alternateBlock === undefined ? null : alternateBlock;
    const selected = selectedValue === undefined ? null : selectedValue;
    const alternateV = alternateValue === undefined ? null : alternateValue;
    if (selector === ControlSelector.CONDITIONAL) {
      if (alternate === null || selected === null || alternateV === null) {
        throw new Error('conditional branch requires both blocks and values');
      }
    } else if (selected !== null || alternateV !== null) {
      throw new Error('only CONDITIONAL carries explicit branch values');
    }
    this.selector = selector;
    this.condition = condition;
    this.selectedBlock = selectedBlock;
    this.alternateBlock = alternate;
    this.selectedValue = selected;
    this.alternateValue = alternateV;
  }
}

export class LoopPayload extends KindPayload {
  readonly selector: ControlSelector;
  readonly initBlock: BlockId | null;
  readonly condition: ValueId;
  readonly bodyBlock: BlockId;
  readonly updateBlock: BlockId | null;
  readonly perIteration: BindingGeneration[];

  constructor(selector: ControlSelector, initBlock: BlockId | null, condition: ValueId,
              bodyBlock: BlockId, updateBlock: BlockId | null, perIteration: BindingGeneration[] = []) {
    super();
    if (selector === null) {
      throw new Error('selector must not be null');
    }
    if (condition === null) {
      throw new Error('condition must not be null');
    }
    if (bodyBlock === null) {
      throw new Error('bodyBlock must not be null');
    }
    this.selector = selector;
    this.initBlock = initBlock;
    this.condition = condition;
    this.bodyBlock = bodyBlock;
    this.updateBlock = updateBlock;
    this.perIteration = perIteration.slice();
  }
}

export class ForEachPayload extends KindPayload {
  readonly mode: IterationMode;
  readonly iterable: ValueId;
  readonly binding: BindingId;
  readonly generation: number;
  readonly body: BlockId;

  constructor(mode: IterationMode, iterable: ValueId, binding: BindingId,
              generation: number, body: BlockId) {
    super();
    if (mode === null) {
      throw new Error('mode must not be null');
    }
    if (iterable === null) {
      throw new Error('iterable must not be null');
    }
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    if (body === null) {
      throw new Error('body must not be null');
    }
    if (generation < 0) {
      throw new Error('generation must be >= 0, got ' + generation);
    }
    this.mode = mode;
    this.iterable = iterable;
    this.binding = binding;
    this.generation = generation;
    this.body = body;
  }
}

export class TryCatchPayload extends KindPayload {
  readonly tryBlock: BlockId;
  readonly catchBinding: BindingId;
  readonly catchBlock: BlockId;

  constructor(tryBlock: BlockId, catchBinding: BindingId, catchBlock: BlockId) {
    super();
    if (tryBlock === null) {
      throw new Error('tryBlock must not be null');
    }
    if (catchBinding === null) {
      throw new Error('catchBinding must not be null');
    }
    if (catchBlock === null) {
      throw new Error('catchBlock must not be null');
    }
    this.tryBlock = tryBlock;
    this.catchBinding = catchBinding;
    this.catchBlock = catchBlock;
  }
}

export class ThrowPayload extends KindPayload {
  readonly errorValue: ValueId;

  constructor(errorValue: ValueId) {
    super();
    if (errorValue === null) {
      throw new Error('errorValue must not be null');
    }
    this.errorValue = errorValue;
  }
}

export class ReturnPayload extends KindPayload {
  readonly value: ValueId | null;
  readonly function: FunctionId;
  readonly enclosingInvocationOpId: OpId;
  readonly returnBoundaryOpId: OpId;

  constructor(value: ValueId | null, functionId: FunctionId, enclosingInvocationOpId: OpId,
              returnBoundaryOpId: OpId) {
    super();
    if (functionId === null) {
      throw new Error('function must not be null');
    }
    if (enclosingInvocationOpId === null) {
      throw new Error('enclosingInvocationOpId must not be null');
    }
    if (returnBoundaryOpId === null) {
      throw new Error('returnBoundaryOpId must not be null');
    }
    this.value = value;
    this.function = functionId;
    this.enclosingInvocationOpId = enclosingInvocationOpId;
    this.returnBoundaryOpId = returnBoundaryOpId;
  }
}

export class BreakPayload extends KindPayload {
  readonly loopId: OpId;

  constructor(loopId: OpId) {
    super();
    if (loopId === null) {
      throw new Error('loopId must not be null');
    }
    this.loopId = loopId;
  }
}

export class ContinuePayload extends KindPayload {
  readonly loopId: OpId;

  constructor(loopId: OpId) {
    super();
    if (loopId === null) {
      throw new Error('loopId must not be null');
    }
    this.loopId = loopId;
  }
}

export class UnreachablePayload extends KindPayload {
  readonly completion: ValueId;

  constructor(completion: ValueId) {
    super();
    if (completion === null) {
      throw new Error('completion must not be null');
    }
    this.completion = completion;
  }
}

export class DiscardPayload extends KindPayload {
  readonly value: ValueId;

  constructor(value: ValueId) {
    super();
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.value = value;
  }
}

export class ClassNewPayload extends KindPayload {
  readonly classId: ClassId;
  readonly layout: ClassLayout;
  readonly providedFields: ProvidedField[];
  readonly constructionProvider: ConstructionProvider;
  readonly classFactoryRef: ClassFactoryId | null;
  readonly fieldBoundaries: FieldBoundary[];

  constructor(classId: ClassId, layout: ClassLayout, providedFields: ProvidedField[],
              constructionProvider: ConstructionProvider, classFactoryRef: ClassFactoryId | null,
              fieldBoundaries: FieldBoundary[]) {
    super();
    if (classId === null) {
      throw new Error('classId must not be null');
    }
    if (layout === null) {
      throw new Error('layout must not be null');
    }
    if (constructionProvider === null) {
      throw new Error('constructionProvider must not be null');
    }
    this.classId = classId;
    this.layout = layout;
    this.providedFields = providedFields.slice();
    this.constructionProvider = constructionProvider;
    this.classFactoryRef = classFactoryRef;
    this.fieldBoundaries = fieldBoundaries.slice();
  }
}

export class ClassFactoryPayload extends KindPayload {
  readonly classId: ClassId;
  readonly callerOpRef: OpId;

  constructor(classId: ClassId, callerOpRef: OpId) {
    super();
    if (classId === null) {
      throw new Error('classId must not be null');
    }
    if (callerOpRef === null) {
      throw new Error('callerOpRef must not be null');
    }
    this.classId = classId;
    this.callerOpRef = callerOpRef;
  }
}

export class FieldReadPayload extends KindPayload {
  readonly classValue: ValueId;
  readonly classId: ClassId;
  readonly field: string;
  readonly classFactoryRef: ClassFactoryId | null;

  constructor(classValue: ValueId, classId: ClassId, field: string,
              classFactoryRef?: ClassFactoryId | null) {
    super();
    if (classValue === null) {
      throw new Error('classValue must not be null');
    }
    if (classId === null) {
      throw new Error('classId must not be null');
    }
    if (field === null) {
      throw new Error('field must not be null');
    }
    this.classValue = classValue;
    this.classId = classId;
    this.field = field;
    this.classFactoryRef = classFactoryRef === undefined ? null : classFactoryRef;
  }
}

export class FieldWritePayload extends KindPayload {
  readonly classValue: ValueId;
  readonly classId: ClassId;
  readonly field: string;
  readonly value: ValueId;
  readonly classFactoryRef: ClassFactoryId | null;

  constructor(classValue: ValueId, classId: ClassId, field: string, value: ValueId,
              classFactoryRef?: ClassFactoryId | null) {
    super();
    if (classValue === null) {
      throw new Error('classValue must not be null');
    }
    if (classId === null) {
      throw new Error('classId must not be null');
    }
    if (field === null) {
      throw new Error('field must not be null');
    }
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.classValue = classValue;
    this.classId = classId;
    this.field = field;
    this.value = value;
    this.classFactoryRef = classFactoryRef === undefined ? null : classFactoryRef;
  }
}

export class FieldDeletePayload extends KindPayload {
  readonly classValue: ValueId;
  readonly classId: ClassId;
  readonly field: string;
  readonly classFactoryRef: ClassFactoryId | null;

  constructor(classValue: ValueId, classId: ClassId, field: string,
              classFactoryRef?: ClassFactoryId | null) {
    super();
    if (classValue === null) {
      throw new Error('classValue must not be null');
    }
    if (classId === null) {
      throw new Error('classId must not be null');
    }
    if (field === null) {
      throw new Error('field must not be null');
    }
    this.classValue = classValue;
    this.classId = classId;
    this.field = field;
    this.classFactoryRef = classFactoryRef === undefined ? null : classFactoryRef;
  }
}

export class JsonParsePayload extends KindPayload {
  readonly jsonString: ValueId;
  readonly target: RuntimeDescriptor;

  constructor(jsonString: ValueId, target: RuntimeDescriptor) {
    super();
    this.jsonString = jsonString;
    this.target = target;
  }
}

export class JsonFromClassPayload extends KindPayload {
  readonly layout: ClassLayout;
  readonly jsonString: ValueId;

  constructor(layout: ClassLayout, jsonString: ValueId) {
    super();
    if (layout === null) {
      throw new Error('layout must not be null');
    }
    if (jsonString === null) {
      throw new Error('jsonString must not be null');
    }
    this.layout = layout;
    this.jsonString = jsonString;
  }
}

export class JsonToClassPayload extends KindPayload {
  readonly classValue: ValueId;
  readonly layout: ClassLayout;

  constructor(classValue: ValueId, layout: ClassLayout) {
    super();
    if (classValue === null) {
      throw new Error('classValue must not be null');
    }
    if (layout === null) {
      throw new Error('layout must not be null');
    }
    this.classValue = classValue;
    this.layout = layout;
  }
}

export class ModuleInitPayload extends KindPayload {
  readonly module: ModuleId;
  readonly imports: ModuleId[];
  readonly initBlock: BlockId;

  constructor(module: ModuleId, imports: ModuleId[], initBlock: BlockId) {
    super();
    if (module === null) {
      throw new Error('module must not be null');
    }
    if (initBlock === null) {
      throw new Error('initBlock must not be null');
    }
    this.module = module;
    this.imports = imports.slice();
    this.initBlock = initBlock;
  }
}

export class ModuleImportPayload extends KindPayload {
  readonly rawSpecifier: string;
  readonly resolvedModule: ModuleId;
  readonly kind: ModuleImportKind;
  readonly aliasCells: BindingId[];

  constructor(rawSpecifier: string, resolvedModule: ModuleId, kind: ModuleImportKind,
              aliasCells?: BindingId[]) {
    super();
    if (rawSpecifier === null) {
      throw new Error('rawSpecifier must not be null');
    }
    if (resolvedModule === null) {
      throw new Error('resolvedModule must not be null');
    }
    if (kind === null) {
      throw new Error('kind must not be null');
    }
    const cells = aliasCells === undefined ? [] : aliasCells.slice();
    for (let i = 0; i < cells.length; i++) {
      if (cells[i] === null) {
        throw new Error('aliasCells entries must not be null');
      }
    }
    this.rawSpecifier = rawSpecifier;
    this.resolvedModule = resolvedModule;
    this.kind = kind;
    this.aliasCells = cells;
  }
}

export class ExportReadPayload extends KindPayload {
  readonly module: ModuleId;
  readonly name: string;
  readonly descriptor: RuntimeDescriptor;
  readonly value: ValueId;

  constructor(module: ModuleId, name: string, descriptor: RuntimeDescriptor, value: ValueId) {
    super();
    if (module === null) {
      throw new Error('module must not be null');
    }
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.module = module;
    this.name = name;
    this.descriptor = descriptor;
    this.value = value;
  }
}

export class ExportPublishPayload extends KindPayload {
  readonly module: ModuleId;
  readonly name: string;
  readonly descriptor: RuntimeDescriptor;
  readonly value: ValueId;

  constructor(module: ModuleId, name: string, descriptor: RuntimeDescriptor, value: ValueId) {
    super();
    if (module === null) {
      throw new Error('module must not be null');
    }
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.module = module;
    this.name = name;
    this.descriptor = descriptor;
    this.value = value;
  }
}

export class EntryInvokePayload extends KindPayload {
  readonly module: ModuleId;
  readonly mainFunction: FunctionId;

  constructor(module: ModuleId, mainFunction: FunctionId) {
    super();
    if (module === null) {
      throw new Error('module must not be null');
    }
    if (mainFunction === null) {
      throw new Error('mainFunction must not be null');
    }
    this.module = module;
    this.mainFunction = mainFunction;
  }
}
