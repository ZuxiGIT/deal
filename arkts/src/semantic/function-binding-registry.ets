// FunctionBindingRegistry — port of the closed per-allocation binding registry.
// Keyed by the numeric allocation id (record equality in the JVM is id
// equality).

import { BlockId, FunctionId, ModuleId, OpId, BindingId } from './ir/ids';
import {
  CaptureMode, ExternalAsyncLink
} from './ir/selectors';
import { DescFunc, RuntimeDescriptor } from './ir/runtime-descriptor';
import {
  FunctionExecutionBinding, LoweredBodyBinding, AdapterBinding,
  DynamicFunctionValueBinding, HostFunctionBinding, AdaptSourceRef,
  ExternalFunctionBinding, ExternalExecutionOwner
} from './ir/execution-binding';
import { FunctionAllocationIdentity } from './ir/id-allocator';
import { KindPayload } from './ir/kind-payload';
import { ModuleId as ModuleIdType } from './ir/ids';

export class FunctionBindingRegistry {
  private readonly registrations: Map<number, FunctionExecutionBinding> =
    new Map<number, FunctionExecutionBinding>();

  registerClosure(identity: FunctionAllocationIdentity, functionId: FunctionId,
                  bodyBlock: BlockId): void {
    if (functionId === null) {
      throw new Error('functionId must not be null');
    }
    if (bodyBlock === null) {
      throw new Error('bodyBlock must not be null');
    }
    this.register(identity, new LoweredBodyBinding(functionId, bodyBlock));
  }

  registerGroupMember(identity: FunctionAllocationIdentity, functionId: FunctionId,
                      bodyBlock: BlockId): void {
    if (functionId === null) {
      throw new Error('functionId must not be null');
    }
    if (bodyBlock === null) {
      throw new Error('bodyBlock must not be null');
    }
    this.register(identity, new LoweredBodyBinding(functionId, bodyBlock));
  }

  registerAdapter(identity: FunctionAllocationIdentity, adaptOpId: OpId,
                  captureMode: CaptureMode, sourceRef: AdaptSourceRef,
                  sourceSignature: DescFunc, targetSignature: DescFunc): void {
    if (adaptOpId === null) {
      throw new Error('adaptOpId must not be null');
    }
    if (captureMode === null) {
      throw new Error('captureMode must not be null');
    }
    if (sourceRef === null) {
      throw new Error('sourceRef must not be null');
    }
    if (sourceSignature === null) {
      throw new Error('sourceSignature must not be null');
    }
    if (targetSignature === null) {
      throw new Error('targetSignature must not be null');
    }
    this.register(identity, new AdapterBinding(adaptOpId, captureMode, sourceRef,
      sourceSignature, targetSignature));
  }

  registerDynamicFunctionValue(identity: FunctionAllocationIdentity,
                               materializingOpId: OpId, descriptor: DescFunc): void {
    if (materializingOpId === null) {
      throw new Error('materializingOpId must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    this.register(identity, new DynamicFunctionValueBinding(materializingOpId, descriptor));
  }

  registerHostOrExternalImport(identity: FunctionAllocationIdentity,
                               producerPayload: KindPayload, hostModuleId: ModuleId,
                               exportName: string, descriptor: DescFunc,
                               importCell: BindingId | null): void {
    if (identity === null) {
      throw new Error('identity must not be null');
    }
    if (hostModuleId === null) {
      throw new Error('hostModuleId must not be null');
    }
    if (exportName === null) {
      throw new Error('exportName must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    this.register(identity,
      new HostFunctionBinding(hostModuleId, exportName, descriptor, importCell));
  }

  registerExternalImport(identity: FunctionAllocationIdentity, moduleId: ModuleId,
                         exportName: string, descriptor: DescFunc): void {
    if (identity === null) {
      throw new Error('identity must not be null');
    }
    if (moduleId === null) {
      throw new Error('moduleId must not be null');
    }
    if (exportName === null) {
      throw new Error('exportName must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    this.register(identity,
      new ExternalFunctionBinding(moduleId, exportName, descriptor,
        ExternalExecutionOwner.SHARED_BODY));
  }

  bindingOf(identity: FunctionAllocationIdentity): FunctionExecutionBinding | null {
    const binding = this.registrations.get(identity.id);
    return binding === undefined ? null : binding;
  }

  private register(identity: FunctionAllocationIdentity,
                   binding: FunctionExecutionBinding): void {
    if (identity === null) {
      throw new Error('identity must not be null');
    }
    if (binding === null) {
      throw new Error('binding must not be null');
    }
    const previous = this.registrations.get(identity.id);
    if (previous !== undefined) {
      throw new Error('duplicate function-binding registration for '
        + identity + ' (producer defect; the closed registry holds exactly one '
        + 'FunctionExecutionBinding per producing allocation)');
    }
    this.registrations.set(identity.id, binding);
  }

  bindings(): Map<number, FunctionExecutionBinding> {
    return new Map<number, FunctionExecutionBinding>(this.registrations);
  }

  size(): number {
    return this.registrations.size;
  }

  containsKey(identity: FunctionAllocationIdentity): boolean {
    return this.registrations.has(identity.id);
  }

  registrationOf(identity: FunctionAllocationIdentity): FunctionExecutionBinding | null {
    if (identity === null) {
      throw new Error('identity must not be null');
    }
    const v = this.registrations.get(identity.id);
    return v === undefined ? null : v;
  }
}
