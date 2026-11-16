// Type checker — port of deal.deal.checker.
//
// Contract to replicate: name resolution, module resolution, null narrowing,
// return analysis and the exact E1xxx semantic diagnostics with source ranges.
// The JS emitter only consumes checked projects; no AST fallback.

export interface CheckResult {
  program: Object;
  diagnostics: Object[];
}

export function check(program: Object): CheckResult {
  throw new Error('TypeChecker not implemented — phase 3 of arkts/MILESTONE.md');
}
