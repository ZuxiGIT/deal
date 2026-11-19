// Lowered module units — port of LoweredFunction, LoweredModuleUnit,
// ClassFactoryRegistry and ExecutableLoweredProject.

import {
  BindingId, BlockId, ClassFactoryId, FunctionId, ModuleId, OpId
} from './ids';
import {
  BindingGeneration, BindingCellKind, SemanticCapability, ConstructionProvider
} from './selectors';
import { DescFunc, RuntimeDescriptor } from './runtime-descriptor';
import { SemanticOp } from './semantic-op';
import { SemanticProfile } from './module-tail';
import {
  ClassBindingFacts, ExportPlan, ModuleInitPlan, StructuredBodyTable
} from './module-tail';
import { ClassLayout, FunctionExecutionBinding, LoweredBodyBinding } from './execution-binding';
import { ConstructKind } from './construct-kind';
import { SemanticOpKind } from './semantic-op-kind';

export class LoweredFunction {
  readonly functionId: FunctionId;
  readonly descriptor: DescFunc;
  readonly captures: BindingGeneration[];
  readonly body: BlockId;
  readonly sourceName: string | null;

  constructor(functionId: FunctionId, descriptor: DescFunc, captures: BindingGeneration[],
              body: BlockId, sourceName?: string | null) {
    if (functionId === null) {
      throw new Error('functionId must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    if (body === null) {
      throw new Error('body must not be null');
    }
    this.functionId = functionId;
    this.descriptor = descriptor;
    this.captures = captures.slice();
    this.body = body;
    this.sourceName = sourceName === undefined ? null : sourceName;
  }

  captureBindings(): BindingId[] {
    const out: BindingId[] = [];
    for (let i = 0; i < this.captures.length; i++) {
      out.push(this.captures[i].binding);
    }
    return out;
  }

  captureOf(binding: BindingId): BindingGeneration | null {
    for (let i = 0; i < this.captures.length; i++) {
      if (this.captures[i].binding === binding) {
        return this.captures[i];
      }
    }
    return null;
  }
}

export class ClassFactoryRegistry {
  readonly factories: Map<ClassFactoryId, OpId>;

  constructor(factories: Map<ClassFactoryId, OpId>) {
    if (factories === null) {
      throw new Error('factories must not be null');
    }
    const copied = new Map<ClassFactoryId, OpId>();
    factories.forEach((value: OpId, key: ClassFactoryId) => {
      if (key === null) {
        throw new Error('factories keys must not be null');
      }
      if (value === null) {
        throw new Error('factories values must not be null');
      }
      copied.set(key, value);
    });
    this.factories = copied;
  }

  factoryFor(constructionEntry: ClassFactoryId): OpId | null {
    if (constructionEntry === null) {
      throw new Error('constructionEntry must not be null');
    }
    let found: OpId | null = null;
    this.factories.forEach((opId: OpId, entryId: ClassFactoryId) => {
      if (found === null && entryId.id === constructionEntry.id) {
        found = opId;
      }
    });
    return found;
  }

  static ownerFactoryOp(registries: Map<ModuleId, ClassFactoryRegistry>,
                        classFactoryRef: ClassFactoryId | null): OpId | null {
    if (registries === null) {
      throw new Error('registries must not be null');
    }
    if (classFactoryRef === null) {
      throw new Error('a SHARED_FACTORY construction carrying a null classFactoryRef is a producer defect');
    }
    let owner: ModuleId | null = null;
    let factoryOpId: OpId | null = null;
    registries.forEach((registry: ClassFactoryRegistry, module: ModuleId) => {
      const candidate = registry.factoryFor(classFactoryRef);
      if (candidate === null) {
        return;
      }
      if (factoryOpId !== null) {
        throw new Error('constructionEntry ' + classFactoryRef
          + ' is registered by modules ' + owner + ' and ' + module
          + ': one construction entry has exactly one owner (producer defect)');
      }
      owner = module;
      factoryOpId = candidate;
    });
    const resolvedFactory: OpId | null = factoryOpId as OpId | null;
    const resolvedOwner: ModuleId | null = owner as ModuleId | null;
    if (resolvedFactory !== null && resolvedOwner !== null && resolvedFactory.module !== resolvedOwner) {
      throw new Error('constructionEntry ' + classFactoryRef
        + ' is registered under module ' + resolvedOwner + ' but binds op '
        + resolvedFactory + ": a module's registry binds a factory op of that"
        + ' module (producer defect)');
    }
    return factoryOpId;
  }
}

export class LoweredModuleUnit {
  static readonly FORMAT_VERSION: string = 'deal.semantic-ir/2';

  readonly formatVersion: string;
  readonly semanticProfile: SemanticProfile;
  readonly moduleId: ModuleId;
  readonly interfaceHash: string;
  readonly loweringContextHash: string;
  readonly requiredCapabilities: Set<SemanticCapability>;
  readonly constructCoverage: Map<ConstructKind, SemanticOpKind[]>;
  readonly classLayouts: Map<string, ClassLayout>;
  readonly functions: Map<FunctionId, LoweredFunction>;
  readonly moduleInit: ModuleInitPlan;
  readonly exportPlan: ExportPlan;
  readonly functionBindings: Map<number, FunctionExecutionBinding>;
  readonly ops: SemanticOp[];
  readonly bodyTable: StructuredBodyTable;
  readonly classFactories: ClassFactoryRegistry;
  readonly classBindingFacts: ClassBindingFacts;
  readonly exportedClasses: string[];
  readonly jsonableClasses: string[];

  constructor(formatVersion: string, semanticProfile: SemanticProfile, moduleId: ModuleId,
              interfaceHash: string, loweringContextHash: string,
              requiredCapabilities: Set<SemanticCapability>,
              constructCoverage: Map<ConstructKind, SemanticOpKind[]>,
              classLayouts: Map<string, ClassLayout>,
              functions: Map<FunctionId, LoweredFunction>,
              moduleInit: ModuleInitPlan, exportPlan: ExportPlan,
              functionBindings: Map<number, FunctionExecutionBinding>,
              ops: SemanticOp[], bodyTable: StructuredBodyTable,
              classFactories: ClassFactoryRegistry, classBindingFacts: ClassBindingFacts,
              exportedClasses: string[] = [], jsonableClasses: string[] = []) {
    if (formatVersion === null) {
      throw new Error('formatVersion must not be null');
    }
    if (formatVersion !== LoweredModuleUnit.FORMAT_VERSION) {
      throw new Error('formatVersion must be "' + LoweredModuleUnit.FORMAT_VERSION
        + '", got "' + formatVersion + '"');
    }
    if (semanticProfile === null) {
      throw new Error('semanticProfile must not be null');
    }
    if (moduleId === null) {
      throw new Error('moduleId must not be null');
    }
    if (interfaceHash === null) {
      throw new Error('interfaceHash must not be null');
    }
    if (loweringContextHash === null) {
      throw new Error('loweringContextHash must not be null');
    }
    if (requiredCapabilities === null) {
      throw new Error('requiredCapabilities must not be null');
    }
    if (constructCoverage === null) {
      throw new Error('constructCoverage must not be null');
    }
    if (classLayouts === null) {
      throw new Error('classLayouts must not be null');
    }
    if (functions === null) {
      throw new Error('functions must not be null');
    }
    if (moduleInit === null) {
      throw new Error('moduleInit must not be null');
    }
    if (exportPlan === null) {
      throw new Error('exportPlan must not be null');
    }
    if (functionBindings === null) {
      throw new Error('functionBindings must not be null');
    }
    if (ops === null) {
      throw new Error('ops must not be null');
    }
    if (bodyTable === null) {
      throw new Error('bodyTable must not be null');
    }
    if (classFactories === null) {
      throw new Error('classFactories must not be null');
    }
    if (classBindingFacts === null) {
      throw new Error('classBindingFacts must not be null');
    }
    this.formatVersion = formatVersion;
    this.semanticProfile = semanticProfile;
    this.moduleId = moduleId;
    this.interfaceHash = interfaceHash;
    this.loweringContextHash = loweringContextHash;
    this.requiredCapabilities = new Set<SemanticCapability>(requiredCapabilities);
    this.constructCoverage = new Map<ConstructKind, SemanticOpKind[]>(constructCoverage);
    this.classLayouts = new Map<string, ClassLayout>(classLayouts);
    this.functions = new Map<FunctionId, LoweredFunction>(functions);
    this.moduleInit = moduleInit;
    this.exportPlan = exportPlan;
    this.functionBindings = new Map<number, FunctionExecutionBinding>(functionBindings);
    this.ops = ops.slice();
    this.bodyTable = bodyTable;
    this.classFactories = classFactories;
    this.classBindingFacts = classBindingFacts;
    this.exportedClasses = exportedClasses.slice();
    this.jsonableClasses = jsonableClasses.slice();
  }
}
