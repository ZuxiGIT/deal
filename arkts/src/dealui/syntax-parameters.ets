import { parseUiAnnotation, UiAnnotationType } from './annotation-syntax';
import { UiSpan } from './model';
import { UiSyntaxToken, UiSyntaxTokenKind } from './syntax-tokens';

export class UiSyntaxParameter {
  readonly name: string;
  readonly type: UiAnnotationType;

  constructor(name: string, type: UiAnnotationType) {
    this.name = name;
    this.type = type;
  }
}

export class UiSyntaxParameters {
  readonly parameters: UiSyntaxParameter[];
  readonly span: UiSpan;
  readonly next: number;

  constructor(parameters: UiSyntaxParameter[], span: UiSpan, next: number) {
    this.parameters = parameters.slice();
    this.span = span;
    this.next = next;
  }
}

// Input must be the complete compiler-projected token stream ending in EOF.
// Parse exactly one parenthesized parameter list, not a view declaration.
export function parseUiSyntaxParameters(tokens: UiSyntaxToken[], start: number): UiSyntaxParameters {
  const open: UiSyntaxToken = tokens[start];
  if (!open.at('(')) throw open.failure('UI1009', "Expected '('", '(');
  let position: number = start + 1;
  const parameters: UiSyntaxParameter[] = [];
  while (!tokens[position].at(')')) {
    const binding: UiSyntaxToken = tokens[position];
    if (binding.kind !== UiSyntaxTokenKind.ID) throw binding.failure('UI1007', 'Expected identifier');
    position++;
    const colon: UiSyntaxToken = tokens[position];
    if (!colon.at(':')) throw colon.failure('UI1009', "Expected ':'", ':');
    position++;
    const first: UiSyntaxToken = tokens[position];
    for (const parameter of parameters) {
      if (parameter.name === binding.text) {
        throw first.failure('UI1010', "Duplicate parameter '" + binding.text + "'");
      }
    }
    const annotation = parseUiSyntaxType(tokens, position);
    position = annotation.next;
    parameters.push(new UiSyntaxParameter(binding.text, annotation.type));
    if (!tokens[position].at(',')) break;
    position++;
  }
  const close: UiSyntaxToken = tokens[position];
  if (!close.at(')')) throw close.failure('UI1009', "Expected ')'", ')');
  return new UiSyntaxParameters(parameters, new UiSpan(open.span.file, open.span.line, open.span.column,
    close.span.endLine, close.span.endColumn), position + 1);
}

export class UiSyntaxTypeWindow {
  readonly type: UiAnnotationType;
  readonly next: number;

  constructor(type: UiAnnotationType, next: number) {
    this.type = type;
    this.next = next;
  }
}

export function parseUiSyntaxType(tokens: UiSyntaxToken[], start: number): UiSyntaxTypeWindow {
  let position: number = start;
  const first: UiSyntaxToken = tokens[position];
  // Mirror JVM's type window depth rules, including delimiters outside
  // parentheses, brackets and angle brackets. Do not reparse decoded
  // strings as type names or split coalesced UI shift tokens as closers.
  const spellings: string[] = [];
  let parentheses: number = 0;
  let brackets: number = 0;
  let angles: number = 0;
  while (tokens[position].kind !== UiSyntaxTokenKind.EOF) {
    const token: UiSyntaxToken = tokens[position];
    const text: string = token.text;
    if (token.kind === UiSyntaxTokenKind.STRING || token.kind === UiSyntaxTokenKind.TEMPLATE) {
      throw first.failure('UI1007', 'Quoted and template tokens are not type annotations');
    }
    if (text === '@ui-root') {
      throw first.failure('UI1007', 'Root marker is not a type annotation');
    }
    if (text === '>>' || text === '<<' || text === '>>>') {
      throw first.failure('UI1007', 'Adjacent shift tokens are not type delimiters');
    }
    if (parentheses === 0 && brackets === 0 && angles === 0
        && (text === ',' || text === ')' || text === ';' || text === '=' || text === '}')) break;
    if (text === '(') parentheses++;
    else if (text === ')') parentheses--;
    else if (text === '[') brackets++;
    else if (text === ']') brackets--;
    else if (text === '<') angles++;
    else if (text === '>') angles--;
    spellings.push(token.raw);
    position++;
  }
  const parsed = parseUiAnnotation(spellings.join(' '), first.span.file);
  const type = parsed.type;
  if (type === null) {
    for (const diagnostic of parsed.diagnostics) {
      if (diagnostic.severity === 'error') throw first.failure('UI1007', diagnostic.message);
    }
    throw new Error('Missing annotation diagnostic');
  }
  return new UiSyntaxTypeWindow(type, position);
}
