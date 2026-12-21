import { UiSpan, UiImport, Expr, PathExpr } from './model';
import { UiExpressionParser, TokenKind, TokenT } from './expression-parser';
import { lexUiSyntax, UiSyntaxToken, UiSyntaxTokenKind } from './syntax-tokens';
import { parseUiSyntaxParameters, parseUiSyntaxType, UiSyntaxParameter } from './syntax-parameters';
import { UiDiagnostic } from './diagnostic';

// These syntax-only nodes retain authored type and delimiter facts. They are
// deliberately not production Node/ViewModule instances and cannot be passed
// to generation or semantic admission.
export class UiSyntaxBody {
  readonly span: UiSpan;
  readonly nodes: UiSyntaxNode[];

  constructor(span: UiSpan, nodes: UiSyntaxNode[]) {
    this.span = span;
    this.nodes = nodes.slice();
  }
}

export abstract class UiSyntaxNode {
  readonly span: UiSpan;
  constructor(span: UiSpan) { this.span = span; }
}

export class UiSyntaxCall extends UiSyntaxNode {
  readonly name: string;
  readonly arguments_: Map<string, Expr>;
  readonly argumentSpan: UiSpan;
  readonly body: UiSyntaxBody | null;

  constructor(name: string, args: Map<string, Expr>, argumentSpan: UiSpan,
              body: UiSyntaxBody | null, span: UiSpan) {
    super(span);
    this.name = name;
    this.arguments_ = new Map<string, Expr>(args);
    this.argumentSpan = argumentSpan;
    this.body = body;
  }
}

export class UiSyntaxWhen extends UiSyntaxNode {
  readonly condition: Expr;
  readonly conditionSpan: UiSpan;
  readonly thenBody: UiSyntaxBody;
  readonly elseBody: UiSyntaxBody | null;

  constructor(condition: Expr, conditionSpan: UiSpan, thenBody: UiSyntaxBody,
              elseBody: UiSyntaxBody | null, span: UiSpan) {
    super(span);
    this.condition = condition;
    this.conditionSpan = conditionSpan;
    this.thenBody = thenBody;
    this.elseBody = elseBody;
  }
}

export class UiSyntaxForEach extends UiSyntaxNode {
  readonly source: PathExpr;
  readonly item: UiSyntaxParameter;
  readonly key: PathExpr;
  readonly argumentSpan: UiSpan;
  readonly body: UiSyntaxBody;

  constructor(source: PathExpr, item: UiSyntaxParameter, key: PathExpr,
              argumentSpan: UiSpan, body: UiSyntaxBody, span: UiSpan) {
    super(span);
    this.source = source;
    this.item = item;
    this.key = key;
    this.argumentSpan = argumentSpan;
    this.body = body;
  }
}

export class UiSyntaxView {
  readonly name: string;
  readonly exported: boolean;
  readonly root: boolean;
  readonly parameters: UiSyntaxParameter[];
  readonly parameterSpan: UiSpan;
  readonly body: UiSyntaxBody;
  readonly span: UiSpan;

  constructor(name: string, exported: boolean, root: boolean, parameters: UiSyntaxParameter[],
              parameterSpan: UiSpan, body: UiSyntaxBody, span: UiSpan) {
    this.name = name;
    this.exported = exported;
    this.root = root;
    this.parameters = parameters.slice();
    this.parameterSpan = parameterSpan;
    this.body = body;
    this.span = span;
  }
}

export class UiSyntaxViewModule {
  readonly imports: UiImport[];
  readonly views: UiSyntaxView[];

  constructor(imports: UiImport[], views: UiSyntaxView[]) {
    this.imports = imports.slice();
    this.views = views.slice();
  }
}

// One-to-one projection preserves indices for the shared annotation window.
function grammarTokens(tokens: UiSyntaxToken[]): TokenT[] {
  const result: TokenT[] = [];
  for (const token of tokens) {
    let kind: TokenKind = TokenKind.SYMBOL;
    if (token.kind === UiSyntaxTokenKind.ID) kind = TokenKind.ID;
    else if (token.kind === UiSyntaxTokenKind.STRING) kind = TokenKind.STRING;
    else if (token.kind === UiSyntaxTokenKind.NUMBER) kind = TokenKind.NUMBER;
    else if (token.kind === UiSyntaxTokenKind.TEMPLATE) kind = TokenKind.TEMPLATE;
    else if (token.kind === UiSyntaxTokenKind.EOF) kind = TokenKind.EOF;
    const span = token.span;
    result.push(new TokenT(kind, token.text, span.line, span.column, span.endLine, span.endColumn));
  }
  return result;
}

class UiSyntaxViewParser extends UiExpressionParser {
  private readonly projected: UiSyntaxToken[];

  constructor(file: string, tokens: UiSyntaxToken[]) {
    super(file, grammarTokens(tokens), true);
    this.projected = tokens;
  }

  views(): UiSyntaxViewModule {
    const imports = this.imports();
    const views: UiSyntaxView[] = [];
    while (!this.at(TokenKind.EOF)) {
      const root = this.matchText('@ui-root');
      const exported = this.matchText('export');
      const start = this.requireText('view');
      const name = this.id();
      const parameters = parseUiSyntaxParameters(this.projected, this.position);
      this.position = parameters.next;
      this.requireText(':');
      this.requireText('View');
      const body = this.body();
      views.push(new UiSyntaxView(name, exported, root, parameters.parameters, parameters.span, body, this.span(start)));
    }
    if (views.length === 0) this.fail('UI1001', 'At least one view is required', this.peek());
    return new UiSyntaxViewModule(imports, views);
  }

  private body(): UiSyntaxBody {
    const open = this.requireText('{');
    const nodes: UiSyntaxNode[] = [];
    while (!this.matchText('}')) nodes.push(this.node());
    return new UiSyntaxBody(this.span(open), nodes);
  }

  private node(): UiSyntaxNode {
    const start = this.peek();
    if (this.atText('if')) this.unsupported('UI1021', 'Imperative if is not a view node; use When(condition) { ... } Else { ... }', start);
    if (this.atText('<')) this.unsupported('UI1021', 'JSX is not supported; use a named component invocation', start);
    if (this.atNamespacedStructural('When') || this.atNamespacedStructural('ForEach')) {
      const structural = this.tokens[this.position + 2].text;
      this.fail('UI1014', 'Structural control flow is not namespaced; write ' + structural
        + '(...) instead of ui.' + structural + '(...)', start);
    }
    if (this.atText('When')) return this.whenNode();
    if (this.matchText('ForEach')) {
      const open = this.requireText('(');
      if (!this.at(TokenKind.ID)) this.collectionError();
      const source = this.path();
      if (!this.atText(',')) this.collectionError();
      this.requireText(',');
      const item = this.id();
      this.requireText(':');
      const annotation = parseUiSyntaxType(this.projected, this.position);
      this.position = annotation.next;
      this.requireText(',');
      this.requireText('key');
      this.requireText(':');
      const key = this.path();
      this.requireText(')');
      const argumentSpan = this.span(open);
      const body = this.body();
      return new UiSyntaxForEach(source, new UiSyntaxParameter(item, annotation.type), key, argumentSpan, body, this.span(start));
    }
    const name = this.qualified();
    const open = this.requireText('(');
    const args = new Map<string, Expr>();
    if (!this.atText(')')) {
      let more: boolean = true;
      while (more) {
        if (this.atText('{')) this.unsupported('UI1023', 'Object-wrapped props are not supported; write Component(prop: value)', this.peek());
        if (!this.at(TokenKind.ID) || this.position + 1 >= this.tokens.length || this.tokens[this.position + 1].text !== ':') {
          this.unsupported('UI1023', 'Positional arguments are not supported; write Component(prop: value)', this.peek());
        }
        const argument = this.id();
        this.requireText(':');
        const value = this.expression();
        if (args.has(argument)) this.fail('UI1004', "Duplicate argument '" + argument + "'", start);
        args.set(argument, value);
        more = this.matchText(',') && !this.atText(')');
      }
    }
    this.requireText(')');
    const argumentSpan = this.span(open);
    const body = this.atText('{') ? this.body() : null;
    this.matchText(';');
    return new UiSyntaxCall(name, args, argumentSpan, body, this.span(start));
  }

  private whenNode(): UiSyntaxWhen {
    const start = this.requireText('When');
    const open = this.requireText('(');
    const condition = this.expression();
    this.requireText(')');
    const conditionSpan = this.span(open);
    const yes = this.body();
    let no: UiSyntaxBody | null = null;
    if (this.matchText('Else')) {
      if (this.atText('When')) {
        const nested = this.whenNode();
        no = new UiSyntaxBody(nested.span, [nested]);
      } else if (this.atText('{')) {
        no = this.body();
      } else {
        this.fail('UI1009', "Expected '{' or 'When' after Else", this.peek());
      }
    }
    return new UiSyntaxWhen(condition, conditionSpan, yes, no, this.span(start));
  }

  private collectionError(): void {
    this.unsupported('UI1022', 'ForEach requires a direct collection path; prepare computed collections in DEAL', this.peek());
  }
}

// Complete nonnumeric syntax only: lexer/prerequisite failure or a single
// authored parse failure throws before any module can escape.
export function parseUiSyntaxViews(file: string, source: string): UiSyntaxViewModule {
  try {
    return new UiSyntaxViewParser(file, lexUiSyntax(file, source)).views();
  } catch (error) {
    if (error instanceof UiDiagnostic) {
      throw error.withSources(new Map<string, string>([[file, source]]));
    }
    throw error as Error;
  }
}
