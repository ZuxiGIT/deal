// SemanticOpKind — port of deal.semantic.ir.SemanticOpKind: the closed
// operation-kind set with the mandatory KindPayload shape per kind. Payload
// classes are ported separately; payloadName() pins the exact payload shape
// name for the SemanticOp construction validation (ported alongside).

export class SemanticOpKind {
  readonly name: string;
  readonly payloadName: string;

  private constructor(name: string, payloadName: string) {
    this.name = name;
    this.payloadName = payloadName;
  }

  static readonly CONST: SemanticOpKind = new SemanticOpKind('CONST', 'ConstPayload');
  static readonly UNARY: SemanticOpKind = new SemanticOpKind('UNARY', 'UnaryPayload');
  static readonly BINARY: SemanticOpKind = new SemanticOpKind('BINARY', 'BinaryPayload');
  static readonly STRING_CONCAT: SemanticOpKind = new SemanticOpKind('STRING_CONCAT', 'StringConcatPayload');
  static readonly ARRAY_NEW: SemanticOpKind = new SemanticOpKind('ARRAY_NEW', 'ArrayNewPayload');
  static readonly TABLE_NEW: SemanticOpKind = new SemanticOpKind('TABLE_NEW', 'TableNewPayload');
  static readonly ARRAY_LENGTH: SemanticOpKind = new SemanticOpKind('ARRAY_LENGTH', 'ArrayLengthPayload');
  static readonly ARRAY_ELEMENT_GET: SemanticOpKind = new SemanticOpKind('ARRAY_ELEMENT_GET', 'ArrayElementGetPayload');
  static readonly ARRAY_HAS: SemanticOpKind = new SemanticOpKind('ARRAY_HAS', 'ArrayHasPayload');
  static readonly ARRAY_JOIN: SemanticOpKind = new SemanticOpKind('ARRAY_JOIN', 'ArrayJoinPayload');
  static readonly ARRAY_SEARCH: SemanticOpKind = new SemanticOpKind('ARRAY_SEARCH', 'ArraySearchPayload');
  static readonly ARRAY_CONCAT: SemanticOpKind = new SemanticOpKind('ARRAY_CONCAT', 'ArrayConcatPayload');
  static readonly ARRAY_POP: SemanticOpKind = new SemanticOpKind('ARRAY_POP', 'ArrayPopPayload');
  static readonly ARRAY_SPLICE: SemanticOpKind = new SemanticOpKind('ARRAY_SPLICE', 'ArraySplicePayload');
  static readonly ARRAY_SLICE: SemanticOpKind = new SemanticOpKind('ARRAY_SLICE', 'ArraySlicePayload');
  static readonly OBJECT_KEYS: SemanticOpKind = new SemanticOpKind('OBJECT_KEYS', 'ObjectKeysPayload');
  static readonly MEMBER_READ: SemanticOpKind = new SemanticOpKind('MEMBER_READ', 'MemberReadPayload');
  static readonly MEMBER_WRITE: SemanticOpKind = new SemanticOpKind('MEMBER_WRITE', 'MemberWritePayload');
  static readonly MEMBER_DELETE: SemanticOpKind = new SemanticOpKind('MEMBER_DELETE', 'MemberDeletePayload');
  static readonly INDEX_NORMALIZE: SemanticOpKind = new SemanticOpKind('INDEX_NORMALIZE', 'IndexNormalizePayload');
  static readonly INDEX_READ: SemanticOpKind = new SemanticOpKind('INDEX_READ', 'IndexReadPayload');
  static readonly INDEX_WRITE: SemanticOpKind = new SemanticOpKind('INDEX_WRITE', 'IndexWritePayload');
  static readonly INDEX_DELETE: SemanticOpKind = new SemanticOpKind('INDEX_DELETE', 'IndexDeletePayload');
  static readonly OPTIONAL_READ: SemanticOpKind = new SemanticOpKind('OPTIONAL_READ', 'OptionalReadPayload');
  static readonly HAS_FIELD: SemanticOpKind = new SemanticOpKind('HAS_FIELD', 'HasFieldPayload');
  static readonly BOUNDARY: SemanticOpKind = new SemanticOpKind('BOUNDARY', 'BoundaryPayload');
  static readonly BINDING_ALLOC: SemanticOpKind = new SemanticOpKind('BINDING_ALLOC', 'BindingAllocPayload');
  static readonly BINDING_INIT: SemanticOpKind = new SemanticOpKind('BINDING_INIT', 'BindingInitPayload');
  static readonly BINDING_LOAD: SemanticOpKind = new SemanticOpKind('BINDING_LOAD', 'BindingLoadPayload');
  static readonly BINDING_STORE: SemanticOpKind = new SemanticOpKind('BINDING_STORE', 'BindingStorePayload');
  static readonly RECURSIVE_GROUP_INIT: SemanticOpKind = new SemanticOpKind('RECURSIVE_GROUP_INIT', 'RecursiveGroupInitPayload');
  static readonly CLOSURE_NEW: SemanticOpKind = new SemanticOpKind('CLOSURE_NEW', 'ClosureNewPayload');
  static readonly FUNCTION_ADAPT: SemanticOpKind = new SemanticOpKind('FUNCTION_ADAPT', 'FunctionAdaptPayload');
  static readonly ASSIGN: SemanticOpKind = new SemanticOpKind('ASSIGN', 'AssignPayload');
  static readonly DELETE: SemanticOpKind = new SemanticOpKind('DELETE', 'DeletePayload');
  static readonly CALL: SemanticOpKind = new SemanticOpKind('CALL', 'CallPayload');
  static readonly EXTERNAL_ENTRY: SemanticOpKind = new SemanticOpKind('EXTERNAL_ENTRY', 'ExternalEntryPayload');
  static readonly CALLBACK_INVOKE: SemanticOpKind = new SemanticOpKind('CALLBACK_INVOKE', 'CallbackInvokePayload');
  static readonly STDLIB_CALL: SemanticOpKind = new SemanticOpKind('STDLIB_CALL', 'StdlibCallPayload');
  static readonly ASYNC_START: SemanticOpKind = new SemanticOpKind('ASYNC_START', 'AsyncStartPayload');
  static readonly AWAIT: SemanticOpKind = new SemanticOpKind('AWAIT', 'AwaitPayload');
  static readonly BRANCH: SemanticOpKind = new SemanticOpKind('BRANCH', 'BranchPayload');
  static readonly LOOP: SemanticOpKind = new SemanticOpKind('LOOP', 'LoopPayload');
  static readonly FOR_EACH: SemanticOpKind = new SemanticOpKind('FOR_EACH', 'ForEachPayload');
  static readonly TRY_CATCH: SemanticOpKind = new SemanticOpKind('TRY_CATCH', 'TryCatchPayload');
  static readonly THROW: SemanticOpKind = new SemanticOpKind('THROW', 'ThrowPayload');
  static readonly RETURN: SemanticOpKind = new SemanticOpKind('RETURN', 'ReturnPayload');
  static readonly BREAK: SemanticOpKind = new SemanticOpKind('BREAK', 'BreakPayload');
  static readonly CONTINUE: SemanticOpKind = new SemanticOpKind('CONTINUE', 'ContinuePayload');
  static readonly DISCARD: SemanticOpKind = new SemanticOpKind('DISCARD', 'DiscardPayload');
  static readonly UNREACHABLE: SemanticOpKind = new SemanticOpKind('UNREACHABLE', 'UnreachablePayload');
  static readonly CLASS_NEW: SemanticOpKind = new SemanticOpKind('CLASS_NEW', 'ClassNewPayload');
  static readonly CLASS_FACTORY: SemanticOpKind = new SemanticOpKind('CLASS_FACTORY', 'ClassFactoryPayload');
  static readonly FIELD_READ: SemanticOpKind = new SemanticOpKind('FIELD_READ', 'FieldReadPayload');
  static readonly FIELD_WRITE: SemanticOpKind = new SemanticOpKind('FIELD_WRITE', 'FieldWritePayload');
  static readonly FIELD_DELETE: SemanticOpKind = new SemanticOpKind('FIELD_DELETE', 'FieldDeletePayload');
  static readonly JSON_PARSE: SemanticOpKind = new SemanticOpKind('JSON_PARSE', 'JsonParsePayload');
  static readonly JSON_FROM_CLASS: SemanticOpKind = new SemanticOpKind('JSON_FROM_CLASS', 'JsonFromClassPayload');
  static readonly JSON_TO_CLASS: SemanticOpKind = new SemanticOpKind('JSON_TO_CLASS', 'JsonToClassPayload');
  static readonly MODULE_INIT: SemanticOpKind = new SemanticOpKind('MODULE_INIT', 'ModuleInitPayload');
  static readonly MODULE_IMPORT: SemanticOpKind = new SemanticOpKind('MODULE_IMPORT', 'ModuleImportPayload');
  static readonly EXPORT_READ: SemanticOpKind = new SemanticOpKind('EXPORT_READ', 'ExportReadPayload');
  static readonly EXPORT_PUBLISH: SemanticOpKind = new SemanticOpKind('EXPORT_PUBLISH', 'ExportPublishPayload');
  static readonly ENTRY_INVOKE: SemanticOpKind = new SemanticOpKind('ENTRY_INVOKE', 'EntryInvokePayload');

  toString(): string {
    return this.name;
  }
}
