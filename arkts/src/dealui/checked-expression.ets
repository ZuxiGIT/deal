import { TokenType } from '../ast/token-type';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import { DealType, Types } from '../types/types';
import { UiCheckedSource } from './checked-source';

export class UiCheckedExpressionResult {
  readonly type: DealType | null;
  readonly diagnostics: CompilerDiagnostic[];
  readonly selectedFieldOptional: boolean | null;

  constructor(type: DealType | null, diagnostics: CompilerDiagnostic[], selectedFieldOptional: boolean | null = null) {
    this.type = type;
    this.diagnostics = diagnostics.slice();
    this.selectedFieldOptional = selectedFieldOptional;
  }
}

function validateBindingName(name: string, file: string): void {
  const lexed = new Lexer(name, file, false, true).tokenize();
  const token = lexed.tokens[0];
  if (lexed.diagnostics.length !== 0 || lexed.tokens.length !== 2 || token.lexeme !== name
      || name.includes('$') || name === 'undefined'
      || (token.type !== TokenType.IDENTIFIER && token.type !== TokenType.ASYNC
        && token.type !== TokenType.AS && token.type !== TokenType.FROM && token.type !== TokenType.OF)) {
    throw new Error('Invalid expression scope binding: ' + name);
  }
}

// Frontend-only check of one translated renderer expression. Variables are
// lexical data bindings, not path refinements or assertions. UI syntax and
// admission policy, token expansion and branch contexts belong to callers.
export function checkUiExpression(fragmentFile: string, text: string, module: string,
                                  sources: Map<string, string>,
                                  importTargets: Map<string, Map<string, string>>,
                                  variables: Map<string, DealType>): UiCheckedExpressionResult {
  const original = sources.get(module);
  if (original === undefined || !module.endsWith('.deal') || module.endsWith('.d.deal')) {
    throw new Error('Missing supplied implementation context for expression: ' + module);
  }
  const base = UiCheckedSource.check(sources, importTargets);
  const context = base.context;
  if (context === null) return new UiCheckedExpressionResult(null, base.diagnostics);

  const parsed = Parser.parseExpressionFragment(text, fragmentFile);
  if (parsed.expression === null) return new UiCheckedExpressionResult(null, parsed.diagnostics);

  const params: string[] = [];
  const shadowed = new Set<string>();
  for (const name of Array.from(variables.keys()).sort()) {
    validateBindingName(name, fragmentFile);
    const type = variables.get(name);
    if (type === undefined) throw new Error('Missing scope type: ' + name);
    Types.requireDataType(type);
    // An annotation is resolved before its own parameter is bound, but after
    // all preceding parameters in this deterministic order.
    params.push(name + ': ' + context.typeSpelling(module, type, shadowed));
    shadowed.add(name);
  }
  let probe: string = 'uiExpressionFragment';
  while (original.includes(probe) || text.includes(probe) || variables.has(probe)) probe += '_';
  const augmented = new Map<string, string>(sources);
  // The checked return operand retains its own type even when the result
  // annotation is unknown. Parentheses and newlines isolate the operand from
  // the return line-terminator rule and any trailing line comment.
  // As with annotation probes, semantic diagnostics use augmented coordinates.
  augmented.set(module, original + '\nfunction ' + probe + '(' + params.join(', ') + '): unknown { return (\n'
    + text + '\n); }\n');
  const checked = UiCheckedSource.check(augmented, importTargets);
  const selected = checked.context;
  if (selected === null) return new UiCheckedExpressionResult(null, checked.diagnostics);
  const result = selected.expressionProbe(module, probe, variables);
  return new UiCheckedExpressionResult(result.type, checked.diagnostics, result.selectedFieldOptional);
}
