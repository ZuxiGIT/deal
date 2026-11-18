import type { CanonicalModuleIdentity } from '../identity/identity';
import type { DealType } from '../types/types';
import type { ClassSymbol, FunctionSymbol } from './symbols';
import type { TypeNode } from '../ast/nodes';
export class ModuleNotFoundException extends Error {
    constructor(message: string) {
        super(message);
    }
}
export interface ModuleResolver {
    resolveModule(modulePath: string, importingModule: string, modulesInProgress: Set<string>): Map<string, DealType>;
    resolveModuleClassSymbols(modulePath: string, importingModule: string, modulesInProgress: Set<string>): Map<string, ClassSymbol>;
    resolveModuleFunctionSymbols(modulePath: string, importingModule: string, modulesInProgress: Set<string>): Map<string, FunctionSymbol>;
    resolveTypeNodeClassSymbolInModule(typeNode: TypeNode, modulePath: string, importingModule: string): ClassSymbol | null;
    resolveClassSymbol(className: string, modulePath: string, importingModule: string): ClassSymbol | null;
    resolveClassSymbolByIdentity(className: string, declaringModule: CanonicalModuleIdentity, importingModule: string): ClassSymbol | null;
    isFunctionExportedFromModule(declaringModule: CanonicalModuleIdentity, functionName: string, importingModule: string): boolean;
    resolveTypeNodeInModule(typeNode: TypeNode, modulePath: string, importingModule: string): DealType | null;
}
