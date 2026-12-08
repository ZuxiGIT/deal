// Function execution bindings, class layouts, adapt source refs and external
// execution owners — the binding/layout satellites of the semantic IR.

import { BindingId, BlockId, ClassId, FunctionId, ModuleId, OpId, ValueId } from './ids';
import { ConstructionProvider, CaptureMode } from './selectors';
import { RuntimeDescriptor, DescFunc, DescString } from './runtime-descriptor';

export class ExternalExecutionOwner {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly SHARED_BODY: ExternalExecutionOwner = new ExternalExecutionOwner('SHARED_BODY');
  static readonly RETAINED_ABI: ExternalExecutionOwner = new ExternalExecutionOwner('RETAINED_ABI');

  toString(): string {
    return this.name;
  }
}

export abstract class AdaptSourceRef {
}

export class AdaptValueRef extends AdaptSourceRef {
  readonly value: ValueId;

  constructor(value: ValueId) {
    super();
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.value = value;
  }
}

export class ClassFieldLayout {
  readonly name: string;
  readonly descriptor: RuntimeDescriptor;
  readonly required: boolean;
  readonly constructionProvider: ConstructionProvider;
  readonly readonly: boolean;

  constructor(name: string, descriptor: RuntimeDescriptor, required: boolean,
              constructionProvider: ConstructionProvider, readonly: boolean = false) {
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    if (constructionProvider === null) {
      throw new Error('constructionProvider must not be null');
    }
    this.name = name;
    this.descriptor = descriptor;
    this.required = required;
    this.constructionProvider = constructionProvider;
    this.readonly = readonly;
  }

  readResultDescriptor(): RuntimeDescriptor {
    return this.required ? this.descriptor : RuntimeDescriptor.optionalRead(this.descriptor);
  }
}

export class ClassLayout {
  static readonly BUILTIN_ERROR: ClassLayout = new ClassLayout(
    ClassId.ERROR, [
      new ClassFieldLayout('name', DescString.INSTANCE, true, ConstructionProvider.BUILTIN_ERROR),
      new ClassFieldLayout('message', DescString.INSTANCE, true, ConstructionProvider.BUILTIN_ERROR)]);

  readonly classId: ClassId;
  readonly fields: ClassFieldLayout[];

  constructor(classId: ClassId, fields: ClassFieldLayout[]) {
    if (classId === null) {
      throw new Error('classId must not be null');
    }
    this.classId = classId;
    this.fields = fields.slice();
  }

  fieldOf(name: string): ClassFieldLayout | null {
    for (let i = 0; i < this.fields.length; i++) {
      if (this.fields[i].name === name) {
        return this.fields[i];
      }
    }
    return null;
  }
}

export abstract class FunctionExecutionBinding {
}

export class LoweredBodyBinding extends FunctionExecutionBinding {
  readonly functionId: FunctionId;
  readonly blockId: BlockId;

  constructor(functionId: FunctionId, blockId: BlockId) {
    super();
    if (functionId === null) {
      throw new Error('functionId must not be null');
    }
    if (blockId === null) {
      throw new Error('blockId must not be null');
    }
    this.functionId = functionId;
    this.blockId = blockId;
  }
}

export class AdapterBinding extends FunctionExecutionBinding {
  readonly adaptOpId: OpId;
  readonly captureMode: CaptureMode;
  readonly sourceRef: AdaptSourceRef;
  readonly sourceSignature: DescFunc;
  readonly targetSignature: DescFunc;

  constructor(adaptOpId: OpId, captureMode: CaptureMode, sourceRef: AdaptSourceRef,
              sourceSignature: DescFunc, targetSignature: DescFunc) {
    super();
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
    this.adaptOpId = adaptOpId;
    this.captureMode = captureMode;
    this.sourceRef = sourceRef;
    this.sourceSignature = sourceSignature;
    this.targetSignature = targetSignature;
  }
}

export class HostFunctionBinding extends FunctionExecutionBinding {
  readonly hostModuleId: ModuleId;
  readonly exportName: string;
  readonly descriptor: DescFunc;
  readonly importCell: BindingId | null;

  constructor(hostModuleId: ModuleId, exportName: string, descriptor: DescFunc,
              importCell?: BindingId | null) {
    super();
    if (hostModuleId === null) {
      throw new Error('hostModuleId must not be null');
    }
    if (exportName === null) {
      throw new Error('exportName must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    this.hostModuleId = hostModuleId;
    this.exportName = exportName;
    this.descriptor = descriptor;
    this.importCell = importCell === undefined ? null : importCell;
  }
}

export class HostFunctionValueBinding extends FunctionExecutionBinding {
  readonly hostModuleId: ModuleId;
  readonly materializingBoundaryOpId: OpId;
  readonly descriptor: DescFunc;

  constructor(hostModuleId: ModuleId, materializingBoundaryOpId: OpId, descriptor: DescFunc) {
    super();
    if (hostModuleId === null) {
      throw new Error('hostModuleId must not be null');
    }
    if (materializingBoundaryOpId === null) {
      throw new Error('materializingBoundaryOpId must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    this.hostModuleId = hostModuleId;
    this.materializingBoundaryOpId = materializingBoundaryOpId;
    this.descriptor = descriptor;
  }
}

export class ExternalFunctionBinding extends FunctionExecutionBinding {
  readonly moduleId: ModuleId;
  readonly exportName: string;
  readonly descriptor: DescFunc;
  readonly executionOwner: ExternalExecutionOwner;

  constructor(moduleId: ModuleId, exportName: string, descriptor: DescFunc,
              executionOwner: ExternalExecutionOwner) {
    super();
    if (moduleId === null) {
      throw new Error('moduleId must not be null');
    }
    if (exportName === null) {
      throw new Error('exportName must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    if (executionOwner === null) {
      throw new Error('executionOwner must not be null');
    }
    this.moduleId = moduleId;
    this.exportName = exportName;
    this.descriptor = descriptor;
    this.executionOwner = executionOwner;
  }
}

export class DynamicFunctionValueBinding extends FunctionExecutionBinding {
  readonly materializingOpId: OpId;
  readonly descriptor: DescFunc;

  constructor(materializingOpId: OpId, descriptor: DescFunc) {
    super();
    if (materializingOpId === null) {
      throw new Error('materializingOpId must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    this.materializingOpId = materializingOpId;
    this.descriptor = descriptor;
  }
}
