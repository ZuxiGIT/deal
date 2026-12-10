import { TokenType } from '../ast/token-type';
import { Lexer } from '../lexer/lexer';
import { Token as DealToken } from '../lexer/token';
import { CanonicalJson } from '../semantic/ir/canonical-json';
import { DealType, TypeArray, TypeBoolean, TypeClass, TypeFunc, TypeNull, TypeNullable,
  TypeNumber, TypeString, TypeTable, TypeUndefined, TypeUnknown, Types } from '../types/types';
import { checkUiAnnotation } from './checked-annotation';
import { checkUiExpression, UiCheckedExpressionResult } from './checked-expression';
import { UiCheckedSource } from './checked-source';
import { UiDiagnostic } from './diagnostic';
import { Action, Binary, Call, CheckedProgram, EventContract, Expr, Has, Node, PackModule,
  PathExpr, UiField, UiImport, UiSpan, Unary, ViewModule } from './model';

export class UiRendererProp {
  readonly value: string;
  readonly helper: string;

  constructor(value: string, helper: string = '') {
    this.value = value;
    this.helper = helper;
  }
}

function refuse(message: string, at: UiSpan): never {
  throw new UiDiagnostic('UI2053', message, at.file, at.line, at.column, '', '', at.endLine, at.endColumn);
}

function quote(value: string): string {
  return CanonicalJson.serializeText(CanonicalJson.str(value));
}

// The legacy pack AST retains an entire field span, but merges '?' with '| null'
// and collapses array layers. Recover the annotation bytes only, not a type
// from that projection. The checked annotation probe owns type resolution.
function fieldAnnotation(field: UiField, tokens: DealToken[], source: string): string {
  const at = field.span;
  let i: number = tokens.findIndex((token: DealToken) => token.line === at.line && token.column === at.column);
  if (i < 0 || tokens[i].lexeme !== field.name) throw new Error('Missing pack field tokens: ' + field.name);
  i++;
  if (tokens[i].lexeme === '?') i++;
  if (tokens[i].type !== TokenType.COLON) throw new Error('Missing pack field annotation: ' + field.name);
  const start = tokens[i++].endScalarOffset();
  let end = start;
  while (i < tokens.length) {
    const token = tokens[i++];
    if (token.line > at.endLine || (token.line === at.endLine && token.column > at.endColumn)
        || token.lexeme === '=' || token.lexeme === ';' || token.lexeme === '}' || token.type === TokenType.EOF) break;
    end = token.endScalarOffset();
  }
  return source.substring(start, end);
}

function admitsUndefined(type: DealType): boolean {
  if (type instanceof TypeArray) return admitsUndefined(type.element);
  if (type instanceof TypeNullable) return type.admitsUndefined || admitsUndefined(type.inner);
  return type instanceof TypeUndefined;
}

function scalarFactory(type: DealType): string | null {
  if (type instanceof TypeNumber) return 'numberProp';
  if (type instanceof TypeBoolean) return 'booleanProp';
  if (type instanceof TypeString) return 'stringProp';
  return null;
}

// Bounded to a single application state scope and ordinary component calls.
// This neither establishes UI admission nor derives any event payload decoder.
export class UiRendererProps {
  readonly frameworkModules: Map<string, string>;
  readonly stateTypeText: string;
  private readonly program: CheckedProgram;
  private readonly checked: UiCheckedSource;
  private readonly sources: Map<string, string>;
  private readonly targets: Map<string, Map<string, string>>;
  private readonly pack: PackModule;
  private readonly packContext: string;
  private readonly packTokens: DealToken[];
  private readonly entrySpecifiers: Map<string, string>;
  private readonly variables = new Map<string, DealType>();
  private readonly expressions = new Map<string, UiCheckedExpressionResult>();
  private readonly annotations = new Map<UiField, DealType>();

  // The legacy parser retains duplicate fields. Reject them before the UI
  // checker can choose a declaration, matching the JVM pack parser's rule.
  static validatePackFields(pack: PackModule): void {
    for (const clazz of pack.classes.values()) {
      const names = new Set<string>();
      for (const field of clazz.fields) {
        if (names.has(field.name)) {
          const at = field.span;
          throw new UiDiagnostic('UI1010', "Duplicate field '" + field.name + "'",
            at.file, at.line, at.column, '', field.name, at.line, at.column + field.name.length - 1);
        }
        names.add(field.name);
      }
    }
  }

  constructor(program: CheckedProgram, views: ViewModule, pack: PackModule, checked: UiCheckedSource,
              sources: Map<string, string>, targets: Map<string, Map<string, string>>,
              frameworkModules: Map<string, string>, entrySpecifiers: Map<string, string>, appSpecifier: string) {
    this.program = program;
    this.checked = checked;
    this.pack = pack;
    this.frameworkModules = frameworkModules;
    this.entrySpecifiers = entrySpecifiers;
    const root = program.views.get(program.title);
    if (root === undefined) throw new Error('Missing checked root view');
    if (program.views.size !== 1 || root.parameters.length !== 1) {
      refuse('Structured renderer props require a single state view', root.span);
    }
    const state = root.parameters[0];
    // These names collide with the generated code or its flattened factories.
    if (/^(app|core|store|actions|effects|reconcile|nodes|identityPrefix|noKey|node|numberProp|booleanProp|stringProp|boundActionProp|props[0-9]+|children[0-9]+|viewProp[0-9]+_.*)$/.test(state.name)) {
      refuse('Unsupported structured renderer state binding: ' + state.name, root.span);
    }
    const authored = state.type.name;
    const dot = authored.indexOf('.');
    const stateImports = views.imports.filter((imported: UiImport) => imported.alias === authored.substring(0, dot));
    if (state.type.array() || state.type.optional || (dot >= 0 && (stateImports.length !== 1
        || (stateImports[0].specifier !== appSpecifier && stateImports[0].specifier !== appSpecifier + '.deal')))) {
      refuse('Structured renderer props require an exact application state annotation', root.span);
    }
    const stateType = checkUiAnnotation(root.span.file, authored.substring(dot + 1), program.dealSource, sources, targets).type;
    if (!(stateType instanceof TypeClass) || stateType.providerModule !== program.dealSource
        || stateType.name !== program.rootStateType || checked.declaration(stateType)?.exported !== true) {
      refuse('Structured renderer props require an exported application state class', root.span);
    }
    this.variables.set(state.name, stateType);
    this.stateTypeText = 'app.' + stateType.name;
    this.validateNodes(root.nodes);

    // Resolve pack annotations in their own lexical namespace. The exact
    // external keys supplied for the entry are not application import aliases.
    const providers = new Map<string, string>();
    entrySpecifiers.forEach((specifier: string, provider: string) => {
      if (specifier === appSpecifier || specifier === appSpecifier + '.deal') {
        throw new Error('Conflicting structured renderer entry import: ' + specifier);
      }
      providers.set(specifier, provider);
    });
    for (const id of sources.keys()) {
      for (const imported of checked.imports(id)) {
        const provider = providers.get(imported.specifier);
        const entryKey = entrySpecifiers.get(imported.target);
        if ((provider !== undefined && provider !== imported.target)
            || (entryKey !== undefined && entryKey !== imported.specifier)) {
          throw new Error('Inconsistent structured renderer declaration import: ' + id + ' -> ' + imported.specifier);
        }
      }
    }
    const bindings = new Set<string>();
    const packEdges = new Map<string, string>();
    const packImports: string[] = [];
    for (const imported of pack.imports) {
      if (bindings.has(imported.alias)) refuse('Duplicate structured renderer pack import alias', imported.span);
      bindings.add(imported.alias);
      const specifier = imported.specifier;
      const provider = specifier === appSpecifier || specifier === appSpecifier + '.deal'
        ? program.dealSource : providers.get(specifier);
      if (provider === undefined) refuse('Missing structured renderer pack provider: ' + specifier, imported.span);
      packEdges.set(specifier, provider);
      packImports.push('import * as ' + imported.alias + ' from ' + quote(specifier) + ';');
    }
    let packContext = program.dealSource + '.ui-renderer.deal';
    while (sources.has(packContext)) packContext = packContext.substring(0, packContext.length - 5) + '_.deal';
    this.packContext = packContext;
    this.sources = new Map<string, string>(sources);
    this.sources.set(packContext, packImports.join('\n'));
    this.targets = new Map<string, Map<string, string>>(targets);
    this.targets.set(packContext, packEdges);
    this.packTokens = new Lexer(pack.source, packContext, false, true).tokenize().tokens;
  }

  private validateNodes(nodes: Node[]): void {
    for (const node of nodes) {
      if (!(node instanceof Call) || !this.program.components.has(node.name)) {
        refuse('Structured renderer props do not support branches, loops, or calls to other views', node.span);
      }
      const component = this.program.components.get(node.name);
      if (component === undefined) throw new Error('Missing checked component: ' + node.name);
      node.arguments_.forEach((value: Expr, name: string) => {
        if (value instanceof Action) {
          for (const contract of component.contracts) {
            if (!(contract instanceof EventContract) || contract.prop !== name || contract.payload === null) continue;
            const payload = contract.payload;
            if (payload.array() || payload.optional || ['number', 'boolean', 'string'].indexOf(payload.name) < 0) {
              refuse('Structured renderer props do not support this event payload', value.span);
            }
          }
        }
        this.validateTokens(value);
      });
      this.validateNodes(node.children);
    }
  }

  private validateTokens(expression: Expr): void {
    if (expression instanceof PathExpr) {
      if (this.program.tokens.has(expression.parts.join('.'))) {
        refuse('Structured renderer props do not support pack token references', expression.span);
      }
    } else if (expression instanceof Has) {
      this.validateTokens(expression.path);
    } else if (expression instanceof Unary) {
      this.validateTokens(expression.operand);
    } else if (expression instanceof Binary) {
      this.validateTokens(expression.left);
      this.validateTokens(expression.right);
    } else if (expression instanceof Action) {
      expression.fields.forEach((field: Expr) => this.validateTokens(field));
    }
  }

  emit(call: Call, name: string, argument: Expr, local: number, expression: string,
       imports: Map<string, string>): UiRendererProp {
    let fact = this.expressions.get(expression);
    if (fact === undefined) {
      fact = checkUiExpression(argument.span.file, expression, this.program.dealSource,
        this.sources, this.targets, this.variables);
      this.expressions.set(expression, fact);
    }
    const type = fact.type;
    if (type === null) {
      const diagnostic = fact.diagnostics.find(d => d.severity === 'error');
      refuse('Unsupported renderer expression: ' + (diagnostic === undefined ? expression : diagnostic.message), argument.span);
    }
    if (fact.selectedFieldOptional === true || admitsUndefined(type)) {
      refuse('Renderer props cannot encode undefined; prepare an explicit supported value in DEAL', argument.span);
    }
    const expected = this.annotation(call, name);
    if (!Types.isAssignable(type, expected)) {
      throw new UiDiagnostic('UI2031', 'Renderer expression does not match the checked pack annotation',
        argument.span.file, argument.span.line, argument.span.column, '', '', argument.span.endLine, argument.span.endColumn);
    }
    const factory = scalarFactory(type);
    if (factory !== null) return new UiRendererProp('core.' + factory + '(' + quote(name) + ', ' + expression + ')');
    this.requireJsonProp(argument.span);
    const helper = 'viewProp' + local + '_' + name;
    const signature = 'function ' + helper + '(value: ' + this.typeText(type, argument.span, imports) + '): core.Prop {\n';
    const guard = type instanceof TypeUnknown
      ? '  if (value === undefined) { throw {name: "UI3005", message: "Renderer props cannot encode undefined"}; }\n' : '';
    return new UiRendererProp(helper + '(' + expression + ')', signature + guard
      + '  return core.jsonProp(' + quote(name) + ', JSON.stringify(value) as string);\n}\n');
  }

  private requireJsonProp(at: UiSpan): void {
    const core = this.frameworkModules.get('core');
    if (core === undefined) throw new Error('Missing selected renderer core module');
    const signature = this.checked.handlerSignature(core, 'jsonProp');
    const prop = signature?.returnType;
    if (!(prop instanceof TypeClass) || prop.providerModule !== core || prop.name !== 'Prop'
        || this.checked.declaration(prop)?.exported !== true
        || !Types.equals(signature, new TypeFunc([TypeString.INSTANCE, TypeString.INSTANCE], prop, false))) {
      refuse('Missing checked core.jsonProp renderer factory', at);
    }
  }

  private annotation(call: Call, name: string): DealType {
    const component = this.program.components.get(call.name);
    if (component === undefined) throw new Error('Missing checked component: ' + call.name);
    const key = component.propsType.includes('.') ? component.propsType
      : call.name.substring(0, call.name.lastIndexOf('.') + 1) + component.propsType;
    const clazz = this.program.packClasses.get(key);
    const field = clazz?.fields.find((candidate: UiField) => candidate.name === name);
    if (field === undefined || this.pack.classes.get(clazz?.name ?? '') !== clazz) {
      refuse('Missing exact pack property annotation: ' + call.name + '.' + name, call.span);
    }
    const cached = this.annotations.get(field);
    if (cached !== undefined) return cached;
    const text = fieldAnnotation(field, this.packTokens, this.pack.source);
    const result = checkUiAnnotation(field.span.file, text, this.packContext, this.sources, this.targets);
    const type = result.type;
    if (type === null) {
      const diagnostic = result.diagnostics.find(d => d.severity === 'error');
      refuse('Unsupported pack property annotation: ' + (diagnostic === undefined ? text : diagnostic.message), field.span);
    }
    this.annotations.set(field, type);
    return type;
  }

  private typeText(type: DealType, at: UiSpan, imports: Map<string, string>): string {
    if (type instanceof TypeArray) {
      const element = this.typeText(type.element, at, imports);
      if (type.readonly) return 'readonly (' + element + ')[]';
      return (type.element instanceof TypeNullable || (type.element instanceof TypeArray && type.element.readonly)
        ? '(' + element + ')' : element) + '[]';
    }
    if (type instanceof TypeNullable) return this.typeText(type.inner, at, imports) + ' | null';
    if (type instanceof TypeClass) {
      const provider = type.providerModule;
      if (provider === null && type.name === 'Error') return 'Error';
      if (this.checked.declaration(type)?.exported !== true) refuse('Renderer type has no exported declaration: ' + type.name, at);
      if (provider === this.program.dealSource) return 'app.' + type.name;
      const specifier = provider === null ? undefined : this.entrySpecifiers.get(provider);
      if (specifier === undefined) refuse('Missing renderer entry declaration import: ' + provider, at);
      const alias = 'UiModule_' + CanonicalJson.sha256Hex(specifier).substring(0, 16);
      const previous = imports.get(alias);
      if (previous !== undefined && previous !== specifier) throw new Error('Conflicting nominal alias');
      imports.set(alias, specifier);
      return alias + '.' + type.name;
    }
    if (type instanceof TypeNull) return 'null';
    if (type instanceof TypeUnknown) return 'unknown';
    if (type instanceof TypeNumber) return 'number';
    if (type instanceof TypeBoolean) return 'boolean';
    if (type instanceof TypeString) return 'string';
    if (type instanceof TypeTable) return type.valueType instanceof TypeString ? 'Record<string, string>' : 'Record<string, unknown>';
    if (type instanceof TypeFunc) refuse('Renderer props cannot encode a function', at);
    refuse('Unsupported renderer property type', at);
  }
}
