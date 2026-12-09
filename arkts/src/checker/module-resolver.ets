// ModuleResolver — port of deal.checker.ModuleResolver: the import-resolution
// seam the type checker delegates to. The production implementation lives in
// the module system; this milestone's checker phase keeps the identity-keyed
// surface for cross-module class resolution.

import { CanonicalModuleIdentity } from '../identity/identity';
import { DealType } from '../types/types';
import { ClassSymbol, FunctionSymbol } from './symbols';
import { TypeNode } from '../ast/nodes';

// Shape validation has no supplied declarations and must never consult a module.
export class ClosedModuleResolver implements ModuleResolver {
  resolveModule(modulePath: string, importingModule: string,
                modulesInProgress: Set<string>): Map<string, DealType> {
    throw new ModuleNotFoundException("No supplied declaration for '" + modulePath + "'");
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

  resolveClassSymbol(className: string, modulePath: string, importingModule: string): ClassSymbol | null {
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

  resolveTypeNodeInModule(typeNode: TypeNode, modulePath: string, importingModule: string): DealType | null {
    return null;
  }
}

export class ModuleNotFoundException extends Error {
  constructor(message: string) {
    super(message);
  }
}

export interface ModuleResolver {
  resolveModule(modulePath: string, importingModule: string,
                modulesInProgress: Set<string>): Map<string, DealType>;
  resolveModuleClassSymbols(modulePath: string, importingModule: string,
                            modulesInProgress: Set<string>): Map<string, ClassSymbol>;
  resolveModuleFunctionSymbols(modulePath: string, importingModule: string,
                               modulesInProgress: Set<string>): Map<string, FunctionSymbol>;
  resolveTypeNodeClassSymbolInModule(typeNode: TypeNode, modulePath: string,
                                     importingModule: string): ClassSymbol | null;
  resolveClassSymbol(className: string, modulePath: string,
                     importingModule: string): ClassSymbol | null;
  resolveClassSymbolByIdentity(className: string, declaringModule: CanonicalModuleIdentity,
                               importingModule: string): ClassSymbol | null;
  isFunctionExportedFromModule(declaringModule: CanonicalModuleIdentity, functionName: string,
                               importingModule: string): boolean;
  resolveTypeNodeInModule(typeNode: TypeNode, modulePath: string,
                          importingModule: string): DealType | null;
}
