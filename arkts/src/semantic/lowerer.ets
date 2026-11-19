// Lowerer entry — port of SemanticLowerer.lowerModuleFullProgram: the one
// full-program lowering per implementation module.

import { CheckedModuleInput } from './checked-input';
import { SemanticIdAllocator } from './ir/id-allocator';
import { ModuleLowerer } from './module-lowerer';
import { LoweredModuleUnit, ClassFactoryRegistry } from './ir/lowered-module-unit';
import { StructuredBodyTable, SemanticProfile } from './ir/module-tail';
import { ModuleId } from './ir/ids';

export class LoweringResult {
  readonly unit: LoweredModuleUnit | null;
  readonly table: StructuredBodyTable | null;
  readonly registry: ClassFactoryRegistry | null;
  readonly diagnostics: string[];

  constructor(unit: LoweredModuleUnit | null, table: StructuredBodyTable | null,
              registry: ClassFactoryRegistry | null, diagnostics: string[]) {
    this.unit = unit;
    this.table = table;
    this.registry = registry;
    this.diagnostics = diagnostics.slice();
  }

  hasErrors(): boolean {
    return this.diagnostics.length > 0;
  }
}

export function lowerModule(module: CheckedModuleInput, profile: SemanticProfile,
                            interfaceHash: string, capabilityRegistryHash: string,
                            allocator: SemanticIdAllocator): LoweringResult {
  const lowerer = new ModuleLowerer(module.moduleId, module.sourceId,
    module.checks as never, allocator, true, true, true, false, false, false,
    module.ast.span, true, true);
  lowerer.setModuleImports(module.imports);
  lowerer.setModuleExports(module.exports);
  try {
    lowerer.lowerModuleBody(module.ast.statements);
  } catch (error) {
    return new LoweringResult(null, null, null,
      [(error instanceof Error ? error.message : String(error))]);
  }
  const imports: ModuleId[] = [];
  for (let i = 0; i < module.imports.length; i++) {
    imports.push(module.imports[i].resolvedModuleId);
  }
  const unit = lowerer.buildUnit(imports, profile, interfaceHash, capabilityRegistryHash);
  return new LoweringResult(unit, lowerer.bodyTableOf(), unit.classFactories, []);
}
