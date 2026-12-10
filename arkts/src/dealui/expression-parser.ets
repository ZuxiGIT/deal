// Shared declarative grammar cursor and expression parser. Legacy callers keep
// their original tokens, diagnostic ordering and numeric semantics; the isolated
// syntax lane supplies compiler-projected tokens and strict grammar checks.
import { UiSpan, UiImport, Expr, Literal, PathExpr, Unary, Binary, Has, Action } from './model';
import { DiagnosticFacts, SyntaxContext } from '../diagnostics/diagnostic-facts';
import { UiDiagnostic } from './diagnostic';

export enum TokenKind { ID, STRING, NUMBER, SYMBOL, EOF, TEMPLATE }

export class TokenT {
  readonly kind: TokenKind;
  readonly text: string;
  readonly line: number;
  readonly column: number;
  readonly endLine: number;
  readonly endColumn: number;
  // Half-open UTF-16 source offsets on tokens from the legacy UI lexer.
  // The isolated syntax projection does not require these offsets.
  readonly startOffset: number;
  readonly endOffset: number;

  constructor(kind: TokenKind, text: string, line: number, column: number,
              endLine: number, endColumn: number, startOffset: number = -1,
              endOffset: number = -1) {
    this.kind = kind;
    this.text = text;
    this.line = line;
    this.column = column;
    this.endLine = endLine;
    this.endColumn = endColumn;
    this.startOffset = startOffset;
    this.endOffset = endOffset;
  }
}

export class UiExpressionParser {
  protected readonly file: string;
  protected readonly tokens: TokenT[];
  protected position: number = 0;
  protected readonly strictSyntax: boolean;

  protected constructor(file: string, tokens: TokenT[], strictSyntax: boolean = false) {
    this.file = file;
    this.tokens = tokens;
    this.strictSyntax = strictSyntax;
  }

  protected imports(): UiImport[] {
    const result: UiImport[] = [];
    while (this.atText('import')) {
      const start = this.take();
      if (this.strictSyntax && !this.atText('*')) this.unsupported('UI1020', 'Named/default/side-effect imports are not supported; use import * as alias from "module"', this.peek());
      this.requireText('*');
      this.requireText('as');
      const alias = this.id();
      this.requireText('from');
      const specifier = this.stringLit();
      this.matchText(';');
      result.push(new UiImport(alias, specifier, this.span(start)));
    }
    return result.slice();
  }

  protected expression(): Expr {
    const value = this.binary(1);
    if (this.strictSyntax) this.rejectExpressionToken();
    if (this.atText('?.')) {
      const token = this.peek();
      throw new UiDiagnostic('UI1028', 'Optional chaining is not supported in views; '
        + 'prepare a safe field in DEAL or use When/has', this.file, token.line, token.column,
        'supported declarative view syntax', token.text, token.endLine, token.endColumn);
    }
    if (this.atText('?')) {
      this.fail('UI1015', 'Conditional expressions are not part of Deal UI; render '
        + 'alternatives with When(condition) { ... } Else { ... }', this.peek());
    }
    return value;
  }

  protected binary(level: number): Expr {
    if (level === 7) {
      return this.unary();
    }
    let left = this.binary(level + 1);
    while (this.at(TokenKind.SYMBOL) && this.precedence(this.peek().text) === level) {
      const operator = this.take();
      left = new Binary(operator.text, left, this.binary(level + 1), this.span(operator));
    }
    return left;
  }

  protected precedence(operator: string): number {
    if (operator === '||') {
      return 1;
    }
    if (operator === '&&') {
      return 2;
    }
    if (operator === '===' || operator === '!==') {
      return 3;
    }
    if (operator === '<' || operator === '<=' || operator === '>' || operator === '>=') {
      return 4;
    }
    if (operator === '+' || operator === '-') {
      return 5;
    }
    if (operator === '*' || operator === '/') {
      return 6;
    }
    return 0;
  }

  protected unary(): Expr {
    const start = this.peek();
    if (this.strictSyntax) {
      if (this.atText('[') || this.atText('{') || this.at(TokenKind.TEMPLATE)) {
        this.unsupported('UI1024', 'Array/object/template literals are not view expressions; prepare a field in DEAL', start);
      }
      if (this.atText('<')) this.unsupported('UI1021', 'JSX/type assertions are not view expressions; use named components and checked DEAL fields', start);
      if (this.atText('typeof') || this.atText('instanceof') || this.atText('~')) this.unsupportedOperator(start);
    }
    if (this.matchText('!') || this.matchText('-')) {
      return new Unary(this.previous().text, this.unary(), this.span(start));
    }
    if (this.matchText('(')) {
      const value = this.expression();
      this.requireText(')');
      return value;
    }
    if (this.matchText('has')) {
      this.requireText('(');
      const value = this.path();
      this.requireText(')');
      return new Has(value, this.span(start));
    }
    if (this.matchText('action')) {
      const name = this.qualified();
      if (!this.atText('{')) {
        const token = this.peek();
        throw new UiDiagnostic('UI1009', 'Expected \'{\' after action ' + name
          + '; action bindings use field initializers, not function-call arguments',
          this.file, token.line, token.column,
          'action ' + name + ' { field: value }; omit fields for a parameterless action',
          token.kind === TokenKind.EOF ? 'end of input' : token.text,
          token.endLine, token.endColumn);
      }
      this.requireText('{');
      const fields = new Map<string, Expr>();
      while (!this.matchText('}')) {
        const field = this.id();
        this.requireText(':');
        const value: Expr | null = this.strictSyntax ? this.expression() : null;
        if (fields.has(field)) {
          this.fail('UI1005', 'Duplicate action field \'' + field + '\'', start);
        }
        fields.set(field, value === null ? this.expression() : value);
        this.matchText(',');
      }
      return new Action(name, fields, this.span(start));
    }
    if (this.matchText('null')) {
      return new Literal(null, 'null', this.span(start));
    }
    if (this.matchText('true') || this.matchText('false')) {
      return new Literal(this.previous().text === 'true', 'boolean', this.span(start));
    }
    if (this.at(TokenKind.STRING)) {
      return new Literal(this.stringLit(), 'string', this.span(start));
    }
    if (this.at(TokenKind.NUMBER)) {
      if (this.strictSyntax) throw new Error('Numeric token escaped syntax projection');
      return new Literal(parseFloat(this.take().text), 'number', this.span(start));
    }
    const value = this.path();
    if (this.atText('(')) {
      this.fail('UI1016', 'Function calls are not supported in view expressions. '
        + 'Compute this value in DEAL and bind a state/row field.', this.peek());
    }
    return value;
  }

  private rejectExpressionToken(): void {
    const token = this.peek();
    if (this.atText('==') || this.atText('!=')) this.unsupported('UI1026', "Coercing equality '" + token.text + "' is not supported. Strict ===/!== do not coerce and distinguish null from undefined; choose the intended comparison in DEAL", token);
    if (this.atText('??')) this.unsupported('UI1027', 'Nullish coalescing is not supported in views; prepare the fallback in DEAL', token);
    if (this.atText('?.')) this.unsupported('UI1028', 'Optional chaining is not supported in views; prepare a safe field in DEAL or use When/has', token);
    if (this.atText('[')) this.unsupported('UI1029', 'Indexing is not supported in views; use ForEach or prepare a selected field in DEAL', token);
    if (this.atText('!')) this.unsupported('UI1030', 'Postfix non-null assertion is not supported; check presence in DEAL', token);
    if (this.at(TokenKind.TEMPLATE)) this.unsupported('UI1024', 'Tagged templates are not view expressions; prepare text in DEAL', token);
    if (token.kind !== TokenKind.STRING && ['%', '**', '&', '|', '^', '~', '<<', '>>', '>>>', 'as', 'typeof', 'instanceof'].indexOf(token.text) >= 0) this.unsupportedOperator(token);
    if (token.kind === TokenKind.SYMBOL && ['=', '+=', '-=', '*=', '/=', '%=', '**=', '&&=', '||=', '??=', '&=', '|=', '^=', '<<=', '>>=', '>>>=', '++', '--'].indexOf(token.text) >= 0) {
      this.unsupported('UI1031', 'Assignment/update is not supported in declarative views; dispatch an action to a DEAL update', token);
    }
  }

  private unsupportedOperator(token: TokenT): void {
    this.unsupported('UI1025', "Operator '" + token.text + "' is not supported in view expressions; compute a field in DEAL", token);
  }

  protected unsupported(code: string, message: string, token: TokenT): void {
    const expected: string = 'supported declarative view syntax';
    let context: string = 'ui.expression';
    switch (code) {
      case 'UI1020': context = 'ui.import'; break;
      case 'UI1021': context = 'ui.node'; break;
      case 'UI1022': context = 'ui.foreach'; break;
      case 'UI1023': context = 'ui.invocation'; break;
    }
    const syntax = new SyntaxContext(context, ['declarative expression/node'],
      this.kindName(token.kind), token.text, token.text.length, false);
    const facts = new DiagnosticFacts(code, 'ui.parse', expected, token.text,
      ['Compute application values in DEAL; bind declared fields or use When/ForEach in the view.'])
      .withSyntax(syntax);
    throw new UiDiagnostic(code, message, this.file, token.line, token.column,
      expected, token.text, token.endLine, token.endColumn).withFacts(facts);
  }

  private kindName(kind: TokenKind): string {
    switch (kind) {
      case TokenKind.ID: return 'ID';
      case TokenKind.STRING: return 'STRING';
      case TokenKind.NUMBER: return 'NUMBER';
      case TokenKind.SYMBOL: return 'SYMBOL';
      case TokenKind.EOF: return 'EOF';
      case TokenKind.TEMPLATE: return 'TEMPLATE';
    }
  }

  protected path(): PathExpr {
    const start = this.peek();
    const parts: string[] = [];
    parts.push(this.id());
    while (this.matchText('.')) {
      parts.push(this.id());
    }
    return new PathExpr(parts, this.span(start));
  }

  protected qualified(): string {
    let value = this.id();
    while (this.matchText('.')) {
      value += '.' + this.id();
    }
    return value;
  }

  protected id(): string {
    if (!this.at(TokenKind.ID)) {
      this.fail('UI1007', 'Expected identifier', this.peek());
    }
    return this.take().text;
  }

  protected stringLit(): string {
    if (!this.at(TokenKind.STRING)) {
      this.fail('UI1008', 'Expected string literal', this.peek());
    }
    return this.take().text;
  }

  protected span(token: TokenT): UiSpan {
    const end = this.position === 0 ? token : this.previous();
    return new UiSpan(this.file, token.line, token.column, end.endLine, end.endColumn);
  }

  protected peek(): TokenT {
    return this.tokens[this.position];
  }

  protected previous(): TokenT {
    return this.tokens[this.position - 1];
  }

  protected take(): TokenT {
    return this.tokens[this.position++];
  }

  protected atNamespacedStructural(name: string): boolean {
    return this.position + 2 < this.tokens.length
      && this.tokens[this.position].kind === TokenKind.ID
      && this.tokens[this.position + 1].kind === TokenKind.SYMBOL
      && this.tokens[this.position + 2].kind === TokenKind.ID
      && this.tokens[this.position].text === 'ui'
      && this.tokens[this.position + 1].text === '.'
      && this.tokens[this.position + 2].text === name;
  }

  protected at(kind: TokenKind): boolean {
    return this.peek().kind === kind;
  }

  protected atText(text: string): boolean {
    return (this.at(TokenKind.ID) || this.at(TokenKind.SYMBOL))
      && this.peek().text === text;
  }

  protected matchText(text: string): boolean {
    if (!this.atText(text)) {
      return false;
    }
    this.position++;
    return true;
  }

  protected requireText(text: string): TokenT {
    if (!this.atText(text)) {
      const token = this.peek();
      throw new UiDiagnostic('UI1009', 'Expected \'' + text + '\'', this.file,
        token.line, token.column, text,
        token.kind === TokenKind.EOF ? 'end of input' : token.text,
        token.endLine, token.endColumn);
    }
    return this.take();
  }

  protected fail(code: string, message: string, token: TokenT): void {
    throw new UiDiagnostic(code, message, this.file, token.line, token.column,
      '', token.kind === TokenKind.EOF ? 'end of input' : token.text,
      token.endLine, token.endColumn);
  }

}
