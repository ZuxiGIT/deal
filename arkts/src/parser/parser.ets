// Parser and AST — port of deal.deal.parser and deal.deal.ast.
//
// Contract to replicate:
// - directive anchoring (claimAnchoredAt): declaration directives bind to the
//   next non-comment token; unclaimed/unanchored events get placement
//   diagnostics;
// - FileDirectiveEvaluator argument validation (E1045);
// - exact AST node shapes and spans (the checker and emitter read them
//   directly).

export interface Span {
  file: string;
  line: number;
  column: number;
  endLine: number;
  endColumn: number;
}

export interface ProgramNode {
  statements: Object[];
}

export interface ParseResult {
  program: ProgramNode | null;
  diagnostics: Object[];
}

export function parse(tokens: Object[], file: string): ParseResult {
  throw new Error('Parser not implemented — phase 2 of arkts/MILESTONE.md; tokens=' + tokens.length + ' file=' + file);
}
