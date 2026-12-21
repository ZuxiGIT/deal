// UiParser — port of deal.ui.UiParser: the Deal UI view/pack grammar
// (hand-rolled lexer + parser) with byte-faithful diagnostics.

import {
  UiSpan, UiImport, TypeRef, UiParameter, Expr, Literal,
  Node, Call, When, ForEach, View, ViewModule, UiField, PackClass,
  Contract, ChildrenContract, ParentContract, EventContract, AccessibilityContract,
  TokenPropContract, CapabilityContract, Component, Token, PackModule
} from './model';
import { UiDiagnostic } from './diagnostic';
import { CanonicalJson } from '../semantic/ir/canonical-json';
import { InspectionDiagnostics } from './inspection-diagnostics';
import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import { ScalarSourceCursor } from '../source/scalar-cursor';
import { UiExpressionParser, TokenKind, TokenT } from './expression-parser';

export class DamagedUiNode extends Node {}

export class InspectedViews {
  readonly module: ViewModule | null;

  constructor(module: ViewModule | null) {
    this.module = module;
  }
}

const TWO_OPS = ['||', '&&', '===', '!==', '<=', '>='];
const SYMBOL_CHARS = '{}()[]:,.?;=+-*/!<>|';

export class UiParser extends UiExpressionParser {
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
    super(file, UiParser.lex(file, source));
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
              let payloadAnnotation: string | null = null;
              if (this.matchText('(')) {
                this.requireText('payload');
                this.requireText(':');
                const startOffset: number = this.peek().startOffset;
                payload = this.type();
                const endOffset: number = this.previous().endOffset;
                this.requireText(')');
                payloadAnnotation = source.substring(startOffset, endOffset);
              }
              contracts.push(new EventContract(prop, payload, payloadAnnotation));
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
    if (this.atText('if')) {
      this.unsupported('UI1021', 'Imperative if is not a view node; use When(condition) { ... } Else { ... }', start);
    }
    if (this.atText('<')) {
      this.unsupported('UI1021', 'JSX is not supported; use a named component invocation', start);
    }
    if (this.atNamespacedStructural('When') || this.atNamespacedStructural('ForEach')) {
      const structural = this.tokens[this.position + 2].text;
      this.fail('UI1014', 'Structural control flow is not namespaced; write ' + structural
        + '(...) instead of ui.' + structural + '(...)', start);
    }
    if (this.atText('When')) return this.whenNode();
    if (this.matchText('ForEach')) {
      this.requireText('(');
      if (!this.at(TokenKind.ID)) this.collectionError();
      const source = this.path();
      if (!this.atText(',')) this.collectionError();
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
        if (this.atText('{')) {
          this.unsupported('UI1023', 'Object-wrapped props are not supported; write Component(prop: value)', this.peek());
        }
        if (!this.at(TokenKind.ID) || this.tokens[this.position + 1]?.text !== ':') {
          this.unsupported('UI1023', 'Positional arguments are not supported; write Component(prop: value)', this.peek());
        }
        const argument = this.id();
        this.requireText(':');
        const value = this.expression();
        if (args.has(argument)) {
          this.fail('UI1004', 'Duplicate argument \'' + argument + '\'', start);
        }
        args.set(argument, value);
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

  private whenNode(): When {
    const start = this.requireText('When');
    this.requireText('(');
    const condition = this.expression();
    this.requireText(')');
    const yes = this.nodes();
    let no: Node[] = [];
    if (this.matchText('Else')) {
      if (this.atText('When')) {
        no = [this.whenNode()];
      } else if (this.atText('{')) {
        no = this.nodes();
      } else {
        this.fail('UI1009', "Expected '{' or 'When' after Else", this.peek());
      }
    }
    return new When(condition, yes, no, this.span(start));
  }

  private collectionError(): void {
    this.unsupported('UI1022', 'ForEach requires a direct collection path; prepare computed collections in DEAL', this.peek());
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

  private duplicate(map: Map<string, Object>, name: string, value: Object): void {
    if (map.has(name)) {
      this.fail('UI1010', 'Duplicate declaration \'' + name + '\'', this.previous());
    }
    map.set(name, value);
  }

  private static lex(file: string, source: string): TokenT[] {
    const result: TokenT[] = [];
    const cursor = new ScalarSourceCursor(source);
    while (!cursor.atEnd()) {
      const i: number = cursor.index();
      const c: string = source.charAt(i);
      if (UiParser.isWhitespace(c)) {
        cursor.advance();
        continue;
      }
      const line: number = cursor.line();
      const column: number = cursor.column();
      if (c === '/' && source.charAt(i + 1) === '/') {
        while (!cursor.atEnd() && cursor.peekScalar() !== 0x0A && cursor.peekScalar() !== 0x0D) {
          cursor.advance();
        }
        const comment: string = source.substring(i, cursor.index()).trim();
        if (comment === '// @ui-root') {
          result.push(new TokenT(TokenKind.ID, '@ui-root', line, column, line, cursor.column() - 1,
            i, cursor.index()));
        }
        continue;
      }
      if (c === '/' && source.charAt(i + 1) === '*') {
        cursor.advance();
        cursor.advance();
        let closed: boolean = false;
        while (!cursor.atEnd()) {
          if (source.substring(cursor.index(), cursor.index() + 2) === '*/') {
            cursor.advance();
            cursor.advance();
            closed = true;
            break;
          }
          cursor.advance();
        }
        if (!closed) {
          throw new UiDiagnostic('UI1011', 'Unterminated comment', file, cursor.line(), cursor.column());
        }
        continue;
      }
      if (UiParser.isLetter(c) || c === '_') {
        cursor.advance();
        while (!cursor.atEnd() && (UiParser.isLetterOrDigit(source.charAt(cursor.index()))
            || source.charAt(cursor.index()) === '_')) {
          cursor.advance();
        }
        result.push(new TokenT(TokenKind.ID, source.substring(i, cursor.index()), line,
          column, cursor.line(), cursor.column() - 1, i, cursor.index()));
        continue;
      }
      if (UiParser.isDigit(c)) {
        cursor.advance();
        while (!cursor.atEnd() && UiParser.isDigit(source.charAt(cursor.index()))) {
          cursor.advance();
        }
        if (source.charAt(cursor.index()) === '.') {
          cursor.advance();
          while (!cursor.atEnd() && UiParser.isDigit(source.charAt(cursor.index()))) {
            cursor.advance();
          }
        }
        result.push(new TokenT(TokenKind.NUMBER, source.substring(i, cursor.index()), line,
          column, cursor.line(), cursor.column() - 1, i, cursor.index()));
        continue;
      }
      if (c === '"' || c === "'") {
        const scan = Lexer.scanString(source, file, cursor.mark());
        const error = scan.firstError;
        if (error !== null) {
          throw new UiDiagnostic('UI1012', error.message, file, line, column);
        }
        const end: number = scan.token.endScalarOffset();
        while (cursor.index() < end) {
          cursor.advance();
        }
        result.push(new TokenT(TokenKind.STRING, Parser.unescapeString(scan.token.lexeme), line,
          column, cursor.line(), cursor.column() - 1, i, cursor.index()));
        continue;
      }
      const two: string = source.substring(i, i + 2);
      const three: string = source.substring(i, i + 3);
      // Name the unsupported optional-chain token without changing the
      // legacy numeric grammar or the '?' diagnostic for conditional syntax.
      const optionalChain: boolean = two === '?.' && !UiParser.isDigit(source.charAt(i + 2));
      if (optionalChain || TWO_OPS.indexOf(two) >= 0 || three === '===' || three === '!==') {
        const op: string = (three === '===' || three === '!==') ? three : two;
        for (let j: number = 0; j < op.length; j++) {
          cursor.advance();
        }
        result.push(new TokenT(TokenKind.SYMBOL, op, line, column, line, column + op.length - 1,
          i, cursor.index()));
        continue;
      }
      if (SYMBOL_CHARS.indexOf(c) >= 0) {
        cursor.advance();
        result.push(new TokenT(TokenKind.SYMBOL, c, line, column, line, column, i, cursor.index()));
        continue;
      }
      throw new UiDiagnostic('UI1013', 'Unexpected character \'' + c + '\'', file, line, column);
    }
    const line: number = cursor.line();
    const column: number = cursor.column();
    const end: number = cursor.index();
    result.push(new TokenT(TokenKind.EOF, '', line, column, line, column, end, end));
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
