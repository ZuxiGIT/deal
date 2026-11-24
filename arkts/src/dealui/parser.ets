// UiParser — port of deal.ui.UiParser: the Deal UI view/pack grammar
// (hand-rolled lexer + parser) with byte-faithful diagnostics.

import {
  UiSpan, UiImport, TypeRef, UiParameter, Expr, Literal, PathExpr, Unary, Binary,
  Has, Action, Node, Call, When, ForEach, View, ViewModule, UiField, PackClass,
  Contract, ChildrenContract, ParentContract, EventContract, AccessibilityContract,
  TokenPropContract, CapabilityContract, Component, Token, PackModule
} from './model';
import { UiDiagnostic } from './diagnostic';
import { CanonicalJson } from '../semantic/ir/canonical-json';
import { InspectionDiagnostics } from './inspection-diagnostics';

export class DamagedUiNode extends Node {}

export class InspectedViews {
  readonly module: ViewModule | null;

  constructor(module: ViewModule | null) {
    this.module = module;
  }
}

enum TokenKind { ID, STRING, NUMBER, SYMBOL, EOF }

class TokenT {
  readonly kind: TokenKind;
  readonly text: string;
  readonly line: number;
  readonly column: number;
  readonly endLine: number;
  readonly endColumn: number;

  constructor(kind: TokenKind, text: string, line: number, column: number,
              endLine: number, endColumn: number) {
    this.kind = kind;
    this.text = text;
    this.line = line;
    this.column = column;
    this.endLine = endLine;
    this.endColumn = endColumn;
  }
}

const TWO_OPS = ['||', '&&', '===', '!==', '<=', '>='];
const SYMBOL_CHARS = '{}()[]:,.?;=+-*/!<>|';

export class UiParser {
  private readonly file: string;
  private readonly tokens: TokenT[];
  private position: number = 0;
  private inspection: InspectionDiagnostics | null = null;

  static inspectViews(file: string, source: string,
                      diagnostics: InspectionDiagnostics): InspectedViews {
    try {
      const parser = new UiParser(file, source);
      parser.inspection = diagnostics;
      return new InspectedViews(parser.views(source));
    } catch (error) {
      if (!(error instanceof UiDiagnostic)) {
        throw error as Error;
      }
      diagnostics.ui(error.file === '<source>'
        ? new UiDiagnostic(error.code, error.message, file, error.line, error.column,
          error.expected, error.actual, error.endLine, error.endColumn,
          error.repairArtifact) : error);
      return new InspectedViews(null);
    }
  }

  private constructor(file: string, source: string) {
    this.file = file;
    this.tokens = UiParser.lex(source);
  }

  static parseViews(file: string, source: string): ViewModule {
    return new UiParser(file, source).views(source);
  }

  static parsePack(file: string, source: string): PackModule {
    return new UiParser(file, source).pack(source);
  }

  private views(source: string): ViewModule {
    const imports = this.imports();
    const views: View[] = [];
    while (!this.at(TokenKind.EOF)) {
      const root = this.matchText('@ui-root');
      const exported = this.matchText('export');
      const start = this.requireText('view');
      const name = this.id();
      this.requireText('(');
      const parameters: UiParameter[] = [];
      if (!this.atText(')')) {
        let more = true;
        while (more) {
          const parameter = this.id();
          this.requireText(':');
          parameters.push(new UiParameter(parameter, this.type()));
          more = this.matchText(',') && !this.atText(')');
        }
      }
      this.requireText(')');
      this.requireText(':');
      this.requireText('View');
      views.push(new View(exported, root, name, parameters, this.nodes(), this.span(start)));
    }
    if (views.length === 0) {
      this.fail('UI1001', 'At least one view is required', this.peek());
    }
    return new ViewModule(imports, views, source);
  }

  private pack(source: string): PackModule {
    const imports = this.imports();
    let version = 'unversioned';
    if (this.matchText('pack')) {
      this.requireText('version');
      version = this.stringLit();
      this.requireText(';');
    }
    const classes = new Map<string, PackClass>();
    const components = new Map<string, Component>();
    const tokens = new Map<string, Token>();
    while (!this.at(TokenKind.EOF)) {
      this.requireText('export');
      const start = this.peek();
      if (this.matchText('class')) {
        const name = this.id();
        this.requireText('{');
        const fields: UiField[] = [];
        while (!this.matchText('}')) {
          const field = this.peek();
          const fieldName = this.id();
          const optional = this.matchText('?');
          this.requireText(':');
          const type = this.typeOf(optional);
          const value = this.matchText('=') ? this.packDefault() : null;
          this.matchText(';');
          fields.push(new UiField(fieldName, type, value, this.span(field)));
        }
        this.duplicate(classes, name, new PackClass(name, fields, this.span(start)));
      } else if (this.matchText('component')) {
        const name = this.id();
        this.requireText('(');
        this.requireText('props');
        this.requireText(':');
        const props = this.qualified();
        this.requireText(')');
        this.requireText(':');
        this.requireText('View');
        const contracts: Contract[] = [];
        if (this.matchText('{')) {
          while (!this.matchText('}')) {
            if (this.matchText('children')) {
              const required = this.matchText('required');
              if (!required) {
                this.matchText('optional');
              }
              let componentType: string | null = null;
              if (this.at(TokenKind.ID)) {
                let types = this.qualified();
                while (this.matchText('|')) {
                  types += '|' + this.qualified();
                }
                componentType = types;
              }
              contracts.push(new ChildrenContract(required, componentType));
            } else if (this.matchText('parent')) {
              this.requireText('required');
              let types = this.qualified();
              while (this.matchText('|')) {
                types += '|' + this.qualified();
              }
              contracts.push(new ParentContract(types));
            } else if (this.matchText('event')) {
              const prop = this.id();
              let payload: TypeRef | null = null;
              if (this.matchText('(')) {
                this.requireText('payload');
                this.requireText(':');
                payload = this.type();
                this.requireText(')');
              }
              contracts.push(new EventContract(prop, payload));
            } else if (this.matchText('accessibility')) {
              contracts.push(new AccessibilityContract(this.id()));
            } else if (this.matchText('token')) {
              contracts.push(new TokenPropContract(this.id()));
            } else if (this.matchText('capability')) {
              contracts.push(new CapabilityContract(this.stringLit()));
            } else {
              this.fail('UI1002', 'Expected component contract', this.peek());
            }
            this.requireText(';');
          }
        } else {
          this.requireText(';');
        }
        this.duplicate(components, name, new Component(name, props, contracts, this.span(start)));
      } else if (this.matchText('token')) {
        const name = this.id();
        this.requireText(':');
        const type = this.type();
        const value = this.matchText('=') ? this.packDefault() : null;
        this.requireText(';');
        this.duplicate(tokens, name, new Token(name, type, value, this.span(start)));
      } else {
        this.fail('UI1003', 'Expected pack class, component, or token', this.peek());
      }
    }
    return new PackModule(version, CanonicalJson.sha256Hex(source), imports, classes,
      components, tokens, source);
  }

  private imports(): UiImport[] {
    const result: UiImport[] = [];
    while (this.atText('import')) {
      const start = this.take();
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

  private nodes(): Node[] {
    this.requireText('{');
    const result: Node[] = [];
    while (!this.matchText('}')) {
      if (this.inspection !== null && this.at(TokenKind.EOF)) {
        this.requireText('}');
      }
      const start = this.position;
      try {
        result.push(this.node());
      } catch (error) {
        const inspection = this.inspection;
        if (inspection === null || !(error instanceof UiDiagnostic)) {
          throw error as Error;
        }
        inspection.ui(error);
        result.push(new DamagedUiNode(new UiSpan(this.file,
          this.tokens[start].line, this.tokens[start].column)));
        this.recoverNode(start);
        if (this.at(TokenKind.EOF)) {
          return result.slice();
        }
      }
    }
    return result.slice();
  }

  private recoverNode(start: number): void {
    this.position = start;
    const stack: string[] = [];
    let headerClosed = false;
    while (!this.at(TokenKind.EOF)) {
      const text = this.peek().kind === TokenKind.SYMBOL ? this.peek().text : '';
      if (stack.length === 0 && text === '}') {
        return;
      }
      if (headerClosed && stack.length === 0 && text !== '{') {
        if (this.matchText('Else')) {
          headerClosed = false;
          continue;
        }
        this.matchText(';');
        return;
      }
      if (text === '(' || text === '[' || text === '{') {
        stack.push(text === '(' ? ')' : text === '[' ? ']' : '}');
      } else if (text === ')' || text === ']' || text === '}') {
        if (stack.length === 0 || stack[stack.length - 1] !== text) {
          let braces: number = 0;
          for (let i: number = 0; i < stack.length; i++) {
            if (stack[i] === '}') {
              braces++;
            }
          }
          while (!this.at(TokenKind.EOF)) {
            if (this.atText('}')) {
              if (braces === 0) {
                return;
              }
              braces--;
            } else if (this.atText('{')) {
              braces++;
            }
            this.take();
          }
          return;
        }
        stack.pop();
        headerClosed = stack.length === 0;
      }
      this.take();
    }
  }

  private node(): Node {
    const start = this.peek();
    if (this.atNamespacedStructural('When') || this.atNamespacedStructural('ForEach')) {
      const structural = this.tokens[this.position + 2].text;
      this.fail('UI1014', 'Structural control flow is not namespaced; write ' + structural
        + '(...) instead of ui.' + structural + '(...)', start);
    }
    if (this.matchText('When')) {
      this.requireText('(');
      const condition = this.expression();
      this.requireText(')');
      const yes = this.nodes();
      const no = this.matchText('Else') ? this.nodes() : [];
      return new When(condition, yes, no, this.span(start));
    }
    if (this.matchText('ForEach')) {
      this.requireText('(');
      const source = this.path();
      this.requireText(',');
      const item = this.id();
      this.requireText(':');
      const itemType = this.type();
      this.requireText(',');
      this.requireText('key');
      this.requireText(':');
      const key = this.path();
      this.requireText(')');
      return new ForEach(source, new UiParameter(item, itemType), key, this.nodes(),
        this.span(start));
    }
    const name = this.qualified();
    this.requireText('(');
    const args = new Map<string, Expr>();
    if (!this.atText(')')) {
      let more = true;
      while (more) {
        const argument = this.id();
        this.requireText(':');
        if (args.has(argument)) {
          this.fail('UI1004', 'Duplicate argument \'' + argument + '\'', start);
        }
        args.set(argument, this.expression());
        more = this.matchText(',') && !this.atText(')');
      }
    }
    this.requireText(')');
    let childBlock: UiSpan | null = null;
    let children: Node[] = [];
    if (this.atText('{')) {
      const childStart = this.peek();
      children = this.nodes();
      childBlock = this.span(childStart);
    }
    this.matchText(';');
    return new Call(name, args, children, childBlock, this.span(start));
  }

  private expression(): Expr {
    const value = this.binary(1);
    if (this.atText('?')) {
      this.fail('UI1015', 'Conditional expressions are not part of Deal UI; render '
        + 'alternatives with When(condition) { ... } Else { ... }', this.peek());
    }
    return value;
  }

  private binary(level: number): Expr {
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

  private precedence(operator: string): number {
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

  private unary(): Expr {
    const start = this.peek();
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
        if (fields.has(field)) {
          this.fail('UI1005', 'Duplicate action field \'' + field + '\'', start);
        }
        fields.set(field, this.expression());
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
      return new Literal(parseFloat(this.take().text), 'number', this.span(start));
    }
    const value = this.path();
    if (this.atText('(')) {
      this.fail('UI1016', 'Function calls are not supported in view expressions. '
        + 'Compute this value in DEAL and bind a state/row field.', this.peek());
    }
    return value;
  }

  private packDefault(): Expr {
    const start = this.peek();
    if (this.matchText('-')) {
      const number = this.take();
      if (number.kind === TokenKind.NUMBER) {
        return new Literal(-parseFloat(number.text), 'number', this.span(start));
      }
      this.fail('UI1006', 'Expected numeric pack default', number);
    }
    if (this.matchText('[')) {
      const values: Expr[] = [];
      if (!this.atText(']')) {
        let more = true;
        while (more) {
          values.push(this.packDefault());
          more = this.matchText(',') && !this.atText(']');
        }
      }
      this.requireText(']');
      return new Literal(values.slice(), 'array', this.span(start));
    }
    if (this.matchText('{')) {
      const values = new Map<string, Expr>();
      if (!this.atText('}')) {
        let more = true;
        while (more) {
          const name = this.id();
          this.requireText(':');
          values.set(name, this.packDefault());
          more = this.matchText(',') && !this.atText('}');
        }
      }
      this.requireText('}');
      return new Literal(new Map<string, Expr>(values), 'object', this.span(start));
    }
    return this.unary();
  }

  private path(): PathExpr {
    const start = this.peek();
    const parts: string[] = [];
    parts.push(this.id());
    while (this.matchText('.')) {
      parts.push(this.id());
    }
    return new PathExpr(parts, this.span(start));
  }

  private type(): TypeRef {
    return this.typeOf(false);
  }

  private typeOf(optional: boolean): TypeRef {
    const name = this.qualified();
    let dimensions = 0;
    while (this.matchText('[')) {
      this.requireText(']');
      dimensions++;
    }
    let isOptional = optional;
    if (this.matchText('|')) {
      this.requireText('null');
      isOptional = true;
    }
    return TypeRef.of(name, isOptional, dimensions);
  }

  private qualified(): string {
    let value = this.id();
    while (this.matchText('.')) {
      value += '.' + this.id();
    }
    return value;
  }

  private id(): string {
    if (!this.at(TokenKind.ID)) {
      this.fail('UI1007', 'Expected identifier', this.peek());
    }
    return this.take().text;
  }

  private stringLit(): string {
    if (!this.at(TokenKind.STRING)) {
      this.fail('UI1008', 'Expected string literal', this.peek());
    }
    return this.take().text;
  }

  private span(token: TokenT): UiSpan {
    const end = this.position === 0 ? token : this.previous();
    return new UiSpan(this.file, token.line, token.column, end.endLine, end.endColumn);
  }

  private peek(): TokenT {
    return this.tokens[this.position];
  }

  private previous(): TokenT {
    return this.tokens[this.position - 1];
  }

  private take(): TokenT {
    return this.tokens[this.position++];
  }

  private atNamespacedStructural(name: string): boolean {
    return this.position + 2 < this.tokens.length
      && this.tokens[this.position].kind === TokenKind.ID
      && this.tokens[this.position + 1].kind === TokenKind.SYMBOL
      && this.tokens[this.position + 2].kind === TokenKind.ID
      && this.tokens[this.position].text === 'ui'
      && this.tokens[this.position + 1].text === '.'
      && this.tokens[this.position + 2].text === name;
  }

  private at(kind: TokenKind): boolean {
    return this.peek().kind === kind;
  }

  private atText(text: string): boolean {
    return (this.at(TokenKind.ID) || this.at(TokenKind.SYMBOL))
      && this.peek().text === text;
  }

  private matchText(text: string): boolean {
    if (!this.atText(text)) {
      return false;
    }
    this.position++;
    return true;
  }

  private requireText(text: string): TokenT {
    if (!this.atText(text)) {
      const token = this.peek();
      throw new UiDiagnostic('UI1009', 'Expected \'' + text + '\'', this.file,
        token.line, token.column, text,
        token.kind === TokenKind.EOF ? 'end of input' : token.text,
        token.endLine, token.endColumn);
    }
    return this.take();
  }

  private fail(code: string, message: string, token: TokenT): void {
    throw new UiDiagnostic(code, message, this.file, token.line, token.column,
      '', token.kind === TokenKind.EOF ? 'end of input' : token.text,
      token.endLine, token.endColumn);
  }

  private duplicate(map: Map<string, Object>, name: string, value: Object): void {
    if (map.has(name)) {
      this.fail('UI1010', 'Duplicate declaration \'' + name + '\'', this.previous());
    }
    map.set(name, value);
  }

  private static lex(source: string): TokenT[] {
    const result: TokenT[] = [];
    let i = 0;
    let line = 1;
    let column = 1;
    while (i < source.length) {
      const c = source.charAt(i);
      if (UiParser.isWhitespace(c)) {
        if (c === '\n') {
          line++;
          column = 1;
        } else {
          column++;
        }
        i++;
        continue;
      }
      if (c === '/' && i + 1 < source.length && source.charAt(i + 1) === '/') {
        const start = i;
        const startColumn = column;
        while (i < source.length && source.charAt(i) !== '\n') {
          i++;
          column++;
        }
        const comment = source.substring(start, i).trim();
        if (comment === '// @ui-root') {
          result.push(new TokenT(TokenKind.ID, '@ui-root', line, startColumn, line,
            column - 1));
        }
        continue;
      }
      if (c === '/' && i + 1 < source.length && source.charAt(i + 1) === '*') {
        i += 2;
        column += 2;
        let closed = false;
        while (i < source.length) {
          if (i + 1 < source.length && source.charAt(i) === '*'
              && source.charAt(i + 1) === '/') {
            i += 2;
            column += 2;
            closed = true;
            break;
          }
          if (source.charAt(i) === '\n') {
            line++;
            column = 1;
            i++;
          } else {
            i++;
            column++;
          }
        }
        if (!closed) {
          throw new UiDiagnostic('UI1011', 'Unterminated comment', '<source>', line, column);
        }
        continue;
      }
      const startLine = line;
      const startColumn = column;
      if (UiParser.isLetter(c) || c === '_') {
        const start = i++;
        column++;
        while (i < source.length
            && (UiParser.isLetterOrDigit(source.charAt(i)) || source.charAt(i) === '_')) {
          i++;
          column++;
        }
        result.push(new TokenT(TokenKind.ID, source.substring(start, i), startLine,
          startColumn, line, column - 1));
        continue;
      }
      if (UiParser.isDigit(c)) {
        const start = i++;
        column++;
        while (i < source.length && UiParser.isDigit(source.charAt(i))) {
          i++;
          column++;
        }
        if (i < source.length && source.charAt(i) === '.') {
          i++;
          column++;
          while (i < source.length && UiParser.isDigit(source.charAt(i))) {
            i++;
            column++;
          }
        }
        result.push(new TokenT(TokenKind.NUMBER, source.substring(start, i), startLine,
          startColumn, line, column - 1));
        continue;
      }
      if (c === '"') {
        i++;
        column++;
        let value = '';
        let closed = false;
        while (i < source.length) {
          const d = source.charAt(i++);
          column++;
          if (d === '"') {
            closed = true;
            break;
          }
          if (d === '\\') {
            if (i >= source.length) {
              break;
            }
            const e = source.charAt(i++);
            column++;
            if (e === 'n') {
              value += '\n';
            } else if (e === 'r') {
              value += '\r';
            } else if (e === 't') {
              value += '\t';
            } else if (e === '"') {
              value += '"';
            } else if (e === '\\') {
              value += '\\';
            } else {
              throw new UiDiagnostic('UI1012', 'Unsupported escape', '<source>',
                startLine, startColumn);
            }
          } else {
            value += d;
          }
        }
        if (!closed) {
          throw new UiDiagnostic('UI1012', 'Unterminated string', '<source>',
            startLine, startColumn);
        }
        result.push(new TokenT(TokenKind.STRING, value, startLine, startColumn, line,
          column - 1));
        continue;
      }
      const two = i + 1 < source.length ? source.substring(i, i + 2) : '';
      const three = i + 2 < source.length ? source.substring(i, i + 3) : '';
      if (TWO_OPS.indexOf(two) >= 0 || three === '===' || three === '!==') {
        const op = (three === '===' || three === '!==') ? three : two;
        result.push(new TokenT(TokenKind.SYMBOL, op, startLine, startColumn, line,
          startColumn + op.length - 1));
        i += op.length;
        column += op.length;
        continue;
      }
      if (SYMBOL_CHARS.indexOf(c) >= 0) {
        result.push(new TokenT(TokenKind.SYMBOL, c, startLine, startColumn, line, column));
        i++;
        column++;
        continue;
      }
      throw new UiDiagnostic('UI1013', 'Unexpected character \'' + c + '\'', '<source>',
        line, column);
    }
    result.push(new TokenT(TokenKind.EOF, '', line, column, line, column));
    return result.slice();
  }

  private static isWhitespace(c: string): boolean {
    return c === ' ' || c === '\t' || c === '\n' || c === '\r'
      || c === '\u000b' || c === '\f';
  }

  private static isLetter(c: string): boolean {
    const code = c.charCodeAt(0);
    return (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
  }

  private static isDigit(c: string): boolean {
    const code = c.charCodeAt(0);
    return code >= 48 && code <= 57;
  }

  private static isLetterOrDigit(c: string): boolean {
    return UiParser.isLetter(c) || UiParser.isDigit(c);
  }
}
