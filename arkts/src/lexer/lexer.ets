// Lexer — port of deal.deal.lexer.Lexer.
//
// Tokenizes DEAL source text: keywords, identifiers, literals (null, boolean,
// integer, number, string, template), operators, punctuation, comments and
// whitespace. Emits E1xxx lexical diagnostics and recovers to continue.
// Recognizes compiler directive comments (// @jsonable) and emits structured
// CompilerDirective events with the D1–D3 run machine (E1044 is the only
// directive diagnostic). Position tracking is owned by ScalarSourceCursor;
// the UTF-16 pos index stays in lockstep for lexeme extraction only.

import { TokenType } from '../ast/token-type';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticCode } from '../diagnostics/diagnostic-code';
import { DiagnosticFacts } from '../diagnostics/diagnostic-facts';
import { DiagnosticNote, DiagnosticRange, RangeOrigin } from '../diagnostics/range';
import { ScalarCursorMark, ScalarSourceCursor } from '../source/scalar-cursor';
import { CompilerDirective, DirectiveName } from './compiler-directive';
import { LexResult } from './lex-result';
import { ScanStatus, TemplateDelimiter, TemplateScan, TemplateScanner } from './template-scanner';
import { Token } from './token';

export class StringTokenScan {
  readonly token: Token;
  readonly firstError: CompilerDiagnostic | null;

  constructor(token: Token, firstError: CompilerDiagnostic | null) {
    this.token = token;
    this.firstError = firstError;
  }
}

// A source envelope, not a Token accepted by Parser. Offsets are half-open
// UTF-16 indices; lexeme retains the lexer spelling (for templates, the body).
export class SyntaxTokenEnvelope {
  readonly type: TokenType;
  readonly lexeme: string;
  readonly line: number;
  readonly column: number;
  readonly start: number;
  readonly end: number;

  constructor(token: Token) {
    this.type = token.type;
    this.lexeme = token.lexeme;
    this.line = token.line;
    this.column = token.column;
    this.start = token.startScalarOffset;
    this.end = token.endScalarOffset();
  }
}

export class SyntaxLexResult {
  readonly envelopes: SyntaxTokenEnvelope[];
  readonly diagnostics: CompilerDiagnostic[];

  constructor(envelopes: SyntaxTokenEnvelope[], diagnostics: CompilerDiagnostic[]) {
    this.envelopes = envelopes;
    this.diagnostics = diagnostics;
  }
}

export class Lexer {
  private static readonly KEYWORDS: Map<string, TokenType> = Lexer.buildKeywords();
  private static readonly FIXED_NAMES: DirectiveName[] = [DirectiveName.JSONABLE];

  private static buildKeywords(): Map<string, TokenType> {
    const m = new Map<string, TokenType>();
    m.set('let', TokenType.LET);
    m.set('const', TokenType.CONST);
    m.set('class', TokenType.CLASS);
    m.set('function', TokenType.FUNCTION);
    m.set('async', TokenType.ASYNC);
    m.set('await', TokenType.AWAIT);
    m.set('return', TokenType.RETURN);
    m.set('if', TokenType.IF);
    m.set('else', TokenType.ELSE);
    m.set('while', TokenType.WHILE);
    m.set('for', TokenType.FOR);
    m.set('of', TokenType.OF);
    m.set('break', TokenType.BREAK);
    m.set('continue', TokenType.CONTINUE);
    m.set('null', TokenType.NULL);
    m.set('true', TokenType.TRUE);
    m.set('false', TokenType.FALSE);
    m.set('import', TokenType.IMPORT);
    m.set('export', TokenType.EXPORT);
    m.set('from', TokenType.FROM);
    m.set('delete', TokenType.DELETE);
    m.set('try', TokenType.TRY);
    m.set('catch', TokenType.CATCH);
    m.set('throw', TokenType.THROW);
    m.set('as', TokenType.AS);
    m.set('typeof', TokenType.TYPEOF);
    m.set('instanceof', TokenType.INSTANCEOF);
    return m;
  }

  private readonly source: string;
  private readonly file: string;
  private readonly cursor: ScalarSourceCursor;
  private readonly recognizeDirectives: boolean;
  private readonly v16Syntax: boolean;
  private readonly diagnostics: CompilerDiagnostic[] = [];
  private readonly directiveEvents: CompilerDirective[] = [];
  private readonly pendingDeclarationRun: number[] = [];
  private nonCommentTokenCount: number = 0;
  private pos: number = 0;
  private tokenStartLine: number = 0;
  private tokenStartCol: number = 0;
  private tokenStartScalarOffset: number = 0;

  constructor(source: string, file: string, recognizeDirectives: boolean = true,
              v16Syntax: boolean = false) {
    this.source = source;
    this.file = file;
    this.cursor = new ScalarSourceCursor(source);
    this.recognizeDirectives = recognizeDirectives;
    this.v16Syntax = v16Syntax;
  }

  // =========================================================================
  // Public API
  // =========================================================================

  // Scan only the quoted token at an existing position in the same source.
  // Consumers with a separate grammar need neither a second escape scanner
  // nor a synthetic source prefix to recover its physical range.
  static scanString(source: string, file: string, start: ScalarCursorMark): StringTokenScan {
    const lexer = new Lexer(source, file, false, true);
    lexer.resetCursor(start);
    const quote = lexer.cursor.peekScalar();
    if (quote !== 0x22 && quote !== 0x27) {
      throw new Error('Expected a string token start');
    }
    lexer.tokenStartLine = start.line;
    lexer.tokenStartCol = start.column;
    lexer.tokenStartScalarOffset = start.scalarOffset;
    const token = lexer.readString();
    return new StringTokenScan(token,
      lexer.diagnostics.length === 0 ? null : lexer.diagnostics[0]);
  }

  // Lexical prerequisite only. The complete number grammar is intentionally
  // unavailable through tokenize() on a caller-constructed Lexer until the
  // native numeric conversion contract is established. Templates stay opaque,
  // as in ordinary lexing; embedded expressions require their own parse.
  static scanSyntax(source: string, file: string): SyntaxLexResult {
    const lexer: Lexer = new Lexer(source, file, false, true);
    const result: LexResult = lexer.readTokens(true);
    const envelopes: SyntaxTokenEnvelope[] = [];
    for (const token of result.tokens) {
      envelopes.push(new SyntaxTokenEnvelope(token));
    }
    return new SyntaxLexResult(envelopes, result.diagnostics);
  }

  tokenize(): LexResult {
    return this.readTokens(false);
  }

  private readTokens(syntaxNumbers: boolean): LexResult {
    const tokens: Token[] = [];
    while (this.pos < this.source.length) {
      const token = this.nextToken(tokens.length, syntaxNumbers);
      if (token !== null) {
        tokens.push(token);
      }
    }
    // Emit the EOF token at the current position: the final cursor position
    // with zero scalar length. EOF performs no anchoring transition (D3):
    // leftover events stay in directiveEvents as unanchored records.
    const eof = new Token(TokenType.EOF, '', this.cursor.line(), this.cursor.column(), 0,
      this.cursor.scalarOffset(), 0);
    tokens.push(eof);
    return new LexResult(tokens, this.diagnostics.slice(), this.directiveEvents.slice());
  }

  // =========================================================================
  // Token dispatch
  // =========================================================================

  private nextToken(nextTokenIndex: number, syntaxNumbers: boolean): Token | null {
    this.skipWhitespaceAndComments();
    if (this.pos >= this.source.length) {
      return null;
    }

    this.tokenStartLine = this.cursor.line();
    this.tokenStartCol = this.cursor.column();
    this.tokenStartScalarOffset = this.cursor.scalarOffset();

    const c = this.source.charCodeAt(this.pos);

    let token: Token | null;
    if (Lexer.isDigit(c) || (c === 0x2E && this.pos + 1 < this.source.length
        && Lexer.isDigit(this.source.charCodeAt(this.pos + 1)))) {
      token = syntaxNumbers ? this.readSyntaxNumber() : this.readNumber();
    } else if (c === 0x22 || c === 0x27) {
      token = this.readString();
    } else if (Lexer.isIdentifierStart(c)) {
      token = this.readIdentifierOrKeyword();
    } else {
      token = this.readOperatorOrPunctuation();
    }

    if (token !== null) {
      // D3: anchor before clear before token emission.
      if (this.pendingDeclarationRun.length > 0) {
        for (let i: number = 0; i < this.pendingDeclarationRun.length; i++) {
          const eventIndex = this.pendingDeclarationRun[i];
          this.directiveEvents[eventIndex] =
            this.directiveEvents[eventIndex].withDeclarationAnchor(nextTokenIndex);
        }
        this.pendingDeclarationRun.length = 0;
      }
      this.nonCommentTokenCount++;
    }
    return token;
  }

  // =========================================================================
  // Whitespace and comments
  // =========================================================================

  private skipWhitespaceAndComments(): void {
    while (this.pos < this.source.length) {
      const c = this.source.charCodeAt(this.pos);

      // Whitespace (non-newline)
      if (c === 0x20 || c === 0x09) {
        this.bump();
        continue;
      }

      // Line terminators
      if (c === 0x0A) {
        this.newline();
        continue;
      }
      if (c === 0x0D) {
        this.newline();
        if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x0A) {
          this.skipCrlfLf();
        }
        continue;
      }

      // Line comment //
      if (c === 0x2F && this.pos + 1 < this.source.length && this.source.charCodeAt(this.pos + 1) === 0x2F) {
        this.skipLineComment();
        continue;
      }

      // Block comment /* */
      if (c === 0x2F && this.pos + 1 < this.source.length && this.source.charCodeAt(this.pos + 1) === 0x2A) {
        this.skipBlockComment();
        continue;
      }

      break;
    }
  }

  private skipLineComment(): void {
    const commentStart = this.cursor.mark();
    this.bump(); // first /
    this.bump(); // second /

    if (this.recognizeDirectives) {
      this.scanDirectiveBody(commentStart);
    }

    // Consume the rest of the line up to the terminator.
    while (this.pos < this.source.length) {
      const c = this.source.charCodeAt(this.pos);
      if (c === 0x0A) {
        this.newline();
        return;
      }
      if (c === 0x0D) {
        this.newline();
        if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x0A) {
          this.skipCrlfLf();
        }
        return;
      }
      this.bump();
    }
  }

  private scanDirectiveBody(commentStart: ScalarCursorMark): void {
    // Optional horizontal whitespace between // and '@'.
    let scalar = this.cursor.peekScalar();
    while (scalar === 0x20 || scalar === 0x09) {
      this.advanceCursor();
      scalar = this.cursor.peekScalar();
    }

    // Must start with '@' to be a directive; an ordinary comment clears the
    // run without anchoring (D3).
    if (this.cursor.peekScalar() !== 0x40) {
      this.pendingDeclarationRun.length = 0;
      return;
    }

    const atMark = this.cursor.mark();
    this.advanceCursor(); // '@'
    const nameStartMark = this.cursor.mark();

    // D2 step 2: the five fixed alternatives in the fixed order.
    let matched: DirectiveName | null = null;
    for (let i: number = 0; i < Lexer.FIXED_NAMES.length; i++) {
      const candidate = Lexer.FIXED_NAMES[i];
      if (this.tryMatchLiteral(candidate.text)) {
        matched = candidate;
        break;
      }
    }

    if (matched !== null) {
      const nameEndMark = this.cursor.mark();

      // Raw argument: every remaining pre-terminator scalar.
      let raw = '';
      while (true) {
        const s = this.cursor.peekScalar();
        if (s < 0 || s === 0x0A || s === 0x0D) {
          break;
        }
        raw += String.fromCodePoint(s);
        this.advanceCursor();
      }

      const sourceRange = this.rangeBetween(commentStart, this.cursor.mark());
      const nameRange = this.rangeBetween(nameStartMark, nameEndMark);
      const event = new CompilerDirective(this.directiveEvents.length, matched, raw,
        Lexer.trimHorizontal(raw), sourceRange, nameRange,
        this.nonCommentTokenCount, null);
      this.addDirectiveEvent(event);
      // D3: a file directive clears the run without anchoring it; a
      // declaration directive starts or extends it.
      if (matched.isDeclarationDirective()) {
        this.pendingDeclarationRun.push(event.eventIndex);
      } else {
        this.pendingDeclarationRun.length = 0;
      }
      return;
    }

    // No fixed alternative matches from the first character after '@'.
    const first = this.cursor.peekScalar();
    if (first >= 0 && Lexer.isAsciiLetter(first)) {
      // D2 step 3: unknown-name recovery — the maximal [A-Za-z][A-Za-z0-9-]*
      // run for E1044.
      while (true) {
        const s = this.cursor.peekScalar();
        if (!(Lexer.isAsciiLetter(s) || (s >= 0x30 && s <= 0x39) || s === 0x2D)) {
          break;
        }
        this.advanceCursor();
      }
      const nameEndMark = this.cursor.mark();
      const complete = this.completeCommentRangeFrom(commentStart);
      const nameRange = this.rangeBetween(nameStartMark, nameEndMark);
      this.errorWithNote(DiagnosticCode.E1044, 'Unrecognized compiler directive',
        nameRange, complete);
      const event = new CompilerDirective(this.directiveEvents.length, null, '', '',
        complete, nameRange, this.nonCommentTokenCount, null);
      this.addDirectiveEvent(event);
      this.pendingDeclarationRun.length = 0;
      return;
    }

    // D2 step 4: punctuation/empty form — E1044 over '@' plus the maximal
    // adjacent run of scalars that are not space, tab, line terminator or EOF.
    while (true) {
      const s = this.cursor.peekScalar();
      if (s < 0 || s === 0x20 || s === 0x09 || s === 0x0A || s === 0x0D) {
        break;
      }
      this.advanceCursor();
    }
    const runEndMark = this.cursor.mark();
    const complete = this.completeCommentRangeFrom(commentStart);
    const runRange = this.rangeBetween(atMark, runEndMark);
    this.errorWithNote(DiagnosticCode.E1044, 'Unrecognized compiler directive',
      runRange, complete);
    const event = new CompilerDirective(this.directiveEvents.length, null, '', '',
      complete, runRange, this.nonCommentTokenCount, null);
    this.addDirectiveEvent(event);
    this.pendingDeclarationRun.length = 0;
  }

  private addDirectiveEvent(event: CompilerDirective): void {
    this.directiveEvents.push(event);
  }

  private tryMatchLiteral(literal: string): boolean {
    const mark = this.cursor.mark();
    let matchedAll = true;
    for (let i: number = 0; i < literal.length; i++) {
      if (this.cursor.peekScalar() !== literal.charCodeAt(i)) {
        matchedAll = false;
        break;
      }
      this.advanceCursor();
    }
    if (!matchedAll) {
      this.resetCursor(mark);
      return false;
    }
    return true;
  }

  private completeCommentRangeFrom(commentStart: ScalarCursorMark): DiagnosticRange {
    const current = this.cursor.mark();
    this.resetCursor(commentStart);
    let s = this.cursor.peekScalar();
    while (s >= 0 && s !== 0x0A && s !== 0x0D) {
      this.advanceCursor();
      s = this.cursor.peekScalar();
    }
    const range = this.rangeBetween(commentStart, this.cursor.mark());
    this.resetCursor(current);
    return range;
  }

  private rangeBetween(start: ScalarCursorMark, end: ScalarCursorMark): DiagnosticRange {
    const startOffset = start.scalarOffset;
    const endOffset = end.scalarOffset;
    return new DiagnosticRange(this.file, start.line, start.column,
      end.line, end.column, startOffset, endOffset,
      endOffset - startOffset, RangeOrigin.SOURCE);
  }

  private static trimHorizontal(raw: string): string {
    let start = 0;
    let end = raw.length;
    while (start < end) {
      const c = raw.charCodeAt(start);
      if (c !== 0x20 && c !== 0x09) {
        break;
      }
      start++;
    }
    while (end > start) {
      const c = raw.charCodeAt(end - 1);
      if (c !== 0x20 && c !== 0x09) {
        break;
      }
      end--;
    }
    return raw.substring(start, end);
  }

  private static isAsciiLetter(scalar: number): boolean {
    return (scalar >= 'a'.charCodeAt(0) && scalar <= 'z'.charCodeAt(0))
      || (scalar >= 'A'.charCodeAt(0) && scalar <= 'Z'.charCodeAt(0));
  }

  private skipBlockComment(): void {
    const startLine: number = this.cursor.line();
    const startCol: number = this.cursor.column();
    const startOffset: number = this.cursor.scalarOffset();
    const openerStart = this.cursor.mark();
    this.bump(); // first /
    this.bump(); // *
    const opener = this.rangeBetween(openerStart, this.cursor.mark());

    // D3: an ordinary (block) comment clears the run without anchoring.
    this.pendingDeclarationRun.length = 0;

    while (this.pos < this.source.length) {
      const c = this.source.charCodeAt(this.pos);

      // Check for closing */
      if (c === 0x2A) {
        this.bump(); // *
        if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x2F) {
          this.bump(); // /
          return;
        }
        continue;
      }

      if (c === 0x0A) {
        this.newline();
      } else if (c === 0x0D) {
        this.newline();
        if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x0A) {
          this.skipCrlfLf();
        }
      } else {
        this.bump();
      }
    }

    // Unterminated block comment: comment start through EOF (D5).
    this.literalError(DiagnosticCode.E1004, 'Unterminated multi-line comment',
      this.rangeFromStart(startLine, startCol, startOffset), 'syntax.unterminated-comment',
      '*/', 'end of input', opener);
  }

  // =========================================================================
  // Number literals
  // =========================================================================

  // V1.6 keeps raw spelling even on rejected tokens. Diagnose the first
  // offending component without changing token boundaries for recovery.
  private readSyntaxNumber(): Token {
    const startPos: number = this.pos;
    if (this.source.charCodeAt(this.pos) === 0x30 && this.pos + 1 < this.source.length) {
      const prefix: number = this.source.charCodeAt(this.pos + 1);
      const radix: number = prefix === 0x78 || prefix === 0x58 ? 16
        : prefix === 0x62 || prefix === 0x42 ? 2 : prefix === 0x6F || prefix === 0x4F ? 8 : 0;
      if (radix !== 0) {
        return this.readRadixNumber(startPos, radix);
      }
    }

    let rejected: DiagnosticRange | null = null;
    if (this.source.charCodeAt(this.pos) !== 0x2E) {
      const firstDigit: DiagnosticRange = this.currentComponentRange();
      rejected = this.readNumberDigits(10);
      if (this.pos - startPos > 1 && this.source.charCodeAt(startPos) === 0x30) {
        this.numberError('Leading-zero decimal literals are not supported', firstDigit,
          'syntax.number.leading-zero', 'lex.number.integer', 'decimal integer without a leading zero');
      }
    }
    const hasDot: boolean = this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x2E;
    if (hasDot) {
      this.bump();
      if (this.pos < this.source.length) {
        const next: number = this.source.charCodeAt(this.pos);
        if (Lexer.isDigit(next) || next === 0x5F) {
          const fraction: DiagnosticRange | null = this.readNumberDigits(10);
          if (rejected === null) { rejected = fraction; }
        }
      }
    }
    if (hasDot && this.pos + 1 < this.source.length && this.source.charCodeAt(this.pos) === 0x2E
        && Lexer.isDigit(this.source.charCodeAt(this.pos + 1)) && this.source.charCodeAt(this.pos - 1) !== 0x2E) {
      this.numberError('Malformed number literal: multiple decimal points', this.currentComponentRange(),
        'syntax.number.decimal-point', 'lex.number.fraction', 'one decimal point per literal');
    }
    const next: number = this.source.charCodeAt(this.pos);
    const hasExponent: boolean = next === 0x65 || next === 0x45;
    if (hasExponent) {
      this.bump();
      const sign: number = this.source.charCodeAt(this.pos);
      if (sign === 0x2B || sign === 0x2D) { this.bump(); }
      const exponent: DiagnosticRange | null = this.readNumberDigits(10);
      if (exponent !== null) {
        this.numberError('Malformed number literal: exponent without digits or invalid separators', exponent,
          'syntax.number.exponent', 'lex.number.exponent', 'decimal exponent digits; separators only between digits');
      }
    }
    if (rejected === null && !hasDot && !hasExponent && this.consumeBigIntSuffix()) {
      return this.makeToken(TokenType.REJECTED_BIGINT, this.source.substring(startPos, this.pos));
    }
    rejected = this.consumeNumberSuffix(rejected);
    if (rejected !== null) {
      this.numberError('Malformed number literal: invalid digits or separators', rejected,
        'syntax.number.component', 'lex.number', 'decimal digits; separators only between digits; no identifier suffix');
    }
    return this.makeToken(TokenType.NUMBER_LITERAL, this.source.substring(startPos, this.pos));
  }

  private readNumber(): Token {
    if (this.v16Syntax && this.source.charCodeAt(this.pos) === 0x30
        && this.pos + 1 < this.source.length) {
      const prefix: number = this.source.charCodeAt(this.pos + 1);
      if (prefix === 0x78 || prefix === 0x58) {
        return this.readRadixNumber(this.pos, 16);
      }
      // Binary is the only additional executable radix; octal literals and
      // decimal separators remain outside this admission.
      if (prefix === 0x62 || prefix === 0x42) {
        return this.readRadixNumber(this.pos, 2);
      }
    }
    const startPos: number = this.pos;
    const firstDigit = this.currentComponentRange();
    let hasDot = false;
    let hasExponent = false;

    // Integer part (optional if starts with dot)
    while (this.pos < this.source.length && Lexer.isDigit(this.source.charCodeAt(this.pos))) {
      this.bump();
    }

    if (this.pos - startPos > 1 && this.source.charCodeAt(startPos) === 0x30) {
      if (this.v16Syntax) {
        this.numberError('Leading-zero decimal literals are not supported', firstDigit,
          'syntax.number.leading-zero', 'lex.number.integer',
          'decimal integer without a leading zero');
      } else {
        this.error(DiagnosticCode.E1002,
          'Leading-zero decimal literals are not supported',
          this.tokenStartRange());
      }
    }

    // Fractional part: '.' followed by digits or a malformed separator.
    if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x2E) {
      if (this.pos + 1 < this.source.length
          && (Lexer.isDigit(this.source.charCodeAt(this.pos + 1))
            || this.v16Syntax && this.source.charCodeAt(this.pos + 1) === 0x5F)) {
        if (hasDot) {
          this.error(DiagnosticCode.E1002,
            'Malformed number literal: multiple decimal points',
            this.tokenStartRange());
          const lexeme = this.source.substring(startPos, this.pos);
          return this.makeToken(TokenType.NUMBER_LITERAL, lexeme);
        }
        hasDot = true;
        this.bump(); // '.'
        if (this.v16Syntax && this.pos < this.source.length
            && this.source.charCodeAt(this.pos) === 0x5F) {
          const rejected = this.currentComponentRange();
          while (this.pos < this.source.length
              && Lexer.isIdentifierPart(this.source.charCodeAt(this.pos))) { this.bump(); }
          this.numberError('Malformed number literal: invalid digits or separators', rejected);
          return this.makeToken(TokenType.NUMBER_LITERAL, this.source.substring(startPos, this.pos));
        }
        while (this.pos < this.source.length && Lexer.isDigit(this.source.charCodeAt(this.pos))) {
          this.bump();
        }
      }
    }

    // A second dot followed by digits (e.g. "1.2.3").
    if (hasDot && this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x2E
        && this.pos + 1 < this.source.length && Lexer.isDigit(this.source.charCodeAt(this.pos + 1))) {
      this.error(DiagnosticCode.E1002,
        'Malformed number literal: multiple decimal points',
        this.tokenStartRange());
    }

    // Exponent part
    if (this.pos < this.source.length
        && (this.source.charCodeAt(this.pos) === 0x65 || this.source.charCodeAt(this.pos) === 0x45)) {
      let lookahead: number = this.pos + 1;
      if (lookahead < this.source.length) {
        const nc = this.source.charCodeAt(lookahead);
        if (nc === 0x2B || nc === 0x2D) {
          lookahead++;
        }
        if (lookahead < this.source.length && Lexer.isDigit(this.source.charCodeAt(lookahead))) {
          hasExponent = true;
          this.bump(); // 'e' or 'E'
          if (this.pos < this.source.length
              && (this.source.charCodeAt(this.pos) === 0x2B || this.source.charCodeAt(this.pos) === 0x2D)) {
            this.bump(); // sign
          }
          while (this.pos < this.source.length && Lexer.isDigit(this.source.charCodeAt(this.pos))) {
            this.bump();
          }
        } else if (hasDot) {
          hasExponent = true;
          this.bump(); // 'e' or 'E'
          if (this.pos < this.source.length
              && (this.source.charCodeAt(this.pos) === 0x2B || this.source.charCodeAt(this.pos) === 0x2D)) {
            this.bump(); // sign
          }
          this.error(DiagnosticCode.E1002,
            'Malformed number literal: exponent without digits',
            this.tokenStartRange());
        }
      } else if (hasDot) {
        hasExponent = true;
        this.bump();
        this.error(DiagnosticCode.E1002,
          'Malformed number literal: exponent without digits',
          this.tokenStartRange());
      }
    }

    const lexeme = this.source.substring(startPos, this.pos);
    return this.makeToken(TokenType.NUMBER_LITERAL, lexeme);
  }

  // The canonical radix scanner retains malformed suffixes in the same token
  // and anchors its note at the first rejected component, including EOF.
  private readRadixNumber(startPos: number, radix: number): Token {
    this.bump(); // '0'
    this.bump(); // radix prefix
    let rejected: DiagnosticRange | null = this.readNumberDigits(radix);
    if (rejected === null && this.consumeBigIntSuffix()) {
      return this.makeToken(TokenType.REJECTED_BIGINT, this.source.substring(startPos, this.pos));
    }
    rejected = this.consumeNumberSuffix(rejected);
    if (rejected !== null) {
      this.numberError('Malformed number literal: invalid radix digits or separators', rejected,
        'syntax.number.radix', 'lex.number.radix', 'base-' + radix + ' digits; separators only between digits');
    }
    return this.makeToken(TokenType.NUMBER_LITERAL, this.source.substring(startPos, this.pos));
  }

  // Return the first rejected component, or null for a valid digit sequence.
  private readNumberDigits(radix: number): DiagnosticRange | null {
    let previousDigit: boolean = false;
    let rejected: DiagnosticRange | null = null;
    while (this.pos < this.source.length) {
      const c: number = this.source.charCodeAt(this.pos);
      if (Lexer.isNumberDigit(c, radix)) {
        previousDigit = true;
      } else if (c === 0x5F) {
        if (rejected === null && !(previousDigit && this.pos + 1 < this.source.length
            && Lexer.isNumberDigit(this.source.charCodeAt(this.pos + 1), radix))) {
          rejected = this.currentComponentRange();
        }
        previousDigit = false;
      } else {
        break;
      }
      this.bump();
    }
    if (!previousDigit && rejected === null) { rejected = this.currentComponentRange(); }
    return rejected;
  }

  private consumeBigIntSuffix(): boolean {
    if (this.pos >= this.source.length || this.source.charCodeAt(this.pos) !== 0x6E
        || this.pos + 1 < this.source.length && Lexer.isIdentifierPart(this.source.charCodeAt(this.pos + 1))) {
      return false;
    }
    this.bump();
    return true;
  }

  private consumeNumberSuffix(rejected: DiagnosticRange | null): DiagnosticRange | null {
    if (this.pos < this.source.length && Lexer.isIdentifierPart(this.source.charCodeAt(this.pos))) {
      if (rejected === null) { rejected = this.currentComponentRange(); }
      while (this.pos < this.source.length && Lexer.isIdentifierPart(this.source.charCodeAt(this.pos))) {
        this.bump();
      }
    }
    return rejected;
  }

  private static isNumberDigit(c: number, radix: number): boolean {
    const digit: number = Lexer.isDigit(c) ? c - 0x30
      : c >= 0x61 && c <= 0x66 ? c - 0x61 + 10 : c >= 0x41 && c <= 0x46 ? c - 0x41 + 10 : -1;
    return digit >= 0 && digit < radix;
  }

  // =========================================================================
  // String literals
  // =========================================================================

  private readString(): Token {
    const startPos: number = this.pos;
    const quote = this.source.charCodeAt(this.pos);
    const openerStart = this.cursor.mark();
    this.bump(); // opening quote
    const opener = this.rangeBetween(openerStart, this.cursor.mark());

    while (this.pos < this.source.length) {
      const c = this.source.charCodeAt(this.pos);

      if (c === 0x0A) {
        this.literalError(DiagnosticCode.E1003, 'Unterminated string literal: missing closing ' + String.fromCharCode(quote),
          this.tokenStartRange(), 'syntax.unterminated-string', String.fromCharCode(quote),
          'line break', opener);
        const lexeme = this.source.substring(startPos, this.pos);
        this.newline();
        return this.makeToken(TokenType.STRING_LITERAL, lexeme);
      }
      if (c === 0x0D) {
        this.literalError(DiagnosticCode.E1003, 'Unterminated string literal: missing closing ' + String.fromCharCode(quote),
          this.tokenStartRange(), 'syntax.unterminated-string', String.fromCharCode(quote),
          'line break', opener);
        const lexeme = this.source.substring(startPos, this.pos);
        this.newline();
        if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x0A) {
          this.skipCrlfLf();
        }
        return this.makeToken(TokenType.STRING_LITERAL, lexeme);
      }

      if (c === 0x5C) {
        this.bump(); // backslash
        if (this.pos >= this.source.length) {
          this.literalError(DiagnosticCode.E1003, 'Unterminated string literal: escape at end of file',
            this.tokenStartRange(), 'syntax.unterminated-string-escape', 'escape component',
            'end of input', opener);
          const lexeme = this.source.substring(startPos, this.pos);
          return this.makeToken(TokenType.STRING_LITERAL, lexeme);
        }
        const escaped = this.source.charCodeAt(this.pos);
        if (!TemplateScanner.validStringEscape(this.source, this.pos)) {
          if (this.v16Syntax) {
            let hex: string = escaped.toString(16).toUpperCase();
            while (hex.length < 4) { hex = '0' + hex; }
            this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1052,
              'Unsupported string escape: \\' + String.fromCharCode(escaped), this.tokenStartRange())
              .withFacts(new DiagnosticFacts('syntax.invalid-string-escape', 'lex.string',
                'admitted character, hexadecimal-unit, Unicode or line-continuation escape',
                'UTF-16 unit U+' + hex,
                ['Choose the intended admitted escape spelling; no replacement character is inferred.']))
              .withNote('String literal opened here', opener)
              .withNote('Rejected escape component starts here',
                this.singleScalarRange(this.cursor.line(), this.cursor.column(),
                  this.cursor.scalarOffset())));
          } else {
            this.error(DiagnosticCode.E1052,
              'Unsupported string escape: \\' + String.fromCharCode(escaped),
              this.tokenStartRange());
          }
        }
        this.bump(); // the escaped character, including a continued line
        if (escaped === 0x0D && this.pos < this.source.length
            && this.source.charCodeAt(this.pos) === 0x0A) {
          this.skipCrlfLf();
        }
      } else if (c === quote) {
        this.bump(); // closing quote
        const lexeme = this.source.substring(startPos, this.pos);
        return this.makeToken(TokenType.STRING_LITERAL, lexeme);
      } else {
        this.bump();
      }
    }

    // Reached EOF without closing quote
    this.literalError(DiagnosticCode.E1003, 'Unterminated string literal: missing closing ' + String.fromCharCode(quote),
      this.tokenStartRange(), 'syntax.unterminated-string', String.fromCharCode(quote),
      'end of input', opener);
    const lexeme = this.source.substring(startPos, this.pos);
    return this.makeToken(TokenType.STRING_LITERAL, lexeme);
  }

  // =========================================================================
  // Template literals
  // =========================================================================

  private readTemplateLiteral(): Token {
    const openerStart = this.cursor.mark();
    this.bump(); // opening backtick
    const opener = this.rangeBetween(openerStart, this.cursor.mark());
    const contentStart: number = this.pos;

    const scan = TemplateScanner.scan(this.source, contentStart, this.v16Syntax);
    this.reportTemplateTrailingBackslashes(scan, opener);

    if (scan.status === ScanStatus.TERMINATED) {
      const endIndex = scan.endIndex;
      const lexeme = this.source.substring(contentStart, endIndex - 1);
      this.advanceTo(endIndex);
      return this.makeToken(TokenType.TEMPLATE_LITERAL, lexeme);
    } else if (scan.status === ScanStatus.TEXT_LINE_TERMINATOR) {
      const stop = scan.endIndex;
      this.error(DiagnosticCode.E1003,
        'Unterminated template literal: missing closing backtick',
        this.tokenStartRange());
      const lexeme = this.source.substring(contentStart, stop);
      this.advanceTo(stop);
      const carriageReturn = this.source.charCodeAt(this.pos) === 0x0D;
      this.newline();
      if (carriageReturn && this.pos < this.source.length
          && this.source.charCodeAt(this.pos) === 0x0A) {
        this.skipCrlfLf();
      }
      return this.makeToken(TokenType.TEMPLATE_LITERAL, lexeme);
    } else if (scan.status === ScanStatus.EOF || scan.status === ScanStatus.UNTERMINATED_INTERPOLATION) {
      const stop = scan.endIndex;
      const interpolation = scan.status === ScanStatus.UNTERMINATED_INTERPOLATION;
      this.literalError(DiagnosticCode.E1003,
        'Unterminated template literal: missing closing backtick', this.tokenStartRange(),
        interpolation ? 'syntax.unterminated-interpolation' : 'syntax.unterminated-template',
        interpolation ? '}' : '`', 'end of input', opener);
      if (this.v16Syntax && interpolation) {
        for (let i: number = 0; i < scan.segments.length; i++) {
          const segment = scan.segments[i];
          if (!segment.interpolation || !segment.unterminated) {
            continue;
          }
          const entry = this.cursor.mark();
          const start = this.markAt(segment.start);
          const end = this.markAt(segment.start + 2);
          const interpolationOpener = this.rangeBetween(start, end);
          this.resetCursor(entry);
          const last = this.diagnostics.length - 1;
          this.diagnostics[last] = this.diagnostics[last]
            .withNote('Interpolation opened here', interpolationOpener);
        }
      }
      const lexeme = this.source.substring(contentStart, stop);
      this.advanceTo(stop);
      return this.makeToken(TokenType.TEMPLATE_LITERAL, lexeme);
    } else {
      throw new Error('Unhandled template scan status: ' + scan.status.name);
    }
  }

  private reportTemplateTrailingBackslashes(scan: TemplateScan, opener: DiagnosticRange): void {
    if (scan.violations.length === 0) {
      return;
    }
    const entry = this.cursor.mark();
    for (let i: number = 0; i < scan.violations.length; i++) {
      const violation = scan.violations[i];
      const start = this.markAt(violation.start);
      const end = this.markAt(violation.end);
      const range = this.rangeBetween(start, end);
      const message = Lexer.templateTrailingBackslashMessage(violation.delimiter);
      if (this.v16Syntax) {
        this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1042, message, range)
          .withFacts(new DiagnosticFacts('syntax.invalid-template-escape', 'lex.template',
            'admitted numeric, hexadecimal or Unicode escape spelling',
            this.source.substring(violation.start, violation.end),
            ['Inspect the escape component beginning here and choose its intended spelling; the range identifies the rejected prefix, not a decoded value or an inferred replacement.']))
          .withNote('Template literal opened here', opener));
      } else {
        this.error(DiagnosticCode.E1042, message, range);
      }
    }
    this.resetCursor(entry);
  }

  private static templateTrailingBackslashMessage(delimiter: TemplateDelimiter): string {
    if (delimiter === TemplateDelimiter.ESCAPE_PREFIX) {
      return 'Invalid template literal: malformed numeric, hexadecimal or Unicode escape spelling';
    }
    if (delimiter === TemplateDelimiter.CLOSING_BACKTICK) {
      return 'Invalid template literal: trailing backslashes before the closing backtick must form pairs';
    }
    return "Invalid template literal: trailing backslashes before '${' must form pairs";
  }

  private markAt(utf16Index: number): ScalarCursorMark {
    this.advanceTo(utf16Index);
    return this.cursor.mark();
  }

  private advanceTo(utf16Index: number): void {
    while (this.pos < utf16Index && this.pos < this.source.length) {
      this.bump();
    }
  }

  // =========================================================================
  // Identifiers and keywords
  // =========================================================================

  private readIdentifierOrKeyword(): Token {
    const startPos: number = this.pos;
    this.bump(); // first char
    while (this.pos < this.source.length && Lexer.isIdentifierPart(this.source.charCodeAt(this.pos))) {
      this.bump();
    }
    const lexeme = this.source.substring(startPos, this.pos);
    const kw = Lexer.KEYWORDS.get(lexeme);
    const type = kw === undefined ? TokenType.IDENTIFIER : kw;
    return this.makeToken(type, lexeme);
  }

  // =========================================================================
  // Operators and punctuation
  // =========================================================================

  private readOperatorOrPunctuation(): Token | null {
    const c = this.source.charCodeAt(this.pos);

    if (this.v16Syntax && (c === 0x2B || c === 0x2D || c === 0x2A || c === 0x2F || c === 0x25)
        && this.pos + 1 < this.source.length && this.source.charCodeAt(this.pos + 1) === 0x3D) {
      const text = this.source.substring(this.pos, this.pos + 2);
      this.bump();
      this.bump();
      const type = c === 0x2B ? TokenType.PLUS_ASSIGN : c === 0x2D ? TokenType.MINUS_ASSIGN
        : c === 0x2A ? TokenType.STAR_ASSIGN : c === 0x2F ? TokenType.SLASH_ASSIGN : TokenType.PERCENT_ASSIGN;
      return this.makeToken(type, text);
    }
    if (this.v16Syntax && c === 0x25) {
      this.bump();
      return this.makeToken(TokenType.PERCENT, '%');
    }

    if (c === 0x3D) {
      if (this.pos + 1 < this.source.length) {
        const n = this.source.charCodeAt(this.pos + 1);
        if (n === 0x3E) {
          this.bump();
          this.bump();
          return this.makeToken(TokenType.ARROW, '=>');
        }
        if (n === 0x3D) {
          if (this.pos + 2 < this.source.length && this.source.charCodeAt(this.pos + 2) === 0x3D) {
            this.bump();
            this.bump();
            this.bump();
            return this.makeToken(TokenType.EQ_STRICT, '===');
          }
          this.bump();
          this.bump();
          return this.makeToken(TokenType.EQ, '==');
        }
      }
      this.bump();
      return this.makeToken(TokenType.EQ_SIGN, '=');
    }
    if (c === 0x21) {
      if (this.pos + 1 < this.source.length && this.source.charCodeAt(this.pos + 1) === 0x3D) {
        if (this.pos + 2 < this.source.length && this.source.charCodeAt(this.pos + 2) === 0x3D) {
          this.bump();
          this.bump();
          this.bump();
          return this.makeToken(TokenType.NEQ_STRICT, '!==');
        }
        this.bump();
        this.bump();
        return this.makeToken(TokenType.NEQ, '!=');
      }
      this.bump();
      return this.makeToken(TokenType.BANG, '!');
    }
    if (c === 0x3C) {
      if (this.pos + 1 < this.source.length && this.source.charCodeAt(this.pos + 1) === 0x3D) {
        this.bump();
        this.bump();
        return this.makeToken(TokenType.LTE, '<=');
      }
      this.bump();
      return this.makeToken(TokenType.LT, '<');
    }
    if (c === 0x3E) {
      if (this.pos + 1 < this.source.length && this.source.charCodeAt(this.pos + 1) === 0x3D) {
        this.bump();
        this.bump();
        return this.makeToken(TokenType.GTE, '>=');
      }
      this.bump();
      return this.makeToken(TokenType.GT, '>');
    }
    if (c === 0x26) {
      if (this.pos + 1 < this.source.length && this.source.charCodeAt(this.pos + 1) === 0x26) {
        this.bump();
        this.bump();
        return this.makeToken(TokenType.AND, '&&');
      }
      this.bump();
      return this.makeToken(TokenType.AMPERSAND, '&');
    }
    if (c === 0x7C) {
      if (this.pos + 1 < this.source.length && this.source.charCodeAt(this.pos + 1) === 0x7C) {
        this.bump();
        this.bump();
        return this.makeToken(TokenType.OR, '||');
      }
      this.bump();
      return this.makeToken(TokenType.PIPE, '|');
    }
    if (c === 0x2A) {
      this.bump();
      return this.makeToken(TokenType.STAR, '*');
    }
    if (c === 0x2E) {
      if (this.pos + 2 < this.source.length
          && this.source.charCodeAt(this.pos + 1) === 0x2E
          && this.source.charCodeAt(this.pos + 2) === 0x2E) {
        this.bump();
        this.bump();
        this.bump();
        return this.makeToken(TokenType.ELLIPSIS, '...');
      }
      this.bump();
      return this.makeToken(TokenType.DOT, '.');
    }
    if (c === 0x2B) {
      this.bump();
      if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x2B) {
        this.bump();
        return this.makeToken(TokenType.INCREMENT, '++');
      }
      return this.makeToken(TokenType.PLUS, '+');
    }
    if (c === 0x2D) {
      this.bump();
      if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x2D) {
        this.bump();
        return this.makeToken(TokenType.DECREMENT, '--');
      }
      return this.makeToken(TokenType.MINUS, '-');
    }
    if (c === 0x2F) {
      this.bump();
      return this.makeToken(TokenType.SLASH, '/');
    }
    if (c === 0x3F) {
      this.bump();
      if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x3F) {
        this.bump();
        return this.makeToken(TokenType.COALESCE, '??');
      }
      if (this.v16Syntax && this.source.charCodeAt(this.pos) === 0x2E
          && !Lexer.isDigit(this.source.charCodeAt(this.pos + 1))) {
        this.bump();
        return this.makeToken(TokenType.OPTIONAL_CHAIN, '?.');
      }
      return this.makeToken(TokenType.QUESTION, '?');
    }
    if (c === 0x3A) {
      this.bump();
      return this.makeToken(TokenType.COLON, ':');
    }
    if (c === 0x3B) {
      this.bump();
      return this.makeToken(TokenType.SEMICOLON, ';');
    }
    if (c === 0x2C) {
      this.bump();
      return this.makeToken(TokenType.COMMA, ',');
    }
    if (c === 0x7B) {
      this.bump();
      return this.makeToken(TokenType.LBRACE, '{');
    }
    if (c === 0x7D) {
      this.bump();
      return this.makeToken(TokenType.RBRACE, '}');
    }
    if (c === 0x28) {
      this.bump();
      return this.makeToken(TokenType.LPAREN, '(');
    }
    if (c === 0x29) {
      this.bump();
      return this.makeToken(TokenType.RPAREN, ')');
    }
    if (c === 0x5B) {
      this.bump();
      return this.makeToken(TokenType.LBRACKET, '[');
    }
    if (c === 0x5D) {
      this.bump();
      return this.makeToken(TokenType.RBRACKET, ']');
    }
    if (c === 0x60) {
      return this.readTemplateLiteral();
    }

    // E1001 = the offending single scalar (D5): the range covers exactly the
    // scalar at the current cursor position, before it is consumed.
    if (this.v16Syntax) {
      const offending = this.currentComponentRange();
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1001,
        "Unrecognized character: '" + String.fromCharCode(c) + "'", offending)
        .withFacts(new DiagnosticFacts('syntax.unrecognized-character', 'lex.character',
          'admitted DEAL token', this.componentText(offending),
          ['Choose an admitted token spelling for the intended syntax; no replacement is inferred.'])));
    } else {
      this.error(DiagnosticCode.E1001, "Unrecognized character: '" + String.fromCharCode(c) + "'",
        this.singleScalarRange(this.cursor.line(), this.cursor.column(), this.cursor.scalarOffset()));
    }
    this.bump();
    return null;
  }

  // =========================================================================
  // Character classification helpers
  // =========================================================================

  private static isDigit(c: number): boolean {
    return c >= 0x30 && c <= 0x39;
  }

  private currentComponentRange(): DiagnosticRange {
    const start = this.cursor.mark();
    this.advanceCursor();
    const range = this.rangeBetween(start, this.cursor.mark());
    this.resetCursor(start);
    return range;
  }

  private componentText(range: DiagnosticRange): string {
    const index: number = range.startScalarOffset;
    if (index === this.source.length) {
      return 'end of input';
    }
    let point: number = this.source.charCodeAt(index);
    if (point >= 0xd800 && point <= 0xdbff && index + 1 < this.source.length) {
      const low: number = this.source.charCodeAt(index + 1);
      if (low >= 0xdc00 && low <= 0xdfff) {
        point = ((point - 0xd800) << 10) + (low - 0xdc00) + 0x10000;
      }
    }
    const kind: string = point >= 0xd800 && point <= 0xdfff ? 'UTF-16 unit U+' : 'U+';
    let hex: string = point.toString(16).toUpperCase();
    while (hex.length < 4) { hex = '0' + hex; }
    return kind + hex;
  }

  private numberError(message: string, rejected: DiagnosticRange,
                      reason: string = 'syntax.number.component', operation: string = 'lex.number',
                      expected: string = 'decimal digits; separators only between digits; no identifier suffix'): void {
    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1002, message,
      this.tokenStartRange()).withFacts(new DiagnosticFacts(
      reason, operation, expected, this.componentText(rejected),
      ['Choose the intended numeric spelling; no value, radix conversion or separator repair is inferred.']))
      .withNote('Rejected numeric component starts here', rejected));
  }

  private static isIdentifierStart(c: number): boolean {
    return (c >= 0x61 && c <= 0x7A)
      || (c >= 0x41 && c <= 0x5A)
      || c === 0x5F
      || c === 0x24;
  }

  private static isIdentifierPart(c: number): boolean {
    return Lexer.isIdentifierStart(c) || Lexer.isDigit(c);
  }

  // =========================================================================
  // Position tracking helpers
  // =========================================================================

  private bump(): void {
    this.cursor.advance();
    this.pos = this.cursor.index();
  }

  private advanceCursor(): void {
    this.cursor.advance();
    this.pos = this.cursor.index();
  }

  private resetCursor(mark: ScalarCursorMark): void {
    this.cursor.reset(mark);
    this.pos = this.cursor.index();
  }

  private newline(): void {
    this.cursor.advance();
    this.pos = this.cursor.index();
  }

  private skipCrlfLf(): void {
    this.cursor.advance();
    this.pos = this.cursor.index();
  }

  private makeToken(type: TokenType, lexeme: string): Token {
    const scalarLen: number = this.cursor.scalarOffset() - this.tokenStartScalarOffset;
    return new Token(type, lexeme, this.tokenStartLine, this.tokenStartCol,
      lexeme.length, this.tokenStartScalarOffset, scalarLen);
  }

  // =========================================================================
  // Error reporting
  // =========================================================================

  private literalError(code: DiagnosticCode, message: string, range: DiagnosticRange,
                       reason: string, expected: string, actual: string, opener: DiagnosticRange): void {
    if (!this.v16Syntax) {
      this.error(code, message, range);
      return;
    }
    this.diagnostics.push(CompilerDiagnostic.error(code, message, range)
      .withFacts(new DiagnosticFacts(reason, 'lex.literal', expected, actual,
        ['Complete the intended literal or comment without changing its data; no content repair is inferred.']))
      .withNote('Literal or comment opened here', opener));
  }

  private error(code: DiagnosticCode, message: string, range: DiagnosticRange): void {
    this.diagnostics.push(CompilerDiagnostic.error(code, message, range));
  }

  private errorWithNote(code: DiagnosticCode, message: string,
                        range: DiagnosticRange, noteRange: DiagnosticRange): void {
    this.diagnostics.push(new CompilerDiagnostic(code.code, 'error', message,
      range, [new DiagnosticNote('complete directive comment', noteRange)]));
  }

  private tokenStartRange(): DiagnosticRange {
    return this.rangeFromStart(this.tokenStartLine, this.tokenStartCol, this.tokenStartScalarOffset);
  }

  private rangeFromStart(startLine: number, startCol: number, startOffset: number): DiagnosticRange {
    const endOffset: number = this.cursor.scalarOffset();
    return new DiagnosticRange(this.file, startLine, startCol,
      this.cursor.line(), this.cursor.column(), startOffset, endOffset,
      endOffset - startOffset, RangeOrigin.SOURCE);
  }

  private singleScalarRange(line: number, col: number, offset: number): DiagnosticRange {
    return new DiagnosticRange(this.file, line, col, line, col + 1,
      offset, offset + 1, 1, RangeOrigin.SOURCE);
  }
}
