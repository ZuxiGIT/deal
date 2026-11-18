import { TokenType } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/token-type";
import { CompilerDiagnostic } from "@bundle:dev.deal.harness/entry/ets/compiler/diagnostics/compiler-diagnostic";
import { DiagnosticCode } from "@bundle:dev.deal.harness/entry/ets/compiler/diagnostics/diagnostic-code";
import { DiagnosticNote, DiagnosticRange, RangeOrigin } from "@bundle:dev.deal.harness/entry/ets/compiler/diagnostics/range";
import { ScalarSourceCursor } from "@bundle:dev.deal.harness/entry/ets/compiler/source/scalar-cursor";
import type { ScalarCursorMark } from "@bundle:dev.deal.harness/entry/ets/compiler/source/scalar-cursor";
import { CompilerDirective, DirectiveName } from "@bundle:dev.deal.harness/entry/ets/compiler/lexer/compiler-directive";
import { LexResult } from "@bundle:dev.deal.harness/entry/ets/compiler/lexer/lex-result";
import { ScanStatus, TemplateDelimiter, TemplateScanner } from "@bundle:dev.deal.harness/entry/ets/compiler/lexer/template-scanner";
import type { TemplateScan } from "@bundle:dev.deal.harness/entry/ets/compiler/lexer/template-scanner";
import { Token } from "@bundle:dev.deal.harness/entry/ets/compiler/lexer/token";
export class Lexer {
    private static readonly KEYWORDS: Map<string, TokenType> = Lexer.buildKeywords();
    private static readonly FIXED_NAMES: DirectiveName[] = [DirectiveName.JSONABLE];
    private static buildKeywords(): Map<string, TokenType> {
        const m = new Map<string, TokenType>();
        m.set('let', TokenType.LET);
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
    private readonly diagnostics: CompilerDiagnostic[] = [];
    private readonly directiveEvents: CompilerDirective[] = [];
    private readonly pendingDeclarationRun: number[] = [];
    private nonCommentTokenCount: number = 0;
    private pos: number = 0;
    private tokenStartLine: number = 0;
    private tokenStartCol: number = 0;
    private tokenStartScalarOffset: number = 0;
    constructor(source: string, file: string) {
        this.source = source;
        this.file = file;
        this.cursor = new ScalarSourceCursor(source);
    }
    // =========================================================================
    // Public API
    // =========================================================================
    tokenize(): LexResult {
        const tokens: Token[] = [];
        while (this.pos < this.source.length) {
            const token = this.nextToken(tokens.length);
            if (token !== null) {
                tokens.push(token);
            }
        }
        // Emit the EOF token at the current position: the final cursor position
        // with zero scalar length. EOF performs no anchoring transition (D3):
        // leftover events stay in directiveEvents as unanchored records.
        const eof = new Token(TokenType.EOF, '', this.cursor.line(), this.cursor.column(), 0, this.cursor.scalarOffset(), 0);
        tokens.push(eof);
        return new LexResult(tokens, this.diagnostics.slice(), this.directiveEvents.slice());
    }
    // =========================================================================
    // Token dispatch
    // =========================================================================
    private nextToken(nextTokenIndex: number): Token | null {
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
            token = this.readNumber();
        }
        else if (c === 0x22 || c === 0x27) {
            token = this.readString();
        }
        else if (Lexer.isIdentifierStart(c)) {
            token = this.readIdentifierOrKeyword();
        }
        else {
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
        this.scanDirectiveBody(commentStart);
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
            const event = new CompilerDirective(this.directiveEvents.length, matched, raw, Lexer.trimHorizontal(raw), sourceRange, nameRange, this.nonCommentTokenCount, null);
            this.addDirectiveEvent(event);
            // D3: a file directive clears the run without anchoring it; a
            // declaration directive starts or extends it.
            if (matched.isDeclarationDirective()) {
                this.pendingDeclarationRun.push(event.eventIndex);
            }
            else {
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
            this.errorWithNote(DiagnosticCode.E1044, 'Unrecognized compiler directive', nameRange, complete);
            const event = new CompilerDirective(this.directiveEvents.length, null, '', '', complete, nameRange, this.nonCommentTokenCount, null);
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
        this.errorWithNote(DiagnosticCode.E1044, 'Unrecognized compiler directive', runRange, complete);
        const event = new CompilerDirective(this.directiveEvents.length, null, '', '', complete, runRange, this.nonCommentTokenCount, null);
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
        return new DiagnosticRange(this.file, start.line, start.column, end.line, end.column, startOffset, endOffset, endOffset - startOffset, RangeOrigin.SOURCE);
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
        this.bump(); // first /
        this.bump(); // *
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
            }
            else if (c === 0x0D) {
                this.newline();
                if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x0A) {
                    this.skipCrlfLf();
                }
            }
            else {
                this.bump();
            }
        }
        // Unterminated block comment: comment start through EOF (D5).
        this.error(DiagnosticCode.E1004, 'Unterminated multi-line comment', this.rangeFromStart(startLine, startCol, startOffset));
    }
    // =========================================================================
    // Number literals
    // =========================================================================
    private readNumber(): Token {
        const startPos: number = this.pos;
        let hasDot = false;
        let hasExponent = false;
        // Integer part (optional if starts with dot)
        while (this.pos < this.source.length && Lexer.isDigit(this.source.charCodeAt(this.pos))) {
            this.bump();
        }
        if (this.pos - startPos > 1 && this.source.charCodeAt(startPos) === 0x30) {
            this.error(DiagnosticCode.E1002, 'Leading-zero decimal literals are not supported', this.tokenStartRange());
        }
        // Fractional part: '.' followed by digits
        if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x2E) {
            if (this.pos + 1 < this.source.length && Lexer.isDigit(this.source.charCodeAt(this.pos + 1))) {
                if (hasDot) {
                    this.error(DiagnosticCode.E1002, 'Malformed number literal: multiple decimal points', this.tokenStartRange());
                    const lexeme = this.source.substring(startPos, this.pos);
                    return this.makeToken(TokenType.NUMBER_LITERAL, lexeme);
                }
                hasDot = true;
                this.bump(); // '.'
                while (this.pos < this.source.length && Lexer.isDigit(this.source.charCodeAt(this.pos))) {
                    this.bump();
                }
            }
        }
        // A second dot followed by digits (e.g. "1.2.3").
        if (hasDot && this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x2E
            && this.pos + 1 < this.source.length && Lexer.isDigit(this.source.charCodeAt(this.pos + 1))) {
            this.error(DiagnosticCode.E1002, 'Malformed number literal: multiple decimal points', this.tokenStartRange());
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
                }
                else if (hasDot) {
                    hasExponent = true;
                    this.bump(); // 'e' or 'E'
                    if (this.pos < this.source.length
                        && (this.source.charCodeAt(this.pos) === 0x2B || this.source.charCodeAt(this.pos) === 0x2D)) {
                        this.bump(); // sign
                    }
                    this.error(DiagnosticCode.E1002, 'Malformed number literal: exponent without digits', this.tokenStartRange());
                }
            }
            else if (hasDot) {
                hasExponent = true;
                this.bump();
                this.error(DiagnosticCode.E1002, 'Malformed number literal: exponent without digits', this.tokenStartRange());
            }
        }
        const lexeme = this.source.substring(startPos, this.pos);
        return this.makeToken(TokenType.NUMBER_LITERAL, lexeme);
    }
    // =========================================================================
    // String literals
    // =========================================================================
    private readString(): Token {
        const startPos: number = this.pos;
        const quote = this.source.charCodeAt(this.pos);
        this.bump(); // opening quote
        while (this.pos < this.source.length) {
            const c = this.source.charCodeAt(this.pos);
            if (c === 0x0A) {
                this.error(DiagnosticCode.E1003, 'Unterminated string literal: missing closing ' + String.fromCharCode(quote), this.tokenStartRange());
                const lexeme = this.source.substring(startPos, this.pos);
                this.newline();
                return this.makeToken(TokenType.STRING_LITERAL, lexeme);
            }
            if (c === 0x0D) {
                this.error(DiagnosticCode.E1003, 'Unterminated string literal: missing closing ' + String.fromCharCode(quote), this.tokenStartRange());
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
                    this.error(DiagnosticCode.E1003, 'Unterminated string literal: escape at end of file', this.tokenStartRange());
                    const lexeme = this.source.substring(startPos, this.pos);
                    return this.makeToken(TokenType.STRING_LITERAL, lexeme);
                }
                const escaped = this.source.charCodeAt(this.pos);
                if (escaped !== 0x6E && escaped !== 0x74 && escaped !== 0x5C
                    && escaped !== 0x22 && escaped !== 0x27) {
                    this.error(DiagnosticCode.E1052, 'Unsupported string escape: \\' + String.fromCharCode(escaped), this.tokenStartRange());
                }
                this.bump(); // the escaped character
            }
            else if (c === quote) {
                this.bump(); // closing quote
                const lexeme = this.source.substring(startPos, this.pos);
                return this.makeToken(TokenType.STRING_LITERAL, lexeme);
            }
            else {
                this.bump();
            }
        }
        // Reached EOF without closing quote
        this.error(DiagnosticCode.E1003, 'Unterminated string literal: missing closing ' + String.fromCharCode(quote), this.tokenStartRange());
        const lexeme = this.source.substring(startPos, this.pos);
        return this.makeToken(TokenType.STRING_LITERAL, lexeme);
    }
    // =========================================================================
    // Template literals
    // =========================================================================
    private readTemplateLiteral(): Token {
        this.bump(); // opening backtick
        const contentStart: number = this.pos;
        const scan = TemplateScanner.scan(this.source, contentStart);
        this.reportTemplateTrailingBackslashes(scan);
        if (scan.status === ScanStatus.TERMINATED) {
            const endIndex = scan.endIndex;
            const lexeme = this.source.substring(contentStart, endIndex - 1);
            this.advanceTo(endIndex);
            return this.makeToken(TokenType.TEMPLATE_LITERAL, lexeme);
        }
        else if (scan.status === ScanStatus.TEXT_LINE_TERMINATOR) {
            const stop = scan.endIndex;
            this.error(DiagnosticCode.E1003, 'Unterminated template literal: missing closing backtick', this.tokenStartRange());
            const lexeme = this.source.substring(contentStart, stop);
            this.advanceTo(stop);
            const carriageReturn = this.source.charCodeAt(this.pos) === 0x0D;
            this.newline();
            if (carriageReturn && this.pos < this.source.length
                && this.source.charCodeAt(this.pos) === 0x0A) {
                this.skipCrlfLf();
            }
            return this.makeToken(TokenType.TEMPLATE_LITERAL, lexeme);
        }
        else if (scan.status === ScanStatus.EOF || scan.status === ScanStatus.UNTERMINATED_INTERPOLATION) {
            const stop = scan.endIndex;
            this.error(DiagnosticCode.E1003, 'Unterminated template literal: missing closing backtick', this.tokenStartRange());
            const lexeme = this.source.substring(contentStart, stop);
            this.advanceTo(stop);
            return this.makeToken(TokenType.TEMPLATE_LITERAL, lexeme);
        }
        else {
            throw new Error('Unhandled template scan status: ' + scan.status.name);
        }
    }
    private reportTemplateTrailingBackslashes(scan: TemplateScan): void {
        if (scan.violations.length === 0) {
            return;
        }
        const entry = this.cursor.mark();
        for (let i: number = 0; i < scan.violations.length; i++) {
            const violation = scan.violations[i];
            const start = this.markAt(violation.start);
            const end = this.markAt(violation.end);
            this.error(DiagnosticCode.E1042, Lexer.templateTrailingBackslashMessage(violation.delimiter), this.rangeBetween(start, end));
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
            return this.makeToken(TokenType.PLUS, '+');
        }
        if (c === 0x2D) {
            this.bump();
            if (this.pos < this.source.length && this.source.charCodeAt(this.pos) === 0x2D) {
                this.error(DiagnosticCode.E1042, "Adjacent '-' tokens require whitespace or a comment", this.tokenStartRange());
            }
            return this.makeToken(TokenType.MINUS, '-');
        }
        if (c === 0x2F) {
            this.bump();
            return this.makeToken(TokenType.SLASH, '/');
        }
        if (c === 0x3F) {
            this.bump();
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
        this.error(DiagnosticCode.E1001, "Unrecognized character: '" + String.fromCharCode(c) + "'", this.singleScalarRange(this.cursor.line(), this.cursor.column(), this.cursor.scalarOffset()));
        this.bump();
        return null;
    }
    // =========================================================================
    // Character classification helpers
    // =========================================================================
    private static isDigit(c: number): boolean {
        return c >= 0x30 && c <= 0x39;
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
        return new Token(type, lexeme, this.tokenStartLine, this.tokenStartCol, lexeme.length, this.tokenStartScalarOffset, scalarLen);
    }
    // =========================================================================
    // Error reporting
    // =========================================================================
    private error(code: DiagnosticCode, message: string, range: DiagnosticRange): void {
        this.diagnostics.push(CompilerDiagnostic.error(code, message, range));
    }
    private errorWithNote(code: DiagnosticCode, message: string, range: DiagnosticRange, noteRange: DiagnosticRange): void {
        this.diagnostics.push(new CompilerDiagnostic(code.code, 'error', message, range, [new DiagnosticNote('complete directive comment', noteRange)]));
    }
    private tokenStartRange(): DiagnosticRange {
        return this.rangeFromStart(this.tokenStartLine, this.tokenStartCol, this.tokenStartScalarOffset);
    }
    private rangeFromStart(startLine: number, startCol: number, startOffset: number): DiagnosticRange {
        const endOffset: number = this.cursor.scalarOffset();
        return new DiagnosticRange(this.file, startLine, startCol, this.cursor.line(), this.cursor.column(), startOffset, endOffset, endOffset - startOffset, RangeOrigin.SOURCE);
    }
    private singleScalarRange(line: number, col: number, offset: number): DiagnosticRange {
        return new DiagnosticRange(this.file, line, col, line, col + 1, offset, offset + 1, 1, RangeOrigin.SOURCE);
    }
}
