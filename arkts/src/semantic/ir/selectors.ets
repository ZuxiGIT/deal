// Closed selectors and payload satellites — port of the closed selector
// families, boundary realization, binding cells/generations, call modes and
// the stdlib function identity set.

import { BindingId, ModuleId } from './ids';
import { AsyncTokenId } from './async-token-id';

// The closed selector family of BINARY/UNARY/STDLIB_CALL.
export interface ClosedSelector {
}

export class UnarySelector implements ClosedSelector {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly BOOL_NOT: UnarySelector = new UnarySelector('BOOL_NOT');
  static readonly NUMBER_NEG: UnarySelector = new UnarySelector('NUMBER_NEG');
  static readonly NUMBER_TO_STRING: UnarySelector = new UnarySelector('NUMBER_TO_STRING');
  static readonly TYPEOF: UnarySelector = new UnarySelector('TYPEOF');
  static readonly INSTANCEOF: UnarySelector = new UnarySelector('INSTANCEOF');
  static readonly IS_NULLISH: UnarySelector = new UnarySelector('IS_NULLISH');
  static readonly NON_NULLISH: UnarySelector = new UnarySelector('NON_NULLISH');

  toString(): string {
    return this.name;
  }
}

export class BinarySelector implements ClosedSelector {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly NUMBER_ADD: BinarySelector = new BinarySelector('NUMBER_ADD');
  static readonly NUMBER_SUB: BinarySelector = new BinarySelector('NUMBER_SUB');
  static readonly NUMBER_MUL: BinarySelector = new BinarySelector('NUMBER_MUL');
  static readonly NUMBER_DIV_IEEE: BinarySelector = new BinarySelector('NUMBER_DIV_IEEE');
  static readonly NUMBER_REM: BinarySelector = new BinarySelector('NUMBER_REM');
  static readonly NUMBER_EQ: BinarySelector = new BinarySelector('NUMBER_EQ');
  static readonly NUMBER_NE: BinarySelector = new BinarySelector('NUMBER_NE');
  static readonly NUMBER_LT: BinarySelector = new BinarySelector('NUMBER_LT');
  static readonly NUMBER_LE: BinarySelector = new BinarySelector('NUMBER_LE');
  static readonly NUMBER_GT: BinarySelector = new BinarySelector('NUMBER_GT');
  static readonly NUMBER_GE: BinarySelector = new BinarySelector('NUMBER_GE');
  static readonly STRING_EQ: BinarySelector = new BinarySelector('STRING_EQ');
  static readonly STRING_NE: BinarySelector = new BinarySelector('STRING_NE');
  static readonly STRING_LT: BinarySelector = new BinarySelector('STRING_LT');
  static readonly STRING_LE: BinarySelector = new BinarySelector('STRING_LE');
  static readonly STRING_GT: BinarySelector = new BinarySelector('STRING_GT');
  static readonly STRING_GE: BinarySelector = new BinarySelector('STRING_GE');
  static readonly BOOLEAN_EQ: BinarySelector = new BinarySelector('BOOLEAN_EQ');
  static readonly BOOLEAN_NE: BinarySelector = new BinarySelector('BOOLEAN_NE');
  static readonly NULL_EQ: BinarySelector = new BinarySelector('NULL_EQ');
  static readonly NULL_NE: BinarySelector = new BinarySelector('NULL_NE');
  static readonly UNKNOWN_EQ: BinarySelector = new BinarySelector('UNKNOWN_EQ');
  static readonly UNKNOWN_NE: BinarySelector = new BinarySelector('UNKNOWN_NE');
  static readonly UNDEFINED_EQ: BinarySelector = new BinarySelector('UNDEFINED_EQ');
  static readonly UNDEFINED_NE: BinarySelector = new BinarySelector('UNDEFINED_NE');
  static readonly NULLABLE_UNDEFINED_EQ: BinarySelector = new BinarySelector('NULLABLE_UNDEFINED_EQ');
  static readonly NULLABLE_UNDEFINED_NE: BinarySelector = new BinarySelector('NULLABLE_UNDEFINED_NE');
  static readonly NULLABLE_EQ: BinarySelector = new BinarySelector('NULLABLE_EQ');
  static readonly NULLABLE_NE: BinarySelector = new BinarySelector('NULLABLE_NE');
  static readonly NULLABLE_NULL_EQ: BinarySelector = new BinarySelector('NULLABLE_NULL_EQ');
  static readonly NULLABLE_NULL_NE: BinarySelector = new BinarySelector('NULLABLE_NULL_NE');
  static readonly REFERENCE_EQ: BinarySelector = new BinarySelector('REFERENCE_EQ');
  static readonly REFERENCE_NE: BinarySelector = new BinarySelector('REFERENCE_NE');

  toString(): string {
    return this.name;
  }
}

export class ControlSelector {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly IF: ControlSelector = new ControlSelector('IF');
  static readonly CONDITIONAL: ControlSelector = new ControlSelector('CONDITIONAL');
  static readonly LOGICAL_AND: ControlSelector = new ControlSelector('LOGICAL_AND');
  static readonly LOGICAL_OR: ControlSelector = new ControlSelector('LOGICAL_OR');
  static readonly FOR: ControlSelector = new ControlSelector('FOR');
  static readonly WHILE: ControlSelector = new ControlSelector('WHILE');
  static readonly TRY_CATCH: ControlSelector = new ControlSelector('TRY_CATCH');

  toString(): string {
    return this.name;
  }
}

export abstract class BoundaryRealization {
}

export class RuntimeValidation extends BoundaryRealization {
  readonly checkId: string;

  constructor(checkId: string) {
    super();
    if (checkId === null) {
      throw new Error('checkId must not be null');
    }
    this.checkId = checkId;
  }
}

export class RepresentationProof extends BoundaryRealization {
  readonly proofKind: string;

  constructor(proofKind: string) {
    super();
    if (proofKind === null) {
      throw new Error('proofKind must not be null');
    }
    this.proofKind = proofKind;
  }
}

export class BindingCellKind {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly DIRECT: BindingCellKind = new BindingCellKind('DIRECT');
  static readonly SHARED_CELL: BindingCellKind = new BindingCellKind('SHARED_CELL');

  toString(): string {
    return this.name;
  }
}

export class BindingGeneration {
  readonly binding: BindingId;
  readonly generation: number;

  constructor(binding: BindingId, generation: number) {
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

export class BindingImmutabilityProof {
  readonly binding: BindingId;
  readonly generation: number;

  constructor(binding: BindingId, generation: number) {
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

export class CaptureMode {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly VALUE: CaptureMode = new CaptureMode('VALUE');

  toString(): string {
    return this.name;
  }
}

export class AssignTargetKind {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly VARIABLE: AssignTargetKind = new AssignTargetKind('VARIABLE');
  static readonly TABLE_SLOT: AssignTargetKind = new AssignTargetKind('TABLE_SLOT');
  static readonly ARRAY_SLOT: AssignTargetKind = new AssignTargetKind('ARRAY_SLOT');
  static readonly CLASS_FIELD: AssignTargetKind = new AssignTargetKind('CLASS_FIELD');

  toString(): string {
    return this.name;
  }
}

export class DeleteTargetKind {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly TABLE_SLOT: DeleteTargetKind = new DeleteTargetKind('TABLE_SLOT');
  static readonly ARRAY_SLOT: DeleteTargetKind = new DeleteTargetKind('ARRAY_SLOT');
  static readonly CLASS_FIELD: DeleteTargetKind = new DeleteTargetKind('CLASS_FIELD');

  toString(): string {
    return this.name;
  }
}

export class CallMode {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly DIRECT: CallMode = new CallMode('DIRECT');
  static readonly INDIRECT: CallMode = new CallMode('INDIRECT');
  static readonly HOST: CallMode = new CallMode('HOST');
  static readonly EXTERNAL: CallMode = new CallMode('EXTERNAL');

  toString(): string {
    return this.name;
  }
}

export class AsyncStartSource {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly DEAL_BODY: AsyncStartSource = new AsyncStartSource('DEAL_BODY');
  static readonly HOST: AsyncStartSource = new AsyncStartSource('HOST');
  static readonly EXTERNAL: AsyncStartSource = new AsyncStartSource('EXTERNAL');

  toString(): string {
    return this.name;
  }
}

export class ExternalAsyncLink {
  readonly calleeModuleId: ModuleId;
  readonly exportName: string;
  readonly calleeTokenId: AsyncTokenId;

  constructor(calleeModuleId: ModuleId, exportName: string, calleeTokenId: AsyncTokenId) {
    if (calleeModuleId === null) {
      throw new Error('calleeModuleId must not be null');
    }
    if (exportName === null) {
      throw new Error('exportName must not be null');
    }
    if (calleeTokenId === null) {
      throw new Error('calleeTokenId must not be null');
    }
    this.calleeModuleId = calleeModuleId;
    this.exportName = exportName;
    this.calleeTokenId = calleeTokenId;
  }
}

export class ConstructionProvider {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly LOCAL: ConstructionProvider = new ConstructionProvider('LOCAL');
  static readonly SHARED_FACTORY: ConstructionProvider = new ConstructionProvider('SHARED_FACTORY');
  static readonly RETAINED_ABI: ConstructionProvider = new ConstructionProvider('RETAINED_ABI');
  static readonly HOST_DECLARATION: ConstructionProvider = new ConstructionProvider('HOST_DECLARATION');
  static readonly BUILTIN_ERROR: ConstructionProvider = new ConstructionProvider('BUILTIN_ERROR');

  toString(): string {
    return this.name;
  }
}

export class SemanticCapability {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly FOUNDATION_VALUES: SemanticCapability = new SemanticCapability('FOUNDATION_VALUES');
  static readonly CONTAINERS_AND_STRINGS: SemanticCapability = new SemanticCapability('CONTAINERS_AND_STRINGS');
  static readonly DESCRIPTORS: SemanticCapability = new SemanticCapability('DESCRIPTORS');
  static readonly BOUNDARIES: SemanticCapability = new SemanticCapability('BOUNDARIES');
  static readonly EVALUATION_ORDER: SemanticCapability = new SemanticCapability('EVALUATION_ORDER');
  static readonly BINDINGS: SemanticCapability = new SemanticCapability('BINDINGS');
  static readonly CALLS: SemanticCapability = new SemanticCapability('CALLS');
  static readonly STDLIB_SEMANTICS: SemanticCapability = new SemanticCapability('STDLIB_SEMANTICS');
  static readonly CLASSES: SemanticCapability = new SemanticCapability('CLASSES');
  static readonly MODULES: SemanticCapability = new SemanticCapability('MODULES');

  toString(): string {
    return this.name;
  }
}

export class StdlibFunctionId implements ClosedSelector {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly CONSOLE_LOG: StdlibFunctionId = new StdlibFunctionId('CONSOLE_LOG');
  static readonly CONSOLE_ERROR: StdlibFunctionId = new StdlibFunctionId('CONSOLE_ERROR');
  static readonly STRING_LENGTH: StdlibFunctionId = new StdlibFunctionId('STRING_LENGTH');
  static readonly STRING_SUBSTRING: StdlibFunctionId = new StdlibFunctionId('STRING_SUBSTRING');
  static readonly STRING_SLICE: StdlibFunctionId = new StdlibFunctionId('STRING_SLICE');
  static readonly STRING_INDEX_OF: StdlibFunctionId = new StdlibFunctionId('STRING_INDEX_OF');
  static readonly STRING_LAST_INDEX_OF: StdlibFunctionId = new StdlibFunctionId('STRING_LAST_INDEX_OF');
  static readonly STRING_TO_LOWER_CASE: StdlibFunctionId = new StdlibFunctionId('STRING_TO_LOWER_CASE');
  static readonly STRING_TO_UPPER_CASE: StdlibFunctionId = new StdlibFunctionId('STRING_TO_UPPER_CASE');
  static readonly STRING_CONTAINS: StdlibFunctionId = new StdlibFunctionId('STRING_CONTAINS');
  static readonly STRING_STARTS_WITH: StdlibFunctionId = new StdlibFunctionId('STRING_STARTS_WITH');
  static readonly STRING_ENDS_WITH: StdlibFunctionId = new StdlibFunctionId('STRING_ENDS_WITH');
  static readonly STRING_INCLUDES_POSITION: StdlibFunctionId = new StdlibFunctionId('STRING_INCLUDES_POSITION');
  static readonly STRING_STARTS_WITH_POSITION: StdlibFunctionId = new StdlibFunctionId('STRING_STARTS_WITH_POSITION');
  static readonly STRING_ENDS_WITH_POSITION: StdlibFunctionId = new StdlibFunctionId('STRING_ENDS_WITH_POSITION');
  static readonly STRING_REPLACE: StdlibFunctionId = new StdlibFunctionId('STRING_REPLACE');
  static readonly STRING_SPLIT: StdlibFunctionId = new StdlibFunctionId('STRING_SPLIT');
  static readonly STRING_TRIM: StdlibFunctionId = new StdlibFunctionId('STRING_TRIM');
  static readonly STRING_TO_NUMBER: StdlibFunctionId = new StdlibFunctionId('STRING_TO_NUMBER');
  static readonly TABLE_KEYS: StdlibFunctionId = new StdlibFunctionId('TABLE_KEYS');
  static readonly JSON_PARSE: StdlibFunctionId = new StdlibFunctionId('JSON_PARSE');
  static readonly JSON_STRINGIFY: StdlibFunctionId = new StdlibFunctionId('JSON_STRINGIFY');
  static readonly MATH_FLOOR: StdlibFunctionId = new StdlibFunctionId('MATH_FLOOR');
  static readonly MATH_CEIL: StdlibFunctionId = new StdlibFunctionId('MATH_CEIL');
  static readonly MATH_SQRT: StdlibFunctionId = new StdlibFunctionId('MATH_SQRT');
  static readonly MATH_ABS_NUMBER: StdlibFunctionId = new StdlibFunctionId('MATH_ABS_NUMBER');
  static readonly MATH_MIN: StdlibFunctionId = new StdlibFunctionId('MATH_MIN');
  static readonly MATH_MAX: StdlibFunctionId = new StdlibFunctionId('MATH_MAX');
  static readonly MATH_ROUND: StdlibFunctionId = new StdlibFunctionId('MATH_ROUND');
  static readonly MATH_POW: StdlibFunctionId = new StdlibFunctionId('MATH_POW');
  static readonly ARRAY_IS_ARRAY: StdlibFunctionId = new StdlibFunctionId('ARRAY_IS_ARRAY');
  static readonly NUMBER_IS_FINITE: StdlibFunctionId = new StdlibFunctionId('NUMBER_IS_FINITE');
  static readonly NUMBER_IS_NAN: StdlibFunctionId = new StdlibFunctionId('NUMBER_IS_NAN');
  static readonly NUMBER_TO_FIXED: StdlibFunctionId = new StdlibFunctionId('NUMBER_TO_FIXED');
  static readonly TIME_NOW_MILLIS: StdlibFunctionId = new StdlibFunctionId('TIME_NOW_MILLIS');
  static readonly LEGACY_TIME_NOW_MILLIS: StdlibFunctionId = new StdlibFunctionId('LEGACY_TIME_NOW_MILLIS');

  static readonly RESERVED_NAMES: string[] = [];

  static isReservedName(name: string): boolean {
    return StdlibFunctionId.RESERVED_NAMES.includes(name);
  }

  toString(): string {
    return this.name;
  }
}
