import { TokenType } from '../ast/token-type';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import { DealType, Types } from '../types/types';
import { UiCheckedRefinedRead, UiCheckedSource } from './checked-source';
import { CanonicalJson } from '../semantic/ir/canonical-json';
import { Binary, Expr, Has, Literal, PathExpr, Unary } from './model';

// The checked fragment and the generated view must use the same expression.
export function uiExpressionText(expression: Expr, exactBooleans: boolean): string {
  if (expression instanceof Literal) {
    const value = expression.value;
    if (value === null) return 'null';
    if (exactBooleans && typeof value === 'boolean') return value ? 'true' : 'false';
    if (typeof value === 'string') return CanonicalJson.serializeText(CanonicalJson.str(value));
    return Number.isInteger(value) ? value + '.0' : String(value);
  }
  if (expression instanceof PathExpr) return expression.parts.join('.');
  if (expression instanceof Has) {
    const parts = expression.path.parts;
    const field = CanonicalJson.serializeText(CanonicalJson.str(parts[parts.length - 1]));
    return 'Object.hasOwn(' + parts.slice(0, parts.length - 1).join('.') + ', ' + field + ')';
  }
  if (expression instanceof Unary) {
    return expression.operator + '(' + uiExpressionText(expression.operand, exactBooleans) + ')';
  }
  if (expression instanceof Binary) {
    return '(' + uiExpressionText(expression.left, exactBooleans) + ' ' + expression.operator + ' '
      + uiExpressionText(expression.right, exactBooleans) + ')';
  }
  throw new Error('Action expression is not a value expression');
}

export class UiExpressionGuard {
  readonly condition: string;
  readonly matching: boolean;

  constructor(condition: string, matching: boolean) {
    this.condition = condition;
    this.matching = matching;
  }
}

export class UiCheckedExpressionResult {
  readonly type: DealType | null;
  readonly diagnostics: CompilerDiagnostic[];
  readonly selectedFieldOptional: boolean | null;
  readonly refinedReads: UiCheckedRefinedRead[];

  constructor(type: DealType | null, diagnostics: CompilerDiagnostic[], selectedFieldOptional: boolean | null = null,
              refinedReads: UiCheckedRefinedRead[] = []) {
    this.type = type;
    this.diagnostics = diagnostics.slice();
    this.selectedFieldOptional = selectedFieldOptional;
    this.refinedReads = refinedReads.slice();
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

// Request-local facts, keyed by UI occurrence for generation and by the full
// enclosing branch path for probe reuse. Lexical bindings cannot change in
// this lane: loops and calls to other views are not supported.
export class UiViewFlow {
  private readonly variables = new Map<string, DealType>();
  private readonly facts = new Map<Expr, UiCheckedExpressionResult>();
  private readonly actionGuards = new Map<Expr, UiExpressionGuard[]>();
  private readonly probes = new Map<string, UiCheckedExpressionResult>();
  private readonly module: string;
  private readonly sources: Map<string, string>;
  private readonly targets: Map<string, Map<string, string>>;
  private readonly checked: UiCheckedSource;

  constructor(module: string, sources: Map<string, string>, targets: Map<string, Map<string, string>>,
              checked: UiCheckedSource) {
    this.module = module;
    this.sources = sources;
    this.targets = targets;
    this.checked = checked;
  }

  bind(name: string, className: string): void {
    if (this.variables.size !== 0) throw new Error('Already bound view flow');
    const type = this.checked.localClass(this.module, className);
    if (type === null || type.providerModule !== this.module) throw new Error('Missing checked view state type');
    this.variables.set(name, type);
  }

  check(expression: Expr, guards: UiExpressionGuard[]): UiCheckedExpressionResult {
    const text = uiExpressionText(expression, true);
    const key = JSON.stringify([guards, text]);
    let fact = this.probes.get(key);
    if (fact === undefined) {
      fact = checkInContext(expression.span.file, text, this.module, this.sources, this.targets,
        this.variables, this.checked, guards);
      this.probes.set(key, fact);
    }
    this.facts.set(expression, fact);
    return fact;
  }

  bindActionField(value: Expr, guards: UiExpressionGuard[]): void {
    this.actionGuards.set(value, guards.slice());
  }

  actionFieldGuards(value: Expr): UiExpressionGuard[] {
    const guards = this.actionGuards.get(value);
    if (guards === undefined) throw new Error('Missing checked action field occurrence');
    return guards.slice();
  }

  checkActionField(value: Expr, module: string, sources: Map<string, string>, targets: Map<string, Map<string, string>>,
                   variables: Map<string, DealType>, checked: UiCheckedSource): UiCheckedExpressionResult {
    // Payload scope belongs to the event's checked entry, not to the app.
    // Do not share probes across events with possibly different payload types.
    const fact = checkInContext(value.span.file, uiExpressionText(value, true), module, sources, targets,
      variables, checked, this.actionFieldGuards(value));
    this.facts.set(value, fact);
    return fact;
  }

  recorded(expression: Expr): UiCheckedExpressionResult | undefined {
    return this.facts.get(expression);
  }
}

// Replay the enclosing UI branches as DEAL ifs so the core checker owns
// refinements at the read occurrence. Sibling branches never share facts.
export function checkUiExpression(fragmentFile: string, text: string, module: string,
                                  sources: Map<string, string>,
                                  importTargets: Map<string, Map<string, string>>,
                                  variables: Map<string, DealType>, guards: UiExpressionGuard[] = []): UiCheckedExpressionResult {
  const original = implementationSource(module, sources);
  const base = UiCheckedSource.check(sources, importTargets);
  const context = base.context;
  if (context === null) return new UiCheckedExpressionResult(null, base.diagnostics);
  return checkInContext(fragmentFile, text, module, sources, importTargets, variables, context, guards, original);
}

function implementationSource(module: string, sources: Map<string, string>): string {
  const original = sources.get(module);
  if (original === undefined || !module.endsWith('.deal') || module.endsWith('.d.deal')) {
    throw new Error('Missing supplied implementation context for expression: ' + module);
  }
  return original;
}

function checkInContext(fragmentFile: string, text: string, module: string,
                        sources: Map<string, string>, importTargets: Map<string, Map<string, string>>,
                        variables: Map<string, DealType>, context: UiCheckedSource, guards: UiExpressionGuard[],
                        original: string = implementationSource(module, sources)): UiCheckedExpressionResult {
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
  for (const guard of guards) {
    const parsedGuard = Parser.parseExpressionFragment(guard.condition, fragmentFile);
    if (parsedGuard.expression === null) return new UiCheckedExpressionResult(null, parsedGuard.diagnostics);
  }
  let probe: string = 'uiExpressionFragment';
  while (original.includes(probe) || text.includes(probe) || variables.has(probe)
      || guards.some((guard: UiExpressionGuard) => guard.condition.includes(probe))) probe += '_';
  const augmented = new Map<string, string>(sources);
  let prefix = original + '\nfunction ' + probe + '(' + params.join(', ') + '): unknown { ';
  let suffix = ' }\n';
  for (const guard of guards) {
    prefix += 'if (\n' + guard.condition + '\n) ' + (guard.matching ? '{\n' : '{ return null; } else {\n');
    suffix = (guard.matching ? '} else { return null; }\n' : '}\n') + suffix;
  }
  // Select the operand itself, not the probe's unknown result annotation.
  prefix += 'return (\n';
  augmented.set(module, prefix + text + '\n);' + suffix);
  const checked = UiCheckedSource.check(augmented, importTargets);
  const selected = checked.context;
  if (selected === null) return new UiCheckedExpressionResult(null, checked.diagnostics);
  const result = selected.expressionProbe(module, probe, variables,
    guards.map((guard: UiExpressionGuard) => guard.matching), prefix.length, prefix.length + text.length);
  return new UiCheckedExpressionResult(result.type, checked.diagnostics, result.selectedFieldOptional, result.refinedReads);
}
