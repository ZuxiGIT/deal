// Symbols — port of deal.checker.Symbol + deal.checker.SymbolTable.
// Sealed variants become abstract-class subclasses; the table preserves
// definition order and lexical scope chaining.

import { ClassField, FunctionDeclaration, Span, TypeNode } from '../ast/nodes';
import { CanonicalClassIdentity } from '../identity/identity';
import { DiagnosticRange } from '../diagnostics/range';
import { DealType, TypeClass, TypeFunc } from '../types/types';

export abstract class Symbol {
  abstract name(): string;
}

export class VariableSymbol extends Symbol {
  readonly symbolName: string;
  readonly type: DealType | null;
  readonly isParameter: boolean;
  readonly declaredClass: ClassSymbol | null;
  readonly declaredType: TypeNode | null;
  readonly isConst: boolean;
  readonly declarationRange: DiagnosticRange | null;

  constructor(symbolName: string, type: DealType | null, isParameter: boolean,
              declaredClass: ClassSymbol | null, declaredType: TypeNode | null,
              isConst: boolean = false, declarationRange: DiagnosticRange | null = null) {
    super();
    this.symbolName = symbolName;
    this.type = type;
    this.isParameter = isParameter;
    this.declaredClass = declaredClass;
    this.declaredType = declaredType;
    this.isConst = isConst;
    this.declarationRange = declarationRange;
  }

  name(): string {
    return this.symbolName;
  }
}

export class FunctionSymbol extends Symbol {
  readonly symbolName: string;
  readonly funcType: TypeFunc;
  readonly paramTypeNodes: TypeNode[] | null;
  readonly declaringModulePath: string | null;
  readonly declaration: FunctionDeclaration | null;

  constructor(symbolName: string, funcType: TypeFunc, paramTypeNodes: TypeNode[] | null,
              declaringModulePath: string | null,
              declaration: FunctionDeclaration | null = null) {
    super();
    this.symbolName = symbolName;
    this.funcType = funcType;
    this.paramTypeNodes = paramTypeNodes === null ? null : paramTypeNodes.slice();
    this.declaringModulePath = declaringModulePath;
    this.declaration = declaration;
  }

  name(): string {
    return this.symbolName;
  }
}

export class ClassSymbol extends Symbol {
  readonly symbolName: string;
  readonly fields: ClassField[];
  readonly modulePath: string;
  readonly identity: CanonicalClassIdentity;
  readonly declarationRange: DiagnosticRange | null;

  constructor(symbolName: string, fields: ClassField[], modulePath: string,
              identity: CanonicalClassIdentity, declarationRange: DiagnosticRange | null = null) {
    super();
    this.symbolName = symbolName;
    this.fields = fields;
    this.modulePath = modulePath;
    this.identity = identity;
    this.declarationRange = declarationRange;
  }

  name(): string {
    return this.symbolName;
  }

  classType(): TypeClass {
    return new TypeClass(this.symbolName, this.identity,
      this.modulePath === null || this.modulePath.length === 0 ? null : this.modulePath);
  }
}

export class ModuleSymbol extends Symbol {
  readonly symbolName: string;
  readonly exports: Map<string, DealType>;
  readonly importSpan: Span;
  readonly classSymbols: Map<string, ClassSymbol>;
  readonly functionSymbols: Map<string, FunctionSymbol>;

  constructor(symbolName: string, exports: Map<string, DealType>, importSpan: Span,
              classSymbols: Map<string, ClassSymbol> | null,
              functionSymbols: Map<string, FunctionSymbol> | null) {
    super();
    this.symbolName = symbolName;
    this.exports = exports;
    this.importSpan = importSpan;
    this.classSymbols = classSymbols === null ? new Map<string, ClassSymbol>() : classSymbols;
    this.functionSymbols = functionSymbols === null
      ? new Map<string, FunctionSymbol>() : functionSymbols;
  }

  name(): string {
    return this.symbolName;
  }
}

// IntrinsicResolver is ported with the checker phase; the symbol carries the
// resolver interface so intrinsic call typing plugs in unchanged.
export interface IntrinsicResolverContract {
  resolve(argTypes: DealType[]): DealType | null;
  diagnostics(): string[];
}

export class IntrinsicSymbol extends Symbol {
  readonly symbolName: string;
  readonly type: DealType;
  readonly resolver: IntrinsicResolverContract | null;

  constructor(symbolName: string, type: DealType, resolver: IntrinsicResolverContract | null) {
    super();
    this.symbolName = symbolName;
    this.type = type;
    this.resolver = resolver;
  }

  name(): string {
    return this.symbolName;
  }
}

export class SymbolTable {
  private parentScope: SymbolTable | null;
  private tableSymbols: Map<string, Symbol> = new Map<string, Symbol>();

  constructor(parentScope: SymbolTable | null) {
    this.parentScope = parentScope;
  }

  parent(): SymbolTable | null {
    return this.parentScope;
  }

  define(name: string, symbol: Symbol): void {
    if (this.tableSymbols.has(name)) {
      throw new Error("Redeclaration of '" + name + "' in the same scope");
    }
    this.tableSymbols.set(name, symbol);
  }

  defineReplace(name: string, symbol: Symbol): void {
    this.tableSymbols.set(name, symbol);
  }

  remove(name: string): void {
    this.tableSymbols.delete(name);
  }

  resolve(name: string): Symbol | null {
    const s = this.tableSymbols.get(name);
    if (s !== undefined) {
      return s;
    }
    const parent = this.parentScope;
    if (parent !== null) {
      return parent.resolve(name);
    }
    return null;
  }

  resolveLocal(name: string): Symbol | null {
    const s = this.tableSymbols.get(name);
    return s === undefined ? null : s;
  }

  containsLocally(name: string): boolean {
    return this.tableSymbols.has(name);
  }

  enterScope(): SymbolTable {
    return new SymbolTable(this);
  }

  symbols(): Map<string, Symbol> {
    return new Map<string, Symbol>(this.tableSymbols);
  }
}
