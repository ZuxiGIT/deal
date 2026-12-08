// Module-unit tail — port of the plans, tables and interfaces the lowerer
// assembles into a LoweredModuleUnit.

import { BindingId, BlockId, ModuleId, OpId } from './ids';
import { RuntimeDescriptor } from './runtime-descriptor';
import { CanonicalJson, CanonicalValue } from './canonical-json';
import { semanticIdJson } from './semantic-id-json';

export class SemanticProfile {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly DEAL_V1_5_BINARY64: SemanticProfile = new SemanticProfile('DEAL_V1_5_BINARY64');
  static readonly DEAL_V1_6_BINARY64: SemanticProfile = new SemanticProfile('DEAL_V1_6_BINARY64');

  toString(): string {
    return this.name;
  }
}

export class ExternalModuleKind {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly IMPLEMENTATION: ExternalModuleKind = new ExternalModuleKind('IMPLEMENTATION');
  static readonly DECLARATION: ExternalModuleKind = new ExternalModuleKind('DECLARATION');
  static readonly STDLIB: ExternalModuleKind = new ExternalModuleKind('STDLIB');
  static readonly HOST: ExternalModuleKind = new ExternalModuleKind('HOST');

  toString(): string {
    return this.name;
  }
}

export class InitializationMode {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly ONCE_AFTER_DEPENDENCIES: InitializationMode = new InitializationMode('ONCE_AFTER_DEPENDENCIES');

  toString(): string {
    return this.name;
  }
}

export class ModuleInitPlan {
  readonly imports: ModuleId[];
  readonly initBlock: BlockId;

  constructor(imports: ModuleId[], initBlock: BlockId) {
    if (initBlock === null) {
      throw new Error('initBlock must not be null');
    }
    this.imports = imports.slice();
    this.initBlock = initBlock;
  }
}

export class ExportPlanEntry {
  readonly name: string;
  readonly descriptor: RuntimeDescriptor;
  readonly publishOpId: OpId;

  constructor(name: string, descriptor: RuntimeDescriptor, publishOpId: OpId) {
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    if (publishOpId === null) {
      throw new Error('publishOpId must not be null');
    }
    this.name = name;
    this.descriptor = descriptor;
    this.publishOpId = publishOpId;
  }
}

export class ExportPlan {
  readonly entries: ExportPlanEntry[];

  constructor(entries: ExportPlanEntry[]) {
    this.entries = entries.slice();
  }

  static empty(): ExportPlan {
    return new ExportPlan([]);
  }
}

export class StructuredBodyTable {
  readonly blockOps: Map<BlockId, OpId[]>;
  readonly opBlocks: Map<OpId, BlockId>;

  constructor(blockOps: Map<BlockId, OpId[]>, opBlocks: Map<OpId, BlockId>) {
    if (blockOps === null) {
      throw new Error('blockOps must not be null');
    }
    if (opBlocks === null) {
      throw new Error('opBlocks must not be null');
    }
    const orderedOps = new Map<BlockId, OpId[]>();
    blockOps.forEach((ops: OpId[], block: BlockId) => {
      if (block === null) {
        throw new Error('blockOps keys must not be null');
      }
      orderedOps.set(block, ops.slice());
    });
    const inverse = new Map<OpId, BlockId>();
    opBlocks.forEach((block: BlockId, op: OpId) => {
      if (op === null) {
        throw new Error('opBlocks keys must not be null');
      }
      if (block === null) {
        throw new Error('opBlocks values must not be null');
      }
      inverse.set(op, block);
    });
    this.blockOps = orderedOps;
    this.opBlocks = inverse;
  }
}

export class ClassBindingFacts {
  readonly parameters: Set<BindingId>;
  readonly importAliases: Set<BindingId>;

  constructor(parameters: Set<BindingId>, importAliases: Set<BindingId>) {
    if (parameters === null) {
      throw new Error('parameters must not be null');
    }
    if (importAliases === null) {
      throw new Error('importAliases must not be null');
    }
    this.parameters = new Set<BindingId>(parameters);
    this.importAliases = new Set<BindingId>(importAliases);
  }

  static empty(): ClassBindingFacts {
    return new ClassBindingFacts(new Set<BindingId>(), new Set<BindingId>());
  }
}

export class ResolvedImport {
  readonly alias: string;
  readonly modulePath: string;
  readonly resolvedModuleId: ModuleId;
  readonly kind: ExternalModuleKind;

  constructor(alias: string, modulePath: string, resolvedModuleId: ModuleId, kind: ExternalModuleKind) {
    if (alias === null) {
      throw new Error('alias must not be null');
    }
    if (modulePath === null) {
      throw new Error('modulePath must not be null');
    }
    if (resolvedModuleId === null) {
      throw new Error('resolvedModuleId must not be null');
    }
    if (kind === null) {
      throw new Error('kind must not be null');
    }
    this.alias = alias;
    this.modulePath = modulePath;
    this.resolvedModuleId = resolvedModuleId;
    this.kind = kind;
  }

  toCanonicalJson(): CanonicalValue {
    return CanonicalJson.obj([
      CanonicalJson.e('alias', CanonicalJson.str(this.alias)),
      CanonicalJson.e('modulePath', CanonicalJson.str(this.modulePath)),
      CanonicalJson.e('resolvedModuleId', semanticIdJson(this.resolvedModuleId)),
      CanonicalJson.e('kind', CanonicalJson.str(this.kind.name))
    ]);
  }
}

export class ExportInterface {
  readonly name: string;
  readonly declaredType: string;

  constructor(name: string, declaredType: string) {
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (declaredType === null) {
      throw new Error('declaredType must not be null');
    }
    this.name = name;
    this.declaredType = declaredType;
  }

  toCanonicalJson(): CanonicalValue {
    return CanonicalJson.obj([
      CanonicalJson.e('name', CanonicalJson.str(this.name)),
      CanonicalJson.e('declaredType', CanonicalJson.str(this.declaredType))
    ]);
  }
}

export class FieldInterface {
  readonly name: string;
  readonly declaredType: string;
  readonly optional: boolean;
  readonly nullable: boolean;
  readonly readonly: boolean;

  constructor(name: string, declaredType: string, optional: boolean, nullable: boolean,
              readonly: boolean = false) {
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (declaredType === null) {
      throw new Error('declaredType must not be null');
    }
    this.name = name;
    this.declaredType = declaredType;
    this.optional = optional;
    this.nullable = nullable;
    this.readonly = readonly;
  }

  toCanonicalJson(): CanonicalValue {
    return CanonicalJson.obj([
      CanonicalJson.e('name', CanonicalJson.str(this.name)),
      CanonicalJson.e('declaredType', CanonicalJson.str(this.declaredType)),
      CanonicalJson.e('optional', CanonicalJson.bool(this.optional)),
      CanonicalJson.e('nullable', CanonicalJson.bool(this.nullable)),
      CanonicalJson.e('readonly', CanonicalJson.bool(this.readonly))
    ]);
  }
}
