import { TokenType } from '../ast/token-type';
import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import { ScalarSourceCursor } from '../source/scalar-cursor';
import { UiDiagnostic } from './diagnostic';
import { UiSpan } from './model';

export enum UiSyntaxTokenKind { ID, STRING, NUMBER, TEMPLATE, SYMBOL, EOF }

// Physical offsets are half-open UTF-16; the UI span uses JVM inclusive columns.
export class UiSyntaxToken {
  readonly kind: UiSyntaxTokenKind;
  readonly text: string;
  readonly raw: string;
  readonly start: number;
  readonly end: number;
  readonly span: UiSpan;

  constructor(kind: UiSyntaxTokenKind, text: string, raw: string, start: number,
              end: number, span: UiSpan) {
    this.kind = kind;
    this.text = text;
    this.raw = raw;
    this.start = start;
    this.end = end;
    this.span = span;
  }

  at(text: string): boolean {
    return (this.kind === UiSyntaxTokenKind.ID || this.kind === UiSyntaxTokenKind.SYMBOL)
      && this.text === text;
  }

  actual(): string {
    return this.kind === UiSyntaxTokenKind.EOF ? 'end of input' : this.text;
  }

  failure(code: string, message: string, expected: string = ''): UiDiagnostic {
    const span: UiSpan = this.span;
    return new UiDiagnostic(code, message, span.file, span.line, span.column,
      expected, this.actual(), span.endLine, span.endColumn);
  }
}

// An incomplete compiler prerequisite is not an authored syntax error.
export class UiSyntaxUnavailable extends Error {
  readonly span: UiSpan;

  constructor(message: string, span: UiSpan) {
    super(message);
    this.name = 'UiSyntaxUnavailable';
    this.span = span;
  }
}

// Isolated nonnumeric token boundary. No view admission or recovery. Numeric
// lexing/transport is not yet complete in the committed core, so refuse those
// inputs rather than silently accepting split or prefix-decoded literals.
export function lexUiSyntax(file: string, source: string): UiSyntaxToken[] {
  const lexed = new Lexer(source, file, false, true).tokenize();
  for (const diagnostic of lexed.diagnostics) {
    if (diagnostic.severity !== 'error') continue;
    const range = diagnostic.range;
    if (diagnostic.code === 'E1004' || diagnostic.code === 'E1003' || diagnostic.code === 'E1052') {
      throw new UiDiagnostic(diagnostic.code === 'E1004' ? 'UI1011' : 'UI1012',
        diagnostic.message, file, range.startLine, range.startColumn);
    }
    // The JVM UI drops some lexical damage. Do not publish that recovered stream.
    if (diagnostic.code === 'E1002') {
      throw new UiSyntaxUnavailable('Numeric syntax requires the complete core lexer',
        new UiSpan(file, range.startLine, range.startColumn));
    }
    throw new UiDiagnostic(diagnostic.code, diagnostic.message, file,
      range.startLine, range.startColumn, '', source.substring(range.startScalarOffset, range.endScalarOffset),
      range.endLine, Math.max(1, range.endColumn - 1));
  }
  const result: UiSyntaxToken[] = [];
  const cursor = new ScalarSourceCursor(source);
  for (const token of lexed.tokens) {
    const start: number = token.startScalarOffset;
    const gapStart: number = cursor.index();
    // Only compiler-owned gaps can contain root markers. A block comment is
    // one match, including any apparent line comment inside it.
    const gap: string = source.substring(gapStart, start);
    const comments = /\/\*[\s\S]*?\*\/|\/\/[^\r\n]*/g;
    let marker = comments.exec(gap);
    while (marker !== null) {
      if (marker[0].replace(/^[\x00-\x20]+|[\x00-\x20]+$/g, '') === '// @ui-root') {
        const offset: number = gapStart + marker.index;
        while (cursor.index() < offset) cursor.advance();
        const end: number = offset + marker[0].length;
        const line: number = cursor.line();
        const column: number = cursor.column();
        result.push(new UiSyntaxToken(UiSyntaxTokenKind.ID, '@ui-root', marker[0], offset, end,
          new UiSpan(file, line, column, line, column + marker[0].length - 1)));
      }
      marker = comments.exec(gap);
    }
    while (cursor.index() < start) cursor.advance();
    const line: number = cursor.line();
    const column: number = cursor.column();
    const end: number = token.endScalarOffset();
    while (cursor.index() < end) cursor.advance();
    const span = new UiSpan(file, line, column, cursor.line(), Math.max(1, cursor.column() - 1));
    const raw: string = source.substring(start, end);
    let kind: UiSyntaxTokenKind = UiSyntaxTokenKind.SYMBOL;
    let text: string = token.lexeme;
    if (token.type === TokenType.STRING_LITERAL) {
      kind = UiSyntaxTokenKind.STRING;
      text = Parser.unescapeString(text);
    } else if (token.type === TokenType.NUMBER_LITERAL || token.type === TokenType.REJECTED_BIGINT) {
      throw new UiSyntaxUnavailable('Numeric syntax requires the complete core lexer', span);
    } else if (token.type === TokenType.TEMPLATE_LITERAL) {
      kind = UiSyntaxTokenKind.TEMPLATE;
    } else if (token.type === TokenType.EOF) {
      kind = UiSyntaxTokenKind.EOF;
    } else if (/^[a-zA-Z_$]/.test(text)) {
      kind = UiSyntaxTokenKind.ID;
    }
    const previous: UiSyntaxToken | undefined = result.length > 0 ? result[result.length - 1] : undefined;
    if (previous !== undefined && previous.end === start && previous.kind === UiSyntaxTokenKind.SYMBOL
        && kind === UiSyntaxTokenKind.SYMBOL) {
      const spelling: string = previous.text + text;
      // The committed native lexer does not yet emit all JVM rejected
      // operators as single tokens. Join only adjacent punctuation tokens.
      if (['<<', '>>', '>>>', '**', '**=', '&&=', '||=', '??=', '&=', '|=',
          '<<=', '>>=', '>>>='].indexOf(spelling) >= 0) {
        result[result.length - 1] = new UiSyntaxToken(kind, spelling, previous.raw + raw,
          previous.start, end, new UiSpan(file, previous.span.line, previous.span.column, span.endLine, span.endColumn));
        continue;
      }
    }
    result.push(new UiSyntaxToken(kind, text, raw, start, end, span));
  }
  return result;
}
