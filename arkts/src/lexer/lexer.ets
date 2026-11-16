// Lexer — port of deal.deal.lexer.
//
// Contract to replicate (see deal/deal/lexer/Lexer.java):
// - Unicode scalar spans, line/column/offset in lockstep;
// - E1xxx lexical diagnostics with exact ranges;
// - compiler-directive comments: fixed-name D1–D3 run machine, the sole
//   declaration directive @jsonable, E1044 unknown-name recovery, and the
//   anchor-before-clear-before-emission declaration run;
// - the token stream carries no directives; LexResult exposes ordered
//   CompilerDirective events.

export interface Token {
  type: string;
  text: string;
  line: number;
  column: number;
  scalarLength: number;
  scalarOffset: number;
}

export interface CompilerDirective {
  eventIndex: number;
  name: string;
  rawArgument: string;
  trimmedArgument: string;
  declarationAnchorTokenIndex: number;
}

export interface CompilerDiagnostic {
  code: string;
  severity: string;
  message: string;
}

export interface LexResult {
  tokens: Token[];
  diagnostics: CompilerDiagnostic[];
  directiveEvents: CompilerDirective[];
}

export function tokenize(source: string, file: string): LexResult {
  throw new Error('Lexer not implemented — phase 2 of arkts/MILESTONE.md; source=' + source + ' file=' + file);
}
