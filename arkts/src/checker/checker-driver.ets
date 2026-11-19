// Checker driver — the frontend pipeline (lex → parse → resolve → check) plus
// a hardcoded stdlib module resolver for the six spec-listed modules. The JVM
// resolves the same surfaces by parsing their .d.deal declarations; these
// hardcoded maps are byte-identical to those signatures.

import { ProgramNode } from '../ast/nodes';
import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import {
  DealType, TypeBoolean, TypeNumber, TypeString, TypeTable, TypeUnknown, TypeVoid,
  TypeFunc, TypeNullable, Types
} from '../types/types';
import { CheckResult } from './check-result';
import { ModuleResolver } from './module-resolver';
import { NameResolver } from './name-resolver';
import { ClassSymbol, FunctionSymbol } from './symbols';
import { TypeChecker } from './type-checker';
import { ModuleClassification } from './name-resolver';
import { CanonicalModuleIdentity } from '../identity/identity';
import { TypeNode } from '../ast/nodes';

function fn(paramTypes: DealType[], returnType: DealType): TypeFunc {
  return new TypeFunc(paramTypes, returnType, false);
}

export class StdlibStubResolver implements ModuleResolver {
  private modules: Map<string, Map<string, DealType>> = new Map<string, Map<string, DealType>>();

  constructor() {
    this.modules.set('std/console', new Map<string, DealType>([
      ['log', fn([TypeString.INSTANCE], TypeVoid.INSTANCE)],
      ['error', fn([TypeString.INSTANCE], TypeVoid.INSTANCE)]
    ]));
    this.modules.set('std/json', new Map<string, DealType>([
      ['stringify', fn([TypeUnknown.INSTANCE], new TypeNullable(TypeString.INSTANCE, false, true))],
      ['parse', fn([TypeString.INSTANCE], TypeTable.INSTANCE)]
    ]));
    this.modules.set('std/math', new Map<string, DealType>([
      ['floor', fn([TypeNumber.INSTANCE], TypeNumber.INSTANCE)],
      ['ceil', fn([TypeNumber.INSTANCE], TypeNumber.INSTANCE)],
      ['sqrt', fn([TypeNumber.INSTANCE], TypeNumber.INSTANCE)],
      ['absNumber', fn([TypeNumber.INSTANCE], TypeNumber.INSTANCE)]
    ]));
    this.modules.set('std/string', new Map<string, DealType>([
      ['length', fn([TypeString.INSTANCE], TypeNumber.INSTANCE)],
      ['substring', fn([TypeString.INSTANCE, TypeNumber.INSTANCE, TypeNumber.INSTANCE], TypeString.INSTANCE)],
      ['contains', fn([TypeString.INSTANCE, TypeString.INSTANCE], TypeBoolean.INSTANCE)],
      ['startsWith', fn([TypeString.INSTANCE, TypeString.INSTANCE], TypeBoolean.INSTANCE)],
      ['endsWith', fn([TypeString.INSTANCE, TypeString.INSTANCE], TypeBoolean.INSTANCE)],
      ['replace', fn([TypeString.INSTANCE, TypeString.INSTANCE, TypeString.INSTANCE], TypeString.INSTANCE)],
      ['split', fn([TypeString.INSTANCE, TypeString.INSTANCE], Types.array(TypeString.INSTANCE))],
      ['trim', fn([TypeString.INSTANCE], TypeString.INSTANCE)]
    ]));
    this.modules.set('std/table', new Map<string, DealType>([
      ['keys', fn([TypeTable.INSTANCE], Types.array(TypeString.INSTANCE))]
    ]));
    this.modules.set('std/time', new Map<string, DealType>([
      ['nowMillis', fn([], TypeNumber.INSTANCE)]
    ]));
  }

  resolveModule(modulePath: string, importingModule: string,
                modulesInProgress: Set<string>): Map<string, DealType> {
    const m = this.modules.get(modulePath);
    if (m === undefined) {
      throw new Error('module-not-found');
    }
    return new Map<string, DealType>(m);
  }

  resolveModuleClassSymbols(modulePath: string, importingModule: string,
                            modulesInProgress: Set<string>): Map<string, ClassSymbol> {
    return new Map<string, ClassSymbol>();
  }

  resolveModuleFunctionSymbols(modulePath: string, importingModule: string,
                               modulesInProgress: Set<string>): Map<string, FunctionSymbol> {
    return new Map<string, FunctionSymbol>();
  }

  resolveTypeNodeClassSymbolInModule(typeNode: TypeNode, modulePath: string,
                                     importingModule: string): ClassSymbol | null {
    return null;
  }

  resolveClassSymbol(className: string, modulePath: string,
                     importingModule: string): ClassSymbol | null {
    return null;
  }

  resolveClassSymbolByIdentity(className: string, declaringModule: CanonicalModuleIdentity,
                               importingModule: string): ClassSymbol | null {
    return null;
  }

  isFunctionExportedFromModule(declaringModule: CanonicalModuleIdentity, functionName: string,
                               importingModule: string): boolean {
    return false;
  }

  resolveTypeNodeInModule(typeNode: TypeNode, modulePath: string,
                          importingModule: string): DealType | null {
    return null;
  }
}

// Runs the full frontend: lex → parse → resolve → check. Returns the checker's
// result (typeMap + diagnostics) for a single source module.
export function checkSource(source: string, file: string): CheckResult {
  const lexer = new Lexer(source, file);
  const lexResult = lexer.tokenize();
  const parser = new Parser(lexResult.tokens, file, lexResult.directiveEvents);
  const parseResult = parser.parse();
  return checkProgram(parseResult.program, file);
}

// Resolves and checks an already-parsed program in place: the caller keeps
// the same AST nodes, so the checker's typeMap keys are the caller's nodes.
export function checkProgram(program: ProgramNode, file: string): CheckResult {
  const resolver = new NameResolver(file, new StdlibStubResolver(), null, null);
  const symbols = resolver.resolve(program);
  return TypeChecker.check(file, symbols, resolver, program);
}

// Resolves and checks an already-parsed program under one module identity:
// the module wiring path ('main') plus the canonical classification closure
// the class identities and descriptors resolve through.
export function checkProgramIdentified(program: ProgramNode, file: string,
                                       modulePath: string,
                                       classification: ModuleClassification): CheckResult {
  const resolver = new NameResolver(modulePath, new StdlibStubResolver(), null,
    classification);
  const symbols = resolver.resolve(program);
  return TypeChecker.check(modulePath, symbols, resolver, program);
}
