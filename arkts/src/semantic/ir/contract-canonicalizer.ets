// ContractSnapshotCanonicalizer — port of the operation-contract snapshot
// canonicalizer: the canonical JSON projection (sorted keys, canonical
// descriptors, per-kind payloads) and the pinned SHA-256 digest.

import {
  SemanticId, ValueId, OpId, BindingId, BlockId, FunctionId, ModuleId, ClassId, ClassFactoryId
} from './ids';
import { AnchorId } from './source-origin';
import { AsyncTokenCanonical, AsyncTokenAlias, AsyncTokenId } from './async-token-id';
import { FunctionAllocationIdentity } from './id-allocator';
import {
  ScalarValue, ScalarNull, ScalarUndefined, ScalarBoolean, ScalarNumber, ScalarString
} from './scalar-value';
import {
  RuntimeDescriptor, DescString, DescUndefined, DescNull, DescUnknown, DescVoid,
  DescBoolean, DescNumber, DescTable, DescClass, DescArray, DescNullable, DescFunc
} from './runtime-descriptor';
import {
  ClosedSelector, UnarySelector, BinarySelector, ControlSelector, StdlibFunctionId, BoundaryRealization,
  RuntimeValidation, RepresentationProof, BindingGeneration, BindingImmutabilityProof,
  ExternalAsyncLink
} from './selectors';
import {
  KindPayload, ConstPayload, UnaryPayload, BinaryPayload, StringConcatPayload, ArrayNewPayload,
  TableNewPayload, ArrayLengthPayload, ObjectKeysPayload, ArrayElementGetPayload, ArrayHasPayload, ArrayJoinPayload,
  ArraySearchPayload, ArrayConcatPayload, ArraySlicePayload, ArrayPopPayload, ArraySplicePayload,
  MemberReadPayload, MemberWritePayload, MemberDeletePayload,
  IndexNormalizePayload, IndexReadPayload, IndexWritePayload, IndexDeletePayload,
  OptionalReadPayload, HasFieldPayload, BoundaryPayload, BindingAllocPayload, BindingInitPayload,
  BindingLoadPayload, BindingStorePayload, RecursiveGroupInitPayload, ClosureNewPayload,
  FunctionAdaptPayload, AssignPayload, DeletePayload, CallPayload, ExternalEntryPayload,
  CallbackInvokePayload, StdlibCallPayload, AsyncStartPayload, AwaitPayload, BranchPayload,
  LoopPayload, ForEachPayload, TryCatchPayload, ThrowPayload, ReturnPayload, BreakPayload,
  ContinuePayload, DiscardPayload, UnreachablePayload, ClassNewPayload, ClassFactoryPayload, FieldReadPayload,
  FieldWritePayload, FieldDeletePayload, JsonFromClassPayload, JsonToClassPayload,
  ModuleInitPayload, ModuleImportPayload, ExportReadPayload, ExportPublishPayload,
  EntryInvokePayload, CallCallee, CallCalleeStatic, CallCalleeIndirect, CallCalleeDynamic,
  DynamicReturnBoundary, TableEntry, ProvidedField, FieldBoundary
} from './kind-payload';
import {
  FunctionExecutionBinding, LoweredBodyBinding, AdapterBinding, HostFunctionBinding,
  HostFunctionValueBinding, ExternalFunctionBinding, DynamicFunctionValueBinding,
  ClassFieldLayout, ClassLayout, AdaptSourceRef, AdaptValueRef
} from './execution-binding';
import {
  CanonicalJson, CanonicalValue, CanonicalStr, CanonicalInt, CanonicalEntry
} from './canonical-json';
import { OperationContractSnapshot, InternalResultType } from './semantic-op';

export class ContractSnapshotCanonicalizer {
  static readonly FIELD_VERSION: string = 'version';
  static readonly FIELD_OP_KIND: string = 'opKind';
  static readonly FIELD_RESULT_TYPE: string = 'resultType';
  static readonly FIELD_OPERAND_TYPES: string = 'operandTypes';
  static readonly FIELD_SELECTOR: string = 'selector';
  static readonly FIELD_PAYLOAD: string = 'payload';
  static readonly FIELD_FAILURE_POLICY: string = 'failurePolicy';
  static readonly FIELD_REFERENCED_SEMANTIC_IDS: string = 'referencedSemanticIds';

  static toJson(snapshot: OperationContractSnapshot): CanonicalValue {
    if (snapshot === null) {
      throw new Error('snapshot must not be null');
    }
    const operandTypes: CanonicalValue[] = [];
    for (let i = 0; i < snapshot.operandTypes.length; i++) {
      operandTypes.push(ContractSnapshotCanonicalizer.descriptorText(snapshot.operandTypes[i]));
    }
    const referencedIds: CanonicalValue[] = [];
    for (let i = 0; i < snapshot.referencedSemanticIds.length; i++) {
      referencedIds.push(ContractSnapshotCanonicalizer.semanticIdJson(snapshot.referencedSemanticIds[i]));
    }
    return CanonicalJson.obj([
      CanonicalJson.e(ContractSnapshotCanonicalizer.FIELD_FAILURE_POLICY,
        CanonicalJson.str(snapshot.failurePolicy.name)),
      CanonicalJson.e(ContractSnapshotCanonicalizer.FIELD_OP_KIND,
        CanonicalJson.str(snapshot.opKind.name)),
      CanonicalJson.e(ContractSnapshotCanonicalizer.FIELD_OPERAND_TYPES,
        CanonicalJson.arr(operandTypes)),
      CanonicalJson.e(ContractSnapshotCanonicalizer.FIELD_PAYLOAD,
        ContractSnapshotCanonicalizer.payloadJson(snapshot.payload)),
      CanonicalJson.e(ContractSnapshotCanonicalizer.FIELD_REFERENCED_SEMANTIC_IDS,
        CanonicalJson.arr(referencedIds)),
      CanonicalJson.e(ContractSnapshotCanonicalizer.FIELD_RESULT_TYPE,
        ContractSnapshotCanonicalizer.resultTypeJson(snapshot.resultType)),
      CanonicalJson.e(ContractSnapshotCanonicalizer.FIELD_SELECTOR,
        snapshot.selector === null ? CanonicalJson.nullValue()
          : CanonicalJson.str(ContractSnapshotCanonicalizer.selectorName(snapshot.selector))),
      CanonicalJson.e(ContractSnapshotCanonicalizer.FIELD_VERSION,
        CanonicalJson.intValue(snapshot.version))
    ]);
  }

  static serialize(snapshot: OperationContractSnapshot): string {
    return CanonicalJson.serializeBytes(ContractSnapshotCanonicalizer.toJson(snapshot));
  }

  static digest(snapshot: OperationContractSnapshot): string {
    return CanonicalJson.sha256Hex(ContractSnapshotCanonicalizer.serialize(snapshot));
  }

  static descriptorText(descriptor: RuntimeDescriptor): CanonicalStr {
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    return CanonicalJson.str(descriptor.canonicalSpecText());
  }

  static resultTypeJson(resultType: RuntimeDescriptor | InternalResultType | null): CanonicalValue {
    if (resultType === null) {
      return CanonicalJson.nullValue();
    }
    if (resultType instanceof RuntimeDescriptor) {
      return ContractSnapshotCanonicalizer.descriptorText(resultType as RuntimeDescriptor);
    }
    if (resultType instanceof InternalResultType) {
      return CanonicalJson.str((resultType as InternalResultType).name);
    }
    throw new Error('unknown result type shape');
  }

  static scalarJson(scalar: ScalarValue): CanonicalValue {
    if (scalar === null) {
      throw new Error('scalar must not be null');
    }
    if (scalar instanceof ScalarNull) {
      return CanonicalJson.nullValue();
    }
    if (scalar instanceof ScalarUndefined) {
      return CanonicalJson.obj([CanonicalJson.e('undefined', CanonicalJson.bool(true))]);
    }
    if (scalar instanceof ScalarBoolean) {
      return CanonicalJson.bool((scalar as ScalarBoolean).value);
    }
    if (scalar instanceof ScalarNumber) {
      return CanonicalJson.number((scalar as ScalarNumber).value);
    }
    if (scalar instanceof ScalarString) {
      return CanonicalJson.str((scalar as ScalarString).value);
    }
    throw new Error('unknown scalar shape');
  }

  static semanticIdJson(id: SemanticId | AsyncTokenId): CanonicalValue {
    if (id === null) {
      throw new Error('id must not be null');
    }
    if (id instanceof ModuleId) {
      const m = id as ModuleId;
      return CanonicalJson.obj([
        CanonicalJson.e('path', CanonicalJson.str(m.path)),
        CanonicalJson.e('type', CanonicalJson.str('module'))
      ]);
    }
    if (id instanceof ClassId) {
      const c = id as ClassId;
      return CanonicalJson.obj([
        CanonicalJson.e('modulePath', CanonicalJson.str(c.modulePath)),
        CanonicalJson.e('name', CanonicalJson.str(c.name)),
        CanonicalJson.e('type', CanonicalJson.str('class'))
      ]);
    }
    if (id instanceof FunctionId) {
      const f = id as FunctionId;
      return CanonicalJson.obj([
        CanonicalJson.e('id', ContractSnapshotCanonicalizer.idValue(f.id, 'FunctionId')),
        CanonicalJson.e('type', CanonicalJson.str('function'))
      ]);
    }
    if (id instanceof BindingId) {
      const b = id as BindingId;
      return CanonicalJson.obj([
        CanonicalJson.e('id', ContractSnapshotCanonicalizer.idValue(b.id, 'BindingId')),
        CanonicalJson.e('type', CanonicalJson.str('binding'))
      ]);
    }
    if (id instanceof ValueId) {
      const v = id as ValueId;
      return CanonicalJson.obj([
        CanonicalJson.e('id', ContractSnapshotCanonicalizer.idValue(v.id, 'ValueId')),
        CanonicalJson.e('type', CanonicalJson.str('value'))
      ]);
    }
    if (id instanceof AnchorId) {
      const a = id as AnchorId;
      return CanonicalJson.obj([
        CanonicalJson.e('id', ContractSnapshotCanonicalizer.idValue(a.id, 'AnchorId')),
        CanonicalJson.e('type', CanonicalJson.str('anchor'))
      ]);
    }
    if (id instanceof BlockId) {
      const b = id as BlockId;
      return CanonicalJson.obj([
        CanonicalJson.e('id', ContractSnapshotCanonicalizer.idValue(b.id, 'BlockId')),
        CanonicalJson.e('type', CanonicalJson.str('block'))
      ]);
    }
    if (id instanceof OpId) {
      const o = id as OpId;
      return CanonicalJson.obj([
        CanonicalJson.e('id', ContractSnapshotCanonicalizer.idValue(o.id, 'OpId')),
        CanonicalJson.e('modulePath', CanonicalJson.str(o.module.path)),
        CanonicalJson.e('type', CanonicalJson.str('op'))
      ]);
    }
    if (id instanceof ClassFactoryId) {
      const c = id as ClassFactoryId;
      return CanonicalJson.obj([
        CanonicalJson.e('id', ContractSnapshotCanonicalizer.idValue(c.id, 'ClassFactoryId')),
        CanonicalJson.e('type', CanonicalJson.str('classFactory'))
      ]);
    }
    if (id instanceof FunctionAllocationIdentity) {
      const f = id as FunctionAllocationIdentity;
      return CanonicalJson.obj([
        CanonicalJson.e('id', ContractSnapshotCanonicalizer.idValue(f.id, 'FunctionAllocationIdentity')),
        CanonicalJson.e('type', CanonicalJson.str('functionAllocation'))
      ]);
    }
    if (id instanceof AsyncTokenCanonical) {
      const c = id as AsyncTokenCanonical;
      return CanonicalJson.obj([
        CanonicalJson.e('owner', CanonicalJson.str(c.owner.name)),
        CanonicalJson.e('tokenId', ContractSnapshotCanonicalizer.idValue(c.id, 'tokenId')),
        CanonicalJson.e('type', CanonicalJson.str('tokenCanonical'))
      ]);
    }
    if (id instanceof AsyncTokenAlias) {
      const a = id as AsyncTokenAlias;
      return CanonicalJson.obj([
        CanonicalJson.e('linkKind', CanonicalJson.str(a.linkKind.name)),
        CanonicalJson.e('referent', ContractSnapshotCanonicalizer.semanticIdJson(a.referent)),
        CanonicalJson.e('tokenId', ContractSnapshotCanonicalizer.idValue(a.id, 'tokenId')),
        CanonicalJson.e('type', CanonicalJson.str('tokenAlias'))
      ]);
    }
    throw new Error('unexpected semantic id shape');
  }

  private static idValue(id: number, what: string): CanonicalInt {
    if (id > 2147483647 || id < -2147483648) {
      throw new Error(what + ' ' + id + ' is outside the canonical JSON signed32 integer range');
    }
    return CanonicalJson.intValue(id);
  }

  static realizationJson(realization: BoundaryRealization): CanonicalValue {
    if (realization === null) {
      throw new Error('realization must not be null');
    }
    if (realization instanceof RuntimeValidation) {
      const r = realization as RuntimeValidation;
      return CanonicalJson.obj([
        CanonicalJson.e('checkId', CanonicalJson.str(r.checkId)),
        CanonicalJson.e('type', CanonicalJson.str('runtimeValidation'))
      ]);
    }
    if (realization instanceof RepresentationProof) {
      const p = realization as RepresentationProof;
      return CanonicalJson.obj([
        CanonicalJson.e('proofKind', CanonicalJson.str(p.proofKind)),
        CanonicalJson.e('type', CanonicalJson.str('representationProof'))
      ]);
    }
    throw new Error('unknown realization shape');
  }

  static bindingJson(binding: FunctionExecutionBinding): CanonicalValue {
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    if (binding instanceof LoweredBodyBinding) {
      const b = binding as LoweredBodyBinding;
      return CanonicalJson.obj([
        CanonicalJson.e('blockId', ContractSnapshotCanonicalizer.semanticIdJson(b.blockId)),
        CanonicalJson.e('functionId', ContractSnapshotCanonicalizer.semanticIdJson(b.functionId)),
        CanonicalJson.e('type', CanonicalJson.str('loweredBody'))
      ]);
    }
    if (binding instanceof AdapterBinding) {
      const b = binding as AdapterBinding;
      return CanonicalJson.obj([
        CanonicalJson.e('adaptOpId', ContractSnapshotCanonicalizer.semanticIdJson(b.adaptOpId)),
        CanonicalJson.e('captureMode', CanonicalJson.str(b.captureMode.name)),
        CanonicalJson.e('sourceRef', ContractSnapshotCanonicalizer.sourceRefJson(b.sourceRef)),
        CanonicalJson.e('sourceSignature', ContractSnapshotCanonicalizer.descriptorText(b.sourceSignature)),
        CanonicalJson.e('targetSignature', ContractSnapshotCanonicalizer.descriptorText(b.targetSignature)),
        CanonicalJson.e('type', CanonicalJson.str('adapter'))
      ]);
    }
    if (binding instanceof HostFunctionBinding) {
      const b = binding as HostFunctionBinding;
      return CanonicalJson.obj([
        CanonicalJson.e('descriptor', ContractSnapshotCanonicalizer.descriptorText(b.descriptor)),
        CanonicalJson.e('exportName', CanonicalJson.str(b.exportName)),
        CanonicalJson.e('hostModuleId', ContractSnapshotCanonicalizer.semanticIdJson(b.hostModuleId)),
        CanonicalJson.e('importCellId', b.importCell === null
          ? CanonicalJson.nullValue() : ContractSnapshotCanonicalizer.semanticIdJson(b.importCell)),
        CanonicalJson.e('type', CanonicalJson.str('hostFunction'))
      ]);
    }
    if (binding instanceof HostFunctionValueBinding) {
      const b = binding as HostFunctionValueBinding;
      return CanonicalJson.obj([
        CanonicalJson.e('descriptor', ContractSnapshotCanonicalizer.descriptorText(b.descriptor)),
        CanonicalJson.e('hostModuleId', ContractSnapshotCanonicalizer.semanticIdJson(b.hostModuleId)),
        CanonicalJson.e('materializingBoundaryOpId',
          ContractSnapshotCanonicalizer.semanticIdJson(b.materializingBoundaryOpId)),
        CanonicalJson.e('type', CanonicalJson.str('hostFunctionValue'))
      ]);
    }
    if (binding instanceof ExternalFunctionBinding) {
      const b = binding as ExternalFunctionBinding;
      return CanonicalJson.obj([
        CanonicalJson.e('descriptor', ContractSnapshotCanonicalizer.descriptorText(b.descriptor)),
        CanonicalJson.e('executionOwner', CanonicalJson.str(b.executionOwner.name)),
        CanonicalJson.e('exportName', CanonicalJson.str(b.exportName)),
        CanonicalJson.e('moduleId', ContractSnapshotCanonicalizer.semanticIdJson(b.moduleId)),
        CanonicalJson.e('type', CanonicalJson.str('externalFunction'))
      ]);
    }
    if (binding instanceof DynamicFunctionValueBinding) {
      const b = binding as DynamicFunctionValueBinding;
      return CanonicalJson.obj([
        CanonicalJson.e('descriptor', ContractSnapshotCanonicalizer.descriptorText(b.descriptor)),
        CanonicalJson.e('materializingBoundaryOpId',
          ContractSnapshotCanonicalizer.semanticIdJson(b.materializingOpId)),
        CanonicalJson.e('type', CanonicalJson.str('dynamicFunctionValue'))
      ]);
    }
    throw new Error('unknown binding shape');
  }

  static calleeJson(callee: CallCallee): CanonicalValue {
    if (callee === null) {
      throw new Error('callee must not be null');
    }
    if (callee instanceof CallCalleeStatic) {
      const s = callee as CallCalleeStatic;
      return CanonicalJson.obj([
        CanonicalJson.e('binding', ContractSnapshotCanonicalizer.bindingJson(s.binding)),
        CanonicalJson.e('type', CanonicalJson.str('static'))
      ]);
    }
    if (callee instanceof CallCalleeIndirect) {
      const i = callee as CallCalleeIndirect;
      return CanonicalJson.obj([
        CanonicalJson.e('callee', ContractSnapshotCanonicalizer.semanticIdJson(i.callee)),
        CanonicalJson.e('type', CanonicalJson.str('indirect'))
      ]);
    }
    if (callee instanceof CallCalleeDynamic) {
      const d = callee as CallCalleeDynamic;
      return CanonicalJson.obj([
        CanonicalJson.e('callee', ContractSnapshotCanonicalizer.semanticIdJson(d.callee)),
        CanonicalJson.e('type', CanonicalJson.str('dynamic'))
      ]);
    }
    throw new Error('unknown callee shape');
  }

  static dynamicReturnBoundaryJson(boundary: DynamicReturnBoundary): CanonicalValue {
    if (boundary === null) {
      throw new Error('boundary must not be null');
    }
    return CanonicalJson.obj([
      CanonicalJson.e('dealBodyBoundaryOpId',
        ContractSnapshotCanonicalizer.semanticIdJson(boundary.dealBodyBoundaryOpId)),
      CanonicalJson.e('externalBoundaryOpId',
        ContractSnapshotCanonicalizer.semanticIdJson(boundary.externalBoundaryOpId)),
      CanonicalJson.e('hostBoundaryOpId',
        ContractSnapshotCanonicalizer.semanticIdJson(boundary.hostBoundaryOpId))
    ]);
  }

  static sourceRefJson(sourceRef: AdaptSourceRef): CanonicalValue {
    if (sourceRef === null) {
      throw new Error('sourceRef must not be null');
    }
    if (sourceRef instanceof AdaptValueRef) {
      const v = sourceRef as AdaptValueRef;
      return CanonicalJson.obj([
        CanonicalJson.e('type', CanonicalJson.str('value')),
        CanonicalJson.e('value', ContractSnapshotCanonicalizer.semanticIdJson(v.value))
      ]);
    }
    throw new Error('unknown sourceRef shape');
  }

  static bindingGenerationJson(generation: BindingGeneration): CanonicalValue {
    if (generation === null) {
      throw new Error('generation must not be null');
    }
    return CanonicalJson.obj([
      CanonicalJson.e('binding', ContractSnapshotCanonicalizer.semanticIdJson(generation.binding)),
      CanonicalJson.e('generation', ContractSnapshotCanonicalizer.idValue(generation.generation, 'generation'))
    ]);
  }

  static immutabilityProofJson(proof: BindingImmutabilityProof): CanonicalValue {
    if (proof === null) {
      throw new Error('proof must not be null');
    }
    return CanonicalJson.obj([
      CanonicalJson.e('binding', ContractSnapshotCanonicalizer.semanticIdJson(proof.binding)),
      CanonicalJson.e('generation', ContractSnapshotCanonicalizer.idValue(proof.generation, 'generation'))
    ]);
  }

  static externalAsyncLinkJson(link: ExternalAsyncLink): CanonicalValue {
    if (link === null) {
      throw new Error('link must not be null');
    }
    return CanonicalJson.obj([
      CanonicalJson.e('calleeModuleId', ContractSnapshotCanonicalizer.semanticIdJson(link.calleeModuleId)),
      CanonicalJson.e('calleeTokenId', ContractSnapshotCanonicalizer.semanticIdJson(link.calleeTokenId)),
      CanonicalJson.e('exportName', CanonicalJson.str(link.exportName))
    ]);
  }

  static layoutJson(layout: ClassLayout): CanonicalValue {
    if (layout === null) {
      throw new Error('layout must not be null');
    }
    const fieldJsons: CanonicalValue[] = [];
    for (let i = 0; i < layout.fields.length; i++) {
      fieldJsons.push(ContractSnapshotCanonicalizer.fieldLayoutJson(layout.fields[i]));
    }
    return CanonicalJson.obj([
      CanonicalJson.e('classId', ContractSnapshotCanonicalizer.semanticIdJson(layout.classId)),
      CanonicalJson.e('fields', CanonicalJson.arr(fieldJsons))
    ]);
  }

  static fieldLayoutJson(field: ClassFieldLayout): CanonicalValue {
    if (field === null) {
      throw new Error('field must not be null');
    }
    return CanonicalJson.obj([
      CanonicalJson.e('constructionProvider', CanonicalJson.str(field.constructionProvider.name)),
      CanonicalJson.e('descriptor', ContractSnapshotCanonicalizer.descriptorText(field.descriptor)),
      CanonicalJson.e('name', CanonicalJson.str(field.name)),
      CanonicalJson.e('readonly', CanonicalJson.bool(field.readonly)),
      CanonicalJson.e('required', CanonicalJson.bool(field.required))
    ]);
  }

  static tableEntryJson(entry: TableEntry): CanonicalValue {
    if (entry === null) {
      throw new Error('entry must not be null');
    }
    return CanonicalJson.obj([
      CanonicalJson.e('key', CanonicalJson.str(entry.key)),
      CanonicalJson.e('value', ContractSnapshotCanonicalizer.semanticIdJson(entry.value))
    ]);
  }

  static providedFieldJson(field: ProvidedField): CanonicalValue {
    if (field === null) {
      throw new Error('field must not be null');
    }
    return CanonicalJson.obj([
      CanonicalJson.e('name', CanonicalJson.str(field.name)),
      CanonicalJson.e('valueOpId', ContractSnapshotCanonicalizer.semanticIdJson(field.valueOpId))
    ]);
  }

  static fieldBoundaryJson(boundary: FieldBoundary): CanonicalValue {
    if (boundary === null) {
      throw new Error('boundary must not be null');
    }
    return CanonicalJson.obj([
      CanonicalJson.e('boundaryOpId', ContractSnapshotCanonicalizer.semanticIdJson(boundary.boundaryOpId)),
      CanonicalJson.e('field', CanonicalJson.str(boundary.field)),
      CanonicalJson.e('kind', CanonicalJson.str(boundary.kind.name))
    ]);
  }

  static selectorName(selector: ClosedSelector): string {
    if (selector === null) {
      throw new Error('selector must not be null');
    }
    if (selector instanceof UnarySelector) {
      return (selector as UnarySelector).name;
    }
    if (selector instanceof BinarySelector) {
      return (selector as BinarySelector).name;
    }
    if (selector instanceof StdlibFunctionId) {
      return (selector as StdlibFunctionId).name;
    }
    throw new Error('unknown selector shape');
  }

  static payloadJson(payload: KindPayload): CanonicalValue {
    if (payload === null) {
      throw new Error('payload must not be null');
    }
    const idJson = ContractSnapshotCanonicalizer.semanticIdJson;
    const descText = ContractSnapshotCanonicalizer.descriptorText;
    const idValue = ContractSnapshotCanonicalizer.idValue;
    const arrOf = <T>(items: T[], map: (x: T) => CanonicalValue): CanonicalValue => {
      const out: CanonicalValue[] = [];
      for (let i = 0; i < items.length; i++) {
        out.push(map(items[i]));
      }
      return CanonicalJson.arr(out);
    };
    const e = CanonicalJson.e;
    const str = CanonicalJson.str;
    const nullv = CanonicalJson.nullValue;
    const bool = CanonicalJson.bool;
    const obj = CanonicalJson.obj;

    if (payload instanceof ConstPayload) {
      const p = payload as ConstPayload;
      return obj([e('value', ContractSnapshotCanonicalizer.scalarJson(p.value))]);
    }
    if (payload instanceof UnaryPayload) {
      const p = payload as UnaryPayload;
      return obj([
        e('selector', str(p.selector.name)),
        e('target', p.target === null ? nullv() : descText(p.target))
      ]);
    }
    if (payload instanceof BinaryPayload) {
      const p = payload as BinaryPayload;
      return obj([
        e('innerDescriptor', p.innerDescriptor === null ? nullv() : descText(p.innerDescriptor)),
        e('selector', str(p.selector.name)),
        e('side', p.side === null ? nullv() : str(p.side.name))
      ]);
    }
    if (payload instanceof StringConcatPayload) {
      const p = payload as StringConcatPayload;
      return obj([e('fragments', arrOf(p.fragments, idJson))]);
    }
    if (payload instanceof ArrayNewPayload) {
      const p = payload as ArrayNewPayload;
      return obj([
        e('elementBoundaryOpIds', arrOf(p.elementBoundaryOpIds, idJson)),
        e('elementDescriptor', descText(p.elementDescriptor)),
        e('values', arrOf(p.values, idJson))
      ]);
    }
    if (payload instanceof TableNewPayload) {
      const p = payload as TableNewPayload;
      return obj([e('entries', arrOf(p.entries, ContractSnapshotCanonicalizer.tableEntryJson))]);
    }
    if (payload instanceof ObjectKeysPayload) {
      return obj([e('receiver', idJson(payload.receiver))]);
    }
    if (payload instanceof ArrayLengthPayload) {
      const p = payload as ArrayLengthPayload;
      return obj([e('arrayValue', idJson(p.arrayValue))]);
    }
    if (payload instanceof ArrayElementGetPayload || payload instanceof ArrayHasPayload) {
      return obj([e('arrayValue', idJson(payload.arrayValue)), e('index', idJson(payload.index))]);
    }
    if (payload instanceof ArrayJoinPayload) {
      return obj([e('arrayValue', idJson(payload.arrayValue)), e('separator', idJson(payload.separator))]);
    }
    if (payload instanceof ArraySearchPayload) {
      return obj([e('arrayValue', idJson(payload.arrayValue)), e('fromIndex', idJson(payload.fromIndex)),
        e('includes', bool(payload.includes)), e('value', idJson(payload.value))]);
    }
    if (payload instanceof ArrayConcatPayload) {
      return obj([e('arrayValue', idJson(payload.arrayValue)), e('other', idJson(payload.other))]);
    }
    if (payload instanceof ArrayPopPayload) {
      return obj([e('arrayValue', idJson(payload.arrayValue))]);
    }
    if (payload instanceof ArraySplicePayload) {
      return obj([e('arrayValue', idJson(payload.arrayValue)), e('deleteCount', idJson(payload.deleteCount)),
        e('start', idJson(payload.start))]);
    }
    if (payload instanceof ArraySlicePayload) {
      return obj([e('arrayValue', idJson(payload.arrayValue)), e('end', idJson(payload.end)),
        e('start', idJson(payload.start))]);
    }
    if (payload instanceof MemberReadPayload) {
      const p = payload as MemberReadPayload;
      return obj([e('key', str(p.key)), e('table', idJson(p.table))]);
    }
    if (payload instanceof MemberWritePayload) {
      const p = payload as MemberWritePayload;
      return obj([e('key', str(p.key)), e('table', idJson(p.table)), e('value', idJson(p.value))]);
    }
    if (payload instanceof MemberDeletePayload) {
      const p = payload as MemberDeletePayload;
      return obj([e('key', str(p.key)), e('table', idJson(p.table))]);
    }
    if (payload instanceof IndexNormalizePayload) {
      const p = payload as IndexNormalizePayload;
      return obj([
        e('currentLength', idJson(p.currentLength)),
        e('mode', str(p.mode.name)),
        e('rawKey', idJson(p.rawKey))
      ]);
    }
    if (payload instanceof IndexReadPayload) {
      const p = payload as IndexReadPayload;
      return obj([
        e('container', idJson(p.container)),
        e('elementBoundaryOpId', idJson(p.elementBoundaryOpId)),
        e('slot', idJson(p.slot))
      ]);
    }
    if (payload instanceof IndexWritePayload) {
      const p = payload as IndexWritePayload;
      return obj([
        e('container', idJson(p.container)), e('slot', idJson(p.slot)), e('value', idJson(p.value))
      ]);
    }
    if (payload instanceof IndexDeletePayload) {
      const p = payload as IndexDeletePayload;
      return obj([e('container', idJson(p.container)), e('slot', idJson(p.slot))]);
    }
    if (payload instanceof OptionalReadPayload) {
      const p = payload as OptionalReadPayload;
      return obj([
        e('descriptor', descText(p.descriptor)),
        e('present', bool(p.present)),
        e('value', p.value === null ? nullv() : idJson(p.value))
      ]);
    }
    if (payload instanceof HasFieldPayload) {
      const p = payload as HasFieldPayload;
      return obj([
        e('dynamicKey', p.dynamicKey === null ? nullv() : idJson(p.dynamicKey)),
        e('key', p.key === null ? nullv() : str(p.key)),
        e('receiver', idJson(p.receiver))
      ]);
    }
    if (payload instanceof BoundaryPayload) {
      const p = payload as BoundaryPayload;
      return obj([
        e('descriptor', descText(p.descriptor)),
        e('input', idJson(p.input)),
        e('kind', str(p.kind.name)),
        e('realization', ContractSnapshotCanonicalizer.realizationJson(p.realization))
      ]);
    }
    if (payload instanceof BindingAllocPayload) {
      const p = payload as BindingAllocPayload;
      const entries: CanonicalEntry[] = [
        e('binding', idJson(p.binding)),
        e('cellKind', str(p.cellKind.name)),
        e('generation', idValue(p.generation, 'generation')),
        e('mutable', bool(p.mutable)),
        e('scope', idJson(p.scope))
      ];
      if (p.delayed) { entries.splice(2, 0, e('delayed', bool(true))); }
      return obj(entries);
    }
    if (payload instanceof BindingInitPayload) {
      const p = payload as BindingInitPayload;
      return obj([
        e('binding', idJson(p.binding)),
        e('generation', idValue(p.generation, 'generation')),
        e('value', p.value === null ? nullv() : idJson(p.value))
      ]);
    }
    if (payload instanceof BindingLoadPayload) {
      const p = payload as BindingLoadPayload;
      return obj([
        e('binding', idJson(p.binding)),
        e('generation', idValue(p.generation, 'generation'))
      ]);
    }
    if (payload instanceof BindingStorePayload) {
      const p = payload as BindingStorePayload;
      return obj([
        e('binding', idJson(p.binding)),
        e('generation', idValue(p.generation, 'generation')),
        e('value', p.value === null ? nullv() : idJson(p.value))
      ]);
    }
    if (payload instanceof RecursiveGroupInitPayload) {
      const p = payload as RecursiveGroupInitPayload;
      return obj([
        e('bindings', arrOf(p.bindings, idJson)),
        e('functions', arrOf(p.functions, idJson))
      ]);
    }
    if (payload instanceof ClosureNewPayload) {
      const p = payload as ClosureNewPayload;
      return obj([
        e('binding', ContractSnapshotCanonicalizer.bindingJson(p.binding)),
        e('captures', arrOf(p.captures, ContractSnapshotCanonicalizer.bindingGenerationJson)),
        e('function', idJson(p.function)),
        e('signature', descText(p.signature))
      ]);
    }
    if (payload instanceof FunctionAdaptPayload) {
      const p = payload as FunctionAdaptPayload;
      return obj([
        e('mode', str(p.mode.name)),
        e('proof', p.proof === null ? nullv() : ContractSnapshotCanonicalizer.immutabilityProofJson(p.proof)),
        e('source', ContractSnapshotCanonicalizer.sourceRefJson(p.source)),
        e('sourceSignature', descText(p.sourceSignature)),
        e('targetSignature', descText(p.targetSignature))
      ]);
    }
    if (payload instanceof AssignPayload) {
      const p = payload as AssignPayload;
      return obj([
        e('childOps', arrOf(p.childOps, idJson)),
        e('targetKind', str(p.targetKind.name))
      ]);
    }
    if (payload instanceof DeletePayload) {
      const p = payload as DeletePayload;
      return obj([
        e('childOps', arrOf(p.childOps, idJson)),
        e('targetKind', str(p.targetKind.name))
      ]);
    }
    if (payload instanceof CallPayload) {
      const p = payload as CallPayload;
      return obj([
        e('bodyBlock', p.bodyBlock === null ? nullv() : idJson(p.bodyBlock)),
        e('callee', ContractSnapshotCanonicalizer.calleeJson(p.callee)),
        e('dynamicReturnBoundary', p.dynamicReturnBoundary === null ? nullv()
          : ContractSnapshotCanonicalizer.dynamicReturnBoundaryJson(p.dynamicReturnBoundary)),
        e('externalEntryRef', p.externalEntryRef === null ? nullv() : idJson(p.externalEntryRef)),
        e('mode', str(p.mode.name)),
        e('parameterBoundaryOpIds', arrOf(p.parameterBoundaryOpIds, idJson)),
        e('returnBoundaryOpId', p.returnBoundaryOpId === null ? nullv() : idJson(p.returnBoundaryOpId)),
        e('signature', descText(p.signature))
      ]);
    }
    if (payload instanceof ExternalEntryPayload) {
      const p = payload as ExternalEntryPayload;
      return obj([
        e('async', bool(p.async)),
        e('completionDescriptor', p.completionDescriptor === null ? nullv() : descText(p.completionDescriptor)),
        e('exportName', str(p.exportName)),
        e('function', idJson(p.function)),
        e('returnBoundaryOpId', idJson(p.returnBoundaryOpId)),
        e('signature', descText(p.signature))
      ]);
    }
    if (payload instanceof CallbackInvokePayload) {
      const p = payload as CallbackInvokePayload;
      return obj([
        e('descriptor', descText(p.descriptor)),
        e('function', idJson(p.function)),
        e('parameterBoundaryOpIds', arrOf(p.parameterBoundaryOpIds, idJson)),
        e('returnBoundaryOpId', idJson(p.returnBoundaryOpId))
      ]);
    }
    if (payload instanceof StdlibCallPayload) {
      const p = payload as StdlibCallPayload;
      return obj([
        e('args', arrOf(p.args, idJson)),
        e('effectCapability', str(p.effectCapability.name)),
        e('function', str(p.function.name))
      ]);
    }
    if (payload instanceof AsyncStartPayload) {
      const p = payload as AsyncStartPayload;
      return obj([
        e('callee', ContractSnapshotCanonicalizer.calleeJson(p.callee)),
        e('completionDescriptor', descText(p.completionDescriptor)),
        e('externalAsyncLink', p.externalAsyncLink === null ? nullv()
          : ContractSnapshotCanonicalizer.externalAsyncLinkJson(p.externalAsyncLink)),
        e('hostOperationLabel', p.hostOperationLabel === null ? nullv() : str(p.hostOperationLabel)),
        e('parameterBoundaryMode', str(p.parameterBoundaryMode.name)),
        e('parameterBoundaryOpIds', arrOf(p.parameterBoundaryOpIds, idJson)),
        e('returnBoundaryOpId', p.returnBoundaryOpId === null ? nullv() : idJson(p.returnBoundaryOpId)),
        e('source', str(p.source.name))
      ]);
    }
    if (payload instanceof AwaitPayload) {
      const p = payload as AwaitPayload;
      return obj([
        e('completionBoundaryOpId', idJson(p.completionBoundaryOpId)),
        e('completionDescriptor', descText(p.completionDescriptor)),
        e('token', idJson(p.token))
      ]);
    }
    if (payload instanceof BranchPayload) {
      const p = payload as BranchPayload;
      if (p.selector === ControlSelector.CONDITIONAL) {
        return obj([
          e('alternateBlock', idJson(p.alternateBlock as BlockId)),
          e('alternateValue', idJson(p.alternateValue as ValueId)),
          e('condition', idJson(p.condition)),
          e('selectedBlock', idJson(p.selectedBlock)),
          e('selectedValue', idJson(p.selectedValue as ValueId)),
          e('selector', str(p.selector.name))
        ]);
      }
      return obj([
        e('alternateBlock', p.alternateBlock === null ? nullv() : idJson(p.alternateBlock)),
        e('condition', idJson(p.condition)),
        e('selectedBlock', idJson(p.selectedBlock)),
        e('selector', str(p.selector.name))
      ]);
    }
    if (payload instanceof LoopPayload) {
      const p = payload as LoopPayload;
      const entries: CanonicalEntry[] = [
        e('bodyBlock', idJson(p.bodyBlock)),
        e('condition', idJson(p.condition)),
        e('initBlock', p.initBlock === null ? nullv() : idJson(p.initBlock)),
        e('selector', str(p.selector.name)),
        e('updateBlock', p.updateBlock === null ? nullv() : idJson(p.updateBlock))
      ];
      if (p.perIteration.length > 0) {
        entries.splice(3, 0, e('perIteration', CanonicalJson.arr(p.perIteration.map((binding: BindingGeneration): CanonicalValue =>
          ContractSnapshotCanonicalizer.bindingGenerationJson(binding)))));
      }
      return obj(entries);
    }
    if (payload instanceof ForEachPayload) {
      const p = payload as ForEachPayload;
      return obj([
        e('binding', idJson(p.binding)),
        e('body', idJson(p.body)),
        e('generation', idValue(p.generation, 'generation')),
        e('iterable', idJson(p.iterable)),
        e('mode', str(p.mode.name))
      ]);
    }
    if (payload instanceof TryCatchPayload) {
      const p = payload as TryCatchPayload;
      return obj([
        e('catchBinding', idJson(p.catchBinding)),
        e('catchBlock', idJson(p.catchBlock)),
        e('tryBlock', idJson(p.tryBlock))
      ]);
    }
    if (payload instanceof ThrowPayload) {
      const p = payload as ThrowPayload;
      return obj([e('errorValue', idJson(p.errorValue))]);
    }
    if (payload instanceof ReturnPayload) {
      const p = payload as ReturnPayload;
      return obj([
        e('enclosingInvocationOpId', idJson(p.enclosingInvocationOpId)),
        e('function', idJson(p.function)),
        e('returnBoundaryOpId', idJson(p.returnBoundaryOpId)),
        e('value', p.value === null ? nullv() : idJson(p.value))
      ]);
    }
    if (payload instanceof BreakPayload) {
      const p = payload as BreakPayload;
      return obj([e('loopId', idJson(p.loopId))]);
    }
    if (payload instanceof ContinuePayload) {
      const p = payload as ContinuePayload;
      return obj([e('loopId', idJson(p.loopId))]);
    }
    if (payload instanceof UnreachablePayload) {
      return obj([e('completion', idJson(payload.completion))]);
    }
    if (payload instanceof DiscardPayload) {
      const p = payload as DiscardPayload;
      return obj([e('value', idJson(p.value))]);
    }
    if (payload instanceof ClassNewPayload) {
      const p = payload as ClassNewPayload;
      return obj([
        e('classFactoryRef', p.classFactoryRef === null ? nullv() : idJson(p.classFactoryRef)),
        e('classId', idJson(p.classId)),
        e('constructionProvider', str(p.constructionProvider.name)),
        e('fieldBoundaries', arrOf(p.fieldBoundaries, ContractSnapshotCanonicalizer.fieldBoundaryJson)),
        e('layout', ContractSnapshotCanonicalizer.layoutJson(p.layout)),
        e('providedFields', arrOf(p.providedFields, ContractSnapshotCanonicalizer.providedFieldJson))
      ]);
    }
    if (payload instanceof ClassFactoryPayload) {
      const p = payload as ClassFactoryPayload;
      return obj([
        e('callerOpRef', idJson(p.callerOpRef)),
        e('classId', idJson(p.classId))
      ]);
    }
    if (payload instanceof FieldReadPayload) {
      const p = payload as FieldReadPayload;
      return obj([
        e('classFactoryRef', p.classFactoryRef === null ? nullv() : idJson(p.classFactoryRef)),
        e('classId', idJson(p.classId)),
        e('classValue', idJson(p.classValue)),
        e('field', str(p.field))
      ]);
    }
    if (payload instanceof FieldWritePayload) {
      const p = payload as FieldWritePayload;
      return obj([
        e('classFactoryRef', p.classFactoryRef === null ? nullv() : idJson(p.classFactoryRef)),
        e('classId', idJson(p.classId)),
        e('classValue', idJson(p.classValue)),
        e('field', str(p.field)),
        e('value', idJson(p.value))
      ]);
    }
    if (payload instanceof FieldDeletePayload) {
      const p = payload as FieldDeletePayload;
      return obj([
        e('classFactoryRef', p.classFactoryRef === null ? nullv() : idJson(p.classFactoryRef)),
        e('classId', idJson(p.classId)),
        e('classValue', idJson(p.classValue)),
        e('field', str(p.field))
      ]);
    }
    if (payload instanceof JsonFromClassPayload) {
      const p = payload as JsonFromClassPayload;
      return obj([
        e('jsonString', idJson(p.jsonString)),
        e('layout', ContractSnapshotCanonicalizer.layoutJson(p.layout))
      ]);
    }
    if (payload instanceof JsonToClassPayload) {
      const p = payload as JsonToClassPayload;
      return obj([
        e('classValue', idJson(p.classValue)),
        e('layout', ContractSnapshotCanonicalizer.layoutJson(p.layout))
      ]);
    }
    if (payload instanceof ModuleInitPayload) {
      const p = payload as ModuleInitPayload;
      return obj([
        e('imports', arrOf(p.imports, idJson)),
        e('initBlock', idJson(p.initBlock)),
        e('module', idJson(p.module))
      ]);
    }
    if (payload instanceof ModuleImportPayload) {
      const p = payload as ModuleImportPayload;
      return obj([
        e('aliasCells', arrOf(p.aliasCells, idJson)),
        e('kind', str(p.kind.name)),
        e('rawSpecifier', str(p.rawSpecifier)),
        e('resolvedModule', idJson(p.resolvedModule))
      ]);
    }
    if (payload instanceof ExportReadPayload) {
      const p = payload as ExportReadPayload;
      return obj([
        e('descriptor', descText(p.descriptor)),
        e('module', idJson(p.module)),
        e('name', str(p.name)),
        e('value', idJson(p.value))
      ]);
    }
    if (payload instanceof ExportPublishPayload) {
      const p = payload as ExportPublishPayload;
      return obj([
        e('descriptor', descText(p.descriptor)),
        e('module', idJson(p.module)),
        e('name', str(p.name)),
        e('value', idJson(p.value))
      ]);
    }
    if (payload instanceof EntryInvokePayload) {
      const p = payload as EntryInvokePayload;
      return obj([
        e('mainFunction', idJson(p.mainFunction)),
        e('module', idJson(p.module))
      ]);
    }
    throw new Error('unexpected payload shape');
  }
}
