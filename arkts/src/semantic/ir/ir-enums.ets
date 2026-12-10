// Closed IR enums — port of deal.semantic.ir closed sets. Each enum becomes a
// class with a private constructor and static readonly instances, matching the
// port convention for dispatchable closed families.

// The closed index-mode set of INDEX_NORMALIZE (schema S3).
export class IndexMode {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly ARRAY_READ: IndexMode = new IndexMode('ARRAY_READ');
  static readonly ARRAY_WRITE: IndexMode = new IndexMode('ARRAY_WRITE');
  static readonly TABLE_READ: IndexMode = new IndexMode('TABLE_READ');
  static readonly TABLE_WRITE: IndexMode = new IndexMode('TABLE_WRITE');

  toString(): string {
    return this.name;
  }
}

// The closed iteration-mode set of FOR_EACH (schema S3).
export class IterationMode {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly ARRAY_VALUES: IterationMode = new IterationMode('ARRAY_VALUES');
  static readonly STRING_SCALARS: IterationMode = new IterationMode('STRING_SCALARS');

  toString(): string {
    return this.name;
  }
}

// The closed side mode of the NULLABLE_* binary selectors.
export class NullableSide {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly LEFT: NullableSide = new NullableSide('LEFT');
  static readonly RIGHT: NullableSide = new NullableSide('RIGHT');
  static readonly BOTH: NullableSide = new NullableSide('BOTH');

  toString(): string {
    return this.name;
  }
}

// The closed parameter-boundary mode of an ASYNC_START.
export class ParameterBoundaryMode {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly RUN: ParameterBoundaryMode = new ParameterBoundaryMode('RUN');
  static readonly ELIDED_BY_ADAPTER: ParameterBoundaryMode = new ParameterBoundaryMode('ELIDED_BY_ADAPTER');

  toString(): string {
    return this.name;
  }
}

// The closed module-import kind set of MODULE_IMPORT.
export class ModuleImportKind {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly COMPILED: ModuleImportKind = new ModuleImportKind('COMPILED');
  static readonly STDLIB: ModuleImportKind = new ModuleImportKind('STDLIB');
  static readonly HOST: ModuleImportKind = new ModuleImportKind('HOST');

  toString(): string {
    return this.name;
  }
}

// The closed boundary-kind set (schema S3).
export class BoundaryKind {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly ASSERTION: BoundaryKind = new BoundaryKind('ASSERTION');
  static readonly VARIABLE_DECLARATION: BoundaryKind = new BoundaryKind('VARIABLE_DECLARATION');
  static readonly VARIABLE_ASSIGNMENT: BoundaryKind = new BoundaryKind('VARIABLE_ASSIGNMENT');
  static readonly CLASS_FIELD_ASSIGNMENT: BoundaryKind = new BoundaryKind('CLASS_FIELD_ASSIGNMENT');
  static readonly ARRAY_ELEMENT_ASSIGNMENT: BoundaryKind = new BoundaryKind('ARRAY_ELEMENT_ASSIGNMENT');
  static readonly ARRAY_ELEMENT_READ: BoundaryKind = new BoundaryKind('ARRAY_ELEMENT_READ');
  static readonly ARRAY_ELEMENT_DELETE: BoundaryKind = new BoundaryKind('ARRAY_ELEMENT_DELETE');
  static readonly ARRAY_LITERAL_ELEMENT: BoundaryKind = new BoundaryKind('ARRAY_LITERAL_ELEMENT');
  static readonly FUNCTION_PARAMETER: BoundaryKind = new BoundaryKind('FUNCTION_PARAMETER');
  static readonly FUNCTION_RETURN: BoundaryKind = new BoundaryKind('FUNCTION_RETURN');
  static readonly ASYNC_COMPLETION: BoundaryKind = new BoundaryKind('ASYNC_COMPLETION');
  static readonly CLASS_LITERAL_FIELD: BoundaryKind = new BoundaryKind('CLASS_LITERAL_FIELD');
  static readonly UNTYPED_CLASS_INPUT: BoundaryKind = new BoundaryKind('UNTYPED_CLASS_INPUT');
  static readonly OPTIONAL_FIELD_READ: BoundaryKind = new BoundaryKind('OPTIONAL_FIELD_READ');
  static readonly CONTEXTUAL_TABLE_READ: BoundaryKind = new BoundaryKind('CONTEXTUAL_TABLE_READ');
  static readonly IMPORTED_MEMBER_READ: BoundaryKind = new BoundaryKind('IMPORTED_MEMBER_READ');
  static readonly MODULE_EXPORT: BoundaryKind = new BoundaryKind('MODULE_EXPORT');
  static readonly HOST_TO_DEAL: BoundaryKind = new BoundaryKind('HOST_TO_DEAL');
  static readonly DEAL_TO_HOST: BoundaryKind = new BoundaryKind('DEAL_TO_HOST');
  static readonly STDLIB_PARAMETER: BoundaryKind = new BoundaryKind('STDLIB_PARAMETER');
  static readonly STDLIB_RETURN: BoundaryKind = new BoundaryKind('STDLIB_RETURN');
  static readonly EXTERNAL_PARAMETER: BoundaryKind = new BoundaryKind('EXTERNAL_PARAMETER');
  static readonly EXTERNAL_RETURN: BoundaryKind = new BoundaryKind('EXTERNAL_RETURN');
  static readonly JSON_FROM_FIELD: BoundaryKind = new BoundaryKind('JSON_FROM_FIELD');
  static readonly JSON_TO_FIELD: BoundaryKind = new BoundaryKind('JSON_TO_FIELD');
  static readonly NARROWED_READ: BoundaryKind = new BoundaryKind('NARROWED_READ');
  static readonly CONDITIONAL_BRANCH: BoundaryKind = new BoundaryKind('CONDITIONAL_BRANCH');

  static readonly RESERVED_NAMES: string[] = [];

  static isReservedName(name: string): boolean {
    return BoundaryKind.RESERVED_NAMES.includes(name);
  }

  toString(): string {
    return this.name;
  }
}

// The closed failure-policy set of deal.semantic-ir/2 (schema S3).
export class FailurePolicyId {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly NO_DEAL_FAILURE: FailurePolicyId = new FailurePolicyId('NO_DEAL_FAILURE');
  static readonly TYPE_DESCRIPTOR: FailurePolicyId = new FailurePolicyId('TYPE_DESCRIPTOR');
  static readonly ARRAY_ELEMENT_DESCRIPTOR: FailurePolicyId = new FailurePolicyId('ARRAY_ELEMENT_DESCRIPTOR');
  static readonly ARRAY_PRESENT_ELEMENT: FailurePolicyId = new FailurePolicyId('ARRAY_PRESENT_ELEMENT');
  static readonly ARRAY_READ_INDEX_THEN_DESCRIPTOR: FailurePolicyId = new FailurePolicyId('ARRAY_READ_INDEX_THEN_DESCRIPTOR');
  static readonly ARRAY_WRITE_BOUNDS_THEN_ELEMENT: FailurePolicyId = new FailurePolicyId('ARRAY_WRITE_BOUNDS_THEN_ELEMENT');
  static readonly ARRAY_DELETE_BOUNDS: FailurePolicyId = new FailurePolicyId('ARRAY_DELETE_BOUNDS');
  static readonly FUNCTION_SIGNATURE: FailurePolicyId = new FailurePolicyId('FUNCTION_SIGNATURE');
  static readonly HOST_PARAMETER: FailurePolicyId = new FailurePolicyId('HOST_PARAMETER');
  static readonly HOST_SYNC_RETURN: FailurePolicyId = new FailurePolicyId('HOST_SYNC_RETURN');
  static readonly ASYNC_COMPLETION: FailurePolicyId = new FailurePolicyId('ASYNC_COMPLETION');
  static readonly ASYNC_OPERATION_HANDLE: FailurePolicyId = new FailurePolicyId('ASYNC_OPERATION_HANDLE');
  static readonly HOST_LOAD: FailurePolicyId = new FailurePolicyId('HOST_LOAD');
  static readonly CLASS_CONSTRUCTION: FailurePolicyId = new FailurePolicyId('CLASS_CONSTRUCTION');
  static readonly JSON_RECONSTRUCTION: FailurePolicyId = new FailurePolicyId('JSON_RECONSTRUCTION');
  static readonly JSON_PARSE_SYNTAX: FailurePolicyId = new FailurePolicyId('JSON_PARSE_SYNTAX');
  static readonly JSON_FROM_NULL: FailurePolicyId = new FailurePolicyId('JSON_FROM_NULL');
  static readonly JSON_TO_ERROR: FailurePolicyId = new FailurePolicyId('JSON_TO_ERROR');
  static readonly SUBSTRING_BOUNDS: FailurePolicyId = new FailurePolicyId('SUBSTRING_BOUNDS');
  static readonly SQRT_NEGATIVE: FailurePolicyId = new FailurePolicyId('SQRT_NEGATIVE');
  static readonly THROW_TRANSFER: FailurePolicyId = new FailurePolicyId('THROW_TRANSFER');
  static readonly INFRASTRUCTURE_ONLY: FailurePolicyId = new FailurePolicyId('INFRASTRUCTURE_ONLY');
  static readonly NUMBER_FIXED_DIGITS: FailurePolicyId = new FailurePolicyId('NUMBER_FIXED_DIGITS');

  static readonly RESERVED_NAMES: string[] = [
    'EXTERNAL_PARAMETER',
    'EXTERNAL_RETURN',
    'STDLIB_PARAMETER',
    'STDLIB_RETURN'
  ];

  static isReservedName(name: string): boolean {
    return FailurePolicyId.RESERVED_NAMES.includes(name);
  }

  toString(): string {
    return this.name;
  }
}
