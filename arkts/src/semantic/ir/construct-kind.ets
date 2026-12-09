// ConstructKind — port of deal.semantic.ir.ConstructKind: the closed construct
// coverage index of a LoweredModuleUnit.

import { SemanticOpKind } from './semantic-op-kind';

export class ConstructKind {
  readonly name: string;
  readonly requiredCommonForm: string;
  readonly mappedOpKinds: SemanticOpKind[];

  private constructor(name: string, requiredCommonForm: string, mappedOpKinds: SemanticOpKind[]) {
    this.name = name;
    this.requiredCommonForm = requiredCommonForm;
    this.mappedOpKinds = mappedOpKinds.slice();
  }

  static readonly SCALAR_LITERAL: ConstructKind = new ConstructKind('SCALAR_LITERAL',
    'CONST', [SemanticOpKind.CONST]);
  static readonly IDENTIFIER: ConstructKind = new ConstructKind('IDENTIFIER',
    'BINDING_LOAD, intrinsic binding, or explicit import/export reference',
    [SemanticOpKind.BINDING_LOAD, SemanticOpKind.EXPORT_READ]);
  static readonly UNARY_ARITHMETIC_COMPARISON: ConstructKind = new ConstructKind('UNARY_ARITHMETIC_COMPARISON',
    'UNARY/BINARY; logical operators use selector-bearing BRANCH',
    [SemanticOpKind.UNARY, SemanticOpKind.BINARY, SemanticOpKind.BRANCH]);
  static readonly CHECKED_ASSERTION: ConstructKind = new ConstructKind('CHECKED_ASSERTION',
    'BOUNDARY(ASSERTION) preserving the checked value',
    [SemanticOpKind.BOUNDARY]);
  static readonly STRING_CONCAT_TEMPLATE: ConstructKind = new ConstructKind('STRING_CONCAT_TEMPLATE',
    'STRING_CONCAT with every fragment/interpolation in source order',
    [SemanticOpKind.STRING_CONCAT]);
  static readonly CALL: ConstructKind = new ConstructKind('CALL',
    'CALL (DIRECT/INDIRECT with execution-binding resolution), CALLBACK_INVOKE, '
    + 'STDLIB_CALL, ARRAY_POP, ARRAY_SPLICE, or ASYNC_START+AWAIT',
    [SemanticOpKind.CALL, SemanticOpKind.CALLBACK_INVOKE, SemanticOpKind.STDLIB_CALL,
      SemanticOpKind.ARRAY_POP, SemanticOpKind.ARRAY_SPLICE, SemanticOpKind.ASYNC_START, SemanticOpKind.AWAIT]);
  static readonly CROSS_MODULE_CALL: ConstructKind = new ConstructKind('CROSS_MODULE_CALL',
    'CALL(EXTERNAL)/ASYNC_START(EXTERNAL) with EXTERNAL_ENTRY on the '
    + 'shared-body callee side, or the retained ABI path',
    [SemanticOpKind.CALL, SemanticOpKind.ASYNC_START, SemanticOpKind.EXTERNAL_ENTRY]);
  static readonly MEMBER_ACCESS: ConstructKind = new ConstructKind('MEMBER_ACCESS',
    'ARRAY_LENGTH, ARRAY_POP, ARRAY_SPLICE, FIELD_READ, MEMBER_READ, or EXPORT_READ from checked type/symbol',
    [SemanticOpKind.ARRAY_LENGTH, SemanticOpKind.ARRAY_POP, SemanticOpKind.ARRAY_SPLICE,
      SemanticOpKind.FIELD_READ, SemanticOpKind.MEMBER_READ,
      SemanticOpKind.EXPORT_READ]);
  static readonly INDEX_ACCESS: ConstructKind = new ConstructKind('INDEX_ACCESS',
    'INDEX_NORMALIZE, INDEX_READ (ARRAY_ELEMENT_READ boundary), contextual BOUNDARY',
    [SemanticOpKind.INDEX_NORMALIZE, SemanticOpKind.INDEX_READ, SemanticOpKind.BOUNDARY]);
  static readonly ARRAY_OBJECT_LITERAL: ConstructKind = new ConstructKind('ARRAY_OBJECT_LITERAL',
    'ARRAY_NEW (ARRAY_LITERAL_ELEMENT boundaries), TABLE_NEW',
    [SemanticOpKind.ARRAY_NEW, SemanticOpKind.TABLE_NEW]);
  static readonly CLASS_OBJECT_LITERAL: ConstructKind = new ConstructKind('CLASS_OBJECT_LITERAL',
    'CLASS_NEW (local and imported); declaring layout via the owner\'s '
    + 'CLASS_FACTORY or the retained ABI',
    [SemanticOpKind.CLASS_NEW, SemanticOpKind.CLASS_FACTORY]);
  static readonly FUNCTION_DECLARATION_EXPRESSION: ConstructKind = new ConstructKind('FUNCTION_DECLARATION_EXPRESSION',
    'CLOSURE_NEW/RECURSIVE_GROUP_INIT and a LoweredFunction; '
    + 'adaptation explicit via FUNCTION_ADAPT (D15)',
    [SemanticOpKind.CLOSURE_NEW, SemanticOpKind.RECURSIVE_GROUP_INIT,
      SemanticOpKind.FUNCTION_ADAPT]);
  static readonly ASSIGNMENT: ConstructKind = new ConstructKind('ASSIGNMENT',
    'ASSIGN address chain (D14): receiver → key → RHS → normalize '
    + '→ write check (ARRAY_ELEMENT_ASSIGNMENT) → commit',
    [SemanticOpKind.ASSIGN]);
  static readonly DELETE: ConstructKind = new ConstructKind('DELETE',
    'DELETE address chain (D14): receiver → key → normalize → '
    + '[array bounds boundary (ARRAY_ELEMENT_DELETE)] → commit',
    [SemanticOpKind.DELETE]);
  static readonly HAS: ConstructKind = new ConstructKind('HAS',
    'HAS_FIELD on a checked receiver/key, evaluated once each',
    [SemanticOpKind.HAS_FIELD]);
  static readonly AWAIT_ASYNC_CALL: ConstructKind = new ConstructKind('AWAIT_ASYNC_CALL',
    'ASYNC_START (binding-resolved: DEAL_BODY/HOST/EXTERNAL), AWAIT per D13',
    [SemanticOpKind.ASYNC_START, SemanticOpKind.AWAIT]);
  static readonly VARIABLE_DECLARATION: ConstructKind = new ConstructKind('VARIABLE_DECLARATION',
    'allocation, initializer, boundary, initialization',
    [SemanticOpKind.BINDING_ALLOC, SemanticOpKind.BINDING_INIT, SemanticOpKind.BOUNDARY]);
  static readonly RETURN_EXPRESSION_STATEMENT: ConstructKind = new ConstructKind('RETURN_EXPRESSION_STATEMENT',
    'RETURN, DISCARD, or UNREACHABLE',
    [SemanticOpKind.RETURN, SemanticOpKind.DISCARD, SemanticOpKind.UNREACHABLE]);
  static readonly IF_WHILE_FOR_FOR_OF: ConstructKind = new ConstructKind('IF_WHILE_FOR_FOR_OF',
    'BRANCH, LOOP, or FOR_EACH',
    [SemanticOpKind.BRANCH, SemanticOpKind.LOOP, SemanticOpKind.FOR_EACH]);
  static readonly BREAK_CONTINUE: ConstructKind = new ConstructKind('BREAK_CONTINUE',
    'matching loop-ID transfer',
    [SemanticOpKind.BREAK, SemanticOpKind.CONTINUE]);
  static readonly TRY_CATCH_THROW: ConstructKind = new ConstructKind('TRY_CATCH_THROW',
    'TRY_CATCH, THROW',
    [SemanticOpKind.TRY_CATCH, SemanticOpKind.THROW]);
  static readonly CLASS_DECLARATION: ConstructKind = new ConstructKind('CLASS_DECLARATION',
    'layout, factory, and export metadata',
    [SemanticOpKind.CLASS_FACTORY, SemanticOpKind.EXPORT_PUBLISH]);
  static readonly IMPORT_EXPORT_ENTRY: ConstructKind = new ConstructKind('IMPORT_EXPORT_ENTRY',
    'module/import/export/entry operations plus interface/ABI records',
    [SemanticOpKind.MODULE_INIT, SemanticOpKind.MODULE_IMPORT, SemanticOpKind.EXPORT_READ,
      SemanticOpKind.EXPORT_PUBLISH, SemanticOpKind.ENTRY_INVOKE]);
  static readonly STDLIB_TIME_NOW_MILLIS: ConstructKind = new ConstructKind('STDLIB_TIME_NOW_MILLIS',
    'STDLIB_CALL(TIME_NOW_MILLIS) with the declared number return boundary',
    [SemanticOpKind.STDLIB_CALL, SemanticOpKind.BOUNDARY]);

  toString(): string {
    return this.name;
  }
}
