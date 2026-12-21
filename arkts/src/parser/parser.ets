// Parser — port of deal.parser.Parser: hand-written recursive descent with
// precedence climbing for expressions. Produces the raw AST from a token
// list, emits E1xxx diagnostics, recovers at statement boundaries, and runs
// the directive binding (D4) and template-embedded expression machinery
// (D10/D11).

import {
  Span, BinaryOp, UnaryOp, DeclarationDirective, LiteralValue, NullLiteral, BooleanLiteral,
  NumberLiteral, StringLiteral, FileDirectives, StatementNode, ExpressionNode, TypeNode,
  Block, ClassField, ClassDeclaration, Parameter, FunctionDeclaration, VariableDeclaration,
  ReturnStatement, ElseIfBranch, ElseBlockBranch, IfStatement, WhileStatement, ForStatement, ForOfStatement,
  BreakStatement, ContinueStatement, ExpressionStatement, ImportDeclaration, ExportDeclaration,
  DeleteStatement, TryStatement, ThrowStatement, LiteralExpr, IdentifierExpr, BinaryExpr,
  UnaryExpr, ConditionalExpr, AssertionExpr, InstanceofExpr, CallExpr, OptionalGuardExpr, OptionalChainExpr, MemberAccessExpr, IndexExpr,
  ArrayLiteralExpr, ObjectLiteralExpr, FunctionExpr, HasExpr, AssignmentExpr, AssignmentOperator,
  TemplateLiteralExpr, AwaitExpression, NamedType, ArrayTypeNode, NullableType, FunctionTypeParam,
  FunctionTypeNode, QualifiedType, Property, ProgramNode
} from '../ast/nodes';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticCode } from '../diagnostics/diagnostic-code';
import { DiagnosticFacts, SyntaxContext, LanguageDifference, SyntaxInsertion } from '../diagnostics/diagnostic-facts';
import { DiagnosticNote, DiagnosticRange, RangeOrigin } from '../diagnostics/range';
import { CompilerDirective, DirectiveName } from '../lexer/compiler-directive';
import { Lexer } from '../lexer/lexer';
import { Token } from '../lexer/token';
import { TokenType } from '../ast/token-type';
import { TemplateScanner } from '../lexer/template-scanner';
import { TemplateScalarMap } from './template-scalar-map';
import { ScalarSourceCursor } from '../source/scalar-cursor';

export class ParseResult {
  readonly program: ProgramNode;
  readonly diagnostics: CompilerDiagnostic[];
  private readonly envelopes: Map<ExpressionNode, Span>;
  private readonly initializers: Map<ExpressionNode, Span> = new Map<ExpressionNode, Span>();

  constructor(program: ProgramNode, diagnostics: CompilerDiagnostic[],
              expressionEnvelopes: Map<ExpressionNode, Span> = new Map<ExpressionNode, Span>(),
              initializerEnvelopes: Map<ExpressionNode, Span> = new Map<ExpressionNode, Span>()) {
    if (program === null) {
      throw new Error('program must not be null');
    }
    if (diagnostics === null) {
      throw new Error('diagnostics must not be null');
    }
    this.program = program;
    this.diagnostics = diagnostics;
    this.envelopes = ParseResult.copyEnvelopes(expressionEnvelopes);
    for (const statement of program.statements) {
      const declaration = statement instanceof ExportDeclaration ? statement.declaration : statement;
      if (declaration instanceof VariableDeclaration) {
        const initializer = declaration.initializer;
        if (initializer !== null) {
          const span = initializerEnvelopes.get(initializer);
          if (span !== undefined) this.initializers.set(initializer, ParseResult.copySpan(span));
        }
      }
    }
  }

  private static copySpan(span: Span): Span {
    return new Span(span.file, span.startLine, span.startColumn, span.endLine, span.endColumn,
      span.startScalarOffset, span.endScalarOffset);
  }

  private static copyEnvelopes(source: Map<ExpressionNode, Span>): Map<ExpressionNode, Span> {
    const result = new Map<ExpressionNode, Span>();
    source.forEach((span: Span, node: ExpressionNode): void => {
      result.set(node, ParseResult.copySpan(span));
    });
    return result;
  }

  // Parentheses widen the authored envelope, not the binding occurrence span.
  expressionEnvelopes(): Map<ExpressionNode, Span> {
    return ParseResult.copyEnvelopes(this.envelopes);
  }

  // Only exact, complete top-level initializer envelopes are projectable.
  initializerEnvelope(initializer: ExpressionNode): Span | undefined {
    const span = this.initializers.get(initializer);
    return span === undefined ? undefined : ParseResult.copySpan(span);
  }

  hasErrors(): boolean {
    for (let i = 0; i < this.diagnostics.length; i++) {
      if (this.diagnostics[i].severity === 'error') {
        return true;
      }
    }
    return false;
  }
}

export class TypeAnnotationParseResult {
  readonly type: TypeNode | null;
  readonly diagnostics: CompilerDiagnostic[];

  constructor(type: TypeNode | null, diagnostics: CompilerDiagnostic[]) {
    this.type = type;
    this.diagnostics = diagnostics.slice();
  }
}

export class ExpressionFragmentParseResult {
  readonly expression: ExpressionNode | null;
  readonly diagnostics: CompilerDiagnostic[];

  constructor(expression: ExpressionNode | null, diagnostics: CompilerDiagnostic[]) {
    this.expression = expression;
    this.diagnostics = diagnostics.slice();
  }
}

class FunctionSuffix {
  readonly params: Parameter[];
  readonly returnType: TypeNode;
  readonly body: Block;
  readonly isExternal: boolean;
  readonly isAsync: boolean;

  constructor(params: Parameter[], returnType: TypeNode, body: Block, isExternal: boolean,
              isAsync: boolean) {
    this.params = params;
    this.returnType = returnType;
    this.body = body;
    this.isExternal = isExternal;
    this.isAsync = isAsync;
  }
}

class ResultAnnotation {
  readonly type: TypeNode | null;
  readonly isAsync: boolean;

  constructor(type: TypeNode | null, isAsync: boolean) {
    this.type = type;
    this.isAsync = isAsync;
  }
}

class ParamListResult {
  readonly params: Parameter[];

  constructor(params: Parameter[]) {
    this.params = params;
  }
}

class FileDirectiveEvaluator {
  private diagnostics: CompilerDiagnostic[];

  constructor(diagnostics: CompilerDiagnostic[]) {
    this.diagnostics = diagnostics;
  }

  evaluateParentEvents(events: CompilerDirective[]): void {
    for (let i = 0; i < events.length; i++) {
      this.evaluateMergedEvent(events[i]);
    }
  }

  evaluateMergedEvent(event: CompilerDirective): void {
    const eventName = event.name;
    const trimmedArgument = event.trimmedArgument;
    if (eventName !== null && trimmedArgument.length > 0) {
      this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1045,
        '@' + eventName.text + " takes no argument, got: '" + trimmedArgument + "'",
        event.sourceRange));
    }
  }

  build(): FileDirectives {
    return FileDirectives.empty();
  }
}

export class Parser {
  private static readonly PREC_NONE: number = 0;
  private static readonly PREC_OR: number = 1;
  private static readonly PREC_AND: number = 2;
  private static readonly PREC_EQUALITY: number = 3;
  private static readonly PREC_RELATIONAL: number = 4;
  private static readonly PREC_ADDITIVE: number = 5;
  private static readonly PREC_MULTIPLICATIVE: number = 6;

  private tokens: Token[];
  private originalTokenIndices: number[] = [];
  private file: string;
  private diagnostics: CompilerDiagnostic[] = [];
  private inputEofToken: Token | null;
  private pos: number = 0;
  private directiveEvents: CompilerDirective[] = [];
  private evaluator: FileDirectiveEvaluator;
  private claimedEvents: CompilerDirective[] = [];
  private readonly v16Syntax: boolean;
  // Only an isolated annotation can scan for recovery without crossing into
  // an enclosing arrow, field, or declaration. It never publishes recovery.
  private standaloneTypeRecovery: boolean = false;
  private readonly expressionEnvelopes: Map<ExpressionNode, Span> = new Map<ExpressionNode, Span>();
  private readonly initializerEnvelopes: Map<ExpressionNode, Span> = new Map<ExpressionNode, Span>();

  constructor(tokens: Token[], file: string, directiveEvents: CompilerDirective[],
              v16Syntax: boolean = false) {
    this.tokens = tokens.slice();
    for (let i: number = 0; i < tokens.length; i++) {
      this.originalTokenIndices.push(i);
    }
    this.file = file;
    this.pos = 0;
    this.v16Syntax = v16Syntax;
    this.inputEofToken = Parser.findEofToken(this.tokens);
    if (directiveEvents !== null) {
      this.directiveEvents = this.directiveEvents.concat(directiveEvents);
    }
    this.evaluator = new FileDirectiveEvaluator(this.diagnostics);
  }

  static findEofToken(tokens: Token[]): Token | null {
    for (let i: number = tokens.length - 1; i >= 0; i--) {
      if (tokens[i].type === TokenType.EOF) {
        return tokens[i];
      }
    }
    return null;
  }

  // =======================================================================
  // Public API
  // =======================================================================

  // A standalone v1.6 annotation is not a class field or a recovered program.
  // Use the supplied source directly so core ranges include its original whitespace.
  static parseTypeAnnotation(source: string, file: string): TypeAnnotationParseResult {
    const lexed = new Lexer(source, file, false, true).tokenize();
    if (lexed.hasErrors()) return new TypeAnnotationParseResult(null, lexed.diagnostics);
    const parser = new Parser(lexed.tokens, file, lexed.directiveEvents, true);
    parser.standaloneTypeRecovery = true;
    const type = parser.parseType();
    const diagnostics = lexed.diagnostics.concat(parser.diagnostics);
    for (const diagnostic of diagnostics) {
      if (diagnostic.severity === 'error') return new TypeAnnotationParseResult(null, diagnostics);
    }
    if (type === null) throw new Error('Type parser failed without a diagnostic');
    if (!parser.isAtEnd()) {
      parser.expectedToken(DiagnosticCode.E1032, 'Expected end of type annotation', TokenType.EOF);
      return new TypeAnnotationParseResult(null, lexed.diagnostics.concat(parser.diagnostics));
    }
    return new TypeAnnotationParseResult(type, diagnostics);
  }

  // A fragment is one complete expression, not a recovered statement list.
  static parseExpressionFragment(source: string, file: string): ExpressionFragmentParseResult {
    const lexed = new Lexer(source, file, false, true).tokenize();
    if (lexed.hasErrors()) return new ExpressionFragmentParseResult(null, lexed.diagnostics);
    const parser = new Parser(lexed.tokens, file, lexed.directiveEvents, true);
    const expression = parser.parseExpression();
    const diagnostics = lexed.diagnostics.concat(parser.diagnostics);
    for (const diagnostic of diagnostics) {
      if (diagnostic.severity === 'error') return new ExpressionFragmentParseResult(null, diagnostics);
    }
    if (expression === null) throw new Error('Expression parser failed without a diagnostic');
    if (!parser.isAtEnd()) {
      parser.expectedToken(DiagnosticCode.E1037, 'Expected end of expression', TokenType.EOF);
      return new ExpressionFragmentParseResult(null, lexed.diagnostics.concat(parser.diagnostics));
    }
    return new ExpressionFragmentParseResult(expression, diagnostics);
  }

  parse(): ParseResult {
    this.evaluator.evaluateParentEvents(this.directiveEvents);

    const statements: StatementNode[] = [];

    while (!this.isAtEnd()) {
      const diagCountBefore = this.diagnostics.length;
      const stmt = this.parseStatement();
      if (stmt !== null) {
        this.checkStatementTerminator(stmt, diagCountBefore);
        statements.push(stmt);
      }
    }

    this.sweepUnclaimedAndUnanchored();

    let progSpan: Span;
    if (statements.length === 0) {
      progSpan = new Span(this.file, 1 as number, 1 as number, 1 as number, 1 as number, 0 as number, 0 as number);
    } else {
      const first = statements[0];
      const last = statements[statements.length - 1];
      progSpan = this.spanBetweenSpans(first.span, last.span);
    }

    const program = new ProgramNode(progSpan, statements.slice(), this.evaluator.build());
    return new ParseResult(program, this.diagnostics.slice(), this.expressionEnvelopes,
      this.initializerEnvelopes);
  }

  // =======================================================================
  // Directive binding (D4)
  // =======================================================================

  private isDeclarationFile(): boolean {
    return this.file !== null && this.file.endsWith('.d.deal');
  }

  private claimAnchoredAt(tokenIndex: number): CompilerDirective[] {
    const type = this.peek().type;
    if (type !== TokenType.EXPORT && type !== TokenType.CLASS
        && type !== TokenType.FUNCTION && type !== TokenType.ASYNC) {
      return [];
    }
    const anchored: CompilerDirective[] = [];
    for (let i = 0; i < this.directiveEvents.length; i++) {
      const e = this.directiveEvents[i];
      if (e.declarationAnchorTokenIndex !== null
          && e.declarationAnchorTokenIndex === this.originalTokenIndices[tokenIndex]
          && !this.isClaimed(e)) {
        anchored.push(e);
      }
    }
    return anchored;
  }

  private isClaimed(e: CompilerDirective): boolean {
    for (let i = 0; i < this.claimedEvents.length; i++) {
      if (this.claimedEvents[i] === e) {
        return true;
      }
    }
    return false;
  }

  private applyBinding(stmt: StatementNode | null, anchored: CompilerDirective[]): StatementNode | null {
    if (anchored.length === 0 || stmt === null) {
      return stmt;
    }
    if (stmt instanceof ExportDeclaration && stmt.declaration instanceof ClassDeclaration) {
      const cd = stmt.declaration as ClassDeclaration;
      const dirs = cd.directives.slice();
      let changed = false;
      for (let i = 0; i < anchored.length; i++) {
        const e = anchored[i];
        this.claimedEvents.push(e);
        if (e.name === DirectiveName.JSONABLE) {
          if (!this.isDeclarationFile()) {
            dirs.push(DeclarationDirective.JSONABLE);
            changed = true;
          }
        }
      }
      if (!changed) {
        return stmt;
      }
      const newCd = new ClassDeclaration(cd.span, cd.name, cd.fields, dirs);
      return new ExportDeclaration(stmt.span, newCd);
    }
    for (let i = 0; i < anchored.length; i++) {
      const e = anchored[i];
      if (e.name === DirectiveName.JSONABLE) {
        this.errorJsonable(e);
        this.claimedEvents.push(e);
      } else {
        this.claimedEvents.push(e);
      }
    }
    return stmt;
  }

  private sweepUnclaimedAndUnanchored(): void {
    for (let i = 0; i < this.directiveEvents.length; i++) {
      const e = this.directiveEvents[i];
      if (this.isClaimed(e)) {
        continue;
      }
      if (e.name === DirectiveName.JSONABLE) {
        this.errorJsonable(e);
      }
    }
  }

  private errorJsonable(e: CompilerDirective): void {
    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1043,
      "@jsonable directive is only valid on 'export class'", e.sourceRange));
  }

  // =======================================================================
  // Statement parsing
  // =======================================================================

  private parseStatement(): StatementNode | null {
    const startIndex = this.pos;
    const anchored = this.claimAnchoredAt(startIndex);

    const type = this.peek().type;
    let stmt: StatementNode | null = null;
    if (type === TokenType.LBRACE) {
      stmt = this.parseBlock();
    } else if (type === TokenType.CLASS) {
      stmt = this.parseClassDeclaration();
    } else if (type === TokenType.FUNCTION) {
      if (this.pos + 1 < this.tokens.length
          && Parser.isIdentifier(this.tokens[this.pos + 1].type)
          && this.pos + 2 < this.tokens.length
          && this.tokens[this.pos + 2].type === TokenType.LPAREN) {
        stmt = this.parseFunctionDeclaration();
      } else {
        this.functionExpressionStatementError();
        stmt = this.parseExpressionStatement();
      }
    } else if (type === TokenType.ASYNC) {
      if (this.pos + 1 < this.tokens.length
          && this.tokens[this.pos + 1].type === TokenType.FUNCTION
          && this.pos + 2 < this.tokens.length
          && Parser.isIdentifier(this.tokens[this.pos + 2].type)
          && this.pos + 3 < this.tokens.length
          && this.tokens[this.pos + 3].type === TokenType.LPAREN) {
        stmt = this.parseFunctionDeclaration();
      } else {
        if (this.pos + 1 < this.tokens.length && this.tokens[this.pos + 1].type === TokenType.FUNCTION) {
          this.functionExpressionStatementError();
        }
        stmt = this.parseExpressionStatement();
      }
    } else if (type === TokenType.LET || type === TokenType.CONST) {
      stmt = this.parseVariableDeclaration();
    } else if (type === TokenType.RETURN) {
      stmt = this.parseReturnStatement();
    } else if (type === TokenType.IF) {
      stmt = this.parseIfStatement();
    } else if (type === TokenType.WHILE) {
      stmt = this.parseWhileStatement();
    } else if (type === TokenType.FOR) {
      stmt = this.parseForOfStatement();
    } else if (type === TokenType.BREAK) {
      stmt = this.parseBreakStatement();
    } else if (type === TokenType.CONTINUE) {
      stmt = this.parseContinueStatement();
    } else if (type === TokenType.IMPORT) {
      stmt = this.parseImportDeclaration();
    } else if (type === TokenType.EXPORT) {
      stmt = this.parseExportDeclaration();
    } else if (type === TokenType.DELETE) {
      stmt = this.parseDeleteStatement();
    } else if (type === TokenType.TRY) {
      stmt = this.parseTryStatement();
    } else if (type === TokenType.THROW) {
      stmt = this.parseThrowStatement();
    } else if (type === TokenType.SEMICOLON) {
      this.error(DiagnosticCode.E1059, "Unexpected ';'", this.peek());
      this.advance();
      stmt = null;
    } else if (type === TokenType.EOF) {
      stmt = null;
    } else if (type === TokenType.RBRACE) {
      this.advance();
      this.error(DiagnosticCode.E1041, "Unexpected '}'", this.previous());
      stmt = null;
    } else {
      stmt = this.parseExpressionStatement();
    }
    if (stmt !== null) {
      stmt = this.applyBinding(stmt, anchored);
    }
    return stmt;
  }

  private parseBlock(): Block {
    const lbrace = this.expect(TokenType.LBRACE, DiagnosticCode.E1005, "Expected '{'");
    if (lbrace === null) {
      this.synchronize();
      return this.emptyBlock();
    }

    const statements: StatementNode[] = [];
    while (!this.isAtEnd() && this.peek().type !== TokenType.RBRACE) {
      const diagCountBefore = this.diagnostics.length;
      const statementStart = this.peek();
      const stmt = this.parseStatement();
      if (stmt !== null) {
        if (this.v16Syntax
            && (stmt instanceof FunctionDeclaration || stmt instanceof ExportDeclaration)) {
          this.subsetError(DiagnosticCode.E1042,
            'Function declarations and exports are module-level only', statementStart,
            'declaration-placement', 'module-level function declaration or export',
            'Choose an intended module-level declaration or a local function-valued binding; moving code may change captures and is not an automatic repair.');
        }
        this.checkStatementTerminator(stmt, diagCountBefore);
        statements.push(stmt);
      }
    }

    let rbrace: Token;
    if (this.match(TokenType.RBRACE)) {
      rbrace = this.previous();
    } else {
      this.missingCloser(TokenType.RBRACE, DiagnosticCode.E1006, "Expected '}'", lbrace);
      rbrace = this.previousOrCurrent();
    }
    return new Block(this.spanBetween(lbrace, rbrace), statements.slice());
  }

  private parseClassDeclaration(): StatementNode | null {
    const classToken = this.advance();
    const nameToken = this.expect(TokenType.IDENTIFIER, DiagnosticCode.E1007, "Expected class name after 'class'");
    if (nameToken === null) {
      this.synchronize();
      return null;
    }

    const lbrace = this.expect(TokenType.LBRACE, DiagnosticCode.E1005, "Expected '{' after class name");
    if (lbrace === null) {
      this.synchronize();
      return null;
    }

    const fields: ClassField[] = [];
    while (!this.isAtEnd() && this.peek().type !== TokenType.RBRACE) {
      const field = this.parseClassField();
      if (field !== null) {
        fields.push(field);
      } else {
        this.synchronizeTo(TokenType.RBRACE, TokenType.IDENTIFIER);
        if (this.peek().type === TokenType.RBRACE) {
          break;
        }
        if (this.peek().type !== TokenType.IDENTIFIER) {
          break;
        }
      }
    }

    let rbrace: Token;
    if (this.match(TokenType.RBRACE)) {
      rbrace = this.previous();
    } else {
      this.missingCloser(TokenType.RBRACE, DiagnosticCode.E1006, "Expected '}' at end of class body", lbrace);
      rbrace = this.previousOrCurrent();
    }
    return new ClassDeclaration(this.spanBetween(classToken, rbrace),
      nameToken.lexeme, fields.slice(), []);
  }

  private parseClassField(): ClassField | null {
    const start = this.peek();
    const next = this.tokens[Math.min(this.pos + 1, this.tokens.length - 1)];
    const readonly = this.peek().lexeme === 'readonly' && Parser.isPropertyName(next);
    if (readonly) this.advance();
    if (!Parser.isPropertyName(this.peek())) {
      this.error(DiagnosticCode.E1007, 'Expected field name (identifier)', this.peek());
      this.advance();
      return null;
    }
    const nameToken = this.advance();
    if (nameToken.lexeme === 'constructor') {
      if (this.v16Syntax) {
        this.subsetError(DiagnosticCode.E1042, "Class fields cannot be named 'constructor'",
          nameToken, 'constructor-field', 'class field name other than constructor',
          'DEAL classes declare nominal record fields, not constructors or methods; choose the intended data field name.');
      } else {
        this.error(DiagnosticCode.E1042, "Class fields cannot be named 'constructor'", nameToken);
      }
    }
    const optional = this.match(TokenType.QUESTION);

    if (this.expect(TokenType.COLON, DiagnosticCode.E1008, "Expected ':' after field name") === null) {
      return null;
    }
    const type = this.parseType();
    if (type === null) {
      return null;
    }

    const nullable = type instanceof NullableType;

    const diagCountBefore = this.diagnostics.length;
    if (this.match(TokenType.EQ_SIGN)) {
      if (this.v16Syntax) {
        this.subsetError(DiagnosticCode.E1007, 'Class field initializers are not supported',
          this.previous(), 'field-initializer',
          'class field type and presence declaration without an initializer',
          'Supply intended field values at construction sites; deleting or relocating an initializer may change behavior and is not inferred.');
      } else {
        this.error(DiagnosticCode.E1007, 'Class field initializers are not supported', this.previous());
      }
      this.parseExpression();
    }
    this.optionalSemicolon();
    this.checkTerminator(diagCountBefore);

    const sp = this.spanBetween(start, this.previousOrCurrent());
    return new ClassField(sp, nameToken.lexeme, optional, nullable, type, readonly);
  }

  private parseFunctionDeclaration(): StatementNode | null {
    const isAsync = this.match(TokenType.ASYNC);
    const startToken = isAsync ? this.previous() : this.peek();
    if (isAsync && this.peek().line !== startToken.line) {
      if (this.v16Syntax) {
        this.lineTerminatorError('No line terminator between async and function', 'async-function', startToken);
      } else {
        this.error(DiagnosticCode.E1007, 'No line terminator between async and function', this.peek());
      }
    }
    this.advance(); // consumes FUNCTION
    const nameToken = this.expect(TokenType.IDENTIFIER, DiagnosticCode.E1007, "Expected function name after 'function'");
    if (nameToken === null) {
      this.synchronize();
      return null;
    }

    const suffix = this.parseFunctionSuffix("Expected '(' after function name",
      "Expected ':' return type annotation", true, false);
    if (suffix === null) {
      return null;
    }

    const sp = this.spanBetween(startToken, this.previousOrCurrent());
    if (isAsync !== suffix.isAsync && !suffix.isExternal) {
      if (this.v16Syntax) {
        this.resultNotationError(startToken, isAsync);
      } else {
        this.error(DiagnosticCode.E1011,
          'Async implementations require Promise result notation; sync implementations forbid it',
          startToken);
      }
    }
    if (isAsync && suffix.isExternal) {
      if (this.v16Syntax) {
        this.subsetError(DiagnosticCode.E1011, 'External declarations must omit async', startToken,
          'external-async', 'external declaration without async implementation marker',
          'External declarations express async results using Promise<T> without the async implementation marker.');
      } else {
        this.error(DiagnosticCode.E1011, 'External declarations must omit async', startToken);
      }
    }
    return new FunctionDeclaration(sp, nameToken.lexeme,
      suffix.params, suffix.returnType, suffix.body, suffix.isAsync, suffix.isExternal);
  }

  private parseFunctionSuffix(lparenMessage: string, returnTypeMessage: string,
                              allowExternal: boolean,
                              allowUntypedParameters: boolean): FunctionSuffix | null {
    const lparen = this.expect(TokenType.LPAREN, DiagnosticCode.E1009, lparenMessage);
    if (this.v16Syntax && lparen === null) {
      this.synchronize();
      return null;
    }
    const paramResult = this.parseParameterList(allowUntypedParameters || this.v16Syntax);
    if (this.v16Syntax && allowExternal) {
      for (const parameter of paramResult.params) {
        if (parameter.type === null) {
          this.error(DiagnosticCode.E1008, 'Function declarations require parameter annotations', this.peek());
        }
      }
    }
    if (this.v16Syntax && lparen !== null) {
      this.expectCloser(TokenType.RPAREN, DiagnosticCode.E1010, "Expected ')' after function parameters", lparen);
    } else {
      this.expect(TokenType.RPAREN, DiagnosticCode.E1010, "Expected ')' after function parameters");
    }

    if (!this.match(TokenType.COLON)) {
      if (this.v16Syntax) {
        this.subsetError(DiagnosticCode.E1011,
          'Function result annotation is required; declare the intended result type', this.peek(),
          'function-result', ': result type',
          'Annotate the intended result explicitly; void permits no value return, and async implementations require Promise<R>.',
          new LanguageDifference('TYPESCRIPT', 'DIFFERENT_SEMANTICS', 'explicit-function-result'));
        if (this.peek().type === TokenType.LBRACE) { this.parseBlock(); } else { this.synchronize(); }
      } else {
        this.error(DiagnosticCode.E1011, returnTypeMessage, this.peek());
        this.synchronize();
      }
      return null;
    }
    const result = this.parseResultAnnotation();
    const returnType = result.type;
    if (returnType === null) {
      this.synchronize();
      return null;
    }

    let body: Block;
    let isExternal = false;
    if (this.peek().type === TokenType.LBRACE) {
      body = this.parseBlock();
    } else if (allowExternal && this.match(TokenType.SEMICOLON)) {
      body = new Block(this.spanOf(this.previous()), []);
      isExternal = true;
    } else {
      this.error(DiagnosticCode.E1012, "Expected '{' for function body", this.peek());
      body = this.emptyBlock();
      this.synchronize();
    }
    return new FunctionSuffix(paramResult.params, returnType, body, isExternal, result.isAsync);
  }

  private parseResultAnnotation(): ResultAnnotation {
    if (this.peek().type === TokenType.IDENTIFIER && this.peek().lexeme === 'Promise') {
      this.advance();
      this.expect(TokenType.LT, DiagnosticCode.E1032, "Expected '<' after Promise");
      const result = this.parseType();
      this.expect(TokenType.GT, DiagnosticCode.E1032, "Expected '>' after Promise result");
      return new ResultAnnotation(result, true);
    }
    return new ResultAnnotation(this.parseType(), false);
  }

  private parseVariableDeclaration(): StatementNode | null {
    const letToken = this.advance();
    const nameToken = this.expect(TokenType.IDENTIFIER, DiagnosticCode.E1007,
      "Expected variable name after '" + letToken.lexeme + "'");
    if (nameToken === null) {
      this.synchronize();
      return null;
    }

    let typeAnnotation: TypeNode | null = null;
    if (this.match(TokenType.COLON)) {
      typeAnnotation = this.parseType();
    }

    let init: ExpressionNode | null = null;
    if (this.match(TokenType.EQ_SIGN)) {
      const start = this.peek();
      init = this.parseExpression();
      if (init === null) {
        this.synchronize();
        return null;
      }
      // The expression's own envelope must cover the entire consumed initializer.
      // For example, existing grouped assertion type spans can omit a final
      // parenthesis; do not silently print a partial expression or guess a fix.
      const span = this.expressionSpan(init);
      if (span.startScalarOffset === start.startScalarOffset
          && span.endScalarOffset === this.previous().endScalarOffset()) {
        this.initializerEnvelopes.set(init, span);
      }
    } else if (letToken.type === TokenType.CONST || typeAnnotation === null) {
      this.subsetError(DiagnosticCode.E1013,
        'A binding without an initializer requires let and an annotation', this.peek(),
        'binding-initializer', 'annotated let or initialized binding',
        'Assign the intended value before every read or capturing closure creation; no default is inferred.');
      this.synchronize();
      return null;
    }

    this.optionalSemicolon();

    const sp = this.spanBetween(letToken, this.previousOrCurrent());
    return new VariableDeclaration(sp, nameToken.lexeme, typeAnnotation, init,
      letToken.type === TokenType.CONST);
  }

  private parseReturnStatement(): StatementNode | null {
    const retToken = this.advance();

    let expr: ExpressionNode | null = null;
    if (!this.isAtEnd() && Parser.canStartExpression(this.peek().type)) {
      if (this.peek().line !== retToken.line) {
        if (this.v16Syntax) {
          this.lineTerminatorError('No line terminator between return and its operand', 'return-operand', retToken);
        } else {
          this.error(DiagnosticCode.E1007, 'No line terminator between return and its operand', this.peek());
        }
      }
      expr = this.parseExpression();
    }
    this.optionalSemicolon();

    const sp = this.spanBetween(retToken, this.previousOrCurrent());
    return new ReturnStatement(sp, expr);
  }

  private parseIfStatement(): StatementNode | null {
    const ifToken = this.advance();

    this.expect(TokenType.LPAREN, DiagnosticCode.E1014, "Expected '(' after 'if'");
    const condition = this.parseExpression();
    if (condition === null) {
      this.synchronize();
      return null;
    }
    this.expect(TokenType.RPAREN, DiagnosticCode.E1015, "Expected ')' after if condition");

    const thenBlock = this.v16Syntax ? this.parseControlBody() : this.parseBlock();

    let elseBranch: ElseIfBranch | ElseBlockBranch | null = null;
    if (this.match(TokenType.ELSE)) {
      if (this.peek().type === TokenType.IF) {
        const elseIfStmt = this.parseIfStatement();
        if (elseIfStmt instanceof IfStatement) {
          elseBranch = new ElseIfBranch(elseIfStmt as IfStatement);
        }
      } else if (this.v16Syntax) {
        elseBranch = new ElseBlockBranch(this.parseControlBody());
      } else if (this.peek().type === TokenType.LBRACE) {
        const elseBlock = this.parseBlock();
        elseBranch = new ElseBlockBranch(elseBlock);
      } else {
        this.error(DiagnosticCode.E1016, "Expected 'if' or '{' after 'else'", this.peek());
      }
    }

    const sp = this.spanBetween(ifToken, this.previousOrCurrent());
    return new IfStatement(sp, condition, thenBlock, elseBranch);
  }

  private parseWhileStatement(): StatementNode | null {
    const whileToken = this.advance();

    this.expect(TokenType.LPAREN, DiagnosticCode.E1014, "Expected '(' after 'while'");
    const condition = this.parseExpression();
    if (condition === null) {
      this.synchronize();
      return null;
    }
    this.expect(TokenType.RPAREN, DiagnosticCode.E1015, "Expected ')' after while condition");

    const body = this.parseBlock();

    const sp = this.spanBetween(whileToken, this.previousOrCurrent());
    return new WhileStatement(sp, condition, body);
  }

  private parseControlBody(): Block {
    if (this.peek().type === TokenType.LBRACE) { return this.parseBlock(); }
    const before = this.diagnostics.length;
    const start = this.peek();
    if (start.type === TokenType.LET || start.type === TokenType.CONST
        || start.type === TokenType.CLASS || start.type === TokenType.FUNCTION
        || start.type === TokenType.IMPORT || start.type === TokenType.EXPORT
        || start.type === TokenType.ASYNC && this.pos + 1 < this.tokens.length
          && this.tokens[this.pos + 1].type === TokenType.FUNCTION) {
      this.subsetError(DiagnosticCode.E1042, 'Unbraced control-flow bodies cannot contain declarations', start,
        'unbraced-declaration', 'statement or explicit block',
        'Put declarations inside an explicit block; no implicit lexical declaration scope is introduced.');
    }
    if (start.type === TokenType.RBRACE || start.type === TokenType.ELSE || this.isAtEnd()) {
      this.error(DiagnosticCode.E1037, 'Expected control-flow body', start);
      return this.emptyBlock();
    }
    const statement = this.parseStatement();
    if (statement === null) { return this.emptyBlock(); }
    this.checkStatementTerminator(statement, before);
    return new Block(statement.span, [statement]);
  }

  private parseForHeader(forToken: Token): StatementNode {
    let initializer: StatementNode | null = null;
    if (this.peek().type === TokenType.LET || this.peek().type === TokenType.CONST) {
      initializer = this.parseVariableDeclaration();
      if (this.previous().type !== TokenType.SEMICOLON) {
        this.expect(TokenType.SEMICOLON, DiagnosticCode.E1053, "Expected ';' after for initializer");
      }
    } else {
      if (this.peek().type !== TokenType.SEMICOLON) {
        const expression = this.parseExpression();
        if (expression !== null) { initializer = new ExpressionStatement(expression.span, expression); }
      }
      this.expect(TokenType.SEMICOLON, DiagnosticCode.E1053, "Expected ';' after for initializer");
    }
    const condition = this.peek().type === TokenType.SEMICOLON ? null : this.parseExpression();
    this.expect(TokenType.SEMICOLON, DiagnosticCode.E1053, "Expected ';' after for condition");
    const update = this.peek().type === TokenType.RPAREN ? null : this.parseExpression();
    this.expect(TokenType.RPAREN, DiagnosticCode.E1015, "Expected ')' after for header");
    const body = this.parseControlBody();
    return new ForStatement(this.spanBetween(forToken, this.previousOrCurrent()),
      initializer, condition, update, body);
  }

  private parseForOfStatement(): StatementNode | null {
    const forToken = this.advance();
    this.expect(TokenType.LPAREN, DiagnosticCode.E1014, "Expected '(' after 'for'");
    let nesting = 0;
    for (let i = this.pos; i < this.tokens.length; i++) {
      const kind = this.tokens[i].type;
      if (kind === TokenType.RPAREN && nesting === 0) { break; }
      if (kind === TokenType.SEMICOLON && nesting === 0) { return this.parseForHeader(forToken); }
      if (kind === TokenType.LPAREN || kind === TokenType.LBRACE || kind === TokenType.LBRACKET) { nesting++; }
      if (kind === TokenType.RPAREN || kind === TokenType.RBRACE || kind === TokenType.RBRACKET) { nesting--; }
    }
    const isConst = this.match(TokenType.CONST);
    if (!isConst) {
      this.expect(TokenType.LET, DiagnosticCode.E1007, "Expected 'let' or 'const' in for-of loop");
    }
    const name = this.expect(TokenType.IDENTIFIER, DiagnosticCode.E1007, 'Expected iteration variable name');
    if (name === null) {
      this.synchronize();
      return null;
    }
    let type: TypeNode | null = null;
    if (this.match(TokenType.COLON)) {
      if (this.v16Syntax) {
        this.subsetError(DiagnosticCode.E1013,
          'For-of bindings must not have a type annotation', this.previous(),
          'for-of-annotation', 'unannotated iteration binding',
          'DEAL derives the iteration binding type from the checked iterable. See docs/spec-v1.6.md#for-of; example: for (let item of values) { consume(item); }. Choose the intended iterable; no element type is invented.');
      } else {
        this.error(DiagnosticCode.E1013, 'For-of bindings must not have a type annotation', this.previous());
      }
      this.parseType();
    }
    if (!this.match(TokenType.OF)) {
      this.error(DiagnosticCode.E1013, "Expected 'of'; C-style for loops are not supported", this.peek());
      this.synchronize();
      return null;
    }
    const iterable = this.parseExpression();
    if (iterable === null) {
      this.synchronize();
      return null;
    }
    this.expect(TokenType.RPAREN, DiagnosticCode.E1015, "Expected ')' after for-of iterable");
    const body = this.parseBlock();
    return new ForOfStatement(this.spanBetween(forToken, this.previousOrCurrent()),
      name.lexeme, type, iterable, body, isConst);
  }

  private parseBreakStatement(): StatementNode {
    const t = this.advance();
    this.optionalSemicolon();
    return new BreakStatement(this.spanOf(t));
  }

  private parseContinueStatement(): StatementNode {
    const t = this.advance();
    this.optionalSemicolon();
    return new ContinueStatement(this.spanOf(t));
  }

  private parseImportDeclaration(): StatementNode | null {
    const importToken = this.advance();

    if (!this.match(TokenType.STAR)) {
      if (this.v16Syntax) {
        this.rejectedSubset(DiagnosticCode.E1019,
          'Only namespace imports are supported; write import * as alias from a module path',
          this.peek(), 'namespace-import', 'import * as alias from a module path string',
          'DEAL supports namespace imports, not named/default imports. See docs/spec-v1.6.md#import-forms-and-import-typing; example: import * as api from "./module";. Choose the intended alias and module explicitly; no replacement import or exported name is inferred.',
          'import-form');
        this.recoverUnsupportedStatement();
      } else {
        this.error(DiagnosticCode.E1019,
          "Expected '*' after 'import' (only namespace imports supported)", this.peek());
        this.synchronize();
      }
      return null;
    }
    if (!this.match(TokenType.AS)) {
      this.error(DiagnosticCode.E1020, "Expected 'as' after '*' in import", this.peek());
      this.synchronize();
      return null;
    }
    const aliasToken = this.expect(TokenType.IDENTIFIER, DiagnosticCode.E1021, 'Expected import alias name');
    if (aliasToken === null) {
      this.synchronize();
      return null;
    }

    if (!this.match(TokenType.FROM)) {
      this.error(DiagnosticCode.E1022, "Expected 'from' after import alias", this.peek());
      this.synchronize();
      return null;
    }
    const pathToken = this.expect(TokenType.STRING_LITERAL, DiagnosticCode.E1023,
      "Expected module path string literal after 'from'");
    if (pathToken === null) {
      this.synchronize();
      return null;
    }

    const modulePath = Parser.unescapeString(pathToken.lexeme);

    this.optionalSemicolon();
    const sp = this.spanBetween(importToken, this.previousOrCurrent());
    return new ImportDeclaration(sp, aliasToken.lexeme, modulePath);
  }

  private parseExportDeclaration(): StatementNode | null {
    const exportToken = this.advance();
    let declaration: StatementNode | null;

    const nextType = this.peek().type;
    if (nextType === TokenType.FUNCTION || nextType === TokenType.ASYNC) {
      declaration = this.parseFunctionDeclaration();
    } else if (nextType === TokenType.CLASS) {
      declaration = this.parseClassDeclaration();
    } else {
      if (this.v16Syntax) {
        this.rejectedSubset(DiagnosticCode.E1024,
          'Only function and class declarations can be exported; default, value and re-exports are unsupported',
          this.peek(), 'export-form', 'export function or export class',
          'Export a declared function or class from its defining module and import its namespace; no default binding, exported variable or forwarding module is inferred.',
          'export-form');
        if (this.peek().type === TokenType.LET || this.peek().type === TokenType.CONST) { this.advance(); }
        this.recoverUnsupportedStatement();
      } else {
        this.error(DiagnosticCode.E1024,
          "'export' must be followed by 'function', 'async function', or 'class'", this.peek());
        this.synchronize();
      }
      return null;
    }

    if (declaration === null) {
      return null;
    }

    const sp = this.spanBetween(exportToken, this.previousOrCurrent());
    return new ExportDeclaration(sp, declaration);
  }

  private parseDeleteStatement(): StatementNode | null {
    const deleteToken = this.advance();

    const target = this.parseExpression();
    if (target === null) {
      this.synchronize();
      return null;
    }

    const storage = target instanceof OptionalChainExpr ? target.expression : target;
    if (!(storage instanceof MemberAccessExpr) && !(storage instanceof IndexExpr)) {
      this.errorOnNode(DiagnosticCode.E1025,
        'Delete target must be a member access (obj.field) or index access (arr[idx])', target);
    }

    this.optionalSemicolon();
    const sp = this.spanBetween(deleteToken, this.previousOrCurrent());
    return new DeleteStatement(sp, target);
  }

  private parseTryStatement(): StatementNode | null {
    const tryToken = this.advance();
    const tryBlock = this.parseBlock();
    if (this.v16Syntax && this.peek().type === TokenType.IDENTIFIER && this.peek().lexeme === 'finally') {
      this.rejectFinally();
      return null;
    }

    if (!this.match(TokenType.CATCH)) {
      this.error(DiagnosticCode.E1026, "Expected 'catch' after try block", this.peek());
      this.synchronize();
      return null;
    }

    this.expect(TokenType.LPAREN, DiagnosticCode.E1027, "Expected '(' after 'catch'");
    const catchVarToken = this.expect(TokenType.IDENTIFIER, DiagnosticCode.E1028, 'Expected catch variable name');
    if (catchVarToken === null) {
      this.synchronize();
      return null;
    }
    this.expect(TokenType.RPAREN, DiagnosticCode.E1015, "Expected ')' after catch variable");

    const catchBlock = this.parseBlock();
    if (this.v16Syntax && this.peek().type === TokenType.IDENTIFIER && this.peek().lexeme === 'finally') {
      this.rejectFinally();
    }

    const sp = this.spanBetween(tryToken, this.previousOrCurrent());
    return new TryStatement(sp, tryBlock, catchVarToken.lexeme,
      this.spanOf(catchVarToken), catchBlock);
  }

  private rejectFinally(): void {
    const keyword = this.advance();
    this.rejectedSubset(DiagnosticCode.E1042,
      'Finally blocks are not supported; make cleanup control flow explicit', keyword,
      'finally', 'supported DEAL syntax',
      'Handle intended success and failure cleanup explicitly with try/catch; preserve returns and rethrows rather than deleting cleanup.',
      'finally');
    if (this.peek().type === TokenType.LBRACE) {
      this.parseBlock();
    }
  }

  private parseThrowStatement(): StatementNode | null {
    const throwToken = this.advance();
    if (this.peek().line !== throwToken.line) {
      if (this.v16Syntax) {
        this.lineTerminatorError('No line terminator between throw and its operand', 'throw-operand', throwToken);
      } else {
        this.error(DiagnosticCode.E1007, 'No line terminator between throw and its operand', this.peek());
      }
    }

    const expr = this.parseExpression();
    if (expr === null) {
      this.synchronize();
      return null;
    }

    this.optionalSemicolon();
    const sp = this.spanBetween(throwToken, this.previousOrCurrent());
    return new ThrowStatement(sp, expr);
  }

  private parseExpressionStatement(): StatementNode | null {
    const expr = this.parseExpression();
    if (expr === null) {
      this.synchronize();
      return null;
    }

    const semicolon = this.v16Syntax && this.match(TokenType.SEMICOLON);
    if (!semicolon) { this.optionalSemicolon(); }
    const statementSpan = semicolon
      ? this.spanBetweenSpans(this.expressionSpan(expr), this.spanOf(this.previous()))
      : this.expressionSpan(expr);
    return new ExpressionStatement(statementSpan, expr);
  }

  // =======================================================================
  // Type parsing
  // =======================================================================

  private parseType(): TypeNode | null {
    if (this.peek().type === TokenType.LPAREN) {
      const funcType = this.tryParseFunctionTypeNode();
      if (funcType !== null) {
        return funcType;
      }
    }
    return this.parseNullableType();
  }

  private tryParseFunctionTypeNode(): TypeNode | null {
    // An opening parenthesis cannot name a parameter. Do not recover across
    // a grouped type and consume the enclosing arrow as this type's arrow.
    if (this.standaloneTypeRecovery && this.pos + 1 < this.tokens.length
        && this.tokens[this.pos + 1].type === TokenType.LPAREN) return null;
    const savedPos = this.pos;
    const diagSize = this.diagnostics.length;

    const lparen = this.advance();

    const params: FunctionTypeParam[] = [];

    if (this.peek().type !== TokenType.RPAREN) {
      if (this.peek().type === TokenType.ELLIPSIS) {
        this.restParameterError(
          'Rest parameters are not supported (function types carry no rest arm)');
        this.skipRestArmTokens();
      } else {
        const first = this.parseFunctionTypeParam();
        if (first !== null) {
          params.push(first);
        } else if (this.standaloneTypeRecovery) {
          this.recoverFunctionTypeParameter();
        }

        while (this.match(TokenType.COMMA)) {
          if (this.peek().type === TokenType.RPAREN) {
            if (!this.v16Syntax) {
              this.error(DiagnosticCode.E1054, 'Trailing comma in parameter list is not allowed', this.peek());
            }
            break;
          }
          if (this.peek().type === TokenType.ELLIPSIS) {
            this.restParameterError(
              'Rest parameters are not supported (function types carry no rest arm)');
            this.skipRestArmTokens();
            break;
          }
          const param = this.parseFunctionTypeParam();
          if (param !== null) {
            params.push(param);
          } else if (this.standaloneTypeRecovery) {
            this.recoverFunctionTypeParameter();
          } else if (!this.v16Syntax || this.peek().type !== TokenType.COMMA) {
            break;
          }
        }
      }
    }

    if (!this.match(TokenType.RPAREN) || !this.match(TokenType.ARROW)) {
      this.pos = savedPos;
      while (this.diagnostics.length > diagSize) {
        this.diagnostics.pop();
      }
      return null;
    }

    const result = this.parseResultAnnotation();
    let returnType = result.type;
    if (returnType === null) {
      returnType = new NamedType(this.spanOf(this.previousOrCurrent()), 'void');
    }

    return new FunctionTypeNode(this.spanBetween(lparen, this.previousOrCurrent()),
      params.slice(), returnType, result.isAsync);
  }

  private parseFunctionTypeParam(): FunctionTypeParam | null {
    const nameToken = this.expect(TokenType.IDENTIFIER, DiagnosticCode.E1029,
      'Expected parameter name in function type');
    if (nameToken === null) {
      return null;
    }

    if (!this.match(TokenType.COLON)) {
      if (this.v16Syntax) {
        this.expectedToken(DiagnosticCode.E1008, "Expected ':' after parameter name in function type", TokenType.COLON);
      } else {
        this.error(DiagnosticCode.E1008, "Expected ':' after parameter name in function type", this.peek());
      }
      return null;
    }
    const type = this.parseType();
    if (type === null) {
      return null;
    }

    return new FunctionTypeParam(this.spanBetween(nameToken, this.previousOrCurrent()),
      nameToken.lexeme, type);
  }

  // Local to the speculative function-type list. If the ')' and arrow are
  // not found, the caller still rolls back these diagnostics and tokens.
  private recoverFunctionTypeParameter(): void {
    let parentheses: number = 0;
    let brackets: number = 0;
    while (!this.isAtEnd()) {
      const kind = this.peek().type;
      if (kind === TokenType.LBRACE || kind === TokenType.RBRACE || kind === TokenType.SEMICOLON) return;
      if (parentheses === 0 && brackets === 0 && (kind === TokenType.COMMA || kind === TokenType.RPAREN)) return;
      if (kind === TokenType.LPAREN) parentheses++;
      else if (kind === TokenType.RPAREN) {
        if (parentheses === 0) return;
        parentheses--;
      } else if (kind === TokenType.LBRACKET) brackets++;
      else if (kind === TokenType.RBRACKET && brackets > 0) brackets--;
      this.advance();
    }
  }

  private skipRestArmTokens(): void {
    this.advance(); // ELLIPSIS
    if (this.match(TokenType.IDENTIFIER)) {
      this.match(TokenType.COLON);
      this.parseType();
    }
  }

  private parseNullableType(): TypeNode | null {
    if (this.peek().type === TokenType.NULL || Parser.isUndefinedToken(this.peek())) {
      const nullToken = this.advance();
      const nullType = this.parseArraySuffixes(new NamedType(this.spanOf(nullToken), nullToken.lexeme));
      if (Parser.isPlainNullish(nullType) && this.match(TokenType.PIPE)) {
        const inner = this.parseNullableType();
        if (inner === null) {
          return null;
        }
        return new NullableType(this.spanBetween(nullToken, this.previousOrCurrent()), inner,
          nullToken.lexeme === 'undefined');
      }
      return this.parseNullableSuffix(nullType);
    }

    const inner = this.parseArrayTypeNode();
    if (inner === null) {
      return null;
    }

    const result = this.parseNullableSuffix(inner);
    if (this.v16Syntax && this.peek().type === TokenType.AMPERSAND) {
      const intersection = this.advance();
      this.rejectedSubset(DiagnosticCode.E1042,
        'Intersection types are not supported; choose one declared type', intersection,
        'intersection-type', 'supported DEAL syntax',
        'Declare the intended nominal fields in one class; DEAL does not combine structural type contracts.',
        'intersection-type');
      this.parseType();
    }
    return result;
  }

  private static isPlainNullish(type: TypeNode): boolean {
    return type instanceof NamedType
      && ((type as NamedType).name === 'null' || (type as NamedType).name === 'undefined');
  }

  private static isUndefinedToken(token: Token): boolean {
    return token.type === TokenType.IDENTIFIER && token.lexeme === 'undefined';
  }

  private parseNullableSuffix(type: TypeNode): TypeNode {
    let inner = type;
    while (this.match(TokenType.PIPE)) {
      if (this.peek().type === TokenType.NULL || Parser.isUndefinedToken(this.peek())) {
        const member = this.advance();
        inner = new NullableType(
          this.spanBetween(this.tokenSpanStartOfType(inner), this.previousOrCurrent()),
          inner, member.lexeme === 'undefined');
      } else {
        if (this.v16Syntax) {
          this.rejectedSubset(DiagnosticCode.E1030,
            'Arbitrary unions are not supported; only null/undefined may widen a base type',
            this.peek(), 'nullable-member', 'null or undefined',
            'Choose one base type with optional null/undefined members, or an intentional unknown contract with checked extraction.',
            'arbitrary-union');
          this.parseArrayTypeNode();
        } else {
          this.error(DiagnosticCode.E1030, "Expected 'null' after '|' in nullable type", this.peek());
          break;
        }
      }
    }
    return inner;
  }

  private parseArrayTypeNode(): TypeNode | null {
    const start = this.peek();
    const next = this.tokens[Math.min(this.pos + 1, this.tokens.length - 1)];
    const readonly = start.lexeme === 'readonly' && (Parser.isIdentifier(next.type)
      || next.type === TokenType.LPAREN || next.type === TokenType.NULL);
    if (readonly) this.advance();
    const primary = this.parsePrimaryType();
    if (primary === null) {
      return null;
    }
    const type = this.parseArraySuffixes(primary);
    if (readonly) {
      if (type instanceof ArrayTypeNode) {
        return new ArrayTypeNode(this.spanBetween(start, this.previousOrCurrent()), type.elementType, true);
      }
      this.error(DiagnosticCode.E1031, 'readonly requires an array type', start);
    }
    return type;
  }

  private parseArraySuffixes(primary: TypeNode): TypeNode {
    let type = primary;
    while (this.match(TokenType.LBRACKET)) {
      if (this.v16Syntax) {
        this.expectCloser(TokenType.RBRACKET, DiagnosticCode.E1031, "Expected ']' in array type", this.previous());
      } else if (!this.match(TokenType.RBRACKET)) {
        this.error(DiagnosticCode.E1031, "Expected ']' in array type", this.peek());
      }
      type = new ArrayTypeNode(this.spanBetween(this.tokenSpanStartOfType(type), this.previousOrCurrent()), type);
    }
    return type;
  }

  private parsePrimaryType(): TypeNode | null {
    const tt = this.peek().type;

    if (this.standaloneTypeRecovery && (tt === TokenType.LBRACKET || tt === TokenType.LBRACE)) {
      const opener = this.advance();
      const tuple = tt === TokenType.LBRACKET;
      const feature = tuple ? 'tuple-type' : 'inline-object-type';
      this.rejectedSubset(DiagnosticCode.E1042, tuple
        ? 'Tuple types are not supported; choose an array or nominal class'
        : 'Inline object types are not supported; declare a nominal class with fields', opener,
        feature, 'supported DEAL syntax',
        'Use an array for one element type or a declared class for named typed fields; Record<string, unknown> requires checked extraction on reads.',
        feature);
      this.skipBalancedType(tt, tuple ? TokenType.RBRACKET : TokenType.RBRACE);
      return new NamedType(this.spanOf(opener), 'unknown');
    }
    if (this.standaloneTypeRecovery && (tt === TokenType.STRING_LITERAL || tt === TokenType.NUMBER_LITERAL
        || tt === TokenType.TRUE || tt === TokenType.FALSE || tt === TokenType.MINUS)) {
      const literal = this.advance();
      this.rejectedSubset(DiagnosticCode.E1042, 'Literal types are not supported; use string, number or boolean',
        literal, 'literal-type', 'supported DEAL syntax',
        'Choose the primitive type and validate any value-specific constraint explicitly; a primitive annotation is not a literal-value constraint.',
        'literal-type');
      if (tt === TokenType.MINUS && this.peek().type === TokenType.NUMBER_LITERAL) this.advance();
      return new NamedType(this.spanOf(literal), 'unknown');
    }

    if (tt === TokenType.LPAREN) {
      const lparen = this.advance();
      const inner = this.parseType();
      if (inner === null) {
        return null;
      }
      if (inner instanceof NamedType && (inner.name === 'void' || !this.v16Syntax && inner.name === 'never')) {
        this.error(DiagnosticCode.E1032, 'Parenthesized ' + inner.name + ' is not a data type', lparen);
      }
      if (this.v16Syntax) {
        this.expectCloser(TokenType.RPAREN, DiagnosticCode.E1015, "Expected ')' after type", lparen);
      } else if (!this.match(TokenType.RPAREN)) {
        this.error(DiagnosticCode.E1015, "Expected ')' after type", this.peek());
      }
      return inner;
    }

    if (tt === TokenType.NULL) {
      const t = this.advance();
      return new NamedType(this.spanOf(t), 'null');
    }

    if (Parser.isIdentifier(tt)) {
      const first = this.advance();
      if (this.standaloneTypeRecovery && this.peek().type === TokenType.LT
          && (first.lexeme === 'Array' || first.lexeme === 'Promise')) {
        const array = first.lexeme === 'Array';
        const feature = array ? 'array-generic-type' : 'promise-data-type';
        this.rejectedSubset(DiagnosticCode.E1042, array
          ? 'Array<T> is not supported; spell array types T[]'
          : 'Promise<T> is not a data type; use it only as an async result annotation', first,
          feature, 'supported DEAL syntax', array
            ? 'Use T[] or readonly T[] for the intended element type.'
            : 'Async operations require immediate await in async bodies; they cannot be stored, passed or inspected as data.',
          feature);
        this.advance();
        this.skipBalancedType(TokenType.LT, TokenType.GT);
        return new NamedType(this.spanOf(first), 'unknown');
      }
      if (first.lexeme === 'Record') {
        this.expect(TokenType.LT, DiagnosticCode.E1032, "Expected '<' after Record");
        const key = this.expect(TokenType.IDENTIFIER, DiagnosticCode.E1032, 'Expected string key type');
        this.expect(TokenType.COMMA, DiagnosticCode.E1032, "Expected ',' in Record type");
        const value = this.expect(TokenType.IDENTIFIER, DiagnosticCode.E1032, 'Expected unknown or string value type');
        this.expect(TokenType.GT, DiagnosticCode.E1032, "Expected '>' after Record type");
        if (key === null || key.lexeme !== 'string' || value === null
            || !(value.lexeme === 'unknown' || value.lexeme === 'string')) {
          this.rejectedSubset(DiagnosticCode.E1042,
            'Only Record<string, unknown> and Record<string, string> are supported', first,
            'record-type-parameters', 'supported DEAL syntax',
            'Record applications are closed builtins; choose a nominal class for fixed typed fields.',
            'record-type-parameters');
        }
        return new NamedType(this.spanBetween(first, this.previousOrCurrent()),
          value !== null && value.lexeme === 'string' ? 'Record<string, string>' : 'Record<string, unknown>');
      }

      if (this.peek().type === TokenType.DOT) {
        this.advance();
        const nameToken = this.expect(TokenType.IDENTIFIER,
          DiagnosticCode.E1032, "Expected type name after '.'");
        if (nameToken === null) {
          return new NamedType(this.spanOf(first), first.lexeme);
        }
        if (this.peek().type === TokenType.DOT) {
          const message = 'Type names admit at most one module or class qualifier component';
          if (this.v16Syntax) {
            this.subsetError(DiagnosticCode.E1058, message, this.peek(),
              'type-qualifier', 'unqualified type or one module/class qualifier',
              'Select the intended visible type and exact provider; no import or provider substitution is inferred.');
          } else {
            this.error(DiagnosticCode.E1058, message, this.peek());
          }
          while (this.peek().type === TokenType.DOT) {
            this.advance();
            if (this.peek().type === TokenType.IDENTIFIER) {
              this.advance();
            } else {
              break;
            }
          }
        }
        const qspan = this.spanBetween(first, nameToken);
        return new QualifiedType(qspan, first.lexeme, nameToken.lexeme);
      }

      return new NamedType(this.spanOf(first), first.lexeme);
    }

    if (tt === TokenType.TRUE || tt === TokenType.FALSE) {
      const t = this.advance();
      return new NamedType(this.spanOf(t), t.lexeme);
    }

    const found: Token = this.peek();
    if (this.v16Syntax) {
      const lexeme = found.lexeme;
      let end = Math.min(80, lexeme.length);
      if (end < lexeme.length && end > 0) {
        const before = lexeme.charCodeAt(end - 1);
        const after = lexeme.charCodeAt(end);
        if (before >= 0xd800 && before <= 0xdbff && after >= 0xdc00 && after <= 0xdfff) { end--; }
      }
      const facts = new DiagnosticFacts('syntax.type-required', 'parse.type',
        'DEAL type', found.type.name,
        ['Provide the intended admitted type annotation; no type is inferred from recovery.'])
        .withSyntax(new SyntaxContext('type', [], found.type.name,
          lexeme.substring(0, end), lexeme.length, end < lexeme.length));
      this.diagnostics.push(this.fromTokenAnchor(DiagnosticCode.E1032, 'error',
        'Expected type name', found).withFacts(facts));
    } else {
      this.error(DiagnosticCode.E1032, 'Expected type name', found);
    }
    return null;
  }

  private skipBalancedType(open: TokenType, close: TokenType): void {
    let depth: number = 1;
    while (!this.isAtEnd() && depth > 0) {
      const kind = this.advance().type;
      if (kind === open) depth++;
      else if (kind === close) depth--;
    }
  }

  // =======================================================================
  // Parameter list parsing
  // =======================================================================

  private parseParameterList(allowUntypedParameters: boolean = false): ParamListResult {
    const params: Parameter[] = [];

    if (this.peek().type === TokenType.RPAREN) {
      return new ParamListResult(params);
    }

    if (this.peek().type === TokenType.ELLIPSIS) {
      this.restParameterError('Rest parameters are not supported');
      this.skipRestParameterTokens();
      return new ParamListResult(params);
    }

    const first = this.parseParameter(allowUntypedParameters);
    if (first !== null) {
      params.push(first);
    }

    while (this.match(TokenType.COMMA)) {
      if (this.peek().type === TokenType.RPAREN) {
        if (!this.v16Syntax) {
          this.error(DiagnosticCode.E1054, 'Trailing comma in parameter list is not allowed', this.peek());
        }
        break;
      }
      if (this.peek().type === TokenType.ELLIPSIS) {
        this.restParameterError('Rest parameters are not supported');
        this.skipRestParameterTokens();
        break;
      }
      const param = this.parseParameter(allowUntypedParameters);
      if (param !== null) {
        params.push(param);
      } else if (!this.v16Syntax || this.peek().type !== TokenType.COMMA) {
        break;
      }
    }

    return new ParamListResult(params);
  }

  private parseParameter(allowUntyped: boolean = false): Parameter | null {
    const nameToken = this.expect(TokenType.IDENTIFIER, DiagnosticCode.E1029, 'Expected parameter name');
    if (nameToken === null) {
      return null;
    }

    if (!this.match(TokenType.COLON)) {
      if (allowUntyped && (this.peek().type === TokenType.COMMA
          || this.peek().type === TokenType.RPAREN)) {
        return new Parameter(this.spanOf(nameToken), nameToken.lexeme, null);
      }
      this.error(DiagnosticCode.E1008, "Expected ':' after parameter name", this.peek());
      return null;
    }
    const type = this.parseType();
    if (type === null) {
      return null;
    }

    return new Parameter(this.spanBetween(nameToken, this.previousOrCurrent()),
      nameToken.lexeme, type);
  }

  private skipRestParameterTokens(): void {
    this.advance(); // ELLIPSIS
    if (this.match(TokenType.IDENTIFIER)) {
      this.match(TokenType.COLON);
      this.parseType();
    }
  }

  // =======================================================================
  // Expression parsing (precedence climbing)
  // =======================================================================

  private parseExpression(): ExpressionNode | null {
    return this.parseAssignment();
  }

  private parseAssignment(): ExpressionNode | null {
    const firstLeft = this.parseConditional();
    if (firstLeft === null) {
      return null;
    }
    let left: ExpressionNode = firstLeft;

    const type = this.peek().type;
    const operator = type === TokenType.EQ_SIGN ? AssignmentOperator.ASSIGN
      : !this.v16Syntax ? null
      : type === TokenType.PLUS_ASSIGN ? AssignmentOperator.ADD
      : type === TokenType.MINUS_ASSIGN ? AssignmentOperator.SUB
      : type === TokenType.STAR_ASSIGN ? AssignmentOperator.MUL
      : type === TokenType.SLASH_ASSIGN ? AssignmentOperator.DIV
      : type === TokenType.PERCENT_ASSIGN ? AssignmentOperator.REM : null;
    if (operator !== null) {
      this.advance();
      const right = this.parseAssignment();
      if (right === null) {
        return left;
      }

      if (!Parser.isValidAssignmentTarget(left)) {
        if (left instanceof OptionalChainExpr) this.optionalMutationTarget(left, false);
        else this.errorOnNode(DiagnosticCode.E1033, 'Invalid assignment target', left);
      }

      const sp = this.spanBetweenSpans(this.expressionSpan(left), this.expressionSpan(right));
      return new AssignmentExpr(sp, left, right, operator);
    }

    return left;
  }

  private parseConditional(): ExpressionNode | null {
    const condition = this.parseShortCircuit();
    if (condition === null || !this.match(TokenType.QUESTION)) {
      return condition;
    }
    const consequent = this.parseAssignment();
    this.expect(TokenType.COLON, DiagnosticCode.E1007, "Expected ':' in conditional expression");
    const alternate = this.parseAssignment();
    if (consequent === null || alternate === null) {
      return condition;
    }
    return new ConditionalExpr(
      this.spanBetweenSpans(this.expressionSpan(condition), this.expressionSpan(alternate)),
      condition, consequent, alternate);
  }

  private parseShortCircuit(): ExpressionNode | null {
    let left = this.parseBinary(Parser.PREC_EQUALITY);
    if (left === null) {
      return null;
    }
    if (this.match(TokenType.COALESCE)) {
      do {
        const right = this.parseBinary(Parser.PREC_EQUALITY);
        if (right === null) {
          return left;
        }
        left = new BinaryExpr(this.spanBetweenSpans(this.expressionSpan(left), this.expressionSpan(right)),
          left, BinaryOp.COALESCE, right);
      } while (this.match(TokenType.COALESCE));
      return left;
    }
    while (this.peek().type === TokenType.AND || this.peek().type === TokenType.OR) {
      const operator = this.advance();
      const right = this.parseBinary(this.getBinaryPrecedence(operator.type) + 1);
      if (right === null) {
        return left;
      }
      left = new BinaryExpr(this.spanBetweenSpans(this.expressionSpan(left), this.expressionSpan(right)),
        left, Parser.tokenToBinaryOp(operator.type), right);
    }
    return left;
  }

  private parseBinary(minPrec: number): ExpressionNode | null {
    const firstLeft = this.parseUnary();
    if (firstLeft === null) {
      return null;
    }
    let left: ExpressionNode = firstLeft;

    while (true) {
      const op = this.peek();
      const prec = this.getBinaryPrecedence(op.type);
      if (prec < minPrec) {
        break;
      }

      this.advance();
      if (op.type === TokenType.AS || op.type === TokenType.INSTANCEOF) {
        const diagnosticCount: number = this.diagnostics.length;
        const target = op.type === TokenType.AS ? this.parseType() : this.parsePrimaryType();
        if (target === null) {
          return left;
        }
        // A grouped type returns its inner node. Its final consumed ')' belongs
        // to the expression, not to that type node's diagnostic span.
        const end: Token = this.previous();
        const targetEnd: Span = this.diagnostics.length === diagnosticCount && end.type === TokenType.RPAREN
          ? this.spanOf(end) : target.span;
        const sp = this.spanBetweenSpans(this.expressionSpan(left), targetEnd);
        left = op.type === TokenType.AS ? new AssertionExpr(sp, left, target)
          : new InstanceofExpr(sp, left, target);
        if (this.getBinaryPrecedence(this.peek().type) === prec) {
          this.error(DiagnosticCode.E1056, 'Chained relational expression is not supported', this.peek());
        }
        continue;
      }
      const nextMinPrec = prec + 1;
      const right = this.parseBinary(nextMinPrec);
      if (right === null) {
        return left;
      }

      const binaryOp = Parser.tokenToBinaryOp(op.type);
      const sp = this.spanBetweenSpans(this.expressionSpan(left), this.expressionSpan(right));
      left = new BinaryExpr(sp, left, binaryOp, right);

      if ((prec === Parser.PREC_EQUALITY || prec === Parser.PREC_RELATIONAL)
          && this.getBinaryPrecedence(this.peek().type) === prec) {
        this.error(DiagnosticCode.E1056,
          'Chained comparison is not allowed; parenthesize the operands', this.peek());
      }
    }

    return left;
  }

  private parseUnary(): ExpressionNode | null {
    if (this.match(TokenType.TYPEOF)) {
      const token = this.previous();
      const value = this.parseUnary();
      return value === null ? null
        : new UnaryExpr(this.combineTokenAndSpan(token, this.expressionSpan(value)), UnaryOp.TYPEOF, value);
    }
    if (this.match(TokenType.AWAIT)) {
      const awaitToken = this.previous();
      const expr = this.parsePostfix();
      if (expr === null) {
        return null;
      }
      if (!(expr instanceof CallExpr)) {
        if (this.v16Syntax) {
          this.subsetError(DiagnosticCode.E1042, "'await' must be followed by a function call", awaitToken,
            'await-call', 'direct awaited call expression',
            'DEAL await syntax requires a call; choose the intended async callable rather than inventing a call or Promise value.');
        } else {
          this.error(DiagnosticCode.E1042, "'await' must be followed by a function call", awaitToken);
        }
      }
      const sp = this.spanBetweenSpans(this.spanOf(awaitToken), this.expressionSpan(expr));
      return new AwaitExpression(sp, expr);
    }

    if (this.match(TokenType.BANG)) {
      const bang = this.previous();
      const operand = this.parseUnary();
      if (operand === null) {
        return null;
      }
      const sp = this.spanBetweenSpans(this.spanOf(bang), this.expressionSpan(operand));
      return new UnaryExpr(sp, UnaryOp.NOT, operand);
    }

    if (this.match(TokenType.MINUS)) {
      const minus = this.previous();
      const operand = this.parseUnary();
      if (operand === null) {
        return null;
      }
      const sp = this.spanBetweenSpans(this.spanOf(minus), this.expressionSpan(operand));
      return new UnaryExpr(sp, UnaryOp.NEG, operand);
    }

    if (this.peek().type === TokenType.INCREMENT || this.peek().type === TokenType.DECREMENT) {
      const operator = this.advance();
      const target = this.parsePostfix();
      return target === null ? null : this.updateExpression(operator, target, false);
    }

    const target = this.parsePostfix();
    if (target !== null
        && (this.peek().type === TokenType.INCREMENT || this.peek().type === TokenType.DECREMENT)
        && this.peek().line === this.expressionSpan(target).endLine) {
      return this.updateExpression(this.advance(), target, true);
    }
    return target;
  }

  private optionalMutationTarget(target: ExpressionNode, update: boolean): void {
    this.diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E1033, update
      ? 'Optional chains are not update targets; guard the receiver before updating'
      : 'Optional chains are not assignment targets; guard the receiver before writing', target.span.range())
      .withFacts(new DiagnosticFacts('syntax.subset.optional-chain-' + (update ? 'update' : 'assignment'),
        'parse.target', 'non-optional writable target', 'optional chain',
        ['Guard every admitted null/undefined receiver before the intended mutation; skipped writes or update results are not inferred.'])));
  }

  private updateExpression(operator: Token, target: ExpressionNode,
                           postfix: boolean): AssignmentExpr {
    if (!Parser.isValidAssignmentTarget(target)) {
      if (target instanceof OptionalChainExpr) this.optionalMutationTarget(target, true);
      else this.errorOnNode(DiagnosticCode.E1033, 'Invalid update target', target);
    }
    const kind = operator.type === TokenType.INCREMENT
      ? (postfix ? AssignmentOperator.POST_INCREMENT : AssignmentOperator.PRE_INCREMENT)
      : (postfix ? AssignmentOperator.POST_DECREMENT : AssignmentOperator.PRE_DECREMENT);
    const sp = postfix ? this.spanBetweenSpans(this.expressionSpan(target), this.spanOf(operator))
      : this.spanBetweenSpans(this.spanOf(operator), this.expressionSpan(target));
    return new AssignmentExpr(sp, target,
      new LiteralExpr(this.spanOf(operator), new NumberLiteral(1 as number)), kind);
  }

  private parsePostfix(): ExpressionNode | null {
    const firstExpr = this.parsePrimary();
    if (firstExpr === null) {
      return null;
    }
    let expr: ExpressionNode = firstExpr;
    let optionalChain: boolean = false;

    while (true) {
      const optionalPart = this.v16Syntax && this.match(TokenType.OPTIONAL_CHAIN);
      if (optionalPart) {
        optionalChain = true;
        expr = new OptionalGuardExpr(this.expressionSpan(expr), expr);
      }
      if ((!optionalPart && this.match(TokenType.DOT)) || (optionalPart
          && this.peek().type !== TokenType.LBRACKET && this.peek().type !== TokenType.LPAREN)) {
        const fieldToken = this.expectPropertyName(DiagnosticCode.E1034, "Expected field name after '.'");
        if (fieldToken === null) {
          break;
        }
        const sp = this.spanBetweenSpans(this.expressionSpan(expr), this.spanOf(fieldToken));
        expr = new MemberAccessExpr(sp, expr, fieldToken.lexeme);
      } else if (this.match(TokenType.LBRACKET)) {
        const opener: Token = this.previous();
        const index = this.parseExpression();
        if (index === null) {
          this.synchronize();
          break;
        }
        const rbracket = this.v16Syntax
          ? this.expectCloser(TokenType.RBRACKET, DiagnosticCode.E1035, "Expected ']'", opener)
          : this.expect(TokenType.RBRACKET, DiagnosticCode.E1035, "Expected ']'");
        let sp: Span;
        if (rbracket !== null) {
          sp = this.spanBetweenSpans(this.expressionSpan(expr), this.spanOf(rbracket));
        } else {
          sp = this.spanBetweenSpans(this.expressionSpan(expr), this.expressionSpan(index));
        }
        expr = new IndexExpr(sp, expr, index);
      } else if (this.match(TokenType.LPAREN)) {
        const opener: Token = this.previous();
        const args: ExpressionNode[] = [];
        if (this.peek().type !== TokenType.RPAREN) {
          const first = this.parseCallArgument();
          if (first !== null) {
            args.push(first);
          }
          while (this.match(TokenType.COMMA)) {
            if (this.peek().type === TokenType.RPAREN) {
              if (!this.v16Syntax) {
                this.error(DiagnosticCode.E1055, 'Trailing comma in argument list is not allowed', this.peek());
              }
              break;
            }
            const arg = this.parseCallArgument();
            if (arg !== null) {
              args.push(arg);
            } else if (!this.v16Syntax || this.peek().type !== TokenType.COMMA) {
              break;
            }
          }
        }
        const rparen = this.v16Syntax
          ? this.expectCloser(TokenType.RPAREN, DiagnosticCode.E1010, "Expected ')' after arguments", opener)
          : this.expect(TokenType.RPAREN, DiagnosticCode.E1010, "Expected ')' after arguments");
        let sp: Span;
        if (rparen !== null) {
          sp = this.spanBetweenSpans(this.expressionSpan(expr), this.spanOf(rparen));
        } else {
          sp = this.spanBetweenSpans(this.expressionSpan(expr), this.spanOf(this.previousOrCurrent()));
        }
        if (expr instanceof MemberAccessExpr
            && expr.obj instanceof IdentifierExpr
            && (expr.obj as IdentifierExpr).name === 'Object'
            && expr.field === 'hasOwn'
            && args.length === 2) {
          const key = args[1];
          let literal: string | null = null;
          if (key instanceof LiteralExpr && key.value instanceof StringLiteral) {
            literal = (key.value as StringLiteral).value;
          }
          expr = new HasExpr(sp, args[0], literal, key);
        } else {
          expr = new CallExpr(sp, expr, args.slice());
        }
      } else {
        break;
      }
    }

    return optionalChain ? new OptionalChainExpr(expr.span, expr) : expr;
  }

  private parseCallArgument(): ExpressionNode | null {
    // A comma in element position diagnoses a hole; the list owns that separator.
    if (this.v16Syntax && this.peek().type === TokenType.COMMA) {
      this.expressionRequired(this.peek());
      return null;
    }
    return this.parseExpression();
  }

  private parsePrimary(): ExpressionNode | null {
    const token = this.peek();

    if (token.type === TokenType.NULL) {
      this.advance();
      return new LiteralExpr(this.spanOf(this.previous()), new NullLiteral());
    }
    if (token.type === TokenType.TRUE) {
      this.advance();
      return new LiteralExpr(this.spanOf(this.previous()), new BooleanLiteral(true));
    }
    if (token.type === TokenType.FALSE) {
      this.advance();
      return new LiteralExpr(this.spanOf(this.previous()), new BooleanLiteral(false));
    }
    if (token.type === TokenType.REJECTED_BIGINT) {
      this.advance();
      this.rejectedSubset(DiagnosticCode.E1042,
        'BigInt literals are not supported; DEAL numbers are binary64', token,
        'bigint-literal', 'supported DEAL syntax',
        'Choose a number only if binary64 precision is suitable, or represent exact integers explicitly; removing n can lose precision.',
        'bigint-literal');
      return new LiteralExpr(this.spanOf(token), new NullLiteral());
    }
    if (token.type === TokenType.NUMBER_LITERAL) {
      this.advance();
      const raw: string = this.previous().lexeme;
      // Number performs whole-string binary64 conversion (one ties-to-even
      // rounding), unlike parseFloat's decimal prefix or repeated accumulation.
      // Binary and hexadecimal radix spellings use that path; octal is not
      // admitted by executable tokenization.
      const radixPrefixed: boolean = this.v16Syntax && /^0[bBxX]/.test(raw);
      let value: number = radixPrefixed ? Number(raw.replace(/_/g, '')) : parseFloat(raw);
      if (Number.isNaN(value)) {
        this.error(DiagnosticCode.E1002, 'Invalid number literal: ' + this.previous().lexeme, this.previous());
        value = 0.0;
      }
      return new LiteralExpr(this.spanOf(this.previous()), new NumberLiteral(value));
    }
    if (token.type === TokenType.STRING_LITERAL) {
      this.advance();
      const value = Parser.unescapeString(this.previous().lexeme);
      return new LiteralExpr(this.spanOf(this.previous()), new StringLiteral(value));
    }
    if (token.type === TokenType.TEMPLATE_LITERAL) {
      this.advance();
      return this.parseTemplateLiteral();
    }
    if (token.type === TokenType.IDENTIFIER || token.type === TokenType.AS
        || token.type === TokenType.FROM || token.type === TokenType.OF) {
      this.advance();
      return new IdentifierExpr(this.spanOf(this.previous()), this.previous().lexeme);
    }
    if (token.type === TokenType.LPAREN) {
      if (this.v16Syntax && this.looksLikeArrow(this.pos)) {
        return this.parseArrowExpression();
      }
      this.advance();
      const inner = this.parseExpression();
      if (inner === null) {
        this.synchronize();
        return new LiteralExpr(this.spanOf(token), new NullLiteral());
      }
      const closer = this.v16Syntax
        ? this.expectCloser(TokenType.RPAREN, DiagnosticCode.E1015, "Expected ')' after expression", token)
        : this.expect(TokenType.RPAREN, DiagnosticCode.E1015, "Expected ')' after expression");
      if (closer !== null) {
        this.expressionEnvelopes.set(inner,
          this.spanBetweenSpans(this.spanOf(token), this.spanOf(closer)));
      }
      return inner;
    }
    if (token.type === TokenType.LBRACKET) {
      return this.parseArrayLiteral();
    }
    if (token.type === TokenType.LBRACE) {
      return this.parseObjectLiteral();
    }
    if (token.type === TokenType.FUNCTION) {
      return this.parseFunctionExpression();
    }
    if (token.type === TokenType.ASYNC) {
      const next = this.tokens[this.pos + 1];
      if (this.v16Syntax && next?.type === TokenType.LPAREN && this.looksLikeArrow(this.pos + 1)) {
        return this.parseArrowExpression();
      }
      if (next?.type === TokenType.FUNCTION) {
        return this.parseFunctionExpression();
      }
      this.advance();
      return new IdentifierExpr(this.spanOf(token), token.lexeme);
    }
    this.expressionRequired(token);
    if (!Parser.isStatementBoundary(token.type)) {
      this.advance();
    }
    return null;
  }

  // =======================================================================
  // Template literal parsing
  // =======================================================================

  private parseTemplateLiteral(): ExpressionNode {
    const token = this.previous();
    const templatePrecedingCount = this.pos;
    const raw = token.lexeme;
    const parts = this.splitTemplateLiteral(raw, token.line, token.column,
      token.startScalarOffset, templatePrecedingCount);
    return new TemplateLiteralExpr(this.templateLiteralSpan(token, raw), parts);
  }

  private templateLiteralSpan(token: Token, raw: string): Span {
    const contentScalars = ScalarSourceCursor.scalarCount(raw);
    const terminated = token.scalarLength === contentScalars + 2;
    if (terminated) {
      const closingBacktick = TemplateScalarMap.positionAt(raw,
        token.line, token.column, contentScalars);
      return new Span(this.file, token.line, token.column,
        closingBacktick[0], closingBacktick[1],
        token.startScalarOffset, token.endScalarOffset());
    }
    if (raw.length === 0) {
      return new Span(this.file, token.line, token.column,
        token.line, token.column, token.startScalarOffset, token.startScalarOffset);
    }
    const lastContent = TemplateScalarMap.positionAt(raw, token.line,
      token.column, contentScalars - 1);
    const endOffset = token.hasScalarOffsets()
      ? token.startScalarOffset + 1 + contentScalars
      : Token.UNKNOWN_OFFSET;
    return new Span(this.file, token.line, token.column,
      lastContent[0], lastContent[1], token.startScalarOffset, endOffset);
  }

  private splitTemplateLiteral(raw: string, baseLine: number, baseCol: number,
                               templateTokenStartScalarOffset: number,
                               templatePrecedingCount: number): ExpressionNode[] {
    const parts: ExpressionNode[] = [];
    const scan = TemplateScanner.scan(raw, 0 as number, this.v16Syntax);

    let textStart: number = 0;
    for (let i = 0; i < scan.segments.length; i++) {
      const seg = scan.segments[i];
      if (!seg.interpolation) {
        continue;
      }
      let exprUtf16Start: number = seg.start + 2;
      if (exprUtf16Start > raw.length) {
        exprUtf16Start = raw.length;
      }
      let exprUtf16End: number = seg.end;
      if (exprUtf16End > raw.length) {
        exprUtf16End = raw.length;
      }
      parts.push(this.textPart(raw, baseLine, baseCol,
        templateTokenStartScalarOffset, textStart, seg.start));
      const exprStartRaw = ScalarSourceCursor.scalarCountRange(raw, 0 as number, exprUtf16Start);
      const exprEndRaw = ScalarSourceCursor.scalarCountRange(raw, 0 as number, exprUtf16End);
      if (seg.unterminated) {
        this.error(DiagnosticCode.E1042,
          "Unterminated '${' in template literal",
          this.rawPositionedToken(raw, baseLine, baseCol,
            templateTokenStartScalarOffset, exprUtf16Start, 2 as number));
      }
      const map = new TemplateScalarMap(raw, baseLine, baseCol,
        templateTokenStartScalarOffset, exprStartRaw, exprEndRaw);
      parts.push(this.parseEmbeddedExpression(
        raw.substring(exprUtf16Start, exprUtf16End), map, exprEndRaw,
        templatePrecedingCount));
      let nextTextStart: number = seg.end + 1;
      if (nextTextStart > raw.length) {
        nextTextStart = raw.length;
      }
      textStart = nextTextStart;
    }
    parts.push(this.textPart(raw, baseLine, baseCol, templateTokenStartScalarOffset,
      textStart, raw.length));
    return parts;
  }

  private textPart(raw: string, baseLine: number, baseCol: number,
                   templateTokenStartScalarOffset: number,
                   utf16Start: number, utf16End: number): LiteralExpr {
    // V1.6 TemplateText decodes escapes and normalizes CR/CRLF; the legacy
    // parser keeps the raw slice. Spans always stay on raw source offsets.
    const text = raw.substring(utf16Start, utf16End);
    const value = this.v16Syntax ? TemplateScanner.decodeText(text) : text;
    const startRaw = ScalarSourceCursor.scalarCountRange(raw, 0 as number, utf16Start);
    const endRaw = ScalarSourceCursor.scalarCountRange(raw, 0 as number, utf16End);
    const startPosition = TemplateScalarMap.positionAt(raw, baseLine, baseCol, startRaw);
    const startOffset = templateTokenStartScalarOffset >= 0
      ? templateTokenStartScalarOffset + 1 + startRaw
      : Token.UNKNOWN_OFFSET;
    let endLine = startPosition[0];
    let endColumn = startPosition[1];
    let endOffset = startOffset;
    if (utf16End > utf16Start) {
      const endPosition = TemplateScalarMap.positionAt(raw, baseLine, baseCol, endRaw - 1);
      endLine = endPosition[0];
      endColumn = endPosition[1];
      endOffset = templateTokenStartScalarOffset >= 0
        ? templateTokenStartScalarOffset + 1 + endRaw
        : Token.UNKNOWN_OFFSET;
    }
    const sp = new Span(this.file, startPosition[0], startPosition[1],
      endLine, endColumn, startOffset, endOffset);
    return new LiteralExpr(sp, new StringLiteral(value));
  }

  private rawPositionedToken(raw: string, baseLine: number, baseCol: number,
                             templateTokenStartScalarOffset: number,
                             rawUtf16Pos: number, runUtf16Length: number): Token {
    const rawScalarIndex = ScalarSourceCursor.scalarCountRange(raw, 0 as number, rawUtf16Pos);
    const runScalars = ScalarSourceCursor.scalarCountRange(raw, rawUtf16Pos,
      rawUtf16Pos + runUtf16Length);
    const startOffset = templateTokenStartScalarOffset >= 0
      ? templateTokenStartScalarOffset + 1 + rawScalarIndex
      : Token.UNKNOWN_OFFSET;
    const scalarLength = startOffset >= 0 ? runScalars : Token.UNKNOWN_OFFSET;
    return new Token(TokenType.IDENTIFIER, '', baseLine, baseCol + 1 + rawScalarIndex,
      runUtf16Length, startOffset, scalarLength);
  }

  private parseEmbeddedExpression(source: string, map: TemplateScalarMap,
                                  eofRawScalarIndex: number,
                                  templatePrecedingCount: number): ExpressionNode {
    // 1. Sub-lex the expression substring
    const subLexer = new Lexer(source, this.file, true, this.v16Syntax);
    const subResult = subLexer.tokenize();

    // 2. Merge sub-lexer diagnostics rebased through the scalar map.
    for (let i = 0; i < subResult.diagnostics.length; i++) {
      const d = subResult.diagnostics[i];
      const rebased = this.rebaseSubRange(d.range, map);
      if (rebased !== null) {
        const rebasedNotes: DiagnosticNote[] = [];
        for (let j = 0; j < d.notes.length; j++) {
          const n = d.notes[j];
          if (n.range === null) {
            rebasedNotes.push(n);
            continue;
          }
          const rebasedNote = this.rebaseSubRange(n.range as DiagnosticRange, map);
          rebasedNotes.push(rebasedNote !== null
            ? new DiagnosticNote(n.message, rebasedNote) : n);
        }
        this.diagnostics.push(new CompilerDiagnostic(d.code, d.severity,
          d.message, rebased, rebasedNotes, d.missingSymbols, d.facts,
          d.excerpt, d.occurrence));
      } else {
        this.diagnostics.push(d);
      }
    }

    // 2b. Merge sub-lexer directive events.
    for (let i = 0; i < subResult.directiveEvents.length; i++) {
      const e = subResult.directiveEvents[i];
      let rebasedSource = this.rebaseSubRange(e.sourceRange, map);
      let rebasedName = this.rebaseSubRange(e.nameRange, map);
      if (rebasedSource === null) {
        rebasedSource = e.sourceRange;
      }
      if (rebasedName === null) {
        rebasedName = e.nameRange;
      }
      const merged = new CompilerDirective(
        this.directiveEvents.length, e.name, e.rawArgument,
        e.trimmedArgument, rebasedSource, rebasedName,
        templatePrecedingCount, null);
      this.directiveEvents.push(merged);
      this.evaluator.evaluateMergedEvent(merged);
    }

    // 3. Rebuild the adjusted token list.
    const adjusted: Token[] = [];
    for (let i = 0; i < subResult.tokens.length; i++) {
      const t = subResult.tokens[i];
      if (t.type === TokenType.EOF) {
        break;
      }
      adjusted.push(this.rebaseSubToken(t, map));
    }
    adjusted.push(new Token(TokenType.EOF, '',
      map.sourceLineAtRawScalar(eofRawScalarIndex),
      map.sourceColumnAtRawScalar(eofRawScalarIndex), 0 as number,
      map.sourceOffsetAtRawScalar(eofRawScalarIndex), 0 as number));

    // 4. Empty-expression detection.
    let hasExpressionTokens = false;
    for (let i = 0; i < adjusted.length; i++) {
      if (adjusted[i].type !== TokenType.EOF) {
        hasExpressionTokens = true;
        break;
      }
    }
    if (!hasExpressionTokens) {
      const rawScalarIndex = map.expressionStartRawScalarIndexValue();
      this.error(DiagnosticCode.E1042,
        'Empty expression in template literal',
        new Token(TokenType.IDENTIFIER, '',
          map.sourceLineAtRawScalar(rawScalarIndex),
          map.sourceColumnAtRawScalar(rawScalarIndex), 0 as number,
          map.sourceOffsetAtRawScalar(rawScalarIndex), 0 as number));
      return this.placeholderLiteral(map);
    }

    // 5. Parse the interpolated expression under the sub-parser.
    const subParser = new Parser(adjusted, this.file, [], this.v16Syntax);
    let expr = subParser.parseExpression();

    // 6. Merge diagnostics and envelopes, both already in outer source coordinates.
    for (let i = 0; i < subParser.diagnostics.length; i++) {
      this.diagnostics.push(subParser.diagnostics[i]);
    }
    subParser.expressionEnvelopes.forEach((span: Span, node: ExpressionNode): void => {
      this.expressionEnvelopes.set(node, span);
    });

    // 7. Exactly one complete expression.
    if (expr !== null && subParser.peek().type !== TokenType.EOF) {
      this.error(DiagnosticCode.E1042,
        'Template literal interpolation must contain exactly one complete expression',
        subParser.peek());
    }

    // 8. Nested-template events bubble up.
    for (let i = 0; i < subParser.directiveEvents.length; i++) {
      const e = subParser.directiveEvents[i];
      this.directiveEvents.push(new CompilerDirective(
        this.directiveEvents.length, e.name, e.rawArgument,
        e.trimmedArgument, e.sourceRange, e.nameRange,
        e.precedingNonCommentTokenCount, null));
    }

    // D16: substitute a placeholder for a syntactically invalid expression.
    if (expr === null) {
      expr = this.placeholderLiteral(map);
    }

    return expr;
  }

  private rebaseSubRange(r: DiagnosticRange, map: TemplateScalarMap): DiagnosticRange | null {
    if (r === null || r.origin !== RangeOrigin.SOURCE || !r.hasScalarOffsets()
        || !map.hasTemplateScalarOffsets()) {
      return null;
    }
    const decodedStart = r.startScalarOffset;
    const decodedEnd = r.endScalarOffset;
    const rawStart = map.decodedToRawStart(decodedStart);
    const rawEnd = decodedEnd > decodedStart
      ? map.decodedToRawEnd(decodedEnd - 1)
      : rawStart;
    const startOffset = map.sourceOffsetAtRawScalar(rawStart);
    const endOffset = map.sourceOffsetAtRawScalar(rawEnd);
    return new DiagnosticRange(this.file, map.sourceLineAtRawScalar(rawStart),
      map.sourceColumnAtRawScalar(rawStart),
      map.sourceLineAtRawScalar(rawEnd),
      map.sourceColumnAtRawScalar(rawEnd),
      startOffset, endOffset, endOffset - startOffset, RangeOrigin.SOURCE);
  }

  private rebaseSubToken(t: Token, map: TemplateScalarMap): Token {
    if (!t.hasScalarOffsets()) {
      return new Token(t.type, t.lexeme,
        map.sourceLineAtRawScalar(map.expressionStartRawScalarIndexValue()),
        map.sourceColumnAtRawScalar(map.expressionStartRawScalarIndexValue()) + t.column - 1,
        t.length, Token.UNKNOWN_OFFSET, Token.UNKNOWN_OFFSET);
    }
    const decodedStart = t.startScalarOffset;
    const decodedEnd = t.endScalarOffset();
    const rawStart = map.decodedToRawStart(decodedStart);
    const rawEnd = decodedEnd > decodedStart
      ? map.decodedToRawEnd(decodedEnd - 1)
      : rawStart;
    const rawLength = rawEnd - rawStart > 0 ? rawEnd - rawStart : 0 as number;
    return new Token(t.type, t.lexeme,
      map.sourceLineAtRawScalar(rawStart),
      map.sourceColumnAtRawScalar(rawStart), t.length,
      map.sourceOffsetAtRawScalar(rawStart), rawLength);
  }

  private placeholderLiteral(map: TemplateScalarMap): LiteralExpr {
    const rawScalarIndex = map.expressionStartRawScalarIndexValue();
    const line = map.sourceLineAtRawScalar(rawScalarIndex);
    const column = map.sourceColumnAtRawScalar(rawScalarIndex);
    const offset = map.sourceOffsetAtRawScalar(rawScalarIndex);
    return new LiteralExpr(
      new Span(this.file, line, column, line, column, offset, offset),
      new StringLiteral(''));
  }

  private looksLikeArrow(start: number): boolean {
    const first = this.tokens[start + 1]?.type;
    const afterFirst = this.tokens[start + 2]?.type;
    if (afterFirst !== undefined && first !== TokenType.RPAREN
        && (first !== TokenType.IDENTIFIER || (afterFirst !== TokenType.COLON
          && afterFirst !== TokenType.COMMA && afterFirst !== TokenType.RPAREN))) {
      return false;
    }
    let depth = 0;
    for (let i = start; i < this.tokens.length; i++) {
      const token = this.tokens[i].type;
      if (token === TokenType.LPAREN) {
        depth++;
      } else if (token === TokenType.RPAREN) {
        depth--;
        if (depth !== 0) {
          continue;
        }
        const next = this.tokens[i + 1]?.type;
        if (next === TokenType.ARROW) {
          return true;
        }
        if (next !== TokenType.COLON) {
          return false;
        }
        if (first === TokenType.RPAREN || afterFirst === TokenType.COLON) {
          return true;
        }
        // A grouped ternary arm can also precede a colon.
        const position = this.pos;
        const diagnosticCount = this.diagnostics.length;
        this.pos = i + 2;
        try {
          return this.parseResultAnnotation().type !== null && this.peek().type === TokenType.ARROW;
        } finally {
          this.pos = position;
          this.diagnostics.length = diagnosticCount;
        }
      }
    }
    return false;
  }

  private parseArrowExpression(): ExpressionNode | null {
    const async = this.match(TokenType.ASYNC);
    const start = async ? this.previous() : this.peek();
    if (async && start.line !== this.peek().line) {
      this.lineTerminatorError('No line terminator between async and (', 'async-arrow', start);
    }
    this.expect(TokenType.LPAREN, DiagnosticCode.E1009, "Expected '(' before arrow parameters");
    const params = this.parseParameterList(true).params;
    this.expect(TokenType.RPAREN, DiagnosticCode.E1010, "Expected ')' after arrow parameters");
    if (this.peek().type === TokenType.ARROW) {
      const arrow = this.advance();
      this.rejectedSubset(DiagnosticCode.E1042,
        'Arrow result annotation is required; write (parameters): R => body', arrow,
        'arrow-result', 'supported DEAL syntax',
        'Choose the intended explicit result type; no result type is inferred from the body.',
        'arrow-result');
      if (this.peek().type === TokenType.LBRACE) {
        this.parseBlock();
        return new LiteralExpr(this.spanOf(arrow), new NullLiteral());
      }
      return this.parseAssignment();
    }
    this.expect(TokenType.COLON, DiagnosticCode.E1011, 'Expected arrow result annotation');
    const result = this.parseResultAnnotation();
    if (result.type === null) {
      return null;
    }
    if (this.peek().line !== this.previous().line) {
      this.lineTerminatorError('No line terminator before =>', 'arrow', this.previous());
    }
    this.expect(TokenType.ARROW, DiagnosticCode.E1012, "Expected '=>' after arrow result");
    if (result.isAsync !== async) {
      this.resultNotationError(start, async);
    }
    const expressionBody = this.peek().type !== TokenType.LBRACE;
    let body: Block;
    if (expressionBody) {
      const value = this.parseExpression();
      if (value === null) {
        return null;
      }
      const span = this.expressionSpan(value);
      const isVoid = result.type instanceof NamedType && result.type.name === 'void';
      const statements: StatementNode[] = isVoid
        ? [new ExpressionStatement(span, value), new ReturnStatement(span, null)]
        : [new ReturnStatement(span, value)];
      body = new Block(span, statements);
    } else {
      body = this.parseBlock();
    }
    return new FunctionExpr(this.spanBetween(start, this.previousOrCurrent()), params, result.type,
      body, result.isAsync, expressionBody);
  }

  private lineTerminatorError(message: string, rule: string, left: Token): void {
    const found = this.peek();
    const context = 'line-terminator.' + rule;
    const lexeme = found.lexeme;
    let end = Math.min(80, lexeme.length);
    if (end > 0 && end < lexeme.length) {
      const before = lexeme.charCodeAt(end - 1);
      const after = lexeme.charCodeAt(end);
      if (before >= 0xd800 && before <= 0xdbff && after >= 0xdc00 && after <= 0xdfff) { end--; }
    }
    const facts = new DiagnosticFacts('syntax.' + context, 'parse.line-terminator',
      'same source line', 'line terminator',
      ['Keep these grammar components on one source line, including through comments; do not replace or invent an operand.'])
      .withSyntax(new SyntaxContext(context, [], found.type.name,
        lexeme.substring(0, end), lexeme.length, end < lexeme.length));
    this.diagnostics.push(this.fromTokenAnchor(DiagnosticCode.E1007, 'error', message, found)
      .withFacts(facts).withNote('Same-line restriction starts here', left.range(this.file)));
  }

  private parseFunctionExpression(): ExpressionNode | null {
    const isAsync = this.match(TokenType.ASYNC);
    const startToken = isAsync ? this.previous() : this.peek();
    if (isAsync && this.peek().line !== startToken.line) {
      if (this.v16Syntax) {
        this.lineTerminatorError('No line terminator between async and function', 'async-function', startToken);
      } else {
        this.error(DiagnosticCode.E1007, 'No line terminator between async and function', this.peek());
      }
    }
    this.advance(); // consumes FUNCTION

    const suffix = this.parseFunctionSuffix("Expected '(' after 'function'",
      "Expected ':' return type annotation on function expression", false, this.v16Syntax);
    if (suffix === null) {
      return null;
    }

    if (isAsync !== suffix.isAsync) {
      if (this.v16Syntax) {
        this.resultNotationError(startToken, isAsync);
      } else {
        this.error(DiagnosticCode.E1011,
          'Async implementations require Promise result notation; sync implementations forbid it',
          startToken);
      }
    }
    const sp = this.spanBetween(startToken, this.previousOrCurrent());
    return new FunctionExpr(sp, suffix.params, suffix.returnType, suffix.body, suffix.isAsync);
  }

  private parseArrayLiteral(): ExpressionNode {
    const lbracket = this.advance();
    const elements: ExpressionNode[] = [];

    if (this.peek().type !== TokenType.RBRACKET) {
      const first = this.parseExpression();
      if (first !== null) {
        elements.push(first);
      }

      while (this.match(TokenType.COMMA)) {
        if (this.peek().type === TokenType.RBRACKET) {
          break;
        }
        const elem = this.parseExpression();
        if (elem !== null) {
          elements.push(elem);
        } else {
          break;
        }
      }
    }

    let rbracket: Token;
    if (this.match(TokenType.RBRACKET)) {
      rbracket = this.previous();
    } else {
      this.missingCloser(TokenType.RBRACKET, DiagnosticCode.E1035, "Expected ']' to close array literal", lbracket);
      rbracket = this.previousOrCurrent();
    }

    return new ArrayLiteralExpr(this.spanBetween(lbracket, rbracket), elements.slice());
  }

  private parseObjectLiteral(): ExpressionNode {
    const lbrace = this.advance();
    const properties: Property[] = [];

    if (this.atObjectProperty()) {
      const first = this.parseProperty();
      if (first !== null) {
        properties.push(first);
      }

      while (this.match(TokenType.COMMA)) {
        if (this.peek().type === TokenType.RBRACE) {
          break;
        }
        if (!this.atObjectProperty()) {
          this.error(DiagnosticCode.E1038,
            'Expected object literal key', this.peek());
          break;
        }
        const prop = this.parseProperty();
        if (prop !== null) {
          properties.push(prop);
        } else {
          break;
        }
      }
    } else if (this.peek().type !== TokenType.RBRACE) {
      this.error(DiagnosticCode.E1038, "Expected property name or '}' in object literal", this.peek());
    }

    let rbrace: Token;
    if (this.match(TokenType.RBRACE)) {
      rbrace = this.previous();
    } else {
      const message: string = "Expected '}' to close object literal";
      if (this.v16Syntax) {
        this.expectCloser(TokenType.RBRACE, DiagnosticCode.E1006, message, lbrace);
      } else {
        this.error(DiagnosticCode.E1006, message, this.peek());
      }
      rbrace = this.previousOrCurrent();
    }

    return new ObjectLiteralExpr(this.spanBetween(lbrace, rbrace), properties.slice());
  }

  private static isPropertyName(token: Token): boolean {
    const t = token.type;
    return t === TokenType.IDENTIFIER || t === TokenType.LET || t === TokenType.CONST
      || t === TokenType.CLASS
      || t === TokenType.FUNCTION || t === TokenType.ASYNC || t === TokenType.AWAIT
      || t === TokenType.RETURN || t === TokenType.IF || t === TokenType.ELSE
      || t === TokenType.WHILE || t === TokenType.FOR || t === TokenType.OF
      || t === TokenType.BREAK || t === TokenType.CONTINUE || t === TokenType.NULL
      || t === TokenType.TRUE || t === TokenType.FALSE || t === TokenType.IMPORT
      || t === TokenType.EXPORT || t === TokenType.FROM || t === TokenType.DELETE
      || t === TokenType.TYPEOF || t === TokenType.INSTANCEOF || t === TokenType.TRY
      || t === TokenType.CATCH || t === TokenType.THROW || t === TokenType.AS;
  }

  private static isObjectKey(token: Token): boolean {
    return Parser.isPropertyName(token) || token.type === TokenType.STRING_LITERAL
      || token.type === TokenType.LBRACKET;
  }

  private expectPropertyName(code: DiagnosticCode, message: string): Token | null {
    if (Parser.isPropertyName(this.peek())) {
      return this.advance();
    }
    this.error(code, message, this.peek());
    return null;
  }

  private atObjectProperty(): boolean {
    const token: Token = this.peek();
    return Parser.isObjectKey(token) || (this.v16Syntax && token.type === TokenType.ELLIPSIS);
  }

  private parseProperty(): Property | null {
    const nameToken = this.advance();
    if (nameToken.type === TokenType.ELLIPSIS) {
      this.rejectedSubset(DiagnosticCode.E1042, 'Object spread is not supported; supply explicit fields',
        nameToken, 'object-spread', 'supported DEAL syntax',
        'Write the intended class/Record fields explicitly, preserving evaluation order and optional-field presence.',
        'object-spread');
      this.parseAssignment();
      return null;
    }
    let key: ExpressionNode | null = null;
    let name: string | null = nameToken.lexeme;
    if (nameToken.type === TokenType.LBRACKET) {
      key = this.parseExpression();
      if (key === null) {
        return null;
      }
      if (this.v16Syntax) {
        this.expectCloser(TokenType.RBRACKET, DiagnosticCode.E1035, "Expected ']' after computed key", nameToken);
      } else {
        this.expect(TokenType.RBRACKET, DiagnosticCode.E1035, "Expected ']' after computed key");
      }
      name = null;
    } else if (nameToken.type === TokenType.STRING_LITERAL) {
      name = Parser.unescapeString(nameToken.lexeme);
    }
    if (!this.match(TokenType.COLON)) {
      if (Parser.isIdentifier(nameToken.type)
          && (this.peek().type === TokenType.COMMA || this.peek().type === TokenType.RBRACE)) {
        return new Property(this.spanOf(nameToken), name, null,
          new IdentifierExpr(this.spanOf(nameToken), name as string));
      }
      this.error(DiagnosticCode.E1008, "Expected ':' after property name", this.peek());
      return null;
    }

    const value = this.parseExpression();
    if (value === null) {
      return null;
    }

    const sp = this.combineTokenAndSpan(nameToken, value.span);
    return new Property(sp, name, key, value);
  }

  // =======================================================================
  // Helper methods — token stream
  // =======================================================================

  private peek(): Token {
    if (this.pos >= this.tokens.length) {
      const eofToken = this.inputEofToken;
      if (eofToken !== null) {
        return new Token(TokenType.EOF, '',
          eofToken.line, eofToken.column, 0 as number,
          eofToken.startScalarOffset, eofToken.scalarLength);
      }
      return new Token(TokenType.EOF, '', 1 as number, 1 as number, 0 as number,
        Token.UNKNOWN_OFFSET, Token.UNKNOWN_OFFSET);
    }
    return this.tokens[this.pos];
  }

  private advance(): Token {
    const t = this.peek();
    if (this.pos < this.tokens.length) {
      this.pos++;
    }
    return t;
  }

  private previous(): Token {
    return this.pos > 0 ? this.tokens[this.pos - 1] : this.tokens[0];
  }

  private previousOrCurrent(): Token {
    if (this.pos === 0) {
      return this.peek();
    }
    let index: number = this.pos - 1;
    if (index > this.tokens.length - 1) {
      index = this.tokens.length - 1;
    }
    return this.tokens[index];
  }

  private match(type: TokenType): boolean {
    if (this.peek().type === type) {
      this.advance();
      return true;
    }
    return false;
  }

  private isAtEnd(): boolean {
    return this.peek().type === TokenType.EOF;
  }

  private static isIdentifier(type: TokenType): boolean {
    return type === TokenType.IDENTIFIER || type === TokenType.ASYNC
      || type === TokenType.AS || type === TokenType.FROM || type === TokenType.OF;
  }

  private expect(type: TokenType, code: DiagnosticCode, message: string): Token | null {
    if (type === TokenType.GT && this.peek().type === TokenType.GTE) {
      const t = this.peek();
      this.tokens.splice(this.pos, 1, new Token(TokenType.GT, '>', t.line, t.column, 1 as number,
        t.startScalarOffset, 1 as number));
      this.originalTokenIndices.splice(this.pos + 1, 0, this.originalTokenIndices[this.pos]);
      this.tokens.splice(this.pos + 1, 0, new Token(TokenType.EQ_SIGN, '=', t.line, t.column + 1, 1 as number,
        t.startScalarOffset < 0 ? t.startScalarOffset : t.startScalarOffset + 1, 1 as number));
    }
    if (this.peek().type === type
        || (type === TokenType.IDENTIFIER && Parser.isIdentifier(this.peek().type))) {
      return this.advance();
    }
    if (this.v16Syntax) {
      this.expectedToken(code, message, type);
    } else {
      this.error(code, message, this.peek());
    }
    return null;
  }

  private missingCloser(kind: TokenType, code: DiagnosticCode, message: string, opener: Token): void {
    if (this.v16Syntax) {
      this.expectCloser(kind, code, message, opener);
    } else {
      this.error(code, message, this.peek());
    }
  }

  private expectCloser(kind: TokenType, code: DiagnosticCode, message: string, opener: Token): Token | null {
    if (this.peek().type === kind) { return this.advance(); }
    const token: Token = this.peek();
    const lexeme: string = token.lexeme;
    let end: number = Math.min(80, lexeme.length);
    if (end < lexeme.length && end > 0) {
      const before: number = lexeme.charCodeAt(end - 1);
      const after: number = lexeme.charCodeAt(end);
      if (before >= 0xd800 && before <= 0xdbff && after >= 0xdc00 && after <= 0xdfff) { end--; }
    }
    const facts: DiagnosticFacts = new DiagnosticFacts('syntax.unclosed-delimiter', 'parse.delimiter',
      kind.name, token.type.name, ['Close the delimiter opened at the related location.'])
      .withSyntax(new SyntaxContext('delimiter', [kind.name], token.type.name,
        lexeme.substring(0, end), lexeme.length, end < lexeme.length));
    this.diagnostics.push(this.fromTokenAnchor(code, 'error', message, token).withFacts(facts)
      .withNote('Unclosed delimiter opened here', opener.range(this.file)));
    return null;
  }

  private optionalSemicolon(): void {
    this.match(TokenType.SEMICOLON);
  }

  private checkTerminator(diagCountBefore: number): void {
    if (this.diagnostics.length > diagCountBefore) {
      return;
    }
    if (this.pos > 0 && this.tokens[this.pos - 1].type === TokenType.SEMICOLON) {
      return;
    }
    if (!this.v16Syntax) {
      this.error(DiagnosticCode.E1053, this.missingTerminatorMessage(), this.peek());
      return;
    }
    const token = this.peek();
    const lexeme = token.lexeme;
    let end = Math.min(80, lexeme.length);
    if (end < lexeme.length && end > 0) {
      const before = lexeme.charCodeAt(end - 1);
      const after = lexeme.charCodeAt(end);
      if (before >= 0xd800 && before <= 0xdbff && after >= 0xdc00 && after <= 0xdfff) { end--; }
    }
    const range = token.range(this.file);
    const insertion: SyntaxInsertion | null = Parser.isCertainTerminatorBoundary(this.tokens, this.pos)
      && range.origin === RangeOrigin.SOURCE ? new SyntaxInsertion(range.startScalarOffset, ';') : null;
    const facts = new DiagnosticFacts('syntax.missing-terminator', 'parse.terminator',
      TokenType.SEMICOLON.name, token.type.name,
      ["Terminate the preceding statement with ';' at this boundary."]).withSyntax(
      new SyntaxContext('terminator', ['SEMICOLON'], token.type.name,
        lexeme.substring(0, end), lexeme.length, end < lexeme.length).withInsertion(insertion));
    this.diagnostics.push(this.fromTokenAnchor(DiagnosticCode.E1053, 'error',
      this.missingTerminatorMessage(), token).withFacts(facts));
  }

  private static isCertainTerminatorBoundary(tokens: Token[], pos: number): boolean {
    if (pos < 0 || pos >= tokens.length) { return false; }
    const type = tokens[pos].type;
    if (type === TokenType.EOF || type === TokenType.RBRACE || type === TokenType.LET
        || type === TokenType.CONST || type === TokenType.CLASS || type === TokenType.FUNCTION || type === TokenType.RETURN
        || type === TokenType.IF || type === TokenType.WHILE || type === TokenType.FOR
        || type === TokenType.BREAK || type === TokenType.CONTINUE || type === TokenType.IMPORT
        || type === TokenType.EXPORT || type === TokenType.DELETE || type === TokenType.TRY
        || type === TokenType.THROW) { return true; }
    return type === TokenType.ASYNC && pos + 1 < tokens.length
      && tokens[pos + 1].type === TokenType.FUNCTION;
  }

  private missingTerminatorMessage(): string {
    const next = this.peek();
    if (next.type === TokenType.EOF) {
      return "Missing ';' at end of input";
    }
    return "Missing ';' before '" + next.lexeme + "'";
  }

  private static requiresTerminator(stmt: StatementNode): boolean {
    return stmt instanceof VariableDeclaration
      || stmt instanceof ReturnStatement
      || stmt instanceof BreakStatement
      || stmt instanceof ContinueStatement
      || stmt instanceof ExpressionStatement
      || stmt instanceof DeleteStatement
      || stmt instanceof ThrowStatement
      || stmt instanceof ImportDeclaration;
  }

  private checkStatementTerminator(stmt: StatementNode, diagCountBefore: number): void {
    if (!Parser.requiresTerminator(stmt)) {
      return;
    }
    this.checkTerminator(diagCountBefore);
  }

  // =======================================================================
  // Helper methods — spans
  // =======================================================================

  private tokenEndColumn(token: Token): number {
    const len = token.hasScalarOffsets() ? token.scalarLength : token.length;
    const adjusted = len - 1 > 0 ? len - 1 : 0 as number;
    return token.column + adjusted;
  }

  private spanOf(token: Token): Span {
    const endCol = this.tokenEndColumn(token);
    return new Span(this.file, token.line, token.column, token.line, endCol,
      token.startScalarOffset, token.endScalarOffset());
  }

  private spanBetween(start: Token, end: Token): Span {
    const endCol = this.tokenEndColumn(end);
    return new Span(this.file, start.line, start.column, end.line, endCol,
      start.startScalarOffset, end.endScalarOffset());
  }

  private expressionSpan(expression: ExpressionNode): Span {
    const envelope = this.expressionEnvelopes.get(expression);
    return envelope === undefined ? expression.span : envelope;
  }

  private spanBetweenSpans(start: Span, end: Span): Span {
    return new Span(this.file, start.startLine, start.startColumn,
      end.endLine, end.endColumn,
      start.startScalarOffset, end.endScalarOffset);
  }

  private tokenSpanStartOfType(type: TypeNode): Token {
    const sp = type.span;
    return new Token(TokenType.IDENTIFIER, '', sp.startLine, sp.startColumn, 1 as number,
      sp.startScalarOffset, 0 as number);
  }

  private combineTokenAndSpan(start: Token, end: Span): Span {
    return new Span(this.file, start.line, start.column,
      end.endLine, end.endColumn,
      start.startScalarOffset, end.endScalarOffset);
  }

  // =======================================================================
  // Helper methods — errors
  // =======================================================================

  private error(code: DiagnosticCode, message: string, token: Token): void {
    this.diagnostics.push(this.fromTokenAnchor(code, 'error', message, token));
  }

  private functionExpressionStatementError(): void {
    if (this.v16Syntax) {
      this.subsetError(DiagnosticCode.E1042, 'Function expression statements require parentheses',
        this.peek(), 'function-expression-statement', 'parenthesized function expression statement',
        'Parenthesize an intended function expression statement; a declaration is a different form.');
    } else {
      this.error(DiagnosticCode.E1042, 'Function expression statements require parentheses', this.peek());
    }
  }

  private subsetError(code: DiagnosticCode, message: string, token: Token,
                      rule: string, expected: string, guidance: string,
                      difference: LanguageDifference | null = null): void {
    let lexeme = token.lexeme;
    let end = Math.min(80, lexeme.length);
    if (end < lexeme.length && end > 0) {
      const before = lexeme.charCodeAt(end - 1);
      const after = lexeme.charCodeAt(end);
      if (before >= 0xd800 && before <= 0xdbff && after >= 0xdc00 && after <= 0xdfff) { end--; }
    }
    let facts = new DiagnosticFacts('syntax.subset.' + rule, 'parse.subset',
      expected, token.type.name, [guidance]).withSyntax(new SyntaxContext(
      'subset.' + rule, [], token.type.name, lexeme.substring(0, end), lexeme.length,
      end < lexeme.length));
    if (difference !== null) { facts = facts.withLanguageDifference(difference); }
    this.diagnostics.push(this.fromTokenAnchor(code, 'error', message, token).withFacts(facts));
  }

  private expressionRequired(token: Token): void {
    const lexeme = token.lexeme;
    let end = Math.min(80, lexeme.length);
    if (end < lexeme.length && end > 0) {
      const before = lexeme.charCodeAt(end - 1);
      const after = lexeme.charCodeAt(end);
      if (before >= 0xd800 && before <= 0xdbff && after >= 0xdc00 && after <= 0xdfff) { end--; }
    }
    const facts = new DiagnosticFacts('syntax.expression-required', 'parse.expression',
      'DEAL expression', token.type.name,
      ['Provide the intended expression; no value or execution path is inferred from recovery.'])
      .withSyntax(new SyntaxContext('expression', [], token.type.name,
        lexeme.substring(0, end), lexeme.length, end < lexeme.length));
    this.diagnostics.push(this.fromTokenAnchor(DiagnosticCode.E1037, 'error',
      'Expected expression', token).withFacts(facts));
  }

  private expectedToken(code: DiagnosticCode, message: string, expected: TokenType): void {
    const token = this.peek();
    const lexeme = token.lexeme;
    let end = Math.min(80, lexeme.length);
    if (end < lexeme.length && end > 0) {
      const before = lexeme.charCodeAt(end - 1);
      const after = lexeme.charCodeAt(end);
      if (before >= 0xd800 && before <= 0xdbff && after >= 0xdc00 && after <= 0xdfff) { end--; }
    }
    const expectedKinds: string[] = expected === TokenType.IDENTIFIER
      ? ['IDENTIFIER', 'ASYNC', 'AS', 'FROM', 'OF'] : [expected.name];
    const facts = new DiagnosticFacts('syntax.expected-token', 'parse.token',
      expected.name, token.type.name, []).withSyntax(new SyntaxContext('token',
      expectedKinds, token.type.name, lexeme.substring(0, end), lexeme.length,
      end < lexeme.length));
    this.diagnostics.push(this.fromTokenAnchor(code, 'error', message, token).withFacts(facts));
  }

  private resultNotationError(start: Token, isAsync: boolean): void {
    const actual = isAsync ? 'ordinary result notation' : 'Promise<T> result notation';
    const expected = isAsync ? 'Promise<T> result notation' : 'ordinary result notation';
    const lexeme = start.lexeme;
    const end = Math.min(80, lexeme.length);
    const facts = new DiagnosticFacts('syntax.result-notation', 'parse.result',
      expected, actual,
      ['Choose the intended sync or async implementation and make its marker, result notation and callers consistent; no automatic Promise or await rewrite is implied.'])
      .withSyntax(new SyntaxContext('result-notation', [], start.type.name,
        lexeme.substring(0, end), lexeme.length, end < lexeme.length));
    this.diagnostics.push(this.fromTokenAnchor(DiagnosticCode.E1011, 'error',
      'Async implementations require Promise result notation; sync implementations forbid it', start)
      .withFacts(facts));
  }

  private restParameterError(message: string): void {
    if (this.v16Syntax) {
      this.subsetError(DiagnosticCode.E1047, message, this.peek(), 'rest-parameter',
        'fixed annotated parameters',
        'DEAL has no rest parameter syntax; choose the intended fixed signature or an explicitly typed collection parameter and update callers consistently.');
    } else {
      this.error(DiagnosticCode.E1047, message, this.peek());
    }
  }

  private rejectedSubset(code: DiagnosticCode, message: string, token: Token,
                         rule: string, expected: string, guidance: string,
                         feature: string): void {
    const lexeme = token.lexeme;
    let end = Math.min(80, lexeme.length);
    if (end < lexeme.length && end > 0) {
      const before = lexeme.charCodeAt(end - 1);
      const after = lexeme.charCodeAt(end);
      if (before >= 0xd800 && before <= 0xdbff && after >= 0xdc00 && after <= 0xdfff) { end--; }
    }
    const facts = new DiagnosticFacts('syntax.subset.' + rule, 'parse.subset',
      expected, token.type.name, [guidance]).withSyntax(new SyntaxContext(
      'subset.' + rule, [], token.type.name, lexeme.substring(0, end), lexeme.length,
      end < lexeme.length)).withLanguageDifference(new LanguageDifference(
      'TYPESCRIPT', 'UNSUPPORTED_SYNTAX', feature));
    this.diagnostics.push(this.fromTokenAnchor(code, 'error', message, token).withFacts(facts));
  }

  private recoverUnsupportedStatement(): void {
    let parentheses: number = 0;
    let brackets: number = 0;
    let braces: number = 0;
    while (!this.isAtEnd()) {
      const kind = this.peek().type;
      if (parentheses === 0 && brackets === 0 && braces === 0) {
        if (kind === TokenType.SEMICOLON) { this.advance(); return; }
        if (Parser.isStatementBoundary(kind) && kind !== TokenType.LBRACE) { return; }
      }
      if (kind === TokenType.LPAREN) { parentheses++; }
      else if (kind === TokenType.LBRACKET) { brackets++; }
      else if (kind === TokenType.LBRACE) { braces++; }
      else if (kind === TokenType.RPAREN) { if (parentheses === 0) { return; } parentheses--; }
      else if (kind === TokenType.RBRACKET) { if (brackets === 0) { return; } brackets--; }
      else if (kind === TokenType.RBRACE) { if (braces === 0) { return; } braces--; }
      this.advance();
    }
  }

  private errorOnNode(code: DiagnosticCode, message: string, node: ExpressionNode): void {
    const range = node.span.range();
    const notes: DiagnosticNote[] = [];
    if (range.origin === RangeOrigin.SYNTHETIC) {
      notes.push(new DiagnosticNote(
        'missing anchor: ' + this.file + ':' + node.span.startLine + ':' + node.span.startColumn, null));
    }
    this.diagnostics.push(new CompilerDiagnostic(code.code, 'error', message, range, notes));
  }

  private fromTokenAnchor(code: DiagnosticCode, severity: string,
                          message: string, token: Token): CompilerDiagnostic {
    const range = token.range(this.file);
    const notes: DiagnosticNote[] = [];
    if (range.origin === RangeOrigin.SYNTHETIC) {
      notes.push(new DiagnosticNote(
        'missing anchor: ' + this.file + ':' + token.line + ':' + token.column, null));
    }
    return new CompilerDiagnostic(code.code, severity, message, range, notes);
  }

  // =======================================================================
  // Helper methods — error recovery
  // =======================================================================

  private synchronize(): void {
    while (!this.isAtEnd()) {
      if (Parser.isStatementBoundary(this.peek().type)) {
        if (this.peek().type === TokenType.SEMICOLON) {
          this.advance();
        }
        return;
      }
      this.advance();
    }
  }

  private synchronizeTo(...targets: TokenType[]): void {
    while (!this.isAtEnd()) {
      const type = this.peek().type;
      for (let i = 0; i < targets.length; i++) {
        if (type === targets[i]) {
          return;
        }
      }
      if (Parser.isStatementBoundary(type)) {
        return;
      }
      this.advance();
    }
  }

  private static isStatementBoundary(type: TokenType): boolean {
    return type === TokenType.RBRACE || type === TokenType.LET || type === TokenType.CONST
      || type === TokenType.CLASS
      || type === TokenType.FUNCTION || type === TokenType.ASYNC || type === TokenType.RETURN
      || type === TokenType.IF || type === TokenType.WHILE || type === TokenType.FOR
      || type === TokenType.BREAK || type === TokenType.CONTINUE || type === TokenType.IMPORT
      || type === TokenType.EXPORT || type === TokenType.DELETE || type === TokenType.TRY
      || type === TokenType.THROW || type === TokenType.SEMICOLON || type === TokenType.EOF;
  }

  private static canStartExpression(type: TokenType): boolean {
    return type === TokenType.NULL || type === TokenType.TRUE || type === TokenType.FALSE
      || type === TokenType.NUMBER_LITERAL || type === TokenType.REJECTED_BIGINT
      || type === TokenType.STRING_LITERAL || type === TokenType.TEMPLATE_LITERAL || type === TokenType.IDENTIFIER
      || type === TokenType.BANG || type === TokenType.MINUS || type === TokenType.INCREMENT
      || type === TokenType.DECREMENT
      || type === TokenType.LPAREN
      || type === TokenType.LBRACKET || type === TokenType.LBRACE || type === TokenType.FUNCTION
      || type === TokenType.AWAIT || type === TokenType.ASYNC || type === TokenType.AS
      || type === TokenType.FROM || type === TokenType.OF || type === TokenType.TYPEOF;
  }

  // =======================================================================
  // Helper methods — precedence
  // =======================================================================

  private getBinaryPrecedence(type: TokenType): number {
    if (type === TokenType.OR) {
      return Parser.PREC_OR;
    }
    if (type === TokenType.AND) {
      return Parser.PREC_AND;
    }
    if (type === TokenType.EQ_STRICT || type === TokenType.NEQ_STRICT) {
      return Parser.PREC_EQUALITY;
    }
    if (type === TokenType.LT || type === TokenType.LTE || type === TokenType.GT
        || type === TokenType.GTE || type === TokenType.AS || type === TokenType.INSTANCEOF) {
      return Parser.PREC_RELATIONAL;
    }
    if (type === TokenType.PLUS || type === TokenType.MINUS) {
      return Parser.PREC_ADDITIVE;
    }
    if (type === TokenType.STAR || type === TokenType.SLASH
        || this.v16Syntax && type === TokenType.PERCENT) {
      return Parser.PREC_MULTIPLICATIVE;
    }
    return Parser.PREC_NONE;
  }

  private static tokenToBinaryOp(type: TokenType): BinaryOp {
    if (type === TokenType.PLUS) {
      return BinaryOp.ADD;
    }
    if (type === TokenType.MINUS) {
      return BinaryOp.SUB;
    }
    if (type === TokenType.STAR) {
      return BinaryOp.MUL;
    }
    if (type === TokenType.SLASH) {
      return BinaryOp.DIV;
    }
    if (type === TokenType.PERCENT) {
      return BinaryOp.REM;
    }
    if (type === TokenType.EQ_STRICT) {
      return BinaryOp.EQ;
    }
    if (type === TokenType.NEQ_STRICT) {
      return BinaryOp.NEQ;
    }
    if (type === TokenType.LT) {
      return BinaryOp.LT;
    }
    if (type === TokenType.LTE) {
      return BinaryOp.LTE;
    }
    if (type === TokenType.GT) {
      return BinaryOp.GT;
    }
    if (type === TokenType.GTE) {
      return BinaryOp.GTE;
    }
    if (type === TokenType.AND) {
      return BinaryOp.AND;
    }
    if (type === TokenType.OR) {
      return BinaryOp.OR;
    }
    throw new Error('Unexpected binary operator token: ' + type.name);
  }

  private static isValidAssignmentTarget(expr: ExpressionNode): boolean {
    return expr instanceof IdentifierExpr
      || expr instanceof MemberAccessExpr
      || expr instanceof IndexExpr;
  }

  // =======================================================================
  // Helper methods — misc
  // =======================================================================

  private emptyBlock(): Block {
    return new Block(new Span(this.file, 1 as number, 1 as number, 1 as number, 1 as number,
      Span.UNKNOWN_OFFSET, Span.UNKNOWN_OFFSET), []);
  }

  // Decode a string token after successful lexical validation. Shared by
  // the ordinary parser and the declarative UI literal consumer.
  static unescapeString(lexeme: string): string {
    return TemplateScanner.decodeText(lexeme.substring(1, lexeme.length - 1));
  }
}
