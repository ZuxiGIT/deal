// TokenType — port of deal.ast.TokenType. ArkTS has no enums: one class with
// static instances mirrors the Java enum's reference identity and name().

export class TokenType {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  // -- Keywords --
  static readonly LET: TokenType = new TokenType('LET');
  static readonly CONST: TokenType = new TokenType('CONST');
  static readonly CLASS: TokenType = new TokenType('CLASS');
  static readonly FUNCTION: TokenType = new TokenType('FUNCTION');
  static readonly ASYNC: TokenType = new TokenType('ASYNC');
  static readonly AWAIT: TokenType = new TokenType('AWAIT');
  static readonly RETURN: TokenType = new TokenType('RETURN');
  static readonly IF: TokenType = new TokenType('IF');
  static readonly ELSE: TokenType = new TokenType('ELSE');
  static readonly WHILE: TokenType = new TokenType('WHILE');
  static readonly FOR: TokenType = new TokenType('FOR');
  static readonly OF: TokenType = new TokenType('OF');
  static readonly BREAK: TokenType = new TokenType('BREAK');
  static readonly CONTINUE: TokenType = new TokenType('CONTINUE');
  static readonly NULL: TokenType = new TokenType('NULL');
  static readonly TRUE: TokenType = new TokenType('TRUE');
  static readonly FALSE: TokenType = new TokenType('FALSE');
  static readonly IMPORT: TokenType = new TokenType('IMPORT');
  static readonly EXPORT: TokenType = new TokenType('EXPORT');
  static readonly FROM: TokenType = new TokenType('FROM');
  static readonly DELETE: TokenType = new TokenType('DELETE');
  static readonly TYPEOF: TokenType = new TokenType('TYPEOF');
  static readonly INSTANCEOF: TokenType = new TokenType('INSTANCEOF');
  static readonly TRY: TokenType = new TokenType('TRY');
  static readonly CATCH: TokenType = new TokenType('CATCH');
  static readonly THROW: TokenType = new TokenType('THROW');
  static readonly AS: TokenType = new TokenType('AS');

  // -- Literals --
  static readonly NUMBER_LITERAL: TokenType = new TokenType('NUMBER_LITERAL');
  static readonly REJECTED_BIGINT: TokenType = new TokenType('REJECTED_BIGINT');
  static readonly STRING_LITERAL: TokenType = new TokenType('STRING_LITERAL');
  static readonly TEMPLATE_LITERAL: TokenType = new TokenType('TEMPLATE_LITERAL');

  // -- Identifier --
  static readonly IDENTIFIER: TokenType = new TokenType('IDENTIFIER');

  // -- Operators --
  static readonly PLUS: TokenType = new TokenType('PLUS');
  static readonly MINUS: TokenType = new TokenType('MINUS');
  static readonly INCREMENT: TokenType = new TokenType('INCREMENT');
  static readonly DECREMENT: TokenType = new TokenType('DECREMENT');
  static readonly STAR: TokenType = new TokenType('STAR');
  static readonly SLASH: TokenType = new TokenType('SLASH');
  static readonly PERCENT: TokenType = new TokenType('PERCENT');
  static readonly PLUS_ASSIGN: TokenType = new TokenType('PLUS_ASSIGN');
  static readonly MINUS_ASSIGN: TokenType = new TokenType('MINUS_ASSIGN');
  static readonly STAR_ASSIGN: TokenType = new TokenType('STAR_ASSIGN');
  static readonly SLASH_ASSIGN: TokenType = new TokenType('SLASH_ASSIGN');
  static readonly PERCENT_ASSIGN: TokenType = new TokenType('PERCENT_ASSIGN');

  static readonly EQ_STRICT: TokenType = new TokenType('EQ_STRICT');
  static readonly NEQ_STRICT: TokenType = new TokenType('NEQ_STRICT');
  static readonly EQ: TokenType = new TokenType('EQ');
  static readonly NEQ: TokenType = new TokenType('NEQ');

  static readonly LT: TokenType = new TokenType('LT');
  static readonly LTE: TokenType = new TokenType('LTE');
  static readonly GT: TokenType = new TokenType('GT');
  static readonly GTE: TokenType = new TokenType('GTE');

  static readonly AND: TokenType = new TokenType('AND');
  static readonly OR: TokenType = new TokenType('OR');
  static readonly PIPE: TokenType = new TokenType('PIPE');
  static readonly BANG: TokenType = new TokenType('BANG');

  static readonly EQ_SIGN: TokenType = new TokenType('EQ_SIGN');
  static readonly ARROW: TokenType = new TokenType('ARROW');

  static readonly DOT: TokenType = new TokenType('DOT');
  static readonly OPTIONAL_CHAIN: TokenType = new TokenType('OPTIONAL_CHAIN');
  static readonly QUESTION: TokenType = new TokenType('QUESTION');
  static readonly COALESCE: TokenType = new TokenType('COALESCE');
  static readonly COLON: TokenType = new TokenType('COLON');
  static readonly SEMICOLON: TokenType = new TokenType('SEMICOLON');
  static readonly COMMA: TokenType = new TokenType('COMMA');

  static readonly ELLIPSIS: TokenType = new TokenType('ELLIPSIS');

  static readonly AMPERSAND: TokenType = new TokenType('AMPERSAND');

  // -- Punctuation --
  static readonly LBRACE: TokenType = new TokenType('LBRACE');
  static readonly RBRACE: TokenType = new TokenType('RBRACE');
  static readonly LPAREN: TokenType = new TokenType('LPAREN');
  static readonly RPAREN: TokenType = new TokenType('RPAREN');
  static readonly LBRACKET: TokenType = new TokenType('LBRACKET');
  static readonly RBRACKET: TokenType = new TokenType('RBRACKET');

  // -- Special --
  static readonly EOF: TokenType = new TokenType('EOF');
}
