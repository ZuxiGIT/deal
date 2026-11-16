// Compilation orchestrator — mirrors deal.module.CompilationOrchestrator for
// the js backend. The JVM pipeline is: ProjectLocator → Lexer → Parser →
// TypeChecker → SemanticLowerer/CheckedProjectBuilder → codegen.js emission →
// transactional publication. Until a phase lands, the entry reports the
// milestone gap and the parity harness fails cleanly.

import { CompileOptions } from './options';

export function compile(options: CompileOptions): number {
  console.error('DEAL_ARKTS not implemented: the js-backend port has no phases yet (see arkts/MILESTONE.md)');
  console.error('entry=' + options.entryPath);
  return 2;
}
