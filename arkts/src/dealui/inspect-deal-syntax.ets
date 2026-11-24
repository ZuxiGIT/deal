import {
  ProgramNode, StatementNode, ClassDeclaration, FunctionDeclaration, ExportDeclaration
} from '../ast/nodes';
import { TokenType } from '../ast/token-type';
import { Lexer } from '../lexer/lexer';
import { Token } from '../lexer/token';
import { Parser } from '../parser/parser';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { InspectionDiagnostics } from './inspection-diagnostics';

export class InspectedDealSyntax {
  readonly program: ProgramNode;
  readonly damaged: boolean;
  readonly damagedClasses: Set<string>;

  constructor(program: ProgramNode, damaged: boolean, damagedClasses: Set<string>) {
    this.program = program;
    this.damaged = damaged;
    this.damagedClasses = damagedClasses;
  }
}

class DeclarationBoundary {
  readonly name: string;
  readonly classDeclaration: boolean;
  readonly start: number;
  readonly declarationStart: number;
  readonly end: number;
  readonly complete: boolean;
  readonly lexicalDamage: boolean;

  constructor(tokens: Token[], index: number, errors: CompilerDiagnostic[]) {
    const token = tokens[index];
    this.name = tokens[index + 1].lexeme;
    this.classDeclaration = token.type === TokenType.CLASS;
    this.declarationStart = token.startScalarOffset;
    let start: number = index;
    if (start > 0 && tokens[start - 1].type === TokenType.ASYNC) {
      start--;
    }
    if (start > 0 && tokens[start - 1].type === TokenType.EXPORT) {
      start--;
    }
    this.start = tokens[start].startScalarOffset;
    const stack: TokenType[] = [];
    let body: boolean = false;
    let complete: boolean = false;
    let end: number = tokens[tokens.length - 1].startScalarOffset;
    for (let i: number = index + 2; i < tokens.length - 1; i++) {
      const type = tokens[i].type;
      if (type === TokenType.LBRACE || type === TokenType.LPAREN
          || type === TokenType.LBRACKET) {
        if (stack.length === 0 && type === TokenType.LBRACE) {
          body = true;
        }
        stack.push(type === TokenType.LBRACE ? TokenType.RBRACE
          : type === TokenType.LPAREN ? TokenType.RPAREN : TokenType.RBRACKET);
      } else if (type === TokenType.RBRACE || type === TokenType.RPAREN
          || type === TokenType.RBRACKET) {
        if (stack.length === 0 || stack[stack.length - 1] !== type) {
          break;
        }
        stack.pop();
        if (body && stack.length === 0) {
          end = tokens[i].endScalarOffset();
          complete = true;
          break;
        }
      } else if (stack.length === 0 && type === TokenType.SEMICOLON) {
        end = tokens[i].endScalarOffset();
        complete = !this.classDeclaration;
        break;
      } else if (stack.length === 0 && (type === TokenType.EXPORT
          || type === TokenType.CLASS || type === TokenType.FUNCTION)) {
        end = tokens[i].startScalarOffset;
        break;
      }
    }
    this.end = end;
    this.complete = complete;
    this.lexicalDamage = errors.some((error: CompilerDiagnostic) =>
      error.severity === 'error' && this.contains(error));
  }

  contains(diagnostic: CompilerDiagnostic): boolean {
    const offset = diagnostic.range.startScalarOffset;
    return offset >= this.start && offset < this.end;
  }
}

export function inspectDealSyntax(file: string, source: string,
                                  diagnostics: InspectionDiagnostics): InspectedDealSyntax {
  const lexed = new Lexer(source, file).tokenize();
  const parsed = new Parser(lexed.tokens, file, lexed.directiveEvents).parse();
  const damagedClasses = new Set<string>();
  const lexicalErrors = lexed.diagnostics.some((diagnostic: CompilerDiagnostic) =>
    diagnostic.severity === 'error');
  for (let i: number = 0; i < lexed.diagnostics.length; i++) {
    diagnostics.compiler(lexed.diagnostics[i]);
  }
  if (!lexicalErrors && !parsed.hasErrors()) {
    for (let i: number = 0; i < parsed.diagnostics.length; i++) {
      diagnostics.compiler(parsed.diagnostics[i]);
    }
    return new InspectedDealSyntax(parsed.program, false, damagedClasses);
  }
  const boundaries: DeclarationBoundary[] = [];
  for (let i: number = 0; i < lexed.tokens.length - 1; i++) {
    const type = lexed.tokens[i].type;
    if (type === TokenType.CLASS || type === TokenType.FUNCTION) {
      boundaries.push(new DeclarationBoundary(lexed.tokens, i, lexed.diagnostics));
    }
  }
  for (let i: number = 0; i < parsed.diagnostics.length; i++) {
    const diagnostic = parsed.diagnostics[i];
    if (!boundaries.some((boundary: DeclarationBoundary) =>
      boundary.lexicalDamage && boundary.contains(diagnostic))) {
      diagnostics.compiler(diagnostic);
    }
  }
  const statements: StatementNode[] = [];
  const retained = new Set<number>();
  for (let i: number = 0; i < parsed.program.statements.length; i++) {
    const statement = parsed.program.statements[i];
    const declaration = statement instanceof ExportDeclaration
      ? statement.declaration : statement;
    if (!(declaration instanceof ClassDeclaration)
        && !(declaration instanceof FunctionDeclaration)) {
      continue;
    }
    for (let j: number = 0; j < boundaries.length; j++) {
      const boundary = boundaries[j];
      const offset = declaration.span.startScalarOffset;
      if (offset !== boundary.declarationStart
          && !(declaration instanceof FunctionDeclaration
            && offset >= boundary.start && offset < boundary.declarationStart)) {
        continue;
      }
      if (!boundary.complete || boundary.lexicalDamage
          || parsed.diagnostics.some((diagnostic: CompilerDiagnostic) =>
            diagnostic.severity === 'error' && boundary.contains(diagnostic))) {
        break;
      }
      const end = declaration instanceof FunctionDeclaration
        ? declaration.body.span.endScalarOffset : declaration.span.endScalarOffset;
      if (end === boundary.end) {
        statements.push(statement);
        retained.add(boundary.declarationStart);
      }
      break;
    }
  }
  for (let i: number = 0; i < boundaries.length; i++) {
    const boundary = boundaries[i];
    if (boundary.classDeclaration && !retained.has(boundary.declarationStart)) {
      damagedClasses.add(boundary.name);
    }
  }
  return new InspectedDealSyntax(new ProgramNode(parsed.program.span, statements,
    parsed.program.fileDirectives), true, damagedClasses);
}
