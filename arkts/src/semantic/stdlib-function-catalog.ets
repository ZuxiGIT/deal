// StdlibFunctionCatalog + StdlibCallRecognition — port of the closed stdlib
// call catalog and its checked-fact recognition predicate.

import { DealType, TypeString, TypeNumber, TypeBoolean, TypeTable, TypeUnknown, TypeArray } from '../types/types';
import {
  RuntimeDescriptor, DescString, DescNumber, DescBoolean, DescTable, DescVoid,
  DescUnknown, DescNullable, DescArray, DescFunc
} from './ir/runtime-descriptor';
import { StdlibFunctionId, SemanticCapability } from './ir/selectors';
import { ExternalModuleKind, ResolvedImport } from './ir/module-tail';
import { ExpressionNode, IdentifierExpr, MemberAccessExpr } from '../ast/nodes';
import { SymbolTable, ModuleSymbol } from '../checker/symbols';
import { DescriptorService } from './checked-input';

export class StdlibCatalogEntry {
  readonly function: StdlibFunctionId;
  readonly modulePath: string;
  readonly exportName: string;
  readonly parameterDescriptors: RuntimeDescriptor[];
  readonly returnDescriptor: RuntimeDescriptor;

  constructor(functionId: StdlibFunctionId, modulePath: string, exportName: string,
              parameterDescriptors: RuntimeDescriptor[], returnDescriptor: RuntimeDescriptor) {
    if (functionId === null) {
      throw new Error('function must not be null');
    }
    if (modulePath === null) {
      throw new Error('modulePath must not be null');
    }
    if (exportName === null) {
      throw new Error('exportName must not be null');
    }
    if (returnDescriptor === null) {
      throw new Error('returnDescriptor must not be null');
    }
    this.function = functionId;
    this.modulePath = modulePath;
    this.exportName = exportName;
    this.parameterDescriptors = parameterDescriptors.slice();
    this.returnDescriptor = returnDescriptor;
  }

  declaredDescriptor(): DescFunc {
    return new DescFunc(this.parameterDescriptors, this.returnDescriptor);
  }
}

export class StdlibFunctionCatalog {
  private static readonly STRING: RuntimeDescriptor = DescriptorService.describe(TypeString.INSTANCE);
  private static readonly NUMBER: RuntimeDescriptor = DescriptorService.describe(TypeNumber.INSTANCE);
  private static readonly BOOLEAN: RuntimeDescriptor = DescriptorService.describe(TypeBoolean.INSTANCE);
  private static readonly TABLE: RuntimeDescriptor = DescriptorService.describe(TypeTable.INSTANCE);
  private static readonly VOID: RuntimeDescriptor = DescVoid.INSTANCE;
  private static readonly UNKNOWN: RuntimeDescriptor = DescUnknown.INSTANCE;
  private static readonly OPTIONAL_STRING: RuntimeDescriptor =
    new DescNullable(StdlibFunctionCatalog.STRING, false, true);
  private static readonly STRING_ARRAY: RuntimeDescriptor =
    DescriptorService.describe(new TypeArray(TypeString.INSTANCE));

  static readonly ENTRIES: StdlibCatalogEntry[] = [
    new StdlibCatalogEntry(StdlibFunctionId.CONSOLE_LOG, 'std.console', 'log',
      [StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.VOID),
    new StdlibCatalogEntry(StdlibFunctionId.CONSOLE_ERROR, 'std.console', 'error',
      [StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.VOID),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_LENGTH, 'std.string', 'length',
      [StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_SUBSTRING, 'builtin.string', 'substring',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.NUMBER, StdlibFunctionCatalog.NUMBER],
      StdlibFunctionCatalog.STRING),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_CONTAINS, 'std.string', 'contains',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.BOOLEAN),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_STARTS_WITH, 'std.string', 'startsWith',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.BOOLEAN),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_ENDS_WITH, 'std.string', 'endsWith',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.BOOLEAN),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_REPLACE, 'std.string', 'replace',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING],
      StdlibFunctionCatalog.STRING),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_SLICE, 'builtin.string', 'slice',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.NUMBER, StdlibFunctionCatalog.NUMBER],
      StdlibFunctionCatalog.STRING),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_INDEX_OF, 'builtin.string', 'indexOf',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.NUMBER],
      StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_LAST_INDEX_OF, 'builtin.string', 'lastIndexOf',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.NUMBER],
      StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_TO_LOWER_CASE, 'builtin.string', 'toLowerCase',
      [StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.STRING),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_TO_UPPER_CASE, 'builtin.string', 'toUpperCase',
      [StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.STRING),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_SPLIT, 'builtin.string', 'split',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING],
      StdlibFunctionCatalog.STRING_ARRAY),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_TRIM, 'builtin.string', 'trim',
      [StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.STRING),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_INCLUDES_POSITION, 'builtin.string', 'includes',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.NUMBER],
      StdlibFunctionCatalog.BOOLEAN),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_STARTS_WITH_POSITION, 'builtin.string', 'startsWith',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.NUMBER],
      StdlibFunctionCatalog.BOOLEAN),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_ENDS_WITH_POSITION, 'builtin.string', 'endsWith',
      [StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.STRING, StdlibFunctionCatalog.NUMBER],
      StdlibFunctionCatalog.BOOLEAN),
    new StdlibCatalogEntry(StdlibFunctionId.STRING_TO_NUMBER, 'builtin.number', 'Number',
      [StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.TABLE_KEYS, 'std.table', 'keys',
      [StdlibFunctionCatalog.TABLE], StdlibFunctionCatalog.STRING_ARRAY),
    new StdlibCatalogEntry(StdlibFunctionId.JSON_PARSE, 'std.json', 'parse',
      [StdlibFunctionCatalog.STRING], StdlibFunctionCatalog.TABLE),
    new StdlibCatalogEntry(StdlibFunctionId.JSON_STRINGIFY, 'std.json', 'stringify',
      [StdlibFunctionCatalog.UNKNOWN], StdlibFunctionCatalog.OPTIONAL_STRING),
    new StdlibCatalogEntry(StdlibFunctionId.MATH_FLOOR, 'builtin.math', 'floor',
      [StdlibFunctionCatalog.NUMBER], StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.MATH_CEIL, 'builtin.math', 'ceil',
      [StdlibFunctionCatalog.NUMBER], StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.MATH_SQRT, 'builtin.math', 'sqrt',
      [StdlibFunctionCatalog.NUMBER], StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.MATH_ABS_NUMBER, 'builtin.math', 'abs',
      [StdlibFunctionCatalog.NUMBER], StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.MATH_MIN, 'builtin.math', 'min',
      [StdlibFunctionCatalog.NUMBER, StdlibFunctionCatalog.NUMBER], StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.MATH_MAX, 'builtin.math', 'max',
      [StdlibFunctionCatalog.NUMBER, StdlibFunctionCatalog.NUMBER], StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.MATH_ROUND, 'builtin.math', 'round',
      [StdlibFunctionCatalog.NUMBER], StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.MATH_POW, 'builtin.math', 'pow',
      [StdlibFunctionCatalog.NUMBER, StdlibFunctionCatalog.NUMBER], StdlibFunctionCatalog.NUMBER),
    new StdlibCatalogEntry(StdlibFunctionId.ARRAY_IS_ARRAY, 'builtin.array', 'isArray',
      [StdlibFunctionCatalog.UNKNOWN], StdlibFunctionCatalog.BOOLEAN),
    new StdlibCatalogEntry(StdlibFunctionId.NUMBER_IS_FINITE, 'builtin.number', 'isFinite',
      [StdlibFunctionCatalog.UNKNOWN], StdlibFunctionCatalog.BOOLEAN),
    new StdlibCatalogEntry(StdlibFunctionId.NUMBER_IS_NAN, 'builtin.number', 'isNaN',
      [StdlibFunctionCatalog.UNKNOWN], StdlibFunctionCatalog.BOOLEAN),
    new StdlibCatalogEntry(StdlibFunctionId.NUMBER_TO_FIXED, 'builtin.number', 'toFixed',
      [StdlibFunctionCatalog.NUMBER, StdlibFunctionCatalog.NUMBER], StdlibFunctionCatalog.STRING),
    new StdlibCatalogEntry(StdlibFunctionId.TIME_NOW_MILLIS, 'builtin.time', 'now',
      [], StdlibFunctionCatalog.NUMBER),
    // The existing compile-js entry loads a module binding, not the ambient clock.
    new StdlibCatalogEntry(StdlibFunctionId.LEGACY_TIME_NOW_MILLIS, 'std.time', 'nowMillis',
      [], StdlibFunctionCatalog.NUMBER)
  ];

  private static readonly BY_MODULE: Map<string, Map<string, StdlibCatalogEntry>> =
    StdlibFunctionCatalog.index();

  private static index(): Map<string, Map<string, StdlibCatalogEntry>> {
    const byModule = new Map<string, Map<string, StdlibCatalogEntry>>();
    for (let i = 0; i < StdlibFunctionCatalog.ENTRIES.length; i++) {
      const entry = StdlibFunctionCatalog.ENTRIES[i];
      let module = byModule.get(entry.modulePath);
      if (module === undefined) {
        module = new Map<string, StdlibCatalogEntry>();
        byModule.set(entry.modulePath, module);
      }
      if (module.has(entry.exportName)) {
        throw new Error('duplicate stdlib catalog row for ' + entry.modulePath + '.'
          + entry.exportName + ' (producer defect)');
      }
      module.set(entry.exportName, entry);
    }
    return byModule;
  }

  static lookup(resolvedModulePath: string | null,
                exportName: string | null): StdlibCatalogEntry | null {
    if (resolvedModulePath === null || exportName === null) {
      return null;
    }
    const module = StdlibFunctionCatalog.BY_MODULE.get(resolvedModulePath);
    if (module === undefined) {
      return null;
    }
    const entry = module.get(exportName);
    return entry === undefined ? null : entry;
  }

  static forFunction(functionId: StdlibFunctionId): StdlibCatalogEntry | null {
    for (let i = 0; i < StdlibFunctionCatalog.ENTRIES.length; i++) {
      if (StdlibFunctionCatalog.ENTRIES[i].function === functionId) {
        return StdlibFunctionCatalog.ENTRIES[i];
      }
    }
    return null;
  }
}

export class StdlibCallRecognition {
  static recognize(callee: ExpressionNode, checkerScope: SymbolTable | null,
                   imports: ResolvedImport[]): StdlibCatalogEntry | null {
    if (callee === null) {
      throw new Error('callee must not be null');
    }
    if (imports === null) {
      throw new Error('imports must not be null');
    }
    if (!(callee instanceof MemberAccessExpr)) {
      return null;
    }
    const access = callee as MemberAccessExpr;
    if (!(access.obj instanceof IdentifierExpr)) {
      return null;
    }
    const identifier = access.obj as IdentifierExpr;
    if (checkerScope === null) {
      return null;
    }
    const symbol = checkerScope.resolve(identifier.name);
    if (!(symbol instanceof ModuleSymbol)) {
      return null;
    }
    let importFact: ResolvedImport | null = null;
    for (let i = 0; i < imports.length; i++) {
      if (imports[i].alias === (symbol as ModuleSymbol).symbolName) {
        importFact = imports[i];
        break;
      }
    }
    if (importFact === null) {
      return null;
    }
    if (importFact.kind !== ExternalModuleKind.STDLIB) {
      return null;
    }
    return StdlibFunctionCatalog.lookup(importFact.resolvedModuleId.path, access.field);
  }
}
