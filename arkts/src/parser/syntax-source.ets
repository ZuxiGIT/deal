// A syntax-only parse of supplied text. Projection is deliberately restricted
// to actual top-level variable initializer occurrences from this parse.
import { ExpressionNode } from '../ast/nodes';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { Lexer } from '../lexer/lexer';
import { Parser, ParseResult } from './parser';

export class SyntaxSource {
  readonly parsed: ParseResult;
  private readonly source: string;
  private readonly syntaxDiagnostics: CompilerDiagnostic[];

  private constructor(source: string, file: string) {
    this.source = source;
    const lexed = new Lexer(source, file, false, true).tokenize();
    this.parsed = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse();
    this.syntaxDiagnostics = lexed.diagnostics.concat(this.parsed.diagnostics);
  }

  static parse(source: string, file: string): SyntaxSource {
    return new SyntaxSource(source, file);
  }

  diagnostics(): CompilerDiagnostic[] {
    return this.syntaxDiagnostics.slice();
  }

  initializerSource(initializer: ExpressionNode): string {
    if (this.syntaxDiagnostics.length !== 0) {
      throw new Error('Initializer source requires a successful syntax parse');
    }
    const span = this.parsed.initializerEnvelope(initializer);
    if (span === undefined) throw new Error('Not an initializer occurrence with exact source geometry of this parse');
    const start = span.startScalarOffset;
    const end = span.endScalarOffset;
    if (!Number.isInteger(start) || !Number.isInteger(end) || start < 0 || end <= start
        || end > this.source.length) {
      throw new Error('Invalid initializer source envelope');
    }
    // Despite the historical offset field names these are UTF-16 code units.
    return this.source.substring(start, end);
  }
}
