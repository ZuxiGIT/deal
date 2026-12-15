import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { Lexer } from '../lexer/lexer';
import { ParseResult, Parser } from '../parser/parser';
import { ModuleShapeValidator } from './module-shape';

// Shared parser-ready frontend stage. Each caller owns its import inventory,
// graph admission, and decision of when to stop on diagnostics.
export function parseSuppliedSource(source: string, file: string,
                                    diagnostics: CompilerDiagnostic[]): ParseResult {
  const lexed = new Lexer(source, file, false, true).tokenize();
  const parsed = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse();
  diagnostics.push(...lexed.diagnostics, ...parsed.diagnostics);
  const declaration = file.endsWith('.d.deal');
  diagnostics.push(...ModuleShapeValidator.validate(parsed.program, declaration));
  if (declaration) {
    diagnostics.push(...ModuleShapeValidator.validateDeclarationFile(parsed.program));
  }
  return parsed;
}
